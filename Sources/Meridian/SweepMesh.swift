import Foundation

private func cross(_ a: D3, _ b: D3) -> D3 { D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
private func dot(_ a: D3, _ b: D3) -> Double { (a * b).sum() }
private func unit(_ v: D3) -> D3 { let l = dot(v, v).squareRoot(); return l > 0 ? v / l : .zero }

/// The rings of a sweep: where each sits, how far along, and its size.
private struct SweepPath {
    var points: [D3] = []
    var scales: [Double] = []
    /// Distance along the path as a fraction of its length.
    var along: [Double] = []
    var length = 0.0
    var closed = false
}

extension SweepRecipe {
    /// The spine as rings: smoothed onto a curve when asked, with a size for each.
    private func path() throws -> SweepPath {
        guard (2...4096).contains(spine.count), spine.allSatisfy({ abs($0.x) <= 1e6 && abs($0.y) <= 1e6 && abs($0.z) <= 1e6 }) else {
            throw ModelingError("A sweep needs a spine of 2...4096 points within ±1000000 metres")
        }
        let closed = spine[0] == spine[spine.count - 1], extra = smooth ?? 0
        guard !closed || spine.count >= 4 else { throw ModelingError("A closed spine needs at least three distinct points before it returns to the first") }
        guard (0...64).contains(extra) else { throw ModelingError("smooth must be within 0...64") }
        var sizes = [Double](repeating: 1, count: spine.count)
        if let scales {
            guard scales.count == spine.count || scales.count == 2, scales.allSatisfy({ (0.0001...10000).contains($0) }) else {
                throw ModelingError("scales needs one value within 0.0001...10000 for each spine point, or two for the start and the end")
            }
            guard !closed || scales[0] == scales[scales.count - 1] else { throw ModelingError("A closed spine needs the same scale at its start and end") }
            if scales.count == spine.count { sizes = scales.map(Double.init) }
        }
        var knots = spine.map { D3($0) }
        if let fillet {
            guard fillet > 0, fillet <= 1e6 else { throw ModelingError("fillet must be a positive radius in metres") }
            guard extra == 0 else { throw ModelingError("Give fillet or smooth, not both: fillet rounds corners with arcs, smooth lays a curve through the points") }
            (knots, sizes) = Self.rounded(knots, sizes: sizes, radius: Double(fillet), closed: closed)
        }
        let last = knots.count - 1
        func knot(_ k: Int) -> D3 {
            if closed { return knots[((k % last) + last) % last] }
            return knots[min(max(k, 0), last)]
        }
        var path = SweepPath()
        path.closed = closed
        for k in 0..<last {
            for step in 0...extra where step == 0 || extra > 0 {
                let t = Double(step) / Double(extra + 1)
                // A uniform Catmull-Rom curve passes through every spine point.
                let a = knot(k - 1), b = knot(k), c = knot(k + 1), d = knot(k + 2)
                let slope: D3 = c - a
                let bend: D3 = a * 2 - b * 5 + c * 4 - d
                let twist: D3 = b * 3 - a - c * 3 + d
                var curve = b + slope * (0.5 * t)
                curve += bend * (0.5 * t * t)
                curve += twist * (0.5 * t * t * t)
                path.points.append(step == 0 ? b : curve)
                path.scales.append(sizes[k] + (sizes[k + 1] - sizes[k]) * t)
            }
        }
        path.points.append(knots[last])
        path.scales.append(sizes[last])
        guard path.points.count <= SweepRecipe.maximumRings else { throw ModelingError("The smoothed or filleted spine has more than \(SweepRecipe.maximumRings) rings") }
        var travelled = [0.0]
        for k in 1..<path.points.count {
            let d = path.points[k] - path.points[k - 1], step = dot(d, d).squareRoot()
            guard step > 1e-7 else { throw ModelingError("The sweep spine has repeated points near point \(k * spine.count / path.points.count)") }
            travelled.append(travelled[k - 1] + step)
        }
        path.length = travelled[travelled.count - 1]
        path.along = travelled.map { $0 / path.length }
        if let scales, scales.count == 2, spine.count != 2 || fillet != nil {
            path.scales = path.along.map { Double(scales[0]) + Double(scales[1] - scales[0]) * $0 }
        }
        return path
    }

    /// The spine with each corner replaced by a circular arc, one ring every
    /// 11.25 degrees of turn. A corner keeps its size along its arc.
    private static func rounded(_ knots: [D3], sizes: [Double], radius: Double, closed: Bool) -> ([D3], [Double]) {
        let count = closed ? knots.count - 1 : knots.count
        var points: [D3] = [], scales: [Double] = []
        for k in 0..<count {
            let here = knots[k]
            guard closed || (k > 0 && k < count - 1) else { points.append(here); scales.append(sizes[k]); continue }
            let before = knots[(k - 1 + count) % count], after = knots[(k + 1) % count]
            let d1 = unit(here - before), d2 = unit(after - here), turn = acos(min(1, max(-1, dot(d1, d2))))
            guard turn > 1e-6, turn < .pi - 1e-3 else { points.append(here); scales.append(sizes[k]); continue }
            // Shrink the arc so neighbouring arcs never overlap.
            let room = 0.5 * min(dot(here - before, here - before).squareRoot(), dot(after - here, after - here).squareRoot())
            let reach = min(radius * tan(turn / 2), room), r = reach / tan(turn / 2)
            let start = here - d1 * reach, toward = unit(d2 - d1 * dot(d1, d2)), centre = start + toward * r
            let axis = unit(cross(d1, d2)), arm = start - centre, steps = max(1, Int((turn / (.pi / 16)).rounded(.up)))
            for j in 0...steps {
                let angle = turn * Double(j) / Double(steps)
                points.append(centre + arm * cos(angle) + cross(axis, arm) * sin(angle))
                scales.append(sizes[k])
            }
        }
        if closed { points.append(points[0]); scales.append(scales[0]) }
        return (points, scales)
    }

    /// Build the sweep: a closed, outward-wound mesh with one ring of
    /// vertices per cross-section. Corners sharper than `sharpAngle`, in the
    /// profile or along the path, get their own vertices so they shade hard.
    public func build() throws -> SweepBuild {
        let outlines = try outlines(), stations = try stations(), path = try path()
        let n = outlines[0].count, m = path.points.count, closed = path.closed
        let capped = !closed && (caps ?? true), turn = Double(twist ?? 0)
        let limit = Double(sharpAngle ?? 40) * .pi / 180
        guard turn.isFinite, abs(turn) <= 1000, (0...180).contains(sharpAngle ?? 40) else {
            throw ModelingError("A sweep needs a finite twist and a sharpAngle within 0...180 degrees")
        }
        guard !closed || abs(turn / (2 * .pi) - (turn / (2 * .pi)).rounded()) < 1e-4 else {
            throw ModelingError("A closed sweep can only twist by whole turns, or its ends would not meet")
        }
        guard 2 * n * (m - 1) + (capped ? 2 * (n - 2) : 0) <= DenseMeshRecipe.maximumTriangles else {
            throw ModelingError("The sweep would have more than \(DenseMeshRecipe.maximumTriangles) triangles; use fewer rings or profile corners")
        }

        // Frames. A closed path borrows a point from each side of its seam so the seam has a proper tangent.
        let points = path.points
        func heading(_ k: Int) -> D3? {
            let a = k < 0 ? (closed ? m - 2 : -1) : k, b = a + 1
            guard a >= 0, b < m else { return closed && a == m - 1 ? unit(points[1] - points[0]) : nil }
            return unit(points[b] - points[a])
        }
        for i in 0..<m {
            guard let before = heading(i - 1), let after = heading(i), dot(before, after) <= -0.866 else { continue }
            throw ModelingError("The spine turns back on itself near ring \(i); add points to round the corner")
        }
        let walked = closed ? [points[m - 2]] + points + [points[1]] : points
        let first = unit(walked[1] - walked[0])
        let lean = up.map { D3($0) } ?? (abs(first.y) < 0.9 ? D3(0, 1, 0) : D3(0, 0, -1))
        let side = cross(lean, first)
        guard dot(side, side) > 1e-12 else { throw ModelingError("up must not point along the start of the spine") }
        var frames = try transportedFrames(walked, side: side, named: "The sweep spine")
        if closed { frames = Array(frames[1...m]) }
        // What a closed path's frame has turned by when it comes home; unwound evenly along the path.
        var drift = 0.0
        if closed {
            let (t, a) = frames[0], b = frames[m - 1].1
            drift = atan2(dot(cross(b, a), t), dot(a, b))
        }

        // Ring positions.
        var grid = [D3](repeating: .zero, count: m * n), flat = [D2](repeating: .zero, count: m * n), sharpRing = [Bool](repeating: false, count: m)
        for i in 0..<m {
            let v = path.along[i]
            var upper = stations.firstIndex { $0 >= v } ?? stations.count - 1
            if upper == 0 { upper = min(1, stations.count - 1) }
            let lower = max(upper - 1, 0), span = stations[upper] - stations[lower]
            let mix = span > 0 ? min(max((v - stations[lower]) / span, 0), 1) : 0
            let angle = turn * v + drift * v, c = cos(angle), s = sin(angle), size = path.scales[i]
            let (t, r) = frames[i], b = cross(t, r)
            var mitre: (D3, Double)?
            if let before = heading(i - 1), let after = heading(i) {
                sharpRing[i] = acos(min(max(dot(before, after), -1), 1)) > limit
                let across = after - before
                if dot(across, across) > 1e-18 { mitre = (unit(across), 1 / dot(before, t) - 1) }
            }
            for j in 0..<n {
                let q = (outlines[lower][j] + (outlines[upper][j] - outlines[lower][j]) * mix) * size
                let turned = D2(q.x * c - q.y * s, q.x * s + q.y * c)
                var offset = r * turned.x + b * turned.y
                // Stretch across a corner so the section keeps its size on both sides of it.
                if let (axis, stretch) = mitre { offset += axis * (dot(offset, axis) * stretch) }
                grid[i * n + j] = points[i] + offset
                flat[i * n + j] = turned
            }
        }

        // Corners of the profile that shade hard, judged on every profile.
        var sharpCorner = [Bool](repeating: false, count: n), around = [Double](repeating: 0, count: n + 1)
        for outline in outlines {
            for j in 0..<n {
                let a = outline[(j + n - 1) % n], b = outline[j], c = outline[(j + 1) % n]
                let d1 = b - a, d2 = c - b
                let angle = abs(atan2(d1.x * d2.y - d1.y * d2.x, (d1 * d2).sum()))
                if angle > limit { sharpCorner[j] = true }
            }
        }
        for j in 0..<n { let d = outlines[0][(j + 1) % n] - outlines[0][j]; around[j + 1] = around[j] + (d * d).sum().squareRoot() }

        // Columns of vertices round the profile and rows along the path. A hard corner has one for each side.
        struct Line { var index: Int; var before, after: Bool; var place: Float }
        var columns: [Line] = [], rows: [Line] = []
        for j in 0...n {
            let corner = j % n, u = Float(around[j] / around[n])
            if j == 0 { columns.append(Line(index: 0, before: !sharpCorner[0], after: true, place: 0)) }
            else if j == n { columns.append(Line(index: 0, before: true, after: !sharpCorner[0], place: 1)) }
            else if sharpCorner[corner] {
                columns.append(Line(index: corner, before: true, after: false, place: u))
                columns.append(Line(index: corner, before: false, after: true, place: u))
            } else { columns.append(Line(index: corner, before: true, after: true, place: u)) }
        }
        for i in 0..<m {
            let v = Float(path.along[i]), ends = i == 0 || i == m - 1
            if ends { rows.append(Line(index: i, before: i > 0 || (closed && !sharpRing[i]), after: i == 0 || (closed && !sharpRing[i]), place: v)) }
            else if sharpRing[i] {
                rows.append(Line(index: i, before: true, after: false, place: v))
                rows.append(Line(index: i, before: false, after: true, place: v))
            } else { rows.append(Line(index: i, before: true, after: true, place: v)) }
        }

        // Face normals, weighted by area, then a normal for each vertex from the faces on its side of any hard edge.
        var faces = [D3](repeating: .zero, count: (m - 1) * n)
        for i in 0..<(m - 1) {
            for j in 0..<n {
                let a = grid[i * n + j], b = grid[i * n + (j + 1) % n], c = grid[(i + 1) * n + (j + 1) % n], d = grid[(i + 1) * n + j]
                faces[i * n + j] = cross(c - a, d - b)
            }
        }
        var builder = MeshBuilder(vertices: rows.count * columns.count + (capped ? 2 * n : 0), triangles: 2 * n * (m - 1) + (capped ? 2 * (n - 2) : 0))
        for row in rows {
            var spans: [Int] = []
            if row.before { spans.append(row.index > 0 ? row.index - 1 : m - 2) }
            if row.after { spans.append(row.index < m - 1 ? row.index : 0) }
            for column in columns {
                var normal = D3.zero
                for i in spans {
                    if column.before { normal += faces[i * n + (column.index + n - 1) % n] }
                    if column.after { normal += faces[i * n + column.index] }
                }
                let position = grid[row.index * n + column.index]
                if dot(normal, normal) < 1e-30 { normal = position - points[row.index] }
                builder.vertices.append(Vertex(position: V3(position), normal: V3(unit(normal)), uv: V2(column.place, row.place)))
            }
        }
        var rowBelow = [Int](repeating: 0, count: m), rowAbove = [Int](repeating: 0, count: m)
        for (k, row) in rows.enumerated() { if row.after { rowBelow[row.index] = k }; if row.before { rowAbove[row.index] = k } }
        if closed { rowBelow[0] = 0; rowAbove[m - 1] = rows.count - 1 }
        var columnLeft = [Int](repeating: 0, count: n), columnRight = [Int](repeating: 0, count: n)
        for (k, column) in columns.enumerated() {
            if column.after && k < columns.count - 1 { columnLeft[column.index] = k }
            if column.before && k > 0 { columnRight[(column.index + n - 1) % n] = k }
        }
        let width = columns.count
        for i in 0..<(m - 1) {
            for j in 0..<n {
                let low = rowBelow[i] * width, high = rowAbove[i + 1] * width
                builder.quad(UInt32(low + columnLeft[j]), UInt32(low + columnRight[j]), UInt32(high + columnRight[j]), UInt32(high + columnLeft[j]))
            }
        }

        if capped {
            for (ring, facing) in [(0, -1.0), (m - 1, 1.0)] {
                let base = UInt32(builder.vertices.count), normal = V3(frames[ring].0 * facing)
                var corners: [ProjectedCorner] = []
                var low = D2(repeating: .infinity), high = D2(repeating: -.infinity)
                for j in 0..<n { low = pointwiseMin(low, flat[ring * n + j]); high = pointwiseMax(high, flat[ring * n + j]) }
                let extent = max(high.x - low.x, high.y - low.y, 1e-12)
                for j in 0..<n {
                    let q = flat[ring * n + j]
                    corners.append(ProjectedCorner(x: q.x, y: q.y, index: base + UInt32(j)))
                    builder.vertices.append(Vertex(position: V3(grid[ring * n + j]), normal: normal,
                                                   uv: V2(Float((q.x - low.x) / extent), Float((q.y - low.y) / extent))))
                }
                var indices: [UInt32] = []
                do { try ProjectedCorner.triangulate(&corners, into: &indices) } catch {
                    throw ModelingError("The \(ring == 0 ? "start" : "end") of the sweep cannot be capped: \(error.description)")
                }
                for k in stride(from: 0, to: indices.count, by: 3) {
                    if facing > 0 { builder.triangle(indices[k], indices[k + 1], indices[k + 2]) }
                    else { builder.triangle(indices[k], indices[k + 2], indices[k + 1]) }
                }
            }
        }
        return SweepBuild(mesh: builder.build(), rings: m, profilePoints: n, closed: closed, capped: capped, length: Float(path.length))
    }
}
