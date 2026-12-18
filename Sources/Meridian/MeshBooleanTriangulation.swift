import Foundation

/// Constrained triangulation of one cut triangle. Every decision that
/// affects validity is an exact orientation test in the triangle's
/// projection; the Delaunay flips, which only improve shape, use doubles in
/// the triangle's own plane.
struct MeshBooleanTriangulation {
    private let points: MeshBooleanPoints
    private let axis: Int, sign: Int
    /// Global point of each local vertex. The first three are the corners.
    private(set) var ids: [Int32]
    /// 0...2 a corner, 3...5 on the edge leaving that corner, 6 interior.
    private(set) var tags: [UInt8] = [0, 1, 2]
    /// Three counterclockwise local vertices per triangle.
    private(set) var triangles: [Int32] = [0, 1, 2]
    /// Triangle across the edge leaving each corner, or -1 on the outline.
    private(set) var neighbors: [Int32] = [-1, -1, -1]
    /// Edges on the intersection, which no flip may remove.
    private(set) var fixed = [false, false, false]
    /// Source edge (0...2) under each outline edge, or -1 inside.
    private(set) var outline: [Int8] = [0, 1, 2]
    private var incident: [Int32] = [0, 0, 0]
    private(set) var plane: [SIMD2<Double>] = []
    private let origin: SIMD3<Double>, tangent: SIMD3<Double>, bitangent: SIMD3<Double>
    private var last = 0
    /// Approximate location where a constraint failed, if any.
    private(set) var failurePoint: V3?

    init?(_ points: MeshBooleanPoints, corners: SIMD3<Int32>) {
        guard let (axis, sign) = points.projection(corners.x, corners.y, corners.z) else { return nil }
        self.points = points
        self.axis = axis
        self.sign = sign
        ids = [corners.x, corners.y, corners.z]
        let p = points.approximate[Int(corners.x)], u = points.approximate[Int(corners.y)] - p
        let v = points.approximate[Int(corners.z)] - p
        let n = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
        origin = p
        tangent = u / (u * u).sum().squareRoot()
        let w = SIMD3(n.y * tangent.z - n.z * tangent.y, n.z * tangent.x - n.x * tangent.z, n.x * tangent.y - n.y * tangent.x)
        bitangent = w / (w * w).sum().squareRoot()
        for id in ids { plane.append(planar(id)) }
    }

    private func planar(_ id: Int32) -> SIMD2<Double> {
        let d = points.approximate[Int(id)] - origin
        return SIMD2((d * tangent).sum(), (d * bitangent).sum())
    }

    @inline(__always) private func orient(_ a: Int32, _ b: Int32, _ c: Int32) -> Int {
        sign * points.orient2d(ids[Int(a)], ids[Int(b)], ids[Int(c)], dropping: axis)
    }

    @inline(__always) private func vertex(_ t: Int, _ i: Int) -> Int32 { triangles[3 * t + i % 3] }

    private func index(of vertex: Int32, in t: Int) -> Int {
        triangles[3 * t] == vertex ? 0 : triangles[3 * t + 1] == vertex ? 1 : 2
    }

    /// The edge of `t` that borders `other`.
    private func edge(of t: Int, toward other: Int) -> Int {
        neighbors[3 * t] == Int32(other) ? 0 : neighbors[3 * t + 1] == Int32(other) ? 1 : 2
    }

    private mutating func set(_ t: Int, _ a: Int32, _ b: Int32, _ c: Int32) {
        (triangles[3 * t], triangles[3 * t + 1], triangles[3 * t + 2]) = (a, b, c)
        (incident[Int(a)], incident[Int(b)], incident[Int(c)]) = (Int32(t), Int32(t), Int32(t))
    }

    private typealias Border = (neighbor: Int32, fixed: Bool, outline: Int8)

    private func border(_ t: Int, _ i: Int) -> Border { (neighbors[3 * t + i], fixed[3 * t + i], outline[3 * t + i]) }

    /// Attach a border to edge `i` of `t`, repointing the neighbor that used to see `old`.
    private mutating func attach(_ t: Int, _ i: Int, _ border: Border, replacing old: Int) {
        neighbors[3 * t + i] = border.neighbor
        fixed[3 * t + i] = border.fixed
        outline[3 * t + i] = border.outline
        if border.neighbor >= 0, old != t {
            let n = Int(border.neighbor)
            neighbors[3 * n + edge(of: n, toward: old)] = Int32(t)
        }
    }

    private mutating func join(_ t: Int, _ i: Int, _ other: Int, _ j: Int) {
        (neighbors[3 * t + i], fixed[3 * t + i], outline[3 * t + i]) = (Int32(other), false, -1)
        (neighbors[3 * other + j], fixed[3 * other + j], outline[3 * other + j]) = (Int32(t), false, -1)
    }

    private mutating func grow() -> Int {
        triangles.append(contentsOf: [0, 0, 0])
        neighbors.append(contentsOf: [-1, -1, -1])
        fixed.append(contentsOf: [false, false, false])
        outline.append(contentsOf: [-1, -1, -1])
        return triangles.count / 3 - 1
    }

    // MARK: Points

    /// Insert a point known to lie in the closed source triangle.
    mutating func insert(_ id: Int32, keepDelaunay: Bool = false) throws {
        let p = Int32(ids.count)
        ids.append(id)
        plane.append(planar(id))
        incident.append(0)
        tags.append(6)
        var t = last, zero = [false, false, false], steps = 0, located = false
        // Walk toward the point. Without the Delaunay property a walk can
        // cycle, so fall back to a scan after a bounded number of steps.
        walk: while steps <= triangles.count {
            steps += 1
            for i in 0..<3 {
                let o = orient(vertex(t, i), vertex(t, i + 1), p)
                if o < 0 {
                    guard neighbors[3 * t + i] >= 0 else { throw ModelingError("Boolean intersection point lies outside its triangle") }
                    t = Int(neighbors[3 * t + i])
                    continue walk
                }
                zero[i] = o == 0
            }
            located = true
            break
        }
        if !located {
            scan: for candidate in 0..<triangles.count / 3 {
                for i in 0..<3 {
                    let o = orient(vertex(candidate, i), vertex(candidate, i + 1), p)
                    if o < 0 { continue scan }
                    zero[i] = o == 0
                }
                t = candidate
                located = true
                break
            }
        }
        let zeros = zero.filter { $0 }.count
        guard located, zeros < 2 else { throw ModelingError("Boolean intersection points coincide") }
        if zeros == 0 {
            let a = vertex(t, 0), b = vertex(t, 1), c = vertex(t, 2)
            split(t, at: p)
            if keepDelaunay { relax(stack: [(a, b), (b, c), (c, a)]) }
        } else {
            let ei = zero[0] ? 0 : zero[1] ? 1 : 2
            let a = vertex(t, ei), b = vertex(t, ei + 1), c = vertex(t, ei + 2)
            let nb = Int(neighbors[3 * t + ei])
            let dVert: Int32? = nb >= 0 ? vertex(nb, index(of: b, in: nb) + 2) : nil
            split(t, edge: ei, at: p)
            if keepDelaunay {
                var seed = [(b, c), (c, a)]
                if let dVert { seed.append(contentsOf: [(a, dVert), (dVert, b)]) }
                relax(stack: seed)
            }
        }
    }

    private mutating func split(_ t: Int, at p: Int32) {
        let a = vertex(t, 0), b = vertex(t, 1), c = vertex(t, 2)
        let second = border(t, 1), third = border(t, 2)
        let t1 = grow(), t2 = grow()
        set(t, a, b, p)
        set(t1, b, c, p)
        set(t2, c, a, p)
        attach(t1, 0, second, replacing: t)
        attach(t2, 0, third, replacing: t)
        join(t, 1, t1, 2)
        join(t1, 1, t2, 2)
        join(t2, 1, t, 2)
        last = t
    }

    private mutating func split(_ t: Int, edge i: Int, at p: Int32) {
        let a = vertex(t, i), b = vertex(t, i + 1), c = vertex(t, i + 2)
        let shared = border(t, i), right = border(t, (i + 1) % 3), left = border(t, (i + 2) % 3)
        if shared.outline >= 0 { tags[Int(p)] = UInt8(3 + shared.outline) }
        let t1 = grow()
        // t becomes (a, p, c) and t1 (p, b, c).
        set(t, a, p, c)
        set(t1, p, b, c)
        attach(t, 2, left, replacing: t)
        attach(t1, 1, right, replacing: t)
        join(t, 1, t1, 2)
        (fixed[3 * t], outline[3 * t]) = (shared.fixed, shared.outline)
        (fixed[3 * t1], outline[3 * t1]) = (shared.fixed, shared.outline)
        neighbors[3 * t] = -1
        neighbors[3 * t1] = -1
        if shared.neighbor >= 0 {
            // The neighbor (b, a, d) becomes (b, p, d) and (p, a, d).
            let n = Int(shared.neighbor), j = index(of: b, in: n), d = vertex(n, j + 2)
            let far = border(n, (j + 1) % 3), near = border(n, (j + 2) % 3)
            let n1 = grow()
            set(n, b, p, d)
            set(n1, p, a, d)
            attach(n, 2, near, replacing: n)
            attach(n1, 1, far, replacing: n)
            join(n, 1, n1, 2)
            (neighbors[3 * n], fixed[3 * n], outline[3 * n]) = (Int32(t1), shared.fixed, -1)
            (neighbors[3 * n1], fixed[3 * n1], outline[3 * n1]) = (Int32(t), shared.fixed, -1)
            neighbors[3 * t] = Int32(n1)
            neighbors[3 * t1] = Int32(n)
        }
        last = t
    }

    // MARK: Constraints

    /// Visit the triangles around a vertex with its index in each, both ways
    /// from the remembered one so vertices on the outline are covered.
    private func around(_ v: Int32, _ body: (Int, Int) -> Bool) {
        let start = Int(incident[Int(v)])
        var t = start
        repeat {
            let k = index(of: v, in: t)
            if body(t, k) { return }
            t = Int(neighbors[3 * t + (k + 2) % 3])
        } while t >= 0 && t != start
        guard t < 0 else { return }
        t = Int(neighbors[3 * start + index(of: v, in: start)])
        while t >= 0 {
            let k = index(of: v, in: t)
            if body(t, k) { return }
            t = Int(neighbors[3 * t + k])
        }
    }

    private func find(_ u: Int32, _ v: Int32) -> (t: Int, i: Int)? {
        var result: (Int, Int)?
        around(u) { t, k in
            if vertex(t, k + 1) == v { result = (t, k) }
            return result != nil
        }
        return result
    }

    private mutating func fix(_ u: Int32, _ v: Int32) throws {
        var found = false
        for (a, b) in [(u, v), (v, u)] {
            guard let (t, i) = find(a, b) else { continue }
            fixed[3 * t + i] = true
            found = true
        }
        guard found else { throw ModelingError("Boolean constraint was not recovered") }
    }

    /// Force the segment between two local vertices into the
    /// triangulation by flipping the edges it crosses. A vertex on the
    /// segment splits it; a fixed edge across it means the other operand
    /// intersects itself.
    mutating func constrain(_ start: Int32, _ end: Int32) throws {
        var u = start
        while u != end {
            var next: Int32 = -1, entry: (t: Int, k: Int)?
            around(u) { t, k in
                let a = vertex(t, k + 1), b = vertex(t, k + 2)
                if a == end || b == end { next = end; return true }
                let oa = orient(u, end, a), ob = orient(u, end, b)
                // A collinear neighbor on the far side of u lies behind the segment.
                if oa == 0 && points.lexicographic(ids[Int(a)], ids[Int(u)]) == points.lexicographic(ids[Int(end)], ids[Int(u)]) { next = a; return true }
                if ob == 0 && points.lexicographic(ids[Int(b)], ids[Int(u)]) == points.lexicographic(ids[Int(end)], ids[Int(u)]) { next = b; return true }
                if oa < 0 && ob > 0 { entry = (t, k); return true }
                return false
            }
            if next < 0 {
                guard let entry else { throw ModelingError("Boolean constraint leaves its triangle") }
                // Cross triangle after triangle until the far end or a vertex on the segment.
                var crossed: [(Int32, Int32)] = []
                var t = entry.t, i = (entry.k + 1) % 3
                next = end
                while true {
                    guard !fixed[3 * t + i], neighbors[3 * t + i] >= 0 else {
                        failurePoint = V3(points.approximate[Int(ids[Int(u)])])
                        throw ModelingError("Boolean operand intersects itself where the two surfaces meet. Repair it first.")
                    }
                    let right = vertex(t, i), left = vertex(t, i + 1)
                    crossed.append((right, left))
                    let n = Int(neighbors[3 * t + i]), j = index(of: left, in: n), apex = vertex(n, j + 2)
                    if apex == end { break }
                    let o = orient(u, end, apex)
                    if o == 0 { next = apex; break }
                    (t, i) = (n, o > 0 ? (j + 1) % 3 : (j + 2) % 3)
                }
                try recover(u, next, crossed)
            }
            try fix(u, next)
            u = next
        }
    }

    /// Flip crossed edges until none remains. An edge whose two triangles
    /// form a concave quadrilateral waits until its neighbors have flipped.
    private mutating func recover(_ u: Int32, _ v: Int32, _ crossed: [(Int32, Int32)]) throws {
        var queue = crossed, head = 0
        var budget = 64 * crossed.count * crossed.count + 256
        while head < queue.count {
            budget -= 1
            guard budget > 0 else { throw ModelingError("Boolean constraint was not recovered") }
            let (p, q) = queue[head]
            head += 1
            guard let (t, i) = find(p, q), neighbors[3 * t + i] >= 0 else { continue }
            let n = Int(neighbors[3 * t + i]), r = vertex(t, i + 2), s = vertex(n, index(of: q, in: n) + 2)
            guard orient(r, s, p) * orient(r, s, q) < 0 else {
                queue.append((p, q))
                continue
            }
            flip(t, i)
            if r == u || r == v || s == u || s == v { continue }
            if orient(u, v, r) * orient(u, v, s) < 0 { queue.append((r, s)) }
        }
    }

    /// Replace the edge leaving corner `i` of `t` by the other diagonal of
    /// the quadrilateral it shares with its neighbor.
    private mutating func flip(_ t: Int, _ i: Int) {
        let n = Int(neighbors[3 * t + i]), p = vertex(t, i), q = vertex(t, i + 1), r = vertex(t, i + 2)
        let j = index(of: q, in: n), s = vertex(n, j + 2)
        let qr = border(t, (i + 1) % 3), rp = border(t, (i + 2) % 3)
        let ps = border(n, (j + 1) % 3), sq = border(n, (j + 2) % 3)
        // (p, q, r) and (q, p, s) become (p, s, r) and (s, q, r).
        set(t, p, s, r)
        set(n, s, q, r)
        attach(t, 0, ps, replacing: n)
        attach(t, 2, rp, replacing: t)
        attach(n, 0, sq, replacing: n)
        attach(n, 1, qr, replacing: t)
        join(t, 1, n, 2)
    }

    // MARK: Shape

    /// Lawson flips toward the Delaunay triangulation of the free edges, so
    /// cut faces are not left as fans of slivers. The in-circle test is
    /// approximate with a margin, and the pass is bounded.
    mutating func relax() {
        var stack: [(Int32, Int32)] = []
        for t in 0..<triangles.count / 3 {
            for i in 0..<3 where neighbors[3 * t + i] > Int32(t) && !fixed[3 * t + i] { stack.append((vertex(t, i), vertex(t, i + 1))) }
        }
        relax(stack: stack, budget: 16 * stack.count + 64)
    }

    private mutating func relax(stack initial: [(Int32, Int32)], budget limit: Int = 256) {
        var stack = initial, budget = limit
        while let (p, q) = stack.popLast(), budget > 0 {
            budget -= 1
            guard let (t, i) = find(p, q), neighbors[3 * t + i] >= 0, !fixed[3 * t + i] else { continue }
            let n = Int(neighbors[3 * t + i]), r = vertex(t, i + 2), s = vertex(n, index(of: q, in: n) + 2)
            let a = plane[Int(p)] - plane[Int(s)], b = plane[Int(q)] - plane[Int(s)], c = plane[Int(r)] - plane[Int(s)]
            let la = (a * a).sum(), lb = (b * b).sum(), lc = (c * c).sum()
            let inCircle = la * (b.x * c.y - b.y * c.x) - lb * (a.x * c.y - a.y * c.x) + lc * (a.x * b.y - a.y * b.x)
            let scale = max(la, lb, lc)
            // Keep a margin above Float32 input rounding (~1e-7) so near-cocircular quads do not flip across scales.
            guard inCircle > 1e-5 * scale * scale, orient(r, s, p) * orient(r, s, q) < 0 else { continue }
            flip(t, i)
            for edge in [(p, s), (s, q), (q, r), (r, p)] { stack.append(edge) }
        }
    }
}
