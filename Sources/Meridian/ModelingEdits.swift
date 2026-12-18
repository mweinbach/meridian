import Foundation

public extension Mesh {
    /// Combine in array order, retaining separate UV charts and hard edges.
    /// Bake each part into a common space with `transformed` before merging.
    static func merged(_ meshes: [Mesh]) throws -> Mesh {
        guard let first = meshes.first else { throw ModelingError("No meshes to merge") }
        if meshes.count == 1 { return first }
        let count = meshes.reduce(0) { $0 + $1.vertices.count }
        guard count <= Int(UInt32.max) else { throw ModelingError("Too many vertices to merge") }
        var result = MeshBuilder(vertices: count, triangles: meshes.reduce(0) { $0 + $1.indices.count / 3 })
        for mesh in meshes {
            let base = UInt32(result.vertices.count)
            result.vertices.append(contentsOf: mesh.vertices)
            for i in mesh.indices { result.indices.append(base + i) }
        }
        return result.build()
    }

    /// Bake scale, roll (+Z), pitch (+X), yaw (-Y, as in Draw), then translation.
    /// Angles are radians. Reflections reverse the triangle winding; normals are
    /// transformed by the inverse transpose, even under nonuniform scale.
    func transformed(translation: V3 = .zero, scale: V3 = V3(repeating: 1),
                     yaw: Float = 0, pitch: Float = 0, roll: Float = 0) throws -> Mesh {
        guard yaw.isFinite, pitch.isFinite, roll.isFinite, dot(translation, translation).isFinite,
              (0..<3).allSatisfy({ (1e-9...1e9).contains(abs(scale[$0])) }) else {
            throw ModelingError("Expected a finite transform with scale magnitudes in 1e-9...1e9")
        }
        let mesh = applyingTransform(scale: scale, pitch: pitch, roll: roll, yaw: yaw, translation: translation)
        guard mesh.radius.isFinite else { throw ModelingError("Transform exceeds mesh bounds") }
        return mesh
    }

    enum NormalMode: Sendable {
        /// Unshare every triangle corner, retaining the original UVs.
        case flat
        /// Smooth only across shared render indices; keep authored splits.
        case perVertex
        /// Smooth even across UV seams and hard edges at identical positions.
        case smooth
    }

    /// Angle-weighted smoothing avoids bias from a face's choice of diagonal.
    /// Reject collapsed faces and cancelling sums rather than emitting zero normals.
    func recalculatingNormals(_ mode: NormalMode = .smooth) throws -> Mesh {
        guard mode != .flat || indices.count <= Int(UInt32.max) else {
            throw ModelingError("Too many vertices to flatten")
        }
        var result: [Vertex] = []
        if mode == .flat { result.reserveCapacity(indices.count) }
        var byPosition: [V3: V3] = [:]
        var byIndex = [V3](repeating: .zero, count: mode == .perVertex ? vertices.count : 0)
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = D3(vertices[Int(indices[i])].position)
            let b = D3(vertices[Int(indices[i + 1])].position)
            let c = D3(vertices[Int(indices[i + 2])].position)
            let u = b - a, v = c - a
            let area = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            let magnitude = (area.x * area.x + area.y * area.y + area.z * area.z).squareRoot()
            guard magnitude > 0, magnitude.isFinite else { throw ModelingError("Degenerate triangle") }
            let normal = V3(area / magnitude)
            for j in 0..<3 {
                let index = Int(indices[i + j])
                var vertex = vertices[index]
                if mode == .flat {
                    vertex.normal = normal
                    result.append(vertex)
                } else {
                    let x = j == 0 ? u : j == 1 ? v - u : -v
                    let y = j == 0 ? v : j == 1 ? -u : u - v
                    let angle = atan2(magnitude, x.x * y.x + x.y * y.y + x.z * y.z)
                    let weighted = normal * Float(angle)
                    if mode == .smooth { byPosition[vertex.position, default: .zero] += weighted }
                    else { byIndex[index] += weighted }
                }
            }
        }
        if mode == .flat { return Mesh(vertices: result, indices: Array(0..<UInt32(result.count))) }
        result = vertices
        for i in vertices.indices {
            let sum = mode == .smooth ? byPosition[vertices[i].position] : byIndex[i]
            guard let sum else { continue }
            result[i].normal = normalized(sum)
        }
        guard indices.allSatisfy({ result[Int($0)].normal != .zero }) else {
            throw ModelingError("Opposing faces cancel; use flat normals or split the mesh")
        }
        return Mesh(vertices: result, indices: indices)
    }

    /// Uniform 1-to-4 linear subdivision with indexed edges and separate UV charts.
    /// Up to 11 levels and the same geometry budget as a generated GLB.
    func subdivided(levels: Int = 1) throws -> Mesh {
        if levels == 0 { return self }
        return try TriangleSubdivision(self, levels: levels, triangleBudget: DenseMeshRecipe.maximumTriangles)
            .tessellate().build()
    }

    /// Wavefront OBJ geometry, using positive 1-based indices and bottom-origin V.
    /// A zero normal is left unreferenced so importers can compute the face normal.
    func exportOBJ() -> String {
        var text = ""
        text.reserveCapacity(vertices.count * 80 + indices.count * 12)
        for vertex in vertices {
            let p = vertex.position
            text += "v \(p.x) \(p.y) \(p.z)\n"
        }
        for vertex in vertices { text += "vt \(vertex.uv.x) \(1 - vertex.uv.y)\n" }
        var firstMissing = vertices.count, remap: [Int] = []
        var count = 0
        for (i, vertex) in vertices.enumerated() {
            let n = vertex.normal
            if n != .zero {
                text += "vn \(n.x) \(n.y) \(n.z)\n"
                count += 1
            } else if firstMissing == vertices.count {
                firstMissing = i
                remap.reserveCapacity(vertices.count - i)
            }
            if i >= firstMissing { remap.append(n == .zero ? 0 : count) }
        }
        for i in stride(from: 0, to: indices.count, by: 3) {
            text += "f"
            for j in i..<(i + 3) {
                let k = Int(indices[j]), number = String(k + 1)
                let normal = k < firstMissing ? k + 1 : remap[k - firstMissing]
                text += " \(number)/\(number)"
                if normal != 0 { text += "/" + (normal == k + 1 ? number : String(normal)) }
            }
            text += "\n"
        }
        return text
    }
}

extension Mesh {
    /// Fast path for already validated scene transforms.
    func applyingTransform(scale: V3, pitch: Float, roll: Float, yaw: Float = 0, translation: V3 = .zero) -> Mesh {
        if scale == V3(repeating: 1), pitch == 0, roll == 0, yaw == 0, translation == .zero { return self }
        let cx = cosf(pitch), sx = sinf(pitch), cy = cosf(yaw), sy = sinf(yaw), cz = cosf(roll), sz = sinf(roll)
        func rotate(_ p: V3) -> V3 {
            let x = p.x * cz - p.y * sz, y = p.x * sz + p.y * cz
            let z = y * sx + p.z * cx
            return V3(x * cy - z * sy, y * cx - p.z * sx, x * sy + z * cy)
        }
        let inverse = 1 / scale
        var transformed = vertices.map { vertex in
            var result = vertex
            result.position = rotate(vertex.position * scale) + translation
            result.normal = normalized(rotate(vertex.normal * inverse))
            return result
        }
        let columns = topology.strandColumns
        if columns > 0, scale != V3(repeating: 1) {
            for i in stride(from: 0, to: vertices.count, by: columns) where vertices[i].strandRepeat > 0 {
                let a = vertices[i], b = vertices[i+columns-1]
                let tangent = normalized(cross(a.normal+b.normal, b.position-a.position))
                let meters = Float(a.strandRepeat) / 8192 * length(tangent * scale)
                let span = Vertex.encodedRepeat(meters)
                for j in i..<(i+columns) { transformed[j].strandRepeat = span }
            }
        }
        let result: Mesh
        if (scale.x < 0) != ((scale.y < 0) != (scale.z < 0)) {
            var faces = indices
            for i in stride(from: 0, to: faces.count, by: 3) { faces.swapAt(i + 1, i + 2) }
            // Turning a triangle over trades its first side for its third.
            let sides = topology.polygonEdges?.map { ($0 & 2) | ($0 & 1) << 2 | ($0 & 4) >> 2 }
            result = Mesh(vertices: transformed, indices: faces, strandColumns: 0, polygonEdges: sides)
        } else {
            result = Mesh(deforming: self, vertices: transformed)
        }
        return result.carryingDetail(from: self, stretch: max(abs(scale.x), abs(scale.y), abs(scale.z)),
                                     position: { rotate($0 * scale) + translation }) {
            $0.applyingTransform(scale: scale, pitch: pitch, roll: roll, yaw: yaw, translation: translation)
        }
    }
}
