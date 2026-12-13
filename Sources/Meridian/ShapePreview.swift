import Foundation

extension Game {
    /// The polygon mesh a recipe would build in this scene after its first
    /// `upTo` edits (default all), with its source, boolean operands and
    /// textures resolved. For a recipe that is being edited and not stored yet.
    public func polygons(of recipe: ShapeRecipe, upTo: Int? = nil) throws -> PolyMesh {
        try recipe.polygons(source: assets.shapeSource(recipe), inputs: assets.shapeInputs(recipe), upTo: upTo)
    }
}
