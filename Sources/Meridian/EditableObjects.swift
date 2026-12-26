import Foundation

extension Game {
    /// Prepare one stack per distinct source. Imported assets remain untouched.
    /// A linked shape stays linked unless the caller requests a private copy.
    package func makeEditable(_ ids: [String], part: Int? = nil, singleUser: Bool = false) throws {
        var copies = [String: String]()
        for id in ids {
            guard var item = entities[id] else { throw ModelingError("No object named \(id)") }
            let key = item.mesh
            if let binding = bindings[key] {
                throw ModelingError("Edit the source shape \(binding.shape) to retain its authored skeleton")
            }
            if !singleUser, let existing = copies[key] {
                item.mesh = existing
                try upsert(item)
                continue
            }
            let recipe: ShapeRecipe
            if let model = model(key) {
                let current = shapes[key]
                let active = try current?.modelPart(in: model)
                let index = part ?? active ?? 0
                guard model.parts.indices.contains(index) else { throw ModelingError("No part \(index) in \(key)") }
                if let current, active == index {
                    if !singleUser { continue }
                    recipe = current
                } else {
                    recipe = .modelPart(key, part: .index(index))
                }
            } else if let current = shapes[key] {
                guard current.kind != "hair" else { throw ModelingError("Edit hair with the grooming tools") }
                if !singleUser { continue }
                recipe = current
            } else {
                guard mesh(key) != nil, groom(key) == nil, item.cloth == nil, !item.isFluid,
                      item.fracture == nil else { throw ModelingError("\(id) has no editable polygon surface") }
                recipe = ShapeRecipe(kind: "mesh", edits: [], source: key)
            }
            let stem = key + " edit"
            var copy = stem, n = 2
            while assets.meshes[copy] != nil || assets.models[copy] != nil || assets.files[copy] != nil || assets.shapes[copy] != nil {
                copy = "\(stem) \(n)"
                n += 1
            }
            try modelShape(recipe, as: copy)
            copies[key] = copy
            item.mesh = copy
            try upsert(item)
        }
    }

    /// Object-level agent entry. Resolve the selection against each part separately.
    /// Restore the previous scene if any selected surface or dependent refuses the change.
    @discardableResult public func editMeshes(_ ids: [String], part: Int? = nil, singleUser: Bool = false,
                                             edits: [PolyEdit]) throws -> [String: String] {
        guard !ids.isEmpty, Set(ids).count == ids.count else { throw ModelingError("Choose distinct objects to edit") }
        let before = try save()
        do {
            try makeEditable(ids, part: part, singleUser: singleUser)
            var keys: [String: String] = [:], edited = Set<String>()
            for id in ids {
                guard let key = entities[id]?.mesh, var recipe = shapes[key] else { throw ModelingError("No editable mesh for \(id)") }
                keys[id] = key
                if !edits.isEmpty && edited.insert(key).inserted {
                    recipe.edits = (recipe.edits ?? []) + edits
                    try modelShape(recipe, as: key)
                }
            }
            return keys
        } catch {
            try load(before)
            throw error
        }
    }
}
