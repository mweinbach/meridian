import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Auxiliary compositing data. Every renderer draws the same `RenderScene`, so
/// one portable primary-visibility trace serves raster and path-traced frames.
public enum RenderPass: String, Codable, CaseIterable, Sendable, Comparable {
    case depth, normal, albedo, emission, motion, object
    case position, uv, ao, mist, shadow, diffuse, specular, indirect

    /// Expanded AOV passes that path tracers can evaluate directly alongside beauty.
    public static let tracedAOVs: Set<RenderPass> = [
        .position, .uv, .ao, .mist, .shadow, .diffuse, .specular, .indirect
    ]
    /// Lighting component passes paired with beauty (`diffuse + specular + indirect + emission == beauty`).
    public static let lightingAOVs: Set<RenderPass> = [
        .diffuse, .specular, .indirect
    ]

    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }

    /// OpenEXR channel names, in the conventions Nuke, Resolve/Fusion and Blender read.
    public var channels: [String] {
        switch self {
        case .depth: ["Z"]
        case .normal: ["N.X", "N.Y", "N.Z"]
        case .albedo: ["albedo.R", "albedo.G", "albedo.B"]
        case .emission: ["emission.R", "emission.G", "emission.B"]
        case .motion: ["motion.u", "motion.v"]
        case .object: (0..<2).flatMap { i in ["R", "G", "B", "A"].map { "\(ObjectMatte.layer)0\(i).\($0)" } }
        case .position: ["P.X", "P.Y", "P.Z"]
        case .uv: ["UV.u", "UV.v"]
        case .ao: ["ao"]
        case .mist: ["mist"]
        case .shadow: ["shadow"]
        case .diffuse: ["diffuse.R", "diffuse.G", "diffuse.B"]
        case .specular: ["specular.R", "specular.G", "specular.B"]
        case .indirect: ["indirect.R", "indirect.G", "indirect.B"]
        }
    }
}

/// Planar pass data at one resolution. Missing passes are empty arrays.
public struct PassFrame: Sendable {
    public static let background: Float = 1e10
    public static let matteRanks = 4
    public let width, height: Int
    public var depth = [Float](), normal = [V3](), albedo = [V3](), emission = [V3]()
    /// Pixels in y-up image space: current position minus previous position.
    public var motion = [V2]()
    /// Ranked (Cryptomatte ID bits, coverage) pairs, `matteRanks` per pixel.
    public var matte = [(id: UInt32, coverage: Float)]()
    /// World-space primary hit position (`P.X/P.Y/P.Z`), zero on sky.
    public var position = [V3]()
    /// Primary hit texture coordinates (`UV.u/UV.v`), zero on sky.
    public var uv = [V2]()
    /// Ambient occlusion visibility in `0...1` (`1` open/sky, `0` occluded).
    public var ao = [Float]()
    /// Distance/fog mist factor in `0...1` (`0` at camera near, `1` at far or sky).
    public var mist = [Float]()
    /// Direct-light shadow visibility in `0...1` (`1` lit/sky/unlit, `0` fully shadowed).
    public var shadow = [Float]()
    /// Direct diffuse scene-linear radiance (`diffuse.R/G/B`).
    public var diffuse = [V3]()
    /// Direct specular scene-linear radiance (`specular.R/G/B`).
    public var specular = [V3]()
    /// Indirect / bounced / background scene-linear radiance (`indirect.R/G/B`).
    public var indirect = [V3]()
    public var names = [String]()
    /// Actual primary-data sampling, distinct from lighting accumulated alongside beauty.
    public var sampling = [String: String]()

    /// Add channels and Cryptomatte metadata to a multi-layer image.
    public func write(into image: inout ImageLayers) {
        precondition(image.width == width && image.height == height)
        image.attributes.merge(sampling) { _, value in value }
        if !depth.isEmpty { image.set("Z", depth) }
        if !normal.isEmpty {
            image.set("N.X", normal.map(\.x))
            image.set("N.Y", normal.map(\.y))
            image.set("N.Z", normal.map(\.z))
        }
        if !albedo.isEmpty { image.set(rgb: "albedo", albedo) }
        if !emission.isEmpty { image.set(rgb: "emission", emission) }
        if !motion.isEmpty {
            image.set("motion.u", motion.map(\.x))
            image.set("motion.v", motion.map(\.y))
        }
        if !position.isEmpty {
            image.set("P.X", position.map(\.x))
            image.set("P.Y", position.map(\.y))
            image.set("P.Z", position.map(\.z))
        }
        if !uv.isEmpty {
            image.set("UV.u", uv.map(\.x))
            image.set("UV.v", uv.map(\.y))
        }
        if !ao.isEmpty { image.set("ao", ao) }
        if !mist.isEmpty { image.set("mist", mist) }
        if !shadow.isEmpty { image.set("shadow", shadow) }
        if !diffuse.isEmpty { image.set(rgb: "diffuse", diffuse) }
        if !specular.isEmpty { image.set(rgb: "specular", specular) }
        if !indirect.isEmpty { image.set(rgb: "indirect", indirect) }
        if !matte.isEmpty {
            for layer in 0..<(Self.matteRanks / 2) {
                for (c, name) in ["R", "G", "B", "A"].enumerated() {
                    let rank = layer * 2 + c / 2, id = c % 2 == 0
                    image.set("\(ObjectMatte.layer)0\(layer).\(name)", (0..<(width * height)).map { p in
                        let entry = matte[p * Self.matteRanks + rank]
                        return id ? Float(bitPattern: entry.id) : entry.coverage
                    })
                }
            }
            let key = "cryptomatte/" + ObjectMatte.key + "/"
            image.attributes[key + "name"] = ObjectMatte.layer
            image.attributes[key + "hash"] = "MurmurHash3_32"
            image.attributes[key + "conversion"] = "uint32_to_float32"
            image.attributes[key + "manifest"] = ObjectMatte.manifest(names)
        }
    }

    /// The image a compositor isolates: per-pixel coverage of one entity.
    public func coverage(of entity: String) -> [Float] {
        let id = ObjectMatte.id(entity)
        return (0..<(width * height)).map { p in
            (0..<Self.matteRanks).reduce(0) { sum, r in
                let entry = matte[p * Self.matteRanks + r]
                return entry.id == id && entry.coverage > 0 ? sum + entry.coverage : sum
            }
        }
    }
}

/// Reuse one tracer across a sequence to share mesh BVHs between frames.
public final class PassTracer {
    let cache = RayCache()

    public init() {}

    /// Traces pixel centers for data passes and an n×n stratified grid for matte
    /// coverage. `previous` is the scene one 60 Hz tick earlier, for motion.
    /// Pass `samples` for lens sampling. The visible policy opts in automatically.
    public func render(_ scene: RenderScene, previous: RenderScene?, width: Int, height: Int,
                       passes: Set<RenderPass>, matteSamples: Int = 3, names: [String] = [],
                       policy: PassPolicy = .surface, samples: Int? = nil, seed: UInt32 = 0) -> PassFrame {
        precondition(RenderSettings.validSize(width, height) && (1...8).contains(matteSamples))
        if samples != nil || policy == .visible {
            precondition(samples.map { (1...256).contains($0) } ?? true)
            let filter = PassSamples(width: width, height: height, passes: passes, policy: policy)
            filter.add(self, scene: scene, previous: previous, samples: samples ?? PassPolicy.defaultVisibleSamples, seed: seed)
            return filter.frame(names: names)
        }
        var frame = PassFrame(width: width, height: height)
        frame.names = names
        guard !passes.isEmpty else { return frame }
        frame.sampling["meridian/passPolicy"] = PassPolicy.surface.rawValue
        frame.sampling["meridian/passFilter"] = "pinhole"
        if passes.contains(.object) { frame.sampling["meridian/matteGrid"] = String(matteSamples) }
        let world = cache.world(scene.allDraws)
        let trace = PassTrace(scene, previous: previous, world: world, width: width, height: height)
        let count = width * height
        let aovMask = RayAOVMask(passes)
        let shading = passes.contains(.normal) || passes.contains(.albedo) || passes.contains(.emission)
            || aovMask.contains(.ao) || aovMask.needsLighting
        var depth = [Float](repeating: PassFrame.background, count: passes.contains(.depth) ? count : 0)
        var normal = [V3](repeating: .zero, count: passes.contains(.normal) ? count : 0)
        var albedo = [V3](repeating: .zero, count: passes.contains(.albedo) ? count : 0)
        var emission = [V3](repeating: .zero, count: passes.contains(.emission) ? count : 0)
        var motion = [V2](repeating: .zero, count: passes.contains(.motion) ? count : 0)
        let ranks = PassFrame.matteRanks
        var matte = [(id: UInt32, coverage: Float)](repeating: (0, 0), count: passes.contains(.object) ? count * ranks : 0)
        let aovBuffers = aovMask.isEmpty ? nil : RayAOVBuffers(width: width, height: height, mask: aovMask)
        let lighting = shading ? SoftwareLighting(scene, extent: V2(Float(width), Float(height)) * 0.5 * trace.pixelSize,
                                                  shadows: nil, reflection: nil) : nil
        let needsDirect = !aovMask.isDisjoint(with: [.shadow, .diffuse, .specular])
        let rayLights = needsDirect ? RayLights(scene, sampling: true) : nil
        let eye = scene.camera.position
        let fog = max(0, scene.fogDensity)
        depth.withUnsafeMutableBufferPointer { depth in
        normal.withUnsafeMutableBufferPointer { normal in
        albedo.withUnsafeMutableBufferPointer { albedo in
        emission.withUnsafeMutableBufferPointer { emission in
        motion.withUnsafeMutableBufferPointer { motion in
        matte.withUnsafeMutableBufferPointer { matte in
            nonisolated(unsafe) let output = (depth, normal, albedo, emission, motion, matte)
            let row: @Sendable (Int) -> Void = { y in
                var weights = [(UInt32, Float)]()
                for x in 0..<width {
                    let i = y * width + x
                    let center = V2(Float(x) + 0.5, Float(y) + 0.5)
                    let ray = trace.ray(center)
                    let hit = world.hit(origin: ray.origin, direction: ray.direction, minimum: ray.minimum, maximum: ray.maximum)
                    if let hit {
                        let position = ray.origin + ray.direction * hit.distance
                        let z = dot(position, trace.forward)
                        if !output.0.isEmpty { output.0[i] = z }
                        if let aov = aovBuffers {
                            if !aov.position.isEmpty { aov.position[i] = V3(eye + D3(position)) }
                            if !aov.uv.isEmpty { aov.uv[i] = hit.uv }
                            if !aov.mist.isEmpty {
                                aov.mist[i] = computeMist(distance: hit.distance, axialDepth: z,
                                                          near: trace.near, far: trace.far, fogDensity: fog)
                            }
                        }
                        if let lighting {
                            let draw = world.draws[hit.draw]
                            let surface = SoftwareSurface.traced(hit, draw: draw, view: -ray.direction, position: position,
                                                                 footprint: (trace.orthographic ? 1 : hit.distance) * trace.pixelSize, lighting: lighting)
                            if !output.1.isEmpty { output.1[i] = normalized(surface.normal) }
                            if !output.2.isEmpty { output.2[i] = surface.base }
                            if !output.3.isEmpty {
                                output.3[i] = draw.material.tracedEmission(hit, draw: draw, direction: ray.direction,
                                    footprint: (trace.orthographic ? 1 : hit.distance) * trace.pixelSize, primary: true)
                            }
                            if let aov = aovBuffers {
                                if !aov.ao.isEmpty {
                                    var sum: Float = 0
                                    for k in 0..<8 {
                                        var aoRng = RaySampler(pixel: i, sample: k, seed: RayAOVMask.aoSeedSalt)
                                        sum += traceAmbientOcclusionSample(world: world, position: position, face: hit.geometric,
                                                                           normal: surface.normal, radius: RayAOVMask.defaultAORadius,
                                                                           rng: &aoRng)
                                    }
                                    aov.ao[i] = sum * 0.125
                                }
                                if let rayLights {
                                    let vertex = RayVertex(position: position, face: hit.geometric, view: -ray.direction,
                                                           surface: surface, kind: draw.material.kind,
                                                           frontFace: hit.frontFace, lightMask: draw.lightMask)
                                    var lRng = RaySampler(pixel: i, sample: 0, seed: 0)
                                    let rec = rayLights.directRecording(world, vertex, &lRng, last: true)
                                    if !aov.shadow.isEmpty { aov.shadow[i] = rec.shadowVisibility }
                                    if !aov.diffuse.isEmpty { aov.diffuse[i] = rec.diffuse }
                                    if !aov.specular.isEmpty { aov.specular[i] = pointwiseMax(.zero, rec.specular) }
                                }
                                if !aov.indirect.isEmpty {
                                    let env = lighting.imageLighting?.irradiance(surface.normal) ?? lighting.sky(surface.normal)
                                    aov.indirect[i] = pointwiseMax(.zero, surface.base * env * (surface.occlusion / Float.pi))
                                }
                            }
                        }
                    } else if let aov = aovBuffers {
                        if !aov.ao.isEmpty { aov.ao[i] = 1 }
                        if !aov.mist.isEmpty { aov.mist[i] = 1 }
                        if !aov.shadow.isEmpty { aov.shadow[i] = 1 }
                        if !aov.indirect.isEmpty, let lighting {
                            aov.indirect[i] = pointwiseMax(.zero, lighting.sky(ray.direction))
                        }
                    }
                    if !output.4.isEmpty { output.4[i] = trace.motion(center, origin: ray.origin, ray: ray.direction, hit: hit, world: world) }
                    if !output.5.isEmpty {
                        weights.removeAll(keepingCapacity: true)
                        let share = 1 / Float(matteSamples * matteSamples)
                        for sy in 0..<matteSamples {
                            for sx in 0..<matteSamples {
                                let p = V2(Float(x) + (Float(sx) + 0.5) / Float(matteSamples),
                                           Float(y) + (Float(sy) + 0.5) / Float(matteSamples))
                                let r = trace.ray(p)
                                let id = world.hit(origin: r.origin, direction: r.direction, minimum: r.minimum,
                                                   maximum: r.maximum).map { world.draws[$0.draw].object } ?? 0
                                if let k = weights.firstIndex(where: { $0.0 == id }) { weights[k].1 += share }
                                else { weights.append((id, share)) }
                            }
                        }
                        weights.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
                        for r in 0..<min(ranks, weights.count) { output.5[i * ranks + r] = weights[r] }
                    }
                }
            }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: height, execute: row)
            #else
            for y in 0..<height { row(y) }
            #endif
        }}}}}}
        frame.depth = depth
        frame.normal = normal
        frame.albedo = albedo
        frame.emission = emission
        frame.motion = motion
        frame.matte = matte
        if let aov = aovBuffers {
            let extra = aov.finish()
            frame.position = extra.position
            frame.uv = extra.uv
            frame.ao = extra.ao
            frame.mist = extra.mist
            frame.shadow = extra.shadow
            frame.diffuse = extra.diffuse
            frame.specular = extra.specular
            frame.indirect = extra.indirect
        }
        return frame
    }
}

/// Camera geometry for both poses. Draw offsets are camera-relative, so points
/// move between the two camera frames without large world coordinates.
struct PassTrace: Sendable {
    let forward, right, up: V3
    let orthographic: Bool
    let pixelSize, near, far: Float
    let waterClip: Float?
    let center: V2
    let previous: (camera: Camera, shift: V3, pixelSize: Float, draws: [Draw], match: [Int: Int])?

    init(_ scene: RenderScene, previous: RenderScene?, world: RayWorld, width: Int, height: Int) {
        let camera = scene.camera
        forward = camera.forward
        right = camera.right
        up = camera.up
        center = V2(Float(width), Float(height)) * 0.5
        orthographic = camera.isOrthographic
        pixelSize = camera.verticalExtent / center.y
        near = camera.near
        far = camera.far
        waterClip = scene.clipBelowWater ? scene.waterLevel.map { Float($0 - camera.position.y) } : nil
        guard let previous else {
            self.previous = nil
            return
        }
        // Pair each entity's draws by order within that entity, and only when the
        // topology agrees so the same triangle and barycentrics remain meaningful.
        func groups(_ draws: [Draw]) -> [UInt32: [Int]] {
            var result = [UInt32: [Int]]()
            for (i, draw) in draws.enumerated() where draw.object != 0 { result[draw.object, default: []].append(i) }
            return result
        }
        let old = groups(previous.allDraws), now = groups(scene.allDraws)
        var match = [Int: Int]()
        for (object, current) in now {
            guard let before = old[object] else { continue }
            for (a, b) in zip(current, before) {
                let x = scene.allDraws[a].mesh, y = previous.allDraws[b].mesh
                if x.vertices.count == y.vertices.count && x.indices.count == y.indices.count { match[a] = b }
            }
        }
        let shift = V3(camera.position - previous.camera.position)
        self.previous = (previous.camera, shift, previous.camera.verticalExtent / center.y, previous.allDraws, match)
    }

    func ray(_ pixel: V2) -> (origin: V3, direction: V3, minimum: Float, maximum: Float) {
        let p = (pixel - center) * pixelSize
        if orthographic {
            let origin = right * p.x - up * p.y
            var minimum = near, maximum = far
            clip(origin: origin, direction: forward, minimum: &minimum, maximum: &maximum)
            return (origin, forward, minimum, maximum)
        }
        let ray = forward + right * p.x - up * p.y
        let distance = length(ray)
        let direction = ray / distance
        var minimum = near * distance, maximum = far * distance
        clip(origin: .zero, direction: direction, minimum: &minimum, maximum: &maximum)
        return (.zero, direction, minimum, maximum)
    }

    /// Where the surface point at `position` was in the previous scene, in the previous camera's frame.
    func prior(_ position: V3, hit: RayHit, world: RayWorld) -> V3 {
        guard let previous else { return position }
        let draw = world.draws[hit.draw]
        guard let old = previous.match[hit.draw] else { return position + previous.shift }
        let mesh = draw.mesh, indices = mesh.indices, t = hit.triangle
        let a = mesh.vertices[Int(indices[t])].position, b = mesh.vertices[Int(indices[t + 1])].position
        let c = mesh.vertices[Int(indices[t + 2])].position
        let local = draw.unrotate(position - draw.offset) / draw.scale
        let w = barycentric(local, a, b, c)
        let before = previous.draws[old], prior = before.mesh
        let p = prior.vertices[Int(indices[t])].position * w.x + prior.vertices[Int(indices[t + 1])].position * w.y
            + prior.vertices[Int(indices[t + 2])].position * w.z
        return before.transform(p)
    }

    func motion(_ pixel: V2, origin: V3, ray: V3, hit: RayHit?, world: RayWorld) -> V2 {
        reprojection(pixel, origin: origin, ray: ray, hit: hit, world: world)?.motion ?? .zero
    }

    /// A motion AOV uses zero for invalid projections. History also needs to
    /// distinguish those from a stationary point and test its old axial depth.
    func reprojection(_ pixel: V2, origin: V3, ray: V3, hit: RayHit?, world: RayWorld) -> (motion: V2, depth: Float)? {
        guard let previous else { return nil }
        let camera = previous.camera
        // A sky ray is a direction at infinity and moves only with camera rotation.
        if hit == nil && camera.isOrthographic { return nil }
        let point = hit.map { prior(origin + ray * $0.distance, hit: $0, world: world) } ?? ray, direction = hit == nil
        let z = dot(point, camera.forward)
        guard z > (direction ? 1e-6 : camera.near * 0.5) else { return nil }
        let x = center.x + dot(point, camera.right) / ((camera.isOrthographic ? 1 : z) * previous.pixelSize)
        let y = center.y - dot(point, camera.up) / ((camera.isOrthographic ? 1 : z) * previous.pixelSize)
        let delta = V2(pixel.x - x, y - pixel.y)
        return delta.x.isFinite && delta.y.isFinite ? (delta, z) : nil
    }

    private func barycentric(_ p: V3, _ a: V3, _ b: V3, _ c: V3) -> V3 {
        let e0 = b - a, e1 = c - a, d = p - a
        let d00 = dot(e0, e0), d01 = dot(e0, e1), d11 = dot(e1, e1), d20 = dot(d, e0), d21 = dot(d, e1)
        let denominator = d00 * d11 - d01 * d01
        guard abs(denominator) > 1e-20 else { return V3(1, 0, 0) }
        let v = (d11 * d20 - d01 * d21) / denominator, w = (d00 * d21 - d01 * d20) / denominator
        return V3(1 - v - w, v, w)
    }
}
