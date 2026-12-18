import Foundation

/// Faces over a planar area with holes: ear-clipped triangles (holes are
/// joined to the outline by bridges first), improved by Delaunay edge flips,
/// and optionally merged into convex n-gons (Hertel-Mehlhorn).
enum PlanarTriangulation {
    @inline(__always) static func cross(_ a: D2, _ b: D2, _ c: D2) -> Double {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    }

    /// Triangles as index triples into `points`, the outer loop's points followed by each hole's.
    static func triangles(_ area: PlanarArea) throws -> (points: [D2], triangles: [Int]) {
        var points = area.outer.points
        var chain = Array(points.indices)
        // Holes in order of their rightmost point, furthest right first.
        var holes: [(start: Int, count: Int, right: Int)] = []
        for hole in area.holes where hole.points.count >= 3 {
            let start = points.count
            points += hole.points
            let right = (start..<points.count).max { points[$0].x < points[$1].x || (points[$0].x == points[$1].x && points[$0].y > points[$1].y) }!
            holes.append((start, hole.points.count, right))
        }
        holes.sort { points[$0.right].x > points[$1.right].x || (points[$0.right].x == points[$1.right].x && $0.start < $1.start) }
        for hole in holes {
            let m = points[hole.right]
            let bridge = try bridgeTarget(m, hole.right, chain, points)
            let rotated = (0..<hole.count).map { hole.start + (hole.right - hole.start + $0) % hole.count }
            chain.replaceSubrange(bridge...bridge, with: [chain[bridge]] + rotated + [hole.right, chain[bridge]])
        }
        return (points, try clip(chain, points))
    }

    /// The position in `chain` that the hole point at `m` joins: the nearest
    /// chain point it can see along the ray to +x, or a reflex point inside that view.
    private static func bridgeTarget(_ m: D2, _ mIndex: Int, _ chain: [Int], _ points: [D2]) throws -> Int {
        let n = chain.count
        var bestX = Double.infinity, candidate = -1
        for k in 0..<n {
            let a = points[chain[k]], b = points[chain[(k + 1) % n]]
            guard (a.y <= m.y && b.y >= m.y) || (b.y <= m.y && a.y >= m.y), a.y != b.y else {
                if a.y == m.y, a.x >= m.x, a.x < bestX { bestX = a.x; candidate = k }
                continue
            }
            let x = a.x + (m.y - a.y) * (b.x - a.x) / (b.y - a.y)
            guard x >= m.x, x < bestX else { continue }
            bestX = x
            candidate = a.x > b.x ? k : (k + 1) % n
            if x == a.x { candidate = k } else if x == b.x { candidate = (k + 1) % n }
        }
        guard candidate >= 0 else { throw ModelingError("A hole does not sit inside its outline") }
        let p = points[chain[candidate]], hit = D2(bestX, m.y)
        // A reflex point inside the triangle m, hit, p blocks the view; take the one at the smallest angle.
        var best = candidate, bestAngle = Double.infinity, bestDistance = Double.infinity
        if p != hit {
            for k in 0..<n where k != candidate {
                let q = points[chain[k]]
                guard q.x >= m.x, q != m else { continue }
                let s1 = cross(m, hit, q), s2 = cross(hit, p, q), s3 = cross(p, m, q)
                let inside = (s1 >= 0 && s2 >= 0 && s3 >= 0) || (s1 <= 0 && s2 <= 0 && s3 <= 0)
                guard inside else { continue }
                let angle = abs(atan2(q.y - m.y, q.x - m.x)), distance = length2(q - m)
                if angle < bestAngle || (angle == bestAngle && distance < bestDistance) {
                    bestAngle = angle
                    bestDistance = distance
                    best = k
                }
            }
        }
        // Several chain positions may share the point; use one whose corner m looks into.
        let target = chain[best]
        for k in 0..<n where chain[k] == target {
            let prev = points[chain[(k + n - 1) % n]], here = points[target], next = points[chain[(k + 1) % n]]
            let convex = cross(prev, here, next) >= 0
            let inside = convex ? cross(here, next, m) >= 0 && cross(prev, here, m) >= 0
                                : cross(here, next, m) >= 0 || cross(prev, here, m) >= 0
            if inside { return k }
        }
        return best
    }

    /// Ear clipping of a weakly simple chain wound anticlockwise.
    private static func clip(_ chain: [Int], _ points: [D2]) throws -> [Int] {
        var prev = chain.indices.map { ($0 + chain.count - 1) % chain.count }
        var next = chain.indices.map { ($0 + 1) % chain.count }
        var remaining = chain.count, current = 0, stalled = 0, result: [Int] = []
        result.reserveCapacity(3 * chain.count)
        var alive = [Bool](repeating: true, count: chain.count)
        func isEar(_ v: Int) -> Bool {
            let u = prev[v], w = next[v]
            let a = points[chain[u]], b = points[chain[v]], c = points[chain[w]]
            guard cross(a, b, c) > 0 else { return false }
            var k = next[w]
            while k != u {
                let id = chain[k], p = points[id]
                if id != chain[u] && id != chain[v] && id != chain[w] && p != a && p != b && p != c,
                   cross(a, b, p) >= 0, cross(b, c, p) >= 0, cross(c, a, p) >= 0 {
                    return false
                }
                k = next[k]
            }
            return true
        }
        func cut(_ v: Int) {
            let u = prev[v], w = next[v]
            if chain[u] != chain[v] && chain[v] != chain[w] && chain[u] != chain[w] {
                result += [chain[u], chain[v], chain[w]]
            }
            next[u] = w
            prev[w] = u
            alive[v] = false
            remaining -= 1
        }
        while remaining > 3 {
            if isEar(current) {
                let after = next[current]
                cut(current)
                current = after
                stalled = 0
                continue
            }
            current = next[current]
            stalled += 1
            if stalled > remaining {
                // Rounding has left no clean ear: take the most convex corner, or drop a flat one.
                var best = -1, bestTurn = -Double.infinity, k = current
                for _ in 0..<remaining {
                    let turn = cross(points[chain[prev[k]]], points[chain[k]], points[chain[next[k]]])
                    if turn > bestTurn { bestTurn = turn; best = k }
                    k = next[k]
                }
                guard best >= 0, bestTurn >= -1e-18 else { throw ModelingError("The outline crosses itself and cannot be filled") }
                current = next[best]
                cut(best)
                stalled = 0
            }
        }
        if remaining == 3 {
            let u = prev[current], w = next[current]
            if chain[u] != chain[current] && chain[current] != chain[w] && chain[u] != chain[w],
               cross(points[chain[u]], points[chain[current]], points[chain[w]]) > 0 {
                result += [chain[u], chain[current], chain[w]]
            }
        }
        return result
    }

    /// Flip shared edges that fail the empty-circle test, keeping `fixed` edges.
    static func improve(_ triangles: inout [Int], _ points: [D2], fixed: Set<SIMD2<Int>>) {
        func key(_ a: Int, _ b: Int) -> SIMD2<Int> { SIMD2(min(a, b), max(a, b)) }
        var owner: [SIMD2<Int>: Int] = [:]   // directed edge a->b to its triangle
        func register(_ t: Int) {
            for k in 0..<3 { owner[SIMD2(triangles[3 * t + k], triangles[3 * t + (k + 1) % 3])] = t }
        }
        for t in 0..<(triangles.count / 3) { register(t) }
        var queue: [SIMD2<Int>] = []
        for t in 0..<(triangles.count / 3) {
            for k in 0..<3 {
                let a = triangles[3 * t + k], b = triangles[3 * t + (k + 1) % 3]
                if a < b, !fixed.contains(key(a, b)) { queue.append(SIMD2(a, b)) }
            }
        }
        var read = 0, budget = triangles.count * 20
        while read < queue.count && budget > 0 {
            budget -= 1
            let e = queue[read]
            read += 1
            let a = e.x, b = e.y
            guard let t1 = owner[SIMD2(a, b)], let t2 = owner[SIMD2(b, a)], t1 != t2 else { continue }
            let c = (0..<3).map { triangles[3 * t1 + $0] }.first { $0 != a && $0 != b }!
            let d = (0..<3).map { triangles[3 * t2 + $0] }.first { $0 != a && $0 != b }!
            let pa = points[a], pb = points[b], pc = points[c], pd = points[d]
            // a, b, c is anticlockwise; d lies across a-b.
            guard cross(pc, pd, pb) > 0, cross(pd, pc, pa) > 0 else { continue }
            let ax = pa.x - pd.x, ay = pa.y - pd.y, bx = pb.x - pd.x, by = pb.y - pd.y, cx = pc.x - pd.x, cy = pc.y - pd.y
            let det = (ax * ax + ay * ay) * (bx * cy - cx * by) - (bx * bx + by * by) * (ax * cy - cx * ay)
                + (cx * cx + cy * cy) * (ax * by - bx * ay)
            let scale = max(ax * ax + ay * ay, bx * bx + by * by, cx * cx + cy * cy)
            guard det > 1e-12 * scale * scale else { continue }
            for k in 0..<3 {
                owner[SIMD2(triangles[3 * t1 + k], triangles[3 * t1 + (k + 1) % 3])] = nil
                owner[SIMD2(triangles[3 * t2 + k], triangles[3 * t2 + (k + 1) % 3])] = nil
            }
            triangles.replaceSubrange((3 * t1)..<(3 * t1 + 3), with: [c, a, d])
            triangles.replaceSubrange((3 * t2)..<(3 * t2 + 3), with: [d, b, c])
            register(t1)
            register(t2)
            for (u, v) in [(a, c), (c, b), (b, d), (d, a)] where !fixed.contains(key(u, v)) {
                queue.append(SIMD2(min(u, v), max(u, v)))
            }
        }
    }

    /// Merge triangles across shared edges while the result stays convex and visits each point once.
    static func convexPieces(_ triangles: [Int], _ points: [D2]) -> [[Int]] {
        var pieces: [[Int]?] = stride(from: 0, to: triangles.count, by: 3).map { Array(triangles[$0..<($0 + 3)]) }
        var owner: [SIMD2<Int>: Int] = [:]
        for (p, piece) in pieces.enumerated() {
            for k in 0..<3 { owner[SIMD2(piece![k], piece![(k + 1) % 3])] = p }
        }
        let order = stride(from: 0, to: triangles.count, by: 3).flatMap { t in (0..<3).map { SIMD2(triangles[t + $0], triangles[t + ($0 + 1) % 3]) } }
        for e in order where e.x < e.y {
            guard let p = owner[e], let q = owner[SIMD2(e.y, e.x)], p != q, let first = pieces[p], let second = pieces[q] else { continue }
            let a = e.x, b = e.y
            let i = first.firstIndex(of: a)!, j = second.firstIndex(of: b)!
            // first runs ... a, b ...; second runs ... b, a ...
            let fromB = (0..<first.count).map { first[(i + 1 + $0) % first.count] }    // b ... a
            let fromA = (0..<second.count).map { second[(j + 1 + $0) % second.count] } // a ... b
            let merged = fromB + fromA.dropFirst().dropLast()
            guard Set(merged).count == merged.count else { continue }
            let m = merged.count
            let convex = (0..<m).allSatisfy { k in
                cross(points[merged[(k + m - 1) % m]], points[merged[k]], points[merged[(k + 1) % m]]) >= -1e-14 * max(1, length2(points[merged[k]]))
            }
            guard convex else { continue }
            pieces[q] = nil
            pieces[p] = merged
            for k in 0..<m { owner[SIMD2(merged[k], merged[(k + 1) % m])] = p }
            owner[SIMD2(a, b)] = nil
            owner[SIMD2(b, a)] = nil
        }
        return pieces.compactMap { $0 }
    }
}
