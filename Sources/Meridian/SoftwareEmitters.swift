import Foundation

/// The ray worlds the software rasteriser casts emitter shadows through,
/// kept between frames so that a mesh's tree is built once.
final class SoftwareRays: @unchecked Sendable {
    private let lock = NSLock()
    private let cache = RayCache()

    func world(_ draws: [Draw]) -> RayWorld {
        lock.lock()
        defer { lock.unlock() }
        return cache.world(draws)
    }
}

/// A scene's emitting surfaces as the software rasteriser lights from them:
/// the fitted lights, the tiles each one reaches, and the geometry that the
/// largest few are occluded by.
struct SoftwareEmitters: Sendable {
    /// Shadow rays along each side of the pattern cast at one light.
    static let side = 4

    let set: EmitterLights
    private let grid: LightGrid
    private let world: RayWorld?

    /// Nil when nothing in the scene lights it by emission, which leaves the
    /// frame exactly as it is drawn without this.
    init?(_ scene: RenderScene, aspect: Float, rays: SoftwareRays?) {
        set = EmitterLights(scene, shadows: rays != nil)
        guard !set.isEmpty else { return nil }
        grid = LightGrid(scene.camera, aspect: aspect, lights: set.lights)
        world = set.slots.isEmpty ? nil : rays?.world(scene.allDraws)
    }

    /// Share of a light that reaches a point past the rest of the scene.
    /// Whatever the rays meet of the emitting draw itself is the light. Each
    /// ray counts for as much as the part of the light it is cast at gives
    /// the point: a wide floor lights what stands on it mostly from close by,
    /// and something far across it hides little of that.
    private func seen(_ light: SurfaceLight, from p: V3, face: V3, uv: V2) -> Float {
        guard let world, light.radiance.w >= 0 else { return 1 }
        let source = set.slots[Int(light.radiance.w)].draw
        let lift = face * (0.001 * max(1, abs(p).max()))
        let flat = light.center.w == SurfaceLight.rectangle || light.center.w == SurfaceLight.sheet
        let facing = light.facing
        // The pattern moves from pixel to pixel, which trades the bands of
        // a fixed pattern for fine grain.
        var h = (uv.x.bitPattern &* 0x8da6b343) ^ (uv.y.bitPattern &* 0xd8163841)
        h = (h ^ (h >> 16)) &* 0x7feb352d
        h = (h ^ (h >> 15)) &* 0x846ca68b
        h ^= h >> 16
        let shift = V2(Float(h & 0xffff), Float(h >> 16)) / 65536
        var lit: Float = 0, counted: Float = 0
        light.each(from: p, count: Self.side, shift: shift) { target in
            // The part of a light behind the surface is already left out of
            // what it is given, so it is left out of the share that arrives.
            let reach = target - p, above = dot(face, reach), d2 = dot(reach, reach)
            guard above > 0, d2 > 1e-10 else { return }
            var weight = above / (d2 * d2.squareRoot())
            if flat { weight *= abs(dot(facing, reach)) / d2.squareRoot() }
            guard weight > 0, weight.isFinite else { return }
            counted += weight
            let origin = p + lift
            let delta = target - origin, distance = length(delta)
            guard distance > 1e-5 else { lit += weight; return }
            let hit = world.hit(origin: origin, direction: delta / distance, minimum: 0,
                                maximum: distance * 0.999, asShadow: true)
            if hit == nil || hit!.draw == source { lit += weight }
        }
        return counted > 0 ? lit / counted : 1
    }

    /// Light from every emitter that reaches a point, less those in `own`.
    ///
    /// The diffuse part is the light's form factor, exact for a rectangle
    /// and a sphere above the horizon. The glossy part takes the point of the
    /// light nearest the mirror direction and widens the highlight for the
    /// angle the light fills, so a smooth surface shows the light's own
    /// brightness and a rough one the right total. A mapped light is read
    /// from its tile, where the surface is lit from and where it mirrors. `point`, for surfaces with a
    /// response of their own, is given the mean direction instead.
    func light(at p: V3, uv: V2, normal n: V3, geometric: V3, view v: V3, own: UInt32, diffuse: V3, f0: V3,
               roughness: Float, point: ((V3) -> V3)?) -> V3 {
        var mask = grid.mask(at: uv) & ~own
        guard mask != 0 else { return .zero }
        let nv = max(0.001, dot(n, v)), r = n * (2 * dot(n, v)) - v
        let k = (roughness + 1) * (roughness + 1) * 0.125
        let alpha = roughness * roughness, a2 = max(1e-5, alpha * alpha)
        let one = V3(repeating: 1)
        var sum = V3.zero
        while mask != 0 {
            let index = mask.trailingZeroBitCount, light = set.lights[index]
            mask &= mask - 1
            guard let g = EmitterMath.gather(light, at: p, normal: n, reflected: r, spread: alpha) else { continue }
            let reach = g.fade * g.fade * seen(light, from: p, face: geometric, uv: uv)
            guard reach > 0 else { continue }
            let tile = set.tiles[index]
            let radiance = light.color * reach * (tile?.sample(V2(g.spot.x, g.spot.y), lod: g.spot.z) ?? one)
            if let point {
                sum += point(g.toward) * radiance * (Float.pi * g.form / max(0.05, dot(n, g.toward)))
                continue
            }
            let shine = light.color * reach * (tile?.sample(V2(g.glint.x, g.glint.y), lod: g.glint.z) ?? one)
            let mean = normalized(v + g.toward), edge = 1 - saturate(dot(v, mean)), e2 = edge * edge
            sum += (one - f0) * (1 - e2 * e2 * edge) * diffuse * radiance * g.form
            let nl = dot(n, g.mirror)
            guard nl > 0 else { continue }
            let h = normalized(v + g.mirror), nh = saturate(dot(n, h))
            let grazing = 1 - saturate(dot(v, h)), g2 = grazing * grazing
            let fresnel = f0 + (one - f0) * (g2 * g2 * grazing)
            let d = 1 + (a2 - 1) * nh * nh
            let masking = 0.25 / ((nv * (1 - k) + k) * (nl * (1 - k) + k))
            let widened = a2 * nv / (a2 * nv + g.solid / (4 * Float.pi))
            sum += fresnel * shine * (a2 / (Float.pi * d * d) * masking * widened * nl * g.solid)
        }
        return sum
    }
}
