import Foundation

/// How finely a spline is laid out as straight pieces: a fixed number of
/// pieces per span, or as few as keep the pieces within `error` meters of the
/// curve. Written as a number (`12`) or as `{"error": 0.001}`.
public struct SplineResolution: Codable, Sendable, Equatable {
    public var segments: Int?
    public var error: Float?

    public init(segments: Int) { self.segments = segments }
    public init(error: Float) { self.error = error }

    public init(from decoder: Decoder) throws {
        if let count = try? decoder.singleValueContainer().decode(Int.self) {
            segments = count
            return
        }
        enum Key: String, CodingKey { case segments, error }
        let c = try decoder.container(keyedBy: Key.self)
        segments = try c.decodeIfPresent(Int.self, forKey: .segments)
        error = try c.decodeIfPresent(Float.self, forKey: .error)
    }

    public func encode(to encoder: Encoder) throws {
        if let segments, error == nil {
            var c = encoder.singleValueContainer()
            try c.encode(segments)
            return
        }
        enum Key: String, CodingKey { case segments, error }
        var c = encoder.container(keyedBy: Key.self)
        try c.encodeIfPresent(segments, forKey: .segments)
        try c.encodeIfPresent(error, forKey: .error)
    }

    public func validate() throws {
        guard (segments == nil) != (error == nil) else { throw ModelingError("A resolution is a number of segments per span or an error in meters, one of them") }
        if let segments, !(1...256).contains(segments) { throw ModelingError("Resolution segments must be 1...256 per span") }
        if let error, !(error.isFinite && (0.000001...1000).contains(error)) { throw ModelingError("Resolution error must be 0.000001...1000 meters") }
    }
}

/// A point laid on a spline: where, which way it heads, and the radius and
/// tilt there. `t` is the spline parameter: span `k` runs from `k` to `k + 1`.
public struct SplineSample: Sendable, Equatable {
    public var t: Double
    public var position: D3
    /// Unit direction of travel.
    public var tangent: D3
    public var radius: Double
    public var tilt: Double
    /// The curve turns sharply here, so geometry along it gets a hard edge.
    public var corner: Bool
}

/// The evaluated form of a spline: Bézier spans with their four control
/// points, or a NURBS curve's homogeneous control points and knots. Built
/// once and asked many times. Double precision throughout.
struct SplineCurve {
    let spline: Spline
    let spans: Int
    private var bezier: [(D3, D3, D3, D3)] = []
    /// NURBS: control points as (w x, w y, w z, w, w radius, w tilt).
    private var control: [SIMD8<Double>] = []
    private var knots: [Double] = []
    /// Knot interval of each span, for NURBS.
    private var intervals: [Int] = []
    private let degree: Int

    init(_ spline: Spline) {
        self.spline = spline
        let count = spline.points.count, closed = spline.isClosed
        degree = spline.degree
        if spline.type == .nurbs {
            let order = degree + 1
            var points = spline.points
            if closed { points += points.prefix(degree) }
            control = points.map { p in
                let w = Double(p.weight ?? 1)
                return SIMD8(Double(p.position.x) * w, Double(p.position.y) * w, Double(p.position.z) * w, w,
                             Double(p.radius ?? 1) * w, Double(p.tilt ?? 0) * w, 0, 0)
            }
            let n = control.count
            if spline.knots == .uniform || closed {
                knots = (0..<(n + order)).map(Double.init)
            } else {
                knots = [Double](repeating: 0, count: order)
                let inner = n - order
                for k in 0..<inner { knots.append(Double(k + 1)) }
                knots += [Double](repeating: Double(inner + 1), count: order)
            }
            for k in degree..<n where knots[k + 1] > knots[k] { intervals.append(k) }
            spans = intervals.count
        } else {
            spans = closed ? count : count - 1
            let handles = (0..<count).map(spline.handles(at:))
            for k in 0..<spans {
                let a = spline.points[k].position, b = spline.points[(k + 1) % count].position
                bezier.append((D3(a), D3(a + handles[k].out), D3(b + handles[(k + 1) % count].in), D3(b)))
            }
        }
    }

    /// The span holding `t` and the fraction through it, clamped to the curve.
    private func locate(_ t: Double) -> (Int, Double) {
        let clamped = min(max(t, 0), Double(spans))
        let k = min(Int(clamped.rounded(.down)), spans - 1)
        return (k, clamped - Double(k))
    }

    /// The homogeneous point (with radius and tilt) at a fraction of span `k`, by de Boor's algorithm.
    private func deBoor(_ k: Int, _ s: Double) -> SIMD8<Double> {
        let i = intervals[k], u = knots[i] + (knots[i + 1] - knots[i]) * s
        var d = (0...degree).map { control[i - degree + $0] }
        if degree > 0 {
            for r in 1...degree {
                for j in stride(from: degree, through: r, by: -1) {
                    let left = knots[j + i - degree], right = knots[j + 1 + i - r]
                    let alpha = right > left ? (u - left) / (right - left) : 0
                    d[j] = d[j - 1] * (1 - alpha) + d[j] * alpha
                }
            }
        }
        return d[degree]
    }

    /// A NURBS curve's point and weight at `t`, as (w x, w y, w z, w).
    func homogeneous(_ t: Double) -> SIMD4<Double> {
        let (k, s) = locate(t), h = deBoor(k, s)
        return SIMD4(h[0], h[1], h[2], h[3])
    }

    func point(_ t: Double) -> D3 {
        let (k, s) = locate(t)
        if spline.type == .nurbs {
            let h = deBoor(k, s)
            return D3(h[0], h[1], h[2]) / h[3]
        }
        let (p0, p1, p2, p3) = bezier[k], r = 1 - s
        let a = p0 * (r * r * r) + p1 * (3 * r * r * s)
        return a + p2 * (3 * r * s * s) + p3 * (s * s * s)
    }

    /// First derivative with respect to `t`. NURBS curves use a central difference.
    func derivative(_ t: Double) -> D3 {
        if spline.type == .nurbs {
            let h = 1e-6, a = max(0, t - h), b = min(Double(spans), t + h)
            return (point(b) - point(a)) / (b - a)
        }
        let (k, s) = locate(t)
        let (p0, p1, p2, p3) = bezier[k], r = 1 - s
        return (p1 - p0) * (3 * r * r) + (p2 - p1) * (6 * r * s) + (p3 - p2) * (3 * s * s)
    }

    /// Unit direction of travel. Where the derivative vanishes (a handle on its point) it looks a little ahead.
    func tangent(_ t: Double) -> D3 {
        var d = derivative(t)
        if (d * d).sum() < 1e-24 {
            let probe = t < Double(spans) - 1e-4 ? t + 1e-4 : t - 1e-4
            d = t < Double(spans) - 1e-4 ? point(probe) - point(t) : point(t) - point(probe)
        }
        let l = (d * d).sum().squareRoot()
        return l > 0 ? d / l : D3(1, 0, 0)
    }

    /// Radius and tilt at `t`: linear along a Bézier span, blended like the points on a NURBS curve.
    func radiusAndTilt(_ t: Double) -> (Double, Double) {
        let (k, s) = locate(t)
        if spline.type == .nurbs {
            let h = deBoor(k, s)
            return (h[4] / h[3], h[5] / h[3])
        }
        let n = spline.points.count, a = spline.points[k], b = spline.points[(k + 1) % n]
        let ra = Double(a.radius ?? 1), rb = Double(b.radius ?? 1), ta = Double(a.tilt ?? 0), tb = Double(b.tilt ?? 0)
        return (ra + (rb - ra) * s, ta + (tb - ta) * s)
    }

    func sample(_ t: Double, corner: Bool = false) -> SplineSample {
        let (r, tilt) = radiusAndTilt(t)
        return SplineSample(t: t, position: point(t), tangent: tangent(t), radius: r, tilt: tilt, corner: corner)
    }

    /// Whether the boundary between span `k - 1` and span `k` is a corner.
    func corner(atBoundary k: Int) -> Bool {
        guard spline.type != .nurbs || degree == 1 else { return false }
        let n = spline.points.count
        if spline.type == .nurbs { return k > 0 && k < spans }
        return spline.isCorner(k % n)
    }

    /// Parameters that lay the curve out as straight pieces: every span
    /// boundary, plus enough interior points to meet the resolution.
    func parameters(_ resolution: SplineResolution) -> [Double] {
        var result: [Double] = []
        for k in 0..<spans {
            result.append(Double(k))
            let straight = spline.type == .poly || (spline.type == .nurbs && degree == 1)
            if straight { continue }
            if let count = resolution.segments {
                for j in 1..<max(count, 1) { result.append(Double(k) + Double(j) / Double(count)) }
            } else {
                let tolerance = Double(resolution.error ?? 0.001)
                refine(Double(k), Double(k + 1), tolerance, depth: 0, into: &result)
            }
        }
        result.append(Double(spans))
        return result
    }

    /// Split until the chord stays within the tolerance of three interior points and turns at most 30°.
    private func refine(_ a: Double, _ b: Double, _ tolerance: Double, depth: Int, into result: inout [Double]) {
        let pa = point(a), pb = point(b), chord = pb - pa, l2 = (chord * chord).sum()
        var worst = 0.0
        for f in [0.25, 0.5, 0.75] {
            let q = point(a + (b - a) * f) - pa
            let along = l2 > 0 ? (q * chord).sum() / l2 : 0
            let off = q - chord * along
            worst = max(worst, (off * off).sum().squareRoot())
        }
        let bend = (tangent(a) * tangent(b)).sum()
        if depth >= 14 || (worst <= tolerance && (bend > 0.866 || depth >= 10)) { return }
        let m = (a + b) / 2
        refine(a, m, tolerance, depth: depth + 1, into: &result)
        result.append(m)
        refine(m, b, tolerance, depth: depth + 1, into: &result)
    }

    /// Samples at the given parameters, with corners marked at sharp span boundaries.
    func samples(_ resolution: SplineResolution) -> [SplineSample] {
        parameters(resolution).map { t in
            let whole = t.rounded(), boundary = t == whole
            return sample(t, corner: boundary && corner(atBoundary: Int(whole)))
        }
    }

    // MARK: Length

    /// Cumulative arc length at each step of a fine parameter table, by five-point Gauss rules.
    func lengthTable(steps: Int = 32) -> (t: [Double], s: [Double]) {
        let nodes = [-0.906179845938664, -0.538469310105683, 0.0, 0.538469310105683, 0.906179845938664]
        let weights = [0.236926885056189, 0.478628670499366, 0.568888888888889, 0.478628670499366, 0.236926885056189]
        var ts = [0.0], ss = [0.0]
        for k in 0..<spans {
            for j in 0..<steps {
                let a = Double(k) + Double(j) / Double(steps), b = Double(k) + Double(j + 1) / Double(steps)
                var sum = 0.0
                for g in 0..<5 {
                    let d = derivative((a + b) / 2 + (b - a) / 2 * nodes[g])
                    sum += weights[g] * (d * d).sum().squareRoot()
                }
                ts.append(b)
                ss.append(ss[ss.count - 1] + sum * (b - a) / 2)
            }
        }
        return (ts, ss)
    }

    /// Parameters at the given arc lengths, which must rise. Newton steps refine each table lookup.
    func parameters(atDistances distances: [Double], table: (t: [Double], s: [Double])) -> [Double] {
        var result: [Double] = [], i = 0
        result.reserveCapacity(distances.count)
        let total = table.s[table.s.count - 1]
        for target in distances {
            let goal = min(max(target, 0), total)
            while i + 1 < table.s.count - 1 && table.s[i + 1] < goal { i += 1 }
            let s0 = table.s[i], s1 = table.s[i + 1], t0 = table.t[i], t1 = table.t[i + 1]
            var t = s1 > s0 ? t0 + (t1 - t0) * (goal - s0) / (s1 - s0) : t0
            for _ in 0..<3 {
                let speed = (derivative(t) * derivative(t)).sum().squareRoot()
                guard speed > 1e-12 else { break }
                // Arc length from t0 to t by the midpoint rule is accurate enough over one table step.
                let mid = derivative((t0 + t) / 2)
                let covered = s0 + (mid * mid).sum().squareRoot() * (t - t0)
                t = min(max(t - (covered - goal) / speed, t0), t1)
            }
            result.append(t)
        }
        return result
    }
}

public extension Spline {
    /// Number of spans: parameter `t` runs over `0...spanCount`.
    var spanCount: Int { SplineCurve(self).spans }

    /// The point at parameter `t`, clamped to the curve.
    func point(at t: Double) -> V3 { V3(SplineCurve(self).point(t)) }

    /// The unit direction of travel at `t`.
    func tangent(at t: Double) -> V3 { V3(SplineCurve(self).tangent(t)) }

    /// First derivative with respect to `t`.
    func derivative(at t: Double) -> V3 { V3(SplineCurve(self).derivative(t)) }

    /// The curve laid out as samples within the resolution; corners stay exact.
    func samples(_ resolution: SplineResolution = SplineResolution(segments: 12)) -> [SplineSample] {
        SplineCurve(self).samples(resolution)
    }

    /// Length in meters.
    var arcLength: Double {
        let table = SplineCurve(self).lengthTable()
        return table.s[table.s.count - 1]
    }

    /// The parameter at a distance along the curve from its start.
    func parameter(atDistance distance: Double) -> Double {
        let curve = SplineCurve(self)
        return curve.parameters(atDistances: [distance], table: curve.lengthTable())[0]
    }

    /// `count` points evenly spaced by arc length. A closed spline does not repeat its start.
    func resampled(count: Int) throws -> [V3] {
        guard (2...1_000_000).contains(count) else { throw ModelingError("Resample count must be 2...1000000") }
        let curve = SplineCurve(self), table = curve.lengthTable(), total = table.s[table.s.count - 1]
        let divisions = isClosed ? count : count - 1
        let ts = curve.parameters(atDistances: (0..<count).map { total * Double($0) / Double(divisions) }, table: table)
        return ts.map { V3(curve.point($0)) }
    }

    /// Points no further apart than `spacing` meters along the curve, evenly spaced.
    func resampled(spacing: Double) throws -> [V3] {
        guard spacing.isFinite, spacing > 0 else { throw ModelingError("Resample spacing must be positive") }
        let pieces = Int((arcLength / spacing).rounded(.up))
        guard pieces <= 1_000_000 else { throw ModelingError("Resampling at \(spacing) m makes more than 1000000 points") }
        return try resampled(count: max(isClosed ? 3 : 2, pieces + (isClosed ? 0 : 1)))
    }

    /// The closest point of the curve to `point`: its parameter, position and distance.
    func nearest(to target: V3) -> (t: Double, point: V3, distance: Float) {
        let curve = SplineCurve(self), p = D3(target)
        var best = (t: 0.0, d: Double.infinity)
        let steps = 24
        for k in 0..<curve.spans {
            for j in 0...steps {
                let t = Double(k) + Double(j) / Double(steps), q = curve.point(t) - p
                let d = (q * q).sum()
                if d < best.d { best = (t, d) }
            }
        }
        // Newton steps on (C(t) - p) . C'(t) = 0, held near the coarse winner.
        let low = max(0, best.t - 1.0 / Double(steps)), high = min(Double(curve.spans), best.t + 1.0 / Double(steps))
        var t = best.t
        for _ in 0..<12 {
            let h = 1e-5, q = curve.point(t) - p, d1 = curve.derivative(t)
            let f = (q * d1).sum()
            let ahead = min(high, t + h), behind = max(low, t - h)
            let qa = curve.point(ahead) - p, qb = curve.point(behind) - p
            let slope = ((qa * curve.derivative(ahead)).sum() - (qb * curve.derivative(behind)).sum()) / max(ahead - behind, 1e-12)
            guard slope > 1e-18 else { break }
            let next = min(max(t - f / slope, low), high)
            let q2 = curve.point(next) - p
            if (q2 * q2).sum() <= (q * q).sum() { t = next } else { break }
        }
        let q = curve.point(t)
        return (t, V3(q), Float(((q - p) * (q - p)).sum().squareRoot()))
    }
}
