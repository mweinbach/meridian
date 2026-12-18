import Foundation
import Meridian

extension Catalog {
    static let remeshCommands: [String: Operation] = [
        "remeshMesh": Operation("Rebuild a mesh, or several placed meshes fused into one, as an even all-quad skin that is closed, manifold and wound outward, and register it as a model. Any input works: overlapping shells fuse, small holes close, flipped faces are wound with their neighbours, open sheets get a thickness. Parts, UVs, sharp edges and creases are carried from the input, so each part keeps its material. Give one of size, resolution or faces; use previewOnly to see the cost first.", required: ["name"], [
            "source": "a shape, mesh or model asset, read at rest", "part": "one zero-based model part; omit for every part",
            "sources": "or a list of {source, part, position, scale, yaw, pitch, roll} to fuse, each placed in metres and radians",
            "size": "voxel edge in metres, 0.00001...100000",
            "resolution": "or voxels along the longest side of the bounds, 4...2048, default 128",
            "faces": "or about this many quads, 8...1048576",
            "sharpAngle": "degrees, 0...180: keep edges bent more than this crisp. Omit for a smooth skin for sculpting",
            "project": "pull vertices toward the input, 0...1, default 0. Quads never fold",
            "smooth": "rounds of volume-keeping smoothing, 0...100, default 0",
            "adaptivity": "merge quads in flat areas into larger quads, 0...1, default 0",
            "symmetry": "x, y or z: mirror exactly across that plane through the origin, keeping the positive side",
            "shell": "thickness in metres given to open sheets, pieces whose holes cover a fifth of their area or more; default 1.5 voxels; 0 closes every piece by winding number instead, so flat sheets vanish",
            "transfer": "carry parts, UVs, sharp edges and creases from the input, default true. False writes one part",
            "threads": "worker threads 1...64, default every core. The result is the same for any count",
            "previewOnly": "report the voxel size, lattice and predicted quads, vertices and bytes without building or writing",
            "name": "new model key for put.mesh", "path": "output .glb, default @models/<name>.glb",
            "overwrite": "replace a differing generated file"
        ]),
        "transferAttributes": Operation("Copy parts, UVs, sharp edges and creases from one mesh onto another that covers it, such as a remeshed or retopologized copy, and register the result as a model. Each point takes the nearest part of the source that faces its way, so thin parts keep their own side, and each face takes UVs from one chart so no face spans a seam. The model has one part per source part, with its material.", required: ["name", "target", "source"], [
            "target": "the mesh to receive attributes: a shape, mesh or model asset. Model parts are merged",
            "targetPart": "use one part of the target",
            "source": "the mesh to copy from: a shape, mesh or model asset", "part": "use one part of the source",
            "parts": "copy parts, default true", "uvs": "copy UVs, default true", "edges": "copy sharp edges, creases and texture seams, default true",
            "distance": "farthest a point looks for the source in metres; points beyond keep what they had. Default any distance",
            "normalAngle": "degrees, 0...180, default 60: source faces turned further than this from a point's normal are passed over",
            "threads": "worker threads 1...64, default every core. The result is the same for any count",
            "name": "new model key for put.mesh", "path": "output .glb, default @models/<name>.glb",
            "overwrite": "replace a differing generated file"
        ])
    ]

    /// JSON schema of a remesh parameter, or nil for any other operation.
    static func remeshParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard remeshCommands[operation] != nil else { return nil }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        let vector: [String: JSON] = ["type": .string("array"), "items": .object(["type": .string("number")]),
                                      "minItems": .integer(3), "maxItems": .integer(3)]
        var shape: [String: JSON]
        switch name {
        case "part", "targetPart": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "overwrite", "transfer", "previewOnly", "parts", "uvs", "edges": shape = ["type": .string("boolean")]
        case "size": shape = number(1e-5, 1e5)
        case "resolution": shape = number(4, Double(VoxelRemeshOptions.maximumResolution), integer: true)
        case "faces": shape = number(8, Double(PolyMesh.maximumTriangles / 2), integer: true)
        case "sharpAngle", "normalAngle": shape = number(0, 180)
        case "project", "adaptivity": shape = number(0, 1)
        case "smooth": shape = number(0, 100, integer: true)
        case "shell": shape = number(0, 1e5)
        case "distance": shape = ["type": .string("number"), "exclusiveMinimum": .integer(0), "maximum": .real(1e6)]
        case "threads": shape = number(1, 64, integer: true)
        case "symmetry": shape = ["type": .string("string"), "enum": .array(["x", "y", "z"].map(JSON.string))]
        case "sources":
            shape = ["type": .string("array"), "minItems": .integer(1), "items": .object([
                "type": .string("object"), "required": .array([.string("source")]),
                "properties": .object(["source": .object(["type": .string("string")]),
                                       "part": .object(["type": .string("integer"), "minimum": .integer(0)]),
                                       "position": .object(vector), "scale": .object(vector),
                                       "yaw": .object(["type": .string("number")]), "pitch": .object(["type": .string("number")]),
                                       "roll": .object(["type": .string("number")])])])]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

private struct RemeshPartReport: Encodable {
    let index: Int
    let material: String?
    let faces, vertices, triangles: Int
}

private struct RemeshReport: Encodable {
    let name: String
    var path: String
    var previewOnly: Bool
    var voxel: Float
    var cells: [Int]
    var faces = 0, vertices = 0
    var triangles: Int?
    var polygonBytes, meshBytes: Int
    var fileBytes: Int?
    var shell: Float?
    var filledPoints, heldVertices, mergedFaces: Int?
    var joinedPieces: Int?
    var closed: Bool?
    var eulerCharacteristic: Int?
    var unfacing, unmatched, sharpEdges, creasedEdges: Int?
    var lower, upper: V3?
    var parts: [RemeshPartReport] = []
}

private struct TransferReport: Encodable {
    let name: String
    let path: String
    let faces, vertices, triangles: Int
    let fileBytes: Int
    let unfacing, unmatched, sharpEdges, creasedEdges: Int
    let parts: [RemeshPartReport]
}

extension AgentSession {
    func remeshOperation(_ operation: String, _ a: Arguments) throws -> any Encodable {
        do {
            return operation == "remeshMesh" ? try remeshMesh(a) : try transferAttributes(a)
        } catch let error as ModelingError { throw Fault(error.description) }
    }

    private func threads(_ a: Arguments) throws -> Int {
        let threads = try a.integer("threads", default: min(64, ProcessInfo.processInfo.activeProcessorCount))
        guard (1...64).contains(threads) else { throw Fault("threads must be within 1...64") }
        return threads
    }

    /// Every input part as polygons, placed, numbered in order, with its material.
    private func remeshInputs(_ a: Arguments) throws -> (mesh: PolyMesh, materials: [Model.Part]) {
        var pieces: [(Arguments, Bool)] = []
        if a.fields["sources"] != nil {
            guard a.fields["source"] == nil, a.fields["part"] == nil else { throw Fault("Give source or sources, not both") }
            let list = try a.array("sources")
            guard !list.isEmpty, list.count <= 1024 else { throw Fault("sources must list 1...1024 meshes") }
            for (i, item) in list.enumerated() {
                guard case .object(let fields) = item else { throw Fault("sources[\(i)] must be an object with a source") }
                let unknown = Set(fields.keys).subtracting(["source", "part", "position", "scale", "yaw", "pitch", "roll"])
                if let key = unknown.sorted().first { throw Fault("sources[\(i)] has no field \(key)") }
                pieces.append((Arguments(fields: fields), true))
            }
        } else {
            guard a.fields["source"] != nil else { throw Fault("Give source or sources") }
            pieces.append((a, false))
        }
        var meshes: [PolyMesh] = [], materials: [Model.Part] = []
        for (piece, placed) in pieces {
            for (_, part) in try parts(piece) {
                var mesh = part.mesh
                if placed {
                    mesh = try mesh.transformed(translation: piece.vector("position", default: .zero),
                                                scale: piece.vector("scale", default: V3(repeating: 1)),
                                                yaw: piece.float("yaw", default: 0), pitch: piece.float("pitch", default: 0),
                                                roll: piece.float("roll", default: 0))
                }
                guard !mesh.indices.isEmpty else { continue }
                let poly = try PolyMesh(mesh, recoverQuads: false)
                let index = materials.count
                meshes.append(poly.relabelled(part: index))
                materials.append(part)
            }
        }
        guard !meshes.isEmpty else { throw Fault("The sources have no triangles") }
        return (PolyMesh.gathering(meshes), materials)
    }

    /// One render mesh per part that has faces, with that part's material.
    private func renderParts(_ mesh: PolyMesh, _ materials: [Model.Part]) throws -> [(mesh: Mesh, material: Material, index: Int)] {
        var out: [(mesh: Mesh, material: Material, index: Int)] = []
        for index in Set(mesh.parts).sorted() {
            let piece = Set(mesh.parts).count == 1 ? mesh : try mesh.faces(inPart: index)
            out.append((try piece.mesh(), materials[min(index, materials.count - 1)].material, index))
        }
        return out
    }

    private func remeshMesh(_ a: Arguments) throws -> any Encodable {
        let target = try destination(a)
        let symmetry = try a.fields["symmetry"].map { _ in try a.string("symmetry") }
        var options = VoxelRemeshOptions(symmetry: symmetry, threads: try threads(a))
        if a.fields["size"] != nil { options.size = try a.float("size", default: 0) }
        if a.fields["resolution"] != nil { options.resolution = try a.integer("resolution", default: 0) }
        if a.fields["faces"] != nil { options.faces = try a.integer("faces", default: 0) }
        if a.fields["sharpAngle"] != nil {
            let degrees = try a.float("sharpAngle", default: 0)
            guard (0...180).contains(degrees) else { throw Fault("sharpAngle must be within 0...180 degrees") }
            options.sharpAngle = min(.pi, degrees * .pi / 180)
        }
        options.project = try a.float("project", default: 0)
        options.smooth = try a.integer("smooth", default: 0)
        options.adaptivity = try a.float("adaptivity", default: 0)
        if a.fields["shell"] != nil { options.shell = try a.float("shell", default: 0) }
        try options.validate()
        let (input, materials) = try remeshInputs(a)
        if try a.bool("previewOnly", default: false) {
            let plan = try input.voxelRemeshPlan(options)
            return RemeshReport(name: target.key, path: target.path, previewOnly: true, voxel: plan.size, cells: plan.cells,
                                faces: plan.faces, vertices: plan.vertices, triangles: 2 * plan.faces,
                                polygonBytes: plan.polygonBytes, meshBytes: plan.meshBytes)
        }
        let transfer = try a.bool("transfer", default: true) ? AttributeTransferOptions(threads: options.threads) : nil
        let result = try input.voxelRemeshed(options, transfer: transfer)
        let mesh = result.transfer?.mesh ?? result.remesh.mesh
        let pieces = try renderParts(mesh, materials)
        let output = try game.registerMeshParts(pieces.map { ($0.mesh, $0.material) }, as: target.key, path: target.path,
                                                assetRoot: root) { data in
            try writeOutputs([target.path: data], overwrite: target.overwrite)
        }
        let rendered = pieces.reduce(0) { $0 + $1.mesh.vertices.count * MemoryLayout<Vertex>.stride + $1.mesh.indices.count * 4 }
        var report = RemeshReport(name: target.key, path: target.path, previewOnly: false, voxel: result.remesh.size, cells: result.remesh.cells,
                                  faces: mesh.faceCount, vertices: mesh.vertexCount, triangles: mesh.triangleCount,
                                  polygonBytes: mesh.memoryBytes,
                                  meshBytes: rendered)
        report.fileBytes = output.bytes
        report.shell = result.remesh.shell
        report.filledPoints = result.remesh.filledPoints
        report.heldVertices = result.remesh.heldVertices
        report.mergedFaces = result.remesh.mergedFaces
        if result.remesh.joinedPieces > 0 { report.joinedPieces = result.remesh.joinedPieces }
        report.closed = mesh.isClosed
        report.eulerCharacteristic = mesh.eulerCharacteristic
        if let moved = result.transfer {
            (report.unfacing, report.unmatched) = (moved.unfacing, moved.unmatched)
            (report.sharpEdges, report.creasedEdges) = (moved.sharpEdges, moved.creasedEdges)
        }
        (report.lower, report.upper) = mesh.bounds
        report.parts = pieces.map { piece in
            RemeshPartReport(index: piece.index, material: materials[min(piece.index, materials.count - 1)].materialName,
                             faces: mesh.parts.filter { $0 == piece.index }.count, vertices: piece.mesh.vertices.count,
                             triangles: piece.mesh.indices.count / 3)
        }
        return changed(report)
    }

    private func transferAttributes(_ a: Arguments) throws -> any Encodable {
        let target = try destination(a)
        var options = AttributeTransferOptions(parts: try a.bool("parts", default: true), uvs: try a.bool("uvs", default: true),
                                               edges: try a.bool("edges", default: true), threads: try threads(a))
        if a.fields["distance"] != nil { options.distance = try a.float("distance", default: 0) }
        let degrees = try a.float("normalAngle", default: 60)
        guard (0...180).contains(degrees) else { throw Fault("normalAngle must be within 0...180 degrees") }
        options.normalAngle = min(.pi, degrees * .pi / 180)
        try options.validate()
        let receiving = try parts(a, source: "target", part: "targetPart")
        let receiver = try PolyMesh(Mesh.merged(receiving.map(\.part.mesh)))
        let giving = try parts(a)
        var sources: [PolyMesh] = []
        for (index, part) in giving.enumerated() where !part.part.mesh.indices.isEmpty {
            sources.append(try PolyMesh(part.part.mesh, recoverQuads: false).relabelled(part: index))
        }
        guard !sources.isEmpty else { throw Fault("The source has no triangles") }
        let result = try receiver.transferringAttributes(from: PolyMesh.gathering(sources), options)
        // Without parts carried, the target keeps one part with its own first material.
        let materials = options.parts ? giving.map(\.part) : [receiving[0].part]
        let pieces = try renderParts(result.mesh, materials)
        let output = try game.registerMeshParts(pieces.map { ($0.mesh, $0.material) }, as: target.key, path: target.path,
                                                assetRoot: root) { data in
            try writeOutputs([target.path: data], overwrite: target.overwrite)
        }
        let mesh = result.mesh
        return changed(TransferReport(
            name: target.key, path: target.path, faces: mesh.faceCount, vertices: mesh.vertexCount, triangles: mesh.triangleCount,
            fileBytes: output.bytes, unfacing: result.unfacing, unmatched: result.unmatched, sharpEdges: result.sharpEdges,
            creasedEdges: result.creasedEdges,
            parts: pieces.map { piece in
                RemeshPartReport(index: piece.index, material: materials[min(piece.index, materials.count - 1)].materialName,
                                 faces: mesh.parts.filter { $0 == piece.index }.count, vertices: piece.mesh.vertices.count,
                                 triangles: piece.mesh.indices.count / 3)
            }))
    }
}
