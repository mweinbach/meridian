import Foundation

public extension Mesh {
    /// Check the rendered triangles with UV and normal seams welded by position.
    /// No repair or hole filling is performed. This is a topology and winding
    /// check, not a test for intersections between arbitrary triangles.
    @discardableResult
    func checkWatertight() throws -> MeshRepairReport {
        let r = try topologyReport()
        guard r.isSolid, r.isManifold, r.duplicateTriangles == 0, r.volume > 0 else {
            throw ModelingError("Expected a watertight outward solid. \(r.boundaryEdges) open edges, "
                + "\(r.nonManifoldEdges) nonmanifold edges, \(r.nonManifoldVertices) split vertex fans, "
                + "\(r.misorientedEdges) reversed edges, \(r.degenerateTriangles) collapsed and "
                + "\(r.duplicateTriangles) duplicate triangles. Signed volume \(r.volume).")
        }
        return r
    }

    /// Binary STL has no standard unit tag. Convert mesh-local meters to the
    /// requested units before checking topology, so rounding in the actual file
    /// cannot silently merge a thin wall or open a seam.
    func exportSTL(unit: SketchUnit = .mm) throws -> Data {
        let scale = Float(1 / unit.meters)
        let output = Mesh(deforming: self, vertices: vertices.map { v in
            var copy = v
            copy.position *= scale
            return copy
        })
        let report = try output.checkWatertight()
        var bytes = Data(repeating: 0, count: 80)
        bytes.reserveCapacity(84 + 50 * report.triangles)
        let header = "Meridian · \(unit.rawValue)".utf8
        bytes.replaceSubrange(0..<header.count, with: header)
        func word(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
        }
        func vector(_ p: V3) {
            word(p.x.bitPattern)
            word(p.y.bitPattern)
            word(p.z.bitPattern)
        }
        word(UInt32(report.triangles))
        let faces = indices, verts = output.vertices
        for i in stride(from: 0, to: faces.count, by: 3) {
            let a = verts[Int(faces[i])].position, b = verts[Int(faces[i + 1])].position, c = verts[Int(faces[i + 2])].position
            let u = D3(b) - D3(a), v = D3(c) - D3(a)
            let n = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            vector(V3(n / (n * n).sum().squareRoot()))
            vector(a)
            vector(b)
            vector(c)
            bytes.append(0)
            bytes.append(0)
        }
        return bytes
    }
}
