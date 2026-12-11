import Foundation

/// A signed bend between two triangles sharing the perpendicular edge
/// hinge–b. Its rest angle moves with the cloth, never with the camera or
/// the carrier's current orientation.
struct FabricFold {
    let a, b, c, hinge: Int
    let length, turn, compliance: Float

    /// Integrate each authored band over the physical hinges it overlaps.
    /// A band boundary may fall between grid samples. Its total rest turn
    /// stays the same when the sheet is retessellated.
    static func turns(_ profile: [Float]?, segments: Int) -> [Float] {
        guard let profile, profile.contains(where: { $0 != 0 }) else { return [] }
        let count = segments - 1, step = Float(profile.count) / Float(count)
        return (0..<count).map { j in
            let lo = Float(j) * step, hi = Float(j + 1) * step
            var angle: Float = 0
            for (k, value) in profile.enumerated() {
                angle += value * max(0, min(hi, Float(k + 1)) - max(lo, Float(k)))
            }
            return angle
        }
    }

    func solve(_ p: FabricGrid.Points, weight: [Float], massScale: Float, lambda: inout Float) {
        let edge = p[b].point - p[hinge].point
        let span = dot(edge, edge).squareRoot()
        guard span > 1e-12 else { return }
        let axis = edge / span
        let u = p[b].point - p[a].point, v = p[c].point - p[b].point
        let left = cross(axis, u), right = cross(axis, v)
        let ll = dot(left, left), rr = dot(right, right)
        guard min(ll, rr) > 1e-12 * length * length else { return }
        var error = atan2f(dot(left, v), dot(left, right)) - turn
        if error > .pi { error -= 2 * .pi }
        if error < -.pi { error += 2 * .pi }

        // Scale the angular constraint by the rest span so it has the same
        // units and small-angle stiffness as a flat yarn's second difference.
        // Both ends of the hinge participate, balancing internal torque.
        let ga = left * (length / ll), gc = right * (length / rr)
        let gh = (gc * dot(axis, v) - ga * dot(axis, u)) / span
        let gb = -(ga + gc + gh)
        let sum = weight[a] * dot(ga, ga) + weight[b] * dot(gb, gb)
                + weight[c] * dot(gc, gc) + weight[hinge] * dot(gh, gh)
        guard sum > 0 else { return }
        let next = (sum * lambda - error * length) / (sum + compliance * massScale)
        let change = next - lambda
        p[a].point += ga * (change * weight[a])
        p[b].point += gb * (change * weight[b])
        p[c].point += gc * (change * weight[c])
        p[hinge].point += gh * (change * weight[hinge])
        lambda = next
    }
}
