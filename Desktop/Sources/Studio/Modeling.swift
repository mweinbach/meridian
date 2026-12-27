import Foundation
import Meridian

enum MeshAction: Equatable {
    case extrude, inset, subdivide, remove
}

struct Surface {
    let recipe: ShapeRecipe
    let polygons: PolyMesh

    init(_ doc: StudioDocument) throws {
        let entity = try doc.editableSelection()
        let key = entity.mesh
        if let existing = doc.game.shapes[key] {
            recipe = existing
        } else if doc.game.model(key) != nil {
            recipe = .modelPart(key)
        } else {
            recipe = ShapeRecipe(kind: "mesh", source: key)
        }
        polygons = try doc.game.polygons(of: recipe)
    }
}

extension StudioDocument {
    /// Intersect the authored surface in its own coordinates. Preserving the
    /// inverse scale on both vectors also supports nonuniform object scale.
    func face(at uv: V2, aspect: Float, on surface: Surface) -> Int? {
        guard let selection, let pose = displayed.presentedEntity(selection) else { return nil }
        let ray = eye.viewRay(through: uv, aspect: aspect)
        let delta = eye.position - pose.position + D3(ray.origin)
        let inverse = pose.rotation.conjugate
        let origin = V3(inverse.rotate(delta)) / pose.scale
        let direction = V3(inverse.rotate(D3(ray.direction))) / pose.scale
        return surface.polygons.pick(from: origin, along: direction)?.face
    }

    func model(_ action: MeshAction, face: Int, amount: Float = 0) throws {
        var item = try editableSelection()
        let surface = try Surface(self)
        var recipe = surface.recipe, edits = recipe.edits ?? []
        switch action {
        case .remove:
            guard !edits.isEmpty else { throw StudioIssue("No mesh edits to remove.") }
            edits.removeLast()
        case .subdivide:
            edits.append(PolyEdit(kind: "subdivide", count: 1))
        case .extrude, .inset:
            guard (0..<surface.polygons.faceCount).contains(face), amount.isFinite, amount != 0 else {
                throw StudioIssue("Choose an existing face and a nonzero distance.")
            }
            let region = PolySelector(kind: "index", element: .face, indices: [face])
            edits.append(PolyEdit(kind: action == .extrude ? "extrude" : "inset", select: region, amount: amount))
        }
        recipe.edits = edits.isEmpty ? nil : edits
        // Preserve shared instances and downstream recipes. Edit a private
        // stack in place after the first operation so repeated edits stay small.
        let source = item.mesh
        let isolated = game.shapes[source] != nil && game.meshUsers(of: source) == [item.id]
            && game.shapeDependants(of: source).isEmpty
        let key = isolated ? source : unique(item.id + " edit")
        try edit { next in
            try next.modelShape(recipe, as: key)
            if key != source {
                item.mesh = key
                try next.upsert(item)
            }
        }
    }
}
