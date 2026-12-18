import Foundation
import Meridian

extension Catalog {
    static let uvLayout = Operation("Measure a shape's texture layout island by island (stretch, angle and area distortion, "
        + "flipped faces, overlap, texel density, use of the square) and draw it as a picture: islands tinted or coloured by "
        + "stretch, borders, marked seams, an optional texture or checker underneath and island numbers. Returns an inline "
        + "image over MCP. Change layouts with shapeEdits kinds seam and uv*; a model or mesh asset needs a shape first.",
                                    required: ["name"], [
        "name": "shape key", "upTo": "edits to apply, default all",
        "resolution": "texture width in texels for density, coverage and margins, 16...16384, default 1024",
        "tiles": "texture tiles in a row along u, 1...100, default 1",
        "select": "optional PolySelector: faces measured and drawn, default all",
        "highlight": "optional PolySelector: faces drawn highlighted",
        "color": "islands | stretch | angle | plain, default islands",
        "texture": "texture asset key drawn underneath", "checker": "grey checker underneath, default false",
        "labels": "island numbers, default true", "edges": "every face edge as well as borders, default true",
        "width": "picture width, 64...2048, default 512", "height": "picture height, 64...2048, default from the window",
        "low": "[u,v] top-left of the window, default fits the tiles and islands", "high": "[u,v] bottom-right of the window",
        "islands": "islands listed in the reply, 0...1000, default 64", "png": "also save the picture here",
    ])
}

extension AgentSession {
    func uvLayout(_ a: Arguments) throws -> any Encodable {
        struct Window: Encodable { let width, height: Int; let low, high: V2 }
        struct Report: Encodable {
            let edits, applied: Int
            let layout: UVLayoutMetrics
            let listed: Int
            let picture: Window
        }
        let name = try a.string("name"), recipe = try editedShape(name)
        let total = recipe.edits?.count ?? 0, upTo = try a.integer("upTo", default: total)
        let resolution = try a.integer("resolution", default: 1024), tiles = try a.integer("tiles", default: 1)
        let limit = try a.integer("islands", default: 64), width = try a.integer("width", default: 512)
        guard (0...1000).contains(limit) else { throw Fault("islands must be within 0...1000") }
        guard (64...2048).contains(width) else { throw Fault("width must be within 64...2048") }
        let height: Int? = a.fields["height"] == nil ? nil : try a.integer("height", default: width)
        if let height, !(64...2048).contains(height) { throw Fault("height must be within 64...2048") }
        do {
            let mesh = try game.shapePolygons(name, upTo: upTo)
            let shown = try (a.patch("select", nil) as PolySelector?).map { try mesh.select($0) }
            let faces = shown.map { mesh.converting($0, to: .face).mask }
            var metrics = try mesh.uvLayout(resolution: resolution, tiles: tiles, faces: faces)
            var options = UVPictureOptions()
            options.width = width
            options.height = height
            options.tiles = tiles
            options.color = try a.string("color", default: "islands")
            options.checker = try a.bool("checker", default: false)
            options.labels = try a.bool("labels", default: true)
            options.edges = try a.bool("edges", default: true)
            options.faces = faces
            options.selected = try (a.patch("highlight", nil) as PolySelector?).map { try mesh.converting(mesh.select($0), to: .face).mask }
            if let key = try a.optionalString("texture") {
                guard let texture = game.texture(key) else { throw Fault("No texture named \(key)", code: "notFound") }
                options.texture = texture
            }
            if a.fields["low"] != nil || a.fields["high"] != nil {
                guard a.fields["low"] != nil, a.fields["high"] != nil else { throw Fault("Give both low and high, or neither") }
                options.low = try a.vector("low", default: V2.zero)
                options.high = try a.vector("high", default: V2.one)
            }
            let picture = try mesh.uvPicture(options)
            let png = picture.png()
            if let path = try a.optionalString("png") { try png.write(to: file(path, suffix: ".png"), options: .atomic) }
            onPicture?(png)
            let listed = min(limit, metrics.perIsland.count)
            metrics.perIsland = Array(metrics.perIsland.prefix(listed))
            return Report(edits: total, applied: upTo, layout: metrics, listed: listed,
                          picture: Window(width: picture.width, height: picture.height, low: picture.low, high: picture.high))
        } catch let error as ModelingError { throw Fault(error.description) }
    }
}

extension Catalog {
    /// MCP schemas for `uvLayout`'s fields.
    static func uvParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard operation == "uvLayout" else { return nil }
        func number(_ low: Double, _ high: Double) -> [String: JSON] {
            ["type": .string("integer"), "minimum": .real(low), "maximum": .real(high)]
        }
        var shape: [String: JSON]
        switch name {
        case "name", "texture", "png": shape = ["type": .string("string")]
        case "upTo": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "resolution": shape = number(16, 16384)
        case "tiles": shape = number(1, 100)
        case "width", "height": shape = number(64, 2048)
        case "islands": shape = number(0, 1000)
        case "select", "highlight": shape = ["type": .string("object")]
        case "color": shape = ["type": .string("string"), "enum": .array(UVPictureOptions.colors.map(JSON.string))]
        case "checker", "labels", "edges": shape = ["type": .string("boolean")]
        case "low", "high":
            shape = ["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(2), "maxItems": .integer(2)]
        default: return nil
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}
