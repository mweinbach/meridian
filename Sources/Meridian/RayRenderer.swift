import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Opt in per render, independently of scene assets and interactive previews.
public enum RayTransport: String, Sendable, Codable, CaseIterable {
    case standard
    case offline
}

public enum RayRenderError: Error, LocalizedError, Sendable, Equatable {
    case invalidSamples, invalidBounces, invalidCamera

    public var errorDescription: String? {
        switch self {
        case .invalidSamples: "Ray samples per pixel must be between 1 and 4096."
        case .invalidBounces: "Ray bounces must be between 1 and 16."
        case .invalidCamera: "Ray tracing requires a valid camera."
        }
    }
}

/// Portable scene-linear path tracer. Reuse a renderer across frames to share
/// mesh acceleration structures even as instances move or change material.
public final class RayRenderer {
    public static let sampleRange = 1...4096
    public static let bounceRange = 1...16
    public var transport: RayTransport = .standard
    /// Sample emitting surfaces and bright environments directly at every
    /// bounce. Off, they are found only by scattered rays: the same image in
    /// the limit with far more noise. Kept as a switch to check one against
    /// the other.
    public var samplesLights = true
    /// The most luminance one sample may add past its first blurry surface:
    /// that surface's own direct light is kept whole, bounced light beyond it
    /// is limited. Nil, the default, is the unbiased image. A limit removes the
    /// bright single pixels of caustics, and with them the light they carry.
    public var clamp: Float?
    /// Optional relative standard error threshold (`0.0001...1.0`) for deterministic
    /// adaptive sampling. When `nil`, every pixel receives the full `samples` budget
    /// with zero extra buffers and bit-identical output.
    public var noiseThreshold: Float?
    /// Optional minimum samples per pixel (`1...samples`) when `noiseThreshold` is set.
    /// Defaults to `min(samples, 16)` when `nil`.
    public var minSamples: Int?
    /// Summary statistics from the most recent adaptive `render` / `renderWithPasses` call,
    /// or `nil` when adaptive sampling was disabled.
    public private(set) var lastAdaptiveStats: AdaptiveStats?
    /// When `true` during an adaptive render, retains per-pixel sample counts in `lastSampleCounts`.
    public var recordSampleCounts = false
    /// Per-pixel sample counts from the most recent adaptive render when `recordSampleCounts == true`.
    public private(set) var lastSampleCounts: [UInt32]?
    let cache = RayCache()

    public init() {}

    /// Bounces count scattering events after the primary hit. One bounce
    /// includes direct lighting there and one reflected or transmitted ray.
    /// Parallel transmission through a thin pane preserves the bounce budget.
    /// Seed 0 is the still-image sequence; sequences pass a per-frame seed.
    public func render(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                       seed: UInt32 = 0, noiseThreshold: Float? = nil, minSamples: Int? = nil) throws -> HDRFrame {
        try renderCore(scene, settings: settings, samples: samples, bounces: bounces, seed: seed,
                       noiseThreshold: noiseThreshold, minSamples: minSamples, passes: []).frame
    }

    /// Render the beauty frame alongside any requested expanded AOV passes
    /// (`position`, `uv`, `ao`, `mist`, `shadow`, `diffuse`, `specular`, `indirect`,
    /// plus beauty-aligned `emission` when paired with a lighting AOV). Unrequested
    /// passes allocate zero bytes and remain empty in the returned `PassFrame`.
    public func renderWithPasses(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                                 seed: UInt32 = 0, noiseThreshold: Float? = nil, minSamples: Int? = nil,
                                 passes: Set<RenderPass>) throws -> (frame: HDRFrame, passes: PassFrame) {
        try renderCore(scene, settings: settings, samples: samples, bounces: bounces, seed: seed,
                       noiseThreshold: noiseThreshold, minSamples: minSamples, passes: passes)
    }

    private func renderCore(_ scene: RenderScene, settings: RenderSettings, samples: Int, bounces: Int,
                            seed: UInt32, noiseThreshold: Float?, minSamples: Int?,
                            passes: Set<RenderPass>) throws -> (frame: HDRFrame, passes: PassFrame) {
        guard Self.sampleRange.contains(samples) else { throw RayRenderError.invalidSamples }
        guard Self.bounceRange.contains(bounces) else { throw RayRenderError.invalidBounces }
        guard scene.camera.isValid else { throw RayRenderError.invalidCamera }
        let adaptive = try AdaptiveSampling.resolve(noiseThreshold: noiseThreshold ?? self.noiseThreshold,
                                                    minSamples: minSamples ?? self.minSamples,
                                                    samples: samples)
        let width = settings.renderWidth, height = settings.renderHeight
        let pixelCount = width * height
        let world = cache.world(scene.allDraws)
        let includeEmit = !passes.isDisjoint(with: RenderPass.lightingAOVs) && passes.contains(.emission)
        let aovMask = RayAOVMask(passes, includeEmission: includeEmit)
        let aovBuffers = aovMask.isEmpty ? nil : RayAOVBuffers(width: width, height: height, mask: aovMask)
        let pass = RayPass(scene, world: world, width: width, height: height, samples: samples, bounces: bounces, seed: seed,
                           samplesLights: samplesLights, clamp: clamp, adaptive: adaptive, aovMask: aovMask, transport: transport)
        let side = 16, columns = (width + side - 1) / side
        let tiles = columns * ((height + side - 1) / side)
        let frost = SoftwareFrost(width: width, height: height, side: side, draws: scene.draws)
        var countsStorage = adaptive != nil ? [UInt32](repeating: 0, count: pixelCount) : []
        var convergedStorage = adaptive != nil ? [UInt8](repeating: 0, count: pixelCount) : []
        let pixels = countsStorage.withUnsafeMutableBufferPointer { countsBuf in
            convergedStorage.withUnsafeMutableBufferPointer { convBuf in
                [V3](unsafeUninitializedCapacity: pixelCount) { buffer, count in
                    // Tile rectangles are disjoint. concurrentPerform joins all workers
                    // before the uninitialized storage leaves this closure.
                    nonisolated(unsafe) let output = buffer.baseAddress!
                    nonisolated(unsafe) let countsPtr = adaptive != nil ? countsBuf.baseAddress : nil
                    nonisolated(unsafe) let convPtr = adaptive != nil ? convBuf.baseAddress : nil
                    let trace: @Sendable (Int) -> Void = { tile in
                        let left = (tile % columns) * side, top = (tile / columns) * side
                        for y in top..<min(height, top + side) {
                            for x in left..<min(width, left + side) {
                                let i = y * width + x
                                if adaptive == nil && aovBuffers == nil {
                                    output.advanced(by: i).initialize(to: pass.pixel(x, y, index: i, frost: frost))
                                } else {
                                    let (color, taken, conv) = pass.pixelExtended(x, y, index: i, frost: frost, aovBuffers: aovBuffers)
                                    output.advanced(by: i).initialize(to: color)
                                    if let countsPtr, let convPtr {
                                        countsPtr[i] = UInt32(taken)
                                        convPtr[i] = conv ? 1 : 0
                                    }
                                }
                            }
                        }
                    }
                    #if canImport(Dispatch)
                    DispatchQueue.concurrentPerform(iterations: tiles, execute: trace)
                    #else
                    for tile in 0..<tiles { trace(tile) }
                    #endif
                    frost?.resolve(into: output)
                    count = pixelCount
                }
            }
        }
        if let adaptive {
            var totalSamples: UInt64 = 0
            var convergedPixels: UInt64 = 0
            for i in 0..<pixelCount {
                totalSamples &+= UInt64(countsStorage[i])
                if convergedStorage[i] != 0 { convergedPixels &+= 1 }
            }
            lastAdaptiveStats = AdaptiveStats.summarize(totalSamples: totalSamples, convergedPixels: convergedPixels,
                                                        pixelCount: pixelCount, minSamples: adaptive.minSamples,
                                                        maxSamples: samples)
            lastSampleCounts = recordSampleCounts ? countsStorage : nil
        } else {
            lastAdaptiveStats = nil
            lastSampleCounts = nil
        }
        let passFrame = aovBuffers?.finish() ?? PassFrame(width: width, height: height)
        return (HDRFrame(width: width, height: height, pixels: pixels), passFrame)
    }
}

struct RayPass: Sendable {
    let world: RayWorld
    let lighting: SoftwareLighting
    let lights: RayLights
    let volumes: SoftwareVolumes
    let samples, bounces: Int
    let seed: UInt32
    let center: V2
    let pixelSize, spread, near, far, fog: Float
    let orthographic: Bool
    let optics: V4
    let clip: Float?
    let softContact: Bool
    let clamp: Float?
    let adaptive: AdaptiveSampling?
    let aovMask: RayAOVMask
    let cameraPosition: D3
    let transport: RayTransport
    let causticTargets: [CausticTarget]

    init(_ scene: RenderScene, world: RayWorld, width: Int, height: Int, samples: Int, bounces: Int, seed: UInt32,
         samplesLights: Bool = true, clamp: Float? = nil, adaptive: AdaptiveSampling? = nil, aovMask: RayAOVMask = [],
         transport: RayTransport = .standard) {
        self.world = world
        self.transport = transport
        causticTargets = transport == .offline ? world.causticTargets : []
        self.clamp = clamp
        self.adaptive = adaptive
        self.aovMask = aovMask
        self.seed = seed
        self.samples = samples
        self.bounces = bounces
        let camera = scene.camera
        self.cameraPosition = camera.position
        softContact = scene.ocean.map { $0.hasCoastalSurface && camera.position.y > $0.level } == true
            && scene.allDraws.contains { $0.material.kind == .water }
        optics = camera.opticalParameters(height: height)
        center = V2(Float(width), Float(height)) * 0.5
        orthographic = camera.isOrthographic
        pixelSize = camera.verticalExtent / center.y
        spread = orthographic ? 0 : pixelSize / Float(samples).squareRoot()
        near = camera.near
        far = camera.far
        fog = max(0, scene.fogDensity)
        clip = scene.clipBelowWater ? scene.waterLevel.map { Float($0 - camera.position.y) } : nil
        lighting = SoftwareLighting(scene, extent: center * pixelSize, shadows: nil, reflection: nil)
        let volumes = SoftwareVolumes(scene, lighting: lighting)
        self.volumes = volumes
        lights = RayLights(scene, sampling: samplesLights, volumes: volumes.isEmpty ? nil : volumes, transport: transport)
    }

    struct PrimaryPane {
        var front = V3.zero
        var transmission = V3.zero
        var radius: Float = 0
    }

    func pixel(_ x: Int, _ y: Int, index: Int, frost: SoftwareFrost?) -> V3 {
        var color = V3.zero
        var transmitted = V4.zero, transmission = V3.zero, covered = 0
        let corner = V2(Float(x), Float(y)) - center
        for s in 0..<samples {
            var rng = RaySampler(pixel: index, sample: s, seed: seed)
            let p = (corner + RaySampler.offset(pixel: index, sample: s, samples: samples, seed: seed)) * pixelSize
            let offset = lighting.right * p.x - lighting.up * p.y
            var ray = orthographic ? lighting.forward : lighting.forward + offset
            var aperture = orthographic ? offset : V3.zero
            if optics.z > 0 {
                let radius = optics.z * rng.next().squareRoot(), angle = 2 * Float.pi * rng.next()
                aperture = (lighting.right * cosf(angle) + lighting.up * sinf(angle)) * radius
                ray -= aperture / optics.y
            }
            let distance = length(ray)
            let direction = ray / distance
            // Near/far are camera planes, not distances along the unit ray.
            var minimum = near * distance, maximum = far * distance
            if let clip {
                let clip = orthographic ? clip - aperture.y : clip
                if direction.y > 0 { minimum = max(minimum, clip / direction.y) }
                else if direction.y < 0 { maximum = min(maximum, clip / direction.y) }
                else if clip > 0 { maximum = 0 }
            }
            var pane = PrimaryPane()
            let light = path(direction, aperture: aperture, minimum: minimum, maximum: maximum,
                             cone: spread / distance, rng: &rng, pane: &pane)
            if pane.radius > 0 {
                transmitted += V4(light - pane.front, pane.radius)
                transmission += pane.transmission
                covered += 1
            }
            color += light
        }
        // A partially covered pixel might contain an opaque mullion.
        if covered == samples {
            frost?.store(transmitted / Float(samples), transmission: transmission / Float(samples), x: x, y: y)
        }
        return color / Float(samples)
    }

    func pixelExtended(_ x: Int, _ y: Int, index: Int, frost: SoftwareFrost?,
                       aovBuffers: RayAOVBuffers?) -> (color: V3, taken: Int, converged: Bool) {
        var color = V3.zero
        var transmitted = V4.zero, transmission = V3.zero, covered = 0
        var mean: Float = 0, m2: Float = 0
        var taken = 0, converged = false
        var pos0 = V3.zero, uv0 = V2.zero
        var aoSum: Float = 0, mistSum: Float = 0, shadowSum: Float = 0
        var diffSum = V3.zero, specSum = V3.zero, indSum = V3.zero, emitSum = V3.zero
        let corner = V2(Float(x), Float(y)) - center
        let recordAOV = aovBuffers != nil && !aovMask.isEmpty
        for s in 0..<samples {
            var rng = RaySampler(pixel: index, sample: s, seed: seed)
            let p = (corner + RaySampler.offset(pixel: index, sample: s, samples: samples, seed: seed)) * pixelSize
            let offset = lighting.right * p.x - lighting.up * p.y
            var ray = orthographic ? lighting.forward : lighting.forward + offset
            var aperture = orthographic ? offset : V3.zero
            if optics.z > 0 {
                let radius = optics.z * rng.next().squareRoot(), angle = 2 * Float.pi * rng.next()
                aperture = (lighting.right * cosf(angle) + lighting.up * sinf(angle)) * radius
                ray -= aperture / optics.y
            }
            let distance = length(ray)
            let direction = ray / distance
            var minimum = near * distance, maximum = far * distance
            if let clip {
                let clip = orthographic ? clip - aperture.y : clip
                if direction.y > 0 { minimum = max(minimum, clip / direction.y) }
                else if direction.y < 0 { maximum = min(maximum, clip / direction.y) }
                else if clip > 0 { maximum = 0 }
            }
            var pane = PrimaryPane()
            let light: V3
            if recordAOV {
                var sampleAOV = RayAOVSample()
                var aoRng = RaySampler(pixel: index, sample: s, seed: seed ^ RayAOVMask.aoSeedSalt)
                light = pathWithAOV(direction, aperture: aperture, minimum: minimum, maximum: maximum,
                                    cone: spread / distance, rng: &rng, pane: &pane,
                                    mask: aovMask, firstSample: s == 0, aoRng: &aoRng, aov: &sampleAOV)
                if s == 0 {
                    pos0 = sampleAOV.position
                    uv0 = sampleAOV.uv
                }
                aoSum += sampleAOV.ao
                mistSum += sampleAOV.mist
                shadowSum += sampleAOV.shadow
                diffSum += sampleAOV.diffuse
                specSum += sampleAOV.specular
                indSum += sampleAOV.indirect
                emitSum += sampleAOV.emission
            } else {
                light = path(direction, aperture: aperture, minimum: minimum, maximum: maximum,
                             cone: spread / distance, rng: &rng, pane: &pane)
            }
            if pane.radius > 0 {
                transmitted += V4(light - pane.front, pane.radius)
                transmission += pane.transmission
                covered += 1
            }
            color += light
            taken += 1
            if let adaptive {
                let luma = rayLuminance(light)
                let delta = luma - mean
                mean += delta / Float(taken)
                m2 += delta * (luma - mean)
                if adaptive.hasConverged(mean: mean, m2: m2, count: taken) {
                    converged = true
                    break
                }
            }
        }
        let inv = 1 / Float(max(1, taken))
        if covered == taken {
            frost?.store(transmitted * inv, transmission: transmission * inv, x: x, y: y)
        }
        if let aovBuffers {
            if !aovBuffers.position.isEmpty { aovBuffers.position[index] = pos0 }
            if !aovBuffers.uv.isEmpty { aovBuffers.uv[index] = uv0 }
            if !aovBuffers.ao.isEmpty { aovBuffers.ao[index] = aoSum * inv }
            if !aovBuffers.mist.isEmpty { aovBuffers.mist[index] = mistSum * inv }
            if !aovBuffers.shadow.isEmpty { aovBuffers.shadow[index] = shadowSum * inv }
            if !aovBuffers.diffuse.isEmpty { aovBuffers.diffuse[index] = diffSum * inv }
            if !aovBuffers.specular.isEmpty { aovBuffers.specular[index] = specSum * inv }
            if !aovBuffers.indirect.isEmpty { aovBuffers.indirect[index] = indSum * inv }
            if !aovBuffers.emission.isEmpty { aovBuffers.emission[index] = emitSum * inv }
        }
        return (color * inv, taken, converged)
    }

    func path(_ initial: V3, aperture: V3, minimum: Float, maximum: Float, cone: Float,
              rng: inout RaySampler, pane: inout PrimaryPane, reflected: (width: Float, pdf: Float)? = nil) -> V3 {
        var unused = RayAOVSample()
        var unusedAO = RaySampler(pixel: 0, sample: 0, seed: 0)
        return pathWithAOV(initial, aperture: aperture, minimum: minimum, maximum: maximum, cone: cone,
                           rng: &rng, pane: &pane, reflected: reflected, mask: [], firstSample: false,
                           aoRng: &unusedAO, aov: &unused)
    }

    private func pathWithAOV(_ initial: V3, aperture: V3, minimum: Float, maximum: Float, cone: Float,
                             rng: inout RaySampler, pane: inout PrimaryPane, reflected: (width: Float, pdf: Float)? = nil,
                             mask: RayAOVMask, firstSample: Bool, aoRng: inout RaySampler, aov: inout RayAOVSample) -> V3 {
        var radiance = V3.zero, throughput = V3(repeating: 1)
        var origin = aperture, direction = initial
        var width = reflected?.width ?? (orthographic ? pixelSize : 0), divergence = cone, previousPDF = reflected?.pdf ?? 0
        var water: V3?
        let freshwater = V3(0.89, 0.41, 0.34)
        var extinction = freshwater
        var inGlass = false
        var glassSigma = V3.zero
        var media = RayMedia()
        var rouletteScale: Float = 1
        var samplesSun = false
        let offline = transport == .offline
        var passthroughs = 0
        var depth = reflected == nil ? 0 : 1
        var lower = minimum, upper = maximum, traveled: Float = 0
        var foamBed: Float?
        var limit = RayClamp(clamp)
        var lastReceiverMask: UInt32 = .max
        let wantAOV = !mask.isEmpty
        while depth <= bounces {
            let hit = world.hit(origin: origin, direction: direction, minimum: lower, maximum: upper,
                                oceanNormals: lighting.bedAbsorption != nil)
            if offline {
                // If the first visible boundary is the inside of a closed
                // solid, include its absorption from the lens to this exit.
                if depth == 0, traveled == 0, let hit {
                    let draw = world.draws[hit.draw]
                    if !hit.entersSolid(draw), draw.material.thinWalled != true,
                       let p = PrincipledParams(draw.material, ormRoughness: 1), p.transmission > 0 {
                        media.cross(RayMedium(draw: hit.draw, ior: p.ior, extinction: p.extinction), entering: true)
                    }
                }
                let active = media.current
                water = active?.water
                inGlass = active != nil && water == nil
                if let active { extinction = active.extinction }
            }
            if lights.hasAreaLights,
               let area = lights.intersectArea(origin: origin, direction: direction, minimum: lower,
                                               maximum: hit?.distance ?? upper, primary: depth == 0,
                                               previousPDF: previousPDF, receiverMask: lastReceiverMask) {
                if let active = media.current {
                    let tr = active.transmittance(area.distance - traveled)
                    if let water { radiance += throughput * water * (V3(repeating: 1) - tr) }
                    throughput *= tr
                }
                if !volumes.isEmpty && !inGlass && water == nil {
                    let tMin = max(lower, traveled)
                    if area.distance > tMin {
                        let (scatter, trans) = volumes.integrate(
                            origin: origin, direction: direction,
                            tMin: tMin, tMax: area.distance,
                            jitter: rng.next()
                        )
                        radiance += throughput * scatter
                        throughput *= trans
                    }
                }
                if fog > 0 && water == nil && !inGlass {
                    let (haze, tr) = lighting.pathFog(direction, distance: area.distance - traveled,
                                                      startY: origin.y + direction.y * traveled)
                    let emit = throughput * (haze + tr * area.radiance)
                    radiance += emit
                    if wantAOV && depth == 0 && !aov.hitPrimary {
                        aov.emission += emit
                        aov.hitPrimary = true
                    }
                } else {
                    let emit = throughput * area.radiance
                    radiance += emit
                    if wantAOV && depth == 0 && !aov.hitPrimary {
                        aov.emission += emit
                        aov.hitPrimary = true
                    }
                }
                limit.arrived(radiance)
                break
            }
            let segment = (hit?.distance ?? upper) - traveled
            if !volumes.isEmpty && !inGlass && water == nil {
                let (scatter, trans) = volumes.integrate(
                    origin: origin, direction: direction,
                    tMin: max(lower, traveled), tMax: hit?.distance ?? upper,
                    jitter: rng.next()
                )
                radiance += throughput * scatter
                throughput *= trans
            }
            if depth == 0 && lighting.scattering.active {
                radiance += throughput * lighting.scattering.radiance(direction, distance: segment,
                                                                      origin: origin + direction * traveled)
            }
            if let active = media.current, active.water == nil {
                throughput *= active.transmittance(segment)
            }
            guard let hit else {
                let probe = depth == 0 ? nil : lighting.imageLighting.map { $0.radiance(direction) * lights.environmentWeight(direction, previousPDF: previousPDF) }
                radiance += throughput * (water ?? probe ?? lighting.sky(direction))
                if samplesSun && water == nil { radiance += throughput * lights.solarRadiance(direction) }
                limit.arrived(radiance)
                break
            }
            if inGlass {
                if glassSigma != .zero {
                    throughput *= PrincipledMath.exp3(glassSigma * -segment)
                }
            } else if let water {
                // The refracted segment measures the actual distance to the bed.
                let a = extinction * -segment
                let transmission = V3(expf(a.x), expf(a.y), expf(a.z))
                radiance += throughput * water * (V3(repeating: 1) - transmission)
                throughput *= transmission
            } else if fog > 0 {
                let (haze, transmission) = lighting.pathFog(direction, distance: segment,
                                                            startY: origin.y + direction.y * traveled)
                radiance += throughput * haze
                throughput *= transmission
            }
            if throughput == .zero { break }
            let position = origin + direction * hit.distance
            let draw = world.draws[hit.draw], material = draw.material
            if material.opacityMap != nil || (material.opacity ?? 1) < 1 {
                let mapOp = material.opacityMap.map { saturate($0.sample(hit.uv, lod: 0).x) } ?? 1
                let op = (material.opacity ?? 1) * mapOp
                if op < 1, rng.next() >= op {
                    passthroughs += 1
                    if passthroughs > 32 { break }
                    width += divergence * segment
                    traveled = hit.distance
                    lower = hit.distance.nextUp
                    if lower >= upper { break }
                    continue
                }
            }
            if depth == 0, pane.radius > 0, material.kind != .glass {
                pane.radius *= segment / hit.distance
            }
            let view = -direction
            width += divergence * segment
            if material.kind == .whitewater {
                let blocked = world.occluded(origin: position, direction: lighting.sun, minimum: 0.0001,
                                             maximum: far, skipWater: true)
                let layer = lighting.whitewater(material, at: position, normal: hit.normal, view: view,
                                                flow: hit.uv, pixel: width, shadow: blocked ? 0 : 1)
                var coverage = layer.w
                if softContact, depth == 0 {
                    let back = foamBed ?? world.foamBed(origin:origin,direction:direction,minimum:hit.distance,maximum:upper)
                    foamBed = back
                    let gap = (back-hit.distance)*dot(direction,lighting.forward)
                    let z = dot(position,lighting.forward)
                    let fade = softwareSmooth(0,min(0.032,0.008+2.5*pixelSize*z),gap)
                    coverage *= fade+(1-fade)*softwareSmooth(10,30,z)
                }
                radiance += throughput * V3(layer.x,layer.y,layer.z) * coverage
                throughput *= 1-coverage
                if throughput.max() < 0.0001 { break }
                traveled = hit.distance
                lower = hit.distance.nextUp
                continue
            }
            foamBed = nil
            let surface = SoftwareSurface.traced(hit, draw: draw, view: view, position: position,
                                                 footprint: width, lighting: lighting)
            var relativeIOR: Float?
            let enteringSolid = offline ? hit.entersSolid(draw) : hit.frontFace
            let enteringWater = material.kind == .liquid ? (offline ? enteringSolid : water == nil) : hit.geometric.y >= 0
            if offline, material.kind.isLiquid {
                relativeIOR = media.ratio(draw: hit.draw, entering: enteringWater, ior: 1.333)
            } else if offline, let p = surface.principled, !p.thinWalled, p.transmission > 0 {
                relativeIOR = media.ratio(draw: hit.draw, entering: enteringSolid, ior: p.ior)
            }
            let guide = CausticGuide.select(causticTargets, position: position, normal: surface.normal)
            let vertex = RayVertex(position: position, face: hit.geometric, view: view,
                                   surface: surface, kind: material.kind, frontFace: enteringSolid,
                                   lightMask: draw.lightMask, relativeIOR: relativeIOR, guide: guide, medium: media.current)
            let emitted = material.tracedEmission(hit, draw: draw, direction: direction, footprint: width,
                                                  primary: previousPDF == 0 && depth == 0)
            let emission = lights.emission(emitted, hit: hit, view: view, previousPDF: previousPDF)
            let closes = depth == bounces && lights.gathers && !material.kind.isLiquid && material.kind != .glass
            let recordPrimary = wantAOV && depth == 0 && !aov.hitPrimary
            if recordPrimary {
                aov.hitPrimary = true
                if firstSample && mask.contains(.position) {
                    aov.position = V3(cameraPosition + D3(position))
                }
                if firstSample && mask.contains(.uv) {
                    aov.uv = hit.uv
                }
                if mask.contains(.ao) {
                    aov.ao = traceAmbientOcclusionSample(world: world, position: position, face: hit.geometric,
                                                         normal: surface.normal, radius: RayAOVMask.defaultAORadius,
                                                         rng: &aoRng)
                }
                if mask.contains(.mist) {
                    aov.mist = computeMist(distance: hit.distance, axialDepth: dot(position, lighting.forward),
                                           near: near, far: far, fogDensity: fog)
                }
                if mask.needsLighting {
                    aov.emission += throughput * emission
                }
            }
            let direct: V3
            if recordPrimary && mask.needsLighting && !mask.isDisjoint(with: [.shadow, .diffuse, .specular, .indirect]) {
                let rec = lights.directRecording(world, vertex, &rng, last: depth == bounces && !closes)
                direct = rec.total
                aov.diffuse += throughput * rec.diffuse
                aov.specular += throughput * pointwiseMax(.zero, rec.specular)
                aov.shadow = rec.shadowVisibility
            } else {
                direct = lights.direct(world, vertex, &rng, last: depth == bounces && !closes)
            }
            limit.arrived(radiance + throughput * emission)
            radiance += throughput * (emission + direct)
            if surface.seaFoam > 0 {
                radiance += throughput * lighting.oceanAmbient * SoftwareCoast.bubbles * surface.seaFoam
                throughput *= 1 - surface.seaFoam
            }
            var bounceWeight = surface.occlusion
            if material.kind == .glass {
                let sheet = ThinGlass(surface, view: view)
                let f = sheet.reflection
                // Split the camera ray so even a single sample sees the room
                // and its reflection. Secondary paths pick one lobe instead.
                if depth == 0 {
                    let ray = normalized(vertex.bsdf.sample(&rng).direction)
                    let response = vertex.bsdf.evaluate(ray, plate: true)
                    if dot(ray, hit.geometric) > 0, response.pdf > 0 {
                        let light = path(ray, aperture: vertex.offset(toward: ray), minimum: 0, maximum: .infinity,
                                         cone: max(divergence, vertex.bsdf.alpha), rng: &rng, pane: &pane,
                                         reflected: (width, response.pdf))
                        radiance += throughput * (response.factor / response.pdf) * light
                    }
                    if traveled == 0 {
                        pane = PrimaryPane(front: radiance, transmission: sheet.tint * (1 - f),
                                           radius: sheet.spread / pixelSize)
                    }
                }
                let split = depth == 0 || depth == bounces
                if split || rng.next() >= f {
                    throughput *= sheet.tint * (split ? 1 - f : 1)
                    if throughput == .zero { break }
                    // Move the parallel ray to the exit point without changing
                    // the medium or resetting distance to sampled lights.
                    let advance = dot(sheet.displacement, direction)
                    let shift = sheet.displacement - direction * advance
                    origin += shift
                    if depth == 0 { upper -= dot(shift, lighting.forward) / dot(direction, lighting.forward) }
                    traveled = hit.distance
                    // Start just across the front plane of the displaced ray.
                    // A frame recessed less than 6 mm must still be hit.
                    let crossing = dot(shift, hit.geometric) / max(1e-6, dot(view, hit.geometric))
                    lower = max(traveled.nextUp, traveled + max(0, crossing) + vertex.epsilon)
                    divergence = max(divergence, sheet.spread)
                    continue
                }
                bounceWeight = 1 / f
            }
            guard depth < bounces else {
                if closes { radiance += throughput * gather(vertex, occlusion: surface.occlusion, &rng) }
                break
            }
            samplesSun = false
            if material.kind == .water || material.kind == .liquid {
                let entering = enteringWater
                let event = dielectric(vertex, entering: entering, &rng, relativeIOR: relativeIOR)
                samplesSun = offline
                direction = event.direction
                throughput *= event.weight
                previousPDF = 0
                if event.transmitted {
                    if material.kind == .water, let ocean = lighting.bedAbsorption {
                        water = entering ? surface.base : nil
                        extinction = ocean
                    } else if material.hasLiquidMaps || material.liquidIsOpen {
                        let ambient = lighting.imageLighting?.irradiance(surface.normal) ?? V3(0.23, 0.32, 0.46)
                        water = entering ? surface.base * (0.32 + ambient * surface.occlusion) : nil
                        extinction = liquidAbsorption(surface.base)
                    } else {
                        let light = V3(repeating: 0.45 * surface.occlusion)
                            + lighting.radiance * (saturate(lighting.sun.y) * 0.29)
                        water = entering ? surface.base * light : nil
                        extinction = freshwater
                    }
                    if let ratio = relativeIOR {
                        media.cross(RayMedium(draw: hit.draw, ior: 1.333, extinction: extinction, water: water),
                                    entering: entering)
                        throughput *= ratio * ratio
                        rouletteScale /= ratio * ratio
                    }
                } else if material.kind == .liquid {
                    throughput *= surface.occlusion
                }
            } else if let principled = vertex.bsdf.principled {
                let event = principled.sample(&rng)
                switch event.kind {
                case .none:
                    throughput = .zero
                case .reflect:
                    direction = event.direction
                    throughput *= event.weight * (principled.interiorExit ? 1 : bounceWeight)
                    previousPDF = event.pdf
                    divergence = max(divergence, event.alpha)
                    limit.bounced(blurry: event.blurry)
                    origin = vertex.offset(toward: direction)
                case .transmit:
                    direction = event.direction
                    throughput *= event.weight * (event.exitsMedium ? 1 : bounceWeight)
                    previousPDF = 0
                    divergence = max(divergence, event.alpha)
                    limit.bounced(blurry: event.blurry)
                    if let relativeIOR, event.entersMedium || event.exitsMedium {
                        samplesSun = true
                        let medium = RayMedium(draw: hit.draw, ior: principled.ior, extinction: principled.params.extinction)
                        media.cross(medium, entering: event.entersMedium)
                        // Camera paths carry radiance. The solid angle changes
                        // at refraction, but this cancels across a parallel slab.
                        throughput *= relativeIOR * relativeIOR
                        rouletteScale /= relativeIOR * relativeIOR
                    } else if event.entersMedium {
                        inGlass = true
                        glassSigma = principled.params.extinction
                    } else if event.exitsMedium {
                        inGlass = false
                        glassSigma = .zero
                    }
                    origin = vertex.offset(toward: direction)
                case .subsurface:
                    throughput *= event.weight * bounceWeight
                    let inward = offline ? skinEntry(view: view, face: hit.geometric, ior: principled.ior) : event.direction
                    if let exit = randomWalk(draw: hit.draw, start: vertex.offset(toward: inward),
                                             direction: inward, base: principled.base,
                                             params: principled.params, &rng) {
                        throughput *= exit.weight
                        // The continuation ray runs on the next iteration (depth + 1 <= bounces),
                        // so keep MIS enabled (`last: false`).
                        radiance += throughput * lights.directLambert(world, position: exit.position, face: exit.face,
                                                                      normal: exit.normal, &rng, last: false,
                                                                      lightMask: draw.lightMask, medium: media.current)
                        let exitFrame = RayFrame(exit.normal)
                        let u1 = rng.next(), u2 = rng.next()
                        direction = exitFrame.world(RayFrame.spherical(sqrtf(u1), (2 * Float.pi) * u2))
                        let nl = dot(exit.normal, direction)
                        if nl <= 1e-5 || dot(exit.face, direction) <= 0 {
                            throughput = .zero
                        } else {
                            previousPDF = nl / Float.pi
                            divergence = max(divergence, 0.5)
                            limit.bounced(blurry: true)
                            origin = exit.position + exit.face * exit.epsilon
                        }
                    } else {
                        throughput = .zero
                    }
                }
                if throughput == .zero { break }
                if depth >= 2 {
                    let survive = min(0.95, max(0.05, throughput.max() * rouletteScale))
                    if rng.next() >= survive { break }
                    throughput /= survive
                }
                lastReceiverMask = draw.lightMask
                depth += 1
                lower = 0
                upper = .infinity
                traveled = 0
                continue
            } else {
                let event = vertex.bsdf.sample(&rng)
                direction = normalized(event.direction)
                guard dot(direction, hit.geometric) > 0 else { break }
                let response = vertex.bsdf.evaluate(direction, plate: material.kind == .glass)
                guard response.pdf > 0 else { break }
                throughput *= response.factor * (bounceWeight / response.pdf)
                previousPDF = response.pdf
                divergence = max(divergence, event.specular ? vertex.bsdf.alpha : 0.5)
                limit.bounced(blurry: vertex.bsdf.blurs(event.specular))
            }
            if throughput == .zero { break }
            if depth >= 2 {
                let survive = min(0.95, max(0.05, throughput.max() * rouletteScale))
                if rng.next() >= survive { break }
                throughput /= survive
            }
            origin = vertex.offset(toward: direction)
            lastReceiverMask = draw.lightMask
            depth += 1
            lower = 0
            upper = .infinity
            traveled = 0
        }
        let settled = limit.settled(radiance)
        if wantAOV && mask.contains(.indirect) {
            aov.indirect = pointwiseMax(.zero, settled - aov.diffuse - aov.specular - aov.emission)
        }
        return settled
    }

    /// Trace the ballistic component toward the far wall at its refracted
    /// angle. The entry lobe has already paid the surface reflection loss.
    private func skinEntry(view: V3, face: V3, ior: Float) -> V3 {
        let eta = 1 / ior, c = saturate(dot(view, face))
        let cosT = sqrtf(max(0, 1 - eta * eta * (1 - c * c)))
        return normalized(face * (eta * c - cosT) - view * eta)
    }

    /// Isotropic random-walk subsurface scattering inside the struck draw using
    /// Chiang single-scattering albedo and per-channel hero-wavelength MIS.
    func randomWalk(draw: Int, start: V3, direction initialDir: V3, base: V3,
                            params: PrincipledParams, _ rng: inout RaySampler)
        -> (position: V3, face: V3, normal: V3, epsilon: Float, weight: V3)? {
        let scaled = params.subsurfaceRadius * params.subsurfaceScale
        let mfp = V3(max(1e-4, scaled.x), max(1e-4, scaled.y), max(1e-4, scaled.z))
        let sigmaT = V3(1 / mfp.x, 1 / mfp.y, 1 / mfp.z)
        let albedo = PrincipledMath.subsurfaceSingleScatterAlbedo(base)
        var pos = start, dir = initialDir
        var walk = V3(repeating: 1)
        let offline = transport == .offline
        for stepIndex in 0..<(offline ? 64 : 24) {
            let sumW = walk.x + walk.y + walk.z
            guard sumW > 1e-6, sumW.isFinite else { return nil }
            let chW = walk * (1 / sumW)
            let pick = rng.next()
            let sigma = pick < chW.x ? sigmaT.x : (pick < chW.x + chW.y ? sigmaT.y : sigmaT.z)
            let dist = -logf(max(1e-6, 1 - rng.next())) / sigma
            if let hit = world.hit(origin: pos, direction: dir, minimum: 0, maximum: dist,
                                   onlyDraw: offline ? draw : nil) {
                guard hit.draw == draw else { return nil }
                let trans = PrincipledMath.exp3(sigmaT * -hit.distance)
                let pdf = max(1e-12, dot(chW, trans))
                walk *= trans * (1 / pdf)
                guard walk.x.isFinite && walk.y.isFinite && walk.z.isFinite else { return nil }
                let exitPos = pos + dir * hit.distance
                let exitFace = -hit.geometric
                let exitNormal = -hit.normal
                let eps = max(0.00001, max(abs(exitPos.x), abs(exitPos.y), abs(exitPos.z)) * (12 * Float.ulpOfOne))
                // A nearby eye or tooth must not truncate the skin's free path.
                // At the actual boundary keep internally reflected energy in
                // the walk. Non-reflected paths use the diffuse exit estimator.
                if offline {
                    let cosine = saturate(dot(dir, exitFace))
                    if rng.next() < PrincipledMath.fresnelDielectric(cosine, eta: params.ior) {
                        dir = normalized(dir - exitFace * (2 * cosine))
                        pos = exitPos - exitFace * eps
                        continue
                    }
                }
                return (exitPos, exitFace, exitNormal, eps, walk)
            }
            let trans = PrincipledMath.exp3(sigmaT * -dist)
            let st = sigmaT * trans
            let pdf = max(1e-12, dot(chW, st))
            walk *= albedo * st * (1 / pdf)
            guard walk.x.isFinite && walk.y.isFinite && walk.z.isFinite else { return nil }
            pos += dir * dist
            if stepIndex >= 6 {
                let survive = min(0.95, max(0.05, walk.max()))
                if rng.next() >= survive { return nil }
                walk /= survive
            }
            let cosT = 1 - 2 * rng.next()
            let phi = (2 * Float.pi) * rng.next()
            dir = RayFrame.spherical(cosT, phi)
        }
        return nil
    }
}
