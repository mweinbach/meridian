import Foundation

extension PolyMesh {
    /// Free-form deformation by a grid of control points over a box: the box
    /// given by `low` and `high`, or else the selection's bounds. Each control
    /// point carries an offset from its rest place on the regular grid, and a
    /// vertex moves by the offsets blended at its place in the box: `linear`
    /// between the nearest points, `bezier` by Bernstein polynomials over the
    /// whole grid, `bspline` by clamped uniform B-splines of degree up to 3,
    /// which keep each point's pull local. With no offsets nothing moves.
    /// Vertices outside the box move as the nearest point of its surface does.
    func latticed(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let grid = edit.modifier.grid!, count = grid.reduce(1, *)
        let offsets = edit.modifier.offsets ?? []
        guard offsets.contains(where: { $0 != .zero }) else { return self }
        guard offsets.count == count else { throw ModelingError("lattice offsets must have \(count) points") }
        var low = edit.modifier.low ?? .zero, high = edit.modifier.high ?? .zero
        if edit.modifier.low == nil {
            let picked = chosen.indices.filter { chosen[$0] }
            guard let first = picked.first else { return self }
            low = positions[first]
            high = low
            for v in picked { low = pointwiseMin(low, positions[v]); high = pointwiseMax(high, positions[v]) }
            // A flat selection still gets a box; its thin side stays still under the offsets' average.
            let size = max(high.x - low.x, high.y - low.y, high.z - low.z, 1e-6)
            for k in 0..<3 where high[k] - low[k] < 1e-6 * size { low[k] -= 5e-7 * size; high[k] += 5e-7 * size }
        }
        let mode = edit.mode ?? "bezier"
        let basis = (0..<3).map { Self.latticeBasis(points: grid[$0], mode: mode) }
        var out = positions
        for v in 0..<vertexCount where chosen[v] {
            let p = positions[v]
            var w: [[Double]] = []
            for k in 0..<3 { w.append(basis[k](Double(min(1, max(0, (p[k] - low[k]) / (high[k] - low[k])))))) }
            var move = D3.zero
            for z in 0..<grid[2] where w[2][z] != 0 {
                for y in 0..<grid[1] where w[1][y] != 0 {
                    let wyz = w[1][y] * w[2][z]
                    for x in 0..<grid[0] where w[0][x] != 0 {
                        move += D3(offsets[x + grid[0] * (y + grid[1] * z)]) * (w[0][x] * wyz)
                    }
                }
            }
            out[v] = V3(D3(p) + move)
        }
        return try moving(out)
    }

    /// Weights of `points` control points at a parameter in 0...1.
    static func latticeBasis(points n: Int, mode: String) -> (Double) -> [Double] {
        switch mode {
        case "linear":
            return { t in
                var w = [Double](repeating: 0, count: n)
                let x = t * Double(n - 1), i = min(n - 2, Int(x.rounded(.down))), f = x - Double(i)
                w[i] = 1 - f
                w[i + 1] = f
                return w
            }
        case "bspline":
            let degree = min(3, n - 1)
            // Clamped uniform knots: the curve starts and ends on the end points.
            var knots = [Double](repeating: 0, count: degree + 1)
            let spans = n - degree
            for k in 1..<spans { knots.append(Double(k) / Double(spans)) }
            knots += [Double](repeating: 1, count: degree + 1)
            return { t in
                let span = min(n - 1, max(degree, knots.lastIndex { $0 <= t }!))
                // Cox–de Boor from the degree-zero piece of the span upward.
                var w = [Double](repeating: 0, count: n + degree)
                w[span] = 1
                for d in stride(from: 1, through: degree, by: 1) {
                    var next = [Double](repeating: 0, count: w.count)
                    for i in max(0, span - d)...span {
                        let left = knots[i + d] > knots[i] ? (t - knots[i]) / (knots[i + d] - knots[i]) * w[i] : 0
                        let right = knots[i + d + 1] > knots[i + 1] ? (knots[i + d + 1] - t) / (knots[i + d + 1] - knots[i + 1]) * w[i + 1] : 0
                        next[i] = left + right
                    }
                    w = next
                }
                return Array(w[0..<n])
            }
        default:
            return { t in
                var w = [Double](repeating: 0, count: n)
                var c = 1.0
                for i in 0..<n {
                    w[i] = c * pow(t, Double(i)) * pow(1 - t, Double(n - 1 - i))
                    c = c * Double(n - 1 - i) / Double(i + 1)
                }
                return w
            }
        }
    }
}
