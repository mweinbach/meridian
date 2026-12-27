#if os(macOS)
import Foundation
import Metal

/// Specialize away guide writes and luminance moments for raw paths. The guided
/// pipelines are created only for callers that actually request filtering.
final class MetalRayDenoise {
    static func integrator(_ library: any MTLLibrary, guided: Bool) throws -> any MTLComputePipelineState {
        let constants = MTLFunctionConstantValues()
        var enabled = guided
        constants.setConstantValue(&enabled, type: .bool, index: 0)
        let function = try library.makeFunction(name: "pathIntegrate", constantValues: constants)
        return try library.device.makeComputePipelineState(function: function)
    }

    let integrate: any MTLComputePipelineState
    private let prepare, adaptivePrepare, wavelet: any MTLComputePipelineState

    init(_ library: any MTLLibrary) throws {
        guard let wavelet = library.makeFunction(name: "pathWavelet")
        else { throw MetalFailure("Missing Metal path denoising kernels") }
        integrate = try Self.integrator(library, guided: true)
        func variance(adaptive: Bool) throws -> any MTLComputePipelineState {
            let constants = MTLFunctionConstantValues()
            var enabled = adaptive
            constants.setConstantValue(&enabled, type: .bool, index: 2)
            let function = try library.makeFunction(name: "pathPrepare", constantValues: constants)
            return try library.device.makeComputePipelineState(function: function)
        }
        prepare = try variance(adaptive: false)
        adaptivePrepare = try variance(adaptive: true)
        self.wavelet = try library.device.makeComputePipelineState(function: wavelet)
    }

    // Captures must not overwrite the active viewport's pixel-center guides.
    // Neither target of the ping-pong passes aliases the raw accumulation image.
    struct Targets {
        let program: MetalRayDenoise
        let output: any MTLTexture
        let geometry: any MTLTexture
        private let material, working: any MTLTexture

        init(program: MetalRayDenoise, output: any MTLTexture) throws {
            self.program = program
            self.output = output
            func texture(_ format: MTLPixelFormat) throws -> any MTLTexture {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: output.width,
                                                                   height: output.height, mipmapped: false)
                desc.storageMode = .private
                desc.usage = [.shaderRead, .shaderWrite]
                guard let result = output.device.makeTexture(descriptor: desc)
                else { throw MetalFailure("Cannot allocate Metal path denoising textures") }
                return result
            }
            geometry = try texture(.rg32Uint)
            material = try texture(.rgba16Float)
            working = try texture(.rgba32Float)
        }

        func bind(_ encoder: any MTLComputeCommandEncoder) {
            encoder.setTexture(geometry, index: 1)
            encoder.setTexture(material, index: 2)
        }

        func filter(_ raw: any MTLTexture, samples: Int, camera: Camera, adaptive: (any MTLBuffer)?,
                    in command: any MTLCommandBuffer) throws {
            let pixelSize = 2 * camera.verticalExtent / Float(raw.height)
            // Serial compute passes provide texture dependencies between levels.
            // Three dyadic steps give a 15×15 footprint with just 27 wavelet taps.
            func pass(_ step: Int, from source: any MTLTexture, to target: any MTLTexture) throws {
                guard let encoder = command.makeComputeCommandEncoder() else { throw MetalFailure("Cannot encode path denoising") }
                let pipeline = step == 0 ? (adaptive == nil ? program.prepare : program.adaptivePrepare) : program.wavelet
                encoder.label = step == 0 ? "Estimate path variance" : "À trous stride \(step)"
                encoder.setComputePipelineState(pipeline)
                encoder.setTexture(source, index: 0)
                bind(encoder)
                encoder.setTexture(target, index: 3)
                if step == 0, let adaptive { encoder.setBuffer(adaptive, offset: 0, index: 1) }
                var params = V4(pixelSize, Float(samples), Float(step), step == 4 ? 1 : 0)
                // Encode parallel views with the same last-pass bit and a negative sign.
                if camera.isOrthographic { params.w = -1 - params.w }
                encoder.setBytes(&params, length: MemoryLayout<V4>.stride, index: 0)
                let w = pipeline.threadExecutionWidth, h = min(4, pipeline.maxTotalThreadsPerThreadgroup / w)
                encoder.dispatchThreads(MTLSize(width: raw.width, height: raw.height, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                encoder.endEncoding()
            }
            try pass(0, from: raw, to: working)
            try pass(1, from: working, to: output)
            try pass(2, from: output, to: working)
            try pass(4, from: working, to: output)
        }
    }
}

let meridianRayDenoiseSource = """

struct PathGuide {
    float3 normal;
    float depth;
    float4 material;
};
PathGuide readGuide(texture2d<uint, access::read> geometry, texture2d<float, access::read> material, uint2 p) {
    uint2 data = geometry.read(p).xy;
    return {float3(as_type<char4>(data.x).xyz) / 127.0f, as_type<float>(data.y), material.read(p)};
}
float pathLuma(float3 rgb) { return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f)); }

// Reject depth discontinuities by measuring the distance to the center's
// tangent plane, not just |z1 - z0|. Oblique floors remain filterable even at
// grazing angles. Normals are in camera space and depth is axial, not radial.
float guideWeight(PathGuide a, PathGuide b, float3 rayAtCenter, float2 delta, float footprint, bool ortho) {
    if (b.depth == 0) return 0;
    float3 displacement = (b.depth - a.depth) * rayAtCenter + float3(delta * (ortho ? 1.0f : b.depth), 0);
    float residual = abs(dot(a.normal, displacement)) / max(1e-9f, footprint * (ortho ? 1.0f : a.depth));
    float3 dn = a.normal - b.normal;
    float3 da = (a.material.rgb - b.material.rgb) / (a.material.rgb + b.material.rgb);
    float ds = a.material.w - b.material.w;
    return exp2(-1.7f * residual * residual - 17 * dot(dn, dn) - 6 * dot(da, da) - 8 * ds * ds);
}

// Alpha of the raw image stores E[Y²]. Convert the variance of the mean
// into the same demodulated units as the filtered illumination.
float4 illumination(float4 raw, float3 albedo, float samples) {
    float3 color = raw.rgb / albedo;
    float y = pathLuma(raw.rgb);
    float scale = pathLuma(color) / max(1e-8f, y);
    float variance = max(0.0f, raw.a - y * y) * scale * scale / max(1.0f, samples - 1);
    return float4(color, variance);
}

kernel void pathPrepare(texture2d<float, access::read> raw [[texture(0)]],
                        texture2d<uint, access::read> geometry [[texture(1)]],
                        texture2d<float, access::read> material [[texture(2)]],
                        texture2d<float, access::write> outImage [[texture(3)]],
                        device const PathAdaptiveState *counts [[buffer(1), function_constant(pathAdaptive)]],
                        constant float4 &params [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    PathGuide a = readGuide(geometry, material, p);
    float4 original = raw.read(p);
    if (a.depth == 0) {
        outImage.write(original, p);
        return;
    }
    // A converged pixel may have stopped many batches ago. Each moment
    // needs the count at its own pixel, including taps around the center.
    float samples = pathAdaptive ? float(counts[p.y * raw.get_width() + p.x].count) : params.y;
    float4 center = illumination(original, a.material.rgb, samples);
    float2 scale = float2(params.x, -params.x);
    int2 size(raw.get_width(), raw.get_height());
    bool ortho = params.w < 0;
    float3 rayAtCenter = ortho ? float3(0,0,1) : float3((float2(p) + 0.5f - 0.5f * float2(size)) * scale, 1);
    float3 stats = 0;
    float weights = 0;
    for (int j = -1; j <= 1; ++j) for (int i = -1; i <= 1; ++i) {
        int2 q = int2(p) + int2(i, j);
        if ((i == 0 && j == 0) || any(q < 0) || any(q >= size)) continue;
        PathGuide b = readGuide(geometry, material, uint2(q));
        float w = guideWeight(a, b, rayAtCenter, float2(i, j) * scale, params.x, ortho);
        if (w < 0.001f) continue;
        float n = pathAdaptive ? float(counts[uint(q.y) * raw.get_width() + uint(q.x)].count) : params.y;
        float4 tap = illumination(raw.read(uint2(q)), b.material.rgb, n);
        float y = pathLuma(tap.rgb);
        stats += w * float3(y, y * y, tap.a);
        weights += w;
    }
    float y = pathLuma(center.rgb);
    if (weights > 0) {
        stats /= weights;
        float deviation = sqrt(max(0.0f, stats.y - stats.x * stats.x));
        // Clip isolated, poorly sampled fireflies before they can masquerade as
        // bright edges. Well-supported highlights and emissive hits bypass this.
        if (weights > 3.5f && (samples == 1 || center.a > 0.16f * y * y)) {
            float limit = 3 * stats.x + 3 * deviation + 0.04f;
            if (y > limit) {
                float shrink = limit / y;
                center *= float4(float3(shrink), shrink * shrink);
            }
        }
        if (samples == 1) {
            // At one sample the temporal moment is zero. Infer local uncertainty
            // from compatible neighbors without including the center outlier.
            center.a = 0.55f * deviation * deviation + 0.09f * stats.x * stats.x;
        } else {
            center.a = mix(center.a, stats.z, 0.5f);
        }
    }
    outImage.write(center, p);
}

kernel void pathWavelet(texture2d<float, access::read> source [[texture(0)]],
                        texture2d<uint, access::read> geometry [[texture(1)]],
                        texture2d<float, access::read> material [[texture(2)]],
                        texture2d<float, access::write> outImage [[texture(3)]],
                        constant float4 &params [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    PathGuide a = readGuide(geometry, material, p);
    float4 center = source.read(p);
    if (a.depth == 0) {
        outImage.write(center, p);
        return;
    }
    int2 size(source.get_width(), source.get_height());
    float2 scale = float2(params.x, -params.x);
    bool ortho = params.w < 0;
    float3 rayAtCenter = ortho ? float3(0,0,1) : float3((float2(p) + 0.5f - 0.5f * float2(size)) * scale, 1);
    float footprint = params.x * sqrt(params.z);
    float support = mix(0.02f / params.z, 1.0f, a.material.w);
    float y = pathLuma(center.rgb);
    float3 value = center.rgb;
    float variance = center.a, weights = 1;
    for (int j = -1; j <= 1; ++j) for (int i = -1; i <= 1; ++i) {
        int2 offset = int2(i, j) * int(params.z);
        int2 q = int2(p) + offset;
        if ((i == 0 && j == 0) || any(q < 0) || any(q >= size)) continue;
        PathGuide b = readGuide(geometry, material, uint2(q));
        float w = guideWeight(a, b, rayAtCenter, float2(offset) * scale, footprint, ortho);
        if (w < 0.001f) continue;
        float4 tap = source.read(uint2(q));
        float l = pathLuma(tap.rgb);
        float sigma = 1.8f * sqrt(center.a + tap.a) + 0.025f * (y + l) + 0.001f;
        // Separable binomial kernel with holes, evaluated jointly so that each
        // tap sees both the geometric and radiometric edge tests.
        w *= support * ((i == 0 || j == 0) ? 0.5f : 0.25f) * exp2(-abs(l - y) / sigma);
        value += w * tap.rgb;
        variance += w * w * tap.a;
        weights += w;
    }
    value /= weights;
    variance /= weights * weights;
    if (params.w > 0 || params.w < -1) value *= a.material.rgb;
    outImage.write(float4(value, variance), p);
}
"""
#endif
