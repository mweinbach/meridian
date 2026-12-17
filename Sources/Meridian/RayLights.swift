import Foundation

struct RayVertex {
    let position, face: V3
    let epsilon: Float
    let bsdf: RayBSDF
    let foliage: Bool

    init(position: V3, face: V3, view: V3, surface: SoftwareSurface, kind: SurfaceKind) {
        self.position = position
        self.face = face
        epsilon = max(0.00001, max(abs(position.x), abs(position.y), abs(position.z)) * (12 * Float.ulpOfOne))
        bsdf = RayBSDF(surface, view: view, water: kind == .water || kind == .liquid)
        foliage = kind == .foliage
    }

    func offset(toward direction: V3) -> V3 {
        position + face * (dot(direction, face) < 0 ? -epsilon : epsilon)
    }

    func response(_ light: V3) -> (factor: V3, pdf: Float) {
        if dot(face, light) > 0 || bsdf.character.active { return bsdf.evaluate(light) }
        guard foliage else { return (.zero, 0) }
        let forward = saturate(-dot(bsdf.view, light))
        let through = saturate(-dot(bsdf.frame.z, light)) * (0.35 + 0.65 * forward * forward)
        return (bsdf.diffuse * (through / Float.pi), 0)
    }
}

struct RayLights: Sendable {
    private let points: [LocalLight]
    private let sun: RayFrame
    private let sunColor: V3
    private let sunSpread: Float
    let emitters: RayEmitters?
    private let total: Float
    let environment: RayEnvironment?
    private let sampling: Bool

    /// Whether a path's last vertex has light to look for along a scattered
    /// ray: emitting surfaces, or an environment bright enough to sample.
    var gathers: Bool { emitters != nil || environment != nil }

    /// `sampling` off leaves emitters and the environment to be found by
    /// scattered rays alone: slower to converge, and the same answer.
    init(_ scene: RenderScene, sampling: Bool = true) {
        self.sampling = sampling
        sun = RayFrame(normalized(scene.sunDirection))
        sunColor = scene.sunColor
        sunSpread = scene.effects.map { 1 - cosf($0.sunAngle) } ?? 0.0000108
        points = scene.lights.map { LocalLight($0, eye: scene.camera.position) }
        let list = RayEmitters(scene.allDraws)
        emitters = list.total > 0 ? list : nil
        total = emitters?.total ?? 0
        environment = RayEnvironment(scene.imageLighting)
    }

    /// MIS weight for image light reached by a BSDF-sampled ray. One when
    /// the environment is not sampled directly or the previous event was not.
    func environmentWeight(_ direction: V3, previousPDF: Float) -> Float {
        guard sampling, let environment, previousPDF > 0 else { return 1 }
        return weight(previousPDF, against: environment.pdf(direction))
    }

    // Power heuristic. Work with ratios to avoid squaring large densities.
    private func weight(_ pdf: Float, against other: Float) -> Float {
        let ratio = other / pdf
        return 1 / (1 + ratio * ratio)
    }

    /// Light a surface emits toward the ray that hit it, weighted against
    /// the chance that direct sampling at the previous vertex chose this point.
    func emission(_ color: V3, hit: RayHit, view: V3, previousPDF: Float) -> V3 {
        guard sampling, previousPDF > 0, let emitters, color != .zero else { return color }
        let cosine = dot(hit.geometric, view)
        guard cosine > 0 else { return .zero }
        let density = emitters.density(draw: hit.draw, triangle: hit.triangle / 3, weights: V2(hit.weights.y, hit.weights.z))
        let lightPDF = (density / total) * hit.distance * hit.distance / cosine
        return color * weight(previousPDF, against: lightPDF)
    }

    private func visible(_ world: RayWorld, _ vertex: RayVertex, _ light: V3, _ target: V3) -> Bool {
        let origin = vertex.offset(toward: light)
        let segment = target - origin
        let distance = length(segment)
        let margin = max(vertex.epsilon, distance * (12 * Float.ulpOfOne))
        if distance <= margin { return true }
        return !world.occluded(origin: origin, direction: segment / distance, minimum: 0,
                               maximum: distance - margin, skipWater: true)
    }

    func direct(_ world: RayWorld, _ v: RayVertex, _ rng: inout RaySampler, last: Bool) -> V3 {
        var result = V3.zero
        if sunColor != .zero {
            // Uniform solid-angle sampling over the solar disc. Sun color is
            // integrated irradiance, so disc radiance and the PDF cancel.
            let direction = sun.world(RayFrame.spherical(1 - sunSpread * rng.next(), 2 * .pi * rng.next()))
            let factor = v.response(direction).factor
            if factor != .zero && !world.occluded(origin: v.offset(toward: direction), direction: direction,
                                                 minimum: 0, maximum: .infinity, skipWater: true) {
                result += factor * sunColor
            }
        }
        for point in points {
            let delta = point.center - v.position
            let squared = dot(delta, delta)
            let falloff = 1 - squared * point.position.w
            guard squared > 0, falloff > 0 else { continue }
            let direction = delta / squared.squareRoot()
            let cone = point.weight(towardLight: direction)
            guard cone > 0 else { continue }
            let factor = v.response(direction).factor
            guard factor != .zero, visible(world, v, direction, point.center) else { continue }
            result += factor * point.radiance * (cone * falloff * falloff / max(0.01, squared))
        }
        guard sampling else { return result }
        if total > 0 { result += areaLight(world, v, &rng, last: last) }
        if let environment { result += imageLight(environment, world, v, &rng, last: last) }
        return result
    }

    private func imageLight(_ environment: RayEnvironment, _ world: RayWorld, _ v: RayVertex,
                            _ rng: inout RaySampler, last: Bool) -> V3 {
        let (direction, pdf) = environment.sample(&rng)
        guard pdf > 0 else { return .zero }
        let response = v.response(direction)
        guard response.factor != .zero, !world.occluded(origin: v.offset(toward: direction), direction: direction,
                                                        minimum: 0, maximum: .infinity, skipWater: true) else { return .zero }
        let mis: Float = last ? 1 : weight(pdf, against: response.pdf)
        return response.factor * environment.lighting.radiance(direction) * (mis / pdf)
    }

    private func areaLight(_ world: RayWorld, _ v: RayVertex, _ rng: inout RaySampler, last: Bool) -> V3 {
        guard let emitters else { return .zero }
        let patch = emitters.pick(rng.next()), draw = world.draws[Int(patch.draw)]
        let mesh = draw.mesh, i = Int(patch.triangle) * 3
        let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
        let c = mesh.vertices[Int(mesh.indices[i + 2])]
        let r = rng.next().squareRoot(), t = rng.next()
        var w = V3(1 - r, r * (1 - t), r * t)
        let table = emitters.tables[Int(patch.draw)]
        if table.divisions > 1 {
            let inner = RayEmitters.point(Int(patch.cell), divisions: Int(table.divisions), V2(w.y, w.z))
            w = V3(1 - inner.x - inner.y, inner.x, inner.y)
        }
        let material = draw.material
        let uv = a.uv * w.x + b.uv * w.y + c.uv * w.z
        if material.alphaCutoff > 0, let map = material.albedo {
            if map.sample(uv, lod: 0).w < material.alphaCutoff { return .zero }
        }
        let emitted = material.emitted(draw, triangle: i, at: V2(w.y, w.z))
        guard emitted != .zero else { return .zero }
        let target = draw.transform(a.position * w.x + b.position * w.y + c.position * w.z)
        let delta = target - v.position
        let squared = dot(delta, delta)
        guard squared > v.epsilon * v.epsilon else { return .zero }
        let direction = delta / squared.squareRoot()
        let response = v.response(direction)
        guard response.factor != .zero else { return .zero }
        let edge1 = draw.transform(b.position - a.position) - draw.offset
        let edge2 = draw.transform(c.position - a.position) - draw.offset
        let cosine = abs(dot(direction, cross(edge1, edge2))) / (2 * patch.area)
        guard cosine > 0, visible(world, v, direction, target) else { return .zero }
        let density = emitters.densities[Int(table.first) + Int(patch.triangle) * table.stride + Int(patch.cell)]
        let pdf = (density / total) * squared / cosine
        let mis: Float = last ? 1 : weight(pdf, against: response.pdf)
        return response.factor * emitted * (mis / pdf)
    }
}
