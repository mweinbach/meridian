import Foundation
import Meridian

extension Catalog {
    static let paintCommands: [String: Operation] = [
        "paintSurface": Operation("Make or open a surface paint document and edit its layers. A document belongs to one mesh, model or shape, and to one part or to every part sharing a UV layout. Layers are paint (strokes), fill (constant values, a material set or a texture graph, projected by UV, box with optional blend 0...0.5 or sharpness 1...64, or plane) and group; each writes some of color, roughness, metallic, height, emission and occlusion with its own blend and an optional mask painted or generated from curvature, cavity, occlusion, facing, height, noise, part or a map. Saved as @textures/<name>/paint.json. Edits apply in the order remove, replace, add, move. Use paintStrokes to paint and flattenPaint to write the texture set.", required: ["name"], [
            "name": "document and texture set name; the maps register as <name>/color, /normal, /orm and, when used, /height and /emission",
            "source": "mesh, model or shape key with UVs in 0...1. Needed to make a document; fixed afterwards",
            "part": "zero-based model part. Omit to paint every part, which must then share one UV layout without overlap",
            "width": "texels, 256...8192, default 2048. Fixed once made", "height": "texels, 256...8192, default width. Fixed once made",
            "heightScale": "metres of relief at painted height 1, 0.000001...10, default 0.01",
            "normalMap": "texture key of the mesh's own tangent normal map; painted relief is laid over it",
            "base": "values under every layer: color and emission as \"#rrggbb\" sRGB or linear [r,g,b], roughness, metallic, height (-1...1), occlusion",
            "layers": "the whole layer stack, bottom first, replacing every layer",
            "remove": "names of layers to remove",
            "replace": "layers that take the place of the same-named layer. Strokes, pixels, mask strokes and group children are kept when the new layer leaves them out",
            "add": "layers to add on top, or inside group",
            "group": "for add: the group to add into, default the top level",
            "move": "array of {layer, index, group}: put a layer at an index among the top level or a group's layers, 0 at the bottom",
            "previewOnly": "check the edited document and report it without laying a stroke or writing a file",
            "show": "return a picture of the object with the document as it is now, without writing the maps: {views, width, height, shading, yaw, pitch, zoom, target, grid, exposure, backend, png, channel}, as previewAsset takes them. channel shows one map alone and flat: color, roughness, metallic, occlusion, height, emission, normal or mask:<layer>. The reply lists pictures as previewAsset does"
        ]),
        "paintStrokes": Operation("Paint strokes on a paint layer, or on any layer's mask. A stroke is a BrushStroke (radius in metres, strength as flow per dab, falloff, hardness, spacing 0.02...100 radii, pressure response, symmetry) with a tool (paint, erase, blur, smudge, clone), channel values, an opacity the stroke never paints past, an optional stamp, optional paintThrough (with depth limit in metres, default twice the radius) to reach the far side of thin parts without painting surfaces behind them, optional dots (one dab per path point with no interpolation), and a path. A path accepts points (object-space [x,y,z]), uv (normalized [u,v] in 0...1 of the picture), imagePixels (image [x,y] pixels), or pixels (normalized [u,v] with view/preview, whole-image [x,y] with sheet). Reports the 64-texel tiles that changed.", required: ["name", "layer", "strokes"], [
            "name": "paint document",
            "layer": "layer to paint: a paint layer, or with mask any layer",
            "mask": "paint the layer's mask instead: paint sets coverage, erase clears it, default false",
            "strokes": "array of {path, brush, tool, values, mask, opacity, stamp, clone, paintThrough, depth, dots}. path: {points | uv | imagePixels | pixels, view | sheet, picture, pressure, curved}. brush: {radius, strength, falloff, hardness, spacing (0.02...100), pressureRadius, pressureStrength, symmetry}; a stroke with no path gives brush.samples, [{position, normal, pressure}] laid as given. paintThrough: true paints the connected front patch and the first opposing exit face within depth metres (default 2 * radius), stopping before later surfaces. dots: true places one dab at each point without connecting them. values: color and emission as \"#rrggbb\" or linear [r,g,b], roughness, metallic, height, occlusion. mask: mask value 0...1 for mask strokes. stamp: {texture, channel, rotation (follow, fixed, seeded), angle, seed}. clone: object-space offset to copy from",
            "preview": "the previewAsset picture pixel paths were read from, when a path gives no view: {yaw, pitch, zoom, target, width, height} with previewAsset's defaults, framed on the whole source asset",
            "sheet": "pictures of a previewAsset or show reply, for every pixel path that gives neither view nor sheet: pixels are then pixels of that whole image",
            "previewOnly": "lay the paths on the surface and report strokes and samples without painting or writing",
            "show": "return a picture of the object with the document as it is now, without writing the maps: {views, width, height, shading, yaw, pitch, zoom, target, grid, exposure, backend, png, channel}, as previewAsset takes them. channel shows one map alone and flat: color, roughness, metallic, occlusion, height, emission, normal or mask:<layer>. The reply lists pictures as previewAsset does"
        ]),
        "paintInfo": Operation("List a paint document's layers: kind, channels, opacity, blends, visibility, mask, strokes and flattened pixels, as a tree.", required: ["name"], [
            "name": "paint document"
        ]),
        "flattenPaint": Operation("Write a paint document's texture set: color, tangent normal (painted height as detail over the mesh's own normal map), occlusion/roughness/metal and, when used, 16-bit height and emission PNGs, registered as <name>/color, /normal, /orm, /height and /emission so put.material can use them. Also writes the replay cache that keeps reopening fast, and can flatten layers: their strokes become stored pixels.", required: ["name"], [
            "name": "paint document",
            "layers": "names of paint layers or masked layers whose strokes become stored pixels",
            "previewOnly": "report the files and keys without writing or registering",
            "show": "return a picture of the object with the document as it is now, without writing the maps: {views, width, height, shading, yaw, pitch, zoom, target, grid, exposure, backend, png, channel}, as previewAsset takes them. channel shows one map alone and flat: color, roughness, metallic, occlusion, height, emission, normal or mask:<layer>. The reply lists pictures as previewAsset does"
        ])
    ]

    /// JSON schema of a paint operation parameter, or nil for any other operation.
    static func paintParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard paintCommands[operation] != nil else { return nil }
        var shape: [String: JSON]
        switch name {
        case "part": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "width", "height": shape = ["type": .string("integer"), "minimum": .integer(256), "maximum": .integer(8192)]
        case "heightScale": shape = ["type": .string("number"), "minimum": .real(1e-6), "maximum": .real(10)]
        case "mask", "previewOnly": shape = ["type": .string("boolean")]
        case "base", "preview", "show": shape = ["type": .string("object")]
        case "sheet": shape = ["type": .array([.string("array"), .string("object")])]
        case "layers" where operation == "flattenPaint", "remove": shape = ["type": .string("array"), "items": .object(["type": .string("string")])]
        case "layers", "replace", "add", "strokes", "move": shape = ["type": .string("array"), "items": .object(["type": .string("object")])]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

/// Texture lookups a canvas made, so a cached canvas is dropped when any of
/// those textures is registered again.
final class PaintTextureLog: @unchecked Sendable {
    var game: Game
    private(set) var seen: [String: ObjectIdentifier?] = [:]

    init(_ game: Game) { self.game = game }

    func texture(_ key: String) -> Texture2D? {
        let found = game.texture(key)
        seen[key] = found.map(ObjectIdentifier.init)
        return found
    }

    func current(in game: Game) -> Bool {
        seen.allSatisfy { key, id in game.texture(key).map(ObjectIdentifier.init) == id }
    }
}

/// The canvas of a document painted lately, kept between operations.
final class PaintCanvasEntry {
    let name: String
    let root: URL
    /// The saved document the canvas holds.
    var document: Data
    let fingerprint: UInt64
    let canvas: SurfacePaintCanvas
    let log: PaintTextureLog
    /// The maps as textures, made the first time a reply shows the document.
    var display: SurfacePaintDisplay?

    init(name: String, root: URL, document: Data, fingerprint: UInt64, canvas: SurfacePaintCanvas, log: PaintTextureLog) {
        self.name = name
        self.root = root
        self.document = document
        self.fingerprint = fingerprint
        self.canvas = canvas
        self.log = log
    }

    /// Documents whose canvases a session keeps, the last used kept longest.
    static let kept = 4
}

private struct PaintLayerInfo: Encodable {
    let name: String
    let kind: String
    var channels: [String]?
    var opacity: Float?
    var blend: String?
    var channelBlend: [String: String]?
    var visible: Bool?
    var strokes: Int?
    var pixels: String?
    var fill: String?
    var mask: String?
    var layers: [PaintLayerInfo]?
}

private struct PaintReport: Encodable {
    let name: String
    let path: String
    let source: String
    var part: Int?
    let width, height: Int
    var heightScale: Float
    var normalMap: String?
    var layers: [PaintLayerInfo]
    var previewOnly: Bool?
    var layer: String?
    var strokesAdded: Int?
    var samples: Int?
    var tileSize: Int?
    var changedTiles: [Int]?
    var coveredTexels: Int?
    var residentBytes: Int?
    var maps: [String: String]?
    var files: [String]?
    var shown: String?
    var pictures: [PreviewPicture]?
}

extension AgentSession {
    func paintCommand(_ operation: String, _ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        do {
            switch operation {
            case "paintSurface": return try paintSurface(a, renderer: renderer)
            case "paintStrokes": return try paintStrokes(a, renderer: renderer)
            case "paintInfo": return try paintInfo(a)
            default: return try flattenPaint(a, renderer: renderer)
            }
        } catch {
            // A failed operation may leave its canvas part way through a change.
            let name = try? a.string("name")
            paintCanvases.removeAll { name == nil || $0.name == name }
            if let error = error as? ModelingError { throw Fault(error.description) }
            throw error
        }
    }

    /// What `show` asks for: previewAsset's fields, and the map shown alone.
    private func paintShow(_ a: Arguments) throws -> (fields: [String: JSON], map: PaintShownMap?)? {
        guard let value = a.fields["show"] else { return nil }
        guard case .object(var fields) = value else { throw Fault("show must be an object") }
        var map: PaintShownMap?
        if let channel = fields.removeValue(forKey: "channel") {
            guard case .string(let name) = channel, let shown = PaintShownMap(name: name) else {
                throw Fault("show.channel must be color, roughness, metallic, occlusion, height, emission, normal or mask:<layer>")
            }
            map = shown
        }
        let taken: Set<String> = ["name", "material", "animation", "time", "reach"]
        for key in fields.keys.sorted() where Catalog.previewAsset.fields[key] == nil || taken.contains(key) {
            throw Fault("show takes no field \(key)")
        }
        return (fields, map)
    }

    /// Draw the source with the document's maps as they are, through previewAsset.
    private func showPaint(_ canvas: SurfacePaintCanvas, _ request: (fields: [String: JSON], map: PaintShownMap?),
                           renderer: AgentRenderer, into report: inout PaintReport) throws {
        if case .mask(let layer) = request.map, canvas.document.layer(layer) == nil {
            throw Fault("show.channel: no layer named \(layer)")
        }
        let entry = paintCanvases.first { $0.canvas === canvas }
        let display = try entry?.display ?? SurfacePaintDisplay(canvas: canvas)
        entry?.display = display
        display.update()
        if display.shown != request.map { display.show(request.map) }
        let look = display.look
        var material: Material
        if let flat = look.flat {
            material = Material(color: .zero, metallic: 0, roughness: 1, emission: V3(repeating: 1), emissionMap: flat)
        } else {
            material = Material(metallic: 1, roughness: 1, emission: V3(repeating: 1), albedo: look.color, normalMap: look.normal,
                                orm: look.orm, emissionMap: look.emission)
        }
        material.emissionLight = false
        var fields = request.fields
        fields["name"] = .string(canvas.document.source)
        let metrics = try previewAsset(Arguments(fields: fields), renderer: renderer, dressing: material, dressedPart: canvas.document.part)
        report.shown = request.map?.name ?? "material"
        report.pictures = metrics.pictures
    }

    /// The folder of a document: @textures/<name>.
    private func paintFolder(_ name: String) throws -> String {
        guard !name.isEmpty, name.utf8.count <= 128, !name.hasPrefix("."),
              name.allSatisfy({ $0.isLetter || $0.isNumber || "-_ .".contains($0) }) else {
            throw Fault("A paint document name is 1...128 letters, digits, spaces, dots, dashes or underscores")
        }
        return try expanded("@textures/" + name)
    }

    /// A file of the project; a worker draft reads the project's own file until it writes one.
    private func paintFile(_ path: String) -> Data? {
        guard let url = try? SceneAsset.resolve(path, root: root) else { return nil }
        if let data = try? Data(contentsOf: url, options: .mappedIfSafe) { return data }
        guard draftFiles != nil, let link, let original = try? SceneAsset.resolve(path, root: link.project.root) else { return nil }
        return try? Data(contentsOf: original, options: .mappedIfSafe)
    }

    private func loadPaint(_ name: String) throws -> (document: SurfacePaint, bytes: Data, folder: String) {
        let folder = try paintFolder(name)
        guard let bytes = paintFile(folder + "/paint.json") else {
            throw Fault("No paint document named \(name); make one with paintSurface", code: "notFound")
        }
        let document = try SurfacePaint.decode(bytes)
        guard document.name == name else { throw Fault("\(folder)/paint.json holds the document \(document.name)") }
        return (document, bytes, folder)
    }

    private func paintMeshes(_ source: String, part: Int?) throws -> [(index: Int, mesh: Mesh)] {
        if let model = game.model(source) {
            guard let part else { return model.parts.enumerated().map { ($0.offset, $0.element.mesh) } }
            guard model.parts.indices.contains(part) else { throw Fault("part must be in 0..<\(model.parts.count)") }
            return [(part, model.parts[part].mesh)]
        }
        guard let mesh = game.mesh(source) else { throw Fault("No mesh, model or shape named \(source)", code: "notFound") }
        guard part == nil || part == 0 else { throw Fault("part is only valid for model assets") }
        return [(0, mesh)]
    }

    /// The canvas for a saved document, kept from the last operation when
    /// nothing it was built from has changed.
    private func paintCanvas(_ document: SurfacePaint, bytes: Data, folder: String) throws -> SurfacePaintCanvas {
        let surface = try PaintSurface(parts: paintMeshes(document.source, part: document.part))
        if let i = paintCanvases.firstIndex(where: { $0.name == document.name && $0.root == root }) {
            let entry = paintCanvases.remove(at: i)
            if entry.document == bytes, entry.fingerprint == surface.fingerprint, entry.log.current(in: game) {
                entry.log.game = game
                paintCanvases.append(entry)
                return entry.canvas
            }
        }
        let log = PaintTextureLog(game)
        let canvas = try SurfacePaintCanvas(document: document, surface: surface, textures: { log.texture($0) },
                                            files: { self.paintFile(folder + "/" + $0) })
        paintCanvases.append(PaintCanvasEntry(name: document.name, root: root, document: bytes, fingerprint: canvas.fingerprint,
                                              canvas: canvas, log: log))
        if paintCanvases.count > PaintCanvasEntry.kept { paintCanvases.removeFirst(paintCanvases.count - PaintCanvasEntry.kept) }
        return canvas
    }

    /// Save the canvas's document and remember that the canvas holds it.
    private func savePaint(_ canvas: SurfacePaintCanvas, folder: String, extra: [String: Data] = [:]) throws {
        let bytes = try canvas.document.encoded()
        var outputs = extra.reduce(into: [String: Data]()) { $0[folder + "/" + $1.key] = $1.value }
        outputs[folder + "/paint.json"] = bytes
        try writeOutputs(outputs, overwrite: true)
        paintCanvases.first { $0.canvas === canvas }?.document = bytes
    }

    private func decodePaint<T: Decodable>(_ type: T.Type, _ value: JSON, at place: String) throws -> T {
        try SurfacePaint.read(T.self, from: JSONEncoder().encode(value), at: place)
    }

    private func paintLayers(_ a: Arguments, _ key: String) throws -> [PaintLayer] {
        try a.array(key).enumerated().map { try decodePaint(PaintLayer.self, $0.element, at: "\(key)[\($0.offset)]") }
    }

    private func paintSurface(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), show = try paintShow(a)
        let folder = try paintFolder(name)
        let saved = paintFile(folder + "/paint.json")
        var document: SurfacePaint
        let part: Int? = a.fields["part"] == nil ? nil : try a.integer("part", default: 0)
        if let saved {
            document = try SurfacePaint.decode(saved)
            if let source = try a.optionalString("source"), source != document.source { throw Fault("The source of \(name) is fixed: \(document.source)") }
            if a.fields["part"] != nil, part != document.part { throw Fault("The part of \(name) is fixed") }
            if a.fields["width"] != nil, try a.integer("width", default: 0) != document.width { throw Fault("The width of \(name) is fixed: \(document.width)") }
            if a.fields["height"] != nil, try a.integer("height", default: 0) != document.height { throw Fault("The height of \(name) is fixed: \(document.height)") }
        } else {
            guard let source = try a.optionalString("source") else { throw Fault("Give source to make the paint document \(name)") }
            try checkKey(name + "/color", kind: "texture")
            let width = try a.integer("width", default: 2048)
            document = SurfacePaint(name: name, source: source, part: part, width: width, height: try a.integer("height", default: width), layers: [])
        }
        if a.fields["heightScale"] != nil { document.heightScale = try a.float("heightScale", default: 0.01) }
        if let value = a.fields["normalMap"] { document.normalMap = value == .null ? nil : try a.string("normalMap") }
        if let value = a.fields["base"] { document.base = value == .null ? nil : try decodePaint(PaintValues.self, value, at: "base") }
        if a.fields["layers"] != nil { document.layers = try paintLayers(a, "layers") }
        if a.fields["remove"] != nil {
            for (i, value) in try a.array("remove").enumerated() {
                guard case .string(let layer) = value, document.removeLayer(layer) != nil else { throw Fault("remove[\(i)] names no layer") }
            }
        }
        if a.fields["replace"] != nil {
            for layer in try paintLayers(a, "replace") {
                guard document.layer(layer.name) != nil else { throw Fault("replace: no layer named \(layer.name)") }
                try document.replaceLayer(layer)
            }
        }
        if a.fields["add"] != nil {
            let added = try paintLayers(a, "add"), group = try a.optionalString("group")
            if let group, document.layer(group)?.kind != .group { throw Fault("add: no group named \(group)") }
            try document.addLayers(added, group: group)
        } else if a.fields["group"] != nil { throw Fault("group goes with add") }
        if a.fields["move"] != nil {
            for (i, value) in try a.array("move").enumerated() {
                try Catalog.paintMove.decode(value, at: "move[\(i)]") { m in
                    let layer = try m.string("layer"), index = try m.integer("index", default: 0), group = try m.optionalString("group")
                    guard document.layer(layer) != nil else { throw Fault("no layer named \(layer)") }
                    if let group, document.layer(group)?.kind != .group { throw Fault("no group named \(group)") }
                    do { try document.moveLayer(layer, to: index, group: group) } catch let error as ModelingError { throw Fault(error.description) }
                }
            }
        }
        try document.validate()
        var report = paintReport(document, folder: folder)
        if try a.bool("previewOnly", default: false) {
            report.previewOnly = true
            return report
        }
        // Build from the saved document so unchanged layers are kept, then apply the edit.
        let canvas: SurfacePaintCanvas
        if let saved, let old = try? SurfacePaint.decode(saved), old.source == document.source, old.part == document.part {
            canvas = try paintCanvas(old, bytes: saved, folder: folder)
            _ = try canvas.update(document) { self.paintFile(folder + "/" + $0) }
        } else {
            paintCanvases.removeAll { $0.name == name && $0.root == root }
            canvas = try paintCanvas(document, bytes: try document.encoded(), folder: folder)
        }
        try savePaint(canvas, folder: folder)
        report.coveredTexels = canvas.coveredTexels
        report.residentBytes = canvas.residentBytes
        if let show { try showPaint(canvas, show, renderer: renderer, into: &report) }
        return report
    }

    private func paintStrokes(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let (document, bytes, folder) = try loadPaint(a.string("name"))
        let show = try paintShow(a), sheet = a.fields["sheet"]
        let layer = try a.string("layer"), onMask = try a.bool("mask", default: false)
        guard let definition = document.layer(layer) else { throw Fault("No layer named \(layer) in \(document.name)") }
        if !onMask, definition.kind != .paint {
            throw Fault("layer \(layer) is a \(definition.kind.rawValue) layer; strokes go on paint layers or, with mask, on masks")
        }
        let preview: InspectionView? = try a.fields["preview"].map { value in
            try Catalog.paintPreview.decode(value, at: "preview") { p in
                var low = V3(repeating: .infinity), high = -low
                for (_, mesh) in try paintMeshes(document.source, part: nil) {
                    for vertex in mesh.vertices {
                        low = pointwiseMin(low, vertex.position)
                        high = pointwiseMax(high, vertex.position)
                    }
                }
                var view = InspectionView(framing: low, high, yaw: try p.float("yaw", default: 0.26), pitch: try p.float("pitch", default: -0.065),
                                          zoom: try p.float("zoom", default: 1), width: try p.integer("width", default: 640),
                                          height: try p.integer("height", default: 640))
                view.target = try p.vector("target", default: view.target)
                try view.validate()
                return view
            }
        }
        let canvas = try paintCanvas(document, bytes: bytes, folder: folder)
        var strokes: [PaintStroke] = [], samples = 0
        for (i, value) in try a.array("strokes").enumerated() {
            let place = "layer \(layer) stroke \(i)"
            guard case .object(var fields) = value else { throw Fault("strokes[\(i)] must be an object") }
            guard let pathValue = fields.removeValue(forKey: "path") else {
                // Samples as a pen gave them, such as a stroke copied from a Studio document, are laid as given.
                let stroke = try decodePaint(PaintStroke.self, .object(fields), at: place)
                guard !stroke.brush.samples.isEmpty else { throw Fault("\(place): give a path object, or brush.samples") }
                do { try stroke.brush.validate() } catch let error as ModelingError { throw Fault("\(place): \(error.description)") }
                samples += stroke.brush.samples.count
                strokes.append(stroke)
                continue
            }
            guard case .object(var pathFields) = pathValue else { throw Fault("\(place): path must be an object") }
            let pathSheet = pathFields.removeValue(forKey: "sheet"), picture = pathFields.removeValue(forKey: "picture")
            let rawView = pathFields["view"]
            var path = try decodePaint(BrushPath.self, .object(pathFields), at: place + " path")
            if path.hasPictureCoordinates {
                guard path.points == nil else { throw Fault("\(place): pass exactly one of: \(BrushPath.acceptedForms)") }
                let chosenSheet = pathSheet ?? (rawView == nil ? sheet : nil)
                let resolved = try resolvePictureCoordinates(
                    uv: path.uv, imagePixels: path.imagePixels, pixels: path.pixels,
                    sheet: chosenSheet, picture: picture, view: rawView, preview: nil,
                    defaultView: chosenSheet == nil ? preview : nil, at: place
                )
                path.uv = resolved.uvs
                path.pixels = nil
                path.imagePixels = nil
                path.view = resolved.view
            } else if pathSheet != nil || picture != nil {
                throw Fault("\(place): sheet and picture go with uv, imagePixels or pixels")
            }
            let stroke = try decodePaint(PaintStroke.self, .object(fields), at: place)
            guard stroke.brush.samples.isEmpty else { throw Fault("\(place): give the stroke's samples as path") }
            guard stroke.brush.radius.isFinite, stroke.brush.radius > 0 else { throw Fault("\(place): radius must be above 0 m") }
            let runs: [[BrushSample]]
            if stroke.dots == true {
                guard path.curved != true else { throw Fault("\(place): dots places one dab per point and does not use curved") }
                runs = [try path.pointSamples(on: canvas.surfaceTree)]
            } else {
                runs = try path.samples(on: canvas.surfaceTree, step: stroke.brush.radius * 0.25)
            }
            for run in runs {
                var piece = stroke
                piece.brush.samples = run
                samples += run.count
                strokes.append(piece)
            }
        }
        var report = paintReport(document, folder: folder)
        report.layer = layer
        report.strokesAdded = strokes.count
        report.samples = samples
        if try a.bool("previewOnly", default: false) {
            report.previewOnly = true
            return report
        }
        let tiles = try canvas.paint(strokes, layer: layer, mask: onMask)
        try savePaint(canvas, folder: folder)
        report.layers = paintReport(canvas.document, folder: folder).layers
        report.tileSize = canvas.tileSize
        report.changedTiles = tiles
        if let show { try showPaint(canvas, show, renderer: renderer, into: &report) }
        return report
    }

    private func paintInfo(_ a: Arguments) throws -> any Encodable {
        let (document, _, folder) = try loadPaint(a.string("name"))
        var report = paintReport(document, folder: folder)
        let files = ["color", "normal", "orm", "height", "emission"].filter { paintFile(folder + "/" + $0 + ".png") != nil }
        report.files = files.map { folder + "/" + $0 + ".png" }
        return report
    }

    private func flattenPaint(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let (document, bytes, folder) = try loadPaint(a.string("name"))
        let show = try paintShow(a)
        let names: [String] = try a.fields["layers"] == nil ? [] : a.array("layers").enumerated().map { i, value in
            guard case .string(let layer) = value, document.layer(layer) != nil else { throw Fault("layers[\(i)] names no layer of \(document.name)") }
            return layer
        }
        for (map, kind) in Game.paintMapKinds {
            let key = document.name + "/" + map, path = folder + "/" + map + ".png"
            try checkKey(key, kind: kind)
            if let owner = game.meridianAssets.first(where: { $0.key != key && $0.value.path.caseInsensitiveCompare(path) == .orderedSame }) {
                throw Fault("Choose a different paint name. \(path) is already registered as \(owner.key).")
            }
        }
        var report = paintReport(document, folder: folder)
        if try a.bool("previewOnly", default: false) {
            report.previewOnly = true
            report.maps = ["color", "normal", "orm"].reduce(into: [:]) { $0[document.name + "/" + $1] = folder + "/" + $1 + ".png" }
            return report
        }
        let canvas = try paintCanvas(document, bytes: bytes, folder: folder)
        let extra = try canvas.flattenOutputs(names)
        try savePaint(canvas, folder: folder, extra: extra)
        let maps = extra.keys.filter { $0.hasSuffix(".png") }.map { String($0.dropLast(4)) }
        let registered = try game.registerPaintMaps(maps, name: document.name, folder: folder, assetRoot: root)
        report = paintReport(canvas.document, folder: folder)
        report.maps = registered
        report.files = extra.keys.sorted().map { folder + "/" + $0 }
        if let show { try showPaint(canvas, show, renderer: renderer, into: &report) }
        // Registering the maps replaces textures the canvas may read; keep it only if it read none of them.
        paintCanvases.removeAll { $0.canvas === canvas && !$0.log.current(in: game) }
        return changed(report)
    }

    private func paintReport(_ document: SurfacePaint, folder: String) -> PaintReport {
        func info(_ layer: PaintLayer) -> PaintLayerInfo {
            var entry = PaintLayerInfo(name: layer.name, kind: layer.kind.rawValue)
            entry.channels = layer.channels?.map(\.rawValue)
            entry.opacity = layer.opacity
            entry.blend = layer.blend?.rawValue
            entry.channelBlend = layer.channelBlend?.mapValues(\.rawValue)
            entry.visible = layer.visible
            entry.strokes = layer.strokes?.count
            entry.pixels = layer.pixels
            if let fill = layer.fill {
                var parts: [String] = []
                if let values = fill.values { parts.append("values " + values.channels.map(\.rawValue).joined(separator: " ")) }
                if let material = fill.material { parts.append("material " + material) }
                if let graph = fill.graph { parts.append("graph " + graph.outputs.keys.sorted().joined(separator: " ")) }
                parts.append("by " + (fill.projection ?? .uv).rawValue)
                entry.fill = parts.joined(separator: ", ")
            }
            if let mask = layer.mask {
                var parts: [String] = []
                if let base = mask.base { parts.append("base \(base)") }
                for g in mask.generators ?? [] { parts.append((g.combine ?? .multiply).rawValue + " " + g.kind.rawValue) }
                if let strokes = mask.strokes { parts.append("\(strokes.count) strokes") }
                if let pixels = mask.pixels { parts.append("pixels " + pixels) }
                entry.mask = parts.joined(separator: ", ")
            }
            entry.layers = layer.layers?.map(info)
            return entry
        }
        return PaintReport(name: document.name, path: folder + "/paint.json", source: document.source, part: document.part,
                           width: document.width, height: document.height, heightScale: document.resolvedHeightScale,
                           normalMap: document.normalMap, layers: document.layers.map(info))
    }
}

extension Catalog {
    static let paintMove = Operation("Move one paint layer.", required: ["layer", "index"], [
        "layer": "layer name", "index": "position among its new siblings, 0 at the bottom", "group": "group to move into, default the top level"
    ])
    static let paintPreview = Operation("The previewAsset picture a pixel path was read from.", [
        "yaw": "radians, default 0.26", "pitch": "radians, default -0.065; negative pitch looks from above, positive from below", "zoom": "0.25...50, default 1",
        "target": "model-space [x,y,z] at the middle, default the center", "width": "pixels, default 640", "height": "pixels, default 640"
    ])
}
