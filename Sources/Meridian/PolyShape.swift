import Foundation

/// Where a stack starts when it is not the recipe's own primitive or base:
/// a triangle mesh is welded into polygons, another shape's polygons are taken as they are.
enum ShapeStart {
    case mesh(Mesh)
    case polygons(PolyMesh)
}

extension ShapeRecipe {
    /// The polygon mesh an edited recipe renders: its primitive (or, for kind
    /// `mesh`, the `source` mesh) welded into polygons, then the first `upTo`
    /// edits (default all). Studio edit mode and agent queries inspect this.
    public func polygons(source mesh: Mesh? = nil, inputs: PolyModifierInputs = .init(), upTo: Int? = nil) throws -> PolyMesh {
        try polygons(start: mesh.map(ShapeStart.mesh), inputs: inputs, upTo: upTo)
    }

    /// The same for a `mesh` recipe whose source is another shape: its polygons start the stack unchanged.
    public func polygons(sourcePolygons: PolyMesh, inputs: PolyModifierInputs = .init(), upTo: Int? = nil) throws -> PolyMesh {
        try polygons(start: .polygons(sourcePolygons), inputs: inputs, upTo: upTo)
    }

    func validatePolygonStack(upTo: Int? = nil) throws {
        guard kind != "hair" else { throw ModelingError("Hair cannot carry polygon edits") }
        guard (kind == "geometry") == (geometry != nil) else { throw ModelingError("Only a geometry recipe carries a graph, and it needs one") }
        guard (kind == "sketch") == (sketch != nil) else { throw ModelingError("Only a sketch recipe carries a sketch, and it needs one") }
        guard (kind == "mesh") == (source != nil) else { throw ModelingError("Only a mesh recipe names a source") }
        guard sourcePart == nil || kind == "mesh" else { throw ModelingError("Only a mesh recipe names a source part") }
        guard (kind == "polygons") == (base != nil) else { throw ModelingError("Only a polygons recipe carries base polygons, and it needs them") }
        guard (kind == "skin") == (skin != nil) else { throw ModelingError("Only a skin recipe carries a skin graph, and it needs one") }
        guard smoothing.map({ (0...Float.pi).contains($0) }) != false else {
            throw ModelingError("Smoothing must be 0...π radians")
        }
        let stack = edits ?? []
        guard stack.count <= PolyEdit.maximumStack else { throw ModelingError("Expected at most \(PolyEdit.maximumStack) edits") }
        guard upTo.map({ (0...stack.count).contains($0) }) != false else {
            throw ModelingError("upTo must be within 0...\(stack.count)")
        }
    }

    func polygons(start given: ShapeStart?, inputs: PolyModifierInputs, upTo: Int? = nil) throws -> PolyMesh {
        try validatePolygonStack(upTo: upTo)
        let stack = edits ?? []
        let start: ShapeStart
        if kind == "mesh" {
            guard let given else { throw ModelingError("Mesh source \(source ?? "") is not loaded") }
            start = given
        } else if let base {
            start = .polygons(base)
        } else if let generated = try generatedPolygons(inputs) {
            start = .polygons(generated)
        } else if let skin {
            start = .polygons(try skin.polygons())
        } else if let geometry {
            let product = try geometry.evaluateOutput()
            if case .instances(let groups) = product,
               (!stack.isEmpty || retopology != nil), groups.contains(where: \.requiresRealize) {
                throw ModelingError("Connect a realize node before adding polygon modifiers to point attributes")
            }
            start = .polygons(try product.realized())
        } else if let sketch {
            start = .polygons(try sketch.polygons())
        } else {
            start = .mesh(try primitive())
        }
        let limit = upTo ?? stack.count
        if kind == "polygons", let base, limit == 0, retopology == nil { return base }
        return try modeled(start, inputs: inputs, upTo: limit)
    }

    /// Whether export should write the shape as modelled polygons: it has a
    /// stack, applied base polygons, or another shape as its source.
    func hasPolygons(in shapes: [String: ShapeRecipe]) -> Bool {
        !(edits ?? []).isEmpty || base != nil || skin != nil || geometry != nil || sketch != nil || source.map { shapes[$0] != nil } == true
    }

    /// The recipe after its first `count` entries are applied: `polygons`, their
    /// result, becomes the base, those entries go, the rest, the smoothing and the retopology target stay.
    public func applying(_ polygons: PolyMesh, through count: Int) -> ShapeRecipe {
        var next = ShapeRecipe(kind: "polygons", smoothing: smoothing)
        next.base = polygons
        let rest = Array((edits ?? []).dropFirst(count))
        next.edits = rest.isEmpty ? nil : rest
        next.retopology = retopology
        return next
    }
}
