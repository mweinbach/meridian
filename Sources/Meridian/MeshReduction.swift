import Foundation

public extension Mesh {
    /// Reduce a dense static mesh in model-space cells. Positions on opposite
    /// sides of a UV seam share their geometric centroid, while disconnected
    /// charts retain separate normals and UV coordinates. The source is never
    /// modified. Use for background scans and baked levels of detail.
    func clustered(cellSize: Float) throws -> Mesh {
        guard cellSize.isFinite, cellSize >= 0.00001, !vertices.isEmpty else {
            throw ModelingError("Use a positive reduction cell in meters")
        }
        typealias Cell = SIMD3<Int32>
        var charts = [Int](repeating: -1, count: vertices.count)
        for index in indices { charts[Int(index)] = Int(index) }
        var cells: [Cell: Int] = [:], positions: [V4] = []
        var remap = [Int](repeating: 0, count: vertices.count)
        for (i, v) in vertices.enumerated() where charts[i] >= 0 {
            guard v.uv.x.isFinite, v.uv.y.isFinite, dot(v.normal, v.normal).isFinite else {
                throw ModelingError("Invalid reduction vertex attributes")
            }
            let p = v.position / cellSize
            guard let x = Int32(exactly: floorf(p.x)), let y = Int32(exactly: floorf(p.y)),
                  let z = Int32(exactly: floorf(p.z)) else { throw ModelingError("Reduction cell is too small for this mesh") }
            let key = Cell(x, y, z)
            let cell: Int
            if let existing = cells[key] { cell = existing }
            else {
                cell = positions.count
                cells[key] = cell
                positions.append(.zero)
            }
            positions[cell] += V4(v.position, 1)
            remap[i] = cell
        }
        for i in positions.indices { positions[i] /= positions[i].w }

        // Join only edges inside this cell. The long path around a cylinder
        // connects the two sides of its seam but must not average their UVs.
        func find(_ index: Int) -> Int {
            var i = index
            while charts[i] != i {
                charts[i] = charts[charts[i]]
                i = charts[i]
            }
            return i
        }
        func join(_ a: Int, _ b: Int) {
            guard remap[a] == remap[b] else { return }
            let x = find(a), y = find(b)
            charts[max(x, y)] = min(x, y)
        }
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i+1]), c = Int(indices[i+2])
            join(a, b)
            join(b, c)
            join(c, a)
        }
        // The lowest index represents each connected corner. Replace cell
        // IDs with compact corner IDs in that same order.
        var spatial: [Int] = [], normalCounts: [V4] = [], coordinates: [V2] = []
        for (i, v) in vertices.enumerated() where charts[i] >= 0 {
            let representative = find(i)
            if representative == i {
                spatial.append(remap[i])
                remap[i] = spatial.count - 1
                normalCounts.append(.zero)
                coordinates.append(.zero)
            } else { remap[i] = remap[representative] }
            let k = remap[i]
            normalCounts[k] += V4(v.normal, 1)
            coordinates[k] += v.uv
        }
        var result = MeshBuilder(vertices: spatial.count, triangles: min(spatial.count * 2, indices.count / 3))
        var used = [UInt32](repeating: .max, count: spatial.count)
        func center(_ k: Int) -> V3 {
            let p = positions[spatial[k]]
            return V3(p.x, p.y, p.z)
        }
        func vertex(_ k: Int, _ p: V3) -> UInt32 {
            if used[k] != .max { return used[k] }
            let n = normalCounts[k]
            let normal = normalized(V3(n.x, n.y, n.z))
            used[k] = UInt32(result.vertices.count)
            result.vertices.append(Vertex(position: p,
                                          normal: normal == .zero ? V3(0,1,0) : normal, uv: coordinates[k] / n.w))
            return used[k]
        }
        var seen = Set<SIMD3<UInt32>>()
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = remap[Int(indices[i])], b = remap[Int(indices[i+1])], c = remap[Int(indices[i+2])]
            guard spatial[a] != spatial[b], spatial[b] != spatial[c], spatial[c] != spatial[a] else { continue }
            let p = center(a), q = center(b), r = center(c)
            let area = cross(q - p, r - p)
            guard dot(area, area) > 0 else { continue }
            let x = vertex(a, p), y = vertex(b, q), z = vertex(c, r)
            let canonical = x < y && x < z ? SIMD3(x,y,z) : y < z ? SIMD3(y,z,x) : SIMD3(z,x,y)
            guard seen.insert(canonical).inserted else { continue }
            result.triangle(x,y,z)
        }
        guard !result.indices.isEmpty else { throw ModelingError("Reduction removed the entire surface. Choose a smaller cell.") }
        return result.build()
    }
}
