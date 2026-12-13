import Foundation

/// Approximate convex decomposition for a dynamic body with a concave shape.
/// Pieces of the surface are cut in two by axis-aligned planes, always taking
/// the cut that removes the most empty space from the hulls, until the part
/// budget is spent or no cut is worth a fiftieth of the starting volume.
/// Hulls of pieces on opposite sides of a plane cannot overlap, so their
/// volumes add and the mass properties of the whole are a plain sum.
///
/// It is greedy and only tries five positions on each axis, so it finds the
/// cuts that square off an L, a U or a table well and follows a diagonal or
/// a curve only in steps. The report says how much space is still filled in.
enum ConvexDecomposition {
    static let triangleLimit = 100_000

    private struct Piece {
        var corners: [D3]
        var hull: ConvexHull
        var cut: (gain: Double, left: [D3], right: [D3], hulls: (ConvexHull, ConvexHull))?
        var examined = false
    }

    /// `corners` holds three points per triangle. Empty when they span no volume.
    static func hulls(_ corners: [D3], parts: Int, vertices: Int) -> [ConvexHull] {
        guard let whole = ConvexHull.build(corners, budget: vertices)?.hull else { return [] }
        var pieces = [Piece(corners: corners, hull: whole)]
        let worth = whole.volume * 0.02
        while pieces.count < parts {
            for i in pieces.indices where !pieces[i].examined {
                pieces[i].cut = bestCut(pieces[i], vertices: vertices)
                pieces[i].examined = true
            }
            var choice = -1, gain = worth
            for (i, piece) in pieces.enumerated() {
                if let cut = piece.cut, cut.gain > gain { gain = cut.gain; choice = i }
            }
            guard choice >= 0, let cut = pieces[choice].cut else { break }
            pieces[choice] = Piece(corners: cut.left, hull: cut.hulls.0)
            pieces.insert(Piece(corners: cut.right, hull: cut.hulls.1), at: choice + 1)
        }
        return pieces.map(\.hull)
    }

    private static func bestCut(_ piece: Piece, vertices: Int) -> (gain: Double, left: [D3], right: [D3], hulls: (ConvexHull, ConvexHull))? {
        var best: (gain: Double, left: [D3], right: [D3], hulls: (ConvexHull, ConvexHull))?
        let low = piece.hull.low, size = piece.hull.high - low
        for axis in 0..<3 where size[axis] > 0 {
            for step in 1...5 {
                let (left, right) = split(piece.corners, axis: axis, at: low[axis] + size[axis] * Double(step) / 6)
                guard !left.isEmpty, !right.isEmpty, let a = ConvexHull.build(left, budget: vertices)?.hull,
                      let b = ConvexHull.build(right, budget: vertices)?.hull else { continue }
                let gain = piece.hull.volume - a.volume - b.volume
                if gain > (best?.gain ?? 0) { best = (gain, left, right, (a, b)) }
            }
        }
        return best
    }

    /// Cut every triangle by the plane. A triangle that straddles it leaves
    /// one triangle on one side and two on the other, both along the cut, so
    /// each side's hull reaches the plane exactly where the solid does.
    private static func split(_ corners: [D3], axis: Int, at plane: Double) -> (left: [D3], right: [D3]) {
        var left = [D3](), right = [D3]()
        for t in stride(from: 0, to: corners.count, by: 3) {
            let p = [corners[t], corners[t + 1], corners[t + 2]]
            let d = p.map { $0[axis] - plane }
            if d.allSatisfy({ $0 <= 0 }) { left += p; continue }
            if d.allSatisfy({ $0 >= 0 }) { right += p; continue }
            var below = [D3](), above = [D3]()
            for i in 0..<3 {
                let j = (i + 1) % 3
                if d[i] <= 0 { below.append(p[i]) }
                if d[i] >= 0 { above.append(p[i]) }
                if (d[i] < 0 && d[j] > 0) || (d[i] > 0 && d[j] < 0) {
                    var cut = p[i] + (p[j] - p[i]) * (d[i] / (d[i] - d[j]))
                    cut[axis] = plane
                    below.append(cut)
                    above.append(cut)
                }
            }
            for k in 1..<max(1, below.count - 1) { left += [below[0], below[k], below[k + 1]] }
            for k in 1..<max(1, above.count - 1) { right += [above[0], above[k], above[k + 1]] }
        }
        return (left, right)
    }
}
