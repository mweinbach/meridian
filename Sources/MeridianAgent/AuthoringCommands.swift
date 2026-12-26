import Foundation
import Meridian

extension Catalog {
    static let embeddedMap = Operation("Replace one embedded image everywhere it is bound.", required: ["index","path"], [
        "index": "zero-based GLB image index from sourceImages",
        "path": "project PNG, for example @textures/Cotton/normal.png"
    ])
    static let paintLayer = Operation("One UV-space decal layer, painted in array order.", required: ["shape", "points"], [
        "shape": "polygon, line, rectangle or ellipse", "points": "ordered [u,v] pairs, or two opposite corners for an ellipse or rectangle",
        "color": "linear RGB, default white", "opacity": "coverage 0...1", "erase": "remove coverage to cut out a pattern",
        "width": "line diameter as a fraction of the shorter side"
    ])
    static let guide = Operation("A root-to-tip hair curve.", required: ["points", "width"], [
        "points": "2...96 [x,y,z] points in bind space", "width": "lock width in meters",
        "column": "0...7, from dense to wispy", "origin": "optional local center of this hair mass",
        "pinned": "fraction of length held in the hairstyle, default 0", "response": "0 to fix to the head, up to 1 for full dynamics",
        "roll": "root roll in radians", "twist": "extra tip rotation in radians", "taper": "tip width reduction 0...1, default 0.72"
    ])
    static let authoringCommands: [String: Operation] = meshToolCommands.merging(textureGraphCommands) { a, _ in a }.merging(retopologyCommands) { a, _ in a }.merging([
        "generateMesh": generateMeshCommand,
        "refineModel": Operation("Subdivide selected indexed GLB surfaces into four curved triangles each. Retains joints, motion, UVs, materials and morph targets.", required: ["source","path","parts"], [
            "source": "self-contained .glb with dense, separate attribute views",
            "path": "new .glb destination, different from source",
            "parts": "zero-based primitive indices, flattened in GLB mesh order",
            "replaceImages": "optional array of {index,path} replacements for dedicated embedded PNGs. Inspect sourceImages first.",
            "triangleBudget": "maximum triangle count including unselected parts, default 2,000,000",
            "previewOnly": "check inputs and report counts, source image dimensions and material bindings without writing the output",
            "registerAs": "optional model name for the result, required in a worker draft",
            "overwrite": "replace an existing output, default false"
        ]),
        "paintTexture": Operation("Draw resolution-independent markings, fabric patterns or transparent decals into an sRGB PNG and register it.", required: ["name", "layers"], [
            "name": "texture key", "width": "1...8192 pixels", "height": "1...8192 pixels",
            "background": "linear RGB, omit for transparency", "layers": "ordered vector paint layers",
            "path": "output .png, default @textures/<name>.png", "overwrite": "replace a differing generated file"
        ]),
        "writeDeepEXR": Operation("Write authored OpenEXR samples without flattening. Counts run left to right, then top to bottom. Each channel contains the sum of the counts in that same order.", required: ["path", "width", "height", "sampleCounts", "channels"], [
            "path": "output .exr", "width": "image width", "height": "image height",
            "sampleCounts": "nonnegative integer per pixel, including empty pixels",
            "channels": "object mapping channel names (e.g. Z, A, smoke.R) to arrays of sample values",
            "half": "channel names to store as HALF. All others are FLOAT",
            "tiled": "use 64x64 deep tiles instead of deep scanlines", "overwrite": "replace an existing file"
        ]),
        "writeGroom": Operation("Write an authored hair groom from local-space guide curves. Use put with texture from generateHairAtlas, alphaCutoff around 0.34 and optional hair settings.", required: ["name", "guides"], [
            "name": "groom mesh key", "path": "default @models/<name>.groom.json", "origin": "scalp center for radial normals",
            "guides": "one or more root-to-tip curves", "overwrite": "replace a differing groom file"
        ]),
        "generateHairAtlas": Operation("Draw eight groups of tapered fibers into a color and alpha map for a guide groom.", required: ["name"], [
            "name": "texture key", "path": "default @textures/<name>.png", "color": "linear pigment RGB in 0...1",
            "size": "512, 1024 or 2048 pixels per side", "seed": "unsigned 32-bit seed", "overwrite": "replace a differing texture file"
        ]),
        "bakeORM": Operation("Trace local ambient occlusion on a mesh or model part with unwrapped UVs. Combine with a linear roughness map and metalness in a PNG.", required: ["name", "path"], [
            "name": "mesh or model asset key", "part": "zero-based part for multi-part models", "path": "output .png",
            "rays": "1...512 cosine-weighted rays per vertex, default 64", "distance": "maximum ray length in meters, default 0.15",
            "size": "64...8192 pixels per side", "amount": "occlusion strength in 0...1, default 1",
            "roughnessPath": "optional linear PNG or PPM, red channel", "floorRoughness": "roughness at black, default 0",
            "oilBase": "default coverage in blue for nonmetal skin. Use a zero metallic factor on the skin material.",
            "oilZones": "UV pigment zones for skin oil coverage. Turn on environment.skin.oilMap.",
            "roughness": "roughness at white or uniform value without a map, default 0.7", "metallic": "metalness 0...1",
            "registerAs": "optional ORM asset key", "overwrite": "replace a differing output file"
        ]),
        "exportModel": Operation("Bake a posed entity and its visible children into a static GLB at the selected pivot. Includes UVs, transforms, PBR maps and shading. Animation and physics remain in the editable scene.", required: ["name"], [
            "name": "root entity", "path": "default @models/<name>.glb", "descendants": "include visible descendants, default true",
            "cellSize": "optional model reduction cell in meters, e.g. 0.16 for a distant terrain scan",
            "bakeBlend": "unwrap parts whose box projection blends and bake their maps as the renderers blend them, default true; false keeps the charted coordinates",
            "registerAs": "optional name for the new model in this scene", "overwrite": "replace an existing file with different contents"
        ]),
        "generateMaterial": Operation("Make a seeded PBR material with aligned base color, tangent normal and occlusion/roughness/metal maps. Surfaces tile except iris, a 30 mm frontal eye chart. Registers the set for put.material.", required: ["name", "pattern"], [
            "name": "material key", "pattern": MaterialRecipe.Pattern.allCases.map(\.rawValue).joined(separator: " | "),
            "path": "destination folder, default @textures/<name>", "size": "square resolution 64...8192, default 512",
            "heightMap": "also register <name>/height as a linear 16-bit displacement map, 0.5 neutral, for generateMesh",
            "previewOnly": "validate paths and report resident CPU mip bytes per map without generating or writing files",
            "seed": "unsigned 32-bit seed, default 1", "color": "optional linear [r,g,b] pigment in 0...1",
            "roughness": "base roughness 0...1", "metallic": "base metalness 0...1",
            "wear": "weathering 0...1, default 0.35", "relief": "normal strength 0...4, default 1",
            "surface": "contact material for footsteps and waves. Defaults from timber, metal, concrete or granite. Null clears the default.",
            "physicalMaterial": "link this PBR set to shared mechanics. All instances inherit it unless overridden.",
            "overwrite": "replace differing generated files at the destination"
        ]),
        "writeMesh": Operation("Write custom indexed triangles to an OBJ and register the result. Y up, meters, counterclockwise faces, UV origin top left.", required: ["name", "positions", "indices"], [
            "name": "mesh key", "path": "default @models/<name>.obj", "positions": "array of [x,y,z] vertices",
            "indices": "flat array of zero-based triangle indices", "uvs": "one [u,v] per position",
            "normals": "one [nx,ny,nz] per position, normalized on import",
            "smoothing": "flat, smooth or perVertex when normals are omitted, default perVertex",
            "overwrite": "replace an existing file with different contents"
        ]),
        "writeScript": Operation("Save reusable native commands as a JSONL file for runScript or meridian run. Checks required and unknown fields without executing the commands.", required: ["path", "commands"], [
            "path": "project-relative .jsonl path, e.g. @scripts/deck.jsonl",
            "commands": "array of native commands with op and its fields", "overwrite": "replace an existing script with different contents"
        ])
    ]) { a, _ in a }
}

extension AgentSession {
    // Resolve and check the whole set before updating any file. Replaying the
    // same script against identical files leaves their modification times alone.
    func writeOutputs(_ outputs: [String: Data], overwrite: Bool) throws {
        let manager = FileManager.default
        var changed: [(URL, Data)] = []
        for key in outputs.keys.sorted() {
            let url = try SceneAsset.resolve(key, root: root), data = outputs[key]!
            if manager.fileExists(atPath: url.path) {
                if try Data(contentsOf: url, options: .mappedIfSafe) == data { continue }
                guard overwrite else { throw Fault("File already exists. Choose a different path or set overwrite for \(key).", code: "fileExists") }
            }
            changed.append((url, data))
        }
        for (url, data) in changed {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: overwrite ? .atomic : .withoutOverwriting)
        }
    }

    func checkKey(_ key: String, kind: String) throws {
        guard !key.isEmpty, key != "cube", key != "sphere", game.shapes[key] == nil,
              game.meridianAssets[key].map({ $0.kind == kind }) ?? true else {
            throw Fault("Choose a nonempty key that is not used for another type of asset: \(key)")
        }
    }

    func writeGroom(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        try checkKey(name, kind: "groom")
        let path = try expanded(a.string("path", default: "@models/" + name + ".groom.json"))
        guard path.lowercased().hasSuffix(".groom.json") else { throw Fault("Use a .groom.json file") }
        let guides = try Catalog.guide.decode(a.array("guides"), at: "guides") { args in
            try JSONDecoder().decode(HairGroom.Guide.self, from: JSONEncoder().encode(args.fields))
        }
        let groom = try HairGroom(origin: a.vector("origin", default: .zero), guides: guides)
        _ = try groom.build()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try writeOutputs([path: encoder.encode(groom)], overwrite: a.bool("overwrite", default: false))
        let asset = SceneAsset(kind: "groom", path: path)
        try game.register(asset, as: name, assetRoot: root)
        return changed(asset)
    }

    func generateHairAtlas(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        try checkKey(name, kind: "texture")
        let path = try expanded(a.string("path", default: "@textures/" + name + ".png"))
        guard path.lowercased().hasSuffix(".png"), let seed = try UInt32(exactly: a.integer("seed", default: 1)) else {
            throw Fault("Use a .png path and an unsigned 32-bit seed")
        }
        let bytes = try HairGroom.atlasPNG(size: a.integer("size", default: 1024), seed: seed,
                                           color: a.vector("color", default: V3(0.048, 0.017, 0.008)))
        try writeOutputs([path: bytes], overwrite: a.bool("overwrite", default: false))
        let asset = SceneAsset(kind: "texture", path: path)
        try game.register(asset, as: name, assetRoot: root)
        return changed(asset)
    }

    private func checkTexturePath(_ path: String, for key: String?) throws {
        _ = try SceneAsset.resolve(path, root: root)
        if let owner = game.meridianAssets.first(where: {
            $0.key != key && $0.value.path.caseInsensitiveCompare(path) == .orderedSame
        }) {
            throw Fault("Choose a different texture path. \(path) is already registered as \(owner.key).")
        }
    }

    func paintTexture(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        try checkKey(name, kind: "texture")
        let path = try expanded(a.string("path", default: "@textures/" + name + ".png"))
        guard path.lowercased().hasSuffix(".png") else { throw Fault("Use a .png output") }
        try checkTexturePath(path, for: name)
        let layers = try Catalog.paintLayer.decode(a.array("layers"), at: "layers") { args in
            try JSONDecoder().decode(TexturePainting.Layer.self, from: JSONEncoder().encode(args.fields))
        }
        let art = try TexturePainting(width: a.integer("width", default: 512), height: a.integer("height", default: 512),
                                      background: a.fields["background"]?.vector("background"), layers: layers)
        try writeOutputs([path: art.png()], overwrite: a.bool("overwrite", default: false))
        let asset = SceneAsset(kind: "texture", path: path)
        try game.register(asset, as: name, assetRoot: root)
        return changed(asset)
    }

    func exportModel(_ args: Arguments) throws -> any Encodable {
        let name = try args.string("name")
        let path = try expanded(args.string("path", default: "@models/" + name + ".glb"))
        guard path.lowercased().hasSuffix(".glb") else { throw Fault("Expected a .glb path") }
        let key = try args.optionalString("registerAs")
        if let key { try checkKey(key, kind: "model") }
        let cell: Float? = try args.fields["cellSize"] == nil ? nil : args.float("cellSize", default: 0)
        let bytes = try game.exportGLB(entity: name, descendants: args.bool("descendants", default: true), cellSize: cell,
                                       bakeBlend: args.bool("bakeBlend", default: true))
        try writeOutputs([path: bytes], overwrite: args.bool("overwrite", default: false))
        let asset = SceneAsset(kind: "model", path: path)
        if let key {
            try game.register(asset, as: key, assetRoot: root)
            return changed(asset)
        }
        return asset
    }

    func refineModel(_ a: Arguments) throws -> any Encodable {
        let input = try expanded(a.string("source")), output = try expanded(a.string("path"))
        let key = try a.optionalString("registerAs")
        if let key { try checkKey(key, kind: "model") }
        let destination = try SceneAsset.resolve(output, root: root)
        guard input.lowercased().hasSuffix(".glb"), output.lowercased().hasSuffix(".glb"),
              input.caseInsensitiveCompare(output) != .orderedSame,
              !game.meridianAssets.contains(where: { $0.key != key && $0.value.path.caseInsensitiveCompare(output) == .orderedSame })
        else { throw Fault("Use distinct GLB paths and a destination not owned by another asset") }
        func localFile(_ relative: String) throws -> URL {
            let local = try SceneAsset.resolve(relative, root: root)
            if draftFiles != nil, let link, !FileManager.default.fileExists(atPath: local.path) {
                return try SceneAsset.resolve(relative, root: link.project.root)
            }
            return local
        }
        let path = try localFile(input)
        guard path.standardizedFileURL != destination.standardizedFileURL else { throw Fault("Preserve the source GLB") }
        let selected = try a.array("parts").map { value -> Int in
            guard case .integer(let index) = value else { throw Fault("Expected integer primitive indices") }
            return index
        }
        let parts = Set(selected)
        guard parts.count == selected.count else { throw Fault("Duplicate primitive index") }
        let budget = try a.integer("triangleBudget", default: 2_000_000)
        let model = try GLBRefinement(data: Data(contentsOf: path, options: .mappedIfSafe))
        let estimate = try model.estimate(parts: parts, triangleBudget: budget)
        var images = [Int:Data]()
        if a.fields["replaceImages"] != nil {
            for (i,value) in try a.array("replaceImages").enumerated() {
                try Catalog.embeddedMap.decode(value, at: "replaceImages[\(i)]") { map in
                    let index = try map.integer("index", default: -1)
                    guard estimate.sourceImages.indices.contains(index), estimate.sourceImages[index].replaceable,
                          images[index] == nil else { throw Fault("Choose a unique, replaceable source image index") }
                    let file = try localFile(expanded(map.string("path")))
                    let png = try Data(contentsOf: file, options: .mappedIfSafe)
                    guard png.starts(with: [137,80,78,71,13,10,26,10]) else { throw Fault("Expected a PNG") }
                    // Validate the payload before publishing any output, including unregistered exports.
                    _ = try Texture2D(data: png, sRGB: false)
                    images[index] = png
                }
            }
        }
        if try a.bool("previewOnly", default: false) { return estimate }
        let data = try model.generate(parts: parts, triangleBudget: budget, images: images)
        let overwrite = try a.bool("overwrite", default: false)
        func publish() throws { try writeOutputs([output:data], overwrite:overwrite) }
        if let key {
            let prepared = try Model(data:data, baseURL:destination.deletingLastPathComponent())
            try game.register(SceneAsset(kind:"model", path:output), as:key, assetRoot:root,
                              mesh:nil, model:prepared, publish:publish)
            return changed(estimate)
        }
        try publish()
        return estimate
    }

    func bakeORM(_ a: Arguments) throws -> any Encodable {
        let path = try expanded(a.string("path"))
        guard path.lowercased().hasSuffix(".png") else { throw Fault("Use a .png path") }
        let key = try a.optionalString("registerAs")
        if let key { try checkKey(key, kind: "orm") }
        try checkTexturePath(path, for: key)
        let roughnessMap = try a.optionalString("roughnessPath").map {
            let path = try expanded($0)
            let candidate = try SceneAsset.resolve(path, root: root)
            let url = try FileManager.default.fileExists(atPath: candidate.path) ? candidate :
                SceneAsset.resolve(path, root: link?.project.root ?? root)
            return try Texture2D(data: Data(contentsOf: url, options: .mappedIfSafe), sRGB: false)
        }
        let zones: [SurfaceZone] = try a.fields["oilZones"] == nil ? [] :
            Catalog.surfaceZone.decode(a.array("oilZones"), at: "oilZones") { zone in
                try SurfaceZone(center: zone.vector("center", default: .zero), spread: zone.vector("spread", default: .zero),
                                weight: zone.float("weight", default: 0))
            }
        let image = try exportMesh(a).bakeORM(size: a.integer("size", default: 512), rays: a.integer("rays", default: 64),
                                               distance: a.float("distance", default: 0.15), occlusion: a.float("amount", default: 1),
                                               roughness: a.float("roughness", default: 0.7), floorRoughness: a.float("floorRoughness", default: 0),
                                               metallic: a.float("metallic", default: 0), roughnessMap: roughnessMap,
                                               oilBase: a.float("oilBase", default: 0), oilZones: zones)
        try writeOutputs([path: image], overwrite: a.bool("overwrite", default: false))
        let asset = SceneAsset(kind: "orm", path: path)
        if let key {
            try game.register(asset, as: key, assetRoot: root)
            return changed(asset)
        }
        return asset
    }

    func generateMaterial(_ args: Arguments) throws -> any Encodable {
        let name = try args.string("name")
        guard !name.isEmpty, let pattern = try MaterialRecipe.Pattern(rawValue: args.string("pattern")),
              let seed = try UInt32(exactly: args.integer("seed", default: 1)) else {
            throw Fault("Expected a material name, a known pattern and an unsigned 32-bit seed")
        }
        let directory = try expanded(args.string("path", default: "@textures/" + name))
        let overwrite = try args.bool("overwrite", default: false)
        let size = try args.integer("size", default: 512)
        var recipe = MaterialRecipe(pattern: pattern, size: size, seed: seed)
        recipe.color = try args.vector("color", default: recipe.color)
        recipe.roughness = try args.float("roughness", default: recipe.roughness)
        recipe.metallic = try args.float("metallic", default: recipe.metallic)
        recipe.wear = try args.float("wear", default: recipe.wear)
        recipe.relief = try args.float("relief", default: recipe.relief)
        recipe.surface = try args.patch("surface", recipe.surface)
        recipe.physicalMaterial = try args.mapName("physicalMaterial", keeping: game.meridianAssets[name + "/color"]?.physicalMaterial)
        let existingHeight = game.meridianAssets[name + "/height"]?.kind == "height"
        recipe.heightMap = try args.bool("heightMap", default: existingHeight) ? true : nil
        try checkTexturePath(directory + "/material.json", for: nil)
        var assets: [String: SceneAsset] = [:]
        var channels = [("color", "texture"), ("normal", "normal"), ("orm", "orm")]
        if recipe.heightMap == true { channels.append(("height", "height")) }
        for (channel, kind) in channels {
            let key = name + "/" + channel, path = directory + "/" + channel + ".png"
            try checkKey(key, kind: kind)
            try checkTexturePath(path, for: key)
            let asset = SceneAsset(kind: kind, path: path, surface: channel == "color" ? recipe.surface : nil,
                                   physicalMaterial: channel == "color" ? recipe.physicalMaterial : nil)
            if channel == "color" { _ = try game.materialUpdates(for: asset, as: key) }
            assets[key] = asset
        }
        if try args.bool("previewOnly", default: false) {
            let estimate = try recipe.storageEstimate()
            return JSON.object(["name": .string(name), "path": .string(directory), "size": .integer(size),
                                "previewOnly": .bool(true), "mipLevels": .integer(estimate.mipLevels),
                                "pixelBytes": .integer(estimate.bytesByMap.values.reduce(0, +)),
                                "bytesByMap": .object(estimate.bytesByMap.mapValues { .integer($0) })])
        }
        // Release the encoded set before allocating any resident mip chain.
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            let maps = try recipe.generate()
            var outputs = [directory + "/material.json": try encoder.encode(recipe),
                           directory + "/color.png": maps.color, directory + "/normal.png": maps.normal,
                           directory + "/orm.png": maps.orm]
            outputs[directory + "/height.png"] = maps.height
            try writeOutputs(outputs, overwrite: overwrite)
        }
        for key in assets.keys.sorted() { try game.register(assets[key]!, as: key, assetRoot: root) }
        return changed(assets)
    }

    func writeMesh(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        try checkKey(name, kind: "mesh")
        let path = try expanded(a.string("path", default: "@models/" + name + ".obj"))
        guard path.lowercased().hasSuffix(".obj") else { throw Fault("Expected a .obj path") }
        let points: [V3] = try a.vectors("positions")
        let coordinates: [V2]? = try a.fields["uvs"] == nil ? nil : a.vectors("uvs")
        let normals: [V3]? = try a.fields["normals"] == nil ? nil : a.vectors("normals")
        let indices = try a.array("indices").map { index -> UInt32 in
            guard case .integer(let i) = index, points.indices.contains(i) else { throw Fault("Triangle index is outside positions") }
            return UInt32(i)
        }
        guard !indices.isEmpty, indices.count.isMultiple(of: 3),
              (coordinates?.count ?? points.count) == points.count,
              (normals?.count ?? points.count) == points.count else {
            throw Fault("Expected complete triangles, with one UV and normal per vertex when supplied")
        }
        let vertices = try points.enumerated().map { i, point in
            let n = normals?[i] ?? V3(0, 1, 0)
            guard length(point).isFinite, length(n).isFinite, length(n) > 0 else { throw Fault("Invalid position or zero normal at vertex \(i)") }
            return Vertex(position: point, normal: normalized(n), uv: coordinates?[i] ?? .zero)
        }
        var mesh = Mesh(vertices: vertices, indices: indices)
        if normals == nil {
            let mode: Mesh.NormalMode
            switch try a.string("smoothing", default: "perVertex") {
            case "flat": mode = .flat
            case "smooth": mode = .smooth
            case "perVertex": mode = .perVertex
            default: throw Fault("Use flat, smooth or perVertex smoothing")
            }
            mesh = try mesh.recalculatingNormals(mode)
        } else if a.fields["smoothing"] != nil {
            throw Fault("Choose either explicit normals or generated smoothing")
        }
        let obj = mesh.exportOBJ()
        let decoded = try Mesh(obj: obj)
        let asset = SceneAsset(kind: "mesh", path: path)
        try game.register(asset, as: name, assetRoot: root, mesh: decoded) {
            try writeOutputs([path: Data(obj.utf8)], overwrite: a.bool("overwrite", default: false))
        }
        return changed(asset)
    }

    func writeScript(_ args: Arguments) throws -> [String: String] {
        let path = try expanded(args.string("path"))
        let commands = try args.array("commands")
        guard path.lowercased().hasSuffix(".jsonl"), !commands.isEmpty else { throw Fault("Expected a .jsonl path and at least one command") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = Data()
        for (i, command) in commands.enumerated() {
            _ = try scriptCommand(command, line: i + 1, script: true)
            let line = try encoder.encode(command)
            guard line.count <= Self.maximumRequestBytes else { throw Fault("Oversized command on line \(i + 1)") }
            data.append(line)
            data.append(10)
        }
        try writeOutputs([path: data], overwrite: args.bool("overwrite", default: false))
        return ["path": path]
    }
}
