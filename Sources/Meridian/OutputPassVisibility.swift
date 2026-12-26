import Foundation

/// Which surface owns a camera sample after alpha testing.
public enum PassPolicy: String, Codable, CaseIterable, Sendable {
    /// The first interface, including glass. Retains the original pinhole/grid defaults.
    case surface
    /// Sample opacity and follow the transmitted image through smooth dielectrics.
    case visible

    public static let defaultVisibleSamples = 9
}

extension PassFrame {
    /// Store the actual split, including collapsed shutters at the end of a shot.
    mutating func describe(plan: RenderJobPlan, traced: Set<RenderPass>, poses: Int) {
        if sampling.isEmpty {
            sampling["meridian/passFilter"] = "integrator"
            sampling["meridian/passPolicy"] = "integrator"
        }
        sampling["meridian/passShutter"] = String(plan.shutter)
        sampling["meridian/passShutterCurve"] = plan.timed ? plan.sampler.curve.rawValue : "box"
        let followsShutter = sampling["meridian/passSamples"] != nil || sampling["meridian/passFilter"] == "integrator"
        sampling["meridian/passTiming"] = followsShutter ? (plan.timed ? "stratified" : "ticks") : "open"
        sampling["meridian/passPoses"] = String(followsShutter ? poses : 1)
        if !traced.isEmpty {
            sampling["meridian/tracedPasses"] = traced.sorted().map(\.rawValue).joined(separator: ",")
            sampling["meridian/tracedPoses"] = String(poses)
        }
        if !RenderPass.lightingAOVs.isDisjoint(with: plan.passes) {
            sampling["meridian/lighting"] = traced.isDisjoint(with: RenderPass.lightingAOVs) ? "primary-estimate" : "beauty"
        }
    }
}

extension PassTrace {
    /// Return the final segment as well as the hit. Depth, shading and motion must
    /// use the endpoint of that segment, even after a change of direction.
    func resolve(_ ray: (origin: V3, direction: V3, minimum: Float, maximum: Float),
                 world: RayWorld, policy: PassPolicy, rng: inout RaySampler)
        -> (origin: V3, direction: V3, hit: RayHit?) {
        var (origin, direction, minimum, maximum) = ray
        // Bound traversal of overlapping or cyclic interfaces like primary opacity skips.
        for _ in 0...32 {
            guard minimum <= maximum,
                  let hit = world.hit(origin: origin, direction: direction, minimum: minimum, maximum: maximum)
            else { break }
            guard policy == .visible else { return (origin, direction, hit) }
            let material = world.draws[hit.draw].material
            let opacity = (material.opacity ?? 1) * (material.opacityMap.map { saturate($0.sample(hit.uv, lod: 0).x) } ?? 1)
            if opacity < 1 && rng.next() >= opacity {
                minimum = hit.distance.nextUp
                continue
            }

            let position = origin + direction * hit.distance
            if material.kind == .glass {
                origin = position + ThinGlass.displacement(normal: hit.normal, view: -direction)
            } else {
                let liquid = material.kind == .water || material.kind == .liquid
                let map = material.transmissionMap.map { saturate($0.sample(hit.uv, lod: 0).x) }
                let transmission = (material.transmission ?? (map == nil ? 0 : 1)) * (map ?? 1) * (1 - material.metallic)
                guard liquid || (transmission > 0 && (transmission >= 1 || rng.next() < transmission)) else {
                    return (origin, direction, hit)
                }
                if material.thinWalled == true {
                    minimum = hit.distance.nextUp
                    continue
                }
                let ior = material.ior ?? (liquid ? 1.333 : 1.5)
                let eta = hit.frontFace ? 1 / ior : ior
                let c = saturate(-dot(direction, hit.normal))
                let k = 1 - eta * eta * (1 - c * c)
                // Total internal reflection has no transmitted image.
                guard k > 0 else { return (origin, direction, hit) }
                direction = normalized(direction * eta + hit.normal * (eta * c - k.squareRoot()))
                origin = position
            }
            let axial = dot(direction, forward), z = dot(origin, forward)
            guard axial > 1e-6 else { return (origin, direction, nil) }
            minimum = max(1e-5, length(origin) * 1e-6, (near - z) / axial)
            maximum = (far - z) / axial
            clip(origin: origin, direction: direction, minimum: &minimum, maximum: &maximum)
        }
        return (origin, direction, nil)
    }

    func clip(origin: V3, direction: V3, minimum: inout Float, maximum: inout Float) {
        guard let waterClip else { return }
        let level = waterClip - origin.y
        if direction.y > 0 { minimum = max(minimum, level / direction.y) }
        else if direction.y < 0 { maximum = min(maximum, level / direction.y) }
        else if level > 0 { maximum = 0 }
    }
}
