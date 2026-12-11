import Foundation

/// Split each source triangle directly into a triangular grid. The edge
/// dictionary only sees the original topology, even after eleven levels.
/// A chart split gets separate indices and independently interpolated UVs.
struct TriangleSubdivision: Sendable {
    let source: Mesh
    let divisions, vertices, triangles: Int
    private let edgeStarts: [UInt32]

    init(_ source: Mesh, levels: Int, triangleBudget: Int) throws {
        guard (0...11).contains(levels), source.indices.count / 3 <= triangleBudget >> (levels * 2) else {
            throw ModelingError("Use 0...11 levels within the budget of \(triangleBudget) triangles")
        }
        self.source = source
        let steps = 1 << levels
        divisions = steps
        let faces = source.indices.count / 3
        triangles = faces * steps * steps
        // Each n-by-n triangular patch has (n−1)(n−2)/2 interior points.
        var count = source.vertices.count + faces * (steps - 1) * (steps - 2) / 2
        guard count <= 8_388_608 else { throw ModelingError("Refinement exceeds 8388608 vertices") }
        if steps == 1 {
            vertices = count
            edgeStarts = []
            return
        }
        var known: [UInt64: UInt32] = [:], edges: [UInt32] = []
        edges.reserveCapacity(source.indices.count)
        known.reserveCapacity(min(source.indices.count / 2, (8_388_608 - count) / (steps - 1)))
        for i in source.indices.indices {
            let a = source.indices[i], b = source.indices[Self.next(i)]
            let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let start = known[key] {
                edges.append(start)
            } else {
                count += steps - 1
                guard count <= 8_388_608 else { throw ModelingError("Refinement exceeds 8388608 vertices") }
                let start = UInt32(source.vertices.count + known.count * (steps - 1))
                known[key] = start
                edges.append(start)
            }
        }
        vertices = count
        edgeStarts = edges
    }

    private static func next(_ i: Int) -> Int { i % 3 == 2 ? i - 2 : i + 1 }

    /// Area-equivalent texel footprint for an irregular UV chart. Scale
    /// by twice the triangle area so a regularly split square grid agrees
    /// with the corresponding parametric height field.
    func footprint(_ texels: V2) throws -> Float {
        var area = 0.0
        for i in stride(from: 0, to: source.indices.count, by: 3) {
            let a = SIMD2<Double>(source.vertices[Int(source.indices[i])].uv)
            let b = SIMD2<Double>(source.vertices[Int(source.indices[i + 1])].uv) - a
            let c = SIMD2<Double>(source.vertices[Int(source.indices[i + 2])].uv) - a
            area += abs(b.x * c.y - c.x * b.y)
        }
        guard area > 0, area.isFinite else { throw ModelingError("Displacement needs nonzero UV area on the source") }
        return Float(sqrt(area * Double(texels.x) * Double(texels.y) / Double(triangles)))
    }

    func tessellate() -> MeshBuilder {
        let n = divisions
        if n == 1 {
            var result = MeshBuilder(vertices: 0, triangles: 0)
            result.vertices = source.vertices
            result.indices = source.indices
            return result
        }
        var result = MeshBuilder(vertices: vertices, triangles: triangles)
        result.vertices.append(contentsOf: source.vertices)
        // Install each edge once, from the lower index to the higher one.
        // Binary fractions give identical positions on reversed split edges.
        let inverse = 1 / Float(n)
        for i in source.indices.indices where Int(edgeStarts[i]) == result.vertices.count {
            let one = source.indices[i], two = source.indices[Self.next(i)]
            let a = source.vertices[Int(min(one, two))], b = source.vertices[Int(max(one, two))]
            for k in 1..<n {
                let u = Float(n - k) * inverse, v = Float(k) * inverse
                result.vertices.append(Vertex(position: a.position * u + b.position * v,
                                              normal: normalized(a.normal * u + b.normal * v), uv: a.uv * u + b.uv * v))
            }
        }
        func onEdge(_ edge: Int, _ step: Int) -> UInt32 {
            let a = source.indices[edge], b = source.indices[Self.next(edge)]
            if step == 0 { return a }
            if step == n { return b }
            return edgeStarts[edge] + UInt32((a < b ? step : n - step) - 1)
        }
        var above = [UInt32](repeating: 0, count: n + 1), row = above
        for face in stride(from: 0, to: source.indices.count, by: 3) {
            let a = source.vertices[Int(source.indices[face])]
            let b = source.vertices[Int(source.indices[face + 1])]
            let c = source.vertices[Int(source.indices[face + 2])]
            above[0] = source.indices[face]
            for i in 1...n {
                row[0] = onEdge(face, i)
                for j in 1...i {
                    if i == n { row[j] = onEdge(face + 1, j) }
                    else if j == i { row[j] = onEdge(face + 2, n - i) }
                    else {
                        let u = Float(n - i) * inverse, v = Float(i - j) * inverse, w = Float(j) * inverse
                        row[j] = UInt32(result.vertices.count)
                        result.vertices.append(Vertex(position: a.position * u + b.position * v + c.position * w,
                                                      normal: normalized(a.normal * u + b.normal * v + c.normal * w),
                                                      uv: a.uv * u + b.uv * v + c.uv * w))
                    }
                    result.triangle(above[j - 1], row[j - 1], row[j])
                    if j < i { result.triangle(above[j - 1], row[j], above[j]) }
                }
                swap(&above, &row)
            }
        }
        return result
    }
}
