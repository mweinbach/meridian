import Foundation

extension PolyMesh {
    /// Remove faces: selected ones, or every face touching a selected vertex or edge.
    func deleting(_ picked: PolySelection) throws -> PolyMesh {
        var builder = PolyBuilder(self)
        for f in 0..<faceCount {
            let gone = switch picked.element {
            case .face: picked.mask[f]
            case .edge: face(f).contains { picked.mask[edges[$0]] }
            case .vertex: face(f).contains { picked.mask[corners[$0]] }
            }
            if !gone { builder.copy(f, of: self) }
        }
        return try builder.build(splittingFans: true)
    }

    /// Merge faces across the given interior edges. Each merged group must
    /// leave a single boundary loop, so a dissolve never makes a face with a hole.
    func dissolving(edges dissolved: [Bool], keepingUnused: Bool = false) throws -> PolyMesh {
        var group = Array(0..<faceCount)
        func root(_ f: Int) -> Int {
            var f = f
            while group[f] != f { group[f] = group[group[f]]; f = group[f] }
            return f
        }
        for e in 0..<edgeCount where dissolved[e] && !isBoundary(edge: e) {
            let pair = edgeFaces(e), a = root(pair[0]), b = root(pair[1])
            if a != b { group[max(a, b)] = min(a, b) }
        }
        func open(_ h: Int) -> Bool { twins[h] < 0 || !dissolved[edges[h]] }
        var groups = [[Int]](repeating: [], count: faceCount)
        for f in 0..<faceCount { groups[root(f)].append(f) }
        var builder = PolyBuilder(self)
        for f in 0..<faceCount where root(f) == f {
            let members = groups[f]
            guard members.count > 1 else { builder.copy(f, of: self); continue }
            guard let start = members.lazy.flatMap({ self.face($0) }).first(where: open) else {
                throw ModelingError("Dissolving would remove a closed shell around face \(f)")
            }
            var vs: [Int] = [], cs: [V2] = [], h = start, visited = 0
            repeat {
                vs.append(corners[h])
                cs.append(uvs[h])
                var g = next(h)
                while !open(g) { g = next(twins[g]) }
                h = g
                visited += 1
            } while h != start && visited <= cornerCount
            let total = members.reduce(0) { sum, m in sum + face(m).filter(open).count }
            guard visited == total, Set(vs).count == vs.count else {
                throw ModelingError("Dissolving around face \(f) would leave a face with a hole or a pinched corner")
            }
            builder.face(vs, cs, part: parts[f])
        }
        return try builder.build(keepingUnused: keepingUnused)
    }

    /// Dissolve by element: faces merge each connected region, edges merge
    /// their two faces, and vertices merge their fan (or, between exactly two
    /// edges, simply drop out of both faces).
    func dissolving(_ picked: PolySelection) throws -> PolyMesh {
        switch picked.element {
        case .face:
            let interior = (0..<edgeCount).map { e in edgeFaces(e).count == 2 && edgeFaces(e).allSatisfy { picked.mask[$0] } }
            return try dissolving(edges: interior)
        case .edge: return try dissolving(edges: picked.mask)
        case .vertex:
            var fan = [Bool](repeating: false, count: edgeCount), between = [Bool](repeating: false, count: vertexCount)
            for v in picked.indices {
                let around = vertexEdges(v)
                if around.count == 2 { between[v] = true } else { for e in around { fan[e] = true } }
            }
            let merged = fan.contains(true) ? try dissolving(edges: fan, keepingUnused: true) : self
            guard between.contains(true) else { return merged }
            // Fan dissolves keep vertex numbering until the final build compacts.
            var builder = PolyBuilder(merged)
            for f in 0..<merged.faceCount {
                var vs: [Int] = [], cs: [V2] = []
                for h in merged.face(f) {
                    let v = merged.corners[h]
                    if between[v] && merged.vertexEdges(v).count == 2 {
                        builder.inherit(merged.corners[merged.prev(h)], v, to: merged.corners[merged.prev(h)], merged.target(h))
                        continue
                    }
                    vs.append(v)
                    cs.append(merged.uvs[h])
                }
                guard vs.count >= 3 else { throw ModelingError("Dissolving vertices would collapse face \(f)") }
                builder.face(vs, cs, part: merged.parts[f])
            }
            return try builder.build()
        }
    }

    /// Close the given boundary loops with one n-gon each, UV-mapped in meters on its plane.
    func filling(loops: [[Int]]) throws -> PolyMesh {
        guard !loops.isEmpty else { return self }
        var builder = PolyBuilder(self, faces: true)
        for loop in loops {
            let vs = loop.reversed().map { corners[$0] }
            builder.face(vs, planarUVs(vs.map { positions[$0] }), part: parts[cornerFaces[loop[0]]])
        }
        return try builder.build(keepingUnused: true)
    }

    /// Fill each open loop whose edges are all selected.
    func filling(_ chosen: [Bool]) throws -> PolyMesh {
        try filling(loops: boundaryLoops().filter { $0.allSatisfy { chosen[edges[$0]] } })
    }

    /// Patch one selected open loop of even length with a grid of quads,
    /// `count` quads wide (default a quarter of the loop), blended from the
    /// four sides as a Coons patch. The first side starts at the loop vertex
    /// nearest `point`, or at the lowest-numbered vertex.
    func gridFilling(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let loops = boundaryLoops().filter { $0.allSatisfy { chosen[edges[$0]] } }
        guard loops.count == 1, loops[0].count >= 4, loops[0].count.isMultiple(of: 2) else {
            throw ModelingError("Grid fill needs exactly one selected open loop with an even number of edges")
        }
        var loop = loops[0].map { corners[$0] }
        let start = edit.point.map { p in loop.indices.min { length(positions[loop[$0]] - p) < length(positions[loop[$1]] - p) }! }
            ?? loop.indices.min { loop[$0] < loop[$1] }!
        loop = Array(loop[start...] + loop[..<start])
        let total = loop.count, a = edit.count ?? max(1, total / 4), b = total / 2 - a
        guard a >= 1, b >= 1 else { throw ModelingError("Grid fill span must leave both sides at least one edge") }
        var builder = PolyBuilder(self, faces: true), grid = [[Int]](repeating: [Int](repeating: -1, count: b + 1), count: a + 1)
        for i in 0...a { grid[i][0] = loop[i]; grid[i][b] = loop[2 * a + b - i] }
        for j in 0...b { grid[a][j] = loop[a + j]; grid[0][j] = loop[(total - j) % total] }
        func p(_ i: Int, _ j: Int) -> V3 { builder.positions[grid[i][j]] }
        for i in 1..<a { for j in 1..<b {
            let u = Float(i) / Float(a), v = Float(j) / Float(b)
            let edges = (1 - v) * p(i, 0) + v * p(i, b) + (1 - u) * p(0, j) + u * p(a, j)
            let corners = (1 - u) * (1 - v) * p(0, 0) + u * (1 - v) * p(a, 0) + (1 - u) * v * p(0, b) + u * v * p(a, b)
            grid[i][j] = builder.vertex(edges - corners)
        } }
        let part = parts[cornerFaces[loops[0][0]]]
        for i in 0..<a { for j in 0..<b {
            let cells = [(i, j), (i, j + 1), (i + 1, j + 1), (i + 1, j)]
            builder.face(cells.map { grid[$0.0][$0.1] }, cells.map { V2(Float($0.0) / Float(a), Float($0.1) / Float(b)) },
                         part: part)
        } }
        return try builder.build()
    }

    /// Join the two open loops touched by the selection with `count` rows of
    /// quads, rotating the second loop to the alignment with the least travel.
    func bridging(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let loops = boundaryLoops().filter { $0.contains { chosen[edges[$0]] } }
        guard loops.count == 2, loops[0].count == loops[1].count else {
            throw ModelingError("Bridge needs edges on exactly two open loops with equal edge counts")
        }
        let a = loops[0].map { corners[$0] }, b = loops[1].map { corners[$0] }, n = a.count
        let shift = (0..<n).min { s, t in
            func cost(_ s: Int) -> Float {
                (0..<n).reduce(0) { $0 + length(positions[a[$1]] - positions[b[((s - $1) % n + n) % n]]) }
            }
            return cost(s) < cost(t)
        }!
        let rows = edit.count ?? 1
        var builder = PolyBuilder(self, faces: true), ring = [a]
        for k in 1..<rows {
            ring.append((0..<n).map { i in
                builder.vertex(mix(positions[a[i]], positions[b[((shift - i) % n + n) % n]], Float(k) / Float(rows)))
            })
        }
        ring.append((0..<n).map { b[((shift - $0) % n + n) % n] })
        let part = parts[cornerFaces[loops[0][0]]]
        for k in 0..<rows { for i in 0..<n {
            let j = (i + 1) % n, u0 = Float(i) / Float(n), u1 = Float(i + 1) / Float(n)
            let v0 = Float(k) / Float(rows), v1 = Float(k + 1) / Float(rows)
            builder.face([ring[k][j], ring[k][i], ring[k + 1][i], ring[k + 1][j]],
                         [V2(u1, v0), V2(u0, v0), V2(u0, v1), V2(u1, v1)], part: part)
        } }
        return try builder.build()
    }
}
