import Foundation

extension SkinBinding {
    /// The binding re-indexed for a cage whose topology changed. Each new
    /// vertex takes the weights and key offsets of the closest point on the
    /// old cage, interpolated across that triangle, so a loop cut or bevel
    /// keeps its skinning. Geometry far from the old surface, such as a
    /// boolean operand, inherits from the nearest old surface point.
    func transferred(from old: PolyMesh, to cage: PolyMesh, skeleton: Skeleton) -> SkinBinding {
        let grid = TriangleGrid(old)
        let hits = cage.positions.map { grid.closest(to: $0) }
        func corners(_ v: Int) -> [(vertex: Int, weight: Float)] {
            guard let hit = hits[v] else { return [] }
            let t = grid.triangles[hit.triangle]
            return [(Int(t.x), hit.weights.x), (Int(t.y), hit.weights.y), (Int(t.z), hit.weights.z)].filter { $0.1 > 0 }
        }
        let source = WeightTable(weights, skeleton: skeleton, count: old.vertexCount)
        var table = WeightTable(joints: source.joints, count: cage.vertexCount)
        for v in 0..<cage.vertexCount {
            for (from, share) in corners(v) {
                for j in source.joints.indices where source[from, j] > 0 { table[v, j] += source[from, j] * share }
            }
            table.limit(v, to: SkinBinding.maximumInfluences)
            table.normalize(v)
        }
        var result = self
        result.vertices = cage.vertexCount
        result.weights = table.groups
        result.keys = keys?.map { key in
            var dense = [V3](repeating: .zero, count: old.vertexCount)
            for (v, offset) in zip(key.vertices, key.offsets) { dense[v] = offset }
            var moved = key
            moved.vertices = []
            moved.offsets = []
            for v in 0..<cage.vertexCount {
                let offset = corners(v).reduce(V3.zero) { $0 + dense[$1.vertex] * $1.weight }
                guard offset != .zero else { continue }
                moved.vertices.append(v)
                moved.offsets.append(offset)
            }
            return moved
        }
        return result
    }
}
