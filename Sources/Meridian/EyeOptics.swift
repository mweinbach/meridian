import Foundation

/// For an eye mapped as a front-facing disk, trace through the curved
/// cornea to the recessed iris. All distances are relative to the iris
/// radius so a posed eye can be scaled or use a mirrored UV chart.
struct EyeOptics {
    let uv: V2
    let profile: V3
    let transmission, roughness: Float

    init?(uv: V2, radius: Float, normal n: V3, view v: V3, tangent: V3, bitangent: V3,
          roughness: Float, footprint2: Float) {
        let u = normalized(tangent - n * dot(n, tangent))
        let across = cross(n, u), orientation = dot(across, bitangent)
        guard orientation != 0 else { return nil }
        let b = orientation < 0 ? -across : across
        let q = (uv - 0.5) / radius, r = (q * q).sum().squareRoot()
        let axis = r > 0 ? q / r : V2(1, 0)
        let radial = u * axis.x + b * axis.y, side = b * axis.x - u * axis.y
        // Undo the tilt of the corneal cap to recover the iris plane.
        let sine = min(r, 1) * 0.65, cosine = sqrtf(1 - sine * sine)
        let gaze = n * cosine - radial * sine
        let plane = radial * cosine + n * sine
        let right = plane * axis.x - side * axis.y, down = plane * axis.y + side * axis.x
        let eta: Float = 1 / 1.336
        let nv = saturate(dot(n, v))
        let refracted = -v * eta + n * (eta * nv - sqrtf(1 - eta * eta * (1 - nv * nv)))
        let depth = 0.36 * max(0, 1 - r * r)
        let path = min(0.46, depth / max(0.25, -dot(refracted, gaze)))
        let shift = V2(dot(refracted, right), dot(refracted, down)) * path
        self.uv = uv + shift * radius
        let hit = q + shift, distance = (hit * hit).sum().squareRoot()
        let iris = 1 - softwareSmooth(0.88, 1.04, distance)
        let rim = softwareSmooth(0.80, 0.98, r) * (1 - softwareSmooth(1, 1.15, r))
        let white = softwareSmooth(1, 1.26, r)
        let inner = normalized(gaze - (right * hit.x + down * hit.y) * 0.36)
        // Store the iris normal and amount together in the profile vector.
        profile = inner * (1 + iris)
        transmission = 1 + 0.15 * iris - 0.12 * rim - 0.14 * white
        let film = roughness * (1 + 0.47 * white - 0.19 * rim)
        let alpha = film * film
        let variance = min(0.0036, 0.035 * footprint2 / (radius * radius))
        self.roughness = sqrtf(sqrtf(alpha * alpha + variance))
    }
}

extension SoftwareSurface {
    mutating func eyeColor(_ map: Texture2D, radius: Float, uv: SoftwareUV, view: V3, tangent: V3, bitangent: V3) {
        let area = (uv.dx * uv.dx + uv.dy * uv.dy).sum()
        guard let eye = EyeOptics(uv: uv.uv, radius: radius, normal: normal, view: view,
                                  tangent: tangent, bitangent: bitangent, roughness: roughness, footprint2: area) else {
            base *= uv.rgb(map)
            return
        }
        let shifted = SoftwareUV(uv: eye.uv, dx: uv.dx, dy: uv.dy)
        let tissue = shifted.rgb(map) * eye.transmission
        base *= character.mask == 1 ? tissue : mix(uv.rgb(map), tissue, character.mask)
        roughness += (eye.roughness - roughness) * character.mask
        character.profile = eye.profile
    }
}
