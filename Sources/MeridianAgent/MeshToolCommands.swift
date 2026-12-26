import Foundation
import Meridian

extension Catalog {
    private static let output = [
        "name": "new model key for put.mesh",
        "path": "output .glb, default @models/<name>.glb", "overwrite": "replace a differing generated file"
    ]
    private static let input = [
        "source": "a shape, mesh or model asset, read at rest",
        "part": "zero-based model part. Omit to process every part on its own and keep each material"
    ]

    static let meshToolCommands: [String: Operation] = [
        "inspectMesh": Operation("Report whether a mesh is a valid solid and how good its texture layout is: closedness, orientation, manifoldness, shells, area, volume, and UV distortion, overlap and coverage.", required: ["source"], [
            "source": "a shape, mesh or model asset, read at rest",
            "part": "zero-based model part. Omit to report every part",
            "merge": "report all parts as one mesh, as a solid split by material needs, default false",
            "resolution": "texture width in texels for the UV overlap and coverage estimate, 16...16384, default 1024"
        ]),
        "repairMesh": Operation("Make a mesh a valid surface and register the result as a model: weld near vertices, drop degenerate and duplicate faces, unify orientation, fill holes. Reports topology before and after, including non-manifold edges and vertices, which are counted but left as they are.", required: ["name", "source"], input.merging(output) { a, _ in a }.merging([
            "weldDistance": "merge positions within this many metres, 0...1000000, default 0 joins only identical positions",
            "removeDegenerate": "drop zero-area faces without leaving T-junctions, default true",
            "removeDuplicates": "drop repeated faces and cancelling pairs, default true",
            "orient": "wind every shell consistently, outward when closed, default true",
            "fillHoles": "close boundary loops of at most this many edges, 0 leaves holes open, default 4096"
        ]) { a, _ in a }),
        "decimateMesh": Operation("Reduce a mesh by quadric-error edge collapse and register the result as a model. Boundaries, UV seams and hard edges are kept; faces never flip and the surface stays manifold. UVs and normals are carried.", required: ["name", "source"], input.merging(output) { a, _ in a }.merging([
            "triangles": "stop at this many triangles in total, shared between parts by size",
            "ratio": "or the fraction of triangles to keep, above 0 and at most 1",
            "maximumError": "never move the surface by more than this root-mean-square distance in metres. Alone, reduces as far as the bound allows",
            "sharpAngle": "also keep edges whose faces meet at more than this many degrees, 0...180",
            "lockBoundaries": "keep every boundary vertex in place, default false"
        ]) { a, _ in a }),
        "unwrapMesh": Operation("Chart and pack texture coordinates. Animated models and editable model stacks keep all parts and animation in a scene recipe without a static GLB. Reports distortion, overlap and coverage.", required: ["name", "source"], input.merging(output) { a, _ in a }.merging([
            "method": "charts (default) grows charts and splits any that stretch, angle cuts creases, seams cuts only the listed edges",
            "seams": "edges to cut as [vertex, vertex] index pairs into one part, honored by every method",
            "seamSelect": "edges to cut chosen by a PolySelector with element edge on one part's welded polygons, added to seams",
            "angle": "degrees, 0...180, default 60: the crease angle for angle, or how far a face may lean from its chart for charts",
            "maximumStretch": "charts only: split a chart whose root-mean-square texture stretch exceeds this, 1...1000, default 1.15",
            "relax": "rounds of as-rigid-as-possible relaxation, 0...1000, default 0. Evens out texel density at some cost in angles",
            "resolution": "texture width in texels, 16...16384, default 1024",
            "margin": "texels between charts, 0...resolution/4, default 4"
        ]) { a, _ in a }),
        "booleanMesh": Operation("Union, difference or intersection of two closed meshes, computed exactly, registered as a model. The result is closed and consistently oriented or the command fails. UVs and normals survive on both sides and the cut is a hard edge. The model has one part per operand so each keeps its material.", required: ["name", "operation", "a", "b"], output.merging([
            "operation": "union, difference (a minus b) or intersection",
            "a": "first solid: a shape, mesh or model asset. Model parts are merged",
            "b": "second solid, placed in the first solid's space by position, scale, yaw, pitch and roll",
            "aPart": "use one part of model a", "bPart": "use one part of model b",
            "position": "translation of b in metres, default [0,0,0]", "scale": "scale of b, default [1,1,1]",
            "yaw": "rotation of b about -Y in radians", "pitch": "rotation of b about +X in radians", "roll": "rotation of b about +Z in radians",
            "merge": "write one part instead of one per operand, default false"
        ]) { a, _ in a })
    ]

    /// JSON schema of a mesh tool parameter, or nil for any other operation.
    static func meshToolParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard meshToolCommands[operation] != nil else { return nil }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func vector(_ count: Int, _ item: [String: JSON]) -> [String: JSON] {
            ["type": .string("array"), "items": .object(item), "minItems": .integer(count), "maxItems": .integer(count)]
        }
        var shape: [String: JSON]
        switch name {
        case "part", "aPart", "bPart": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "overwrite", "removeDegenerate", "removeDuplicates", "orient", "lockBoundaries", "merge": shape = ["type": .string("boolean")]
        case "weldDistance", "maximumError": shape = number(0, 1e6)
        case "fillHoles": shape = number(0, 1e6, integer: true)
        case "triangles": shape = number(0, Double(Int32.max), integer: true)
        case "ratio": shape = ["type": .string("number"), "exclusiveMinimum": .integer(0), "maximum": .integer(1)]
        case "sharpAngle", "angle": shape = number(0, 180)
        case "maximumStretch": shape = number(1, 1000)
        case "relax": shape = number(0, 1000, integer: true)
        case "resolution": shape = number(16, 16384, integer: true)
        case "margin": shape = number(0, 4096, integer: true)
        case "method": shape = ["type": .string("string"), "enum": .array(MeshUnwrapOptions.Method.allCases.map { .string($0.rawValue) })]
        case "operation": shape = ["type": .string("string"), "enum": .array(MeshBooleanOperation.allCases.map { .string($0.rawValue) })]
        case "seams": shape = ["type": .string("array"), "items": .object(vector(2, ["type": .string("integer"), "minimum": .integer(0)]))]
        case "seamSelect": shape = ["type": .string("object")]
        case "position", "scale": shape = vector(3, ["type": .string("number")])
        case "yaw", "pitch", "roll": shape = ["type": .string("number")]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

private struct MeshToolPart: Encodable {
    let index: Int
    var material: String?
    var vertices = 0, triangles = 0
    var topology: MeshRepairReport?
    var before: MeshRepairReport?
    var uv: MeshUnwrapMetrics?
    var weldedVertices, removedDegenerate, removedDuplicates, flippedTriangles, filledHoles, addedTriangles: Int?
    var trianglesBefore, collapses: Int?
    var error: Float?
    var reachedTarget: Bool?
}

private struct MeshToolReport: Encodable {
    let name: String
    var path: String?
    var source: String?
    var operation: String?
    var parts: [MeshToolPart] = []
    var vertices = 0, triangles = 0
    var fileBytes: Int?
    var lower, upper: V3?
    var boolean: MeshBooleanStatistics?
}

extension AgentSession {
    func meshTool(_ operation: String, _ a: Arguments) throws -> any Encodable {
        do {
            switch operation {
            case "inspectMesh": return try inspectMesh(a)
            case "repairMesh": return try repairMesh(a)
            case "decimateMesh": return try decimateMesh(a)
            case "unwrapMesh": return try unwrapMesh(a)
            default: return try booleanMesh(a)
            }
        } catch let error as ModelingError { throw Fault(error.description) }
    }

    /// The parts a tool reads: one named part, or all of them.
    func parts(_ a: Arguments, source: String = "source", part: String = "part") throws -> [(index: Int, part: Model.Part)] {
        let name = try a.string(source)
        if let model = game.model(name) {
            guard a.fields[part] != nil else { return model.parts.enumerated().map { ($0.offset, $0.element) } }
            let index = try a.integer(part, default: 0)
            guard model.parts.indices.contains(index) else { throw Fault("\(part) must be in 0..<\(model.parts.count)") }
            return [(index, model.parts[index])]
        }
        if let carried = game.sculptBackedParts(name) {
            guard a.fields[part] != nil else { return carried.enumerated().map { ($0.offset, $0.element) } }
            let index = try a.integer(part, default: 0)
            guard carried.indices.contains(index) else { throw Fault("\(part) must be in 0..<\(carried.count)") }
            return [(index, carried[index])]
        }
        guard let mesh = game.mesh(name) else { throw Fault("No mesh named \(name)", code: "notFound") }
        guard a.fields[part] == nil else { throw Fault("\(part) is only valid for model assets") }
        return [(0, Model.Part(mesh: mesh, material: Material()))]
    }

    /// The same two for mesh tools kept in other files.
    func meshToolParts(_ a: Arguments) throws -> [(index: Int, part: Model.Part)] { try parts(a) }
    func meshToolDestination(_ a: Arguments) throws -> (key: String, path: String, overwrite: Bool) { try destination(a) }

    func destination(_ a: Arguments) throws -> (key: String, path: String, overwrite: Bool) {
        let key = try a.string("name")
        try checkKey(key, kind: "model")
        let path = try expanded(a.string("path", default: "@models/" + key + ".glb"))
        guard path.lowercased().hasSuffix(".glb") else { throw Fault("Expected a .glb path") }
        _ = try SceneAsset.resolve(path, root: root)
        guard !game.meridianAssets.contains(where: { $0.key != key && $0.value.path == path }) else {
            throw Fault("Choose a path not used by another project asset")
        }
        return (key, path, try a.bool("overwrite", default: false))
    }

    /// Write and register the result, then describe what was registered.
    private func publish(_ meshes: [(mesh: Mesh, material: Material)], _ report: MeshToolReport, _ a: Arguments) throws -> any Encodable {
        for field in ["source", "a", "b"] where a.fields[field] != nil {
            let source = try a.string(field)
            if game.model(source)?.hasAnimationData == true {
                throw Fault("This tool writes a static mesh and cannot retain \(source)'s skin, morphs or animation. Use editMeshes or a live stack instead.")
            }
        }
        let target = try destination(a)
        var report = report
        let output = try game.registerMeshParts(meshes, as: target.key, path: target.path, assetRoot: root) { data in
            try writeOutputs([target.path: data], overwrite: target.overwrite)
        }
        var low = V3(repeating: .infinity), high = -low
        for part in output.model.parts {
            report.vertices += part.mesh.vertices.count
            report.triangles += part.mesh.indices.count / 3
            for vertex in part.mesh.vertices {
                low = pointwiseMin(low, vertex.position)
                high = pointwiseMax(high, vertex.position)
            }
        }
        report.path = target.path
        report.fileBytes = output.bytes
        (report.lower, report.upper) = (low, high)
        return changed(report)
    }

    private func inspectMesh(_ a: Arguments) throws -> any Encodable {
        let resolution = try a.integer("resolution", default: 1024)
        var report = MeshToolReport(name: try a.string("source"))
        var source = try parts(a)
        if try a.bool("merge", default: false), source.count > 1 {
            source = [(0, Model.Part(mesh: try Mesh.merged(source.map(\.part.mesh)), material: source[0].part.material))]
        }
        for (index, part) in source {
            var entry = MeshToolPart(index: index, material: part.materialName)
            entry.vertices = part.mesh.vertices.count
            entry.triangles = part.mesh.indices.count / 3
            entry.topology = try part.mesh.topologyReport()
            entry.uv = try part.mesh.unwrapMetrics(resolution: resolution)
            report.vertices += entry.vertices
            report.triangles += entry.triangles
            report.parts.append(entry)
        }
        return report
    }

    private func repairMesh(_ a: Arguments) throws -> any Encodable {
        let options = try MeshRepairOptions(weldDistance: a.float("weldDistance", default: 0),
                                            removeDegenerate: a.bool("removeDegenerate", default: true),
                                            removeDuplicates: a.bool("removeDuplicates", default: true),
                                            orient: a.bool("orient", default: true), maximumHoleEdges: a.integer("fillHoles", default: 4096))
        var report = MeshToolReport(name: try a.string("name"), source: try a.string("source"))
        var meshes: [(mesh: Mesh, material: Material)] = []
        for (index, part) in try parts(a) {
            let result = try part.mesh.repaired(options)
            var entry = MeshToolPart(index: index, material: part.materialName)
            entry.vertices = result.mesh.vertices.count
            entry.triangles = result.mesh.indices.count / 3
            (entry.before, entry.topology) = (result.before, result.after)
            entry.weldedVertices = result.weldedVertices
            entry.removedDegenerate = result.removedDegenerate
            entry.removedDuplicates = result.removedDuplicates
            entry.flippedTriangles = result.flippedTriangles
            entry.filledHoles = result.filledHoles
            entry.addedTriangles = result.addedTriangles
            report.parts.append(entry)
            meshes.append((result.mesh, part.material))
        }
        return try publish(meshes, report, a)
    }

    private func decimateMesh(_ a: Arguments) throws -> any Encodable {
        let source = try parts(a), total = source.reduce(0) { $0 + $1.part.mesh.indices.count / 3 }
        var share: Double?
        if a.fields["ratio"] != nil {
            guard a.fields["triangles"] == nil else { throw Fault("Specify triangles or ratio, not both") }
            let ratio = try a.float("ratio", default: 1)
            guard ratio > 0, ratio <= 1 else { throw Fault("ratio must be above 0 and at most 1") }
            share = Double(ratio)
        } else if a.fields["triangles"] != nil {
            let target = try a.integer("triangles", default: 0)
            guard target >= 0 else { throw Fault("triangles must not be negative") }
            share = total > 0 ? min(1, Double(target) / Double(total)) : 1
        }
        let bound = try a.fields["maximumError"].map { _ in try a.float("maximumError", default: 0) }
        let angle = try a.fields["sharpAngle"].map { _ in try a.float("sharpAngle", default: 0) }
        guard share != nil || bound != nil else { throw Fault("Specify triangles, ratio or maximumError") }
        var report = MeshToolReport(name: try a.string("name"), source: try a.string("source"))
        var meshes: [(mesh: Mesh, material: Material)] = []
        for (index, part) in source {
            let count = part.mesh.indices.count / 3
            let options = MeshDecimateOptions(targetTriangles: share.map { Int((Double(count) * $0).rounded(.down)) }, maximumError: bound,
                                              sharpAngle: angle, lockBoundaries: try a.bool("lockBoundaries", default: false))
            let result = try part.mesh.decimated(options)
            var entry = MeshToolPart(index: index, material: part.materialName)
            entry.vertices = result.verticesAfter
            entry.triangles = result.trianglesAfter
            entry.trianglesBefore = result.trianglesBefore
            entry.collapses = result.collapses
            entry.error = result.error
            entry.reachedTarget = share == nil ? nil : result.reachedTarget
            entry.topology = try result.mesh.topologyReport()
            report.parts.append(entry)
            meshes.append((result.mesh, part.material))
        }
        return try publish(meshes, report, a)
    }

    private func unwrapMesh(_ a: Arguments) throws -> any Encodable {
        let source = try parts(a)
        guard let method = try MeshUnwrapOptions.Method(rawValue: a.string("method", default: "charts")) else {
            throw Fault("Choose charts, angle or seams")
        }
        var seams: [SIMD2<UInt32>] = []
        if a.fields["seams"] != nil {
            guard source.count == 1 else { throw Fault("seams index the vertices of one part. Specify part") }
            for (i, pair) in try a.array("seams").enumerated() {
                guard case .array(let ends) = pair, ends.count == 2, case .integer(let first) = ends[0], case .integer(let second) = ends[1],
                      let x = UInt32(exactly: first), let y = UInt32(exactly: second) else {
                    throw Fault("seams[\(i)] must be a pair of vertex indices")
                }
                seams.append(SIMD2(x, y))
            }
        }
        if a.fields["seamSelect"] != nil {
            guard source.count == 1 else { throw Fault("seamSelect chooses edges of one part. Specify part") }
            seams += try selectedSeams(a, mesh: source[0].part.mesh)
        }
        let options = try MeshUnwrapOptions(method: method, seams: seams, angle: a.float("angle", default: 60),
                                            maximumStretch: a.float("maximumStretch", default: 1.15), relaxIterations: a.integer("relax", default: 0),
                                            resolution: a.integer("resolution", default: 1024), margin: a.integer("margin", default: 4))
        var report = MeshToolReport(name: try a.string("name"), source: try a.string("source"))
        var meshes: [(mesh: Mesh, material: Material)] = []
        for (index, part) in source {
            let result = try part.mesh.uvUnwrapped(options)
            var entry = MeshToolPart(index: index, material: part.materialName)
            entry.vertices = result.mesh.vertices.count
            entry.triangles = result.mesh.indices.count / 3
            entry.uv = result.metrics
            report.parts.append(entry)
            meshes.append((result.mesh, part.material))
        }
        if let key = report.source, let model = game.model(key),
           model.hasAnimationData || game.shapes[key]?.preserveModel == true {
            guard a.fields["path"] == nil, a.fields["overwrite"] == nil else {
                throw Fault("This unwrap preserves animation as a scene recipe. Omit path and overwrite.")
            }
            try checkKey(report.name, kind: "model")
            guard game.shapes[report.name] == nil else { throw Fault("Choose a new model name") }
            let recipe = try ShapeRecipe.unwrappedModel(key, parts: source.map(\.index), options: options)
            try game.modelShape(recipe, as: report.name)
            report.operation = "modelLayout"
            for mesh in meshes {
                report.vertices += mesh.mesh.vertices.count
                report.triangles += mesh.mesh.indices.count / 3
            }
            return changed(report)
        }
        return try publish(meshes, report, a)
    }

    private func booleanMesh(_ a: Arguments) throws -> any Encodable {
        guard let operation = try MeshBooleanOperation(rawValue: a.string("operation")) else {
            throw Fault("Choose union, difference or intersection")
        }
        let first = try parts(a, source: "a", part: "aPart"), second = try parts(a, source: "b", part: "bPart")
        let scale: V3 = try a.vector("scale", default: V3(repeating: 1))
        let placed = try Mesh.merged(second.map(\.part.mesh)).transformed(translation: a.vector("position", default: .zero), scale: scale,
                                                                         yaw: a.float("yaw", default: 0), pitch: a.float("pitch", default: 0),
                                                                         roll: a.float("roll", default: 0))
        let result = try Mesh.merged(first.map(\.part.mesh)).boolean(operation, with: placed)
        guard !result.mesh.indices.isEmpty else {
            throw Fault(operation == .intersection ? "The solids do not overlap, so their intersection is empty"
                        : "The result is empty: the second solid covers the first")
        }
        var report = MeshToolReport(name: try a.string("name"), operation: operation.rawValue)
        report.boolean = result.statistics
        let materials = [first[0].part.material, second[0].part.material]
        var meshes: [(mesh: Mesh, material: Material)] = []
        if try a.bool("merge", default: false) { meshes = [(result.mesh, materials[0])] }
        else { meshes = result.parts().map { ($0.mesh, materials[$0.operand]) } }
        for (index, mesh) in meshes.enumerated() {
            var entry = MeshToolPart(index: index)
            entry.vertices = mesh.mesh.vertices.count
            entry.triangles = mesh.mesh.indices.count / 3
            report.parts.append(entry)
        }
        return try publish(meshes, report, a)
    }
}
