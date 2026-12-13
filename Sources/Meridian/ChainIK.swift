import Foundation

/// FABRIK over a chain of joint origins, root first. Segment lengths stay
/// fixed and the root never moves. A pole turns the bend about the
/// root-to-tip axis without moving either end.
public enum ChainIK {
    public static func solve(_ points: [D3], target: D3, pole: D3? = nil, iterations: Int = 16,
                             tolerance: Double = 1e-6) -> [D3]? {
        guard points.count >= 2, (points + [target]).allSatisfy({ $0.inWorld }) else { return nil }
        let lengths = zip(points, points.dropFirst()).map { distance($1, $0) }
        guard lengths.allSatisfy({ $0 > 0 && $0.isFinite }) else { return nil }
        let root = points[0], total = lengths.reduce(0, +)
        var p = points
        if let pole { p = bent(p, towards: pole) }
        if distance(target, root) >= total {
            let axis = direction(target - root, fallback: p[p.count - 1] - root)
            for i in 1..<p.count { p[i] = p[i - 1] + axis * lengths[i - 1] }
            return p
        }
        for _ in 0..<max(1, iterations) {
            p[p.count - 1] = target
            for i in stride(from: p.count - 2, through: 0, by: -1) {
                p[i] = p[i + 1] + direction(p[i] - p[i + 1], fallback: points[i] - points[i + 1]) * lengths[i]
            }
            p[0] = root
            for i in 1..<p.count {
                p[i] = p[i - 1] + direction(p[i] - p[i - 1], fallback: points[i] - points[i - 1]) * lengths[i - 1]
            }
            if distance(p[p.count - 1], target) <= tolerance * total { break }
        }
        if let pole { p = bent(p, towards: pole) }
        return p
    }

    /// Rotate the interior joints about the root-tip axis so their mean
    /// sideways offset points at the pole.
    static func bent(_ p: [D3], towards pole: D3) -> [D3] {
        guard p.count > 2 else { return p }
        let root = p[0], span = p[p.count - 1] - root, n = (span * span).sum().squareRoot()
        guard n > 1e-12 else { return p }
        let axis = span / n
        func side(_ v: D3) -> D3 { v - axis * (v * axis).sum() }
        let bend = p.dropFirst().dropLast().reduce(D3(0, 0, 0)) { $0 + side($1 - root) }, want = side(pole - root)
        let a = (bend * bend).sum().squareRoot(), b = (want * want).sum().squareRoot()
        guard a > 1e-9 * n, b > 1e-9 * n else { return p }
        let angle = atan2((cross3(bend, want) * axis).sum(), (bend * want).sum())
        let turn = TrackRotation(axis: axis, angle: angle)
        return p.enumerated().map { i, q in i == 0 || i == p.count - 1 ? q : root + turn.rotate(q - root) }
    }

    private static func distance(_ a: D3, _ b: D3) -> Double { ((a - b) * (a - b)).sum().squareRoot() }

    private static func direction(_ v: D3, fallback: D3) -> D3 {
        let n = (v * v).sum().squareRoot()
        if n > 1e-12 { return v / n }
        let m = (fallback * fallback).sum().squareRoot()
        return m > 0 ? fallback / m : D3(0, 1, 0)
    }
}

extension TrackRotation {
    /// Shortest turn taking one direction onto another.
    init(from a: D3, to b: D3) {
        let la = (a * a).sum().squareRoot(), lb = (b * b).sum().squareRoot()
        guard la > 0, lb > 0 else { self = .identity; return }
        let u = a / la, v = b / lb, c = (u * v).sum()
        if c < -1 + 1e-12 {
            let side = abs(u.x) < 0.8 ? D3(1, 0, 0) : D3(0, 1, 0)
            self.init(axis: cross3(u, side), angle: .pi)
            return
        }
        let axis = cross3(u, v)
        self = TrackRotation(w: 1 + c, x: axis.x, y: axis.y, z: axis.z).normalized
    }
}
