import Foundation

public enum MeshBooleanOperation: String, Codable, Sendable, CaseIterable {
    /// Everything in either solid.
    case union
    /// The first solid with the second removed.
    case difference
    /// Only what both solids contain.
    case intersection
}

public struct MeshBooleanStatistics: Codable, Sendable, Equatable {
    /// Triangle pairs whose bounding boxes touch.
    public var candidatePairs = 0
    /// Pairs that meet in a point or segment, and pairs in a common plane.
    public var intersectingPairs = 0, coplanarPairs = 0
    /// Source triangles that were retriangulated.
    public var cutTriangles = 0
    /// New points and edges along the intersection.
    public var intersectionPoints = 0, intersectionEdges = 0
    /// Regions classified against the other solid with one ray each.
    public var patches = 0
    /// Predicates the floating-point filter could not decide, evaluated in exact integers.
    public var exactEvaluations = 0
    /// Triangles dropped because exact points rounded onto each other.
    public var collapsedTriangles = 0
    public var trianglesFromFirst = 0, trianglesFromSecond = 0
    public var topology = MeshRepairReport()
}

public struct MeshBooleanResult: Sendable {
    public let mesh: Mesh
    /// The operand (0 or 1) each result triangle came from, for assigning materials.
    public let operand: [UInt8]
    /// The source triangle of each result triangle within its operand.
    public let sourceTriangle: [UInt32]
    /// For each result half-edge `3 * t + j`, the source triangle edge (`0...2`) it lies on, or `0xFF` when interior.
    let sourceEdge: [UInt8]
    public let statistics: MeshBooleanStatistics

    /// The result split by operand, in operand order, skipping empty parts.
    /// Together the parts are the closed result; each keeps its own vertices.
    public func parts() -> [(operand: Int, mesh: Mesh)] {
        (0..<2).compactMap { side -> (operand: Int, mesh: Mesh)? in
            var indices: [UInt32] = []
            for t in operand.indices where operand[t] == UInt8(side) { indices.append(contentsOf: mesh.indices[t * 3..<t * 3 + 3]) }
            return indices.isEmpty ? nil : (side, Mesh(vertices: mesh.vertices, indices: indices).removingUnusedVertices())
        }
    }
}

public extension Mesh {
    /// Union, difference or intersection of two closed, consistently
    /// oriented triangle meshes in a common space. Intersections are
    /// computed in exact rational arithmetic behind a floating-point filter,
    /// so coplanar faces, shared edges and vertices and touching shells are
    /// decided, not guessed. The result is closed and consistently oriented,
    /// or the call throws. UVs and shading normals are interpolated within
    /// each source triangle and the intersection curve is a hard edge.
    ///
    /// Each operand may have many shells, including nested cavities, but must
    /// not intersect itself. Shells that touch along an edge or at a vertex
    /// stay closed but meet in a non-manifold edge or point.
    func boolean(_ operation: MeshBooleanOperation, with other: Mesh) throws -> MeshBooleanResult {
        let arrangement = try MeshBooleanArrangement(self, other)
        arrangement.intersect()
        try arrangement.refine()
        try arrangement.classify()
        return try arrangement.assemble(operation)
    }

    /// Indexed vertices in first-use order, without the unreferenced ones.
    func removingUnusedVertices() -> Mesh {
        var remap = [UInt32](repeating: .max, count: vertices.count)
        var kept: [Vertex] = [], order: [UInt32] = []
        order.reserveCapacity(indices.count)
        for index in indices {
            if remap[Int(index)] == .max {
                remap[Int(index)] = UInt32(kept.count)
                kept.append(vertices[Int(index)])
            }
            order.append(remap[Int(index)])
        }
        return kept.count == vertices.count && order == indices ? self : Mesh(vertices: kept, indices: order)
    }
}
