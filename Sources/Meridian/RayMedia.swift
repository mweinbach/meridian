import Foundation

/// A closed boundary belongs to a draw, even when several draws share a
/// material. Only the innermost medium occupies the next ray segment.
struct RayMedium: Sendable {
    let draw: Int
    let ior: Float
    let extinction: V3
    var water: V3? = nil

    func transmittance(_ meters: Float) -> V3 {
        guard extinction != .zero else { return V3(repeating: 1) }
        // An unbounded path in an open mesh must leave clear channels at one.
        if meters == .infinity {
            return V3(extinction.x == 0 ? 1 : 0, extinction.y == 0 ? 1 : 0, extinction.z == 0 ? 1 : 0)
        }
        return PrincipledMath.exp3(extinction * -meters)
    }
}

struct RayMedia {
    private(set) var layers: [RayMedium] = []
    var current: RayMedium? { layers.last }

    /// Inspect a boundary before sampling. A reflection (including TIR) never
    /// commits this change. At an overlapping, buried exit the active IOR
    /// doesn't change. An unmatched back face can be a camera inside a solid.
    func ratio(draw: Int, entering: Bool, ior: Float) -> Float {
        let incident = current?.ior ?? 1
        if entering { return incident / ior }
        guard let index = layers.lastIndex(where: { $0.draw == draw }) else { return ior / incident }
        guard index == layers.count - 1 else { return 1 }
        return incident / (index == 0 ? 1 : layers[index - 1].ior)
    }

    /// At most one push per bounce, independent of the number of opacity skips.
    mutating func cross(_ medium: RayMedium, entering: Bool) {
        if entering {
            if layers.count < RayRenderer.bounceRange.upperBound { layers.append(medium) }
        } else if let index = layers.lastIndex(where: { $0.draw == medium.draw }) {
            layers.remove(at: index)
        }
    }
}

/// A solid refractor occupies a small solid angle above many diffuse receivers.
/// Use its bounding sphere only as a proposal. Every ray still traces the mesh.
struct CausticTarget: Sendable {
    let center: V3
    let radiusSquared: Float
}

struct CausticGuide: Sendable {
    let axis: V3
    let spread: Float

    /// Guide half the diffuse proposals towards the largest apparent target.
    /// A bounded list and a single cone keep the PDF cheap even in a full set.
    static func select(_ targets: [CausticTarget], position: V3, normal: V3) -> Self? {
        var best: Self?
        var largest: Float = 0
        for target in targets {
            let delta = target.center - position
            let d2 = dot(delta, delta)
            guard d2 > target.radiusSquared, dot(normal, delta) > 0 else { continue }
            let sin2 = target.radiusSquared / d2
            guard sin2 > largest, sin2 < 0.95 else { continue }
            largest = sin2
            best = Self(axis: delta / sqrtf(d2), spread: max(1e-5, 1 - sqrtf(1 - sin2)))
        }
        return best
    }

    func sample(_ frame: RayFrame, u: Float, angle: Float) -> V3 {
        if u < 0.5 {
            return RayFrame(axis).world(RayFrame.spherical(1 - 2 * u * spread, angle))
        }
        return frame.world(RayFrame.spherical(sqrtf(2 * u - 1), angle))
    }

    /// Keep the full cosine support. Both direct-light MIS and continuation
    /// evaluate this mixture, including for directions outside the cone.
    func density(_ light: V3, cosinePDF: Float) -> Float {
        let cone: Float = dot(axis, light) >= 1 - spread ? 1 / (2 * Float.pi * spread) : 0
        return 0.5 * (cosinePDF + cone)
    }
}
