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
    /// Entities tracked per pixel before ranking. A pixel that sees more keeps the first it meets.
    static let slots = 8
    public let width, height: Int
    private var total: Float = 0
    private let albedo, emission, normal: UnsafeMutableBufferPointer<V3>
    private let depth, nearest: UnsafeMutableBufferPointer<Float>
    private let motion: UnsafeMutableBufferPointer<V2>
    private let matte: UnsafeMutableBufferPointer<(id: UInt32, coverage: Float)>

    public init(width: Int, height: Int, passes: Set<RenderPass>) {
        precondition(RenderSettings.validSize(width, height))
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
    }

    deinit {
        for buffer in [albedo, emission, normal] { buffer.deallocate() }
        for buffer in [depth, nearest] { buffer.deallocate() }
        motion.deallocate()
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
        let lighting = albedo.isEmpty && normal.isEmpty ? nil
            : SoftwareLighting(scene, extent: V2(Float(width), Float(height)) * 0.5 * trace.pixelSize, shadows: nil, reflection: nil)
        let footprint = trace.pixelSize / Float(samples).squareRoot(), share = weight / Float(samples)
        let width = width
        nonisolated(unsafe) let out = self
        let row: @Sendable (Int) -> Void = { y in
            var seen = [(id: UInt32, coverage: Float)]()
            for x in 0..<width {
                let i = y * width + x
                var colour = V3.zero, light = V3.zero, near = Float.infinity, facing = V3.zero
                var closest: (origin: V3, direction: V3, hit: RayHit?)?
                seen.removeAll(keepingCapacity: true)
                for s in 0..<samples {
                    var rng = RaySampler(pixel: i, sample: s, seed: seed)
                    let offset = RaySampler.offset(pixel: i, sample: s, samples: samples, seed: seed)
                    let ray = trace.ray(x, y, offset: offset, optics: optics, rng: &rng)
                    let hit = world.hit(origin: ray.origin, direction: ray.direction, minimum: ray.minimum, maximum: ray.maximum)
                    var z = PassFrame.background, n = V3.zero, id: UInt32 = 0
                    if let hit {
                        let position = ray.origin + ray.direction * hit.distance, draw = world.draws[hit.draw]
                        z = dot(position, trace.forward)
                        id = draw.object
                        light += draw.material.tracedEmission(hit, draw: draw, direction: ray.direction,
                                                              footprint: hit.distance * footprint, primary: true)
                        if let lighting {
                            let surface = SoftwareSurface.traced(hit, draw: draw, view: -ray.direction, position: position,
                                                                 footprint: hit.distance * footprint, lighting: lighting)
                            colour += surface.base
                            n = normalized(surface.normal)
                        }
                    }
                    if z < near {
                        near = z
                        facing = n
                        closest = (ray.origin, ray.direction, hit)
                    }
                    if out.matte.isEmpty { continue }
                    if let k = seen.firstIndex(where: { $0.id == id }) { seen[k].coverage += share }
                    else { seen.append((id, share)) }
                }
                if !out.albedo.isEmpty { out.albedo[i] += colour * share }
                if !out.emission.isEmpty { out.emission[i] += light * share }
                if near < out.nearest[i] {
                    out.nearest[i] = near
                    if !out.depth.isEmpty { out.depth[i] = near }
                    if !out.normal.isEmpty { out.normal[i] = facing }
                    if !out.motion.isEmpty, let closest {
                        out.motion[i] = trace.motion(origin: closest.origin, ray: closest.direction, hit: closest.hit, world: world) * motionScale
                    }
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
    }

    /// The filtered passes of every pose added so far.
    public func frame(names: [String] = []) -> PassFrame {
        var frame = PassFrame(width: width, height: height)
        frame.names = names
        let scale = total > 0 ? 1 / total : 0
        frame.depth = Array(depth)
        frame.normal = Array(normal)
        frame.motion = Array(motion)
        frame.albedo = albedo.map { $0 * scale }
        frame.emission = emission.map { $0 * scale }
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
        guard let n = item.passSamples else { return }
        func check(_ condition: Bool, _ message: String) throws { if !condition { throw RenderJobError(message) } }
        try check((1...256).contains(n), "passSamples must be 1...256")
        try check(item.passes?.isEmpty == false, "passSamples needs passes")
        try check(item.matteSamples == nil, "passSamples takes object coverage from its own samples; omit matteSamples")
    }

    /// Rays per pixel for passes sampled like the beauty; nil traces pixel centres.
    public var passSamples: Int? { item.passSamples }
}

extension PassTrace {
    /// The CPU path tracer's primary ray for one sample: its arithmetic, with
    /// the lens point drawn first from the sample's stream as the tracer does.
    func ray(_ x: Int, _ y: Int, offset: V2, optics: V4,
             rng: inout RaySampler) -> (origin: V3, direction: V3, minimum: Float, maximum: Float) {
        let p = (V2(Float(x), Float(y)) - center + offset) * pixelSize
        var ray = forward + right * p.x - up * p.y, origin = V3.zero
        if optics.z > 0 {
            let radius = optics.z * rng.next().squareRoot(), angle = 2 * Float.pi * rng.next()
            origin = (right * cosf(angle) + up * sinf(angle)) * radius
            ray -= origin / optics.y
        }
        let distance = length(ray)
        return (origin, ray / distance, near * distance, far * distance)
    }

    /// Motion of a lens sample in pinhole pixels: where its surface point
    /// projects now, minus where that point projected in the previous scene.
    func motion(origin: V3, ray: V3, hit: RayHit?, world: RayWorld) -> V2 {
        guard let previous else { return .zero }
        // A sky ray is a direction at infinity and moves only with camera rotation.
        let now = hit.map { origin + ray * $0.distance } ?? ray
        let before = hit.map { prior(now, hit: $0, world: world) } ?? ray
        func pixel(_ point: V3, _ forward: V3, _ right: V3, _ up: V3, _ size: Float, _ minimum: Float) -> V2? {
            let z = dot(point, forward)
            guard z > minimum else { return nil }
            return V2(center.x + dot(point, right) / (z * size), center.y - dot(point, up) / (z * size))
        }
        let camera = previous.camera
        guard let a = pixel(now, forward, right, up, pixelSize, 1e-6),
              let b = pixel(before, camera.forward, camera.right, camera.up, previous.pixelSize,
                            hit == nil ? 1e-6 : camera.near * 0.5) else { return .zero }
        let delta = V2(a.x - b.x, b.y - a.y)
        return delta.x.isFinite && delta.y.isFinite ? delta : .zero
    }
}
