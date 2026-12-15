import Foundation

extension MeshUnwrapSurface {
    /// A face laid flat without distortion: first corner at the origin,
    /// second on +X, third above the axis.
    @inline(__always) func reference(_ face: Int32) -> (D2, D2, D2) {
        let base = Int(face) * 3
        let a = position[Int(topology.corners[base])], u = position[Int(topology.corners[base + 1])] - a
        let v = position[Int(topology.corners[base + 2])] - a
        let length = (u * u).sum().squareRoot()
        return (.zero, D2(length, 0), D2((u * v).sum() / length, 2 * area[Int(face)] / length))
    }

    /// Least squares conformal map of one chart. Each triangle asks its
    /// image to be a rotated, scaled copy of itself; two pinned vertices
    /// remove the freedom to move, turn and scale the whole chart. The
    /// result is then scaled to the chart's surface area.
    /// Returns false when the chart has no flat image: it is closed, or
    /// the solution folds over itself.
    /// `projected` keeps the view along the mean normal and solves nothing.
    func flatten(_ chart: inout MeshUnwrapChart, projected: Bool = false) -> Bool {
        let count = chart.points.count
        guard !chart.boundary.isEmpty else { return false }
        if projected {
            var mean = D3.zero
            for face in chart.faces { mean += normal[Int(face)] * area[Int(face)] }
            let facing = (mean * mean).sum().squareRoot()
            guard facing > 0.2 * chart.area else { return false }
            let n = mean / facing, axis = abs(n.x) < 0.6 ? D3(1, 0, 0) : D3(0, 1, 0)
            var t = axis - n * (axis * n).sum()
            t /= (t * t).sum().squareRoot()
            let b = D3(n.y * t.z - n.z * t.y, n.z * t.x - n.x * t.z, n.x * t.y - n.y * t.x)
            chart.uv = chart.points.map { D2((position[Int($0)] * t).sum(), (position[Int($0)] * b).sum()) }
            return settle(&chart)
        }
        func far(from origin: Int) -> Int {
            var best = origin, distance = -1.0
            for i in 0..<count {
                let d = position[Int(chart.points[i])] - position[Int(chart.points[origin])], squared = (d * d).sum()
                if squared > distance { (best, distance) = (i, squared) }
            }
            return best
        }
        let first = far(from: 0), second = far(from: first)
        let apart = position[Int(chart.points[second])] - position[Int(chart.points[first])]
        let span = (apart * apart).sum().squareRoot()
        guard first != second, span > 0 else { return false }

        var system = MeshUnwrapSystem(count: count, triangles: chart.corners)
        for (i, face) in chart.faces.enumerated() {
            let z = reference(face), scale = 1 / (2 * area[Int(face)])
            let w = [z.2 - z.1, z.0 - z.2, z.1 - z.0]
            for j in 0..<3 {
                for k in 0..<3 {
                    let same = (w[j].x * w[k].x + w[j].y * w[k].y) * scale, turn = (w[j].y * w[k].x - w[j].x * w[k].y) * scale
                    system.add(chart.corners[i * 3 + j], chart.corners[i * 3 + k], SIMD4(same, turn, -turn, same))
                }
            }
        }
        system.pinned[first] = true
        system.pinned[second] = true

        // Start from the view along the chart's mean normal, turned and
        // scaled to agree with the pins. Any start converges; this one is close.
        var uv = [D2](repeating: .zero, count: count)
        var mean = D3.zero
        for face in chart.faces { mean += normal[Int(face)] * area[Int(face)] }
        let facing = (mean * mean).sum().squareRoot()
        if facing > 0.2 * chart.area {
            let n = mean / facing, axis = abs(n.x) < 0.6 ? D3(1, 0, 0) : D3(0, 1, 0)
            var t = axis - n * (axis * n).sum()
            t /= (t * t).sum().squareRoot()
            let b = D3(n.y * t.z - n.z * t.y, n.z * t.x - n.x * t.z, n.x * t.y - n.y * t.x)
            let flat = chart.points.map { D2((position[Int($0)] * t).sum(), (position[Int($0)] * b).sum()) }
            let d = flat[second] - flat[first], squared = (d * d).sum()
            if squared > 1e-12 * span * span {
                // Complex division by d, times the pin distance.
                for i in 0..<count {
                    let p = flat[i] - flat[first]
                    uv[i] = D2(p.x * d.x + p.y * d.y, p.y * d.x - p.x * d.y) * (span / squared)
                }
            }
        }
        uv[first] = .zero
        uv[second] = D2(span, 0)
        system.solve(&uv, tolerance: 1e-8)
        chart.uv = uv
        return settle(&chart)
    }

    /// Scale a chart to its surface area and check that no face is
    /// reversed and its border does not cross itself.
    func settle(_ chart: inout MeshUnwrapChart) -> Bool {
        var total = 0.0
        for i in chart.faces.indices { total += signedArea(chart, i) }
        guard total.isFinite, total != 0 else { return false }
        if total < 0 {
            for i in chart.uv.indices { chart.uv[i].y = -chart.uv[i].y }
            total = -total
        }
        let scale = (chart.area / total).squareRoot()
        guard scale.isFinite else { return false }
        for i in chart.uv.indices { chart.uv[i] *= scale }
        for (i, face) in chart.faces.enumerated() where !(signedArea(chart, i) > 1e-9 * area[Int(face)]) { return false }
        return !crosses(chart)
    }

    @inline(__always) func signedArea(_ chart: MeshUnwrapChart, _ i: Int) -> Double {
        let a = chart.uv[Int(chart.corners[i * 3])], b = chart.uv[Int(chart.corners[i * 3 + 1])], c = chart.uv[Int(chart.corners[i * 3 + 2])]
        return ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2
    }

    /// Whether two border edges of a flattened chart cross. With no face
    /// reversed, a border that does not cross itself bounds a one-to-one image.
    private func crosses(_ chart: MeshUnwrapChart) -> Bool {
        let edges = chart.boundary
        guard edges.count > 3 else { return false }
        var low = D2(repeating: .infinity), high = -low, length = 0.0
        for edge in edges {
            let a = chart.uv[Int(edge.x)], b = chart.uv[Int(edge.y)]
            low = pointwiseMin(low, pointwiseMin(a, b))
            high = pointwiseMax(high, pointwiseMax(a, b))
            length += ((b - a) * (b - a)).sum().squareRoot()
        }
        let cell = max(length / Double(edges.count), max(high.x - low.x, high.y - low.y) / 1024, 1e-300)
        let columns = Int((high.x - low.x) / cell) + 1, rows = Int((high.y - low.y) / cell) + 1
        // Bucket edges by cell with a counting sort, so the order is fixed.
        func span(_ edge: SIMD2<Int32>) -> (Int, Int, Int, Int) {
            let a = chart.uv[Int(edge.x)], b = chart.uv[Int(edge.y)]
            return (Int((min(a.x, b.x) - low.x) / cell), Int((max(a.x, b.x) - low.x) / cell),
                    Int((min(a.y, b.y) - low.y) / cell), Int((max(a.y, b.y) - low.y) / cell))
        }
        var start = [Int32](repeating: 0, count: columns * rows + 1)
        for edge in edges {
            let s = span(edge)
            for y in s.2...s.3 { for x in s.0...s.1 { start[y * columns + x + 1] += 1 } }
        }
        for i in 1..<start.count { start[i] += start[i - 1] }
        var fill = start, items = [Int32](repeating: 0, count: Int(start[start.count - 1]))
        for (i, edge) in edges.enumerated() {
            let s = span(edge)
            for y in s.2...s.3 {
                for x in s.0...s.1 {
                    items[Int(fill[y * columns + x])] = Int32(i)
                    fill[y * columns + x] += 1
                }
            }
        }
        func side(_ a: D2, _ b: D2, _ c: D2) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        for bucket in 0..<columns * rows {
            let range = Int(start[bucket])..<Int(start[bucket + 1])
            for i in range {
                let e = edges[Int(items[i])], a = chart.uv[Int(e.x)], b = chart.uv[Int(e.y)]
                for j in range where j > i {
                    let f = edges[Int(items[j])]
                    guard e.x != f.x, e.x != f.y, e.y != f.x, e.y != f.y else { continue }
                    let c = chart.uv[Int(f.x)], d = chart.uv[Int(f.y)]
                    let s1 = side(a, b, c), s2 = side(a, b, d), s3 = side(c, d, a), s4 = side(c, d, b)
                    if ((s1 > 0 && s2 < 0) || (s1 < 0 && s2 > 0)) && ((s3 > 0 && s4 < 0) || (s3 < 0 && s4 > 0)) { return true }
                }
            }
        }
        return false
    }

    /// Texture stretch of a chart at its own scale: the root mean square
    /// of how far a unit step in the texture travels on the surface. One
    /// for a chart that lies flat without distortion, more when parts of it
    /// are squeezed. A triangle squeezed below a hundredth of its size counts
    /// as that, so a sliver of no area cannot condemn the chart around it.
    func stretch(_ chart: MeshUnwrapChart) -> Double {
        var sum = 0.0
        for (i, face) in chart.faces.enumerated() {
            let s = singular(reference(face), (chart.uv[Int(chart.corners[i * 3])], chart.uv[Int(chart.corners[i * 3 + 1])],
                                               chart.uv[Int(chart.corners[i * 3 + 2])]))
            sum += area[Int(face)] * min(1e4, (1 / (s.x * s.x) + 1 / (s.y * s.y)) / 2)
        }
        return (sum / chart.area).squareRoot()
    }

    /// Greatest and least scaling of the map from a flat reference triangle
    /// to its image in the texture.
    @inline(__always) func singular(_ z: (D2, D2, D2), _ w: (D2, D2, D2)) -> D2 {
        // The reference has its second corner on +X, so its inverse is triangular.
        let e = z.1.x, f = z.2.x, g = z.2.y
        let p = w.1 - w.0, q = w.2 - w.0
        let c1 = p / e, c2 = (q - p * (f / e)) / g
        let a = (c1 * c1).sum(), b = (c1 * c2).sum(), c = (c2 * c2).sum()
        let root = ((a - c) * (a - c) + 4 * b * b).squareRoot()
        return D2(((a + c + root) / 2).squareRoot(), (max(0, a + c - root) / 2).squareRoot())
    }

    /// As-rigid-as-possible relaxation: alternately find the rotation that
    /// best fits each triangle's image to its true shape, then the vertex
    /// positions that best fit those rotated triangles. Trades some of the
    /// conformal map's angle preservation for more even area. Keeps the
    /// conformal result if the relaxed one folds.
    func relax(_ chart: inout MeshUnwrapChart, iterations: Int) {
        guard iterations > 0, chart.faces.count > 1 else { return }
        let count = chart.points.count, original = chart.uv
        var system = MeshUnwrapSystem(count: count, triangles: chart.corners)
        var shapes: [(D2, D2, D2)] = [], weights: [D3] = []
        for (i, face) in chart.faces.enumerated() {
            let z = reference(face), doubled = 2 * area[Int(face)]
            // Half the cotangent of the angle opposite each edge.
            let w = D3(((z.1 - z.0) * (z.2 - z.0)).sum(), ((z.2 - z.1) * (z.0 - z.1)).sum(), ((z.0 - z.2) * (z.1 - z.2)).sum()) / (2 * doubled)
            shapes.append(z)
            weights.append(w)
            for k in 0..<3 {
                let a = chart.corners[i * 3 + (k + 1) % 3], b = chart.corners[i * 3 + (k + 2) % 3], weight = SIMD4(w[k], 0, 0, w[k])
                system.add(a, a, weight)
                system.add(b, b, weight)
                system.add(a, b, -weight)
                system.add(b, a, -weight)
            }
        }
        system.pinned[0] = true
        var uv = chart.uv
        for _ in 0..<iterations {
            for i in system.right.indices { system.right[i] = .zero }
            for i in chart.faces.indices {
                let z = [shapes[i].0, shapes[i].1, shapes[i].2]
                let v = (0..<3).map { chart.corners[i * 3 + $0] }
                var turn = D2.zero
                for k in 0..<3 {
                    let a = (k + 1) % 3, b = (k + 2) % 3, du = uv[Int(v[a])] - uv[Int(v[b])], dz = z[a] - z[b]
                    turn += D2(du.x * dz.x + du.y * dz.y, du.y * dz.x - du.x * dz.y) * weights[i][k]
                }
                let size = (turn * turn).sum().squareRoot()
                let rotation = size > 0 ? turn / size : D2(1, 0)
                for k in 0..<3 {
                    let a = (k + 1) % 3, b = (k + 2) % 3, dz = z[a] - z[b]
                    let target = D2(rotation.x * dz.x - rotation.y * dz.y, rotation.y * dz.x + rotation.x * dz.y) * weights[i][k]
                    system.right[Int(v[a])] += target
                    system.right[Int(v[b])] -= target
                }
            }
            system.solve(&uv, tolerance: 1e-7)
        }
        chart.uv = uv
        if !settle(&chart) {
            chart.uv = original
            _ = settle(&chart)
        }
    }
}
