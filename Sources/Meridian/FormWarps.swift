import Foundation

// Warps bend space before the child is measured, so their distances are only
// approximate. Each one bounds how far it can stretch a ball of space, and has
// no guard box: a union always evaluates it.

/// Turn a solid about an axis by an angle that grows along that axis.
final class FormTwist: FormWrapper, @unchecked Sendable {
    let axis: Int
    /// Radians per metre, and the height at which the turn is zero.
    let rate, middle: Float

    init(child: FormField, axis: Int, angle: Float) {
        self.axis = axis
        let low = child.bounds.low[axis], high = child.bounds.high[axis]
        rate = angle / max(high - low, 1e-6)
        middle = (low + high) * 0.5
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        let reach = child.bounds.corners.map { ($0[u] * $0[u] + $0[v] * $0[v]).squareRoot() }.max() ?? 0
        var box = child.bounds
        (box.low[u], box.low[v], box.high[u], box.high[v]) = (-reach, -reach, reach, reach)
        super.init(child: child, bounds: box, guardBox: nil)
    }

    override func local(_ p: V3) -> V3 {
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        let angle = rate * (p[axis] - middle), c = cosf(angle), s = sinf(angle)
        var q = p
        q[u] = p[u] * c + p[v] * s
        q[v] = p[v] * c - p[u] * s
        return q
    }

    override func distance(_ p: V3) -> Float { child.distance(local(p)) }

    override func range(_ p: V3, _ radius: Float) -> (low: Float, high: Float) {
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        let away = (p[u] * p[u] + p[v] * p[v]).squareRoot() + radius
        return child.range(local(p), radius * (1 + Swift.abs(rate) * away))
    }
}

/// Scale a solid's cross-section along an axis, from one factor at its low
/// end to another at its high end.
final class FormTaper: FormWrapper, @unchecked Sendable {
    let axis: Int
    let start, end, low, span, least: Float

    init(child: FormField, axis: Int, start: Float, end: Float) {
        self.axis = axis
        self.start = start
        self.end = end
        low = child.bounds.low[axis]
        span = max(child.bounds.high[axis] - low, 1e-6)
        least = min(start, end)
        let u = (axis + 1) % 3, v = (axis + 2) % 3, most = max(start, end)
        var box = child.bounds
        for a in [u, v] {
            box.low[a] = min(box.low[a] * most, box.low[a] * least)
            box.high[a] = max(box.high[a] * most, box.high[a] * least)
        }
        super.init(child: child, bounds: box, guardBox: nil)
    }

    private func factor(_ y: Float) -> Float { start + (end - start) * saturate((y - low) / span) }

    override func local(_ p: V3) -> V3 {
        let u = (axis + 1) % 3, v = (axis + 2) % 3, s = factor(p[axis])
        var q = p
        q[u] = p[u] / s
        q[v] = p[v] / s
        return q
    }

    override func distance(_ p: V3) -> Float { child.distance(local(p)) * least }

    override func range(_ p: V3, _ radius: Float) -> (low: Float, high: Float) {
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        let away = (p[u] * p[u] + p[v] * p[v]).squareRoot() + radius
        let stretch = (1 + away * Swift.abs(end - start) / (span * least)) / least
        let r = child.range(local(p), radius * stretch)
        return (r.low * least, r.high * least)
    }
}

/// Curl a solid that runs along one axis into an arc of the given total
/// angle, towards a second axis. The part before the arc stays where it was.
final class FormBend: FormWrapper, @unchecked Sendable {
    let axis, toward: Int
    /// Arc radius, arc angle, the height where the arc starts, its length, and which way it curls.
    let radius, angle, base, span, side, width: Float

    /// Nil when the solid is too wide for so tight a bend.
    init?(child: FormField, axis: Int, toward: Int, angle: Float) {
        self.axis = axis
        self.toward = toward
        self.angle = Swift.abs(angle)
        side = angle < 0 ? -1 : 1
        base = child.bounds.low[axis]
        span = max(child.bounds.high[axis] - base, 1e-6)
        radius = span / max(Swift.abs(angle), 1e-6)
        width = max(Swift.abs(child.bounds.low[toward]), Swift.abs(child.bounds.high[toward]))
        guard width < radius * 0.5 else { return nil }
        // The arc and its straight continuation stay within this distance of the start.
        let reach = span + width
        var box = child.bounds
        for a in [axis, toward] {
            box.low[a] = min(box.low[a], (a == axis ? base : 0) - reach)
            box.high[a] = max(box.high[a], (a == axis ? base : 0) + reach)
        }
        super.init(child: child, bounds: box, guardBox: nil)
    }

    /// Distance from the arc's centre line axis, in the bend plane.
    private func spoke(_ p: V3) -> Float {
        let u = radius - p[toward] * side, v = p[axis] - base
        return (u * u + v * v).squareRoot()
    }

    override func local(_ p: V3) -> V3 {
        let x = p[toward] * side, v = p[axis] - base
        let u = radius - x
        var turn = atan2f(v, u)
        // Split the unused part of the circle between the two straight ends.
        let seam = Float.pi + angle * 0.5
        if turn >= seam { turn -= 2 * .pi } else if turn < seam - 2 * .pi { turn += 2 * .pi }
        var q = p
        if turn <= 0 { return p }
        if turn <= angle {
            q[toward] = (radius - (u * u + v * v).squareRoot()) * side
            q[axis] = base + turn * radius
            return q
        }
        let c = cosf(angle), s = sinf(angle)
        q[toward] = (radius - (u * c + v * s)) * side
        q[axis] = base + span + (v * c - u * s)
        return q
    }

    override func distance(_ p: V3) -> Float {
        let rho = spoke(p)
        // Near the centre of curvature the mapping stretches without limit,
        // but the solid cannot reach there, so the gap itself is the bound.
        if rho < radius * 0.5 { return radius - width - rho }
        return child.distance(local(p)) * 0.5
    }

    override func range(_ p: V3, _ r: Float) -> (low: Float, high: Float) {
        let rho = spoke(p)
        if rho + r < radius * 0.5 { let d = radius - width - rho; return (d - r, d + r) }
        if rho - r <= radius * 0.5 { return (-.infinity, .infinity) }
        let v = child.range(local(p), 2 * r)
        return (v.low * 0.5, v.high * 0.5)
    }
}
