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
        let (starts, edges) = t.catmullClarkEdges()
        let total = n + edges + m
        guard total <= Self.maximumVertices else {
            throw ModelingError("Subdividing would give \(total) vertices; a sculpt holds at most \(Self.maximumVertices)")
        }
        @Sendable func edge(_ a: Int32, _ b: Int32) -> Int32 {
            Int32(n) + t.catmullClarkEdge(a, b, starts: starts)
        }

        var list = SculptParts()
        list.positions = t.catmullClarkPoints(vertices, starts: starts, edges: edges)
        if storesBase { list.base = t.catmullClarkPoints(base, starts: starts, edges: edges) }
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

extension SculptTopology {
    /// Edge offsets per vertex: an edge belongs to its lower vertex, numbered in ring order.
    func catmullClarkEdges() -> (starts: SculptArray<Int32>, count: Int) {
        let n = vertexCount
        var firstEdge = [Int32](repeating: 0, count: n + 1)
        for v in 0..<n {
            var higher: Int32 = 0
            for i in neighbors(v) where Int(ring[i]) > v { higher += 1 }
            firstEdge[v + 1] = firstEdge[v] + higher
        }
        return (SculptArray(firstEdge), Int(firstEdge[n]))
    }

    /// Index of the undirected edge `(a, b)` in the numbering returned by `catmullClarkEdges()`.
    @inline(__always)
    func catmullClarkEdge(_ a: Int32, _ b: Int32, starts: SculptArray<Int32>) -> Int32 {
        let low = Int(min(a, b)), high = max(a, b)
        var e = starts[low]
        for i in neighbors(low) where ring[i] > Int32(low) {
            if ring[i] == high { return e }
            e += 1
        }
        return -1
    }

    /// One Catmull-Clark step in canonical order (old vertices, edge points, face points).
    func catmullClarkPoints(_ source: SculptPages<V4>, starts: SculptArray<Int32>, edges: Int) -> [V4] {
        let out = SculptArray<V4>(count: vertexCount + edges + faceCount, .zero)
        let n = vertexCount
        catmullClarkEvaluate(source, starts: starts, edges: edges, creases: nil,
                             writeVertex: { out.base[$0] = $1 },
                             writeEdge: { out.base[n + $0] = $1 },
                             writeFace: { out.base[n + edges + $0] = $1 })
        return out.array
    }

    /// Evaluate one Catmull-Clark step in Double precision and emit each new vertex, edge and face point.
    /// Optional `creases` holds a 0...1 crease weight per edge, matching `PolyMesh.subdivided`.
    func catmullClarkEvaluate(_ source: SculptPages<V4>, starts: SculptArray<Int32>, edges: Int,
                              creases: SculptArray<Float>?,
                              writeVertex: @Sendable (Int, V4) -> Void,
                              writeEdge: @Sendable (Int, V4) -> Void,
                              writeFace: @Sendable (Int, V4) -> Void) {
        typealias D4 = SIMD4<Double>
        let n = vertexCount, m = faceCount, t = self
        let centers = SculptArray<D4>(count: m, .zero)
        @Sendable @inline(__always) func at(_ v: Int32) -> D4 { D4(source[Int(v)]) }
        @Sendable @inline(__always) func stored(_ p: D4) -> V4 { V4(Float(p.x), Float(p.y), Float(p.z), saturate(Float(p.w))) }
        sculptParallel((m + 1023) / 1024, grain: 8) { block in
            for f in (block * 1024)..<min(m, (block + 1) * 1024) {
                let c = t.faces[f]
                let mid = c.w < 0 ? (at(c.x) + at(c.y) + at(c.z)) / 3 : (at(c.x) + at(c.y) + at(c.z) + at(c.w)) / 4
                centers.base[f] = mid
                writeFace(f, stored(mid))
            }
        }
        sculptParallel((n + 1023) / 1024, grain: 8) { block in
            for v in (block * 1024)..<min(n, (block + 1) * 1024) {
                let r = t.neighbors(v), p = at(Int32(v)), open = t.spokes[r.upperBound - 1] < 0
                var e = Int(starts[v]), faces = D4.zero, around = D4.zero
                var creasedCount = 0, sharpSum = 0.0, sharpInf = false
                var creaseA = D4.zero, creaseB = D4.zero
                for i in r {
                    let u = t.ring[i], near = t.spokes[i]
                    let far = i > r.lowerBound ? t.spokes[i - 1] : (open ? -1 : t.spokes[r.upperBound - 1])
                    if near >= 0 { faces += centers[Int(near)] }
                    let pu = at(u)
                    around += pu
                    let isBorderEdge = near < 0 || far < 0
                    var s = 0.0
                    if isBorderEdge {
                        s = .infinity
                    } else if let creases {
                        let ei = Int(u) > v ? e : Int(t.catmullClarkEdge(Int32(v), u, starts: starts))
                        let c = creases[ei]
                        if c > 0 { s = c >= 1 ? .infinity : 10.0 * Double(c) }
                    }
                    if creases != nil, s > 0 {
                        if creasedCount == 0 { creaseA = pu } else if creasedCount == 1 { creaseB = pu }
                        creasedCount += 1
                        if s.isInfinite { sharpInf = true } else { sharpSum += s }
                    }
                    guard Int(u) > v else { continue }
                    let mid = (p + pu) / 2
                    let edgePoint: D4
                    if isBorderEdge || s >= 1 {
                        edgePoint = mid
                    } else {
                        let smooth = (p + pu + centers[Int(near)] + centers[Int(far)]) / 4
                        edgePoint = s > 0 ? smooth + (mid - smooth) * s : smooth
                    }
                    writeEdge(e, stored(edgePoint))
                    e += 1
                }
                if open, creases == nil {
                    writeVertex(v, r.count == 2 ? source[v] : stored((at(t.ring[r.lowerBound]) + 6 * p + at(t.ring[r.upperBound - 1])) / 8))
                } else if creases == nil {
                    let k = Double(r.count)
                    writeVertex(v, stored((faces / k + (p + around / k) + (k - 3) * p) / k))
                } else {
                    let k = Double(r.count)
                    let smooth = open ? p : (faces / k + (p + around / k) + (k - 3) * p) / k
                    if creasedCount < 2 {
                        writeVertex(v, stored(smooth))
                    } else {
                        let faceCountAround = open ? r.count - 1 : r.count
                        let weight = sharpInf ? 1.0 : min(1.0, sharpSum / Double(creasedCount))
                        let sharp = (creasedCount == 2 && faceCountAround > 1) ? (creaseA + 6 * p + creaseB) / 8 : p
                        writeVertex(v, stored(smooth + (sharp - smooth) * weight))
                    }
                }
            }
        }
    }
}
