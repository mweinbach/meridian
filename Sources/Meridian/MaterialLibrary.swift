import Foundation

extension Game {
    public var visualMaterials: [String: VisualMaterial] { assets.materials }

    public func visualMaterial(named key: String) -> VisualMaterial? {
        VisualMaterial.named(key, library: assets.materials)
    }

    /// The entity with its library material folded in. See `VisualMaterial.resolve`.
    public func appearance(of entity: Entity) -> Entity { assets.appearance(entity) }

    /// Entity IDs bound to a library material or preset, sorted.
    public func visualMaterialUsers(_ key: String) -> [String] {
        entities.values.filter { $0.visualMaterial == key }.map(\.id).sorted()
    }

    /// Validate maps, the physical link and every user's derived mass before
    /// committing. Deleting a referenced material is rejected; deleting an
    /// unreferenced one also drops its sequence and loop tracks.
    public func setVisualMaterial(_ material: VisualMaterial?, named key: String) throws {
        guard VisualMaterial.validName(key) else { throw SceneError.invalidAsset(key) }
        var proposed = assets
        proposed.materials[key] = material
        guard proposed.materials.count <= 4096 else { throw SceneError.invalidAsset(key) }
        if let material {
            try proposed.validate(material, named: key, physical: physicalMaterials)
        } else if let user = visualMaterialUsers(key).first {
            throw SceneError.invalidEntity(user, reason: "is bound to material \(key); assign it another material, or none, before removing \(key)")
        }
        let users = try entities.values.filter { $0.visualMaterial == key }.sorted { $0.id < $1.id }.map { entity in
            let updated = try resolvingMaterial(on: entity, library: physicalMaterials, looks: proposed.materials)
            try proposed.validate(updated)
            return updated
        }
        try proposed.prepareVibrations(in: entities, materials: physicalMaterials)
        let previous = (assets, users.map { entities[$0.id]! })
        assets = proposed
        do {
            for entity in users { try upsert(entity) }
        } catch {
            assets = previous.0
            for entity in previous.1 { try? upsert(entity) }
            throw error
        }
        if material == nil { removeMaterialTracks(key) }
        if !users.isEmpty { wakePhysics(); invalidateOcean() }
    }

    /// Rename a library material and rebind every user and track in one step.
    public func renameVisualMaterial(_ key: String, to name: String) throws {
        guard let material = assets.materials[key], VisualMaterial.validName(name), assets.materials[name] == nil
        else { throw SceneError.invalidAsset(name) }
        let users = visualMaterialUsers(key)
        assets.materials[name] = material
        for id in users {
            guard var entity = entities[id] else { continue }
            entity.visualMaterial = name
            try upsert(entity)
        }
        assets.materials[key] = nil
        renameMaterialTracks(key, to: name)
    }

    /// Bind entities to a material. `keepOverrides` false clears their inline
    /// look so the library value shows through exactly.
    public func assignVisualMaterial(_ key: String?, to ids: [String], keepOverrides: Bool = true) throws {
        if let key, visualMaterial(named: key) == nil { throw SceneError.missingAsset(key) }
        var updated = [Entity]()
        for id in ids {
            guard var entity = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, so no material can be assigned to it") }
            if !keepOverrides { entity = VisualMaterial.capture(entity).neutral }
            entity.visualMaterial = key
            updated.append(entity)
        }
        for entity in updated { try upsert(entity) }
    }

    /// Move an entity's inline look, including any material it already
    /// inherits, into a new library entry and bind the entity to it.
    @discardableResult
    public func extractVisualMaterial(from id: String, as key: String) throws -> VisualMaterial {
        guard let entity = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, so no material can be extracted from it") }
        guard assets.materials[key] == nil else { throw SceneError.invalidAsset(key) }
        var resolved = appearance(of: entity)
        resolved.physicalMaterial = entity.physicalMaterial
        var (material, neutral) = VisualMaterial.capture(resolved)
        if let bound = entity.visualMaterial.flatMap(visualMaterial(named:)) {
            material.physicalMaterial = bound.physicalMaterial
            material.copyLayers(from: bound)
            // The captured scalar already includes the object's inline override.
            // Neutralizing the entity must not silently reactivate that socket.
            if let graph = bound.shaderGraph, entity.overridesRoughness || entity.overridesMetallic {
                var outputs = graph.outputs
                if entity.overridesRoughness { outputs["roughness"] = nil }
                if entity.overridesMetallic { outputs["metallic"] = nil }
                material.shaderGraph = try ShaderGraph(nodes: graph.nodes, outputs: outputs, bakeSize: graph.bakeSize)
            }
        }
        try setVisualMaterial(material, named: key)
        neutral.visualMaterial = key
        do { try upsert(neutral) } catch {
            assets.materials[key] = nil
            throw error
        }
        return material
    }
}
