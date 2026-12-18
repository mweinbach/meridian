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

    /// The recipe a scene stores: a text shape's system font glyphs copied in.
    public func copyingSystemFont() throws -> ShapeRecipe {
        guard let text, text.systemFont != nil else { return self }
        var copy = self
        copy.text = try text.copyingSystemFont()
        return copy
    }
}
