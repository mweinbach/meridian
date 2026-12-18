import Foundation

/// Shapes generated from curves: kind `curve` from splines, `text` from a
/// string and a font, `loft` through sections or a NURBS patch. Each gives
/// ordinary polygons, so edits and smoothing continue from them.
extension ShapeRecipe {
    public static let generatedKinds = ["curve", "text", "loft"]

    public var isGenerated: Bool { Self.generatedKinds.contains(kind) }

    /// The generated polygons, or nil for other kinds.
    func generatedPolygons(_ inputs: PolyModifierInputs) throws -> PolyMesh? {
        guard (kind == "curve") == (curve != nil), (kind == "text") == (text != nil), (kind == "loft") == (loft != nil) else {
            throw ModelingError("Kind \(kind) carries \(isGenerated ? "its own field: \(kind)" : "no curve, text or loft field")")
        }
        switch kind {
        case "curve": return try curve!.polygons()
        case "text": return try text!.polygons(fonts: inputs.fonts)
        case "loft": return try loft!.polygons()
        default: return nil
        }
    }

    /// How narrow a curve fill's or a text's bevel became where the outline is too thin for its full width;
    /// nil when it kept its width everywhere, or for other kinds.
    func bevelNarrowest(_ inputs: PolyModifierInputs) throws -> Double? {
        switch kind {
        case "curve": return try curve?.bevelNarrowest()
        case "text": return try text?.bevelNarrowest(fonts: inputs.fonts)
        default: return nil
        }
    }

    /// The recipe a scene stores: a text shape's system font glyphs copied in.
    public func copyingSystemFont() throws -> ShapeRecipe {
        guard let text, text.systemFont != nil else { return self }
        var copy = self
        copy.text = try text.copyingSystemFont()
        return copy
    }
}

extension Game {
    /// How narrow shape `key`'s bevel became where its outline is too thin for the full width, in meters;
    /// nil when it kept its width everywhere or the shape has no planar bevel.
    public func shapeBevelNarrowest(_ key: String) throws -> Double? {
        guard let recipe = assets.shapes[key] else { throw SceneError.missingAsset(key) }
        return try recipe.bevelNarrowest(assets.shapeInputs(recipe))
    }

    /// The fonts a text shape's glyphs come from, main font first; nil for other kinds.
    public func shapeFontsUsed(_ key: String) throws -> [String]? {
        guard let recipe = assets.shapes[key] else { throw SceneError.missingAsset(key) }
        guard let text = recipe.text else { return nil }
        return text.fontsUsed(fonts: try assets.shapeInputs(recipe).fonts)
    }
}
