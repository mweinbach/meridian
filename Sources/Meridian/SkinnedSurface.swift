import Foundation

/// What a bound model is built from: the cage the weights index, the surface
/// that is skinned, and the render mesh with each render vertex's influences
/// and key displacements.
struct SkinnedSurface {
    struct Key {
        let name: String
        let value: Float
        let positions, normals: [V3]
    }

    let cage, surface: PolyMesh
    let mesh: Mesh
    /// Surface vertex behind each render vertex.
    let source: [Int]
    /// Strongest first, up to four per render vertex, summing to one.
    let joints: [SIMD4<UInt16>]
    let weights: [V4]
    let keys: [Key]

    /// Per-vertex values pushed through the trailing subdivision levels.
    /// Catmull-Clark is linear in position and its rules read only topology
    /// and creases, so running it on values in place of positions
    /// interpolates them exactly as it does the surface.
    private static func carried(_ values: [V3], cage: PolyMesh, trailing: [PolyEdit]) throws -> [V3] {
        trailing.isEmpty ? values : try cage.moving(values).applying(trailing).positions
    }

    init(_ binding: SkinBinding, cage: PolyMesh, trailing: [PolyEdit], smoothing: Float, skeleton: Skeleton) throws {
        self.cage = cage
        surface = try cage.applying(trailing)
        var table = WeightTable(binding.weights, skeleton: skeleton, count: cage.vertexCount)
        for v in 0..<cage.vertexCount {
            if table.total(v) <= 0 { table[v, 0] = 1 }
            table.normalize(v)
        }
        let used = skeleton.joints.indices.filter { j in (0..<cage.vertexCount).contains { table[$0, j] > 0 } }
        var rows = [[Float]](repeating: [Float](repeating: 0, count: used.count), count: surface.vertexCount)
        for start in stride(from: 0, to: used.count, by: 3) {
            let columns = Array(used[start..<min(start + 3, used.count)])
            let packed = (0..<cage.vertexCount).map { v in
                V3(table[v, columns[0]], columns.count > 1 ? table[v, columns[1]] : 0, columns.count > 2 ? table[v, columns[2]] : 0)
            }
            let result = try Self.carried(packed, cage: cage, trailing: trailing)
            for v in rows.indices { for k in columns.indices { rows[v][start + k] = max(0, result[v][k]) } }
        }
        let influences = rows.map { row in
            WeightTable.strongest(row, limit: SkinBinding.maximumInfluences).map { (joint: used[$0.joint], weight: $0.weight) }
        }

        mesh = try surface.mesh(smoothingAngle: smoothing)
        let corners = surface.triangleCorners()
        var source = [Int](repeating: 0, count: mesh.vertices.count)
        for (k, index) in mesh.indices.enumerated() { source[Int(index)] = surface.corners[corners[k]] }
        self.source = source
        joints = source.map { s in
            var packed = SIMD4<UInt16>.zero
            for (k, influence) in influences[s].enumerated() { packed[k] = UInt16(influence.joint) }
            return packed
        }
        weights = source.map { s in
            var packed = V4.zero
            for (k, influence) in influences[s].enumerated() { packed[k] = influence.weight }
            return packed
        }

        let base = mesh.vertices.map(\.position), indices = mesh.indices
        let fans = Self.fans(mesh.vertices, source: source, count: surface.vertexCount)
        let rest = Self.normals(base, indices, fans)
        keys = try (binding.keys ?? []).map { key in
            let moved = try Self.carried(binding.delta(of: key), cage: cage, trailing: trailing)
            let positions = source.map { moved[$0] }
            let shaded = Self.normals(zip(base, positions).map { $0 + $1 }, indices, fans)
            return Key(name: key.name, value: key.value ?? 0, positions: positions, normals: zip(shaded, rest).map { $0 - $1 })
        }
    }

    /// The smoothing fan of each render vertex: render vertices of one
    /// surface vertex that share a normal are one fan, whatever else split
    /// them (a UV seam, a material), and those with different normals are
    /// either side of a hard edge.
    private static func fans(_ vertices: [Vertex], source: [Int], count: Int) -> [Int] {
        var first = [[Int]](repeating: [], count: count), fan = [Int](repeating: 0, count: vertices.count)
        for r in vertices.indices {
            let same = first[source[r]].first { dot(vertices[$0].normal, vertices[r].normal) > 0.9999 }
            fan[r] = same ?? r
            if same == nil { first[source[r]].append(r) }
        }
        return fan
    }

    /// Area-weighted normals over each fan's triangles. Their change under a
    /// key is the key's normal displacement. Summing per fan and not per
    /// render vertex keeps a smooth surface smooth across its split vertices.
    private static func normals(_ positions: [V3], _ indices: [UInt32], _ fans: [Int]) -> [V3] {
        var sums = [V3](repeating: .zero, count: positions.count)
        for t in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            let n = cross(positions[b] - positions[a], positions[c] - positions[a])
            sums[fans[a]] += n
            sums[fans[b]] += n
            sums[fans[c]] += n
        }
        return fans.map { normalized(sums[$0]) }
    }
}
