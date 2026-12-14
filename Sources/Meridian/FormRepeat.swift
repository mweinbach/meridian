import Foundation

/// Copies of a solid on a line or grid, or around an axis. Each query
/// measures the nearest copy and its neighbour on every repeated axis, so a
/// copy may overhang its cell by up to one spacing.
final class FormRepeat: FormWrapper, @unchecked Sendable {
    enum Layout: Sendable {
        case grid(spacing: V3, count: SIMD3<Int32>, first: SIMD3<Int32>)
        /// `step` is the angle between copies; `closed` when they go all the way round.
        case radial(axis: Int, count: Int, step: Float, closed: Bool)
    }
    let layout: Layout
    let blend: Float
    /// Where the solid being copied sits, so "the nearest copy" is measured
    /// from the solid and not from the origin it happens to be described at.
    let anchor: V3
    /// The same for copies round an axis: the angle the solid sits at.
    let phase: Float

    init(child: FormField, layout: Layout, blend: Float) {
        self.layout = layout
        self.blend = blend
        let centre = child.bounds.isFinite ? child.bounds.center : .zero
        anchor = centre
        if case .radial(let axis, _, _, _) = layout {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            phase = Swift.abs(centre[u]) + Swift.abs(centre[v]) > 1e-6 ? atan2f(centre[v], centre[u]) : 0
        } else {
            phase = 0
        }
        func spread(_ box: FormBounds) -> FormBounds {
            guard box.isFinite else { return box }
            switch layout {
            case .grid(let spacing, let count, let first):
                let a = V3(Float(first.x), Float(first.y), Float(first.z)) * spacing
                let b = V3(Float(first.x + count.x - 1), Float(first.y + count.y - 1), Float(first.z + count.z - 1)) * spacing
                return FormBounds(low: box.low + pointwiseMin(a, b), high: box.high + pointwiseMax(a, b))
            case .radial(let axis, _, _, _):
                let u = (axis + 1) % 3, v = (axis + 2) % 3
                let reach = box.corners.map { ($0[u] * $0[u] + $0[v] * $0[v]).squareRoot() }.max() ?? 0
                var low = box.low, high = box.high
                (low[u], low[v], high[u], high[v]) = (-reach, -reach, reach, reach)
                return FormBounds(low: low, high: high)
            }
        }
        super.init(child: child, bounds: spread(child.bounds).expanded(by: 0.75 * blend),
                   guardBox: child.guardBox.map { spread($0).expanded(by: 0.75 * blend) })
    }

    /// The angle of a point round the axis, measured from where the solid sits, within half a turn.
    @inline(__always) private func turns(_ u: Float, _ v: Float) -> Float {
        let angle = atan2f(v, u) - phase
        return angle - (angle / (2 * .pi)).rounded() * 2 * .pi
    }

    /// The query point carried back into up to eight nearby copies.
    @inline(__always) private func copies(_ p: V3, _ body: (V3) -> Void) {
        switch layout {
        case .grid(let spacing, let count, let first):
            var near = SIMD3<Int32>.zero, next = SIMD3<Int32>.zero
            for a in 0..<3 {
                guard spacing[a] != 0, count[a] > 1 else { continue }
                let t = (p[a] - anchor[a]) / spacing[a], low = first[a], high = first[a] + count[a] - 1
                let i = max(low, min(high, Int32(max(-1e9, min(1e9, t.rounded())))))
                near[a] = i
                next[a] = max(low, min(high, t > Float(i) ? i + 1 : i - 1))
            }
            for mask in 0..<8 {
                var pick = near, skip = false
                for a in 0..<3 where mask >> a & 1 == 1 {
                    if next[a] == near[a] { skip = true }
                    pick[a] = next[a]
                }
                if skip { continue }
                body(p - V3(Float(pick.x), Float(pick.y), Float(pick.z)) * spacing)
            }
        case .radial(let axis, let count, let step, let closed):
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            var t = turns(p[u], p[v]) / step
            if !closed {
                // Fold the unused part of the circle onto whichever end is nearer.
                let turn = 2 * Float.pi / Swift.abs(step), middle = Float(count - 1) * 0.5
                t -= ((t - middle) / turn).rounded() * turn
            }
            let i = closed ? t.rounded() : max(0, min(Float(count - 1), t.rounded()))
            for k in [i, t > i ? i + 1 : i - 1] {
                var index = Int(k)
                if closed {
                    index %= count
                    if index < 0 { index += count }
                } else if index < 0 || index >= count {
                    continue
                }
                let angle = -Float(index) * step, c = cosf(angle), s = sinf(angle)
                var q = p
                q[u] = p[u] * c - p[v] * s
                q[v] = p[u] * s + p[v] * c
                body(q)
            }
        }
    }

    override func local(_ p: V3) -> V3 {
        var best = Float.infinity, at = p
        copies(p) { q in let d = child.distance(q); if d < best { best = d; at = q } }
        return at
    }

    override func distance(_ p: V3) -> Float {
        withUnsafeTemporaryAllocation(of: Float.self, capacity: 8) { v in
            var n = 0
            copies(p) { q in v[n] = child.distance(q); n += 1 }
            return formBlend(v, count: n, blend: blend)
        }
    }

    /// Every copy a point within `r` of `p` could measure, and whether the
    /// copy nearest `p` is measured from everywhere in that ball. Nil when
    /// there are too many to visit.
    private func reachable(_ p: V3, _ r: Float, _ body: (V3) -> Void) -> Bool? {
        switch layout {
        case .grid(let spacing, let count, let first):
            var low = SIMD3<Int32>.zero, high = SIMD3<Int32>.zero, steady = true
            for a in 0..<3 {
                guard spacing[a] != 0, count[a] > 1 else { continue }
                let s = Swift.abs(spacing[a]), t = (p[a] - anchor[a]) / spacing[a], reach = r / s
                guard reach < 2 else { return nil }
                if reach > 0.5 { steady = false }
                let least = first[a], most = first[a] + count[a] - 1
                low[a] = max(least, min(most, Int32((t - reach).rounded()) - 1))
                high[a] = max(least, min(most, Int32((t + reach).rounded()) + 1))
            }
            for k in low.z...high.z { for j in low.y...high.y { for i in low.x...high.x {
                body(p - V3(Float(i), Float(j), Float(k)) * spacing)
            } } }
            return steady
        case .radial(let axis, let count, let step, let closed):
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            let far = (p[u] * p[u] + p[v] * p[v]).squareRoot()
            guard far > r * 1.001 else { return nil }
            let reach = asinf(r / far) / Swift.abs(step)
            guard reach < 4 else { return nil }
            var t = turns(p[u], p[v]) / step
            let turn = 2 * Float.pi / Swift.abs(step), middle = Float(count - 1) * 0.5
            if !closed { t -= ((t - middle) / turn).rounded() * turn }
            var low = Int((t - reach).rounded()) - 1, high = Int((t + reach).rounded()) + 1
            func turned(_ index: Int) {
                let angle = -Float(index) * step, c = cosf(angle), s = sinf(angle)
                var q = p
                q[u] = p[u] * c - p[v] * s
                q[v] = p[u] * s + p[v] * c
                body(q)
            }
            if closed {
                if high - low + 1 >= count { (low, high) = (0, count - 1) }
                for index in low...high { turned(((index % count) + count) % count) }
            } else {
                // Past the half turn opposite the arc, points fold onto the other end.
                if t - reach < middle - turn / 2 { turned(count - 1) }
                if t + reach > middle + turn / 2 { turned(0) }
                // Beyond either end the last copy there is still the one measured.
                for index in max(0, min(count - 1, low))...max(0, min(count - 1, high)) { turned(index) }
            }
            return reach <= 0.5
        }
    }

    override func range(_ p: V3, _ r: Float) -> (low: Float, high: Float) {
        var low = Float.infinity
        guard let steady = reachable(p, r, { q in low = min(low, child.range(q, r).low) }) else {
            // Too wide a ball to visit every copy: all that is known is the box they keep clear of.
            let clear = guardBox.map { $0.distance(to: p) - r } ?? -.infinity
            return (clear > 0 ? clear : -.infinity, .infinity)
        }
        // The copy nearest the middle of the ball caps the value wherever it is measured.
        var high = Float.infinity
        if steady {
            var first = true
            copies(p) { q in
                if first { high = child.range(q, r).high }
                first = false
            }
        }
        return (low - 0.75 * blend, high)
    }
}
