import Foundation

private struct MeshBooleanVertexKey: Hashable {
    /// Operand in bit 0, then 0 for a source vertex, 1 on a source edge, 2 inside a source triangle.
    let kind: UInt8
    let a, b: UInt32
    let point: Int32
}

extension MeshBooleanArrangement {
    /// Collect the faces an operation keeps into one indexed mesh. Source
    /// vertices are reused as they are, so smooth shading and continuous UVs
    /// survive. A new point on a source edge is interpolated from that edge's
    /// two vertices only, which gives both neighbors the same vertex. Faces
    /// of different triangles never share a new interior vertex, so the
    /// intersection curve stays a hard edge.
    func assemble(_ operation: MeshBooleanOperation) throws -> MeshBooleanResult {
        var builder = MeshBuilder(vertices: 0, triangles: 0)
        var lookup: [MeshBooleanVertexKey: UInt32] = [:]
        var operand: [UInt8] = [], sourceTriangle: [UInt32] = [], sourceEdge: [UInt8] = []
        for side in 0..<2 {
            let state = sides[side], mesh = state.mesh, reversed = side == 1 && operation == .difference
            func keeps(_ standing: MeshBooleanStanding) -> Bool {
                switch (operation, side, standing) {
                case (.union, _, .outside), (.intersection, _, .inside), (.difference, 0, .outside), (.difference, 1, .inside): true
                case (.union, 0, .shared), (.intersection, 0, .shared), (.difference, 0, .opposed): true
                default: false
                }
            }
            func emit(_ key: MeshBooleanVertexKey, _ make: () -> Vertex) -> UInt32 {
                if let known = lookup[key] { return known }
                var vertex = make()
                if reversed { vertex.normal = -vertex.normal }
                let index = UInt32(builder.vertices.count)
                builder.vertices.append(vertex)
                lookup[key] = index
                return index
            }
            for face in 0..<state.alive.count where state.alive[face] && keeps(state.standing[face]) {
                let source = Int(state.faceSource[face])
                let v = SIMD3(mesh.indices[source * 3], mesh.indices[source * 3 + 1], mesh.indices[source * 3 + 2])
                var corner = SIMD3<UInt32>.zero
                for i in 0..<3 {
                    let point = state.faceCorners[face * 3 + i], tag = Int(state.faceTags[face * 3 + i])
                    let place = points.approximate[Int(point)]
                    if tag < 3 {
                        corner[i] = emit(MeshBooleanVertexKey(kind: UInt8(side), a: v[tag], b: 0, point: 0)) { mesh.vertices[Int(v[tag])] }
                    } else if tag < 6 {
                        let low = min(v[tag - 3], v[(tag - 2) % 3]), high = max(v[tag - 3], v[(tag - 2) % 3])
                        corner[i] = emit(MeshBooleanVertexKey(kind: UInt8(side) | 2, a: low, b: high, point: point)) {
                            let p = mesh.vertices[Int(low)], q = mesh.vertices[Int(high)]
                            let d = SIMD3<Double>(q.position) - SIMD3<Double>(p.position)
                            let t = min(1, max(0, ((place - SIMD3<Double>(p.position)) * d).sum() / (d * d).sum()))
                            return Self.blend([p, q], [1 - t, t], at: place)
                        }
                    } else {
                        corner[i] = emit(MeshBooleanVertexKey(kind: UInt8(side) | 4, a: UInt32(source), b: 0, point: point)) {
                            let p = mesh.vertices[Int(v.x)], q = mesh.vertices[Int(v.y)], r = mesh.vertices[Int(v.z)]
                            let origin = SIMD3<Double>(p.position)
                            let e1 = SIMD3<Double>(q.position) - origin, e2 = SIMD3<Double>(r.position) - origin, d = place - origin
                            let d11 = (e1 * e1).sum(), d12 = (e1 * e2).sum(), d22 = (e2 * e2).sum()
                            let b1 = (d * e1).sum(), b2 = (d * e2).sum(), determinant = d11 * d22 - d12 * d12
                            let s = max(0, (d22 * b1 - d12 * b2) / determinant), t = max(0, (d11 * b2 - d12 * b1) / determinant)
                            let scale = max(1, s + t)
                            return Self.blend([p, q, r], [1 - (s + t) / scale, s / scale, t / scale], at: place)
                        }
                    }
                }
                let t0 = state.faceTags[face * 3], t1 = state.faceTags[face * 3 + 1], t2 = state.faceTags[face * 3 + 2]
                if reversed {
                    builder.triangle(corner.x, corner.z, corner.y)
                    sourceEdge.append(contentsOf: [Self.sharedSourceEdge(t0, t2), Self.sharedSourceEdge(t2, t1), Self.sharedSourceEdge(t1, t0)])
                } else {
                    builder.triangle(corner.x, corner.y, corner.z)
                    sourceEdge.append(contentsOf: [Self.sharedSourceEdge(t0, t1), Self.sharedSourceEdge(t1, t2), Self.sharedSourceEdge(t2, t0)])
                }
                operand.append(UInt8(side))
                sourceTriangle.append(UInt32(source))
            }
        }
        return try seal(builder, operand, sourceTriangle, sourceEdge)
    }

    /// Which edge `0...2` of a source triangle contains both tagged corners, or `0xFF` when interior.
    @inline(__always) private static func sharedSourceEdge(_ ta: UInt8, _ tb: UInt8) -> UInt8 {
        if ta > 5 || tb > 5 { return 0xFF }
        for k: UInt8 in 0..<3 {
            let k1: UInt8 = k == 2 ? 0 : k + 1
            if (ta == k || ta == k1 || ta == k + 3) && (tb == k || tb == k1 || tb == k + 3) { return k }
        }
        return 0xFF
    }

    private static func blend(_ vertices: [Vertex], _ weights: [Double], at place: SIMD3<Double>) -> Vertex {
        var normal = SIMD3<Double>.zero, uv = SIMD2<Double>.zero, heaviest = 0
        for (i, vertex) in vertices.enumerated() {
            normal += SIMD3<Double>(vertex.normal) * weights[i]
            uv += SIMD2<Double>(vertex.uv) * weights[i]
            if weights[i] > weights[heaviest] { heaviest = i }
        }
        let length = (normal * normal).sum().squareRoot()
        var result = vertices[heaviest]
        result.position = V3(place)
        result.normal = length > 0 ? V3(normal / length) : vertices[heaviest].normal
        result.uv = V2(uv)
        return result
    }

    /// Rounding an exact point to floats can land it on another vertex or
    /// on the line through two others. Positions define adjacency, so drop
    /// the triangles that lost their area, splitting the neighbor across a
    /// flattened one, drop the opposite pairs that then cancel, and confirm
    /// the result is closed.
    private func seal(_ builder: MeshBuilder, _ operand: [UInt8], _ sourceTriangle: [UInt32],
                      _ sourceEdge: [UInt8]) throws -> MeshBooleanResult {
        var work = MeshRepairWork(vertices: builder.vertices, indices: builder.indices, edgeSource: sourceEdge)
        for _ in 0..<4 {
            let changes = work.degenerate + work.duplicates
            try work.removeDegenerate()
            try work.removeDuplicates(cancellingOnly: true)
            if work.degenerate + work.duplicates == changes { break }
        }
        statistics.collapsedTriangles = work.degenerate + work.duplicates
        let operand = work.source.map { operand[Int($0)] }, sourceTriangle = work.source.map { sourceTriangle[Int($0)] }
        let mesh = Mesh(vertices: work.vertices, indices: work.indices).removingUnusedVertices()
        let report = try MeshRepairTopology(mesh).report(vertexCount: mesh.vertices.count)
        guard mesh.indices.isEmpty || (report.boundaryEdges == 0 && report.isOriented) else {
            throw ModelingError("Boolean result is not closed (\(report.boundaryEdges) open edges). An operand may intersect itself. Repair it first.")
        }
        statistics.exactEvaluations = points.exactEvaluations
        statistics.topology = report
        statistics.trianglesFromFirst = operand.reduce(0) { $0 + ($1 == 0 ? 1 : 0) }
        statistics.trianglesFromSecond = operand.count - statistics.trianglesFromFirst
        return MeshBooleanResult(mesh: mesh, operand: operand, sourceTriangle: sourceTriangle,
                                 sourceEdge: work.edgeSource, statistics: statistics)
    }
}
