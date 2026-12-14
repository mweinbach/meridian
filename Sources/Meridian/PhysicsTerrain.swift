import Foundation

extension TerrainStream {
    /// For fast motion sample the path, not just its far endpoint. Refine the
    /// first crossing so a rebound can use the remaining time in the tick.
    func timeToImpact(_ body: RigidBody, _ duration: Double) -> Double {
        let travel = body.motion.linear * duration
        let step = max(0.05, min(0.5, body.half.min()))
        if travel.absolute.max() <= step { return duration }
        let arm: D3
        if body.shape != nil {
            guard let low = body.lowest else { return duration }
            arm = low
        } else if body.radius > 0 {
            arm = D3(0, -body.radius, 0)
        } else {
            let n = body.basis.inverse(D3(0, -1, 0))
            let a = n.absolute
            let i = a.x >= max(a.y, a.z) ? 0 : (a.y >= a.z ? 1 : 2)
            arm = body.basis[i] * copysign(body.half[i], n[i])
        }
        let origin = body.position + arm
        func above(_ t: Double) -> Bool {
            let p = origin + travel * t
            return p.y > height(x: p.x, z: p.z)
        }
        guard above(0) else { return duration }
        let count = Int(min(32, max(1, ceil(hypot(travel.x, travel.z) / step))))
        var start = 0.0
        for sample in 1...count {
            var end = Double(sample) / Double(count)
            if !above(end) {
                for _ in 0..<14 {
                    let mid = (start + end) * 0.5
                    if above(mid) { start = mid } else { end = mid }
                }
                return duration * end
            }
            start = end
        }
        return duration
    }
}

extension TerrainStream {
    /// Unit normal of the ground under a point.
    func slope(at p: D3) -> D3 {
        let step = 0.05
        let dx = height(x: p.x - step, z: p.z) - height(x: p.x + step, z: p.z)
        let dz = height(x: p.x, z: p.z - step) - height(x: p.x, z: p.z + step)
        let n = D3(dx, 2 * step, dz)
        return n / n.norm
    }
}

extension ContactPatch {
    mutating func terrain(_ body: RigidBody, _ ground: TerrainStream) {
        hits.removeAll(keepingCapacity: true)
        if let shape = body.shape { return terrain(shape, body, ground) }
        func normal(at p: D3) -> D3 { ground.slope(at: p) }
        if body.radius > 0 {
            let n = normal(at: body.position)
            let arm = -n * body.radius
            let p = body.position + arm
            let depth = ground.height(x: p.x, z: p.z) - p.y
            if depth >= 0 { hits.append(PhysicsHit(normal: n, arm: arm, depth: depth * n.y)) }
            return
        }
        // Solve the downward face centers before the corners, just as for
        // a box manifold. On flat ground the normal load can then pass
        // through the center without transient corner torques each tick.
        for sample in 0..<11 {
            let i = sample < 3 ? sample + 8 : sample - 3
            let arm: D3
            if i < 8 {
                let signs = D3(i & 1 == 0 ? -1 : 1, i & 2 == 0 ? -1 : 1, i & 4 == 0 ? -1 : 1)
                arm = body.basis.rotate(signs * body.half)
            } else {
                let axis = body.basis[i - 8]
                if abs(axis.y) < 1e-6 { continue }
                arm = axis * -copysign(body.half[i - 8], axis.y)
            }
            let p = body.position + arm
            let depth = ground.height(x: p.x, z: p.z) - p.y
            if depth >= 0 {
                let n = normal(at: p)
                // The corner or face centre itself is the feature.
                hits.append(PhysicsHit(normal: n, arm: arm, depth: depth * n.y, feature: ContactFeature(i)))
            }
        }
    }
}
