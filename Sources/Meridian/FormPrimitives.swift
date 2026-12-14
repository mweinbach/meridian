import Foundation

// Primitive solids of a form recipe. Each is centred on its own origin with Y
// up, and returns the exact distance to its surface unless noted.

@inline(__always) private func length2(_ x: Float, _ y: Float) -> Float { (x * x + y * y).squareRoot() }

/// Join a 2D cross-section distance with a slab of half-height `h` along the third axis.
@inline(__always) func formExtrude(_ d: Float, _ y: Float, _ h: Float) -> Float {
    let w = Swift.abs(y) - h
    return min(max(d, w), 0) + length2(max(d, 0), max(w, 0))
}

final class FormSphere: FormField, @unchecked Sendable {
    let radius: Float
    init(radius: Float) {
        self.radius = radius
        let box = FormBounds(low: V3(repeating: -radius), high: V3(repeating: radius))
        super.init(bounds: box, guardBox: box)
    }
    override func distance(_ p: V3) -> Float { length(p) - radius }
}

/// The true distance to an ellipsoid. The nearest surface point lies along
/// the normal through the query point, which leaves one unknown to solve
/// for; Newton's method from the near side reaches it without overshooting.
final class FormEllipsoid: FormField, @unchecked Sendable {
    /// Radii from longest to shortest, the axis each came from, and each squared radius less the smallest.
    let radii: V3
    let order: SIMD3<Int>
    let excess: V3

    init(radii: V3) {
        let sorted = [0, 1, 2].sorted { radii[$0] != radii[$1] ? radii[$0] > radii[$1] : $0 < $1 }
        order = SIMD3(sorted[0], sorted[1], sorted[2])
        self.radii = V3(radii[sorted[0]], radii[sorted[1]], radii[sorted[2]])
        excess = self.radii * self.radii - V3(repeating: self.radii.z * self.radii.z)
        let box = FormBounds(low: -radii, high: radii)
        super.init(bounds: box, guardBox: box)
    }

    override func distance(_ p: V3) -> Float {
        let y = V3(Swift.abs(p[order.x]), Swift.abs(p[order.y]), Swift.abs(p[order.z])), a = radii * y
        let least = radii.z * radii.z
        // With s the unknown, the surface point is y scaled by radius² / (s + excess) on each axis.
        var s = max(0, (a - excess).max())
        if s == 0 {
            // On the middle plane, deep inside: the nearest points are a pair either side of it.
            var sum: Float = 0
            for i in 0..<2 where a[i] > 0 { sum += (a[i] / excess[i]) * (a[i] / excess[i]) }
            if sum <= 1 {
                var gap = least * (1 - sum)
                for i in 0..<2 where a[i] > 0 {
                    let x = radii[i] * a[i] / excess[i] - y[i]
                    gap += x * x
                }
                return -gap.squareRoot()
            }
        }
        for _ in 0..<16 {
            var value: Float = -1, slope: Float = 0
            for i in 0..<3 where a[i] > 0 {
                let q = a[i] / (s + excess[i])
                value += q * q
                slope += q * q / (s + excess[i])
            }
            guard value > 0, slope > 0 else { break }
            let step = value / (2 * slope)
            s += step
            if step <= s * 2e-7 { break }
        }
        var reach: Float = 0
        for i in 0..<3 where y[i] > 0 {
            let q = y[i] / (s + excess[i])
            reach += q * q
        }
        return (s - least) * reach.squareRoot()
    }
}

final class FormBox: FormField, @unchecked Sendable {
    let half: V3
    let round: Float
    init(size: V3, round: Float) {
        self.round = round
        half = size * 0.5 - V3(repeating: round)
        let box = FormBounds(low: -size * 0.5, high: size * 0.5)
        super.init(bounds: box, guardBox: box)
    }
    override func distance(_ p: V3) -> Float {
        let q = abs(p) - half
        return length(pointwiseMax(q, .zero)) + min(max(q.x, max(q.y, q.z)), 0) - round
    }
}

/// A box with one corner edge sliced away: full height at -X, none at +X.
final class FormWedge: FormField, @unchecked Sendable {
    let half, normal: V3
    init(size: V3) {
        half = size * 0.5
        normal = normalized(V3(size.y, size.x, 0))
        let box = FormBounds(low: -half, high: half)
        super.init(bounds: box, guardBox: box)
    }
    override func distance(_ p: V3) -> Float {
        let q = abs(p) - half
        let box = length(pointwiseMax(q, .zero)) + min(max(q.x, max(q.y, q.z)), 0)
        return max(box, dot(p, normal))
    }
}

/// A capsule between two points whose ends may have different radii.
final class FormCapsule: FormField, @unchecked Sendable {
    let from, axis: V3
    let span, r1, r2, b, a: Float
    init(from: V3, to: V3, radius: Float, radius2: Float) {
        self.from = from
        let delta = to - from
        span = length(delta)
        axis = span > 0 ? delta / span : V3(0, 1, 0)
        r1 = radius
        r2 = radius2
        // When one end swallows the other the solid is just the larger sphere.
        let ratio = span > 0 ? (r1 - r2) / span : 0
        b = max(-1, min(1, ratio))
        a = max(0, 1 - b * b).squareRoot()
        let ends = FormBounds(low: from - V3(repeating: r1), high: from + V3(repeating: r1))
            .union(FormBounds(low: to - V3(repeating: r2), high: to + V3(repeating: r2)))
        super.init(bounds: ends, guardBox: ends)
    }
    override func distance(_ p: V3) -> Float {
        let pa = p - from, y = dot(pa, axis), x = length(pa - axis * y)
        let k = -b * x + a * y
        if k < 0 || a == 0 && r1 >= r2 { return length2(x, y) - r1 }
        if k > a * span || a == 0 { return length2(x, y - span) - r2 }
        return a * x + b * y - r1
    }
}

/// A cylinder or a cone frustum along Y: `r1` at the bottom, `r2` at the top.
final class FormCone: FormField, @unchecked Sendable {
    let h, r1, r2, round: Float
    init(radius: Float, radius2: Float, height: Float, round: Float) {
        self.round = round
        h = height * 0.5 - round
        r1 = max(0, radius - round)
        r2 = max(0, radius2 - round)
        let reach = max(radius, radius2)
        let box = FormBounds(low: V3(-reach, -height * 0.5, -reach), high: V3(reach, height * 0.5, reach))
        super.init(bounds: box, guardBox: box)
    }
    override func distance(_ p: V3) -> Float {
        let qx = length2(p.x, p.z), qy = p.y
        let cax = qx - min(qx, qy < 0 ? r1 : r2), cay = Swift.abs(qy) - h
        let k2x = r2 - r1, k2y = 2 * h
        let t = saturate(((r2 - qx) * k2x + (h - qy) * k2y) / (k2x * k2x + k2y * k2y))
        let cbx = qx - r2 + k2x * t, cby = qy - h + k2y * t
        let s: Float = cbx < 0 && cay < 0 ? -1 : 1
        return s * min(cax * cax + cay * cay, cbx * cbx + cby * cby).squareRoot() - round
    }
}

/// A ring about Y. `radius` reaches the centre of the tube.
final class FormTorus: FormField, @unchecked Sendable {
    let radius, tube: Float
    init(radius: Float, tube: Float) {
        self.radius = radius
        self.tube = tube
        let r = radius + tube
        let box = FormBounds(low: V3(-r, -tube, -r), high: V3(r, tube, r))
        super.init(bounds: box, guardBox: box)
    }
    override func distance(_ p: V3) -> Float { length2(length2(p.x, p.z) - radius, p.y) - tube }
}

/// Everything behind a plane: the solid side is opposite the normal.
final class FormPlane: FormField, @unchecked Sendable {
    let normal: V3
    let offset: Float
    init(normal: V3, offset: Float) {
        self.normal = normalized(normal)
        self.offset = offset
        super.init(bounds: .unbounded, guardBox: nil)
    }
    override func distance(_ p: V3) -> Float { dot(p, normal) - offset }
}

/// A regular polygon extruded along Y. `radius` reaches the corners.
final class FormPrism: FormField, @unchecked Sendable {
    let sector, apothem, edge, h, round: Float
    init(sides: Int, radius: Float, height: Float, round: Float) {
        self.round = round
        sector = 2 * .pi / Float(sides)
        let shrink = round / cosf(sector * 0.5)
        apothem = (radius - shrink) * cosf(sector * 0.5)
        edge = (radius - shrink) * sinf(sector * 0.5)
        h = height * 0.5 - round
        let box = FormBounds(low: V3(-radius, -height * 0.5, -radius), high: V3(radius, height * 0.5, radius))
        super.init(bounds: box, guardBox: box)
    }
    override func distance(_ p: V3) -> Float {
        let r = length2(p.x, p.z)
        // Fold into one sector so only a single edge needs measuring.
        var angle = atan2f(p.z, p.x) + sector * 0.5
        angle -= (angle / sector).rounded(.down) * sector
        angle -= sector * 0.5
        let x = r * cosf(angle) - apothem, y = r * sinf(angle)
        let along = y - max(-edge, min(edge, y))
        return formExtrude(x > 0 ? length2(x, along) : x, p.y, h) - round
    }
}

/// Signed distance to a closed 2D polygon of either winding.
struct FormOutline: Sendable {
    let points: [V2]
    let low, high: V2

    init(_ points: [V2]) {
        self.points = points
        low = points.reduce(V2(repeating: .infinity)) { pointwiseMin($0, $1) }
        high = points.reduce(V2(repeating: -.infinity)) { pointwiseMax($0, $1) }
    }

    func distance(_ p: V2) -> Float {
        var best = Float.infinity, sign: Float = 1
        var j = points.count - 1
        for i in 0..<points.count {
            let e = points[j] - points[i], w = p - points[i]
            let t = saturate((w.x * e.x + w.y * e.y) / (e.x * e.x + e.y * e.y))
            let b = w - e * t
            best = min(best, b.x * b.x + b.y * b.y)
            let c0 = p.y >= points[i].y, c1 = p.y < points[j].y, c2 = e.x * w.y > e.y * w.x
            if (c0 && c1 && c2) || (!c0 && !c1 && !c2) { sign = -sign }
            j = i
        }
        return sign * best.squareRoot()
    }
}

/// An XZ outline given thickness along Y.
final class FormExtrusion: FormField, @unchecked Sendable {
    let outline: FormOutline
    let h: Float
    init(outline: FormOutline, height: Float) {
        self.outline = outline
        h = height * 0.5
        let box = FormBounds(low: V3(outline.low.x, -h, outline.low.y), high: V3(outline.high.x, h, outline.high.y))
        super.init(bounds: box, guardBox: box)
    }
    override func distance(_ p: V3) -> Float { formExtrude(outline.distance(V2(p.x, p.z)), p.y, h) }
}

/// A (radius, Y) outline turned about Y.
final class FormRevolution: FormField, @unchecked Sendable {
    let outline: FormOutline
    init(outline: FormOutline) {
        self.outline = outline
        let r = outline.high.x
        let box = FormBounds(low: V3(-r, outline.low.y, -r), high: V3(r, outline.high.y, r))
        super.init(bounds: box, guardBox: box)
    }
    override func distance(_ p: V3) -> Float { outline.distance(V2(length2(p.x, p.z), p.y)) }
}
