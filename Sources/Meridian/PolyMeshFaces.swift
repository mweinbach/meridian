import Foundation

extension PolyMesh {
    /// Triangle pairs that read as quads: same part, a smooth shared edge with
    /// continuous UVs, a convex result and at most `maximumAngle` between the
    /// two normals. Import also requires the shared edge to be each triangle's
    /// longest, i.e. a quad's diagonal. Squarest quads win; ties go to the lower edge.
    func quadPairs(in faces: [Bool], maximumAngle: Float, requireDiagonal: Bool) -> [Int] {
        var candidates: [(score: Float, edge: Int)] = []
        let limit = cosf(maximumAngle)
        for e in 0..<edgeCount {
            let h = edgeCorners[e], t = twins[h]
            guard t >= 0, creases[e] == 0, !sharp[e], !seams[e] else { continue }
            let f = cornerFaces[h], g = cornerFaces[t]
            guard faces[f], faces[g], face(f).count == 3, face(g).count == 3, parts[f] == parts[g],
                  uvs[h] == uvs[next(t)], uvs[t] == uvs[next(h)],
                  dot(faceNormal(f), faceNormal(g)) >= limit else { continue }
            let quad = [corners[h], corners[prev(t)], target(h), corners[prev(h)]]
            let n = normalized(faceNormal(f) + faceNormal(g))
            var convex = true, score: Float = 0
            for i in 0..<4 {
                let p = positions[quad[i]], a = positions[quad[(i + 3) % 4]] - p, b = positions[quad[(i + 1) % 4]] - p
                if dot(cross(b, a), n) <= 0 { convex = false }
                score += abs(dot(normalized(a), normalized(b)))
            }
            guard convex else { continue }
            if requireDiagonal {
                let diagonal = edgeLength(e) * 1.0001
                let others = [h, t].flatMap { [next($0), prev($0)] }.map { edgeLength(edges[$0]) }
                guard others.allSatisfy({ $0 <= diagonal }) else { continue }
            }
            candidates.append((score, e))
        }
        candidates.sort { $0.score != $1.score ? $0.score < $1.score : $0.edge < $1.edge }
        // Group near-equal scores and order by endpoint vertex indices so Float rounding
        // across scales and opposite cap winding (top vs bottom of a cylinder) pair identically.
        var start = 0
        while start < candidates.count {
            var end = start + 1
            while end < candidates.count && candidates[end].score - candidates[start].score <= 1e-4 { end += 1 }
            if end - start > 1 {
                candidates[start..<end].sort { a, b in
                    let (a0, a1) = edgeVertices(a.edge), (b0, b1) = edgeVertices(b.edge)
                    let ka = (min(a0, a1), max(a0, a1)), kb = (min(b0, b1), max(b0, b1))
                    return ka != kb ? ka < kb : a.edge < b.edge
                }
            }
            start = end
        }
        var used = [Bool](repeating: false, count: faceCount), chosen: [Int] = []
        for (_, e) in candidates {
            let pair = edgeFaces(e)
            guard !used[pair[0]], !used[pair[1]] else { continue }
            used[pair[0]] = true
            used[pair[1]] = true
            chosen.append(e)
        }
        return chosen.sorted()
    }

    /// Remove each listed edge between two triangles, writing the quad where the first face was.
    func joining(_ edgeList: [Int]) throws -> PolyMesh {
        guard !edgeList.isEmpty else { return self }
        var partner = [Int](repeating: -1, count: faceCount)
        for e in edgeList {
            let h = edgeCorners[e]
            partner[cornerFaces[h]] = h
            partner[cornerFaces[twins[h]]] = twins[h]
        }
        var builder = PolyBuilder(self)
        for f in 0..<faceCount {
            let h = partner[f]
            guard h >= 0 else { builder.copy(f, of: self); continue }
            let t = twins[h]
            guard cornerFaces[t] > f else { continue }
            // Triangle (a, b, c) with shared a->b, plus (b, a, d): emit (a, d, b, c).
            let d = prev(t), c = prev(h)
            builder.face([corners[h], corners[d], target(h), corners[c]], [uvs[h], uvs[d], uvs[next(h)], uvs[c]],
                         part: parts[f])
        }
        return try builder.build()
    }

    /// Split selected n-gons into triangles in place of the original face.
    func triangulated(_ faces: [Bool]) throws -> PolyMesh {
        var builder = PolyBuilder(self)
        for f in 0..<faceCount {
            guard faces[f], face(f).count > 3 else { builder.copy(f, of: self); continue }
            var tri: [Int] = []
            triangulate(f, normal: faceNormal(f)) { h in
                tri.append(h)
                if tri.count == 3 {
                    builder.face(tri.map { corners[$0] }, tri.map { uvs[$0] }, part: parts[f])
                    tri.removeAll(keepingCapacity: true)
                }
            }
        }
        return try builder.build()
    }

    /// Disconnect the mesh along the given edges: every vertex fan is cut at
    /// those edges and each resulting sector after the first gets its own vertex.
    func ripped(_ cut: [Bool]) throws -> PolyMesh {
        var builder = PolyBuilder(self, faces: true)
        for v in 0..<vertexCount {
            let fan = outgoing(v)
            guard fan.count > 1 else { continue }
            let closed = twins[prev(fan[fan.count - 1])] >= 0
            var start = 0
            if closed {
                guard let i = fan.indices.first(where: { cut[edges[prev(fan[$0])]] }) else { continue }
                start = (i + 1) % fan.count
            }
            var copy = v
            for k in 0..<fan.count {
                let h = fan[(start + k) % fan.count]
                if k > 0 && cut[edges[h]] { copy = builder.vertex(positions[v]) }
                guard copy != v else { continue }
                builder.corners[h] = copy
                builder.inherit(v, target(h), to: copy, target(h))
                builder.inherit(v, corners[prev(h)], to: copy, corners[prev(h)])
            }
        }
        return try builder.build()
    }

    /// Edges between selected and unselected faces, or open edges of selected faces.
    func regionBoundary(_ faces: [Bool]) -> [Bool] {
        var result = [Bool](repeating: false, count: edgeCount)
        for e in 0..<edgeCount {
            let pair = edgeFaces(e)
            result[e] = pair.count == 1 ? faces[pair[0]] : faces[pair[0]] != faces[pair[1]]
        }
        return result
    }

    /// Reverse selected faces. A selection that is not a union of whole shells
    /// is first ripped from its neighbors so the surface stays orientable.
    func flipped(_ faces: [Bool]) throws -> PolyMesh {
        let boundary = regionBoundary(faces)
        let cut = (0..<edgeCount).map { boundary[$0] && !isBoundary(edge: $0) }
        let mesh = cut.contains(true) ? try ripped(cut) : self
        var builder = PolyBuilder(mesh)
        for f in 0..<mesh.faceCount { builder.copy(f, of: mesh, reversed: faces[f]) }
        return try builder.build()
    }

    /// Point every shell touching the selection outward (or inward). A closed
    /// shell goes by its signed volume; an open one by its area-weighted
    /// normals against the centroid of the whole mesh.
    func orientingShells(_ faces: [Bool], inward: Bool) throws -> PolyMesh {
        let shell = shells(), count = (shell.max() ?? -1) + 1
        var touched = [Bool](repeating: false, count: count), open = touched
        var centroid = [D3](repeating: .zero, count: count + 1), weight = [Double](repeating: 0, count: count + 1)
        for h in corners.indices where twins[h] < 0 { open[shell[cornerFaces[h]]] = true }
        for f in 0..<faceCount {
            if faces[f] { touched[shell[f]] = true }
            let a = Double(faceArea(f)), c = D3(faceCenter(f)) * a
            for s in [shell[f], count] {
                centroid[s] += c
                weight[s] += a
            }
        }
        for s in 0...count where weight[s] > 0 { centroid[s] /= weight[s] }
        var facing = [Double](repeating: 0, count: count)
        for f in 0..<faceCount {
            let n = D3(faceArea(vector: f)), c = D3(faceCenter(f)) - centroid[open[shell[f]] ? count : shell[f]]
            facing[shell[f]] += (n * c).sum()
        }
        let flip = (0..<faceCount).map { touched[shell[$0]] && (facing[shell[$0]] < 0) != inward }
        guard flip.contains(true) else { return self }
        return try flipped(flip)
    }
}
