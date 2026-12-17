import Foundation

extension DenseMeshRecipe {
    /// Share the sampled height and normal across split UVs without building
    /// a position dictionary for millions of interior vertices.
    func displace(_ points: inout [Vertex], indices: [UInt32], relief: Relief, lod: Float) throws {
        let boundary: ChartBoundary?
        if case .refine = form {
            let split = ChartBoundary(points, indices)
            var offsets = points.map { $0.normal * relief.offset(uv: $0.uv, lod: lod) }
            split.weld(&offsets, points: points, preserveCreases: false)
            for i in points.indices { points[i].position += offsets[i] }
            boundary = split
        } else {
            try displaceGrid(&points, relief: relief, lod: lod)
            boundary = nil
        }
        try rebuildNormals(&points, indices: indices, boundary: boundary)
    }

    private func displaceGrid(_ points: inout [Vertex], relief: Relief, lod: Float) throws {
        func poleOffset(_ slice: ArraySlice<Vertex>) -> Float {
            var total = 0.0
            for vertex in slice { total += Double(relief.offset(uv: vertex.uv, lod: lod)) }
            return Float(total / Double(slice.count))
        }
        let bottom = poles ? poleOffset(points.prefix(segments)) : 0
        let top = poles ? poleOffset(points.suffix(segments)) : 0
        for i in points.indices {
            let vertex = points[i]
            let offset: Float
            if poles && i < segments { offset = bottom }
            else if poles && i >= points.count - segments { offset = top }
            else { offset = relief.offset(uv: vertex.uv, lod: lod) }
            let p = vertex.position + vertex.normal * offset
            switch form {
            case .sphere(let radius):
                guard radius + offset > 0 else { throw ModelingError("Displacement crosses the sphere center") }
            case .torus(let radius, let tube):
                guard tube + offset > 0, tube + offset < radius else {
                    throw ModelingError("Displacement crosses the tube center or rotation axis")
                }
            case .lathe where i >= segments && i < points.count - segments:
                guard p.x * vertex.position.x + p.z * vertex.position.z > 0 else {
                    throw ModelingError("Displacement crosses the lathe axis")
                }
            default: break
            }
            points[i].position = p
        }
    }

    private func rebuildNormals(_ points: inout [Vertex], indices: [UInt32], boundary: ChartBoundary?) throws {
        // Area-weighted normals from the displaced triangles. Reject local
        // folds before publishing a broken silhouette or inverted tangents.
        var sums = [V3](repeating: .zero, count: points.count)
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            let area = cross(points[b].position - points[a].position, points[c].position - points[a].position)
            guard dot(area, points[a].normal + points[b].normal + points[c].normal) > 0 else {
                throw ModelingError("Displacement collapsed or inverted triangle \(i / 3). Reduce displacement or choose a gentler profile")
            }
            sums[a] += area
            sums[b] += area
            sums[c] += area
        }
        if poles {
            for start in [0, points.count - segments] {
                let end = start + segments
                let pole = sums[start..<end].reduce(V3.zero, +)
                for i in start..<end { sums[i] = pole }
            }
        }
        func join(_ a: Int, _ b: Int) {
            let sum = sums[a] + sums[b]
            sums[a] = sum
            sums[b] = sum
        }
        switch form {
        case .plane: break
        case .refine: boundary?.weld(&sums, points: points, preserveCreases: true)
        default:
            let skip = poles ? segments : 0
            for start in stride(from: skip, to: points.count - skip, by: segments + 1) {
                join(start, start + segments)
            }
            if case .torus = form {
                for i in 0...segments { join(i, i + rings * (segments + 1)) }
            }
        }
        for i in points.indices {
            let normal = normalized(sums[i])
            // Imported meshes can include unused vertices with authored normals.
            if normal == .zero, boundary != nil, points[i].normal != .zero { continue }
            guard normal != .zero else { throw ModelingError("Opposing displaced normals at vertex \(i)") }
            points[i].normal = normal
        }
    }
}

/// Keep hard edges split in the normal field. At duplicate positions along
/// chart edges a single averaged displacement prevents geometric cracks.
private struct ChartBoundary {
    let candidates: [UInt32]

    init(_ points: [Vertex], _ triangles: [UInt32]) {
        // Each neighbor of an interior manifold vertex occurs twice. Usually
        // only a few thousand chart vertices need sorting, even on a dense mesh.
        // Plain indices can cancel by chance where a vertex has two open
        // wedges (134465 ^ 134468 ^ 134481 ^ 134484 is zero), so scrambled
        // indices are summed alongside and either one marks an open vertex.
        @inline(__always) func scramble(_ x: UInt32) -> UInt32 {
            var h = x &* 0x9e37_79b9
            h ^= h >> 16
            h &*= 0x85eb_ca6b
            return h ^ h >> 13
        }
        var open = [UInt32](repeating: 0, count: points.count), mixed = open
        for i in stride(from: 0, to: triangles.count, by: 3) {
            let a = triangles[i], b = triangles[i + 1], c = triangles[i + 2]
            open[Int(a)] ^= b ^ c
            open[Int(b)] ^= c ^ a
            open[Int(c)] ^= a ^ b
            let x = scramble(a), y = scramble(b), z = scramble(c)
            mixed[Int(a)] ^= y ^ z
            mixed[Int(b)] ^= z ^ x
            mixed[Int(c)] ^= x ^ y
        }
        var edges: [UInt32] = []
        for i in open.indices where open[i] != 0 || mixed[i] != 0 { edges.append(UInt32(i)) }
        edges.sort { a, b in
            let p = points[Int(a)], q = points[Int(b)]
            for k in 0..<3 where p.position[k] != q.position[k] { return p.position[k] < q.position[k] }
            for k in 0..<3 where p.normal[k] != q.normal[k] { return p.normal[k] < q.normal[k] }
            return a < b
        }
        candidates = edges
    }

    func weld(_ values: inout [V3], points: [Vertex], preserveCreases: Bool) {
        var start = 0
        while start < candidates.count {
            let first = Int(candidates[start])
            var end = start + 1, sum = values[first]
            while end < candidates.count {
                let next = Int(candidates[end])
                if points[next].position != points[first].position ||
                    (preserveCreases && points[next].normal != points[first].normal) { break }
                sum += values[next]
                end += 1
            }
            let mean = sum / Float(end - start)
            for index in candidates[start..<end] { values[Int(index)] = mean }
            start = end
        }
    }
}
