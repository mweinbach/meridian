import Foundation

/// Approximate convex decomposition for a dynamic body with a concave shape.
/// Pieces of the surface are cut in two by axis-aligned planes, always taking
/// the cut that removes the most empty space from the hulls, until the part
/// budget is spent or no cut is worth a fiftieth of the starting volume.
/// Hulls of pieces on opposite sides of a plane cannot overlap, so their
/// volumes add and the mass properties of the whole are a plain sum.
///
/// It is greedy and only cuts across the entity's own axes, at even steps
/// and where the surface has corners, so it squares off an L, a U or a table
/// exactly and follows a diagonal or a curve only in steps. It looks one cut
/// past a cut that gains nothing, which is what opens a ring, a tube or a
/// bowl, and no further. The report says how much space is still filled in.
enum ConvexDecomposition {
    static let triangleLimit = 100_000

    struct Piece {
        var corners: [D3]
        var hull: ConvexHull
        var error = 0.0
        /// The cuts that bound it, infinite where it still ends at the surface.
        var low = D3(repeating: -.infinity), high = D3(repeating: .infinity)
    }

    /// `needs` is how many parts must still be free for the gain to be had.
    private typealias Cut = (gain: Double, halves: (Piece, Piece), needs: Int)

    /// `corners` holds three points per triangle and `enclosed` the volume
    /// they bound when they close a solid. Empty when they span no volume.
    static func hulls(_ corners: [D3], parts: Int, vertices: Int, enclosed: Double?) -> [ConvexHull] {
        guard let whole = ConvexHull.build(corners, budget: vertices)?.hull else { return [] }
        let solid = enclosed == nil ? [] : corners
        var pieces = [Piece(corners: corners, hull: whole)], cuts: [Cut??] = [nil]
        let worth = whole.volume * 0.02
        var filled = whole.volume
        // No cut can remove more empty space than the hulls still hold.
        while pieces.count < parts, filled - (enclosed ?? 0) > worth {
            for i in pieces.indices where cuts[i] == nil {
                var cut = bestCut(pieces[i], solid: solid, vertices: vertices)
                if cut?.gain ?? 0 <= worth { cut = opening(pieces[i], solid: solid, vertices: vertices, worth: worth) }
                cuts[i] = .some(cut)
            }
            var choice = -1, gain = worth
            for i in pieces.indices {
                if let cut = cuts[i] ?? nil, cut.gain > gain, pieces.count + cut.needs <= parts { gain = cut.gain; choice = i }
            }
            guard choice >= 0, let cut = cuts[choice] ?? nil else { break }
            filled -= pieces[choice].hull.volume - cut.halves.0.hull.volume - cut.halves.1.hull.volume
            pieces[choice] = cut.halves.0
            pieces.insert(cut.halves.1, at: choice + 1)
            cuts[choice] = nil
            cuts.insert(nil, at: choice + 1)
        }
        return pieces.map(\.hull)
    }

    private static func bestCut(_ piece: Piece, solid: [D3], vertices: Int) -> Cut? {
        var best: Cut?
        let low = piece.hull.low, size = piece.hull.high - low
        for axis in 0..<3 where size[axis] > 0 {
            for plane in planes(piece.corners, axis: axis, low: low[axis], size: size[axis]) {
                guard let halves = halves(piece, axis: axis, at: plane, solid: solid, vertices: vertices) else { continue }
                let gain = piece.hull.volume - halves.0.hull.volume - halves.1.hull.volume
                if gain > (best?.gain ?? 0) + piece.hull.volume * 1e-9 { best = (gain, halves, 1) }
            }
        }
        return best
    }

    /// Each half of a ring still spans the hole, so no one cut gains
    /// anything and a quarter is the first piece that does. Halve the piece
    /// across each axis and count what the halves could then lose.
    private static func opening(_ piece: Piece, solid: [D3], vertices: Int, worth: Double) -> Cut? {
        var best: Cut?
        let low = piece.hull.low, size = piece.hull.high - low
        for axis in 0..<3 where size[axis] > 0 {
            guard let halves = halves(piece, axis: axis, at: low[axis] + size[axis] / 2, solid: solid, vertices: vertices) else { continue }
            var gain = piece.hull.volume - halves.0.hull.volume - halves.1.hull.volume
            for half in [halves.0, halves.1] {
                if let cut = bestCut(half, solid: solid, vertices: vertices), cut.gain > worth { gain += cut.gain }
            }
            if gain > max(best?.gain ?? 0, worth) + piece.hull.volume * 1e-9 { best = (gain, halves, 2) }
        }
        return best
    }

    static func halves(_ piece: Piece, axis: Int, at plane: Double, solid: [D3], vertices: Int) -> (Piece, Piece)? {
        var (left, right) = split(piece.corners, axis: axis, at: plane)
        // Where the plane meets two earlier cuts inside the solid, a half
        // has a corner that lies on no triangle of the surface. The test is
        // made a little way into the half, so that a corner the solid only
        // touches from outside is not taken for one.
        let u = (axis + 1) % 3, v = (axis + 2) % 3, step = (piece.hull.high - piece.hull.low) * 1e-6
        for a in [piece.low[u], piece.high[u]] where a.isFinite {
            for b in [piece.low[v], piece.high[v]] where b.isFinite {
                var corner = D3.zero, inward = step
                corner[axis] = plane
                corner[u] = a
                corner[v] = b
                if a == piece.high[u] { inward[u] = -step[u] }
                if b == piece.high[v] { inward[v] = -step[v] }
                if inside(corner + inward, solid) { right += [corner, corner, corner] }
                inward[axis] = -step[axis]
                if inside(corner + inward, solid) { left += [corner, corner, corner] }
            }
        }
        guard !left.isEmpty, !right.isEmpty, let a = ConvexHull.build(left, budget: vertices),
              let b = ConvexHull.build(right, budget: vertices) else { return nil }
        var first = Piece(corners: left, hull: a.hull, error: a.error, low: piece.low, high: piece.high)
        var second = Piece(corners: right, hull: b.hull, error: b.error, low: piece.low, high: piece.high)
        first.high[axis] = plane
        second.low[axis] = plane
        return (first, second)
    }

    /// Whether a closed surface holds the point: two of three rays cross it
    /// an odd number of times. One ray can run along an edge and miscount.
    private static func inside(_ point: D3, _ solid: [D3]) -> Bool {
        var votes = 0
        for ray in [D3(1, 0.3713, 0.618), D3(-0.5412, 1, 0.2887), D3(0.4472, -0.6325, 1)] where !solid.isEmpty {
            var crossings = 0
            for t in stride(from: 0, to: solid.count, by: 3) {
                let e1 = solid[t + 1] - solid[t], e2 = solid[t + 2] - solid[t], s = point - solid[t]
                let p = ray.crossed(with: e2), det = (e1 * p).sum()
                guard det != 0 else { continue }
                let q = s.crossed(with: e1), a = (s * p).sum() / det, b = (ray * q).sum() / det
                if a >= 0, b >= 0, a + b <= 1, (e2 * q).sum() / det > 0 { crossings += 1 }
            }
            votes += crossings & 1
        }
        return votes >= 2
    }

    /// Where a piece may be cut across an axis: five even steps, and up to
    /// eight of the places its own corners sit, which is where a notch or a
    /// step in the surface begins and a cut squares it off exactly.
    static func planes(_ corners: [D3], axis: Int, low: Double, size: Double) -> [Double] {
        let margin = size * 1e-6
        var levels = corners.map { $0[axis] }.filter { $0 > low + margin && $0 < low + size - margin }.sorted()
        var distinct = [Double]()
        for level in levels where distinct.last.map({ level - $0 > margin }) ?? true { distinct.append(level) }
        levels = distinct.count <= 8 ? distinct : (0..<8).map { distinct[(2 * $0 + 1) * distinct.count / 16] }
        // Corners first: of two cuts that gain the same, the one on a
        // corner leaves whole boxes and the even step leaves a sliver.
        for step in 1...5 {
            let level = low + size * Double(step) / 6
            if !levels.contains(where: { abs($0 - level) <= margin }) { levels.append(level) }
        }
        return levels
    }

    /// Cut every triangle by the plane. A triangle that straddles it leaves
    /// one triangle on one side and two on the other, both along the cut, so
    /// each side's hull reaches the plane exactly where the solid does. A
    /// triangle lying in the plane goes to the side the solid is on, which
    /// is behind it: the other side has nothing there.
    private static func split(_ corners: [D3], axis: Int, at plane: Double) -> (left: [D3], right: [D3]) {
        var left = [D3](), right = [D3]()
        for t in stride(from: 0, to: corners.count, by: 3) {
            let p = [corners[t], corners[t + 1], corners[t + 2]]
            let d = p.map { $0[axis] - plane }
            if d.allSatisfy({ $0 == 0 }) {
                if (p[1] - p[0]).crossed(with: p[2] - p[0])[axis] >= 0 { left += p } else { right += p }
                continue
            }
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
