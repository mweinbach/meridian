import Foundation

public extension PolyMesh {
    /// Weld a render mesh into polygons. Coincident positions merge within a
    /// millionth of the mesh extent; UV seams survive as corner UVs and split
    /// normals become sharp edges. Collapsed triangles are dropped, bowtie
    /// vertices are split, and triangle pairs that clearly form a quad merge.
    init(_ mesh: Mesh, recoverQuads: Bool = true) throws {
        let source = mesh.vertices, (low, high) = mesh.bounds
        let span = max(high.x - low.x, high.y - low.y, high.z - low.z)
        let tolerance: Float = span > 0 ? max(1e-12, 1e-6 * span) : 1e-9
        // Each cell keeps a linked list of welded points (head per cell, next per point),
        // so a vertex costs 27 lookups and no allocation. The weld takes the lowest
        // matching index, as a scan in any order would.
        var weld = [Int](repeating: 0, count: source.count), positions: [V3] = [], next: [Int] = []
        var heads: [SIMD3<Int64>: Int] = [:]
        heads.reserveCapacity(source.count)
        positions.reserveCapacity(source.count)
        let cell = Double(tolerance) * 2
        func key(_ p: V3) -> SIMD3<Int64> {
            SIMD3(Int64((Double(p.x) / cell).rounded(.down)), Int64((Double(p.y) / cell).rounded(.down)),
                  Int64((Double(p.z) / cell).rounded(.down)))
        }
        for (i, vertex) in source.enumerated() {
            let p = vertex.position, home = key(p)
            var match = Int.max
            for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                var j = heads[home &+ SIMD3(Int64(dx), Int64(dy), Int64(dz))] ?? -1
                while j >= 0 {
                    if j < match && length(positions[j] - p) <= tolerance { match = j }
                    j = next[j]
                }
            } } }
            if match == .max {
                match = positions.count
                positions.append(p)
                next.append(heads[home] ?? -1)
                heads[home] = match
            }
            weld[i] = match
        }
        var builder = PolyBuilder(positions: positions), ends: [(V3, V3)] = []
        let indices = mesh.indices
        ends.reserveCapacity(indices.count)
        for t in stride(from: 0, to: indices.count, by: 3) {
            let r0 = Int(indices[t]), r1 = Int(indices[t + 1]), r2 = Int(indices[t + 2])
            let v0 = weld[r0], v1 = weld[r1], v2 = weld[r2]
            guard v0 != v1, v1 != v2, v2 != v0 else { continue }
            builder.face([v0, v1, v2], [source[r0].uv, source[r1].uv, source[r2].uv], part: 0)
            ends.append((source[r0].normal, source[r1].normal))
            ends.append((source[r1].normal, source[r2].normal))
            ends.append((source[r2].normal, source[r0].normal))
        }
        // A hard edge is any edge whose two sides disagree on an endpoint normal.
        var seen: [Int: Int] = [:]
        seen.reserveCapacity(builder.corners.count)
        let n = positions.count
        for h in builder.corners.indices {
            let f = h / 3, a = builder.corners[h], b = builder.corners[f * 3 + (h + 1) % 3]
            if let g = seen[b * n + a] {
                let (na, nb) = ends[h], (mb, ma) = ends[g]
                if dot(na, ma) < 0.9995 || dot(nb, mb) < 0.9995 {
                    builder.setFlag(a, b, EdgeFlags(sharp: true))
                }
            }
            seen[a * n + b] = h
        }
        var result = try builder.build(splittingFans: true)
        if recoverQuads {
            let pairs = result.quadPairs(in: [Bool](repeating: true, count: result.faceCount),
                                         maximumAngle: 0.035, requireDiagonal: true)
            result = try result.joining(pairs)
        }
        self = result
    }

    /// Triangulate every face and split render vertices at UV seams, part
    /// boundaries, sharp edges and, if given, edges bent more than
    /// `smoothingAngle` radians. Normals are corner-angle weighted per smooth fan.
    func mesh(smoothingAngle: Float? = nil) throws -> Mesh {
        try renderMesh(smoothingAngle: smoothingAngle, scaleInvariant: false)
    }

    internal func renderMesh(smoothingAngle: Float? = nil, scaleInvariant: Bool = false,
                             onVertex: ((Int) -> Void)? = nil) throws -> Mesh {
        guard corners.count <= Int(UInt32.max) else { throw ModelingError("Too many corners to render") }
        let normals = (0..<faceCount).map { scaleInvariant ? unitFaceNormal($0) : faceNormal($0) }
        var hard = [Bool](repeating: false, count: edgeCount)
        for e in 0..<edgeCount {
            let h = edgeCorners[e], t = twins[h]
            guard t >= 0 else { continue }
            let f = cornerFaces[h], g = cornerFaces[t]
            hard[e] = sharp[e] || parts[f] != parts[g]
                || smoothingAngle.map { acosf(min(1, max(-1, dot(normals[f], normals[g])))) > $0 } == true
        }
        // Group corners into smooth sectors around each vertex.
        var sector = [Int](repeating: 0, count: corners.count), sums: [V3] = []
        for v in 0..<vertexCount {
            let fan = outgoing(v)
            guard !fan.isEmpty else { continue }
            var start = 0
            if twins[prev(fan[fan.count - 1])] >= 0 {
                for i in fan.indices where hard[edges[prev(fan[i])]] {
                    start = (i + 1) % fan.count
                    break
                }
            }
            sums.append(.zero)
            for k in 0..<fan.count {
                let i = (start + k) % fan.count, h = fan[i]
                if k > 0 && hard[edges[h]] {
                    sums.append(.zero)
                }
                sector[h] = sums.count - 1
                sums[sums.count - 1] += normals[cornerFaces[h]] * normalWeight(h)
            }
        }
        struct Key: Hashable { let sector: Int; let u, v: UInt32 }
        var lookup: [Key: UInt32] = [:], vertices: [Vertex] = [], render = [UInt32](repeating: 0, count: corners.count)
        vertices.reserveCapacity(vertexCount)
        for h in corners.indices {
            let uv = uvs[h], key = Key(sector: sector[h], u: uv.x.bitPattern, v: uv.y.bitPattern)
            if let index = lookup[key] { render[h] = index; continue }
            var normal = normalized(sums[sector[h]])
            if normal == .zero { normal = normals[cornerFaces[h]] == .zero ? V3(0, 1, 0) : normals[cornerFaces[h]] }
            render[h] = UInt32(vertices.count)
            lookup[key] = render[h]
            vertices.append(Vertex(position: positions[corners[h]], normal: normal, uv: uv))
            onVertex?(corners[h])
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(triangleCount * 3)
        // Which sides of each triangle are sides of its polygon, so a
        // wireframe can leave the diagonals out.
        var sides: [UInt8] = [], diagonals = false, corner = [Int]()
        sides.reserveCapacity(triangleCount)
        for f in 0..<faceCount {
            triangulate(f, normal: normals[f], scaleInvariant: scaleInvariant) { h in
                indices.append(render[h])
                corner.append(h)
                guard corner.count == 3 else { return }
                var flags: UInt8 = 0
                for k in 0..<3 {
                    let a = corner[k], b = corner[(k + 1) % 3]
                    if next(a) == b || next(b) == a { flags |= 1 << UInt8(k) }
                }
                diagonals = diagonals || flags != 7
                sides.append(flags)
                corner.removeAll(keepingCapacity: true)
            }
        }
        return Mesh(vertices: vertices, indices: indices, strandColumns: 0, polygonEdges: diagonals ? sides : nil)
    }

    /// Wavefront OBJ that keeps n-gons, seams and parts (as `g part<n>` groups).
    func exportOBJ() -> String {
        var text = ""
        for p in positions { text += "v \(p.x) \(p.y) \(p.z)\n" }
        for uv in uvs { text += "vt \(uv.x) \(1 - uv.y)\n" }
        var part = -1
        for f in 0..<faceCount {
            if parts[f] != part {
                part = parts[f]
                text += "g part\(part)\n"
            }
            text += "f" + face(f).map { " \(corners[$0] + 1)/\($0 + 1)" }.joined() + "\n"
        }
        return text
    }
}

extension PolyMesh {
    /// Emit corner indices for a face's triangles: the robust ear clipper in
    /// the face's own plane, or a fan when a warped face cannot be clipped.
    func triangulate(_ f: Int, normal: V3, scaleInvariant: Bool = false, emit: (Int) -> Void) {
        let range = face(f)
        if range.count == 3 {
            for h in range { emit(h) }
            return
        }
        let n = normal == .zero ? V3(0, 1, 0) : normal
        let helper = abs(n.x) < 0.6 ? V3(1, 0, 0) : V3(0, 1, 0)
        let u = D3(normalized(cross(helper, n))), w = D3(cross(n, normalized(cross(helper, n))))
        let origin = scaleInvariant ? D3(positions[corners[range.lowerBound]]) : .zero
        var polygon = range.map { h -> ProjectedCorner in
            let p = scaleInvariant ? D3(positions[corners[h]]) - origin : D3(positions[corners[h]])
            return ProjectedCorner(x: (p * u).sum(), y: (p * w).sum(), index: UInt32(h))
        }
        var result: [UInt32] = []
        do {
            try ProjectedCorner.triangulate(&polygon, into: &result, tieBreak: scaleInvariant ? 1e-5 : 0)
            for h in result { emit(Int(h)) }
        } catch {
            for h in (range.lowerBound + 1)..<(range.upperBound - 1) {
                emit(range.lowerBound)
                emit(h)
                emit(h + 1)
            }
        }
    }
}
