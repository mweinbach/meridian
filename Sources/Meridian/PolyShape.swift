import Foundation

extension ShapeRecipe {
    /// The polygon mesh an edited recipe renders: its primitive (or, for kind
    /// `mesh`, the `source` mesh) welded into polygons, then the first `upTo`
    /// edits (default all). Studio edit mode and agent queries inspect this.
    public func polygons(source base: Mesh? = nil, inputs: PolyModifierInputs = .init(), upTo: Int? = nil) throws -> PolyMesh {
        guard kind != "hair" else { throw ModelingError("Hair cannot carry polygon edits") }
        guard (kind == "mesh") == (source != nil) else { throw ModelingError("Only a mesh recipe names a source") }
        guard sourcePart == nil || kind == "mesh" else { throw ModelingError("Only a mesh recipe names a source part") }
        guard smoothing.map({ (0...Float.pi).contains($0) }) != false else {
            throw ModelingError("Smoothing must be 0...π radians")
        }
        let stack = edits ?? []
        guard stack.count <= PolyEdit.maximumStack else { throw ModelingError("Expected at most \(PolyEdit.maximumStack) edits") }
        guard upTo.map({ (0...stack.count).contains($0) }) != false else {
            throw ModelingError("upTo must be within 0...\(stack.count)")
        }
        let start: Mesh
        if kind == "mesh" {
            guard let base else { throw ModelingError("Mesh source \(source ?? "") is not loaded") }
            start = base
        } else {
            start = try primitive()
        }
        return try modeled(start, inputs: inputs, upTo: upTo ?? stack.count)
    }
}
