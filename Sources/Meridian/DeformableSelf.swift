import Foundation

/// Particles sorted into the cells of a grid, rebuilt every substep. A
/// counting sort keeps the particles of a cell in index order and a query
/// walks its cells in a fixed order, so nothing depends on how a
/// dictionary happens to be laid out.
struct DeformableHash {
    private var starts = [Int32](), items = [Int32](), keys = [Int32]()
    private var cell = 1.0

    private func slot(_ x: Int, _ y: Int, _ z: Int) -> Int {
        let mixed = (x &* 92_837_111) ^ (y &* 689_287_499) ^ (z &* 283_923_481)
        return Int(UInt(bitPattern: mixed) % UInt(starts.count - 1))
    }

    mutating func build(_ points: [D3], cell size: Double) {
        cell = size
        let n = points.count
        starts = [Int32](repeating: 0, count: 2 * n + 2)
        keys.removeAll(keepingCapacity: true)
        for p in points {
            let k = slot(Int((p.x / cell).rounded(.down)), Int((p.y / cell).rounded(.down)), Int((p.z / cell).rounded(.down)))
            keys.append(Int32(k))
            starts[k + 1] += 1
        }
        for k in 1..<starts.count { starts[k] += starts[k - 1] }
        items = [Int32](repeating: 0, count: n)
        var next = starts
        for (i, k) in keys.enumerated() {
            items[Int(next[Int(k)])] = Int32(i)
            next[Int(k)] += 1
        }
    }

    /// Every particle in the cells a box touches. A particle can come up
    /// more than once, and ones outside the box come too.
    func visit(low: D3, high: D3, _ body: (Int) -> Void) {
        let a = (low / cell).rounded(.down), b = (high / cell).rounded(.down), span = b - a
        guard span.x * span.y * span.z < 512, span.max() < 64 else {
            // A box over most of the grid: every particle, once.
            for i in items.indices { body(i) }
            return
        }
        for x in Int(a.x)...Int(b.x) {
            for y in Int(a.y)...Int(b.y) {
                for z in Int(a.z)...Int(b.z) {
                    let k = slot(x, y, z)
                    for at in Int(starts[k])..<Int(starts[k + 1]) { body(Int(items[at])) }
                }
            }
        }
    }
}

extension DeformableSolver {
    /// Keep the body out of itself: each particle a thickness from every
    /// triangle it is not a corner of, or each stretch of a rope a diameter
    /// from every other.
    mutating func separate() {
        let skin = min(settings.resolvedThickness, 0.4 * rig.spacing)
        hash.build(x, cell: max(rig.spacing, 2 * skin))
        if rig.kind == .rope { separateRope(gap: min(2 * settings.resolvedThickness, 0.8 * rig.spacing)) }
        else { separateSurface(skin) }
    }

    private mutating func separateSurface(_ skin: Double) {
        let t = triangles, reach = D3(repeating: 2 * skin), grid = hash
        for k in stride(from: 0, to: t.count, by: 3) {
            let a = Int(t[k]), b = Int(t[k + 1]), c = Int(t[k + 2])
            let low = pointwiseMin(pointwiseMin(x[a], x[b]), x[c]) - reach
            let high = pointwiseMax(pointwiseMax(x[a], x[b]), x[c]) + reach
            // The side a particle was on before this substep is the side it
            // stays on, so a fold cannot pass through in one step.
            let before = (prior[b] - prior[a]).crossed(with: prior[c] - prior[a])
            grid.visit(low: low, high: high) { i in
                guard i != a, i != b, i != c else { return }
                let pa = x[a], pb = x[b], pc = x[c], p = x[i]
                // A cell holds more than the box asked for: most are neighbours out of reach.
                guard p.x >= low.x, p.y >= low.y, p.z >= low.z, p.x <= high.x, p.y <= high.y, p.z <= high.z else { return }
                let on = RigidBody.closest(p, pa, pb, pc), offset = p - on
                var distance = offset.norm
                guard distance < 2 * skin else { return }
                let front = ((prior[i] - prior[a]) * before).sum() >= 0
                let cross = (pb - pa).crossed(with: pc - pa), size = cross.norm
                guard size > 1e-18 else { return }
                let facing = front ? cross / size : cross / -size
                // Barycentric weights of the nearest point share out the push.
                let e1 = pb - pa, e2 = pc - pa, r = on - pa
                let d11 = (e1 * e1).sum(), d12 = (e1 * e2).sum(), d22 = (e2 * e2).sum()
                let det = d11 * d22 - d12 * d12
                guard det > 1e-24 else { return }
                let v = (d22 * (r * e1).sum() - d12 * (r * e2).sum()) / det
                let w = (d11 * (r * e2).sum() - d12 * (r * e1).sum()) / det, u = 1 - v - w
                var out = facing
                if (offset * facing).sum() < 0, min(u, v, w) > 1e-6 { distance = -distance }  // It crossed: all the way back.
                else if distance >= skin { return }
                else if distance > 1e-9 { out = offset / distance }
                let wi = weight[i], wa = weight[a] * u, wb = weight[b] * v, wc = weight[c] * w
                let sum = wi + wa * u + wb * v + wc * w
                guard sum > 0 else { return }
                let push = out * ((skin - distance) / sum)
                x[i] += push * wi
                x[a] -= push * wa
                x[b] -= push * wb
                x[c] -= push * wc
            }
        }
    }

    /// Segment against segment, skipping the neighbours a segment is tied to.
    private mutating func separateRope(gap: Double) {
        let n = x.count - 1, reach = D3(repeating: gap + 1.5 * rig.spacing), grid = hash
        let broken = brokenStretch
        for i in 0..<n {
            if !broken.isEmpty, broken[i] { continue }
            let low = pointwiseMin(x[i], x[i + 1]) - reach, high = pointwiseMax(x[i], x[i + 1]) + reach
            grid.visit(low: low, high: high) { j in
                guard j > i + 2, j < n else { return }
                if !broken.isEmpty, broken[j] { return }
                let p1 = x[i], q1 = x[i + 1], p2 = x[j], q2 = x[j + 1]
                let (s, t) = Self.nearest(p1, q1, p2, q2)
                let offset = p1 + (q1 - p1) * s - p2 - (q2 - p2) * t, distance = offset.norm
                guard distance < gap, distance > 1e-9 else { return }
                let w = [weight[i] * (1 - s), weight[i + 1] * s, weight[j] * (1 - t), weight[j + 1] * t]
                let sum = w[0] * (1 - s) + w[1] * s + w[2] * (1 - t) + w[3] * t
                guard sum > 0 else { return }
                let push = offset * ((gap - distance) / (distance * sum))
                x[i] += push * w[0]
                x[i + 1] += push * w[1]
                x[j] -= push * w[2]
                x[j + 1] -= push * w[3]
            }
        }
    }

    /// How far along each of two segments their nearest points lie.
    static func nearest(_ p1: D3, _ q1: D3, _ p2: D3, _ q2: D3) -> (Double, Double) {
        let d1 = q1 - p1, d2 = q2 - p2, r = p1 - p2
        let a = (d1 * d1).sum(), e = (d2 * d2).sum(), f = (d2 * r).sum()
        guard a > 1e-18, e > 1e-18 else { return (0, 0) }
        let b = (d1 * d2).sum(), c = (d1 * r).sum(), denom = a * e - b * b
        var s = denom > 1e-18 ? min(1, max(0, (b * f - c * e) / denom)) : 0
        var t = (b * s + f) / e
        if t < 0 { t = 0; s = min(1, max(0, -c / a)) }
        else if t > 1 { t = 1; s = min(1, max(0, (b - c) / a)) }
        return (s, t)
    }
}
