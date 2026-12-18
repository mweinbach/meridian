import Foundation
import Meridian

extension Catalog {
    static let retopologyCommands: [String: Operation] = [
        "retopologizeMesh": Operation("Rebuild a dense surface (a sculpt, a scan, a boolean result) as a clean cage of quads whose edge loops follow its shape, and register the result. Quads run along the principal curvature, creases and open borders become edge lines, and the result is closed wherever the source is. Reports the quads built, the irregular vertices, how far corners are from right angles and the distance to the source.", required: ["name", "source"], [
            "name": "key of the new model, or of the new shape with as shape",
            "source": "a shape, mesh or model asset, read at rest. A shape is read as its polygons, with its sharp edges and parts",
            "part": "zero-based model part. Omit to rebuild all parts as one surface: part borders become edge lines and every face keeps its part's material",
            "as": "model (default) writes a .glb with each quad as two triangles; shape registers an editable shape of kind polygons that holds the quads exactly",
            "path": "output .glb for a model, default @models/<name>.glb",
            "overwrite": "replace a differing generated file, or an existing shape of that name, default false",
            "quads": "wanted number of quads, 6...120000; the result lands within about a tenth of it",
            "edgeLength": "or the wanted quad edge in metres",
            "adaptive": "0...1, how much smaller quads get where the surface bends, default 0",
            "sharp": "keep creases, marked sharp edges and part borders as edge lines, default true. Open borders always are",
            "sharpAngle": "degrees, 3...180: an edge bent more than this is a crease, default 40",
            "symmetry": "x, y or z: keep one side of that plane through the object's origin and mirror it, with an edge loop on the plane",
            "symmetrySide": "with symmetry: positive (default) or negative, the side kept; or average, which first moves every point halfway to the mirror image of the other side, for a nearly symmetric sculpt",
            "guides": "lines the quads should run along, in object space: [{points: [[x,y,z],…], strength: 0...1 (default 1)}], at most 256",
            "density": "per vertex of the source, 0.1...10: how many times finer the quads are there. For a shape, one value per vertex of its polygons",
            "transfer": "carry the source's UVs onto the quads, each face from one source chart. Parts are carried either way. Default false",
            "unwrap": "give the result a texture layout; without it or transfer the result has no UVs. Default false"
        ])
    ]

    /// JSON schema of a retopology parameter, or nil for any other operation.
    static func retopologyParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard retopologyCommands[operation] != nil else { return nil }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func choice(_ values: [String]) -> [String: JSON] { ["type": .string("string"), "enum": .array(values.map(JSON.string))] }
        var shape: [String: JSON]
        switch name {
        case "part": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "overwrite", "sharp", "unwrap", "transfer": shape = ["type": .string("boolean")]
        case "as": shape = choice(["model", "shape"])
        case "symmetry": shape = choice(["x", "y", "z"])
        case "symmetrySide": shape = choice(QuadRemeshOptions.sides)
        case "quads": shape = number(Double(QuadRemeshOptions.quadRange.lowerBound), Double(QuadRemeshOptions.quadRange.upperBound), integer: true)
        case "edgeLength": shape = number(1e-6, 1e6)
        case "adaptive": shape = number(0, 1)
        case "sharpAngle": shape = number(3, 180)
        case "density": shape = ["type": .string("array"), "items": .object(number(0.1, 10))]
        case "guides":
            let point: [String: JSON] = ["type": .string("array"), "items": .object(["type": .string("number")]),
                                         "minItems": .integer(3), "maxItems": .integer(3)]
            let guide: [String: JSON] = ["type": .string("object"), "required": .array([.string("points")]), "properties": .object([
                "points": .object(["type": .string("array"), "items": .object(point), "minItems": .integer(2),
                                   "maxItems": .integer(QuadRemeshOptions.guidePointLimit)]),
                "strength": .object(number(0, 1))])]
            shape = ["type": .string("array"), "items": .object(guide), "maxItems": .integer(QuadRemeshOptions.guideLimit)]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

/// The reply of `retopologizeMesh`: the measurements, then what was registered.
private struct RetopologyReply: Encodable {
    let name: String
    let source: String
    let kind: String
    var path: String?
    var fileBytes: Int?
    var lower = V3.zero, upper = V3.zero
    var uv: [MeshUnwrapMetrics]?
    let report: QuadRemeshReport

    enum CodingKeys: String, CodingKey { case name, source, kind = "as", path, fileBytes, lower, upper, uv }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(source, forKey: .source)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encodeIfPresent(fileBytes, forKey: .fileBytes)
        try c.encode(lower, forKey: .lower)
        try c.encode(upper, forKey: .upper)
        try c.encodeIfPresent(uv, forKey: .uv)
        try report.encode(to: encoder)
    }
}

extension AgentSession {
    func retopologizeMesh(_ a: Arguments) throws -> any Encodable {
        do { return try retopologized(a) } catch let error as ModelingError { throw Fault(error.description) }
    }

    private func retopologized(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name"), sourceName = try a.string("source"), kind = try a.string("as", default: "model")
        guard kind == "model" || kind == "shape" else { throw Fault("as must be model or shape") }
        var options = QuadRemeshOptions(adaptive: try a.float("adaptive", default: 0), sharp: try a.bool("sharp", default: true))
        if a.fields["quads"] != nil { options.quads = try a.integer("quads", default: 0) }
        if a.fields["edgeLength"] != nil { options.edgeLength = try a.float("edgeLength", default: 0) }
        guard (options.quads == nil) != (options.edgeLength == nil) else { throw Fault("Specify quads or edgeLength, one of them") }
        let degrees = try a.float("sharpAngle", default: 40)
        guard degrees.isFinite, (3...180).contains(degrees) else { throw Fault("sharpAngle must be 3...180 degrees") }
        options.sharpAngle = degrees == 40 ? options.sharpAngle : degrees * .pi / 180
        options.symmetry = try a.optionalString("symmetry")
        options.symmetrySide = try a.optionalString("symmetrySide")
        options.transfer = try a.bool("transfer", default: false)
        options.guides = try a.patch("guides", nil) ?? []
        options.density = try a.patch("density", nil) ?? []
        let unwrap = try a.bool("unwrap", default: false)
        guard !(unwrap && options.transfer) else { throw Fault("Choose unwrap or transfer for the UVs, not both") }

        // What to rebuild, and the material of each of its parts.
        var materials: [Material] = []
        let source: PolyMesh
        if game.shapes[sourceName] != nil {
            guard a.fields["part"] == nil else { throw Fault("part is only valid for model assets") }
            source = try game.shapePolygons(sourceName)
        } else {
            let parts = try meshToolParts(a)
            source = try PolyMesh.joining(parts: parts.map(\.part.mesh))
            materials = parts.map(\.part.material)
        }
        let (mesh, report) = try source.quadRemeshedReporting(options)
        var reply = RetopologyReply(name: name, source: sourceName, kind: kind, report: report)
        (reply.lower, reply.upper) = mesh.bounds

        if kind == "shape" {
            guard a.fields["path"] == nil else { throw Fault("path goes with a model; a shape is saved in the scene") }
            guard !name.isEmpty, name != "cube", name != "sphere", game.meridianAssets[name] == nil else {
                throw Fault("Choose a nonempty key that is not used for another type of asset: \(name)")
            }
            guard try game.shapes[name] == nil || a.bool("overwrite", default: false) else {
                throw Fault("A shape named \(name) already exists; pass overwrite to replace it")
            }
            var recipe = ShapeRecipe(kind: "polygons")
            recipe.base = mesh
            if unwrap { recipe.edits = [PolyEdit(kind: "unwrap")] }
            try game.modelShape(recipe, as: name)
            if unwrap { reply.uv = [try game.shapePolygons(name).mesh().unwrapMetrics(resolution: 1024)] }
            return changed(reply)
        }
        let target = try meshToolDestination(a)
        var meshes: [(mesh: Mesh, material: Material)] = []
        for (part, piece) in try mesh.partMeshes() {
            let material = materials.indices.contains(part) ? materials[part] : Material()
            guard unwrap else {
                meshes.append((piece, material))
                continue
            }
            let flat = try piece.uvUnwrapped()
            reply.uv = (reply.uv ?? []) + [flat.metrics]
            meshes.append((flat.mesh, material))
        }
        let output = try game.registerMeshParts(meshes, as: target.key, path: target.path, assetRoot: root) { data in
            try writeOutputs([target.path: data], overwrite: target.overwrite)
        }
        reply.path = target.path
        reply.fileBytes = output.bytes
        return changed(reply)
    }
}
