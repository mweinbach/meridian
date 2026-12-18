import Foundation
import Meridian

extension Catalog {
    static let bakeCommands: [String: Operation] = [
        "bakeDetail": Operation("""
            Bake the detail of one or more dense models onto a light model's own texture layout, and register the maps as a \
            material set so put with "material": name draws the light model with them. Rays start on a cage pushed out from \
            the light surface and look back for the dense one. color, normal and orm are always made; list other maps to add \
            them. Both models are read at rest in their own model space, so place them on top of each other there. \
            The reply gives coverage, the share of missed texels and where they are, overlapping UVs, the height scale and timings. \
            Use previewOnly first on large bakes to see the memory and time.
            """, required: ["high", "low", "name"], [
            "high": "the dense source: a mesh, shape or model asset key, or an array of them baked together",
            "low": "the light target, a mesh, shape or model asset with UVs. Each of its parts bakes into the same image",
            "name": "material key; maps register as <name>/color, /normal, /orm and /<map> for each other map",
            "maps": "extra maps: objectNormal, height (signed distance along the low normal, 0.5 is the surface), occlusion, curvature (convex light, concave dark, 0.5 flat), cavity, thickness, bentNormal, position (within the high bounds), id (a flat colour per high part or material), roughness, metallic, emission",
            "size": "square size in pixels 64...8192, default 1024",
            "width": "pixels 64...8192, default size", "height": "pixels 64...8192, default size",
            "samples": "rays per texel for antialiasing: 1, 4 or 16, default 4",
            "margin": "texels filled outward from each chart edge, 0...256, default 8",
            "cageDistance": "push the cage out this many metres everywhere, above 0 up to 1000000. Omit for an automatic offset per vertex",
            "cageLimit": "automatic cage only: detail farther than this from the low surface is not reached, metres. Default a tenth of the low model's size",
            "cage": "a mesh or model asset with the low model's vertices and triangles, moved outward, to trace from instead",
            "hardEdges": "let rays follow each vertex's own normal so they part at hard edges, default false (smoothed, no gaps)",
            "match": "which high parts a low part reads: all (default), name (same material name) or number (same part index)",
            "matchedOcclusion": "only the matched high parts block occlusion, cavity and thickness rays, default false",
            "rays": "hemisphere rays per texel for occlusion, cavity, thickness and bentNormal, 1...1024, default 64",
            "occlusionDistance": "occlusion ray length in metres, default a quarter of the high model's size",
            "cavityDistance": "cavity ray length in metres, default a fiftieth of the high model's size",
            "thicknessDistance": "thickness ray length in metres, default a quarter of the high model's size",
            "curvatureRadius": "radius in metres that reads as full white or black in curvature, default 1% of the high model's size",
            "flipGreen": "store normal green toward the top of the image, for tools that expect that; Meridian reads the default",
            "identity": "what an id colour stands for: part (default) or material",
            "bits": "PNG bits for the linear maps, 8 (default) or 16. height is always 16",
            "exr": "write these maps as 32-bit float OpenEXR: height, normal, objectNormal, bentNormal, position, emission",
            "path": "destination folder, default @textures/<name>",
            "overwrite": "replace differing files at the destination",
            "previewOnly": "check the inputs and report the predicted memory, rays and seconds without baking"
        ])
    ]

    /// JSON schema of a bakeDetail parameter, or nil for any other operation.
    static func bakeParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard operation == "bakeDetail" else { return nil }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func names(_ values: [String]) -> [String: JSON] {
            ["type": .string("array"), "uniqueItems": .bool(true), "items": .object(["type": .string("string"), "enum": .array(values.map(JSON.string))])]
        }
        var shape: [String: JSON]
        switch name {
        case "high":
            shape = ["anyOf": .array([.object(["type": .string("string")]),
                                      .object(["type": .string("array"), "minItems": .integer(1), "items": .object(["type": .string("string")])])])]
        case "maps": shape = names(DetailBakeMap.allCases.map(\.rawValue))
        case "exr": shape = names(DetailBakeMap.floatMaps.map(\.rawValue).sorted())
        case "size", "width", "height": shape = number(64, 8192, integer: true)
        case "samples": shape = ["type": .string("integer"), "enum": .array([.integer(1), .integer(4), .integer(16)])]
        case "margin": shape = number(0, 256, integer: true)
        case "rays": shape = number(1, 1024, integer: true)
        case "bits": shape = ["type": .string("integer"), "enum": .array([.integer(8), .integer(16)])]
        case "cageDistance", "cageLimit", "occlusionDistance", "cavityDistance", "thicknessDistance", "curvatureRadius":
            shape = ["type": .string("number"), "exclusiveMinimum": .integer(0), "maximum": .integer(1_000_000)]
        case "match": shape = ["type": .string("string"), "enum": .array(DetailBakeOptions.Match.allCases.map { .string($0.rawValue) })]
        case "identity": shape = ["type": .string("string"), "enum": .array(DetailBakeOptions.Identity.allCases.map { .string($0.rawValue) })]
        case "hardEdges", "matchedOcclusion", "flipGreen", "overwrite", "previewOnly": shape = ["type": .string("boolean")]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

/// The reply of bakeDetail.
private struct DetailBakeReply: Encodable {
    let name: String
    let path: String
    let maps: [String]
    let width, height: Int
    var previewOnly: Bool?
    var predictedBytes: Int?
    var predictedRays: Int?
    var predictedSeconds: Double?
    var highTriangles = 0, lowTriangles = 0
    var report: DetailBakeReport?
    var assets: [String: SceneAsset]?
}

extension AgentSession {
    func bakeDetail(_ a: Arguments) throws -> any Encodable {
        do {
            let name = try a.string("name")
            let high: [String]
            if case .string(let one)? = a.fields["high"] { high = [one] } else { high = try a.strings("high") }
            let low = try a.string("low")
            var maps = DetailBakeMap.materialSet
            for entry in try a.fields["maps"] == nil ? [] : a.strings("maps") {
                guard let map = DetailBakeMap(rawValue: entry) else {
                    throw Fault("Unknown map \(entry). Choose from \(DetailBakeMap.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                if !maps.contains(map) { maps.append(map) }
            }
            let size = try a.integer("size", default: 1024)
            var options = DetailBakeOptions(maps: maps, width: try a.integer("width", default: size), height: try a.integer("height", default: size))
            options.samples = try a.integer("samples", default: options.samples)
            options.margin = try a.integer("margin", default: options.margin)
            func distance(_ key: String) throws -> Float? { a.fields[key] == nil ? nil : try a.float(key, default: 0) }
            options.cageDistance = try distance("cageDistance")
            options.cageLimit = try distance("cageLimit")
            options.occlusionDistance = try distance("occlusionDistance")
            options.cavityDistance = try distance("cavityDistance")
            options.thicknessDistance = try distance("thicknessDistance")
            options.curvatureRadius = try distance("curvatureRadius")
            options.hardEdges = try a.bool("hardEdges", default: false)
            options.matchedOcclusion = try a.bool("matchedOcclusion", default: false)
            options.flipGreen = try a.bool("flipGreen", default: false)
            options.rays = try a.integer("rays", default: options.rays)
            let match = try a.string("match", default: "all"), identity = try a.string("identity", default: "part")
            guard let matching = DetailBakeOptions.Match(rawValue: match) else { throw Fault("match must be all, name or number, not \(match)") }
            guard let identifying = DetailBakeOptions.Identity(rawValue: identity) else { throw Fault("identity must be part or material, not \(identity)") }
            options.match = matching
            options.identity = identifying
            try options.validate()
            var exr: Set<DetailBakeMap> = []
            for entry in try a.fields["exr"] == nil ? [] : a.strings("exr") {
                guard let map = DetailBakeMap(rawValue: entry) else { throw Fault("Unknown map \(entry) in exr") }
                exr.insert(map)
            }
            let files = DetailBakeFiles(bits: try a.integer("bits", default: 8), exr: exr)
            let folder = try expanded(a.string("path", default: "@textures/" + name))
            try game.checkDetailBake(name: name, maps: maps, folder: folder, files: files, assetRoot: root)
            for map in maps { try checkKey(name + "/" + map.rawValue, kind: map.assetKind) }

            var reply = DetailBakeReply(name: name, path: folder, maps: maps.map(\.rawValue), width: options.width, height: options.height)
            let sources = try high.flatMap { try game.detailBakeParts($0) }, target = try game.detailBakeParts(low)
            reply.highTriangles = sources.reduce(0) { $0 + $1.mesh.indices.count / 3 }
            reply.lowTriangles = target.reduce(0) { $0 + $1.mesh.indices.count / 3 }
            if try a.bool("previewOnly", default: false) {
                let estimate = try DetailBake.estimate(high: sources, low: target, options: options)
                reply.previewOnly = true
                reply.predictedBytes = estimate.bytes
                reply.predictedRays = estimate.rays
                reply.predictedSeconds = (estimate.seconds * 100).rounded() / 100
                return reply
            }
            let result = try game.bakeDetail(high: high, low: low, cage: a.optionalString("cage"), options: options)
            let overwrite = try a.bool("overwrite", default: false)
            let output = try game.registerDetailBake(result, name: name, folder: folder, files: files, assetRoot: root) { outputs in
                try writeOutputs(outputs, overwrite: overwrite)
            }
            reply.report = result.report
            reply.assets = output.assets
            return changed(reply)
        } catch let error as ModelingError { throw Fault(error.description) }
    }
}
