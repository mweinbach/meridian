import Foundation

extension RayPass {
    /// Where a ray goes at a water surface: reflected or refracted, with the
    /// weight that keeps the Fresnel split.
    func dielectric(_ v: RayVertex, entering: Bool, _ rng: inout RaySampler, relativeIOR: Float? = nil)
        -> (direction: V3, weight: Float, transmitted: Bool) {
        let n = v.bsdf.frame.z, view = v.bsdf.view
        let eta: Float = relativeIOR ?? (entering ? 1 / 1.333 : 1.333)
        if relativeIOR != nil && eta == 1 { return (-view, 1, true) }
        let cosine = saturate(dot(view, n))
        let discriminant = 1 - eta * eta * (1 - cosine * cosine)
        let grazing = 1 - cosine, square = grazing * grazing
        let fresnel: Float
        if relativeIOR != nil {
            fresnel = PrincipledMath.fresnelDielectric(cosine, eta: eta)
        } else {
            fresnel = discriminant <= 0 ? 1 : 0.0204 + 0.9796 * square * square * grazing
        }
        // Spend more samples on faint, high-contrast reflections while retaining
        // the Fresnel energy split. Total internal reflection always reflects.
        let probability = fresnel.squareRoot()
        if rng.next() < probability {
            var reflection = n * (2 * cosine) - view
            if dot(v.face, reflection) <= 0 { reflection = v.face * (2 * dot(v.face, view)) - view }
            return (normalized(reflection), fresnel / probability, false)
        }
        let refraction = n * (eta * cosine - discriminant.squareRoot()) - view * eta
        if relativeIOR != nil && dot(v.face, refraction) >= 0 { return (-v.face, 0, false) }
        return (normalized(refraction), (1 - fresnel) / (1 - probability), true)
    }
}
