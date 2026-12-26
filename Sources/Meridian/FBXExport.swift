import Foundation

public extension Game {
    /// ASCII FBX 7.4 snapshot. Draws are already posed by the animation,
    /// hierarchy and simulation. Retain the remaining TRS on each mesh node.
    func exportFBX(root: String? = nil) throws -> Data {
        if let root, entities[root] == nil { throw ModelingError("No FBX subtree named \(root)") }
        let copy = try fork()
        var writer = FBXSnapshot()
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

private struct FBXSnapshot {
    var objects = "", links = ""
    var count = 0, corners = 0

    mutating func append(_ draw: Draw, origin: D3, name: String) throws {
        let mesh = draw.mesh, vertices = mesh.vertices
        corners += max(vertices.count, mesh.indexCount)
        guard corners <= 8_388_608 else { throw ModelingError("FBX snapshot exceeds 8M corners. Select a smaller subtree.") }
        let title = String(name.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" })
        let geometry = 1000 + count * 3, model = geometry + 1, material = geometry + 2
        count += 1
        let t = origin + D3(draw.offset), s = draw.scale, color = draw.material.color
        let rotation = -draw.yaw * (180 / Float.pi)
        let values = vertices.flatMap { [$0.position.x, $0.position.y, $0.position.z] }
        let normals = vertices.flatMap { [$0.normal.x, $0.normal.y, $0.normal.z] }
        let uv = vertices.flatMap { [$0.uv.x, 1 - $0.uv.y] }
        let indices = mesh.indices.enumerated().map { $0.offset % 3 == 2 ? -Int($0.element) - 1 : Int($0.element) }
        func array<T>(_ a: [T]) -> String { "*\(a.count) {\n            a: \(a.map { String(describing: $0) }.joined(separator: ","))\n        }" }
        objects += """
            Geometry: \(geometry), "Geometry::\(title)", "Mesh" {
                GeometryVersion: 124
                Vertices: \(array(values))
                PolygonVertexIndex: \(array(indices))
                LayerElementNormal: 0 {
                    Version: 101
                    Name: ""
                    MappingInformationType: "ByVertice"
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
            Material: \(material), "Material::\(title)", "" {
                Version: 102
                ShadingModel: "phong"
                MultiLayer: 0
                Properties70:  {
                    P: "DiffuseColor", "Color", "", "A",\(color.x),\(color.y),\(color.z)
                    P: "DiffuseFactor", "Number", "", "A",1
                    P: "Shininess", "Number", "", "A",\(100 * (1 - draw.material.roughness))
                    P: "Metalness", "Number", "", "A",\(draw.material.metallic)
                    P: "Roughness", "Number", "", "A",\(draw.material.roughness)
                }
            }

        """
        links += "    C: \"OO\",\(model),0\n    C: \"OO\",\(geometry),\(model)\n    C: \"OO\",\(material),\(model)\n"
    }

    func finish() throws -> Data {
        guard count > 0 else { throw ModelingError("FBX needs a visible polygon mesh") }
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
            Count: \(count * 3)
            ObjectType: "Model" { Count: \(count) }
            ObjectType: "Geometry" { Count: \(count) }
            ObjectType: "Material" { Count: \(count) }
        }
        Objects:  {
        \(objects)}
        Connections:  {
        \(links)}

        """
        return Data(result.utf8)
    }
}
