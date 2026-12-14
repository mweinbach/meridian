import Foundation

/// Seeded value noise. Integer hashing keeps every platform and thread count
/// on the same values; the seed changes the hash, not the domain, so large
/// seeds lose no precision.
struct EnvironmentNoise: Sendable {
    let seed: UInt32

    func value(_ p: V2) -> Float {
        @inline(__always) func corner(_ x: Int32, _ y: Int32) -> Float {
            var h = UInt32(bitPattern: x) &* 0x8da6_b343 ^ UInt32(bitPattern: y) &* 0xd816_3841 ^ seed &* 0xcb1a_b31f
            h = (h ^ (h >> 16)) &* 0x7feb_352d
            h = (h ^ (h >> 15)) &* 0x846c_a68b
            return Float(h ^ (h >> 16)) * 0x1p-32
        }
        let fx = p.x.rounded(.down), fy = p.y.rounded(.down)
        let x = Int32(max(-1e9, min(1e9, fx))), y = Int32(max(-1e9, min(1e9, fy)))
        let f = p - V2(fx, fy)
        let t = f * f * (V2(repeating: 3) - f * 2)
        let a = corner(x, y), b = corner(x &+ 1, y), c = corner(x, y &+ 1), d = corner(x &+ 1, y &+ 1)
        return (a + (b - a) * t.x) * (1 - t.y) + (c + (d - c) * t.x) * t.y
    }

    /// Fractal sum in 0...1. Octaves finer than `footprint` fade to their
    /// mean so distant, compressed noise near the horizon cannot alias.
    func fractal(_ start: V2, octaves: Int, footprint: Float) -> Float {
        var p = start, frequency: Float = 1
        var value: Float = 0, weight: Float = 1, total: Float = 0
        for _ in 0..<octaves {
            let detail = saturate(1.5 - footprint * frequency * 2)
            value += weight * (0.5 + (self.value(p) - 0.5) * detail)
            total += weight
            weight *= 0.5
            frequency *= 2.03
            p = V2(1.62 * p.x + 1.23 * p.y, -1.23 * p.x + 1.62 * p.y) * 1.25 + V2(19.4, 7.1)
        }
        return value / total
    }
}

/// Cloud cover projected from a layer above the eye, lit by the sun and
/// the sky. The projection depends only on direction, so it is seamless.
struct EnvironmentClouds: Sendable {
    let coverage, scale, height, opacity: Float
    let tint: V3
    let noise: EnvironmentNoise
    let sun: V3, sunlight: V3, ambient: V3

    init(_ layer: EnvironmentRecipe.Clouds, seed: UInt32, sun: V3, sunlight: V3, ambient: V3) {
        coverage = layer.coverage ?? 0.4
        scale = layer.scale ?? 1
        height = layer.height ?? 1
        opacity = layer.density ?? 0.85
        tint = layer.color ?? V3(repeating: 1)
        noise = EnvironmentNoise(seed: seed)
        self.sun = sun
        self.sunlight = sunlight
        self.ambient = ambient
    }

    /// Composite over the background. Returns the new radiance and the
    /// fraction of the background, and of anything behind it, that remains.
    func over(_ background: V3, _ d: V3, pixel: Float) -> (V3, Float) {
        guard coverage > 0, opacity > 0, d.y > 0 else { return (background, 1) }
        let curvature = 0.12 / height
        let lift = d.y + curvature
        let p = V2(d.x, d.z) * (1.3 / (scale * lift))
        let footprint = pixel * 1.3 / (scale * lift * lift)
        let f = noise.fractal(p, octaves: 7, footprint: footprint)
        // The quartic term closes the last gaps as coverage reaches 1.
        let threshold = 0.74 - 0.56 * coverage - 0.5 * powf(coverage, 4)
        let shape = saturate((f - threshold) / 0.16)
        let body = shape * shape * (3 - 2 * shape)
        let cover = body * opacity * softwareSmooth(0, 0.07, d.y)
        guard cover > 0 else { return (background, 1) }
        let toward = V2(sun.x, sun.z) * 0.35
        let g = noise.fractal(p + toward, octaves: 3, footprint: footprint)
        let lit = saturate(0.55 + 3 * (f - g))
        let mu = saturate(dot(d, sun))
        let mu2 = mu * mu, mu4 = mu2 * mu2
        let silver = 1 + 3 * mu4 * mu4 * (1 - 0.7 * body)
        let shade = 1 - 0.4 * body * (1 - lit)
        let direct = sunlight * ((0.3 + 0.7 * lit) * silver / .pi)
        let cloud = tint * (ambient * (0.8 + 0.2 * (1 - body)) + direct) * shade
        return (background * (1 - cover) + cloud * cover, 1 - cover)
    }
}

/// A flat emitter seen from the centre of the panorama. Its outline is drawn
/// in gnomonic coordinates, so the edges of a rectangle are straight lines.
struct StudioEmitter: Sendable {
    let center, right, up: V3
    let halfWidth, halfHeight, softness, inner: Float
    let shape: EnvironmentRecipe.StudioLight.Shape
    let radiance: V3
    let reach: Float

    init(_ light: EnvironmentRecipe.StudioLight) {
        shape = light.shape ?? .rect
        center = EnvironmentColor.direction(azimuth: light.azimuth ?? 0, elevation: light.elevation ?? 0)
        let defaults: (Float, Float) = switch shape {
        case .rect: (30, light.width ?? 30)
        case .strip: (6, 45)
        case .disc: (20, light.width ?? 20)
        case .ring: (30, light.width ?? 30)
        }
        let width = light.width ?? defaults.0, height = light.height ?? defaults.1
        halfWidth = tanf(width * .pi / 360)
        halfHeight = tanf((shape == .disc || shape == .ring ? width : height) * .pi / 360)
        softness = light.softness ?? 0.15
        inner = light.inner ?? 0.6
        let level = abs(center.y) > 0.9999 ? V3(1, 0, 0) : normalized(cross(center, V3(0, 1, 0)))
        let vertical = cross(level, center)
        let roll = (light.rotation ?? 0) * .pi / 180
        right = level * cosf(roll) + vertical * sinf(roll)
        up = vertical * cosf(roll) - level * sinf(roll)
        let chroma = light.temperature.map(EnvironmentColor.blackbody) ?? light.color ?? V3(repeating: 1)
        radiance = chroma * (light.radiance ?? 8)
        reach = atanf((halfWidth * halfWidth + halfHeight * halfHeight).squareRoot())
    }

    private func edge(_ inside: Float) -> Float {
        guard softness > 0 else { return inside >= 0 ? 1 : 0 }
        let t = saturate(inside / softness)
        return t * t * (3 - 2 * t)
    }

    /// Fraction of the light's radiance seen along `d`.
    func coverage(_ d: V3) -> Float {
        let k = dot(d, center)
        guard k > 0 else { return 0 }
        let x = dot(d, right) / (k * halfWidth), y = dot(d, up) / (k * halfHeight)
        switch shape {
        case .rect, .strip: return edge(1 - abs(x)) * edge(1 - abs(y))
        case .disc: return edge(1 - (x * x + y * y).squareRoot())
        case .ring:
            let q = (x * x + y * y).squareRoot()
            return edge(1 - q) * edge((q - inner) / max(0.05, 1 - inner))
        }
    }

    /// Radiance over a pixel around `d`, supersampled near the outline.
    func sample(_ d: V3, du: V3, dv: V3, margin: Float) -> V3 {
        guard dot(d, center) > cosf(min(.pi / 2, reach + margin)) else { return .zero }
        var total: Float = 0
        for a in 0..<3 {
            for b in 0..<3 {
                let s = normalized(d + du * (Float(a) - 1) / 3 + dv * (Float(b) - 1) / 3)
                total += coverage(s)
            }
        }
        return radiance * (total / 9)
    }
}
