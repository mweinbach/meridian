import Foundation

/// A rough dielectric and a smoother surface film share the same area.
/// The broad lobe keeps the authored pore normal and roughness. A water
/// layer covers more of the surface but reflects less at normal incidence.
/// Keep the three per-hit quantities in sync with makeSkinFilm in the shader.
struct SkinFilm: Sendable {
    let weight, alphaReduction, f0: Float

    init(_ controls: V4, potential: Float, roughness: Float, up: Float) {
        let oil = saturate((controls.x + controls.y * potential) * (1.2 - 0.5 * roughness))
        let water = controls.z * (0.27 + 0.73 * saturate(up))
        let dry = 0.065 + 0.40 * oil
        weight = dry + (0.82 - dry) * water
        f0 = 0.035 + (0.0204 - 0.035) * water
        let smooth = max(0.17, roughness * (0.79 - 0.18 * oil - 0.20 * water))
        alphaReduction = max(0, roughness * roughness - smooth * smooth)
    }

    /// Keep all the additional slope variance from filtered normal maps
    /// and sub-pixel detail in both lobes.
    func alpha(_ broad: Float) -> Float { max(0.17 * 0.17, broad - alphaReduction) }

    /// Height-correlated Smith visibility times GGX and the incident cosine.
    private func ggx(_ alpha: Float, _ nv: Float, _ nl: Float, _ nh: Float) -> Float {
        let a2 = alpha * alpha
        let d = (1 - nh * nh) + a2 * nh * nh
        let g = nl * sqrtf(a2 + (1 - a2) * nv * nv) + nv * sqrtf(a2 + (1 - a2) * nl * nl)
        return 0.5 * a2 * nl / (Float.pi * d * d * max(0.000001, g))
    }

    func response(_ diffuse: V3, normal n: V3, view v: V3, light l: V3, front: Float, roughness: Float) -> V3 {
        // Diffuse light exits through the macroscopic interface. A half-vector
        // Fresnel here would leak energy across a bright rim at grazing views.
        let nv = max(0.001, dot(n, v))
        let escape = (0.972 - weight * (f0 - 0.028)) * (1 - powf(1 - saturate(nv), 5))
        let transmitted = diffuse * (escape / Float.pi)
        guard front > 0 else { return transmitted }
        let half = normalized(v + l)
        let grazing = powf(1 - saturate(dot(v, half)), 5)
        let broad = (1 - weight) * (0.028 + 0.972 * grazing)
        let film = weight * (f0 + (1 - f0) * grazing)
        let nh = saturate(dot(n, half))
        let a = roughness * roughness
        let specular = broad * ggx(a, nv, front, nh) + film * ggx(alpha(a), nv, front, nh)
        return transmitted + specular
    }

    /// Each lobe samples its own prefiltered environment level. Attenuate
    /// the diffuse irradiance by the same directional reflection weights.
    func indirect(_ diffuse: V3, ambient: V3, environment: V3, reflection: V3,
                  nv: Float, roughness: Float, smooth: Float) -> V3 {
        let edge = powf(1 - saturate(nv), 5)
        func response(_ f: Float, _ r: Float) -> Float {
            (f + max(0, 1 - r - f) * edge) * (1 - 0.56 * r)
        }
        let broad = (1 - weight) * response(0.028, roughness)
        let film = weight * response(f0, smooth)
        let base = ambient * diffuse * (1 - broad - film)
        return base + mix(environment, ambient, roughness * roughness) * broad
                    + mix(reflection, ambient, smooth * smooth) * film
    }
}
