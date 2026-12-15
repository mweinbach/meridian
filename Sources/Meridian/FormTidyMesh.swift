import Foundation

/// A meshed surface open to the two local edits `FormTidy` makes: folding an
/// edge to one of its ends, and turning the edge between two triangles. Each
/// point keeps the list of triangles round it, so an edit looks only at its
/// neighbourhood however large the surface is.
struct FormTidyMesh {
    private(set) var positions: [V3]
    private(set) var normals: [V3]
    private(set) var indices: [UInt32]
    private(set) var alive: [Bool]
    private var gone: [Bool]
    /// The triangles round each point when the edits began.
    private let start: [UInt32]
    private let list: [UInt32]
    /// Lists that edits have changed since.
    private var extra: [UInt32: [UInt32]] = [:]

    init(_ surface: FormSurface) {
        positions = surface.positions
        normals = surface.normals
        indices = surface.indices
        alive = [Bool](repeating: true, count: surface.indices.count / 3)
        gone = [Bool](repeating: false, count: surface.positions.count)
        var start = [UInt32](repeating: 0, count: positions.count + 1)
        for i in indices { start[Int(i) + 1] += 1 }
        for v in 0..<positions.count { start[v + 1] += start[v] }
        var next = start, list = [UInt32](repeating: 0, count: indices.count)
        for (corner, v) in indices.enumerated() {
            list[Int(next[Int(v)])] = UInt32(corner / 3)
            next[Int(v)] += 1
        }
        self.start = start
        self.list = list
    }

    @inline(__always) func corners(_ t: UInt32) -> [UInt32] {
        let i = Int(t) * 3
        return [indices[i], indices[i + 1], indices[i + 2]]
    }

    @inline(__always) func quality(_ t: UInt32) -> Float {
        let i = Int(t) * 3
        return FormTidy.quality(positions[Int(indices[i])], positions[Int(indices[i + 1])], positions[Int(indices[i + 2])])
    }

    /// Twice the area, pointing out of the solid.
    @inline(__always) private func face(_ a: UInt32, _ b: UInt32, _ c: UInt32) -> V3 {
        cross(positions[Int(b)] - positions[Int(a)], positions[Int(c)] - positions[Int(a)])
    }

    /// The live triangles round a point, each once. A list an edit added to
    /// can hold a triangle twice: one that left the point and came back.
    func fan(_ v: UInt32) -> [UInt32] {
        let raw = extra[v] ?? Array(list[Int(start[Int(v)])..<Int(start[Int(v) + 1])])
        var result: [UInt32] = []
        for t in raw where alive[Int(t)] && !result.contains(t) && corners(t).contains(v) { result.append(t) }
        return result
    }

    /// The points joined to a point by an edge.
    func neighbours(_ v: UInt32) -> [UInt32] {
        var result: [UInt32] = []
        for t in fan(v) { for c in corners(t) where c != v && !result.contains(c) { result.append(c) } }
        return result
    }

    /// The other live triangle on the edge `a`–`b` of `t`.
    func across(_ t: UInt32, _ a: UInt32, _ b: UInt32) -> UInt32? {
        let found = fan(a).filter { $0 != t && corners($0).contains(b) }
        return found.count == 1 ? found[0] : nil
    }

    enum Kind: Equatable {
        case smooth
        /// On a crease running the given way.
        case crease(V3)
        case corner
    }

    /// Whether a point lies on smooth surface, a crease or a corner, from
    /// the directions of the well-shaped faces round it.
    func kind(_ v: UInt32) -> Kind {
        var groups: [V3] = []
        for t in fan(v) where quality(t) >= FormTidy.trusted {
            let c = corners(t), n = normalized(face(c[0], c[1], c[2]))
            if let near = groups.indices.max(by: { dot(groups[$0], n) < dot(groups[$1], n) }), dot(groups[near], n) >= FormTidy.crease { continue }
            groups.append(n)
        }
        switch groups.count {
        case 1: return .smooth
        case 2:
            let way = cross(groups[0], groups[1])
            return length(way) > 1e-6 ? .crease(normalized(way)) : .corner
        default: return .corner
        }
    }

    /// The edge `a`–`b` and the two triangles on it, if it has exactly two.
    private func wings(_ a: UInt32, _ b: UInt32) -> (shared: [UInt32], apexes: [UInt32])? {
        let shared = fan(a).filter { corners($0).contains(b) }
        guard shared.count == 2 else { return nil }
        let apexes = shared.map { t in corners(t).first { $0 != a && $0 != b }! }
        return apexes[0] != apexes[1] ? (shared, apexes) : nil
    }

    /// Whether a changed face is still turned the way it was.
    private func faces(_ old: V3, oldQuality: Float, new: V3, corners c: [UInt32]) -> Bool {
        let size = length(new)
        guard size > 0 else { return false }
        if oldQuality >= FormTidy.trusted, length(old) > 0 { return dot(new, old) >= FormTidy.crease * size * length(old) }
        // A needle's own direction means nothing: ask the field's normals at its corners instead.
        let facing = normals[Int(c[0])] + normals[Int(c[1])] + normals[Int(c[2])]
        return length(facing) > 0 && dot(new / size, normalized(facing)) >= 0.3
    }

    /// The worst triangle left if `from` were folded onto `to`, or nil when the fold is unsound.
    func foldScore(_ from: UInt32, onto to: UInt32, cell: Float) -> Float? {
        guard from != to, !gone[Int(from)], length(positions[Int(to)] - positions[Int(from)]) <= 0.6 * cell,
              let (shared, apexes) = wings(from, to) else { return nil }
        // The link condition: the two ends share no neighbour but the two apexes, and do not both
        // make a triangle with the apexes, which would fold a tetrahedron flat.
        let near = neighbours(from), far = neighbours(to)
        guard near.filter(far.contains).sorted() == apexes.sorted() else { return nil }
        func closes(_ v: UInt32) -> Bool { fan(v).contains { corners($0).contains(apexes[0]) && corners($0).contains(apexes[1]) } }
        if closes(from) && closes(to) { return nil }
        // The point folded away was on the surface, so the surface must still pass close by it. On a
        // crease or corner that is what keeps the feature: a corner cut off would leave its point behind.
        // The score prefers the fold that moves the surface least, so a corner keeps its own point.
        let reach = FormTidy.reach * cell, place = positions[Int(from)]
        var before: Float = 1, after: Float = 1, nearest = Float.infinity
        for t in fan(from) {
            let q = quality(t)
            before = min(before, q)
            if shared.contains(t) { continue }
            let old = corners(t), new = old.map { $0 == from ? to : $0 }
            let turned = face(new[0], new[1], new[2])
            guard faces(face(old[0], old[1], old[2]), oldQuality: q, new: turned, corners: new) else { return nil }
            after = min(after, FormTidy.quality(positions[Int(new[0])], positions[Int(new[1])], positions[Int(new[2])]))
            nearest = min(nearest, FormTidyMesh.distance(place, positions[Int(new[0])], positions[Int(new[1])], positions[Int(new[2])]))
        }
        return after > before && nearest <= reach ? after - nearest / cell * 4 : nil
    }

    /// Distance from a point to a triangle.
    static func distance(_ p: V3, _ a: V3, _ b: V3, _ c: V3) -> Float {
        let n = cross(b - a, c - a), area = length(n)
        if area > 0 {
            let unit = n / area, q = p - unit * dot(p - a, unit)
            // Inside when the point lies on the inner side of all three edges.
            if dot(cross(b - a, q - a), n) >= 0, dot(cross(c - b, q - b), n) >= 0, dot(cross(a - c, q - c), n) >= 0 {
                return Swift.abs(dot(p - a, unit))
            }
        }
        func segment(_ u: V3, _ v: V3) -> Float {
            let d = v - u, t = dot(d, d) > 0 ? max(0, min(1, dot(p - u, d) / dot(d, d))) : 0
            return length(p - (u + d * t))
        }
        return min(segment(a, b), segment(b, c), segment(c, a))
    }

    /// Fold `from` onto `to`: the two triangles on their edge go, and the
    /// rest round `from` take `to` in its place. Returns the triangles changed.
    mutating func fold(_ from: UInt32, onto to: UInt32) -> [UInt32] {
        let round = fan(from)
        var changed: [UInt32] = []
        for t in round {
            let c = corners(t)
            if c.contains(to) { alive[Int(t)] = false; continue }
            for k in 0..<3 where indices[Int(t) * 3 + k] == from { indices[Int(t) * 3 + k] = to }
            changed.append(t)
        }
        extra[to] = fan(to) + changed
        gone[Int(from)] = true
        return changed
    }

    /// The edge two triangles share, as it runs in the first, and the apex of each.
    private func pair(_ t: UInt32, _ other: UInt32) -> (u: UInt32, v: UInt32, c: UInt32, d: UInt32)? {
        let a = corners(t), b = corners(other)
        for k in 0..<3 {
            let u = a[k], v = a[(k + 1) % 3]
            guard b.contains(u), b.contains(v) else { continue }
            let d = b.first { $0 != u && $0 != v }!
            return (u, v, a[(k + 2) % 3], d)
        }
        return nil
    }

    /// The worst of the two triangles left if their shared edge were turned, or nil when the turn is unsound.
    func turnScore(_ t: UInt32, _ other: UInt32, cell: Float) -> Float? {
        guard let (u, v, c, d) = pair(t, other), c != d, !neighbours(c).contains(d) else { return nil }
        let p = { (i: UInt32) in self.positions[Int(i)] }
        let before = min(quality(t), quality(other))
        let first = face(c, u, d), second = face(d, v, c)
        guard length(first) > 0, length(second) > 0, dot(first, second) >= FormTidy.crease * length(first) * length(second) else { return nil }
        for (old, q) in [(face(u, v, c), quality(t)), (face(v, u, d), quality(other))] {
            guard faces(old, oldQuality: q, new: first, corners: [c, u, d]), faces(old, oldQuality: q, new: second, corners: [d, v, c]) else { return nil }
        }
        // The two pairs of triangles bound a thin tetrahedron: how far apart the old and new surfaces lie.
        let volume = Swift.abs(dot(cross(p(u) - p(d), p(v) - p(d)), p(c) - p(d)))
        let widest = max(length(face(u, v, c)), length(face(v, u, d)), length(first), length(second))
        guard widest > 0, volume / widest <= FormTidy.reach * cell else { return nil }
        let after = min(FormTidy.quality(p(c), p(u), p(d)), FormTidy.quality(p(d), p(v), p(c)))
        return after > before ? after - volume / widest / cell * 4 : nil
    }

    /// Turn the edge two triangles share round to join their apexes.
    mutating func turn(_ t: UInt32, _ other: UInt32) {
        guard let (u, v, c, d) = pair(t, other) else { return }
        let i = Int(t) * 3, j = Int(other) * 3
        (indices[i], indices[i + 1], indices[i + 2]) = (c, u, d)
        (indices[j], indices[j + 1], indices[j + 2]) = (d, v, c)
        extra[c] = fan(c) + [other]
        extra[d] = fan(d) + [t]
    }

    /// The worst triangle round a smooth point, its new place and its new
    /// normal, if sliding it toward the middle of its neighbours and back onto
    /// the surface improves the worst triangle round it.
    func slideScore(_ v: UInt32, field: FormField, cell: Float) -> (score: Float, place: V3, normal: V3)? {
        guard !gone[Int(v)], kind(v) == .smooth else { return nil }
        let ring = neighbours(v), p = positions[Int(v)], n = normals[Int(v)]
        guard !ring.isEmpty else { return nil }
        var middle = V3.zero
        for r in ring { middle += positions[Int(r)] }
        var slide = middle / Float(ring.count) - p
        slide -= n * dot(slide, n)
        if length(slide) > 0.5 * cell { slide *= 0.5 * cell / length(slide) }
        var q = p + slide
        for _ in 0..<3 { q -= formGradient(field, q, cell * 0.05) * field.distance(q) }
        guard Swift.abs(field.distance(q)) <= 0.01 * cell, length(q - p) <= 0.6 * cell else { return nil }
        var before: Float = 1, after: Float = 1
        for t in fan(v) {
            let c = corners(t), q0 = quality(t)
            before = min(before, q0)
            let moved = c.map { $0 == v ? q : positions[Int($0)] }
            let turned = cross(moved[1] - moved[0], moved[2] - moved[0])
            guard faces(face(c[0], c[1], c[2]), oldQuality: q0, new: turned, corners: c) else { return nil }
            after = min(after, FormTidy.quality(moved[0], moved[1], moved[2]))
        }
        return after > before ? (after, q, formGradient(field, q, cell * 0.05)) : nil
    }

    mutating func slide(_ v: UInt32, to place: V3, normal: V3) {
        positions[Int(v)] = place
        normals[Int(v)] = normal
    }

    /// The surface with folded points and triangles left out, in their old order.
    func compacted(_ original: FormSurface) -> FormSurface {
        var result = FormSurface()
        result.blocks = original.blocks
        result.cells = original.cells
        result.thin = original.thin
        result.unstitched = original.unstitched
        var place = [UInt32](repeating: .max, count: positions.count)
        for t in 0..<alive.count where alive[t] { for k in 0..<3 { place[Int(indices[t * 3 + k])] = 0 } }
        result.positions.reserveCapacity(positions.count)
        result.normals.reserveCapacity(positions.count)
        for v in 0..<positions.count where place[v] == 0 {
            place[v] = UInt32(result.positions.count)
            result.positions.append(positions[v])
            result.normals.append(normals[v])
            if !original.sizes.isEmpty { result.sizes.append(original.sizes[v]) }
        }
        result.indices.reserveCapacity(indices.count)
        for t in 0..<alive.count where alive[t] {
            for k in 0..<3 { result.indices.append(place[Int(indices[t * 3 + k])]) }
            if !original.parts.isEmpty { result.parts.append(original.parts[t]) }
        }
        return result
    }
}

