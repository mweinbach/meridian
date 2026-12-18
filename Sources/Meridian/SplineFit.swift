import Foundation

/// Fits cubic Bézier spans through a run of points within a distance
/// tolerance (Schneider's method: chord-length parameters, least-squares
/// handle lengths, Newton reparameterisation, split at the worst point).
/// Points marked as corners always become span ends with vector-free handles.
enum SplineFit {
    struct Span { var a, b, c, d: D3 }

    private static func unit(_ v: D3) -> D3 { let l = (v * v).sum().squareRoot(); return l > 0 ? v / l : .zero }

    /// Fit an open run of points. The result's points carry free handles.
    static func fit(_ points: [D3], corners: [Bool] = [], tolerance: Double, closed: Bool = false) -> [SplinePoint] {
        var input = points
        // Drop repeated points: they carry no direction.
        var marks = corners.isEmpty ? [Bool](repeating: false, count: points.count) : corners
        var k = 1
        while k < input.count {
            if ((input[k] - input[k - 1]) * (input[k] - input[k - 1])).sum() < 1e-24 {
                marks[k - 1] = marks[k - 1] || marks[k]
                input.remove(at: k)
                marks.remove(at: k)
            } else { k += 1 }
        }
        if closed {
            if input.count > 1, input[0] == input[input.count - 1] { input.removeLast(); marks.removeLast() }
            guard input.count >= 3 else { return input.map { SplinePoint(V3($0)) } }
            // Start a closed run at a corner when there is one, so the seam is honest.
            let start = marks.firstIndex(of: true) ?? 0
            input = Array(input[start...] + input[..<start]) + [input[start]]
            marks = Array(marks[start...] + marks[..<start]) + [marks[start]]
            if !marks.contains(true) { marks[0] = false }
        }
        guard input.count >= 2 else { return input.map { SplinePoint(V3($0)) } }
        // Split the run at corners and fit each piece with its own end tangents.
        var cuts = [0]
        for i in 1..<(input.count - 1) where marks[i] { cuts.append(i) }
        cuts.append(input.count - 1)
        var spans: [Span] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            let piece = Array(input[a...b])
            let smoothSeam = closed && !marks[0] && a == 0
            let smoothEnd = closed && !marks[0] && b == input.count - 1
            var left = unit(piece[1] - piece[0]), right = unit(piece[piece.count - 2] - piece[piece.count - 1])
            if smoothSeam || smoothEnd {
                let seam = unit(input[1] - input[input.count - 2])
                if smoothSeam { left = seam }
                if smoothEnd { right = -seam }
            }
            fitPiece(piece, left: left, right: right, tolerance: tolerance, into: &spans)
        }
        var result: [SplinePoint] = []
        for (i, span) in spans.enumerated() {
            if i == 0 { result.append(SplinePoint(V3(span.a), in: .zero, out: V3(span.b - span.a), handle: .free)) }
            else { result[result.count - 1].handleOut = V3(span.b - span.a) }
            result.append(SplinePoint(V3(span.d), in: V3(span.c - span.d), out: .zero, handle: .free))
        }
        if closed, result.count > 1 {
            let last = result.removeLast()
            result[0].handleIn = last.handleIn
        }
        for i in result.indices {
            let a = result[i].handleIn ?? .zero, b = result[i].handleOut ?? .zero
            if length(a) > 0, length(b) > 0, dot(normalized(a), normalized(b)) < -0.99999 { result[i].handle = .aligned }
        }
        return result
    }

    private static func fitPiece(_ points: [D3], left: D3, right: D3, tolerance: Double, into spans: inout [Span]) {
        let n = points.count
        if n == 2 {
            let d = ((points[1] - points[0]) * (points[1] - points[0])).sum().squareRoot() / 3
            spans.append(Span(a: points[0], b: points[0] + left * d, c: points[1] + right * d, d: points[1]))
            return
        }
        var u = [0.0]
        for i in 1..<n { u.append(u[i - 1] + ((points[i] - points[i - 1]) * (points[i] - points[i - 1])).sum().squareRoot()) }
        let total = u[n - 1]
        u = u.map { $0 / total }
        var span = solve(points, u, left, right)
        var (error, split) = worst(points, u, span)
        if error <= tolerance { spans.append(span); return }
        if error <= tolerance * 16 {
            for _ in 0..<6 {
                u = reparameterize(points, u, span)
                span = solve(points, u, left, right)
                (error, split) = worst(points, u, span)
                if error <= tolerance { spans.append(span); return }
            }
        }
        let middle = unit(points[split - 1] - points[split + 1])
        fitPiece(Array(points[...split]), left: left, right: middle, tolerance: tolerance, into: &spans)
        fitPiece(Array(points[split...]), left: -middle, right: right, tolerance: tolerance, into: &spans)
    }

    /// Least-squares handle lengths along fixed end tangents.
    private static func solve(_ p: [D3], _ u: [Double], _ t1: D3, _ t2: D3) -> Span {
        let first = p[0], last = p[p.count - 1]
        var c00 = 0.0, c01 = 0.0, c11 = 0.0, x0 = 0.0, x1 = 0.0
        for i in p.indices {
            let s = u[i], r = 1 - s
            let b0 = r * r * r, b1 = 3 * s * r * r, b2 = 3 * s * s * r, b3 = s * s * s
            let a1 = t1 * b1, a2 = t2 * b2
            c00 += (a1 * a1).sum()
            c01 += (a1 * a2).sum()
            c11 += (a2 * a2).sum()
            let tmp = p[i] - (first * (b0 + b1) + last * (b2 + b3))
            x0 += (a1 * tmp).sum()
            x1 += (a2 * tmp).sum()
        }
        let det = c00 * c11 - c01 * c01
        let chord = ((last - first) * (last - first)).sum().squareRoot()
        var alpha1 = det != 0 ? (x0 * c11 - x1 * c01) / det : 0
        var alpha2 = det != 0 ? (c00 * x1 - c01 * x0) / det : 0
        let floor = 1e-6 * chord
        if alpha1 < floor || alpha2 < floor || !alpha1.isFinite || !alpha2.isFinite {
            alpha1 = chord / 3
            alpha2 = chord / 3
        }
        return Span(a: first, b: first + t1 * alpha1, c: last + t2 * alpha2, d: last)
    }

    static func evaluate(_ s: Span, _ t: Double) -> D3 {
        let r = 1 - t
        return s.a * (r * r * r) + s.b * (3 * r * r * t) + s.c * (3 * r * t * t) + s.d * (t * t * t)
    }

    private static func worst(_ p: [D3], _ u: [Double], _ s: Span) -> (Double, Int) {
        var error = 0.0, index = p.count / 2
        for i in 1..<(p.count - 1) {
            let d = evaluate(s, u[i]) - p[i], e = (d * d).sum().squareRoot()
            if e > error { error = e; index = i }
        }
        return (error, index)
    }

    private static func reparameterize(_ p: [D3], _ u: [Double], _ s: Span) -> [Double] {
        u.indices.map { i in
            let t = u[i], r = 1 - t
            let q = evaluate(s, t) - p[i]
            let w0: Double = 3 * r * r, w1: Double = 6 * r * t, w2: Double = 3 * t * t
            let ab: D3 = s.b - s.a, bc: D3 = s.c - s.b, cd: D3 = s.d - s.c
            let d1: D3 = ab * w0 + bc * w1 + cd * w2
            let d2: D3 = (bc - ab) * (6 * r) + (cd - bc) * (6 * t)
            let denominator = (d1 * d1).sum() + (q * d2).sum()
            guard denominator != 0 else { return t }
            return min(max(t - (q * d1).sum() / denominator, 0), 1)
        }
    }
}
