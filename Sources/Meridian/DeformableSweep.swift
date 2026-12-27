import Foundation

extension DeformableContactBatch {
    /// The closest points of two disjoint convex features give a separating
    /// axis. Until the fastest approaching endpoints close that projected gap
    /// the features cannot touch, even if the nearest feature changes.
    mutating func test(_ a: DeformableSolver, _ b: DeformableSolver,
                       _ i: Int, _ j: Int, _ k: Int, _ l: Int, _ m: Int, reverse: Bool) {
        let p = a.prior[i], q = a.prior[j], r = b.prior[k], s = b.prior[l], t = b.prior[m]
        let dp = a.x[i] - p, dq = a.x[j] - q
        let dr = b.x[k] - r, ds = b.x[l] - s, dt = b.x[m] - t
        let vertex = i == j
        work.sweeps += 1
        var time = 0.0
        for _ in 0..<24 {
            let u = p + dp * time, v = q + dq * time
            let w = r + dr * time, y = s + ds * time, z = t + dt * time
            let left: D3, right: D3, offset: D3
            if vertex {
                let closest = DeformableSolver.closestBarycentric(u, w, y, z)
                left = D3(1, 0, 0)
                right = D3(closest.u, closest.v, closest.w)
                offset = u - closest.point
            } else {
                let (alpha, beta) = DeformableSolver.nearest(u, v, w, y)
                left = D3(1 - alpha, alpha, 0)
                right = D3(1 - beta, beta, 0)
                offset = (u - w) + (v - u) * alpha - (y - w) * beta
            }
            let distance = offset.norm
            if distance <= gap + 1e-8 {
                let first = Patch(a: i, b: j, c: j, bary: left)
                let second = Patch(a: k, b: l, c: m, bary: right)
                let normal: D3
                if distance > 1e-12 {
                    normal = offset / distance
                } else {
                    // Coincident at the start (including a newly split seam):
                    // let it open freely. Do not invent a side or divide by zero.
                    let old = first.point(a.prior) - second.point(b.prior)
                    guard old.norm > 1e-12 else { return }
                    normal = old / old.norm
                }
                let final = first.point(a.x) - second.point(b.x)
                guard (final * normal).sum() < gap - 1e-9 else { return }
                hits.append(Hit(first: first, second: second, normal: normal, reverse: reverse))
                work.hits += 1
                return
            }
            let axis = offset / distance
            let from = min((dp * axis).sum(), (dq * axis).sum())
            let to = max((dr * axis).sum(), max((ds * axis).sum(), (dt * axis).sum()))
            let closing = to - from
            guard closing > 1e-12 else { return }
            time += (distance - gap) / closing
            if time > 1 { return }
        }
        work.exhaustedSweeps += 1
    }
}
