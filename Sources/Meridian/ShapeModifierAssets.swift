import Foundation

extension Assets {
    /// Where a `mesh` recipe's stack starts: another shape's polygons as they
    /// are, a mesh asset, or one part of a model asset. Grooms cannot be sources.
    func shapeStart(_ recipe: ShapeRecipe) throws -> ShapeStart? {
        guard let name = recipe.source else { return nil }
        // A sculpt hands over its own quads and triangles instead of a welded copy of its mesh.
        if let sculpt = sculpts[name], recipe.sourcePart == nil { return .polygons(try sculpt.polyMesh()) }
        guard let shape = shapes[name], models[name] == nil else { return try shapeSource(recipe).map(ShapeStart.mesh) }
        guard recipe.sourcePart == nil else { throw ModelingError("sourcePart needs a model source; \(name) is a shape") }
        guard shape.kind != "hair" else { throw ModelingError("Shape \(name) is hair and has no polygons to start from") }
        do { return .polygons(try shapePolygons(name)) }
        catch { throw ModelingError("Source shape \(name) does not build: \(error)") }
    }

    private func shapeSource(_ recipe: ShapeRecipe) throws -> Mesh? {
        guard let name = recipe.source else { return nil }
        guard grooms[name] == nil else { throw SceneError.missingAsset(name) }
        if let model = models[name] {
            if recipe.preserveModel == true {
                let index = try recipe.modelPart(in: model)
                let mesh = model.parts[index].mesh
                if recipe.unwrapParts?.contains(index) == true {
                    return try mesh.uvUnwrapped(recipe.unwrapOptions ?? .init()).mesh
                }
                return mesh
            }
            if let part = recipe.sourcePart {
                let indices = try part.resolveIndices(in: model, named: name)
                if indices.count == 1 { return model.parts[indices[0]].mesh }
                return try Mesh.merged(indices.map { model.parts[$0].mesh })
            }
            guard model.parts.count == 1 else {
                let list = model.parts.enumerated().map { ModelPartReference.label(index: $0.offset, part: $0.element) }
                throw ModelingError("Model \(name) has \(model.parts.count) parts; choose one with sourcePart: \(list.joined(separator: ", "))")
            }
            return model.parts[0].mesh
        }
        guard recipe.sourcePart == nil else { throw ModelingError("sourcePart needs a model source; \(name) is not a model") }
        guard let mesh = meshes[name] else { throw SceneError.missingAsset(name) }
        return mesh
    }

    /// Operands and textures a recipe reads, resolved from the current assets.
    func shapeInputs(_ recipe: ShapeRecipe) throws -> PolyModifierInputs {
        var inputs = PolyModifierInputs()
        for key in (recipe.text?.font.map { [$0] } ?? []) + (recipe.text?.fallback ?? []) { inputs.fonts[key] = fonts[key] }
        for reference in recipe.references {
            let label = reference.edit < 0 ? "Retopology target" : "Edit \(reference.edit) (\(recipe.edits?[reference.edit].kind ?? "boolean"))"
            switch reference.kind {
            case .texture:
                guard let map = textures[reference.name] else { throw ModelingError("\(label): no texture named \(reference.name)") }
                inputs.textures[reference.name] = map
            case .operand:
                inputs.operands[PolyModifierInputs.key(reference.name, reference.part)] = try operand(reference, label: label)
            case .multires:
                guard let m = multires[reference.name] else { throw ModelingError("\(label): no multires sculpt named \(reference.name)") }
                inputs.multires[reference.name] = m
            case .curve:
                guard let shape = shapes[reference.name], shape.kind == "curve", let curve = shape.curve else {
                    throw ModelingError("\(label): no curve shape named \(reference.name)")
                }
                inputs.curves[reference.name] = curve
            }
        }
        if let target = recipe.retopology {
            try target.validate()
            inputs.retopology = RetopologyContext(target, target: inputs.operands[PolyModifierInputs.key(target.target, target.part)]!)
        }
        return inputs
    }

    private func operand(_ reference: ShapeReference, label: String) throws -> PolyMesh {
        let name = reference.name
        if shapes[name] != nil {
            guard reference.part == nil else { throw ModelingError("\(label): operandPart needs a model; \(name) is a shape") }
            return try shapePolygons(name)
        }
        let mesh: Mesh
        if let model = models[name] {
            if let part = reference.part { mesh = model.parts[try part.resolve(in: model, named: name)].mesh }
            else { mesh = try Mesh.merged(model.parts.map(\.mesh)) }
        } else if let found = meshes[name], grooms[name] == nil {
            guard reference.part == nil else { throw ModelingError("\(label): operandPart needs a model; \(name) is a mesh") }
            mesh = found
        } else {
            throw ModelingError("\(label): no shape, mesh or model named \(name)")
        }
        return try PolyStackCache.shared.converted(mesh)
    }

    /// The polygon mesh behind a shape, with every input resolved.
    func shapePolygons(_ key: String, upTo: Int? = nil) throws -> PolyMesh {
        if instanceShapes[key]?.requiresRealize == true {
            throw ModelingError("Connect a realize node before using \(key) as a polygon source or modifier operand")
        }
        guard let recipe = shapes[key] else { throw SceneError.missingAsset(key) }
        return try recipe.polygons(start: shapeStart(recipe), inputs: shapeInputs(recipe), upTo: upTo)
    }

    /// Build a recipe under `key`, refusing cycles, then rebuild every shape
    /// that reads it, operands before readers.
    mutating func buildModeled(_ recipe: ShapeRecipe, as key: String) throws {
        let recipe = try recipe.copyingSystemFont()
        var proposed = shapes
        proposed[key] = recipe
        if let cycle = ShapeDependencies.cycle(from: key, in: proposed) { throw ModelingError(ShapeDependencies.describe(cycle)) }
        shapes[key] = recipe
        try buildSurface(recipe, as: key)
        renderMeshes[key] = nil
        refreshPartMeshes(for: key)
        try rebuildDependants(of: key)
    }

    /// Rebuild the shapes that read `key`, directly or through other shapes.
    mutating func rebuildDependants(of key: String) throws {
        for name in ShapeDependencies.dependants(of: key, in: shapes) {
            let recipe = shapes[name]!
            do { try buildSurface(recipe, as: name) }
            catch { throw ModelingError("Shape \(name), which reads \(key), no longer builds: \(error)") }
            renderMeshes[name] = nil
            refreshPartMeshes(for: name)
        }
        try rebind(shapes: [key] + ShapeDependencies.dependants(of: key, in: shapes))
    }
}

extension PolyStackCache {
    /// A mesh welded into polygons, kept with the stack prefixes.
    func converted(_ mesh: Mesh) throws -> PolyMesh {
        var key = StackDigest(mesh)
        key.mix(0x6D65_7368)
        if let hit = lookup(key) { return hit }
        let poly = try PolyMesh(mesh)
        store(poly, for: key)
        return poly
    }
}

extension Game {
    /// The polygon mesh of a shape after its first `upTo` edits (default all),
    /// with boolean operands, model parts and textures resolved from the scene.
    public func shapePolygons(_ key: String, upTo: Int? = nil) throws -> PolyMesh {
        if assets.instanceShapes[key] != nil, let graph = assets.shapes[key]?.geometry {
            guard upTo == nil || upTo == 0 else { throw ModelingError("Live instances have no polygon stack") }
            return try graph.evaluateOutput().realized(atTick: tick)
        }
        return try assets.shapePolygons(key, upTo: upTo)
    }

    /// Shapes that read `key` through a source, operand or texture, directly or not, in build order.
    public func shapeDependants(of key: String) -> [String] {
        ShapeDependencies.dependants(of: key, in: assets.shapes)
    }

    /// Entities that draw or vibrate with `key`.
    public func meshUsers(of key: String) -> [String] {
        entities.values.filter { $0.mesh == key || $0.vibration?.mesh == key }.map(\.id).sorted()
    }

    /// Delete a shape nothing reads. Refuses with the dependent shapes and entities named.
    public func removeShape(_ key: String) throws {
        guard assets.shapes[key] != nil else { throw ModelingError("No shape named \(key)") }
        let readers = shapeDependants(of: key).filter { assets.shapes[$0]?.dependencies.contains(key) == true }
        let users = meshUsers(of: key), bound = assets.bindings(of: key)
        let constrainedEntities = entities.values.filter { $0.poseStack?.referencesCurve(key) == true }.map(\.id).sorted()
        let constrainedShots = cutscenes.values.contains { $0.poses?.values.contains { $0.referencesCurve(key) } == true }
        guard readers.isEmpty, users.isEmpty, bound.isEmpty, constrainedEntities.isEmpty, !constrainedShots else {
            throw ModelingError("Shape \(key) is still used by "
                + [readers.isEmpty ? nil : "shapes " + readers.joined(separator: ", "),
                   users.isEmpty ? nil : "entities " + users.joined(separator: ", "),
                   bound.isEmpty ? nil : "bindings " + bound.joined(separator: ", "),
                   constrainedEntities.isEmpty ? nil : "constraints on " + constrainedEntities.joined(separator: ", "),
                   constrainedShots ? "a sequence constraint" : nil].compactMap { $0 }.joined(separator: " and "))
        }
        var updated = assets
        updated.shapes[key] = nil
        updated.instanceShapes[key] = nil
        updated.meshes[key] = nil
        updated.models[key] = nil
        updated.renderMeshes[key] = nil
        updated.clearSculptMaterials(for: key)
        assets = updated
    }

    /// Make the result of a shape's first `upTo` entries (default all) its base
    /// polygons, losing nothing `PolyMesh` carries, and drop those entries.
    /// The shape builds exactly the mesh it did before.
    public func applyShapeEdits(_ key: String, upTo: Int? = nil) throws {
        guard let recipe = assets.shapes[key] else { throw ModelingError("No shape named \(key)") }
        guard recipe.preserveModel != true else { throw ModelingError("Keep the model stack live to retain its materials and animation") }
        guard recipe.kind != "hair", recipe.isPolygonal else { throw ModelingError("Shape \(key) has no polygon stack to apply") }
        let count = upTo ?? recipe.edits?.count ?? 0
        try modelShape(recipe.applying(shapePolygons(key, upTo: count), through: count), as: key)
    }

    /// Rename a shape and every reference to it: shapes that read it and
    /// entities that draw or vibrate with it. Nothing changes on failure.
    public func renameShape(_ key: String, to name: String) throws {
        guard let recipe = assets.shapes[key] else { throw ModelingError("No shape named \(key)") }
        guard name != key else { return }
        guard !name.isEmpty, assets.meshes[name] == nil, assets.instanceShapes[name] == nil, assets.models[name] == nil, assets.textures[name] == nil,
              assets.sounds[name] == nil, assets.files[name] == nil, assets.grooms[name] == nil, assets.probes[name] == nil else {
            throw ModelingError("An asset named \(name) already exists")
        }
        let saved = assets
        var updated = assets
        updated.shapes[name] = recipe
        updated.instanceShapes[name] = updated.instanceShapes[key]
        updated.meshes[name] = updated.meshes[key]
        updated.models[name] = updated.models[key]
        for reader in ShapeDependencies.dependants(of: key, in: assets.shapes) where assets.shapes[reader]!.dependencies.contains(key) {
            updated.shapes[reader] = updated.shapes[reader]!.renamingReferences(key, to: name)
        }
        for bound in assets.bindings(of: key) { updated.rigging.bindings[bound]?.shape = name }
        try updated.rebuildDependants(of: name)
        assets = updated
        var moved: [Entity] = []
        let savedCutscenes = cutscenes
        do {
            for id in meshUsers(of: key) {
                let old = entities[id]!
                var entity = old
                if entity.mesh == key { entity.mesh = name }
                if entity.vibration?.mesh == key { entity.vibration?.mesh = name }
                try upsert(entity)
                moved.append(old)
            }
            for id in entities.keys.sorted() where entities[id]?.poseStack?.referencesCurve(key) == true {
                let old = entities[id]!
                var entity = old
                entity.poseStack = old.poseStack?.renamingCurve(key, to: name)
                try upsert(entity)
                moved.append(old)
            }
            for shotName in cutscenes.keys.sorted() {
                guard var shot = cutscenes[shotName],
                      shot.poses?.values.contains(where: { $0.referencesCurve(key) }) == true else { continue }
                shot.poses = shot.poses?.mapValues { $0.renamingCurve(key, to: name) }
                cutscenes[shotName] = shot
            }
        } catch {
            // Both keys still exist, so the originals validate again.
            cutscenes = savedCutscenes
            for old in moved.reversed() { try? upsert(old) }
            assets = saved
            throw error
        }
        assets.shapes[key] = nil
        assets.instanceShapes[key] = nil
        assets.meshes[key] = nil
        assets.models[key] = nil
        assets.renderMeshes[key] = nil
    }
}
