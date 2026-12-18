import Foundation

extension PolyMesh {
    /// Faces in triangulation order: face `f` owns triangles
    /// `faceStart[f] - 2f ..< faceStart[f + 1] - 2(f + 1)` of `mesh(smoothingAngle:)`,
    /// because every face, clipped or fanned, yields its corner count less two.
    func triangleFaces() -> [Int] {
        var result = [Int](repeating: 0, count: triangleCount)
        for f in 0..<faceCount { for t in (faceStart[f] - 2 * f)..<(faceStart[f + 1] - 2 * (f + 1)) { result[t] = f } }
        return result
    }

    /// The render mesh with every face in part 0, so normals split only at
    /// sharp edges: a triangle tool then sees part borders as smooth.
    func trianglesIgnoringParts(scaleInvariant: Bool = false) throws -> Mesh {
        try PolyMesh(positions: positions, faceStart: faceStart, corners: corners, uvs: uvs,
                     parts: [Int](repeating: 0, count: faceCount), creases: creases, sharp: sharp, seams: seams, twins: twins,
                     cornerFaces: cornerFaces, edges: edges, edgeCorners: edgeCorners, vertexCorners: vertexCorners)
            .renderMesh(scaleInvariant: scaleInvariant)
    }

    /// Weld a triangle mesh by exact position into one face per triangle.
    /// When `sharpFromNormals` is true, normals that disagree across an edge
    /// mark it sharp, as when a source mesh is converted. Explicit `marks` are
    /// merged onto their welded edges (seams on interior edges only). Returns
    /// the source triangle of each face; collapsed triangles are dropped and
    /// bowties split.
    static func welding(_ mesh: Mesh, parts: [Int], marks: [(Int, Int, EdgeFlags)] = [],
                        sharpFromNormals: Bool = true) throws -> (mesh: PolyMesh, triangle: [Int]) {
        let source = mesh.vertices
        var order = Array(source.indices)
        func key(_ i: Int) -> (UInt32, UInt32, UInt32) {
            let p = source[i].position
            return ((p.x + 0).bitPattern, (p.y + 0).bitPattern, (p.z + 0).bitPattern)
        }
        order.sort { key($0) < key($1) || (key($0) == key($1) && $0 < $1) }
        var weld = [Int](repeating: 0, count: source.count), first = [Int](repeating: 0, count: source.count)
        var start = 0
        for k in order.indices {
            if k > 0 && key(order[k]) != key(order[k - 1]) { start = k }
            first[order[k]] = order[start]
        }
        // Number points in order of first use so the result does not depend on the sort.
        var number = [Int](repeating: -1, count: source.count), positions: [V3] = []
        for i in source.indices {
            let r = first[i]
            if number[r] < 0 {
                number[r] = positions.count
                positions.append(source[r].position)
            }
            weld[i] = number[r]
        }
        var builder = PolyBuilder(positions: positions), ends: [(V3, V3)] = [], kept: [Int] = []
        let indices = mesh.indices
        for t in 0..<indices.count / 3 {
            let r = (0..<3).map { Int(indices[3 * t + $0]) }, v = r.map { weld[$0] }
            guard v[0] != v[1], v[1] != v[2], v[2] != v[0] else { continue }
            builder.face(v, r.map { source[$0].uv }, part: parts[t])
            kept.append(t)
            if sharpFromNormals {
                for j in 0..<3 { ends.append((source[r[j]].normal, source[r[(j + 1) % 3]].normal)) }
            }
        }
        if sharpFromNormals || !marks.isEmpty {
            var seen: [Int: Int] = [:]
            let n = positions.count
            seen.reserveCapacity(builder.corners.count)
            for h in builder.corners.indices {
                let f = h / 3, a = builder.corners[h], b = builder.corners[f * 3 + (h + 1) % 3]
                if sharpFromNormals, let g = seen[b * n + a] {
                    let (na, nb) = ends[h], (mb, ma) = ends[g]
                    if dot(na, ma) < 0.9995 || dot(nb, mb) < 0.9995 { builder.setFlag(a, b, EdgeFlags(sharp: true)) }
                }
                seen[a * n + b] = h
            }
            for (r0, r1, flags) in marks {
                let a = weld[r0], b = weld[r1]
                guard a != b else { continue }
                let forward = seen[a * n + b] != nil, backward = seen[b * n + a] != nil
                guard forward || backward else { continue }
                var value = flags
                if !(forward && backward) { value.seam = false }
                builder.mergeFlag(a, b, value)
            }
        }
        let result = try builder.build(splittingFans: true)
        return (result, kept)
    }

    /// Copy with positions mapped by `scale`, then XYZ `rotation`, then
    /// `offset`. A reflection reverses every face to keep it outward.
    func placed(offset: V3?, rotation: V3?, scale: V3?) throws -> PolyMesh {
        let s = scale ?? V3(repeating: 1), r = rotation ?? .zero, o = offset ?? .zero
        if s == V3(repeating: 1), r == .zero, o == .zero { return self }
        let moved = positions.map { rotate($0 * s, by: r) + o }
        guard s.x * s.y * s.z < 0 else { return try self.moving(moved) }
        var builder = PolyBuilder(self)
        builder.positions = moved
        for f in 0..<faceCount { builder.copy(f, of: self, reversed: true) }
        return try builder.build(keepingUnused: true)
    }
}

extension PolyMesh {
    /// The polygon corner behind each triangle corner, in render order.
    func triangleCorners(scaleInvariant: Bool = false) -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(3 * triangleCount)
        for f in 0..<faceCount {
            let n = scaleInvariant ? unitFaceNormal(f) : faceNormal(f)
            triangulate(f, normal: n, scaleInvariant: scaleInvariant) { result.append($0) }
        }
        return result
    }

    /// Edge flags of each triangle half-edge in triangulation order; interior
    /// polygon diagonals take plain flags.
    func triangleEdgeFlags(scaleInvariant: Bool = false) -> [EdgeFlags] {
        let tc = triangleCorners(scaleInvariant: scaleInvariant)
        var flags = [EdgeFlags](repeating: EdgeFlags(), count: tc.count)
        for k in tc.indices {
            let h = tc[k], h2 = tc[k % 3 == 2 ? k - 2 : k + 1]
            if next(h) == h2 { flags[k] = edgeFlags(edges[h]) }
        }
        return flags
    }
}
