import Foundation

/// The particles travel along lines. A turning collider's material points
/// travel on arcs. Query in its end frame, rotating the element into that
/// frame at each trial time, then take the witness back to the impact pose.
struct DeformableRigidSweep {
    typealias Element = DeformableSolver.ContactElement

    let start, end: Element
    let center, travel, spin: D3
    let reach: Double
    let delta: Element
    let angle: Double

    init(_ collider: DeformableCollider, h: Double, start: Element, end: Element) {
        self.start = start
        self.end = end
        center = collider.body.position
        travel = collider.pathVelocity * h
        spin = collider.body.radius > 0 ? .zero : collider.angular * h
        angle = spin.norm
        reach = collider.reach
        delta = (end.a - start.a - travel, end.b - start.b - travel, end.c - start.c - travel)
    }

    func needsSweep(skin: Double) -> Bool {
        // A displacement smaller than the contact layer cannot cross it.
        // Keep slow motion on the resting manifold, including at hull edges.
        let limit = max(1e-6, skin)
        let move = max(delta.a.norm, max(delta.b.norm, delta.c.norm))
        return move + angle * reach > limit
    }

    func pose(_ t: Double) -> Element {
        let a = start.a + travel + delta.a * t
        let b = start.b + travel + delta.b * t
        let c = start.c + travel + delta.c * t
        guard angle > 0 else { return (a, b, c) }
        let turn = Quaternion(rotationVector: spin * (1 - t))
        func local(_ p: D3) -> D3 { center + turn.rotate(p - center) }
        return (local(a), local(b), local(c))
    }

    /// Maximum displacement toward the incoming plane of the material point
    /// on the obstacle, relative to the deformable witness, after impact.
    /// The last pose alone misses a blade that has already swung away.
    private func advance(_ arm: D3, along n: D3, relative: D3, remaining: Double) -> Double {
        let linear = -(relative * n).sum() * remaining
        let arc = angle * remaining
        guard arc > 1e-8 else { return linear }
        let axis = spin / angle
        let radial = arm - axis * (arm * axis).sum()
        let a = (radial * n).sum(), b = (axis.crossed(with: radial) * n).sum()
        let rate = linear / arc
        func projection(_ t: Double) -> Double { a * (cos(t) - 1) + b * sin(t) + rate * t }
        var best = max(0, projection(arc))
        // A cos(t) + B sin(t) + rate*t has one local maximum per turn.
        let amplitude = hypot(a, b)
        if amplitude > abs(rate) {
            let period = 2 * Double.pi
            var peak = atan2(b, a) + asin(rate / amplitude)
            if peak < 0 { peak += period }
            if peak < arc {
                if rate > 0 { peak += ((arc - peak) / period).rounded(.down) * period }
                best = max(best, projection(peak))
            }
        }
        return best
    }

    /// Each trial supplies the witness on the deformable and its distance
    /// and normal in the end frame. For convex pairs, advance on a separating
    /// axis. The rotation bound holds throughout the interval, even for a
    /// full turn. Nonconvex patches use the full corner speed instead.
    func hit(skin: Double, convex: Bool, work: inout DeformableContactWork,
             closest: (Element) -> (D3, Double, D3)?) -> FaceHit? {
        work.sweeps += 1
        // For a mesh patch the query moves in local coordinates. Its
        // witness can be farther from the pivot than the body's radius.
        var radius = reach
        if !convex && angle > 0 {
            for p in [start.a, start.b, start.c] { radius = max(radius, (p + travel - center).norm) }
            for p in [end.a, end.b, end.c] { radius = max(radius, (p - center).norm) }
        }
        let turnBound = angle * radius
        let fastest = max(delta.a.norm, max(delta.b.norm, delta.c.norm)) + turnBound
        var time = 0.0
        for _ in 0..<48 {
            let sample = pose(time)
            guard let (bary, gap, axis) = closest(sample), gap.isFinite else { return nil }
            let remaining = 1 - time
            let back = Quaternion(rotationVector: spin * -remaining)
            let normal = angle > 0 ? back.rotate(axis) : axis
            if gap <= skin + 1e-8 {
                let on = end.a * bary.x + end.b * bary.y + end.c * bary.z
                let local = sample.a * bary.x + sample.b * bary.y + sample.c * bary.z
                let offset = local - center - axis * gap
                let arm = angle > 0 ? back.rotate(offset) : offset
                let relative = delta.a * bary.x + delta.b * bary.y + delta.c * bary.z
                let push = advance(arm, along: normal, relative: relative, remaining: remaining)
                let depth = skin - gap + push
                guard depth > 1e-7 else { return nil }
                work.hits += 1
                return FaceHit(u: bary.x, v: bary.y, w: bary.z, normal: normal, depth: depth,
                               onTriangle: on, crossed: time > 0, part: 0, feature: 0, impactArm: arm)
            }
            var bound = fastest
            if convex {
                let speed = min((delta.a * normal).sum(), min((delta.b * normal).sum(), (delta.c * normal).sum()))
                bound = turnBound - speed
            }
            guard bound > 1e-12 else { return nil }
            time += (gap - skin) / bound
            if time > 1 { return nil }
        }
        work.exhaustedSweeps += 1
        return nil
    }

    /// GJK also finds edge/edge events where none of the corners pierce
    /// the other shape. Use collider-centred coordinates for the simplex.
    func convexHit(_ collider: DeformableCollider, skin: Double, rope: Bool,
                   work: inout DeformableContactWork) -> FaceHit? {
        let body = collider.body
        let count: Int
        if case .compound(let parts)? = body.shape?.form { count = parts.count }
        else { count = 1 }
        let solver = ConvexSolver()
        let scale = max(1e-4, max(reach, max((end.b - end.a).norm, (end.c - end.a).norm)))
        var best: FaceHit?
        let limit = work.allow(count)
        work.candidates += limit
        for i in 0..<limit {
            guard let solid = ConvexProxy(body, at: .zero, part: i) else { continue }
            let found = hit(skin: skin, convex: true, work: &work) { pose in
                let a = pose.a - center, b = pose.b - center, c = pose.c - center
                let patch = ConvexProxy(triangle: a, b, c, index: 0)
                guard case .apart(let distance, let n, let on, _) = solver.separation(patch, solid, scale: scale)
                else { return nil } // Initial overlap is handled by the signed, resting manifold.
                let bary: D3
                if rope {
                    let d = b - a, length2 = (d * d).sum()
                    let t = length2 > 1e-18 ? max(0, min(1, ((on - a) * d).sum() / length2)) : 0
                    bary = D3(1 - t, t, 0)
                } else {
                    let p = DeformableSolver.closestBarycentric(on, a, b, c)
                    bary = D3(p.u, p.v, p.w)
                }
                return (bary, distance - solid.radius, n)
            }
            if let hit = found, hit.depth > (best?.depth ?? 0) {
                best = FaceHit(u: hit.u, v: hit.v, w: hit.w, normal: hit.normal, depth: hit.depth,
                                onTriangle: hit.onTriangle, crossed: hit.crossed, part: i, feature: -1,
                                impactArm: hit.impactArm)
            }
        }
        return best
    }
}
