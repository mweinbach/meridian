import Foundation

/// Direct-light response shared by the software rasterizer and path tracer.
/// The profile mask is the fourth channel of the linear ORM texture.
struct CharacterLighting: Sendable {
    let kind: SurfaceKind
    let mask: Float
    var profile = V3.zero
    var film: SkinFilm?

    var active: Bool { (kind == .hair || kind == .skin || kind == .fabric || kind == .eye) && mask > 0 }
    var hasCornea: Bool { kind == .eye && profile != .zero }

    func diffuseNormal(_ n: V3) -> V3 {
        guard hasCornea else { return n }
        return normalized(mix(n, normalized(profile), saturate(length(profile) - 1) * mask))
    }

    /// The groom's V coordinate falls from root to tip. Project the UV
    /// derivative into the shading plane, including on bent, scaled locks.
    mutating func orient(_ bitangent: V3, normal n: V3) {
        profile = normalized(n * dot(n, bitangent) - bitangent)
        if profile == .zero { profile = RayFrame(n).y }
    }

    func response(_ standard: V3, base: V3, normal n: V3, view v: V3, light l: V3, roughness: Float) -> V3 {
        guard active else { return standard }
        let nl = dot(n, l)
        let front = saturate(nl)
        let forward = saturate(-dot(v, l))
        let back = saturate(-nl) * forward * forward
        if kind == .skin {
            // Wavelength-dependent normalized wrap around the terminator,
            // with a warm forward-scattering lobe for thin backlit features.
            let wrap = V3(0.48, 0.24, 0.12)
            let sum = wrap + 1
            let w = wrap + nl
            let scatter = V3(max(0, w.x), max(0, w.y), max(0, w.z)) / (sum * sum)
            let through = V3(0.42, 0.085, 0.035) * back
            if let film {
                let wrapped = scatter + through * saturate(1 - base.max())
                let diffuse = base * (0.18 * front + wrapped * 0.82)
                let lit = film.response(diffuse, normal: n, view: v, light: l, front: front, roughness: roughness)
                return mix(standard, lit, mask)
            }
            let diffuse = scatter - front + through
            let adjusted = standard + base * diffuse * (0.82 * mask / Float.pi)
            return V3(max(0, adjusted.x), max(0, adjusted.y), max(0, adjusted.z))
        }
        // Two longitudinal lobes at opposite cuticle shifts. The broader
        // secondary reflection picks up pigment from the interior of the fibre.
        let h = normalized(v + l)
        if kind == .eye {
            // A smooth, wet interface over diffusely reflecting tissue. The
            // iris and pupil use the curvature of the overlying cornea for
            // the clear reflection. The glint follows both light and gaze.
            let nv = max(0.001, dot(n, v)), nh = saturate(dot(n, h))
            let a = max(hasCornea ? 0.015 : 0.025, roughness * roughness), a2 = a * a
            let d = 1 - nh * nh + a2 * nh * nh
            let f0: Float = hasCornea ? 0.021 : 0.025
            let fresnel = f0 + (1 - f0) * powf(1 - saturate(dot(v, h)), 5)
            let vSmith = front * sqrtf(a2 + (1 - a2) * nv * nv) + nv * sqrtf(a2 + (1 - a2) * front * front)
            let specular = min(32, fresnel * front * a2 / (2 * Float.pi * d * d * max(0.001, vSmith)))
            var cosine = saturate((nl + 0.14) / 1.14)
            if hasCornea {
                let eta: Float = 1 / 1.336
                let inside = sqrtf(1 - eta * eta * (1 - front * front))
                let innerLight = l * eta + n * (inside - eta * front)
                let iris = normalized(profile)
                // Transmitted flux is limited by the area presented to the
                // source, even when refraction steers light toward the iris.
                let focus = min(1.30, max(0.72, 1 + 0.55 * (dot(iris, l) - nl)))
                let incidence = saturate(dot(iris, innerLight)) * (front / inside) * focus
                cosine += (incidence - cosine) * saturate(length(profile) - 1)
            }
            let diffuse = base * ((1 - fresnel) * cosine / Float.pi)
            return mix(standard, diffuse + specular, mask)
        }
        if kind == .fabric {
            // Charlie microfiber distribution with a soft, tinted backlight.
            let nh = saturate(dot(n, h)), nv = saturate(dot(n, v))
            let power = 1 / max(0.08, roughness)
            let distribution = (2 + power) * powf(1 - nh * nh, 0.5 * power) / (2 * .pi)
            let sheen = front * distribution / max(0.004, 4 * (front + nv - front * nv))
            let tint = V3(repeating: 0.18) + base * 0.82
            return standard + mask * (tint * (0.42 * sheen) + base * (0.13 * back))
        }
        let strand = profile
        let th = dot(strand, h), nh = dot(n, h)
        let primary = th + 0.075 * nh, secondary = th - 0.18 * nh
        let sharpness = 14 + 122 * (1 - roughness) * (1 - roughness)
        let glint = exp2f(-sharpness * primary * primary)
        let tint = exp2f(-sharpness * 0.32 * secondary * secondary)
        let tl = dot(strand, l)
        let crossLight = saturate(1 - tl * tl).squareRoot()
        // A lock contains many self-shadowed fibers. Preserve pigment and
        // strand variation instead of giving an entire card a white streak.
        let sheen = (V3(repeating: 0.008) + base * 0.17) * glint + base * (0.16 * tint)
        let fiber = base * ((0.68 * front + 0.32 * crossLight + 0.48 * back) / Float.pi)
        return mix(standard, fiber + sheen * (front * crossLight), mask)
    }
}

extension SoftwareSurface {
    mutating func filterNormal(_ encoded: V3) {
        // Normal maps store the mean vector in the mip chain. Lost length
        // represents unresolved slopes and should broaden the specular lobe.
        let m = encoded * 2 - V3(repeating: 1)
        let variance = min(0.18, 0.45 * max(0, 1 - length(m)))
        roughness = saturate(roughness * roughness + variance).squareRoot()
    }

    mutating func applyWeather(_ wetness: Float) {
        guard wetness > 0, !character.hasCornea else { return }
        let generic = character.film == nil ? wetness : wetness * (1 - character.mask)
        let film = generic * (0.18 + 0.82 * saturate(geometric.y))
        base *= 1 - 0.32 * film * (1 - metallic)
        // Water darkens the yarn, but a saturated weave still scatters light.
        // Individual beads can carry much sharper highlights than the cloth.
        let floor: Float = character.kind == .fabric ? max(0.31, roughness * 0.72) : 0.17
        roughness += (min(floor, roughness) - roughness) * film
    }
}
