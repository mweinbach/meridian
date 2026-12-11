import Foundation

extension RenderScene {
    /// Keep a fixed per-pixel budget even in a room full of spotlights.
    /// Each lane is an exact integer in a float uniform on Metal and GL.
    /// The low five bits index the existing light bank, the rest store the
    /// scattering gain in 1/4096 steps. Zero ends the list.
    @_spi(MeridianShaders) public var shaftUniform: V4 {
        guard fogDensity > 0 else { return .zero }
        var slots = V4.zero, scores = V4.zero
        for (i, light) in lights.enumerated() {
            guard let cone = light.cone, let gain = cone.scattering, gain > 0 else { continue }
            let p = V3(light.position - camera.position)
            // A nearby lamp aimed behind the shot must not evict a visible
            // shaft. Test the cone's farthest reach along the view axis.
            let front = camera.forward, depth = dot(p, front)
            if depth < camera.near || depth > camera.far {
                let facing = dot(normalized(cone.direction), front) * (depth < camera.near ? 1 : -1)
                let outside = cosf(cone.outer)
                let reach = facing >= outside ? 1 : facing * outside + sqrtf(max(0, 1 - facing * facing)) * sinf(cone.outer)
                guard light.radius * reach > max(camera.near - depth, depth - camera.far) else { continue }
            }
            let score = gain * light.color.max() * light.intensity / max(1, dot(p, p))
            guard score > scores.w else { continue }
            var slot = 3
            while slot > 0, score > scores[slot - 1] {
                slots[slot] = slots[slot - 1]
                scores[slot] = scores[slot - 1]
                slot -= 1
            }
            scores[slot] = score
            slots[slot] = max(1, (gain * 4096).rounded()) * 32 + Float(i)
        }
        return slots
    }
}

/// Single scattering along the visible camera segment. Prepare only the
/// selected lights once per view, including a lake's reflected camera.
struct LightScattering: Sendable {
    private let lamps: [Lamp]
    private let forward: V3
    private let near, far, height, density: Float
    private let mirrorHeight: Float?
    private let mist: V3

    init(_ scene: RenderScene) {
        forward = scene.camera.forward
        near = scene.camera.near
        far = scene.camera.far
        height = Float(scene.camera.position.y)
        density = scene.fogDensity
        let eye = scene.camera.position
        let phase = V2(Float(eye.x.truncatingRemainder(dividingBy: 4096)),
                       Float(eye.z.truncatingRemainder(dividingBy: 4096))) * 0.5 - scene.cloudOffset * 35
        mist = V3(phase, saturate(2 * (scene.weather?.rain ?? 0)))
        mirrorHeight = scene.clipBelowWater ? scene.waterLevel.map { Float($0 - scene.camera.position.y) } : nil
        let slots = scene.shaftUniform
        var active = [Lamp]()
        for i in 0..<4 {
            let word = Int(slots[i])
            if word == 0 { break }
            let light = LocalLight(scene.lights[word & 31], eye: scene.camera.position)
            active.append(Lamp(light, gain: Float(word >> 5) / 4096))
        }
        lamps = active
    }

    var active: Bool { !lamps.isEmpty }

    func radiance(_ ray: V3, distance: Float, origin: V3 = .zero) -> V3 {
        let cosine = dot(ray, forward)
        guard active, cosine > 0 else { return .zero }
        var start = near / cosine
        let end = min(distance, far / cosine)
        if let mirrorHeight {
            guard ray.y > 0 else { return .zero }
            start = max(start, (mirrorHeight - origin.y) / ray.y)
        }
        guard end > start else { return .zero }
        var light = V3.zero
        for lamp in lamps {
            let amount = lamp.integral(ray, origin, start, end, height + origin.y, density, mist)
            light += lamp.power * amount
        }
        return light
    }

    private struct Lamp: Sendable {
        let center, axis, power: V3
        let range2, core2, outer, edge: Float

        init(_ light: LocalLight, gain: Float) {
            center = light.center
            axis = V3(light.cone.x, light.cone.y, light.cone.z)
            power = light.radiance * gain
            range2 = 1 / light.position.w
            // Finite emitting aperture regularizes the inverse-square peak.
            core2 = min(4, max(0.0004, 0.000016 * range2))
            outer = max(0, light.cone.w)
            edge = light.power.w
        }

        func integral(_ ray: V3, _ origin: V3, _ start: Float, _ end: Float,
                      _ height: Float, _ density: Float, _ mist: V3) -> Float {
            // Put x = 0 at the closest point to the source and orient x in
            // the direction of increasing cone depth. The forward cone is
            // a + b*x >= outer*sqrt(rho² + x²). This rejects the back cone.
            let p = center - origin, t = dot(p, ray)
            let offset = ray * t - p
            let rho2 = dot(offset, offset)
            guard rho2 < range2 else { return 0 }
            let a = dot(offset, axis), slope = dot(ray, axis), b = abs(slope)
            let k = outer * outer - b * b
            let disc = a * a - k * rho2
            guard k < 0 || (a > 0 && disc > 0) else { return 0 }
            let halfLength = sqrtf(range2 - rho2)
            var lo = max(-halfLength, slope < 0 ? t - end : start - t)
            var hi = min(halfLength, slope < 0 ? t - start : end - t)
            guard hi > lo else { return 0 }
            let root = outer * sqrtf(disc)
            if a > 0 {
                // Rationalize the near root so a ray almost parallel to a
                // generator of the cone does not lose its entry distance.
                let q = a * b + root
                if q > 0 { lo = max(lo, (outer * outer * rho2 - a * a) / q) }
                if k > 0 { hi = min(hi, q / k) }
            } else {
                lo = max(lo, (a * b - root) / k)
            }
            guard hi > lo else { return 0 }

            // Four-point Gauss quadrature in u = x/(q + |x|) concentrates
            // samples near the lamp even when looking straight up the beam.
            // The Jacobian absorbs the softened inverse-square falloff.
            let q = sqrtf(rho2 + core2)
            let first = lo / (q + abs(lo)), span = hi / (q + abs(hi)) - first
            // Long columns average over many rain pockets. Suppress the
            // variation before sparse samples can form rings around a lamp.
            let contrast = 1.1 * mist.z / (1 + 0.008 * (hi - lo) * (hi - lo))
            let nodes = V4(0.06943184, 0.33000948, 0.66999052, 0.93056816)
            let weights = V4(0.17392742, 0.32607258, 0.32607258, 0.17392742)
            var sum: Float = 0
            for i in 0..<4 {
                let u = first + span * nodes[i], v = 1 - abs(u)
                let x = q * u / v, r2 = rho2 + x * x
                let r = sqrtf(max(1e-12, r2))
                let angular = saturate(((a + b * x) / r - outer) * edge)
                let fade = saturate(1 - r2 / range2)
                let cone = angular * angular * (3 - 2 * angular) * fade * fade
                let delta = slope < 0 ? -x : x
                let depth = t + delta
                let y = height + ray.y * depth
                let fog = density * expf(-0.0048 * max(0, y))
                // Henyey-Greenstein phase with g = 0.42 and albedo 0.92.
                let phase = 1.1764 + 0.84 * delta / r
                var scatter = fog * expf(-fog * (depth + r)) / (phase * sqrtf(phase))
                if contrast > 0 {
                    let point = origin + ray * depth
                    let cell = V2(mist.x, mist.y) + V2(point.x, point.z) * 0.5 + V2(0.34, -0.47) * y
                    scatter *= 1 + contrast * (softwareNoise(cell, mask: 2047) - 0.5)
                }
                sum += weights[i] * cone * scatter / (u * u + v * v)
            }
            return 0.06030 * sum * span / q
        }
    }
}
