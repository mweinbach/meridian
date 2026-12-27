import Foundation
import Meridian

extension Catalog {
    /// Editing the splines of curve, text and loft shapes, and reading SVG drawings and fonts.
    static let splineCommands: [String: Operation] = [
        "curveEdit": Operation("Edit the splines of a curve, text or loft shape, then rebuild it. Choose a point by index or by near, a position in the shape's own coordinates; positions are metres. Studio's curve edit mode makes the same edits.", required: ["name", "action"], [
            "name": "shape key",
            "target": "splines (curve, default), bevel (a curve's custom section), path (text, default), sections (loft, default) or rail (loft)",
            "action": SplineEdit.Action.allCases.map(\.rawValue).joined(separator: " | ") + ". add appends position (prepends with point 0); insert splits a span at t or nearest near without changing the shape; move sets position or adds by; remove keeps the shape as near as it can; handle sets kind, or side in|out with offset; radius, tilt (radians) and weight take value; split cuts at a point; join merges spline other at their nearest ends; fillet rounds a corner with radius value; offset moves the spline value metres to its left in the XY plane; addSpline adds points; removeSpline deletes the spline",
            "spline": "spline index, default the one nearest near, else 0",
            "point": "point index", "near": "[x,y,z] to choose the nearest point, or for insert the nearest place on the curve",
            "position": "[x,y,z]", "by": "[x,y,z] offset for move", "t": "spline parameter for insert: span k runs from k to k+1",
            "kind": "handle kind: auto | vector | aligned | free", "side": "in | out", "offset": "[x,y,z] handle offset from its point",
            "value": "number for radius, tilt, weight, fillet or offset",
            "other": "spline index to join", "points": "addSpline: points, each [x,y,z] or {position, in, out, handle, radius, tilt, weight}",
            "closed": "addSpline: close the new spline", "type": "addSpline: bezier (default), nurbs or poly"
        ]),
        "importSVG": Operation("Make a curve shape from an SVG drawing: paths, rect, circle, ellipse, line, polyline and polygon through groups, transforms, use of defs and symbols, and nested svg viewports, styled by attributes, <style> rules (type, class and id selectors) and style attributes. Filled shapes become a filled curve (each kept under its own fill rule, holes and all) that can be extruded and bevelled; with several fill colours each colour becomes a part, later shapes cutting away what they cover. A drawing with no fills becomes tubes along its strokes, or with strokes ribbon, filled stroke areas. The reply lists each part's colour (hex and linear RGB) and notes on what was approximated, such as gradients (first stop) and clip paths (ignored). The drawing's y axis is turned up and it lies in the XY plane facing +Z.", required: ["name"], [
            "name": "new shape key", "path": "an .svg file in the workspace or project", "svg": "the SVG text itself, instead of path",
            "size": "fit the larger side of the drawing to this many metres", "scale": "metres per SVG unit, default 0.001",
            "center": "move the drawing's center to the origin, default true",
            "depth": "extrude filled areas this many metres along Z, default 0 (flat)",
            "bevel": "{width, depth, segments, round} bevel of extruded edges", "caps": "ngons (default) or triangles",
            "radius": "tube size for strokes, as a multiple of half the stroke width, default 1",
            "colors": "unite (one part) or parts (a part per fill colour in painter's order); default parts when fills use more than one colour",
            "strokes": "tube (default: strokes are swept when nothing is filled, else skipped) or ribbon (strokes become filled areas with their width, joins and caps)",
            "resolution": "spline segments per span (integer) or {\"error\": metres}"
        ]),
        "fontInfo": Operation("Read a font file or an installed font (macOS): its family, metrics, glyph count, kerning, and whether its licence lets its outlines be copied into a scene.", [
            "path": "a .ttf, .otf or .ttc file in the workspace or project", "font": "a font asset key", "systemFont": "an installed font's name (macOS)",
            "face": "font index in a collection, default 0", "sample": "characters to report advances and kerning for, default AV"
        ]),
    ]
}

private struct SplineReport: Encodable {
    struct Line: Encodable {
        let points: Int
        let closed: Bool
        let kind: String
        let length: Float
    }
    let name, target: String
    let splines: [Line]
    let vertices, faces: Int
}

private struct SVGReport: Encodable {
    struct Part: Encodable {
        let part: Int
        let hex: String
        let linear: [Double]
    }
    let name: String
    let splines, points: Int
    let filled: Bool
    let skipped: [String: Int]
    let bounds: [[Double]]
    let vertices, faces: Int
    let parts: [Part]?
    let notes: [String]?
}

/// A reply with `base`'s fields; when a planar bevel had to narrow, `bevelNarrowed` and `narrowestBevel` (meters);
/// for text, `fonts`, the fonts its glyphs come from.
struct ShapeNoted<Base: Encodable>: Encodable {
    let base: Base
    let narrowest: Double?
    let fonts: [String]?
    enum Keys: String, CodingKey { case bevelNarrowed, narrowestBevel, fonts }
    func encode(to encoder: Encoder) throws {
        try base.encode(to: encoder)
        var c = encoder.container(keyedBy: Keys.self)
        if let narrowest {
            try c.encode(true, forKey: .bevelNarrowed)
            try c.encode(Float(narrowest), forKey: .narrowestBevel)
        }
        try c.encodeIfPresent(fonts, forKey: .fonts)
    }
}

private struct FontReport: Encodable {
    let family, postScriptName: String
    let unitsPerEm, ascender, descender, lineGap, glyphs: Int
    let embedding: Int
    let copyable: Bool
    let refusal: String?
    let advances: [String: Int]
    let kerning: [String: Int]
    let missing: [String]
}

extension AgentSession {
    func splineOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "curveEdit": return try curveEdit(a)
        case "importSVG": return try importSVG(a)
        default: return try fontInfo(a)
        }
    }

    /// `base` with a note when shape `shape`'s bevel narrowed where its outline is thin, and a text's fonts.
    func noted<T: Encodable>(_ base: T, shape: String) throws -> ShapeNoted<T> {
        ShapeNoted(base: base, narrowest: try game.shapeBevelNarrowest(shape), fonts: try game.shapeFontsUsed(shape))
    }

    private func curveEdit(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        guard let recipe = game.shapes[name] else { throw Fault("No shape named \(name)", code: "notFound") }
        var fields: [String: JSON] = [:]
        for key in ["action", "spline", "point", "near", "position", "by", "t", "kind", "side", "offset", "value", "other",
                    "points", "closed", "type"] { fields[key] = a.fields[key] }
        let edit: SplineEdit
        do { edit = try JSONDecoder().decode(SplineEdit.self, from: JSONEncoder().encode(fields)) }
        catch let error as DecodingError { throw Fault("The curve edit has a value of the wrong type: \(Self.explain(error))") }
        let target: SplineTarget?
        if let text = try a.optionalString("target") {
            guard let t = SplineTarget(rawValue: text) else {
                throw Fault("target must be one of \(SplineTarget.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            target = t
        } else { target = nil }
        try game.editCurve(name, edit, target: target)
        let used = target ?? SplineTarget.default(for: recipe.kind)!
        let splines = try used.splines(in: game.shapes[name]!)
        let mesh = try game.shapePolygons(name)
        return changed(SplineReport(
            name: name, target: used.rawValue,
            splines: splines.map { .init(points: $0.points.count, closed: $0.isClosed, kind: $0.type.rawValue, length: Float($0.arcLength)) },
            vertices: mesh.vertexCount, faces: mesh.faceCount))
    }

    /// Text of an .svg or font file given by path, from the workspace or the project.
    private func sourceFile(_ path: String) throws -> URL {
        let expanded = try expanded(path)
        if let project = link?.project, let url = try? SceneAsset.resolve(expanded, root: project.root),
           FileManager.default.fileExists(atPath: url.path) { return url }
        return try workspaceURL(path)
    }

    private func importSVG(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name")
        guard (a.fields["path"] == nil) != (a.fields["svg"] == nil) else { throw Fault("Give path or svg, one of them") }
        let text: String
        if let path = try a.optionalString("path") {
            let url = try sourceFile(path)
            guard url.pathExtension.lowercased() == "svg" else { throw Fault("Expected an .svg file") }
            text = try String(contentsOf: url, encoding: .utf8)
        } else {
            text = try a.string("svg")
        }
        var importer = SVGImport(center: try a.bool("center", default: true))
        if a.fields["size"] != nil { importer.size = try a.double("size", default: 1, in: 1e-6...1e6) }
        if a.fields["scale"] != nil { importer.scale = try a.double("scale", default: 0.001, in: 1e-9...1e6) }
        if let text = try a.optionalString("colors") {
            guard let colors = SVGImport.Colors(rawValue: text) else { throw Fault("colors must be unite or parts") }
            importer.colors = colors
        }
        if let text = try a.optionalString("strokes") {
            guard let strokes = SVGImport.Strokes(rawValue: text) else { throw Fault("strokes must be tube or ribbon") }
            importer.strokes = strokes
        }
        let drawing = try importer.read(text)
        var curve = CurveShape(splines: drawing.splines, resolution: try a.patch("resolution", nil))
        if drawing.filled {
            curve.fill = CurveFill(depth: a.fields["depth"] == nil ? nil : try a.float("depth", default: 0),
                                   bevel: try a.patch("bevel", nil), caps: try a.patch("caps", nil), parts: drawing.splineParts)
        } else {
            curve.bevel = CurveBevel(radius: try a.float("radius", default: 1), sides: 12)
        }
        var recipe = ShapeRecipe(kind: "curve")
        recipe.curve = curve
        try game.modelShape(recipe, as: name)
        let mesh = try game.shapePolygons(name)
        return changed(try noted(SVGReport(
            name: name, splines: drawing.splines.count, points: drawing.splines.reduce(0) { $0 + $1.points.count },
            filled: drawing.filled, skipped: drawing.skipped,
            bounds: [[drawing.low.x, drawing.low.y], [drawing.high.x, drawing.high.y]],
            vertices: mesh.vertexCount, faces: mesh.faceCount,
            parts: drawing.parts.isEmpty ? nil : drawing.parts.enumerated().map { k, p in
                .init(part: k, hex: p.hex, linear: [p.linear.x, p.linear.y, p.linear.z].map { ($0 * 10000).rounded() / 10000 })
            },
            notes: drawing.notes.isEmpty ? nil : drawing.notes), shape: name))
    }

    private func fontInfo(_ a: Arguments) throws -> any Encodable {
        let given = ["path", "font", "systemFont"].filter { a.fields[$0] != nil }
        guard given.count == 1 else { throw Fault("Give one of path, font or systemFont") }
        let font: FontFile
        if let path = try a.optionalString("path") {
            font = try FontFile(data: Data(contentsOf: try sourceFile(path)), index: try a.integer("face", default: 0))
        } else if let key = try a.optionalString("font") {
            guard let asset = game.meridianAssets[key], asset.kind == "font" else { throw Fault("No font asset named \(key)", code: "notFound") }
            font = try FontFile(data: Data(contentsOf: try SceneAsset.resolve(asset.path, root: root)), index: try a.integer("face", default: 0))
        } else {
            font = try TextShape.systemFont(try a.string("systemFont"))
        }
        let sample = Array((try a.optionalString("sample") ?? "AV").unicodeScalars.prefix(64))
        var advances: [String: Int] = [:], kerning: [String: Int] = [:], missing: [String] = []
        for c in sample {
            if let g = font.glyph(for: c) { advances[String(Character(c))] = font.advance(g) } else { missing.append(String(Character(c))) }
        }
        for (l, r) in zip(sample, sample.dropFirst()) {
            if let gl = font.glyph(for: l), let gr = font.glyph(for: r) { kerning[String(Character(l)) + String(Character(r))] = font.kerning(gl, gr) }
        }
        return FontReport(family: font.family, postScriptName: font.postScriptName, unitsPerEm: font.unitsPerEm,
                          ascender: font.ascender, descender: font.descender, lineGap: font.lineGap, glyphs: font.glyphCount,
                          embedding: font.embedding, copyable: font.allowsCopyingOutlines, refusal: font.copyRefusal,
                          advances: advances, kerning: kerning, missing: missing)
    }
}

extension Catalog {
    /// JSON schema of the spline operations' fields, and of the shape fields they add.
    static func splineParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        if let field = sketchParameter(name, description, operation: operation) { return field }
        let point: [String: JSON] = ["type": .string("array"), "items": .object(["type": .string("number")]),
                                     "minItems": .integer(3), "maxItems": .integer(3)]
        var shape: [String: JSON]
        switch (operation, name) {
        case ("shape", "curve"), ("shape", "text"), ("shape", "loft"), ("importSVG", "bevel"):
            shape = ["type": .string("object")]
        case ("importSVG", "resolution"): shape = ["type": .array([.string("integer"), .string("object")])]
        case ("curveEdit", "action"): shape = ["type": .string("string"), "enum": .array(SplineEdit.Action.allCases.map { .string($0.rawValue) })]
        case ("curveEdit", "target"): shape = ["type": .string("string"), "enum": .array(SplineTarget.allCases.map { .string($0.rawValue) })]
        case ("curveEdit", "kind"): shape = ["type": .string("string"), "enum": .array(SplineHandle.allCases.map { .string($0.rawValue) })]
        case ("curveEdit", "side"): shape = ["type": .string("string"), "enum": .array([.string("in"), .string("out")])]
        case ("curveEdit", "type"): shape = ["type": .string("string"), "enum": .array(["bezier", "nurbs", "poly"].map(JSON.string))]
        case ("curveEdit", "near"), ("curveEdit", "position"), ("curveEdit", "by"), ("curveEdit", "offset"): shape = point
        case ("curveEdit", "spline"), ("curveEdit", "point"), ("curveEdit", "other"), ("fontInfo", "face"):
            shape = ["type": .string("integer"), "minimum": .integer(0)]
        case ("curveEdit", "t"), ("curveEdit", "value"), ("importSVG", "depth"), ("importSVG", "radius"):
            shape = ["type": .string("number")]
        case ("importSVG", "size"), ("importSVG", "scale"): shape = ["type": .string("number"), "exclusiveMinimum": .integer(0)]
        case ("curveEdit", "closed"), ("importSVG", "center"): shape = ["type": .string("boolean")]
        case ("curveEdit", "points"): shape = ["type": .string("array"), "minItems": .integer(1), "maxItems": .integer(16384)]
        case ("importSVG", "caps"): shape = ["type": .string("string"), "enum": .array([.string("ngons"), .string("triangles")])]
        case ("importSVG", "colors"): shape = ["type": .string("string"), "enum": .array(SVGImport.Colors.allCases.map { .string($0.rawValue) })]
        case ("importSVG", "strokes"): shape = ["type": .string("string"), "enum": .array(SVGImport.Strokes.allCases.map { .string($0.rawValue) })]
        case (_, _) where splineCommands[operation] != nil: shape = ["type": .string("string")]
        default: return nil
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}
