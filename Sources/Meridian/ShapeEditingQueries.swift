import Foundation

extension Game {
    /// Texture assets by name, for editors that offer one to a stack edit.
    public var textureNames: [String] { assets.textures.keys.sorted() }

    /// The boolean operands and textures a recipe reads, resolved from the scene. Editors that
    /// apply one stack entry at a time pass these to `PolyMesh.applying(_:inputs:)`.
    public func modifierInputs(of recipe: ShapeRecipe) throws -> PolyModifierInputs {
        try assets.shapeInputs(recipe)
    }
}
