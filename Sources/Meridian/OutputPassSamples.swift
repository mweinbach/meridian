import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Passes sampled like the beauty. Each pass sample is the CPU path tracer's
/// primary ray for the same pixel, sample index and seed: the same sub-pixel
/// offset and the same point on the lens. Passes therefore cover the pixel's
/// footprint, soften with depth of field and, added once per pose, blur with
/// the shutter.
///
/// Each pass has the filter its data needs. Albedo and emission are averaged
/// over the samples. Depth, normal and motion come from the one sample nearest
/// the camera, so they describe a real surface point and never a blend of
/// two. Object coverage is the share of samples that hit each entity.
public final class PassSamples {
    /// A crowded pose is ranked first, then merged into this bounded per-pixel table.
    static let slots = 8
    public let width, height: Int
    public let policy: PassPolicy
    private var total: Float = 0
    private var sampleCount = 0, poses = 0
    private let albedo, emission, normal: UnsafeMutableBufferPointer<V3>
    private let depth, nearest: UnsafeMutableBufferPointer<Float>
    private let motion: UnsafeMutableBufferPointer<V2>
    private let matte: UnsafeMutableBufferPointer<(id: UInt32, coverage: Float)>
    private let position, diffuse, specular, indirect: UnsafeMutableBufferPointer<V3>
    private let uv: UnsafeMutableBufferPointer<V2>
    private let ao, mist, shadow: UnsafeMutableBufferPointer<Float>

    public init(width: Int, height: Int, passes: Set<RenderPass>, policy: PassPolicy = .surface) {
        precondition(RenderSettings.validSize(width, height))
        self.policy = policy
        self.width = width
        self.height = height
        let count = width * height
        func buffer<T>(_ pass: RenderPass?, _ value: T, per pixel: Int = 1) -> UnsafeMutableBufferPointer<T> {
            let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: pass.map(passes.contains) ?? true ? count * pixel : 0)
            buffer.initialize(repeating: value)
            return buffer
        }
        albedo = buffer(.albedo, .zero)
        emission = buffer(.emission, .zero)
        normal = buffer(.normal, .zero)
        depth = buffer(.depth, PassFrame.background)
        nearest = buffer(nil, .infinity)
        motion = buffer(.motion, .zero)
        matte = buffer(.object, (0, 0), per: Self.slots)
        position = buffer(.position, .zero)
        uv = buffer(.uv, .zero)
        ao = buffer(.ao, 0)
        mist = buffer(.mist, 0)
        shadow = buffer(.shadow, 0)
        diffuse = buffer(.diffuse, .zero)
        specular = buffer(.specular, .zero)
        indirect = buffer(.indirect, .zero)
    }

    deinit {
        for buffer in [albedo, emission, normal, position, diffuse, specular, indirect] { buffer.deallocate() }
        for buffer in [depth, nearest, ao, mist, shadow] { buffer.deallocate() }
        for buffer in [motion, uv] { buffer.deallocate() }
        matte.deallocate()
    }

    /// Add one pose with the beauty's `seed` for it: `samples` rays per pixel,
    /// weighted like the pose's exposure. Motion is measured from `previous`
    /// and multiplied by `motionScale`, the share of that motion one unit spans.
    public func add(_ tracer: PassTracer, scene: RenderScene, previous: RenderScene?, motionScale: Float = 1,
                    samples: Int, seed: UInt32, weight: Float = 1) {
        precondition(samples > 0 && weight > 0)
        let world = tracer.cache.world(scene.allDraws)
        let trace = PassTrace(scene, previous: previous, world: world, width: width, height: height)
        let optics = scene.camera.opticalParameters(height: height)
        let needsDirect = !shadow.isEmpty || !diffuse.isEmpty || !specular.isEmpty
        let needsLighting = !albedo.isEmpty || !normal.isEmpty || !ao.isEmpty || needsDirect || !indirect.isEmpty
        let lighting = !needsLighting ? nil
            : SoftwareLighting(scene, extent: V2(Float(width), Float(height)) * 0.5 * trace.pixelSize, shadows: nil, reflection: nil)
        let rayLights = needsDirect ? RayLights(scene, sampling: true) : nil
        let eye = scene.camera.position
        let fog = max(0, scene.fogDensity)
        let footprint = trace.pixelSize / Float(samples).squareRoot(), share = weight / Float(samples)
        let width = width
        nonisolated(unsafe) let out = self
        let row: @Sendable (Int) -> Void = { y in
            var seen = [(id: UInt32, coverage: Float)]()
            for x in 0..<width {
                let i = y * width + x
                var colour = V3.zero, light = V3.zero, near = Float.infinity, facing = V3.zero
                var nearPos = V3.zero, nearUV = V2.zero
                var aoSum: Float = 0, mistSum: Float = 0, shadowSum: Float = 0
                var diffSum = V3.zero, specSum = V3.zero, indSum = V3.zero
                var closest: (origin: V3, direction: V3, hit: RayHit?)?
                seen.removeAll(keepingCapacity: true)
                for s in 0..<samples {
                    var rng = RaySampler(pixel: i, sample: s, seed: seed)
                    let offset = RaySampler.offset(pixel: i, sample: s, samples: samples, seed: seed)
                    let primary = trace.ray(x, y, offset: offset, optics: optics, rng: &rng)
                    let ray = trace.resolve(primary, world: world, policy: out.policy, rng: &rng)
                    let hit = ray.hit
                    var z = PassFrame.background, n = V3.zero, id: UInt32 = 0
                    var hitPos = V3.zero, hitUV = V2.zero
                    if let hit {
                        let position = ray.origin + ray.direction * hit.distance, draw = world.draws[hit.draw]
                        z = dot(position, trace.forward)
                        id = draw.object
                        hitPos = V3(eye + D3(position))
                        hitUV = hit.uv
                        let distance = length(position - primary.origin)
                        if !out.emission.isEmpty {
                            light += draw.material.tracedEmission(hit, draw: draw, direction: ray.direction,
                                                                  footprint: distance * footprint, primary: true)
                        }
                        if !out.mist.isEmpty {
                            mistSum += computeMist(distance: distance, axialDepth: z,
                                                   near: trace.near, far: trace.far, fogDensity: fog)
                        }
                        if let lighting {
                            let surface = SoftwareSurface.traced(hit, draw: draw, view: -ray.direction, position: position,
                                                                 footprint: distance * footprint, lighting: lighting)
                            colour += surface.base
                            n = normalized(surface.normal)
                            if !out.ao.isEmpty {
                                var aoRng = RaySampler(pixel: i, sample: s, seed: seed ^ RayAOVMask.aoSeedSalt)
                                aoSum += traceAmbientOcclusionSample(world: world, position: position, face: hit.geometric,
                                                                     normal: surface.normal, radius: RayAOVMask.defaultAORadius,
                                                                     rng: &aoRng)
                            }
                            if let rayLights {
                                let vertex = RayVertex(position: position, face: hit.geometric, view: -ray.direction,
                                                       surface: surface, kind: draw.material.kind,
                                                       frontFace: hit.frontFace, lightMask: draw.lightMask)
                                let rec = rayLights.directRecording(world, vertex, &rng, last: true)
                                shadowSum += rec.shadowVisibility
                                diffSum += rec.diffuse
                                specSum += pointwiseMax(.zero, rec.specular)
                            }
                            if !out.indirect.isEmpty {
                                let env = lighting.imageLighting?.irradiance(surface.normal) ?? lighting.sky(surface.normal)
                                indSum += pointwiseMax(.zero, surface.base * env * (surface.occlusion / Float.pi))
                            }
                        }
                    } else {
                        if !out.ao.isEmpty { aoSum += 1 }
                        if !out.mist.isEmpty { mistSum += 1 }
                        if !out.shadow.isEmpty { shadowSum += 1 }
                        if !out.indirect.isEmpty, let lighting {
                            indSum += pointwiseMax(.zero, lighting.sky(ray.direction))
                        }
                    }
                    if z < near {
                        near = z
                        facing = n
                        nearPos = hitPos
                        nearUV = hitUV
                        closest = (hit == nil ? primary.origin : ray.origin, hit == nil ? primary.direction : ray.direction, hit)
                    }
                    if out.matte.isEmpty { continue }
                    if let k = seen.firstIndex(where: { $0.id == id }) { seen[k].coverage += share }
                    else { seen.append((id, share)) }
                }
                if !out.albedo.isEmpty { out.albedo[i] += colour * share }
                if !out.emission.isEmpty { out.emission[i] += light * share }
                if !out.ao.isEmpty { out.ao[i] += aoSum * share }
                if !out.mist.isEmpty { out.mist[i] += mistSum * share }
                if !out.shadow.isEmpty { out.shadow[i] += shadowSum * share }
                if !out.diffuse.isEmpty { out.diffuse[i] += diffSum * share }
                if !out.specular.isEmpty { out.specular[i] += specSum * share }
                if !out.indirect.isEmpty { out.indirect[i] += indSum * share }
                if near < out.nearest[i] {
                    out.nearest[i] = near
                    if !out.depth.isEmpty { out.depth[i] = near }
                    if !out.normal.isEmpty { out.normal[i] = facing }
                    if !out.position.isEmpty { out.position[i] = nearPos }
                    if !out.uv.isEmpty { out.uv[i] = nearUV }
                    if !out.motion.isEmpty, let closest {
                        out.motion[i] = trace.motion(origin: closest.origin, ray: closest.direction, hit: closest.hit, world: world) * motionScale
                    }
                }
                if seen.count > Self.slots {
                    seen.sort { $0.coverage != $1.coverage ? $0.coverage > $1.coverage : $0.id < $1.id }
                }
                for entry in seen {
                    let slots = (i * Self.slots)..<((i + 1) * Self.slots)
                    guard let k = slots.first(where: { out.matte[$0].coverage == 0 || out.matte[$0].id == entry.id }) else { continue }
                    out.matte[k] = (entry.id, out.matte[k].coverage + entry.coverage)
                }
            }
        }
        #if canImport(Dispatch)
        DispatchQueue.concurrentPerform(iterations: height, execute: row)
        #else
        for y in 0..<height { row(y) }
        #endif
        total += weight
        sampleCount += samples
        poses += 1
    }

    /// The filtered passes of every pose added so far.
    public func frame(names: [String] = []) -> PassFrame {
        var frame = PassFrame(width: width, height: height)
        frame.names = names
        frame.sampling["meridian/passPolicy"] = policy.rawValue
        frame.sampling["meridian/passFilter"] = "lens-nearest"
        frame.sampling["meridian/passSamples"] = String(sampleCount)
        frame.sampling["meridian/passPoses"] = String(poses)
        let scale = total > 0 ? 1 / total : 0
        frame.depth = Array(depth)
        frame.normal = Array(normal)
        frame.motion = Array(motion)
        frame.albedo = albedo.map { $0 * scale }
        frame.emission = emission.map { $0 * scale }
        if !position.isEmpty { frame.position = Array(position) }
        if !uv.isEmpty { frame.uv = Array(uv) }
        if !ao.isEmpty { frame.ao = ao.map { $0 * scale } }
        if !mist.isEmpty { frame.mist = mist.map { $0 * scale } }
        if !shadow.isEmpty { frame.shadow = shadow.map { $0 * scale } }
        if !diffuse.isEmpty { frame.diffuse = diffuse.map { $0 * scale } }
        if !specular.isEmpty { frame.specular = specular.map { $0 * scale } }
        if !indirect.isEmpty { frame.indirect = indirect.map { $0 * scale } }
        guard !matte.isEmpty else { return frame }
        frame.matte.reserveCapacity(width * height * PassFrame.matteRanks)
        for i in 0..<(width * height) {
            let ranked = matte[(i * Self.slots)..<((i + 1) * Self.slots)].filter { $0.coverage > 0 }
                .sorted { $0.coverage != $1.coverage ? $0.coverage > $1.coverage : $0.id < $1.id }
            for r in 0..<PassFrame.matteRanks { frame.matte.append(r < ranked.count ? (ranked[r].id, ranked[r].coverage * scale) : (0, 0)) }
        }
        return frame
    }
}

extension RenderJobPlan {
    static func checkPassSamples(_ item: RenderJobItem) throws {
        let configured = item.passSamples != nil || item.passPolicy != nil
        guard configured || item.matteSamples != nil else { return }
        func check(_ condition: Bool, _ message: String) throws { if !condition { throw RenderJobError(message) } }
        if configured {
            try check(item.passes?.isEmpty == false || item.grade?.requiredPasses.isEmpty == false,
                      "passSamples or passPolicy needs passes or a masked grade")
        }
        if let n = item.passSamples { try check((1...256).contains(n), "passSamples must be 1...256") }
        let lens = item.passSamples != nil || item.grade?.passSamples != nil
        let visible = (item.passPolicy ?? item.grade?.passPolicy) == .visible
        try check(item.matteSamples == nil || !(lens || visible),
                  "sampled passes take object coverage from their own samples; omit matteSamples")
    }

    /// Rays per pixel for passes sampled like the beauty; nil traces pixel centres.
    public var passSamples: Int? { passSampling(grade: item.grade).samples }
    public var passPolicy: PassPolicy { passSampling(grade: item.grade).policy }

    func passSampling(grade: CompositeStack?) -> (policy: PassPolicy, samples: Int?) {
        let active = grade?.requiredPasses.isEmpty == false ? grade : nil
        let policy = item.passPolicy ?? active?.passPolicy ?? .surface
        let samples = item.passSamples ?? (item.matteSamples == nil ? active?.passSamples : nil)
        return (policy, samples ?? (policy == .visible ? PassPolicy.defaultVisibleSamples : nil))
    }

    /// Sampled coordinates must belong to the same nearest hit as Z, N and motion.
    /// Lighting always comes from the beauty integrator when its buffers fit.
    func tracedPasses(_ requested: Set<RenderPass>, renderer: FrameRenderer, sampled: Bool) -> Set<RenderPass> {
        let available = timed ? renderer.tracedWithPasses != nil : renderer.renderWithPasses != nil
        guard settings.scale == 1, available else { return [] }
        var result = requested.intersection(RenderPass.tracedAOVs)
        if sampled { result.formIntersection(RenderPass.lightingAOVs) }
        if !result.isDisjoint(with: RenderPass.lightingAOVs), requested.contains(.emission) { result.insert(.emission) }
        return result
    }
}

extension PassTrace {
    /// The CPU path tracer's primary ray for one sample: its arithmetic, with
    /// the lens point drawn first from the sample's stream as the tracer does.
    func ray(_ x: Int, _ y: Int, offset: V2, optics: V4,
             rng: inout RaySampler) -> (origin: V3, direction: V3, minimum: Float, maximum: Float) {
        let p = (V2(Float(x), Float(y)) - center + offset) * pixelSize
        let offset = right * p.x - up * p.y
        var ray = orthographic ? forward : forward + offset
        var origin = orthographic ? offset : V3.zero
        if !orthographic && optics.z > 0 {
            let radius = optics.z * rng.next().squareRoot(), angle = 2 * Float.pi * rng.next()
            origin = (right * cosf(angle) + up * sinf(angle)) * radius
            ray -= origin / optics.y
        }
        let distance = length(ray)
        let direction = ray / distance
        var minimum = near * distance, maximum = far * distance
        clip(origin: origin, direction: direction, minimum: &minimum, maximum: &maximum)
        return (origin, direction, minimum, maximum)
    }

    /// Motion of a lens sample in pinhole pixels: where its surface point
    /// projects now, minus where that point projected in the previous scene.
    func motion(origin: V3, ray: V3, hit: RayHit?, world: RayWorld) -> V2 {
        guard let previous else { return .zero }
        if hit == nil && (orthographic || previous.camera.isOrthographic) { return .zero }
        // A sky ray is a direction at infinity and moves only with camera rotation.
        let now = hit.map { origin + ray * $0.distance } ?? ray
        let before = hit.map { prior(now, hit: $0, world: world) } ?? ray
        func pixel(_ point: V3, _ forward: V3, _ right: V3, _ up: V3, _ size: Float, _ minimum: Float, _ parallel: Bool) -> V2? {
            let z = dot(point, forward)
            guard z > minimum else { return nil }
            let divisor = parallel ? size : z * size
            return V2(center.x + dot(point, right) / divisor, center.y - dot(point, up) / divisor)
        }
        let camera = previous.camera
        guard let a = pixel(now, forward, right, up, pixelSize, 1e-6, orthographic),
              let b = pixel(before, camera.forward, camera.right, camera.up, previous.pixelSize,
                            hit == nil ? 1e-6 : camera.near * 0.5, camera.isOrthographic) else { return .zero }
        let delta = V2(a.x - b.x, b.y - a.y)
        return delta.x.isFinite && delta.y.isFinite ? delta : .zero
    }
}
