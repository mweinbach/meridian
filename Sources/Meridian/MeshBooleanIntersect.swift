import Foundation

extension MeshBooleanArrangement {
    /// Record the exact intersection of triangle `ta` of the first operand
    /// with `tb` of the second: nothing, a point, a segment, or for coplanar
    /// triangles the outline of each inside the other.
    func intersect(_ ta: Int, _ tb: Int) {
        let a = corners(0, ta), b = corners(1, tb)
        var sb = SIMD3<Int>.zero, sa = SIMD3<Int>.zero
        for i in 0..<3 { sb[i] = points.orient3d(a.x, a.y, a.z, b[i]) }
        if (sb.x > 0 && sb.y > 0 && sb.z > 0) || (sb.x < 0 && sb.y < 0 && sb.z < 0) { return }
        for i in 0..<3 { sa[i] = points.orient3d(b.x, b.y, b.z, a[i]) }
        if (sa.x > 0 && sa.y > 0 && sa.z > 0) || (sa.x < 0 && sa.y < 0 && sa.z < 0) { return }
        if sb == .zero {
            coplanar(ta, tb, a, b)
            return
        }
        // Each triangle meets the other's plane in a point or a segment on
        // the line shared by the two planes. The triangles meet where those
        // two spans overlap, and lexicographic order is order along a line.
        guard let p = section(b, sb, plane: a), let q = section(a, sa, plane: b) else { return }
        let low = points.lexicographic(p.low, q.low) >= 0 ? p.low : q.low
        let high = points.lexicographic(p.high, q.high) <= 0 ? p.high : q.high
        let order = points.lexicographic(low, high)
        guard order <= 0 else { return }
        statistics.intersectingPairs += 1
        for (side, triangle) in [(0, ta), (1, tb)] {
            record(side, triangle, point: low)
            if order < 0 {
                record(side, triangle, point: high)
                record(side, triangle, segment: low, high)
            }
        }
    }

    /// Where a triangle with the given vertex signs crosses a plane: its
    /// vertices on the plane and the crossings of its straddling edges.
    private func section(_ triangle: SIMD3<Int32>, _ signs: SIMD3<Int>, plane: SIMD3<Int32>) -> (low: Int32, high: Int32)? {
        var found: [Int32] = []
        var values: [MeshBooleanInteger?] = [nil, nil, nil]
        func value(_ i: Int) -> MeshBooleanInteger {
            if let known = values[i] { return known }
            let result = points.orient3dValue(plane.x, plane.y, plane.z, triangle[i])
            values[i] = result
            return result
        }
        for i in 0..<3 where signs[i] == 0 { found.append(triangle[i]) }
        for i in 0..<3 where signs[i] * signs[(i + 1) % 3] < 0 {
            let j = (i + 1) % 3
            found.append(points.crossing(triangle[i], triangle[j], value(i), value(j)))
        }
        guard let first = found.first else { return nil }
        guard found.count > 1 else { return (first, first) }
        return points.lexicographic(first, found[1]) <= 0 ? (first, found[1]) : (found[1], first)
    }

    private func coplanar(_ ta: Int, _ tb: Int, _ a: SIMD3<Int32>, _ b: SIMD3<Int32>) {
        guard let (axis, signA) = points.projection(a.x, a.y, a.z) else { return }
        let signB = points.orient2d(b.x, b.y, b.z, dropping: axis)
        statistics.coplanarPairs += 1
        sides[0].coplanar[Int32(ta), default: []].append((Int32(tb), signA == signB))
        sides[1].coplanar[Int32(tb), default: []].append((Int32(ta), signA == signB))
        // Cut each triangle along the other's outline. An edge inside a flat
        // region of its own mesh is not part of that outline, so skipping it
        // keeps coincident faces from inheriting each other's diagonals.
        for (cut, other, outline, target, sign, edges) in [(0, 1, b, a, signA, tb), (1, 0, a, b, signB, ta)] {
            let cutTriangle = cut == 0 ? ta : tb, otherTriangle = cut == 0 ? tb : ta
            for i in 0..<3 where !isFlat(other, edges, i, plane: target, axis: axis) {
                guard let span = clip(outline[i], outline[(i + 1) % 3], to: target, sign: sign, axis: axis) else { continue }
                for point in span.low == span.high ? [span.low] : [span.low, span.high] {
                    record(cut, cutTriangle, point: point)
                    record(other, otherTriangle, point: point)
                }
                if span.low != span.high { record(cut, cutTriangle, segment: span.low, span.high) }
            }
        }
    }

    /// True when the edge leaving corner `i` separates two triangles of one
    /// flat, consistently facing region in the given plane.
    private func isFlat(_ side: Int, _ triangle: Int, _ i: Int, plane: SIMD3<Int32>, axis: Int) -> Bool {
        let topology = sides[side].topology
        guard let mate = topology.mate(triangle * 3 + i) else { return false }
        let own = corners(side, triangle), other = corners(side, mate / 3)
        let apex = other[(mate % 3 + 2) % 3]
        return points.orient3d(plane.x, plane.y, plane.z, apex) == 0
            && points.orient2d(own.x, own.y, own.z, dropping: axis) == points.orient2d(other.x, other.y, other.z, dropping: axis)
    }

    /// The part of segment uv inside a coplanar triangle, as its two end
    /// points in lexicographic order. A convex clip is one span whose ends are
    /// segment ends inside the triangle, proper edge crossings, or triangle
    /// corners on the segment.
    private func clip(_ u: Int32, _ v: Int32, to triangle: SIMD3<Int32>, sign: Int, axis: Int) -> (low: Int32, high: Int32)? {
        func inside(_ p: Int32) -> Bool {
            for k in 0..<3 where points.orient2d(triangle[k], triangle[(k + 1) % 3], p, dropping: axis) * sign < 0 { return false }
            return true
        }
        func between(_ p: Int32) -> Bool { points.lexicographic(u, p) * points.lexicographic(p, v) >= 0 }
        var found: [Int32] = []
        if inside(u) { found.append(u) }
        if inside(v) { found.append(v) }
        if found.count < 2 {
            for k in 0..<3 {
                let p = triangle[k], q = triangle[(k + 1) % 3]
                let o1 = points.orient2d(u, v, p, dropping: axis), o2 = points.orient2d(u, v, q, dropping: axis)
                let o3 = points.orient2d(p, q, u, dropping: axis), o4 = points.orient2d(p, q, v, dropping: axis)
                if o1 * o2 < 0 && o3 * o4 < 0 {
                    found.append(points.crossing(u, v, points.orient2dValue(p, q, u, dropping: axis),
                                                 points.orient2dValue(p, q, v, dropping: axis)))
                } else {
                    if o1 == 0 && between(p) { found.append(p) }
                    if o2 == 0 && between(q) { found.append(q) }
                }
            }
        }
        guard var low = found.first else { return nil }
        var high = low
        for point in found.dropFirst() {
            if points.lexicographic(point, low) < 0 { low = point }
            if points.lexicographic(point, high) > 0 { high = point }
        }
        return (low, high)
    }
}
