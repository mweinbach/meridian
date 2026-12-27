#if canImport(MetalKit)
import Foundation
import MetalKit

/// Standalone lazy MSL shaders for deterministic horizon-based GTAO and
/// optional depth-aware separable bilateral filtering.
let meridianAOSource = """
#include <metal_stdlib>
using namespace metal;

struct AOScreen {
    float4 clip [[position]];
    float2 uv;
};

struct AOUniforms {
    float4 u0, u1, u2, u3, u4, u5, u6, u7;
    uint4 i0, i1, i2, i3;
};

vertex AOScreen aoFullscreen(uint id [[vertex_id]]) {
    float2 p = float2(id == 1 ? 3 : -1, id == 2 ? 3 : -1);
    return {float4(p, 0, 1), p * float2(0.5f, -0.5f) + 0.5f};
}

inline float aoLinearDepth(depth2d<float> depth, int2 p, float2 invDepth) {
    float d = depth.read(uint2(p));
    if (d <= 0.0f) return 65504.0f;
    float value = fma(d, invDepth.x, invDepth.y);
    return invDepth.x < 0.0f ? value : 1.0f / value;
}

inline float3 aoViewDelta(depth2d<float> depth, int2 p, int2 offset, int2 size,
                          float z, float focal, float2 invDepth) {
    int2 q = clamp(p + offset, int2(0), size - 1);
    float qz = aoLinearDepth(depth, q, invDepth);
    float diff = qz - z;
    if (invDepth.x < 0.0f) return float3(float2(q - p) / focal, diff);
    float2 xy = (float2(p) + 0.5f - float2(size) * 0.5f) * diff + float2(q - p) * qz;
    return float3(xy / focal, diff);
}

inline float3 aoViewTangent(float3 a, float3 b, float eps) {
    if (abs(a.z + b.z) < eps) return b - a;
    return abs(a.z) < abs(b.z) ? -a : b;
}

inline float aoIGN(float2 p) {
    return fract(52.9829189f * fract(dot(p, float2(0.06711056f, 0.00583715f))));
}

inline float aoIntegrateArc(float h, float gamma, float cosG, float sinG) {
    return 0.25f * (-cos(2.0f * h - gamma) + cosG + 2.0f * h * sinG);
}

fragment float gtaoTrace(AOScreen in [[stage_in]],
                         texture2d<float> colorTex [[texture(0)]],
                         depth2d<float> depth [[texture(1)]],
                         constant AOUniforms &u [[buffer(0)]]) {
    int2 p = int2(in.clip.xy);
    int2 size = int2(colorTex.get_width(), colorTex.get_height());
    float focal = u.u0.x;
    float radius = u.u0.y;
    float strength = u.u0.z;
    float bias = u.u0.w;
    float falloff = u.u1.x;
    float2 invDepth = u.u1.yz;
    uint directions = u.i0.x;
    uint steps = u.i0.y;

    float z = aoLinearDepth(depth, p, invDepth);
    if (z <= 0.0001f || z >= 65000.0f || strength <= 0.0f) return 1.0f;

    float2 halfSize = float2(size) * 0.5f;
    float2 centered = float2(p) + 0.5f - halfSize;
    bool parallel = invDepth.x < 0.0f;
    float3 viewPos = float3(centered * ((parallel ? 1.0f : z) / focal), z);
    float3 V = parallel ? float3(0,0,-1) : normalize(-viewPos);

    int span = clamp(int(round(focal / 480.0f)), 1, 12);
    float3 l = aoViewDelta(depth, p, int2(-span, 0), size, z, focal, invDepth);
    float3 r = aoViewDelta(depth, p, int2(span, 0), size, z, focal, invDepth);
    float3 up = aoViewDelta(depth, p, int2(0, -span), size, z, focal, invDepth);
    float3 dn = aoViewDelta(depth, p, int2(0, span), size, z, focal, invDepth);
    float band = 0.0022f * z;
    float3 rawN = cross(aoViewTangent(up, dn, band), aoViewTangent(l, r, band));
    float rawLen2 = dot(rawN, rawN);
    float3 N = rawLen2 > 1e-12f ? (rawN * rsqrt(rawLen2)) : float3(0.0f, 0.0f, -1.0f);
    if (dot(N, V) < 0.0f) N = -N;

    float noiseSpatial = aoIGN(float2(p));
    float noiseOffset = aoIGN(float2(p) + float2(7.0f, 13.0f));
    float screenRadius = clamp(radius * focal / (parallel ? 1.0f : z), 2.0f, 256.0f);
    float stepPx = screenRadius / float(steps);
    float invRadius = 1.0f / radius;

    const float pi = 3.14159265f;
    const float halfPi = 1.57079633f;
    float visSum = 0.0f;
    float unoccSum = 0.0f;

    for (uint slice = 0u; slice < directions; ++slice) {
        float phi = (float(slice) + noiseSpatial) * (pi / float(directions));
        float2 omega = float2(cos(phi), sin(phi));
        float3 dirVec = float3(omega.x, omega.y, 0.0f);
        float3 orthoDir = dirVec - dot(dirVec, V) * V;
        float orthoLen = length(orthoDir);
        orthoDir = orthoLen > 1e-6f ? (orthoDir / orthoLen) : float3(1.0f, 0.0f, 0.0f);
        float3 axis = normalize(cross(orthoDir, V));
        float3 projN = N - axis * dot(N, axis);
        float projLen = length(projN);
        if (projLen < 1e-5f) continue;

        float cosGamma = clamp(dot(projN, V) / projLen, -1.0f, 1.0f);
        float gamma = (dot(projN, orthoDir) >= 0.0f ? 1.0f : -1.0f) * acos(cosGamma);
        float cosG = cos(gamma);
        float sinG = sin(gamma);
        float baseCos1 = cos(clamp(gamma + halfPi, 0.0f, pi));
        float baseCos2 = cos(clamp(-gamma + halfPi, 0.0f, pi));
        float maxCos1 = baseCos1;
        float maxCos2 = baseCos2;

        for (uint s = 0u; s < steps; ++s) {
            float sDist = max(1.0f, (float(s) + 0.1f + 0.8f * noiseOffset) * stepPx);
            int2 off1 = int2(round(omega * sDist));
            if (off1.x != 0 || off1.y != 0) {
                int2 q1 = clamp(p + off1, int2(0), size - 1);
                float qz1 = aoLinearDepth(depth, q1, invDepth);
                if (qz1 > 0.0001f && qz1 < 65000.0f) {
                    float2 dxy1 = (float2(q1) + 0.5f - halfSize) * qz1 - centered * z;
                    if (parallel) dxy1 = float2(q1 - p);
                    float3 delta1 = float3(dxy1 / focal, qz1 - z);
                    float d2 = dot(delta1, delta1);
                    if (d2 > 1e-10f) {
                        float dist = sqrt(d2);
                        float t = dist * invRadius;
                        if (t < 1.0f && dot(delta1, N) > 1e-4f * dist) {
                            float w = saturate(1.0f - powr(max(t, 0.0f), falloff));
                            float cosH = dot(delta1, V) / dist - bias;
                            maxCos1 = max(maxCos1, mix(baseCos1, cosH, w));
                        }
                    }
                }
                int2 q2 = clamp(p - off1, int2(0), size - 1);
                float qz2 = aoLinearDepth(depth, q2, invDepth);
                if (qz2 > 0.0001f && qz2 < 65000.0f) {
                    float2 dxy2 = (float2(q2) + 0.5f - halfSize) * qz2 - centered * z;
                    if (parallel) dxy2 = float2(q2 - p);
                    float3 delta2 = float3(dxy2 / focal, qz2 - z);
                    float d2 = dot(delta2, delta2);
                    if (d2 > 1e-10f) {
                        float dist = sqrt(d2);
                        float t = dist * invRadius;
                        if (t < 1.0f && dot(delta2, N) > 1e-4f * dist) {
                            float w = saturate(1.0f - powr(max(t, 0.0f), falloff));
                            float cosH = dot(delta2, V) / dist - bias;
                            maxCos2 = max(maxCos2, mix(baseCos2, cosH, w));
                        }
                    }
                }
            }
        }

        float h1 = gamma + min(acos(clamp(maxCos1, -1.0f, 1.0f)) - gamma, halfPi);
        float h2 = gamma + max(-acos(clamp(maxCos2, -1.0f, 1.0f)) - gamma, -halfPi);
        float arc = aoIntegrateArc(h1, gamma, cosG, sinG) + aoIntegrateArc(h2, gamma, cosG, sinG);
        float unocc = cosG + gamma * sinG;
        visSum += projLen * arc;
        unoccSum += projLen * unocc;
    }

    float ao = unoccSum > 1e-5f ? saturate(visSum / unoccSum) : 1.0f;
    if (colorTex.read(uint2(p)).a < 0.0f) ao = mix(1.0f, ao, 0.56f);
    return ao > 0.0f ? powr(ao, strength) : 0.0f;
}

fragment float gtaoBlur(AOScreen in [[stage_in]],
                        texture2d<float> aoTex [[texture(0)]],
                        depth2d<float> depth [[texture(1)]],
                        constant AOUniforms &u [[buffer(0)]]) {
    int2 p = int2(in.clip.xy);
    int2 size = int2(aoTex.get_width(), aoTex.get_height());
    float2 invDepth = u.u1.yz;
    bool vertical = u.i0.x != 0u;
    float center = aoTex.read(uint2(p)).r;
    float z = aoLinearDepth(depth, p, invDepth);
    if (z <= 0.0001f || z >= 65000.0f) return 1.0f;
    float depthScale = 1.0f / max(0.03f * z, 1e-4f);
    float sum = center;
    float wSum = 1.0f;
    for (int k = -3; k <= 3; ++k) {
        if (k == 0) continue;
        int2 q = vertical ? int2(p.x, clamp(p.y + k, 0, size.y - 1))
                          : int2(clamp(p.x + k, 0, size.x - 1), p.y);
        float qz = aoLinearDepth(depth, q, invDepth);
        if (qz <= 0.0001f || qz >= 65000.0f) continue;
        float ws = exp(-float(k * k) * (1.0f / 4.5f));
        float wd = exp(-abs(qz - z) * depthScale);
        float w = ws * wd;
        sum += aoTex.read(uint2(q)).r * w;
        wSum += w;
    }
    return saturate(sum / wSum);
}

fragment float4 gtaoApply(AOScreen in [[stage_in]],
                          texture2d<float> colorTex [[texture(0)]],
                          texture2d<float> aoTex [[texture(1)]]) {
    uint2 p = uint2(in.clip.xy);
    float4 c = colorTex.read(p);
    float ao = aoTex.read(p).r;
    return float4(c.rgb * ao, c.a);
}
"""

/// Lazily initialized GPU GTAO pass manager shared by `MetalRenderer` and `DirectMetalRenderer`.
final class MetalAO {
    private let device: any MTLDevice
    private let tracePipeline: any MTLRenderPipelineState
    private let blurPipeline: any MTLRenderPipelineState
    private let applyPipeline: any MTLRenderPipelineState
    private var aoA: (any MTLTexture)?
    private var aoB: (any MTLTexture)?
    private var output: (any MTLTexture)?

    var allocatedTextureCount: Int {
        [aoA, aoB, output].compactMap { $0 }.count
    }

    init(device: any MTLDevice, trace: any MTLRenderPipelineState,
         blur: any MTLRenderPipelineState, apply: any MTLRenderPipelineState) {
        self.device = device
        tracePipeline = trace
        blurPipeline = blur
        applyPipeline = apply
    }

    static func make(device: any MTLDevice) throws -> MetalAO {
        let library = try device.makeLibrary(source: meridianAOSource, options: nil)
        func pso(_ fragment: String, _ format: MTLPixelFormat) throws -> any MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.label = fragment
            desc.vertexFunction = library.makeFunction(name: "aoFullscreen")
            desc.fragmentFunction = library.makeFunction(name: fragment)
            desc.colorAttachments[0].pixelFormat = format
            return try device.makeRenderPipelineState(descriptor: desc)
        }
        return MetalAO(device: device, trace: try pso("gtaoTrace", .r16Float),
                       blur: try pso("gtaoBlur", .r16Float), apply: try pso("gtaoApply", .rgba16Float))
    }

    #if compiler(>=6.4) && canImport(MetalFX)
    @available(macOS 27.0, iOS 27.0, *)
    static func makeDirect(device: any MTLDevice, compiler: any MTL4Compiler) throws -> MetalAO {
        let options = MTLCompileOptions()
        options.languageVersion = .version4_1
        let libDesc = MTL4LibraryDescriptor()
        libDesc.name = "MeridianAO"
        libDesc.source = meridianAOSource
        libDesc.options = options
        let library = try compiler.makeLibrary(descriptor: libDesc)
        func pso(_ fragment: String, _ format: MTLPixelFormat) throws -> any MTLRenderPipelineState {
            func fn(_ name: String) -> MTL4LibraryFunctionDescriptor {
                let d = MTL4LibraryFunctionDescriptor()
                d.library = library
                d.name = name
                return d
            }
            let desc = MTL4RenderPipelineDescriptor()
            desc.label = fragment
            desc.vertexFunctionDescriptor = fn("aoFullscreen")
            desc.fragmentFunctionDescriptor = fn(fragment)
            desc.colorAttachments[0].pixelFormat = format
            return try compiler.makeRenderPipelineState(descriptor: desc)
        }
        return MetalAO(device: device, trace: try pso("gtaoTrace", .r16Float),
                       blur: try pso("gtaoBlur", .r16Float), apply: try pso("gtaoApply", .rgba16Float))
    }
    #endif

    static func uniformBudget(for settings: AmbientOcclusionSettings?) -> Int {
        guard let settings, settings.enabled, settings.strength > 0 else { return 0 }
        return settings.bilateral ? 4 : 2
    }

    func apply(color: any MTLTexture, depth: any MTLTexture, focal: Float, inverseDepth: V2,
               settings: AmbientOcclusionSettings, usage: MTLTextureUsage,
               draw: (MetalComposite.Pass) throws -> Void) throws -> any MTLTexture {
        guard settings.enabled, settings.strength > 0 else { return color }
        let w = color.width, h = color.height
        if aoA?.width != w || aoA?.height != h {
            aoA = try metalTarget(.r16Float, width: w, height: h, device: device, usage: .shaderRead)
        }
        var u = MetalComposite.Uniforms()
        u.u0 = V4(focal, settings.radius, settings.strength, settings.bias)
        u.u1 = V4(settings.falloff, inverseDepth.x, inverseDepth.y, 0)
        u.i0 = SIMD4<UInt32>(UInt32(settings.directions), UInt32(settings.steps), 0, 0)
        try draw(MetalComposite.Pass(pipeline: tracePipeline, target: aoA!,
                                     textures: [(color, 0), (depth, 1)], uniforms: u))
        if settings.bilateral {
            if aoB?.width != w || aoB?.height != h {
                aoB = try metalTarget(.r16Float, width: w, height: h, device: device, usage: .shaderRead)
            }
            var bu = MetalComposite.Uniforms()
            bu.u1 = V4(0, inverseDepth.x, inverseDepth.y, 0)
            bu.i0 = SIMD4<UInt32>(0, 0, 0, 0)
            try draw(MetalComposite.Pass(pipeline: blurPipeline, target: aoB!,
                                         textures: [(aoA!, 0), (depth, 1)], uniforms: bu))
            bu.i0.x = 1
            try draw(MetalComposite.Pass(pipeline: blurPipeline, target: aoA!,
                                         textures: [(aoB!, 0), (depth, 1)], uniforms: bu))
        } else {
            aoB = nil
        }
        if output?.width != w || output?.height != h || output?.usage.contains(usage) != true {
            output = try metalTarget(.rgba16Float, width: w, height: h, device: device,
                                     usage: usage.union(.shaderRead))
        }
        try draw(MetalComposite.Pass(pipeline: applyPipeline, target: output!,
                                     textures: [(color, 0), (aoA!, 1)], uniforms: MetalComposite.Uniforms()))
        return output!
    }
}
#endif
