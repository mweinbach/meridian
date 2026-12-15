import Foundation

/// Parts sheets of surface that were joined to the same two vertices.
///
/// The mesher gives a cell one vertex for each sheet of surface in it. Where
/// a thin neck of solid, or a thin gap, runs through the face between two
/// cells, each cell can hold both of its sides in one sheet. Two separate
/// strips of surface then run along the one edge between the two vertices,
/// and four triangles meet there. The surface itself is sound: it only wants
/// a vertex more on each strip to tell them apart. Here each strip gets one,
/// placed where that strip really runs.
struct FormPinch {
    /// Directed edges with more than one triangle, and the triangles on them.
    private struct Edge { var a: UInt32, b: UInt32; var out: [Int], back: [Int] }

    /// Mend every doubled edge of `surface`. Returns the vertices it added, or nil when some place could not be told apart.
    static func mend(_ surface: inout FormSurface, field: FormField, cell: Float) -> Int? {
        let indices = surface.indices
        var sides = [SIMD2<UInt64>](repeating: .zero, count: indices.count)
        for t in stride(from: 0, to: indices.count, by: 3) {
            for k in 0..<3 { sides[t + k] = SIMD2(UInt64(indices[t + k]) << 32 | UInt64(indices[t + (k + 1) % 3]), UInt64(t / 3)) }
        }
        sides.sort { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        func triangles(_ key: UInt64) -> [Int] {
            var low = 0, high = sides.count
            while low < high {
                let mid = (low + high) / 2
                if sides[mid].x < key { low = mid + 1 } else { high = mid }
            }
            var found: [Int] = []
            while low < sides.count, sides[low].x == key { found.append(Int(sides[low].y)); low += 1 }
            return found
        }
        var edges: [Edge] = [], last = UInt64.max
        for i in 1..<max(1, sides.count) where sides[i].x == sides[i - 1].x && sides[i].x != last {
            last = sides[i].x
            let a = UInt32(last >> 32), b = UInt32(last & 0xFFFF_FFFF)
            guard a < b else { continue }
            edges.append(Edge(a: a, b: b, out: triangles(last), back: triangles(last << 32 | last >> 32)))
        }
        guard !edges.isEmpty else { return 0 }
        guard edges.allSatisfy({ $0.out.count == 2 && $0.back.count == 2 }) else { return nil }

        // The triangles round every vertex a doubled edge ends at.
        var fans: [UInt32: [Int]] = [:]
        for edge in edges { fans[edge.a] = []; fans[edge.b] = [] }
        for (corner, v) in indices.enumerated() where fans[v] != nil { fans[v]!.append(corner / 3) }
        // Doubled edges that share a vertex are settled together.
        var group = Array(edges.indices), at: [UInt32: Int] = [:]
        func root(_ i: Int) -> Int { var i = i; while group[i] != i { i = group[i] }; return i }
        for (i, edge) in edges.enumerated() {
            for v in [edge.a, edge.b] { if let other = at[v] { group[root(i)] = root(other) } else { at[v] = i } }
        }
        var crossed = [Bool](repeating: false, count: edges.count)
        for first in edges.indices where root(first) == first {
            let members = edges.indices.filter { root($0) == first }
            guard members.count <= 12 else { return nil }
            let ends = Set(members.flatMap { [edges[$0].a, edges[$0].b] }).sorted()
            // Of the two ways to pair the strips at each edge, the right one leaves a single ring of triangles round every vertex.
            let found = (0..<1 << members.count).first { choice in
                for (bit, member) in members.enumerated() { crossed[member] = choice >> bit & 1 == 1 }
                return ends.allSatisfy { v in
                    single(v, fans[v]!, indices) { other, t in
                        guard let e = members.first(where: { edges[$0].a == min(v, other) && edges[$0].b == max(v, other) }) else { return 0 }
                        if let i = edges[e].out.firstIndex(of: t) { return i + 1 }
                        return edges[e].back.firstIndex(of: t)! ^ (crossed[e] ? 1 : 0) + 1
                    }
                }
            }
            guard found != nil else { return nil }
        }

        // One new vertex on every strip, then each triangle touched is cut to take in the new points on its sides.
        var cuts: [Int: [(side: SIMD2<UInt32>, point: UInt32)]] = [:], order: [Int] = []
        let before = surface.positions.count
        func apex(_ t: Int, _ a: UInt32, _ b: UInt32) -> UInt32 { (0..<3).map { indices[t * 3 + $0] }.first { $0 != a && $0 != b }! }
        for (e, edge) in edges.enumerated() {
            for strip in 0..<2 {
                let t = edge.out[strip], u = edge.back[strip ^ (crossed[e] ? 1 : 0)]
                let middle = (surface.positions[Int(edge.a)] + surface.positions[Int(edge.b)]) * 0.5
                let toward = (surface.positions[Int(apex(t, edge.a, edge.b))] + surface.positions[Int(apex(u, edge.a, edge.b))]) * 0.5 - middle
                let p = place(field, from: middle, toward: toward, cell: cell)
                var normal = formGradient(field, p, cell * 0.02)
                if normal == .zero { normal = normalized(surface.normals[Int(edge.a)] + surface.normals[Int(edge.b)]) }
                let point = UInt32(surface.positions.count)
                surface.positions.append(p)
                surface.normals.append(normal)
                if !surface.sizes.isEmpty { surface.sizes.append(min(surface.sizes[Int(edge.a)], surface.sizes[Int(edge.b)])) }
                for side in [t, u] {
                    if cuts[side] == nil { order.append(side) }
                    cuts[side, default: []].append((SIMD2(edge.a, edge.b), point))
                }
            }
        }
        for t in order {
            let c = (0..<3).map { indices[t * 3 + $0] }
            // The new point on the side from corner k to the next, if there is one.
            let points = (0..<3).map { k in cuts[t]!.first { $0.side == SIMD2(min(c[k], c[(k + 1) % 3]), max(c[k], c[(k + 1) % 3])) }?.point }
            var made: [UInt32] = []
            if let p = points[0], let q = points[1], let r = points[2] {
                made = [c[0], p, r, p, c[1], q, r, q, c[2], p, q, r]
            } else {
                // Turned so the first side is cut and, when two are, the last one is not.
                let k = (0..<3).first { points[$0] != nil && (points[($0 + 2) % 3] == nil) }!
                let a = c[k], b = c[(k + 1) % 3], d = c[(k + 2) % 3], p = points[k]!
                if let q = points[(k + 1) % 3] { made = [p, b, q, a, p, q, a, q, d] } else { made = [a, p, d, p, b, d] }
            }
            for k in 0..<3 { surface.indices[t * 3 + k] = made[k] }
            surface.indices += made[3...]
            if !surface.parts.isEmpty { surface.parts += [Int32](repeating: surface.parts[t], count: made.count / 3 - 1) }
        }
        return surface.positions.count - before
    }

    /// Whether the triangles round a vertex make one ring. `strip` numbers the strip a triangle lies on at a doubled edge, 0 elsewhere.
    private static func single(_ v: UInt32, _ fan: [Int], _ indices: [UInt32], strip: (UInt32, Int) -> Int) -> Bool {
        var next: [SIMD2<Int>: (SIMD2<Int>, Int)] = [:]
        for t in fan {
            let k = (0..<3).first { indices[t * 3 + $0] == v }!
            let x = indices[t * 3 + (k + 1) % 3], y = indices[t * 3 + (k + 2) % 3]
            let from = SIMD2(Int(x), strip(x, t))
            guard next[from] == nil else { return false }
            next[from] = (SIMD2(Int(y), strip(y, t)), t)
        }
        guard let start = next.keys.min(by: { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }) else { return false }
        var here = start, steps = 0
        repeat {
            guard let step = next[here] else { return false }
            here = step.0
            steps += 1
        } while here != start && steps <= fan.count
        return steps == fan.count
    }

    /// Where the surface lies on the way from the middle of a doubled edge toward one of its strips.
    private static func place(_ field: FormField, from middle: V3, toward way: V3, cell: Float) -> V3 {
        let start = field.distance(middle)
        var low: Float = 0, high: Float = 0
        for i in 1...8 {
            let t = Float(i) / 8
            if (field.distance(middle + way * t) < 0) != (start < 0) { high = t; break }
            low = t
        }
        guard high > 0 else {
            // No crossing on the way. A little toward the strip is enough to part it from the other, and from there the nearest surface is its own.
            var p = middle + way * 0.2
            for _ in 0..<4 { p -= formGradient(field, p, cell * 0.02) * field.distance(p) }
            return length(p - middle) <= cell ? p : middle + way * 0.2
        }
        for _ in 0..<12 {
            let t = (low + high) * 0.5
            if (field.distance(middle + way * t) < 0) != (start < 0) { high = t } else { low = t }
        }
        return middle + way * ((low + high) * 0.5)
    }
}
