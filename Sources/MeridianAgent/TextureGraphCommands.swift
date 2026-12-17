import Foundation
import Meridian

extension Catalog {
    static let textureGraphCommands: [String: Operation] = [
        "generateTexture": Operation("""
            Compose your own seamless PBR texture from a graph of named nodes and register it like generateMaterial, so put.material uses it. \
            nodes is a flat object: {"bump":{"kind":"fractal","scale":6},"paint":{"kind":"ramp","input":"bump","stops":[[0,"#5a3a22"],[1,"#c89a68"]]}}. \
            An input is a number, a colour ([r,g,b] linear or "#rrggbb" sRGB), a word from its list, or another node's name. \
            outputs names the node or constant for each map: color, opacity, normal, height, occlusion, roughness, metallic, emission. \
            A color output writes color, normal and orm maps; height adds a 16-bit height map (0.5 neutral) for generateMesh and displace, \
            and normals come from it unless outputs.normal is given. Everything tiles at the edges unless the reply lists seams. \
            Use previewOnly first to check the graph and the memory cost.
            """, required: ["name", "nodes", "outputs"], [
            "name": "material key; maps register as <name>/color, /normal, /orm, /height, /emission, /flow, /deposition and /slope",
            "nodes": "object of node name to {kind, inputs...}. Kinds, what they give and each input with its default:\n" + TextureGraph.reference,
            "outputs": "object of map name to a node name or constant. Scalars: opacity, height, occlusion, roughness (default 0.5), metallic (default 0). Colours: color, emission (sRGB PNG, or linear above 1 when listed in exr; lights the scene when path traced), normal (a tangent-space colour such as a normal node). Masks: flow, deposition, slope, each a linear 16-bit grey map registered as <name>/flow and so on, which scatter can read as a mask",
            "size": "square size in pixels 64...8192, default 512",
            "width": "pixels 64...8192, default size", "height": "pixels 64...8192, default size",
            "seed": "unsigned 32-bit seed for every random node, default 1",
            "normalStrength": "strength of the normal map derived from outputs.height, 0...64, default 1. One matches generateMesh displacement 0.03125 per unit on a one-metre tile",
            "exr": "also write linear 32-bit OpenEXR files for these maps: height, emission. A listed map registers its EXR, so emission above 1 keeps its range",
            "path": "destination folder, default @textures/<name>",
            "previewOnly": "validate the graph and paths and report maps, mip bytes, seams and unused nodes without writing files",
            "surface": "contact material for footsteps and waves, or null",
            "physicalMaterial": "link this set to shared mechanics. All instances inherit it unless overridden",
            "overwrite": "replace differing generated files at the destination"
        ])
    ]

    /// JSON schema of a generateTexture parameter, or nil for any other operation.
    static func textureGraphParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard operation == "generateTexture" else { return nil }
        let any: JSON = .object(["type": .array([.string("string"), .string("number"), .string("array"), .string("boolean")])])
        var shape: [String: JSON]
        switch name {
        case "nodes":
            shape = ["type": .string("object"), "additionalProperties": .object([
                "type": .string("object"), "required": .array([.string("kind")]), "additionalProperties": any,
                "properties": .object(["kind": .object(["type": .string("string"),
                                                        "enum": .array(TextureGraph.kinds.map(JSON.string))])])
            ])]
        case "outputs":
            shape = ["type": .string("object"), "additionalProperties": .bool(false), "minProperties": .integer(1),
                     "properties": .object(Dictionary(uniqueKeysWithValues: TextureGraph.outputNames.map { ($0, any) }))]
        case "size", "width", "height":
            shape = ["type": .string("integer"), "minimum": .integer(64), "maximum": .integer(8192)]
        case "seed": shape = ["type": .string("integer"), "minimum": .integer(0), "maximum": .integer(4_294_967_295)]
        case "normalStrength": shape = ["type": .string("number"), "minimum": .integer(0), "maximum": .integer(64)]
        case "exr":
            shape = ["type": .string("array"), "uniqueItems": .bool(true),
                     "items": .object(["type": .string("string"), "enum": .array([.string("height"), .string("emission")])])]
        case "previewOnly", "overwrite": shape = ["type": .string("boolean")]
        case "surface":
            shape = ["type": .array([.string("string"), .string("null")]),
                     "enum": .array(FootstepSurface.allCases.map { .string($0.rawValue) } + [.null])]
        case "physicalMaterial": shape = ["type": .array([.string("string"), .string("null")])]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

private struct TextureGraphResult: Encodable {
    let assets: [String: SceneAsset]
    let files: [String]
    let seams: [String]
    let unused: [String]
}

extension AgentSession {
    func generateTexture(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        guard !name.isEmpty, let seed = try UInt32(exactly: a.integer("seed", default: 1)) else {
            throw Fault("Expected a material name and an unsigned 32-bit seed")
        }
        guard case .object(let nodeFields)? = a.fields["nodes"], case .object(let outputFields)? = a.fields["outputs"] else {
            throw Fault("nodes and outputs must be objects")
        }
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        var nodes = [String: TextureNode]()
        for key in nodeFields.keys.sorted() {
            guard case .object(let fields) = nodeFields[key]!, case .string? = fields["kind"] else {
                throw Fault("node \"\(key)\" must be an object with a kind and its inputs, e.g. {\"kind\":\"noise\",\"scale\":8}", code: "invalidGraph")
            }
            for (input, value) in fields.sorted(by: { $0.key < $1.key }) where (try? decoder.decode(TextureValue.self, from: encoder.encode(value))) == nil {
                throw Fault("node \"\(key)\" input \"\(input)\" must be a number, a colour, a word or a node name. Give a nested node its own name in nodes and refer to it", code: "invalidGraph")
            }
            let node = try decoder.decode(TextureNode.self, from: encoder.encode(nodeFields[key]!))
            nodes[key] = node
        }
        let outputs = try decoder.decode([String: TextureValue].self, from: encoder.encode(JSON.object(outputFields)))
        let size = try a.integer("size", default: 512)
        var graph = TextureGraph(nodes: nodes, outputs: outputs, width: try a.integer("width", default: size),
                                 height: try a.integer("height", default: size), seed: seed)
        if a.fields["normalStrength"] != nil { graph.normalStrength = try a.float("normalStrength", default: 1) }
        if a.fields["exr"] != nil {
            graph.exr = try a.array("exr").map { value -> String in
                guard case .string(let map) = value else { throw Fault("exr lists map names: height, emission") }
                return map
            }
        }
        graph.surface = try a.patch("surface", nil)
        graph.physicalMaterial = try a.mapName("physicalMaterial", keeping: game.meridianAssets[name + "/color"]?.physicalMaterial)
        let estimate: (mipLevels: Int, bytesByMap: [String: Int], seams: [String], unused: [String])
        do { estimate = try graph.storageEstimate() } catch let error as TextureGraphError {
            throw Fault(error.message, code: "invalidGraph")
        }
        let directory = try expanded(a.string("path", default: "@textures/" + name))
        try textureGraphPath(directory + "/material.json", for: nil)
        let kinds = ["color": "texture", "normal": "normal", "orm": "orm", "height": "height", "emission": "texture",
                     "flow": "height", "deposition": "height", "slope": "height"]
        var assets = [String: SceneAsset]()
        // A map listed in exr registers its float file, so values outside 0...1
        // reach the renderers. Its PNG is still written beside it for viewing.
        let floats = Set(graph.exr ?? [])
        for map in estimate.bytesByMap.keys.sorted() {
            let key = name + "/" + map, kind = kinds[map]!
            let path = directory + "/" + map + (floats.contains(map) ? ".exr" : ".png")
            try checkKey(key, kind: kind)
            try textureGraphPath(path, for: key)
            if floats.contains(map) { try textureGraphPath(directory + "/" + map + ".png", for: key) }
            let asset = SceneAsset(kind: kind, path: path, surface: map == "color" ? graph.surface : nil,
                                   physicalMaterial: map == "color" ? graph.physicalMaterial : nil)
            if map == "color" { _ = try game.materialUpdates(for: asset, as: key) }
            assets[key] = asset
        }
        let files = (["material.json"] + estimate.bytesByMap.keys.sorted().map { $0 + ".png" } + (graph.exr ?? []).sorted().map { $0 + ".exr" })
            .map { directory + "/" + $0 }
        if try a.bool("previewOnly", default: false) {
            return JSON.object(["name": .string(name), "path": .string(directory), "width": .integer(graph.width),
                                "height": .integer(graph.height), "previewOnly": .bool(true),
                                "maps": .array(estimate.bytesByMap.keys.sorted().map(JSON.string)),
                                "files": .array(files.map(JSON.string)),
                                "mipLevels": .integer(estimate.mipLevels),
                                "pixelBytes": .integer(estimate.bytesByMap.values.reduce(0, +)),
                                "bytesByMap": .object(estimate.bytesByMap.mapValues { .integer($0) }),
                                "seams": .array(estimate.seams.map(JSON.string)), "unused": .array(estimate.unused.map(JSON.string))])
        }
        // Release the encoded maps before any resident mip chain is built.
        do {
            let rendered = try graph.render()
            let pretty = JSONEncoder()
            pretty.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            var outputs = [directory + "/material.json": try pretty.encode(graph)]
            for (map, data) in rendered.files { outputs[directory + "/" + (map.hasSuffix(".exr") ? map : map + ".png")] = data }
            try writeOutputs(outputs, overwrite: a.bool("overwrite", default: false))
        }
        for key in assets.keys.sorted() { try game.register(assets[key]!, as: key, assetRoot: root) }
        return changed(TextureGraphResult(assets: assets, files: files, seams: estimate.seams, unused: estimate.unused))
    }

    /// The path is inside the project and not used by another asset.
    private func textureGraphPath(_ path: String, for key: String?) throws {
        _ = try SceneAsset.resolve(path, root: root)
        if let owner = game.meridianAssets.first(where: {
            $0.key != key && $0.value.path.caseInsensitiveCompare(path) == .orderedSame
        }) {
            throw Fault("Choose a different texture path. \(path) is already registered as \(owner.key).")
        }
    }
}
