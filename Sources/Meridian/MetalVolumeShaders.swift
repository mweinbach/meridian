#if canImport(MetalKit)
import Foundation
import Metal

/// GPU uniform block for one `RenderVolume` (8 x float4 = 128 bytes, 16-byte aligned).
struct VolumeParamsGPU: BitwiseCopyable, Sendable {
    var w2l0: V4
    var w2l1: V4
    var w2l2: V4
    var gridAndStep: V4      // (nx, ny, nz, stepSize)
    var albedoAndScale: V4   // (r, g, b, densityScale)
    var tintAndEmit: V4      // (tint.r, tint.g, tint.b, emissionStrength)
    var tempAndAmbient: V4   // (minK, maxK, anisotropy, ambientDensity)
    var noiseAndFlags: V4    // (noiseAmount, noiseScale, 0 fog / 1 dense / 2 bricks, marchStepLimit)

    static let zero = VolumeParamsGPU(
        w2l0: .zero, w2l1: .zero, w2l2: .zero, gridAndStep: .zero,
        albedoAndScale: .zero, tintAndEmit: .zero, tempAndAmbient: .zero, noiseAndFlags: .zero
    )

    init(
        w2l0: V4, w2l1: V4, w2l2: V4, gridAndStep: V4,
        albedoAndScale: V4, tintAndEmit: V4, tempAndAmbient: V4, noiseAndFlags: V4
    ) {
        self.w2l0 = w2l0; self.w2l1 = w2l1; self.w2l2 = w2l2; self.gridAndStep = gridAndStep
        self.albedoAndScale = albedoAndScale; self.tintAndEmit = tintAndEmit
        self.tempAndAmbient = tempAndAmbient; self.noiseAndFlags = noiseAndFlags
    }

    init(_ vol: RenderVolume, hasGrid: Bool) {
        w2l0 = vol.worldToLocal.r0
        w2l1 = vol.worldToLocal.r1
        w2l2 = vol.worldToLocal.r2
        gridAndStep = V4(Float(vol.nx), Float(vol.ny), Float(vol.nz), vol.stepSize)
        albedoAndScale = V4(vol.color.x, vol.color.y, vol.color.z, vol.densityScale)
        tintAndEmit = V4(vol.blackbodyTint.x, vol.blackbodyTint.y, vol.blackbodyTint.z, vol.emissionStrength)
        tempAndAmbient = V4(vol.minKelvin, vol.maxKelvin, vol.anisotropy, vol.ambientDensity)
        noiseAndFlags = V4(vol.noiseAmount, vol.noiseScale, hasGrid ? 1.0 : 0.0, Float(vol.marchStepLimit))
    }
}

/// GPU uniform batch holding up to 8 active volumes (1040 bytes).
struct VolumeBatchGPU: BitwiseCopyable, Sendable {
    var header: SIMD4<UInt32>
    var v0, v1, v2, v3, v4, v5, v6, v7: VolumeParamsGPU

    init() {
        header = .zero
        v0 = .zero; v1 = .zero; v2 = .zero; v3 = .zero
        v4 = .zero; v5 = .zero; v6 = .zero; v7 = .zero
    }

    mutating func set(_ index: Int, _ value: VolumeParamsGPU) {
        switch index {
        case 0: v0 = value
        case 1: v1 = value
        case 2: v2 = value
        case 3: v3 = value
        case 4: v4 = value
        case 5: v5 = value
        case 6: v6 = value
        case 7: v7 = value
        default: break
        }
    }
}

/// Lazy 3D `.rg16Float` texture cache keyed by `(RenderVolume.id, revision)`.
/// Allocates zero GPU textures until a frame actually contains volumes.
final class MetalVolumeCache {
    private struct Entry {
        let revision: UInt64
        weak var storage: RenderVolumeStorage?
        let sparse: Bool
        let texture: any MTLTexture
    }

    private var entries: [String: Entry] = [:]
    private var dummy: (any MTLTexture)?
    private var rasterPipeline: (any MTLRenderPipelineState)?
    private var shadowLibraries: [String: any MTLLibrary] = [:]
    private var shadowPipelines: [String: any MTLRenderPipelineState] = [:]

    func releaseAll() {
        entries.removeAll()
        dummy = nil
    }

    private func makeDummy(device: any MTLDevice) throws -> any MTLTexture {
        if let dummy { return dummy }
        let tex = try make3DTexture(device: device, nx: 1, ny: 1, nz: 1, data: [0, 0])
        dummy = tex
        return tex
    }

    private func make3DTexture(device: any MTLDevice, nx: Int, ny: Int, nz: Int, data: [UInt16]) throws -> any MTLTexture {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rg16Float
        desc.width = nx
        desc.height = ny
        desc.depth = nz
        desc.mipmapLevelCount = 1
        desc.usage = .shaderRead
        #if os(macOS)
        desc.storageMode = device.hasUnifiedMemory ? .shared : .managed
        #else
        desc.storageMode = .shared
        #endif
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalFailure("Cannot allocate 3D smoke volume texture (\(nx)x\(ny)x\(nz))")
        }
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            tex.replace(
                region: MTLRegionMake3D(0, 0, 0, nx, ny, nz),
                mipmapLevel: 0,
                slice: 0,
                withBytes: ptr,
                bytesPerRow: nx * 4,
                bytesPerImage: nx * ny * 4
            )
        }
        return tex
    }

    func prepare(_ volumes: [RenderVolume], device: any MTLDevice) throws -> (batch: VolumeBatchGPU, textures: [any MTLTexture]) {
        let fallback = try makeDummy(device: device)
        let count = min(volumes.count, SmokeVolume.maximumActiveVolumes)
        var batch = VolumeBatchGPU()
        batch.header = SIMD4<UInt32>(UInt32(count), 0, 0, 0)
        var textures = [any MTLTexture](repeating: fallback, count: SmokeVolume.maximumActiveVolumes)
        var seen = Set<String>()
        seen.reserveCapacity(count)

        for i in 0..<count {
            let vol = volumes[i]
            let hasGrid = vol.storage.gridNX > 1 || vol.storage.gridNY > 1 || vol.storage.gridNZ > 1 || vol.revision != 0
            var params = VolumeParamsGPU(vol, hasGrid: hasGrid)
            batch.set(i, params)
            guard hasGrid else { continue }
            seen.insert(vol.id)
            // A seek or reset can reuse a revision with different grid contents.
            if entries[vol.id]?.storage !== vol.storage || entries[vol.id]?.revision != vol.revision {
                let atlas = SmokeBrickAtlas(vol.storage)
                let tex = try make3DTexture(device: device, nx: atlas?.width ?? vol.storage.gridNX,
                                           ny: atlas?.height ?? vol.storage.gridNY, nz: atlas?.depth ?? vol.storage.gridNZ,
                                           data: atlas?.data ?? vol.storage.data)
                entries[vol.id] = Entry(revision: vol.revision, storage: vol.storage, sparse: atlas != nil, texture: tex)
            }
            let entry = entries[vol.id]!
            if entry.sparse {
                params.noiseAndFlags.z = 2
                batch.set(i, params)
            }
            textures[i] = entry.texture
        }
        if entries.count != seen.count {
            entries = entries.filter { seen.contains($0.key) }
        }
        return (batch, textures)
    }

    func pipeline(device: any MTLDevice) throws -> any MTLRenderPipelineState {
        if let rasterPipeline { return rasterPipeline }
        let library = try device.makeLibrary(source: meridianVolumeRasterSource, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.label = "smokeVolumes"
        desc.vertexFunction = library.makeFunction(name: "fullscreen")
        desc.fragmentFunction = library.makeFunction(name: "smokeVolumeFragment")
        desc.colorAttachments[0].pixelFormat = .rgba16Float
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].rgbBlendOperation = .add
        desc.colorAttachments[0].writeMask = [.red, .green, .blue]
        let state = try device.makeRenderPipelineState(descriptor: desc)
        rasterPipeline = state
        return state
    }

    private static func shadowSurfaceSpec(variant: Int, lit: Bool, area: Bool)
        -> (libKey: String, vertex: String, fragment: String, source: () -> String) {
        let effectiveLit = variant == 5 ? false : lit
        let prefix = effectiveLit ? "surfaceLit" : "surface"
        if variant == 4 {
            if area {
                return ("pbrAreaVol", "geometry", prefix + "PrincipledArea", {
                    meridianMetalHead + meridianVolumeShadowSource + meridianAreaLightMath
                        + meridianPrincipledRaster(area: true, volumes: true)
                        + meridianPrincipledFragment(emitters: false, area: true, volumes: true)
                        + meridianPrincipledFragment(emitters: true, area: true, volumes: true)
                })
            }
            return ("pbrVol", "geometry", prefix + "Principled", {
                meridianMetalHead + meridianVolumeShadowSource
                    + meridianPrincipledRaster(area: false, volumes: true)
                    + meridianPrincipledFragment(emitters: false, volumes: true)
                    + meridianPrincipledFragment(emitters: true, volumes: true)
            })
        }
        if variant == 1 {
            return ("boxedVol", "geometry", prefix + "Boxed", {
                meridianMetalHead + meridianVolumeShadowSource + meridianBoxShader + meridianBoxSurfaceShader
                    + meridianSurfaceShader(emitters: false, boxed: true, volumes: true) + meridianFinishShader(emitters: false, volumes: true)
                    + meridianSurfaceShader(emitters: true, boxed: true, volumes: true) + meridianFinishShader(emitters: true, volumes: true)
            })
        }
        if variant == 2 {
            return ("forkedVol", "geometryForked", prefix + "Forked", {
                meridianMetalHead + meridianVolumeShadowSource + meridianForkSurfaceShader
                    + meridianSurfaceShader(emitters: false, forked: true, volumes: true) + meridianFinishShader(emitters: false, volumes: true)
                    + meridianSurfaceShader(emitters: true, forked: true, volumes: true) + meridianFinishShader(emitters: true, volumes: true)
            })
        }
        if variant == 3 {
            return ("facetedVol", "geometry", prefix + "Faceted", {
                meridianMetalHead + meridianVolumeShadowSource
                    + meridianSurfaceShader(emitters: false, faceted: true, volumes: true) + meridianFinishShader(emitters: false, volumes: true)
                    + meridianSurfaceShader(emitters: true, faceted: true, volumes: true) + meridianFinishShader(emitters: true, volumes: true)
            })
        }
        if area || variant == 5 {
            return ("areaVol", "geometry", prefix + "Area", {
                meridianMetalHead + meridianVolumeShadowSource + meridianAreaLightMath
                    + meridianSurfaceShader(emitters: false, area: true, volumes: true) + meridianFinishShader(emitters: false, area: true, volumes: true)
                    + meridianSurfaceShader(emitters: true, area: true, volumes: true) + meridianFinishShader(emitters: true, area: true, volumes: true)
            })
        }
        return ("plainVol", "geometry", prefix, {
            meridianMetalHead + meridianVolumeShadowSource
                + meridianSurfaceShader(emitters: false, volumes: true) + meridianFinishShader(emitters: false, volumes: true)
                + meridianSurfaceShader(emitters: true, volumes: true) + meridianFinishShader(emitters: true, volumes: true)
        })
    }

    func surfacePipeline(variant: Int, lit: Bool, area: Bool, device: any MTLDevice) throws -> any MTLRenderPipelineState {
        let spec = Self.shadowSurfaceSpec(variant: variant, lit: lit, area: area)
        let key = "\(spec.libKey):\(spec.fragment)"
        if let cached = shadowPipelines[key] { return cached }
        let lib: any MTLLibrary
        if let existing = shadowLibraries[spec.libKey] {
            lib = existing
        } else {
            lib = try device.makeLibrary(source: spec.source(), options: nil)
            shadowLibraries[spec.libKey] = lib
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.label = "\(spec.fragment)Vol"
        desc.vertexFunction = lib.makeFunction(name: spec.vertex)
        desc.fragmentFunction = lib.makeFunction(name: spec.fragment)
        desc.vertexDescriptor = MetalMesh.descriptor()
        desc.colorAttachments[0].pixelFormat = .rgba16Float
        desc.depthAttachmentPixelFormat = .depth32Float
        let state = try device.makeRenderPipelineState(descriptor: desc)
        shadowPipelines[key] = state
        return state
    }

    #if compiler(>=6.4) && canImport(MetalFX)
    @available(macOS 27.0, iOS 27.0, *)
    func directSurfacePipeline(variant: Int, lit: Bool, area: Bool, compiler: any MTL4Compiler) throws -> any MTLRenderPipelineState {
        let spec = Self.shadowSurfaceSpec(variant: variant, lit: lit, area: area)
        let key = "\(spec.libKey):\(spec.fragment)"
        if let cached = shadowPipelines[key] { return cached }
        let lib: any MTLLibrary
        if let existing = shadowLibraries[spec.libKey] {
            lib = existing
        } else {
            let options = MTLCompileOptions()
            options.languageVersion = .version4_1
            let libDesc = MTL4LibraryDescriptor()
            libDesc.name = "Meridian \(spec.libKey)"
            libDesc.source = spec.source()
            libDesc.options = options
            lib = try compiler.makeLibrary(descriptor: libDesc)
            shadowLibraries[spec.libKey] = lib
        }
        func fn(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let d = MTL4LibraryFunctionDescriptor()
            d.library = lib
            d.name = name
            return d
        }
        let desc = MTL4RenderPipelineDescriptor()
        desc.label = "\(spec.fragment)Vol"
        desc.vertexFunctionDescriptor = fn(spec.vertex)
        desc.fragmentFunctionDescriptor = fn(spec.fragment)
        desc.vertexDescriptor = MetalMesh.descriptor()
        desc.colorAttachments[0].pixelFormat = .rgba16Float
        let state = try compiler.makeRenderPipelineState(descriptor: desc)
        shadowPipelines[key] = state
        return state
    }

    @available(macOS 27.0, iOS 27.0, *)
    func directPipeline(compiler: any MTL4Compiler) throws -> any MTLRenderPipelineState {
        if let rasterPipeline { return rasterPipeline }
        let options = MTLCompileOptions()
        options.languageVersion = .version4_1
        let libDesc = MTL4LibraryDescriptor()
        libDesc.name = "Meridian smoke volumes"
        libDesc.source = meridianVolumeRasterSource
        libDesc.options = options
        let library = try compiler.makeLibrary(descriptor: libDesc)
        func fn(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let d = MTL4LibraryFunctionDescriptor()
            d.library = library
            d.name = name
            return d
        }
        let desc = MTL4RenderPipelineDescriptor()
        desc.label = "smokeVolumes"
        desc.vertexFunctionDescriptor = fn("fullscreen")
        desc.fragmentFunctionDescriptor = fn("smokeVolumeFragment")
        desc.colorAttachments[0].pixelFormat = .rgba16Float
        desc.colorAttachments[0].blendingState = .enabled
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].rgbBlendOperation = .add
        desc.colorAttachments[0].writeMask = [.red, .green, .blue]
        let state = try compiler.makeRenderPipelineState(descriptor: desc)
        rasterPipeline = state
        return state
    }
    #endif
}

/// Compact volume sampling and Beer-Lambert transmittance helper shared by raster shadow
/// receivers (`buffer(6)`, `texture(19..26)`) and path-tracer shadow rays.
let meridianVolumeShadowSource = """
struct VolumeParams {
    float4 w2l0, w2l1, w2l2;
    float4 gridAndStep;
    float4 albedoAndScale;
    float4 tintAndEmit;
    float4 tempAndAmbient;
    float4 noiseAndFlags;
};
struct VolumeBatch {
    uint4 header;
    VolumeParams items[8];
};

float volHash3(int3 p, uint seed) {
    uint h = as_type<uint>(p.x) * 0x27d4eb2du;
    h ^= as_type<uint>(p.y) * 0x165667b1u;
    h ^= as_type<uint>(p.z) * 0x9e3779b9u;
    h ^= seed * 0x85ebca6bu;
    h = (h ^ (h >> 15)) * 0x2c1b3c6du;
    h = (h ^ (h >> 12)) * 0x297a2d39u;
    h ^= h >> 15;
    return float(h & 0x00FFFFFFu) * (1.0f / 16777215.0f);
}
float volNoise3(float3 p, uint seed) {
    float3 fp = floor(p);
    int3 ip = int3(fp);
    float3 t = p - fp;
    float3 u = t * t * (3.0f - 2.0f * t);
    float c000 = volHash3(ip + int3(0,0,0), seed);
    float c100 = volHash3(ip + int3(1,0,0), seed);
    float c010 = volHash3(ip + int3(0,1,0), seed);
    float c110 = volHash3(ip + int3(1,1,0), seed);
    float c001 = volHash3(ip + int3(0,0,1), seed);
    float c101 = volHash3(ip + int3(1,0,1), seed);
    float c011 = volHash3(ip + int3(0,1,1), seed);
    float c111 = volHash3(ip + int3(1,1,1), seed);
    float x00 = mix(c000, c100, u.x);
    float x10 = mix(c010, c110, u.x);
    float x01 = mix(c001, c101, u.x);
    float x11 = mix(c011, c111, u.x);
    return mix(mix(x00, x10, u.y), mix(x01, x11, u.y), u.z);
}
float volFbm3(float3 p) {
    float a = volNoise3(p, 17u);
    float b = volNoise3(p * 2.03f + float3(13.7f, 29.1f, 7.3f), 53u);
    float c = volNoise3(p * 4.07f + float3(41.2f, 5.9f, 63.8f), 97u);
    return a * 0.58f + b * 0.28f + c * 0.14f;
}
float3 volTransformPoint(constant VolumeParams &v, float3 p) {
    return float3(dot(v.w2l0.xyz, p) + v.w2l0.w,
                  dot(v.w2l1.xyz, p) + v.w2l1.w,
                  dot(v.w2l2.xyz, p) + v.w2l2.w);
}
float3 volTransformVector(constant VolumeParams &v, float3 d) {
    return float3(dot(v.w2l0.xyz, d),
                  dot(v.w2l1.xyz, d),
                  dot(v.w2l2.xyz, d));
}
float3 volSafeInv(float3 d) {
    return float3(abs(d.x) > 1e-8f ? 1.0f / d.x : (d.x >= 0.0f ? 1e8f : -1e8f),
                  abs(d.y) > 1e-8f ? 1.0f / d.y : (d.y >= 0.0f ? 1e8f : -1e8f),
                  abs(d.z) > 1e-8f ? 1.0f / d.z : (d.z >= 0.0f ? 1e8f : -1e8f));
}
float2 volIntersectBox(float3 o, float3 invD) {
    float3 t0 = (float3(0.0f) - o) * invD;
    float3 t1 = (float3(1.0f) - o) * invD;
    float3 tmin = min(t0, t1);
    float3 tmax = max(t0, t1);
    return float2(max(tmin.x, max(tmin.y, tmin.z)), min(tmax.x, min(tmax.y, tmax.z)));
}
// Page table and 10^3 halo tiles share a single texture. Use the nominal
// grid for all distances so dense and sparse marching have the same phase.
float3 volAtlasUVW(constant VolumeParams &v, texture3d<float> tex, float3 uvw) {
    uint3 dims = (uint3(v.gridAndStep.xyz) + 7u) / 8u;
    float3 p = uvw * v.gridAndStep.xyz;
    uint3 b = min(uint3(max(float3(0.0f), p)) / 8u, dims - 1u);
    uint w = tex.get_width(), h = tex.get_height(), plane = w * h;
    uint index = (b.z * dims.y + b.y) * dims.x + b.x;
    uint2 entry = uint2(tex.read(uint3(index % w, (index / w) % h, index / plane)).rg);
    if (entry.x == 0u) return float3(-1.0f);
    uint slot = entry.x - 1u + entry.y * 1024u;
    uint header = (dims.x * dims.y * dims.z + plane - 1u) / plane;
    uint3 tile = uint3(slot % (w / 10u), (slot / (w / 10u)) % (h / 10u), slot / (plane / 100u));
    float3 base = float3(tile * 10u + uint3(1u, 1u, header + 1u));
    return (base + (p - float3(b * 8u))) / float3(w, h, tex.get_depth());
}
float2 volSample(constant VolumeParams &v, texture3d<float> tex, sampler s, float3 uvw) {
    if (any(uvw < 0.0f) || any(uvw > 1.0f)) return float2(0.0f);
    float2 dt = float2(0.0f);
    if (v.noiseAndFlags.z > 0.5f) {
        float3 coord = v.noiseAndFlags.z > 1.5f ? volAtlasUVW(v, tex, uvw) : uvw;
        if (coord.x >= 0.0f) dt = max(float2(0.0f), tex.sample(s, coord, level(0.0f)).rg);
    }
    float amb = v.tempAndAmbient.w;
    if (amb > 0.0f) {
        float amt = v.noiseAndFlags.x;
        if (amt > 0.0f) {
            float rawN = volFbm3(uvw * v.noiseAndFlags.y);
            float n = smoothstep(0.28f, 0.72f, rawN);
            dt.x += amb * mix(1.0f, n, amt);
        } else {
            dt.x += amb;
        }
    }
    return dt;
}
__attribute__((noinline))
float volumeTransmittance(float3 origin, float3 dir, float tMin, float tMax,
                          constant VolumeBatch &batch, array<texture3d<float>, 8> textures) {
    uint count = min(batch.header.x, 8u);
    float clampedMax = min(tMax, 1e20f);
    if (count == 0u || clampedMax <= tMin) return 1.0f;
    constexpr sampler volSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float trans = 1.0f;
    for (uint i = 0u; i < count; ++i) {
        float3 oL = volTransformPoint(batch.items[i], origin);
        float3 dL = volTransformVector(batch.items[i], dir);
        float2 span = volIntersectBox(oL, volSafeInv(dL));
        float enter = max(tMin, span.x);
        float exit = min(clampedMax, span.y);
        if (exit <= enter + 1e-5f) continue;
        float ds = (exit - enter) * (1.0f / 16.0f);
        float densScale = batch.items[i].albedoAndScale.w;
        float opt = 0.0f;
        for (int s = 0; s < 16; ++s) {
            float t = enter + (float(s) + 0.5f) * ds;
            float d = volSample(batch.items[i], textures[i], volSampler, oL + dL * t).x;
            opt += d * densScale * ds;
            if (opt >= 5.30f) break;
        }
        if (opt > 0.0f) {
            trans *= exp(-opt);
            if (trans < 0.005f) break;
        }
    }
    return trans;
}
"""

/// Shared Metal volume structs, noise, blackbody, HG phase, and raymarch integrator.
/// Mirrors `SoftwareVolumes.swift`.
let meridianVolumeCommonSource = meridianVolumeShadowSource + """
float volHenyeyGreenstein(float cosTheta, float g) {
    float gc = clamp(g, -0.9f, 0.9f);
    float g2 = gc * gc;
    float denom = max(1e-4f, 1.0f + g2 - 2.0f * gc * cosTheta);
    return (1.0f - g2) / (4.0f * M_PI_F * denom * sqrt(denom));
}
float3 volBlackbody(float temp, float minK, float maxK, float strength, float3 tint) {
    if (strength <= 0.0f || temp <= 0.04f) return float3(0.0f);
    float fade = smoothstep(0.04f, 0.26f, temp);
    float kelvin = clamp(mix(minK, maxK, saturate(temp)), 800.0f, 6500.0f);
    float t = kelvin * 0.01f;
    float rS = 1.0f;
    float gS = saturate(0.39008158f * log(t) - 0.63184144f);
    float bS = t <= 19.0f ? 0.0f : saturate(0.54320679f * log(t - 10.0f) - 1.19625409f);
    float r = rS * rS;
    float g = gS * gS * (0.2f + 0.8f * gS);
    float b = bS * bS * (0.2f + 0.8f * bS);
    float ct = min(2.0f, temp);
    return float3(r, g, b) * tint * (fade * ct * ct * strength * 0.25f);
}
float4 volMarchOne(constant VolumeParams &v, texture3d<float> tex,
                   float3 origin, float3 dir, float tEnter, float tExit,
                   float jitter, float fullSpan, constant Frame &f, float3 skyUp, float3 skyDown) {
    constexpr sampler volSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 oL = volTransformPoint(v, origin);
    float3 dL = volTransformVector(v, dir);
    float voxelRate = max(1e-5f, length(dL * v.gridAndStep.xyz));
    float span = tExit - tEnter;
    float ds = v.gridAndStep.w / voxelRate;
    int steps = int(ceil(span / max(1e-5f, ds)));
    int maxSteps = int(v.noiseAndFlags.w);
    bool fullSteps = fullSpan > 0.0f;
    if (fullSteps) maxSteps = max(1, int(float(maxSteps) * span / fullSpan));
    if (steps > maxSteps) {
        steps = maxSteps;
        ds = span / float(steps);
    }
    if (steps <= 0) return float4(0.0f, 0.0f, 0.0f, 1.0f);
    if (fullSteps) ds = span / float(steps);

    float densScale = v.albedoAndScale.w;
    float3 albedo = v.albedoAndScale.rgb;
    float3 tint = v.tintAndEmit.rgb;
    float emitStr = v.tintAndEmit.w;
    float minK = v.tempAndAmbient.x;
    float maxK = v.tempAndAmbient.y;
    float aniso = v.tempAndAmbient.z;

    float3 sunDir = f.sun.xyz;
    float3 sunColor = f.radiance.rgb;
    bool hasSun = any(sunColor > 0.0f);
    float cosTheta = dot(dir, sunDir);
    float phaseSun0 = volHenyeyGreenstein(cosTheta, aniso);
    float phaseSun1 = volHenyeyGreenstein(cosTheta, aniso * 0.35f);
    float phaseSun2 = 1.0f / (4.0f * M_PI_F);
    float3 sunLocal = volTransformVector(v, sunDir);
    float3 sunInv = volSafeInv(sunLocal);
    uint lightCount = min(uint(f.effects.w), 4u);

    float3 accum = float3(0.0f);
    float trans = 1.0f;
    float t = tEnter + clamp(jitter, 0.0f, 0.999f) * ds;

    for (int i = 0; i < steps; ++i) {
        if (t >= tExit || trans < 1e-3f) break;
        float stepLen = fullSteps ? ds : min(ds, tExit - t);
        float3 uvw = oL + dL * t;
        float2 dt;
        if (v.noiseAndFlags.z > 1.5f && v.tempAndAmbient.w == 0.0f) {
            float3 coord = volAtlasUVW(v, tex, saturate(uvw));
            if (coord.x < 0.0f) {
                // Visit the first regular sample at or immediately before
                // the next brick boundary. A parallel axis has no crossing.
                float3 p = saturate(uvw) * v.gridAndStep.xyz;
                float3 delta = dL * v.gridAndStep.xyz * ds;
                float3 edge = (floor(p / 8.0f) + step(float3(0.0f), delta)) * 8.0f;
                float3 reach = select((edge - p) / delta, float3(1e6f), abs(delta) < 1e-8f);
                int skip = clamp(int(min(512.0f, min(reach.x, min(reach.y, reach.z)))), 1, steps - i);
                i += skip - 1;
                t += ds * float(skip);
                continue;
            }
            dt = max(float2(0.0f), tex.sample(volSampler, coord, level(0.0f)).rg);
        } else {
            dt = volSample(v, tex, volSampler, uvw);
        }
        float sigmaT = dt.x * densScale;
        bool hasEmit = emitStr > 0.0f && dt.y > 0.04f;
        if (sigmaT > 1e-4f || hasEmit) {
            float3 inScatter = float3(0.0f);
            if (sigmaT > 1e-4f) {
                float upD = volSample(v, tex, volSampler, uvw + float3(0.0f, 0.09f, 0.0f)).x;
                float skyAO = exp(-upD * densScale * 0.22f);
                float hGrad = saturate(uvw.y * 0.7f + 0.3f);
                inScatter += mix(skyDown, skyUp, hGrad) * (skyAO * 0.75f);

                if (hasSun) {
                    float sSpan = max(0.0f, volIntersectBox(uvw, sunInv).y);
                    float opt = 0.0f;
                    if (sSpan > 1e-4f) {
                        float baseStep = sSpan / 8.0f;
                        for (int s = 0; s < 8; ++s) {
                            float frac = (float(s) + 0.5f) / 8.0f;
                            float st = sSpan * frac * frac;
                            float wStep = baseStep * (2.0f * frac);
                            opt += volSample(v, tex, volSampler, uvw + sunLocal * st).x * densScale * wStep;
                        }
                    }
                    float ms0 = exp(-opt) * phaseSun0;
                    float ms1 = 0.55f * exp(-opt * 0.30f) * phaseSun1;
                    float ms2 = 0.35f * exp(-opt * 0.08f) * phaseSun2;
                    float3 scatter = (float3(ms0) + albedo * ms1 + albedo * albedo * ms2) * 3.5f;
                    inScatter += sunColor * scatter;
                }

                if (lightCount > 0u) {
                    float3 worldP = origin + dir * t;
                    for (uint li = 0u; li < lightCount; ++li) {
                        float4 lp = f.lights[li].position;
                        float3 delta = lp.xyz - worldP;
                        float d2 = dot(delta, delta);
                        float fade = 1.0f - saturate(d2 * lp.w);
                        if (fade <= 0.0f || d2 < 1e-10f) continue;
                        float3 lDir = delta * rsqrt(d2);
                        float lPhase = volHenyeyGreenstein(dot(dir, lDir), aniso * 0.5f);
                        float atten = fade * fade / max(0.04f, d2);
                        inScatter += f.lights[li].power.rgb * (atten * lPhase);
                    }
                }
            }
            float3 emit = hasEmit ? volBlackbody(dt.y, minK, maxK, emitStr, tint) : float3(0.0f);
            float stepT = exp(-sigmaT * stepLen);
            float integ = sigmaT > 1e-5f ? (1.0f - stepT) / sigmaT : stepLen;
            accum += (albedo * (sigmaT * inScatter) + emit) * (trans * integ);
            trans *= stepT;
        }
        t += ds;
    }
    return float4(min(accum, float3(65504.0f)), trans);
}

// Returns float4(inScatteredRadiance, transmittance).
float4 integrateVolumes(float3 origin, float3 dir, float tMin, float tMax, float jitter,
                        constant Frame &f, constant VolumeBatch &batch,
                        array<texture3d<float>, 8> textures) {
    uint count = min(batch.header.x, 8u);
    if (count == 0u || tMax <= tMin) return float4(0.0f, 0.0f, 0.0f, 1.0f);
    uint hitIdx[8];
    float hitEnter[8];
    float hitExit[8];
    uint hitCount = 0u;
    for (uint i = 0u; i < count; ++i) {
        float3 oL = volTransformPoint(batch.items[i], origin);
        float3 dL = volTransformVector(batch.items[i], dir);
        float2 span = volIntersectBox(oL, volSafeInv(dL));
        float enter = max(tMin, span.x);
        float exit = min(tMax, span.y);
        if (exit > enter + 1e-5f) {
            uint pos = hitCount;
            while (pos > 0u && hitEnter[pos - 1u] > enter) {
                hitIdx[pos] = hitIdx[pos - 1u];
                hitEnter[pos] = hitEnter[pos - 1u];
                hitExit[pos] = hitExit[pos - 1u];
                --pos;
            }
            hitIdx[pos] = i;
            hitEnter[pos] = enter;
            hitExit[pos] = exit;
            ++hitCount;
        }
    }
    if (hitCount == 0u) return float4(0.0f, 0.0f, 0.0f, 1.0f);
    float maxSun = max(f.radiance.x, max(f.radiance.y, f.radiance.z));
    float skyScale = f.probeGain.w >= 0.0f ? 1.0f : clamp(maxSun * 0.6f, 0.06f, 1.0f);
    float3 rawSky;
    if (f.probeGain.w >= 0.0f) {
        rawSky = mix(probeDiffuse(unit(float3(0.4f, 0.12f, 0.9f)), f),
                     probeDiffuse(float3(0.0f, 1.0f, 0.0f), f), 0.35f);
    } else {
        float day = smoothstep(0.0f, 0.40f, f.sun.y);
        float3 hDir = unit(float3(0.4f, 0.12f, 0.9f));
        float3 horizon = skylight(hDir, saturate(dot(hDir, f.sun.xyz)), day);
        float3 zenith = skylight(float3(0.0f, 1.0f, 0.0f), saturate(f.sun.y), day);
        rawSky = mix(horizon, zenith, 0.35f);
    }
    float3 skyUp = max(float3(0.04f), rawSky * skyScale);
    float3 skyDown = max(float3(0.02f), skyUp * float3(0.45f, 0.44f, 0.40f));
    float3 accum = float3(0.0f);
    float trans = 1.0f;
    // Co-extensive media share an optical path, independent of entity order.
    float start = hitEnter[0];
    for (uint segment = 0u; segment < hitCount * 2u; ++segment) {
        if (trans < 1e-3f) break;
        float end = tMax;
        uint activeCount = 0u;
        for (uint h = 0u; h < hitCount; ++h) {
            if (hitEnter[h] > start) end = min(end, hitEnter[h]);
            else if (hitExit[h] > start) { end = min(end, hitExit[h]); ++activeCount; }
        }
        if (end <= start) break;
        float3 light = float3(0.0f);
        float tr = 1.0f;
        for (uint h = 0u; h < hitCount; ++h) {
            if (hitEnter[h] > start || hitExit[h] <= start) continue;
            uint vi = hitIdx[h];
            float fullSpan = hitCount > 1u ? hitExit[h] - hitEnter[h] : 0.0f;
            float4 r = volMarchOne(batch.items[vi], textures[vi], origin, dir, start, end, jitter, fullSpan, f, skyUp, skyDown);
            float invEscape = activeCount > 1u && r.a <= 0.9999f ? -log(max(1e-8f, r.a)) / (1.0f - r.a) : 1.0f;
            light += r.rgb * invEscape;
            tr *= r.a;
        }
        if (activeCount > 1u && tr <= 0.9999f) light *= (1.0f - tr) / -log(max(1e-8f, tr));
        accum += light * trans;
        trans *= tr;
        start = end;
    }
    return float4(accum, trans);
}
"""

/// Standalone Metal shader source for the raster smoke/fire/fog pass (Metal 3 & Metal 4).
let meridianVolumeRasterSource = meridianMetalHead + meridianVolumeCommonSource + """
float volInterleavedNoise(float2 xy) {
    return fract(52.9829189f * fract(dot(xy, float2(0.06711056f, 0.00583715f))));
}
fragment float4 smokeVolumeFragment(Screen in [[stage_in]],
                                    constant Frame &f [[buffer(0)]],
                                    constant VolumeBatch &batch [[buffer(1)]],
                                    depth2d<float> depthTex [[texture(0)]],
                                    array<texture3d<float>, 8> textures [[texture(1)]]) {
    float2 xy = in.uv * float2(2.0f, -2.0f) + float2(-1.0f, 1.0f);
    float3 offset = pixelOffset(xy,f);
    float3 dir = viewDirection(f.forward.xyz + offset,f);
    float cosView = max(1e-5f, dot(dir, f.forward.xyz));
    uint2 coord = uint2(floor(in.clip.xy));
    coord = min(coord, uint2(depthTex.get_width() - 1u, depthTex.get_height() - 1u));
    float d = depthTex.read(coord);
    float z = d > 0.0f ? (f.forward.w * f.sun.w) / (f.forward.w + d * (f.sun.w - f.forward.w)) : f.sun.w;
    if (parallelView(f)) z = mix(f.sun.w, f.forward.w, d);
    float tMin = f.forward.w / cosView;
    float tMax = z / cosView;
    float jitter = volInterleavedNoise(floor(in.clip.xy));
    float4 r = integrateVolumes(parallelView(f) ? offset : float3(0), dir, tMin, tMax, jitter, f, batch, textures);
    return float4(r.rgb, 1.0f - r.a);
}
"""
#endif
