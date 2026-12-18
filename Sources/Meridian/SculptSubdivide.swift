import Foundation

extension Sculpt {
    /// Build from polygons after `levels` of Catmull-Clark, 0...6. The polygon
    /// rules, which know creases and faces of any size, do as many levels as
    /// fit their limits, and the sculpt's own do the rest. `Game.createSculpt`
    /// builds its surfaces this way.
    public init(_ mesh: PolyMesh, subdivide levels: Int) throws {
        guard (0...6).contains(levels) else { throw ModelingError("Expected 0...6 subdivision levels") }
        var mesh = mesh, left = levels
        while left > 0, Double(mesh.cornerCount) * 2 <= Double(PolyMesh.maximumTriangles) {
            mesh = try mesh.subdivided(levels: 1)
            left -= 1
        }
        self = try Sculpt(mesh).subdivided(levels: left)
    }

    /// Catmull-Clark subdivision of the surface as it is now: every face
    /// becomes one quad per corner, so each level about quadruples the faces.
    /// An open border keeps its outline as a smooth curve, and the corner of a
    /// single border face stays put. Masks are smoothed with the positions,
    /// groups and parts pass from a face to its quads, texture coordinates are
    /// interpolated across each face, and a saved base is subdivided with the
    /// same rules so that `restore` still has something to return to.
    ///
    /// `PolyMesh.subdivided` knows creases and is the better tool while a
    /// surface is small enough for it; this one has no limit but the sculpt's own.
    public func subdivided(levels: Int = 1) throws -> Sculpt {
        guard (0...6).contains(levels) else { throw ModelingError("Expected 0...6 subdivision levels") }
        guard levels > 0 else { return self }
        var result = dynamic != nil ? try compacted() : self
        for _ in 0..<levels { result = try result.refined() }
        return result
    }

    private func refined() throws -> Sculpt {
        let t = topology, n = vertexCount, m = faceCount
        // An edge belongs to its lower vertex, numbered in the order that vertex lists its higher neighbors.
        var firstEdge = [Int32](repeating: 0, count: n + 1)
        for v in 0..<n {
            var higher: Int32 = 0
            for i in t.neighbors(v) where Int(t.ring[i]) > v { higher += 1 }
            firstEdge[v + 1] = firstEdge[v] + higher
        }
        let edges = Int(firstEdge[n]), total = n + edges + m
        guard total <= Self.maximumVertices else {
            throw ModelingError("Subdividing would give \(total) vertices; a sculpt holds at most \(Self.maximumVertices)")
        }
        let starts = SculptArray(firstEdge)
        @Sendable func edge(_ a: Int32, _ b: Int32) -> Int32 {
            let low = Int(min(a, b)), high = max(a, b)
            var e = starts[low]
            for i in t.neighbors(low) where t.ring[i] > Int32(low) {
                if t.ring[i] == high { return Int32(n) + e }
                e += 1
            }
            return -1
        }

        /// New positions and masks for the old vertices, then the edge points, then the face points.
        func points(_ source: SculptPages<V4>) -> [V4] {
            typealias D4 = SIMD4<Double>
            let out = SculptArray<V4>(count: total, .zero)
            @Sendable func at(_ v: Int32) -> D4 { D4(source[Int(v)]) }
            @Sendable func middle(_ f: Int32) -> D4 {
                let c = t.faces[Int(f)]
                return c.w < 0 ? (at(c.x) + at(c.y) + at(c.z)) / 3 : (at(c.x) + at(c.y) + at(c.z) + at(c.w)) / 4
            }
            @Sendable func stored(_ p: D4) -> V4 { V4(Float(p.x), Float(p.y), Float(p.z), saturate(Float(p.w))) }
            sculptParallel((m + 1023) / 1024, grain: 8) { block in
                for f in (block * 1024)..<min(m, (block + 1) * 1024) { out.base[n + edges + f] = stored(middle(Int32(f))) }
            }
            sculptParallel((n + 1023) / 1024, grain: 8) { block in
                for v in (block * 1024)..<min(n, (block + 1) * 1024) {
                    let r = t.neighbors(v), p = at(Int32(v)), open = t.spokes[r.upperBound - 1] < 0
                    var e = Int(starts[v]), faces = D4.zero, around = D4.zero
                    for i in r {
                        let u = t.ring[i], near = t.spokes[i]
                        // The face on the other side of this edge is the one before it in the fan.
                        let far = i > r.lowerBound ? t.spokes[i - 1] : (open ? -1 : t.spokes[r.upperBound - 1])
                        if near >= 0 { faces += middle(near) }
                        around += at(u)
                        guard Int(u) > v else { continue }
                        out.base[n + e] = stored(near >= 0 && far >= 0 ? (p + at(u) + middle(near) + middle(far)) / 4 : (p + at(u)) / 2)
                        e += 1
                    }
                    if open {
                        // A border is a curve of its own; the lone corner of one face does not move.
                        out.base[v] = r.count == 2 ? source[v] : stored((at(t.ring[r.lowerBound]) + 6 * p + at(t.ring[r.upperBound - 1])) / 8)
                    } else {
                        let k = Double(r.count)
                        // Face points, edge midpoints twice, and the vertex for the rest.
                        out.base[v] = stored((faces / k + (p + around / k) + (k - 3) * p) / k)
                    }
                }
            }
            return out.array
        }

        var list = SculptParts()
        list.positions = points(vertices)
        if storesBase { list.base = points(base) }
        let textured = t.uvs.count > 0, parted = t.parts.count > 0
        // Each face makes as many quads as it has corners; a quad counts as two triangles.
        let made = 4 * (t.triangleCount - m) + 3 * (2 * m - t.triangleCount)
        list.faces.reserveCapacity(made)
        list.groups.reserveCapacity(made)
        if textured { list.uvs.reserveCapacity(4 * made) }
        if parted { list.parts.reserveCapacity(made) }
        for f in 0..<m {
            let c = t.faces[f], count = c.w < 0 ? 3 : 4, center = Int32(n + edges + f), group = groups[f]
            var uv = [V2](repeating: .zero, count: 4), mean = V2.zero
            if textured {
                for k in 0..<count { uv[k] = t.uvs[4 * f + k]; mean += uv[k] }
                mean /= Float(count)
            }
            for k in 0..<count {
                let next = (k + 1) % count, previous = (k + count - 1) % count
                list.faces.append(SIMD4(c[k], edge(c[k], c[next]), center, edge(c[previous], c[k])))
                list.groups.append(group)
                if parted { list.parts.append(t.parts[f]) }
                if textured { list.uvs += [uv[k], (uv[k] + uv[next]) * 0.5, mean, (uv[previous] + uv[k]) * 0.5] }
            }
        }
        return try Sculpt.build(list).sculpt
    }
}
