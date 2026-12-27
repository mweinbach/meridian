import Foundation

public extension Game {
    /// ASCII FBX 7.4 snapshot. Draws are already posed by the animation,
    /// hierarchy and simulation. Retain the remaining TRS on each mesh node.
    func exportFBX(root: String? = nil) throws -> Data {
        if let root, entities[root] == nil { throw ModelingError("No FBX subtree named \(root)") }
        let copy = try fork()
        let writer = FBXWriter()
        for id in copy.exportOrder(root: root) {
            guard let world = copy.presentedEntity(id), world.hidden != true, world.camera == nil else { continue }
            for (index, draw) in copy.draws(for: world, eye: world.position).enumerated() where draw.mesh.indexCount > 0 {
                try Task.checkCancellation()
                try writer.append(draw, origin: world.position, name: "\(id)_\(index)")
            }
        }
        return try writer.finish()
    }
}

/// Both export modes use the same ASCII file, mesh and material encoding.
final class FBXWriter {
    var objects = "", links = ""
    var warnings = Set<String>()
    var textures: [ObjectIdentifier: Int] = [:]
    var shapeBudget = 8_388_608
    private var counts: [String: Int] = [:]
    private var next = 1000, corners = 0

    func allocate(_ type: String) -> Int {
        counts[type, default: 0] += 1
        defer { next += 1 }
        return next
    }

    func connect(_ source: Int, _ destination: Int, _ property: String? = nil) {
        if let property { links += "    C: \"OP\",\(source),\(destination),\"\(property)\"\n" }
        else { links += "    C: \"OO\",\(source),\(destination)\n" }
    }

    func array<T>(_ a: [T]) -> String {
        "*\(a.count) {\n            a: \(a.map { String(describing: $0) }.joined(separator: ","))\n        }"
    }

    func append(_ draw: Draw, origin: D3, name: String) throws {
        let title = String(name.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" })
        let model = allocate("Model")
        let t = origin + D3(draw.offset), s = draw.scale
        let rotation = -draw.yaw * (180 / Float.pi)
        objects += """
            Model: \(model), "Model::\(title)", "Mesh" {
                Version: 232
                Properties70:  {
                    P: "Lcl Translation", "Lcl Translation", "", "A",\(t.x),\(t.y),\(t.z)
                    P: "Lcl Rotation", "Lcl Rotation", "", "A",0,\(rotation),0
                    P: "Lcl Scaling", "Lcl Scaling", "", "A",\(s.x),\(s.y),\(s.z)
                }
                Shading: T
                Culling: "CullingOff"
            }

        """
        connect(model, 0)
        _ = try surface(model, title: title, vertices: draw.mesh.vertices, triangles: draw.mesh.indices, look: draw.material)
    }

    func surface(_ model: Int, title: String, vertices: [Vertex], triangles: [UInt32], look: Material,
                 vertexNormals: Bool = true) throws
        -> (geometry: Int, material: Int) {
        corners += max(vertices.count, triangles.count)
        guard corners <= 8_388_608 else { throw ModelingError("FBX exceeds 8M corners. Select a smaller subtree.") }
        let geometry = allocate("Geometry"), material = allocate("Material"), color = look.color
        let values = vertices.flatMap { [$0.position.x, $0.position.y, $0.position.z] }
        var normals: [Float] = []
        if vertexNormals {
            normals = vertices.flatMap { [$0.normal.x, $0.normal.y, $0.normal.z] }
        } else {
            for i in stride(from: 0, to: triangles.count, by: 3) {
                let p = vertices[Int(triangles[i])].position
                let ab = vertices[Int(triangles[i + 1])].position - p
                let ac = vertices[Int(triangles[i + 2])].position - p
                let n = normalized(cross(ab, ac))
                for _ in 0..<3 { normals += [n.x, n.y, n.z] }
            }
        }
        let uv = vertices.flatMap { [$0.uv.x, 1 - $0.uv.y] }
        let indices = triangles.enumerated().map { $0.offset % 3 == 2 ? -Int($0.element) - 1 : Int($0.element) }
        objects += """
            Geometry: \(geometry), "Geometry::\(title)", "Mesh" {
                GeometryVersion: 124
                Vertices: \(array(values))
                PolygonVertexIndex: \(array(indices))
                LayerElementNormal: 0 {
                    Version: 101
                    Name: ""
                    MappingInformationType: "\(vertexNormals ? "ByVertice" : "ByPolygonVertex")"
                    ReferenceInformationType: "Direct"
                    Normals: \(array(normals))
                }
                LayerElementUV: 0 {
                    Version: 101
                    Name: "UVMap"
                    MappingInformationType: "ByVertice"
                    ReferenceInformationType: "Direct"
                    UV: \(array(uv))
                }
                LayerElementMaterial: 0 {
                    Version: 101
                    Name: ""
                    MappingInformationType: "AllSame"
                    ReferenceInformationType: "IndexToDirect"
                    Materials: *1 { a: 0 }
                }
                Layer: 0 {
                    Version: 100
                    LayerElement: { Type: "LayerElementNormal" TypedIndex: 0 }
                    LayerElement: { Type: "LayerElementUV" TypedIndex: 0 }
                    LayerElement: { Type: "LayerElementMaterial" TypedIndex: 0 }
                }
            }
            Material: \(material), "Material::\(title)", "" {
                Version: 102
                ShadingModel: "phong"
                MultiLayer: 0
                Properties70:  {
                    P: "DiffuseColor", "Color", "", "A",\(color.x),\(color.y),\(color.z)
                    P: "DiffuseFactor", "Number", "", "A",1
                    P: "Shininess", "Number", "", "A",\(100 * (1 - look.roughness))
                    P: "Metalness", "Number", "", "A",\(look.metallic)
                    P: "Roughness", "Number", "", "A",\(look.roughness)
                }
            }

        """
        connect(geometry, model)
        connect(material, model)
        return (geometry, material)
    }

    func finish() throws -> Data {
        guard counts["Material"] != nil else { throw ModelingError("FBX needs a visible polygon mesh") }
        guard objects.utf8.count + links.utf8.count < 511 << 20 else {
            throw ModelingError("FBX exceeds the 512 MiB import limit. Select a smaller subtree or fewer takes.")
        }
        let definitions = counts.keys.sorted().map { "    ObjectType: \"\($0)\" { Count: \(counts[$0]!) }" }.joined(separator: "\n")
        let result = """
        ; FBX 7.4.0 project file
        FBXHeaderExtension:  {
            FBXHeaderVersion: 1003
            FBXVersion: 7400
            Creator: "Meridian"
        }
        GlobalSettings:  {
            Version: 1000
            Properties70:  {
                P: "UpAxis", "int", "Integer", "",1
                P: "UpAxisSign", "int", "Integer", "",1
                P: "FrontAxis", "int", "Integer", "",2
                P: "FrontAxisSign", "int", "Integer", "",1
                P: "CoordAxis", "int", "Integer", "",0
                P: "CoordAxisSign", "int", "Integer", "",1
                P: "UnitScaleFactor", "double", "Number", "",100
                P: "OriginalUnitScaleFactor", "double", "Number", "",100
            }
        }
        Definitions:  {
            Version: 100
            Count: \(next - 1000)
        \(definitions)
        }
        Objects:  {
        \(objects)}
        Connections:  {
        \(links)}

        """
        return Data(result.utf8)
    }
}
