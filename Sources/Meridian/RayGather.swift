import Foundation

extension SurfaceKind {
    var isLiquid: Bool { self == .water || self == .liquid }
}

extension RayBSDF {
    /// A scattering event counts as blurry when it spreads light widely: a
    /// diffuse bounce, or a glossy one rougher than 0.2. Sharp reflections,
    /// like a lamp seen in chrome, are left alone by the clamp.
    func blurs(_ specular: Bool) -> Bool { !specular || alpha > 0.04 }
}

extension RayPass {
    /// Light the last vertex of a path finds along one scattered ray. Only
    /// what direct sampling also looks for counts, emitters and a sampled
    /// environment, and each is weighted against that direct sample.
    ///
    /// Without this ray the direct sample stands alone at the last vertex.
    /// On a near-mirror facing a small bright light it is then worth hundreds
    /// of thousands of times a normal sample: a firefly.
    func gather(_ vertex: RayVertex, occlusion: Float, _ rng: inout RaySampler) -> V3 {
        let event = vertex.bsdf.sample(&rng)
        let direction = normalized(event.direction)
        guard dot(direction, vertex.face) > 0 else { return .zero }
        let response = vertex.bsdf.evaluate(direction)
        guard response.pdf > 0 else { return .zero }
        let factor = response.factor * (occlusion / response.pdf)
        guard factor != .zero else { return .zero }
        // Match direct visibility. An offline path still needs a bounce to
        // cross a solid interface, even when light is the next hit behind it.
        let origin = vertex.offset(toward: direction)
        let hit = world.hit(origin: origin, direction: direction, minimum: 0, maximum: .infinity,
                            asShadow: true, transport: transport)
        if lights.hasAreaLights,
           let area = lights.intersectArea(origin: origin, direction: direction, minimum: 0,
                                           maximum: hit?.distance ?? .infinity, primary: false,
                                           previousPDF: response.pdf, receiverMask: vertex.lightMask) {
            let light = factor * area.radiance
            if let medium = vertex.medium { return light * medium.transmittance(area.distance) }
            return light
        }
        guard let hit else {
            guard let sky = lights.environment else { return .zero }
            let weight = lights.environmentWeight(direction, previousPDF: response.pdf)
            let light = factor * sky.lighting.radiance(direction) * weight
            if let medium = vertex.medium { return light * medium.transmittance(.infinity) }
            return light
        }
        guard lights.emitters != nil else { return .zero }
        let draw = world.draws[hit.draw]
        let emitted = draw.material.tracedEmission(hit, draw: draw, direction: direction, footprint: 0, primary: false)
        let light = factor * lights.emission(emitted, hit: hit, view: -direction, previousPDF: response.pdf)
        if let medium = vertex.medium { return light * medium.transmittance(hit.distance) }
        return light
    }
}

/// The optional limit on one sample. Light a blurry bounce finds on the very
/// next surface, or in the sky, is direct light and is kept whole. Whatever
/// the sample gathers after that is scaled down to the limit, keeping its hue.
struct RayClamp {
    private let limit: Float?
    private var pending = false, sharp: V3?

    init(_ limit: Float?) { self.limit = limit }

    mutating func bounced(blurry: Bool) {
        if blurry && limit != nil && sharp == nil { pending = true }
    }

    /// The ray after a blurry bounce has found a surface or the sky, and
    /// `radiance` now includes what that emits.
    mutating func arrived(_ radiance: @autoclosure () -> V3) {
        guard pending else { return }
        (sharp, pending) = (radiance(), false)
    }

    func settled(_ radiance: V3) -> V3 {
        guard let limit, let sharp else { return radiance }
        let late = radiance - sharp, level = rayLuminance(late)
        return level > limit ? sharp + late * (limit / level) : radiance
    }
}
