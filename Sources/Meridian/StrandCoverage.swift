import Foundation

extension Vertex {
    /// Zero selects ordinary UV filtering for imported strips or scales
    /// outside the compact representation.
    static func encodedRepeat(_ meters: Float) -> Int16 {
        let units = (meters * 8192).rounded()
        return (1...32767).contains(units) ? Int16(units) : 0
    }
}

extension Mesh {
    /// Imported brow and lash ribbons use paired vertices along the curve.
    /// Verify the layout once at import. Ordinary hair cards, closed fibers
    /// and arbitrary hair-shaded surfaces keep their original rasterization.
    static func isStrandStrip(_ vertices: [Vertex], _ indices: [UInt32]) -> Bool {
        guard vertices.count >= 4, vertices.count.isMultiple(of: 2),
              !indices.isEmpty, indices.count.isMultiple(of: 6) else { return false }
        for i in stride(from: 0, to: vertices.count, by: 2) {
            let a = vertices[i], b = vertices[i + 1]
            guard a.uv.y == b.uv.y, a.uv.x < b.uv.x, length(b.position - a.position) <= 0.001 else { return false }
        }
        for i in stride(from: 0, to: indices.count, by: 6) {
            let a = indices[i]
            guard a.isMultiple(of: 2), indices[i + 1] == a + 1, indices[i + 5] == a + 2 else { return false }
            let left = indices[i + 2] == a + 2 && indices[i + 3] == a + 1
            let right = indices[i + 2] == a + 3 && indices[i + 3] == a
            guard (left || right) && indices[i + 4] == a + 3 else { return false }
        }
        return true
    }
}

extension Draw {
    @_spi(MeridianShaders) public var strandColumns: Int {
        material.kind == .hair && material.alphaCutoff == 0 ? mesh.topology.strandColumns : 0
    }

    /// Retain authored order within a groom. Distinct clumps composite
    /// back to front using a representative point on their animated mesh.
    @_spi(MeridianShaders) public static func strands(in draws: [Draw], forward: V3) -> [Draw] {
        func depth(_ draw: Draw) -> Float {
            let vertices = draw.mesh.vertices
            return dot(draw.transform(vertices[vertices.count / 2].position), forward)
        }
        return draws.filter { $0.strandColumns > 0 && !$0.mesh.indices.isEmpty }.sorted { depth($0) > depth($1) }
    }
}

#if canImport(MetalKit)
enum MetalLayer { case opaque, strand, whitewater, rain }

extension Draw {
    var metalLayer: MetalLayer {
        if material.isRainStreak { return .rain }
        if material.kind == .whitewater { return .whitewater }
        if strandColumns > 0 { return .strand }
        return .opaque
    }
}

extension MetalFrame {
    static func strands(in draws: [Draw], forward: V3) -> [Draw] {
        Draw.strands(in: draws, forward: forward)
    }
}
#endif
