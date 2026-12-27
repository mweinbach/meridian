import Foundation

extension Game {
    /// Fracture a registered shape, mesh, or model asset in its own local space.
    /// When `registerPrefix` is provided, each shard is registered as a `polygons` shape
    /// named `"\(registerPrefix)_shard_000"`, `...001`, etc., carrying any source part materials
    /// plus `options.interiorMaterial` on newly cut interior faces.
    @discardableResult
    public func fractureMesh(
        _ key: String,
        options: CellFractureOptions = .init(),
        registerPrefix: String? = nil
    ) throws -> (result: CellFractureResult, registered: [String]) {
        try options.validate()
        let interiorVM: (key: String, vm: VisualMaterial)?
        if let matKey = options.interiorMaterial?.trimmingCharacters(in: .whitespacesAndNewlines), !matKey.isEmpty {
            guard let vm = VisualMaterial.named(matKey, library: assets.materials) else {
                throw SceneError.missingAsset(matKey)
            }
            interiorVM = (matKey, vm)
        } else {
            interiorVM = nil
        }

        let extracted = try extractFractureSource(key: key)
        let result = try CellFractureEngine.fracture(extracted.poly, options: options)

        guard let rawPrefix = registerPrefix else {
            return (result, [])
        }
        let prefix = rawPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty && prefix.count <= 120 else {
            throw ModelingError("Cell fracture registerPrefix must be 1...120 non-whitespace characters")
        }

        let savedAssets = assets
        var updated = assets
        var registered: [String] = []
        registered.reserveCapacity(result.shards.count)

        let partMaterials = buildShardPartMaterials(
            baseMaterials: extracted.materials,
            sourceEntity: nil,
            interiorPartIndex: result.shards[0].interiorPartIndex,
            interior: interiorVM,
            in: updated
        )

        do {
            for shard in result.shards {
                let meshKey = uniqueAssetKey(base: "\(prefix)_shard_\(zeroPad3(shard.index))", in: updated)
                var recipe = ShapeRecipe(kind: "polygons")
                recipe.base = shard.mesh
                recipe.smoothing = extracted.smoothing
                try updated.build(recipe, as: meshKey)
                if let partMaterials {
                    updated.setSculptMaterials(partMaterials.saved, live: partMaterials.live, for: meshKey)
                }
                registered.append(meshKey)
            }
        } catch {
            assets = savedAssets
            throw error
        }

        assets = updated
        return (result, registered)
    }

    /// Deterministically shatter a scene entity into Voronoi shard entities (and optional breakable
    /// fixed glue `Joint`s). Coordinates in `options` (`impact`, `sites`) are read in the entity's
    /// local mesh space; the entity's world scale is baked into the shard geometry so Voronoi cells
    /// remain isotropic in meters even under non-uniform entity scales.
    ///
    /// - Parameters:
    ///   - id: Source entity ID.
    ///   - options: Voronoi cell fracture options.
    ///   - prefix: Optional shard entity ID prefix (default: `id`). Shards are named `"\(prefix)_shard_000"`, etc.
    ///   - density: Shard density in kg/m³ (0.001...1e6, default 1000).
    ///   - bondStrength: Optional glue bond strength in N/m² (Pa). `Joint.breakForce = bondStrength * area` (clamped to `0.0001...1e15` N).
    ///   - bondTorque: Optional glue bond torque strength in N·m/m². `Joint.breakTorque = bondTorque * area` (clamped to `0.0001...1e15` N·m).
    ///   - bondMaterial: Progressive failure of the shared faces. For a replaced dynamic
    ///     body the shards share its mass, including when margin removes volume.
    ///   - keepSource: When `false` (default), removes the original source entity after spawning shards.
    ///   - dynamic: When `true` (default), spawns dynamic rigid bodies with convex hull colliders; otherwise kinematic convex hull colliders.
    @discardableResult
    public func fractureEntity(
        _ id: String,
        options: CellFractureOptions = .init(),
        prefix: String? = nil,
        density: Float? = nil,
        bondStrength: Double? = nil,
        bondTorque: Double? = nil,
        bondMaterial: BondMaterial? = nil,
        keepSource: Bool = false,
        dynamic: Bool = true
    ) throws -> CellFractureEntityResult {
        try options.validate()
        try bondMaterial?.validateGlue(id, strength: bondStrength, torque: bondTorque)
        let resolvedDensity = density ?? 1000
        guard resolvedDensity.isFinite && CellFractureTrigger.densityRange.contains(resolvedDensity) else {
            throw SceneError.invalidEntity(id, reason: "fracture density must be in 0.001...1e6 kg/m³")
        }
        if let bondStrength {
            guard bondStrength.isFinite && CellFractureTrigger.bondRange.contains(bondStrength) else {
                throw SceneError.invalidEntity(id, reason: "fracture bondStrength must be in 0.0001...1e15 N/m²")
            }
        }
        if let bondTorque {
            guard bondTorque.isFinite && CellFractureTrigger.bondRange.contains(bondTorque) else {
                throw SceneError.invalidEntity(id, reason: "fracture bondTorque must be in 0.0001...1e15 N·m/m²")
            }
        }
        let basePrefix: String
        if let prefix {
            let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty && trimmed.count <= 120 else {
                throw SceneError.invalidEntity(id, reason: "fracture prefix must be 1...120 non-whitespace characters")
            }
            basePrefix = trimmed
        } else {
            basePrefix = id
        }

        guard let source = entities[id], let world = worldEntity(id) else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        guard !source.isFluid else {
            throw SceneError.invalidEntity(id, reason: "is a fluid and cannot be cell-fractured")
        }
        guard source.fracture == nil else {
            throw SceneError.invalidEntity(id, reason: "is a masonry fracture wall; clear fracture before cell-fracturing")
        }
        guard source.deformable == nil && source.cloth == nil && source.hair == nil && source.camera == nil else {
            throw SceneError.invalidEntity(id, reason: "must be a static or rigid mesh entity to cell-fracture")
        }

        if !keepSource {
            guard canRemoveEntity(id) else {
                throw SceneError.invalidEntity(id, reason: "cannot be removed because it is referenced by the avatar, a mission, trigger, joint, deformable pin, cutscene, loop, pose constraint, or camera focus; pass keepSource: true or remove that reference first")
            }
        }

        let interiorVM: (key: String, vm: VisualMaterial)?
        if let matKey = options.interiorMaterial?.trimmingCharacters(in: .whitespacesAndNewlines), !matKey.isEmpty {
            guard let vm = VisualMaterial.named(matKey, library: assets.materials) else {
                throw SceneError.missingAsset(matKey)
            }
            interiorVM = (matKey, vm)
        } else {
            interiorVM = nil
        }

        let extracted = try extractFractureSource(key: source.mesh)
        let visualScale = world.visualScale
        let scaleD = D3(visualScale)

        // Bake world scale into local polygon positions so Voronoi cells are isotropic in meters.
        let scaledPoly: PolyMesh
        var scaledOptions = options
        if visualScale != V3(repeating: 1) {
            let moved = extracted.poly.positions.map { p in
                V3(p.x * visualScale.x, p.y * visualScale.y, p.z * visualScale.z)
            }
            scaledPoly = try extracted.poly.moving(moved)
            if let impact = options.impact {
                scaledOptions.impact = impact * scaleD
            }
            if let radius = options.clusterRadius {
                scaledOptions.clusterRadius = radius * max(scaleD.x, max(scaleD.y, scaleD.z))
            }
            if let sites = options.sites {
                scaledOptions.sites = sites.map { $0 * scaleD }
            }
            if let axis = options.axis {
                scaledOptions.axis = D3(axis.x / scaleD.x, axis.y / scaleD.y, axis.z / scaleD.z)
            }
        } else {
            scaledPoly = extracted.poly
        }

        let result = try CellFractureEngine.fracture(scaledPoly, options: scaledOptions)
        let createBonds = bondStrength != nil || bondTorque != nil
        if createBonds {
            guard mechanisms.joints.count + result.bonds.count <= 4096 else {
                throw SceneError.invalidEntity(id, reason: "creating \(result.bonds.count) glue joints would exceed the scene limit of 4096 joints")
            }
        }

        // Compute inherited world-space linear and angular velocities.
        let inherited = inheritedFractureMotion(source: source, world: world)
        let worldRotation = world.rotation
        let worldPos = world.position
        let replacingBody = dynamic && !keepSource && bondMaterial != nil && source.body?.kind == .dynamic
        let parentBody = replacingBody ? rigidBody(world) : nil
        let masses = try result.partition(id, mass: parentBody?.material.mass, density: resolvedDensity)

        // Prepare per-part materials if an interior material or multi-part source is used.
        let partMaterials = buildShardPartMaterials(
            baseMaterials: extracted.materials,
            sourceEntity: source,
            interiorPartIndex: result.shards[0].interiorPartIndex,
            interior: interiorVM,
            in: assets
        )
        let usePartMaterials = partMaterials != nil

        // Snapshot prior assets for full rollback on failure.
        let previousAssets = assets
        var updatedAssets = assets
        var reservedIDs = Set(entities.keys)
        var shardIDs: [String] = []
        var shardEntities: [Entity] = []
        shardIDs.reserveCapacity(result.shards.count)
        shardEntities.reserveCapacity(result.shards.count)

        do {
            for shard in result.shards {
                let rawID = "\(basePrefix)_shard_\(zeroPad3(shard.index))"
                let shardID = uniqueEntityID(base: rawID, used: reservedIDs)
                reservedIDs.insert(shardID)
                let meshKey = uniqueAssetKey(base: shardID, in: updatedAssets)

                var recipe = ShapeRecipe(kind: "polygons")
                recipe.base = shard.mesh
                recipe.smoothing = extracted.smoothing
                try updatedAssets.build(recipe, as: meshKey)
                if let partMaterials {
                    updatedAssets.setSculptMaterials(partMaterials.saved, live: partMaterials.live, for: meshKey)
                }

                let shardWorldPos = worldPos + worldRotation.rotate(shard.originOffset)
                let arm = shardWorldPos - worldPos
                let shardVel = inherited.linear + inherited.angular.crossed(with: arm)

                var entity = Entity(
                    id: shardID,
                    mesh: meshKey,
                    position: shardWorldPos,
                    scale: V3(repeating: 1),
                    velocity: shardVel
                )
                entity.orientation = worldRotation
                entity.surface = source.surface
                entity.physicalMaterial = source.physicalMaterial

                if usePartMaterials {
                    // Keep neutral inline look so resolvedPartMaterial does not overwrite the interior part.
                    entity.color = V3(repeating: 1)
                    entity.emission = .zero
                    entity.metallic = 0
                    entity.roughness = 0.7
                    entity.visualMaterial = nil
                } else {
                    entity.visualMaterial = source.visualMaterial
                    entity.materialOverrides = source.materialOverrides
                    entity.color = source.color
                    entity.emission = source.emission
                    entity.emissionStrength = source.emissionStrength
                    entity.metallic = source.metallic
                    entity.roughness = source.roughness
                    entity.texture = source.texture
                    entity.normalMap = source.normalMap
                    entity.orm = source.orm
                    entity.emissionMap = source.emissionMap
                    entity.shading = source.shading
                    entity.alphaCutoff = source.alphaCutoff
                }

                if dynamic {
                    let mass = masses[shard.index]
                    var body = Body(
                        kind: .dynamic,
                        mass: mass,
                        restitution: source.body?.restitution ?? 0.15,
                        friction: source.body?.friction ?? 0.6,
                        gravity: source.body?.gravity ?? 1,
                        shape: .hull
                    )
                    if inherited.angular != .zero {
                        body.angularVelocity = V3(inherited.angular)
                    }
                    entity.body = body
                } else {
                    entity.solid = true
                    entity.body = Body(kind: .kinematic, shape: .hull)
                }

                shardIDs.append(shardID)
                shardEntities.append(entity)
            }
        } catch {
            throw error
        }

        // Commit assets, upsert shards, add glue joints, and remove source with complete rollback on error.
        assets = updatedAssets
        var insertedEntities: [String] = []
        var insertedJoints: [String] = []
        do {
            try parentBody?.transferMotion(to: &shardEntities, in: self)
            for entity in shardEntities {
                try upsert(entity)
                insertedEntities.append(entity.id)
            }
            if createBonds {
                for bond in result.bonds {
                    let idA = shardIDs[bond.a]
                    let idB = shardIDs[bond.b]
                    let anchor = worldPos + worldRotation.rotate(bond.center)
                    let axis = worldRotation.rotate(bond.normal)
                    var joint = try self.joint(.fixed, a: idA, b: idB, anchor: anchor, axis: axis)
                    if let bondStrength {
                        joint.breakForce = min(1e15, max(0.0001, bondStrength * bond.area))
                    }
                    if let bondTorque {
                        joint.breakTorque = min(1e15, max(0.0001, bondTorque * bond.area))
                    }
                    joint.collideConnected = false
                    joint.bond = bondMaterial
                    let rawJoint = "\(basePrefix)_bond_\(zeroPad3(bond.a))_\(zeroPad3(bond.b))"
                    let jointName = uniqueJointName(base: rawJoint)
                    try setBodyJoint(joint, named: jointName)
                    insertedJoints.append(jointName)
                }
            }
            if !keepSource {
                guard remove(id) else {
                    throw SceneError.invalidEntity(id, reason: "could not be removed after fracturing")
                }
            }
        } catch {
            for name in insertedJoints { try? setBodyJoint(nil, named: name) }
            for sid in insertedEntities { _ = remove(sid) }
            assets = previousAssets
            throw error
        }

        return CellFractureEntityResult(
            shards: shardIDs,
            joints: insertedJoints,
            sourceVolume: result.sourceVolume,
            fragmentVolume: result.fragmentVolume,
            bondCount: result.bonds.count,
            droppedSlivers: result.droppedSlivers
        )
    }

    // MARK: - Impact-Triggered Fracture

    /// Trigger cell fracture for any entity carrying `cellFracture` whose strongest contact
    /// impact impulse in this tick reaches `threshold`. Processes entities in sorted ID order
    /// for cross-run determinism.
    func resolveCellFractureImpacts(_ contacts: [Contact]) {
        var strongest: [String: (impulse: Double, point: D3)] = [:]
        for hit in contacts where !hit.trigger && hit.impactImpulse > 0 {
            let imp = Double(hit.impactImpulse)
            guard imp.isFinite && hit.point.inWorld else { continue }
            for candidate in [hit.participantA, hit.participantB, hit.a, hit.b] where !candidate.isEmpty {
                guard entities[candidate]?.cellFracture != nil else { continue }
                if let prior = strongest[candidate], prior.impulse >= imp { continue }
                strongest[candidate] = (imp, hit.point)
            }
        }
        guard !strongest.isEmpty else { return }

        for id in strongest.keys.sorted() {
            guard let record = strongest[id],
                  let entity = entities[id],
                  let trigger = entity.cellFracture,
                  record.impulse >= trigger.threshold,
                  let world = worldEntity(id) else { continue }
            var options = trigger.options
            if (options.distribution == .clustered || options.distribution == .radial) && options.impact == nil {
                let basis = Basis(world)
                let localMetric = basis.inverse(record.point - world.position)
                let scale = D3(world.visualScale)
                options.impact = D3(
                    scale.x > 0 ? localMetric.x / scale.x : 0,
                    scale.y > 0 ? localMetric.y / scale.y : 0,
                    scale.z > 0 ? localMetric.z / scale.z : 0
                )
            }
            _ = try? fractureEntity(
                id,
                options: options,
                prefix: trigger.prefix,
                density: trigger.density,
                bondStrength: trigger.bondStrength,
                bondTorque: trigger.bondTorque,
                bondMaterial: trigger.bondMaterial,
                keepSource: false,
                dynamic: true
            )
        }
    }

    // MARK: - Helpers

    private func zeroPad3(_ n: Int) -> String {
        let s = String(n)
        if s.count >= 3 { return s }
        return String(repeating: "0", count: 3 - s.count) + s
    }

    private func uniqueEntityID(base: String, used: Set<String>) -> String {
        if !used.contains(base) { return base }
        var suffix = 1
        while used.contains("\(base)_\(suffix)") { suffix += 1 }
        return "\(base)_\(suffix)"
    }

    private func uniqueAssetKey(base: String, in library: Assets) -> String {
        func taken(_ key: String) -> Bool {
            key == "cube" || key == "sphere" || library.meshes[key] != nil || library.models[key] != nil ||
                library.shapes[key] != nil || library.files[key] != nil || library.textures[key] != nil ||
                library.sounds[key] != nil
        }
        if !taken(base) { return base }
        var suffix = 1
        while taken("\(base)_\(suffix)") { suffix += 1 }
        return "\(base)_\(suffix)"
    }

    private func uniqueJointName(base: String) -> String {
        func taken(_ key: String) -> Bool {
            joints[key] != nil || mechanisms.joints[key] != nil || mechanisms.couplings[key] != nil
        }
        if !taken(base) { return base }
        var suffix = 1
        while taken("\(base)_\(suffix)") { suffix += 1 }
        return "\(base)_\(suffix)"
    }

    private func canRemoveEntity(_ id: String) -> Bool {
        guard entities[id] != nil else { return false }
        let removed = Set(subtree(id))
        if let avatar, removed.contains(avatar.entity) { return false }
        guard mission?.references(anyOf: removed) != true,
              !triggers.contains(where: { !removed.contains($0.key) && $0.value.references(removed) }),
              !logicReferences(removed),
              !joints.values.contains(where: { removed.contains($0.a) || $0.b.map(removed.contains) == true }),
              !mechanismsReference(removed), !deformablesReference(removed),
              !cutscenes.values.contains(where: { $0.references(anyOf: removed) }),
              !animations.values.contains(where: { $0.references(anyOf: removed) }),
              !entities.values.contains(where: { !removed.contains($0.id) && $0.poseStack?.references(anyOf: removed) == true }),
              !entities.values.contains(where: { !removed.contains($0.id) && $0.camera?.focusTarget.map(removed.contains) == true })
        else { return false }
        return true
    }

    private func inheritedFractureMotion(source: Entity, world: Entity) -> (linear: D3, angular: D3) {
        if source.parent != nil {
            let m = Physics.inheritedMotion(world, in: entities)
            return (m.linear, m.angular)
        }
        let angular = D3(source.body?.angularVelocity ?? .zero) + D3(0, -Double(source.spin), 0)
        return (source.velocity, angular)
    }

    private func extractFractureSource(key: String) throws -> (
        poly: PolyMesh,
        smoothing: Float?,
        materials: (saved: [SculptPartMaterial], live: [(material: Material, name: String?)])?
    ) {
        if let recipe = assets.shapes[key] {
            let poly = try assets.shapePolygons(key)
            let mats = try assets.capturedMaterials(for: .shape(key))
            return (poly, recipe.smoothing, mats)
        }
        if let model = assets.models[key] {
            guard !model.parts.isEmpty else { throw ModelingError("Model \(key) has no mesh parts") }
            var verts: [Vertex] = []
            var indices: [UInt32] = []
            var triParts: [Int] = []
            for (pIdx, part) in model.parts.enumerated() {
                let base = UInt32(verts.count)
                verts.append(contentsOf: part.mesh.vertices)
                for idx in part.mesh.indices { indices.append(base + idx) }
                triParts.append(contentsOf: repeatElement(pIdx, count: part.mesh.indices.count / 3))
            }
            let merged = Mesh(vertices: verts, indices: indices)
            let welded = try PolyMesh.welding(merged, parts: triParts, sharpFromNormals: true)
            let saved = model.parts.enumerated().map { SculptPartMaterial.capture($0.element, model: key, index: $0.offset) }
            let live = model.parts.map { ($0.material, $0.materialName) }
            return (welded.mesh, nil, (saved, live))
        }
        if let mesh = assets.meshes[key] {
            let poly = try PolyMesh(mesh, recoverQuads: false)
            return (poly, nil, nil)
        }
        throw SceneError.missingAsset(key)
    }

    private func buildShardPartMaterials(
        baseMaterials: (saved: [SculptPartMaterial], live: [(material: Material, name: String?)])?,
        sourceEntity: Entity?,
        interiorPartIndex: Int,
        interior: (key: String, vm: VisualMaterial)?,
        in library: Assets
    ) -> (saved: [SculptPartMaterial], live: [(material: Material, name: String?)])? {
        guard interior != nil || baseMaterials != nil else { return nil }
        var saved = baseMaterials?.saved ?? []
        var live = baseMaterials?.live ?? []

        // If source had no per-part materials, synthesize part 0 from the entity's resolved appearance.
        if saved.isEmpty {
            let fallback: VisualMaterial
            let name: String?
            if let sourceEntity {
                let resolved = VisualMaterial.resolve(sourceEntity, library: library.materials)
                fallback = VisualMaterial(
                    color: resolved.color,
                    emission: resolved.emission,
                    metallic: resolved.metallic,
                    roughness: resolved.roughness,
                    texture: resolved.texture,
                    normalMap: resolved.normalMap,
                    orm: resolved.orm,
                    shading: resolved.shading,
                    alphaCutoff: resolved.alphaCutoff,
                    uv: resolved.uv,
                    physicalMaterial: resolved.physicalMaterial,
                    emissionMap: resolved.emissionMap,
                    emissionStrength: resolved.emissionStrength
                )
                name = sourceEntity.visualMaterial
            } else {
                fallback = VisualMaterial()
                name = nil
            }
            let entry = SculptPartMaterial(name: name, fallback: fallback)
            saved.append(entry)
            live.append(entry.resolved(in: library))
        }

        while saved.count < interiorPartIndex {
            let pad = saved[0]
            saved.append(pad)
            live.append(pad.resolved(in: library))
        }

        if let interior {
            let entry = SculptPartMaterial(name: interior.key, fallback: interior.vm)
            if saved.count == interiorPartIndex {
                saved.append(entry)
                live.append(entry.resolved(in: library))
            } else {
                saved[interiorPartIndex] = entry
                live[interiorPartIndex] = entry.resolved(in: library)
            }
        } else if saved.count == interiorPartIndex {
            let copy = saved[0]
            saved.append(copy)
            live.append(copy.resolved(in: library))
        }

        return (saved, live)
    }
}

public extension CellFractureShard {
    /// Split this shard into exterior and interior render meshes (preserving UVs and sharp edges).
    func splitMeshes(smoothingAngle: Float? = .pi / 6) throws -> (exterior: Mesh?, interior: Mesh?) {
        let pieces = try mesh.partMeshes()
        var extVerts: [Vertex] = [], extIdx: [UInt32] = []
        var intVerts: [Vertex] = [], intIdx: [UInt32] = []
        for piece in pieces {
            if piece.part == interiorPartIndex {
                let base = UInt32(intVerts.count)
                intVerts.append(contentsOf: piece.mesh.vertices)
                for idx in piece.mesh.indices { intIdx.append(base + idx) }
            } else {
                let base = UInt32(extVerts.count)
                extVerts.append(contentsOf: piece.mesh.vertices)
                for idx in piece.mesh.indices { extIdx.append(base + idx) }
            }
        }
        let ext = extIdx.isEmpty ? nil : Mesh(vertices: extVerts, indices: extIdx)
        let interior = intIdx.isEmpty ? nil : Mesh(vertices: intVerts, indices: intIdx)
        return (ext, interior)
    }
}
