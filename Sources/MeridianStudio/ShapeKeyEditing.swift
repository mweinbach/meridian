#if os(macOS)
import Foundation
import Meridian

/// Active temporary mesh-edit cage session opened from a binding's Rig panel
/// so the user can sculpt a new shape key directly on the cage.
struct ShapeKeyDraft: Equatable {
    let binding: String
    let entity: String
    let draftEntity: String
    let draftShape: String
    let name: String
    let wasHidden: Bool?
    let historyDepth: Int
}

/// Remembered entity shape-key values while one key is soloed/pinned for preview.
struct ShapeKeySolo: Equatable {
    let key: String
    let saved: [String: Float]?
}

/// Shape-key values go through the same keying as every other field: a key
/// with a track, or any key under auto-key, is keyed at the playhead;
/// otherwise the object's stored value changes.
extension Editor {
    /// A key's value on an object as the viewport shows it.
    func shapeKeyValue(_ key: ShapeKey, on item: Entity) -> Float {
        shown(item).shapeKeys?[key.name] ?? key.value ?? 0
    }

    /// The object carrying its own value for a key, starting from the key's resting value.
    private func carrying(_ key: ShapeKey, _ item: Entity) -> Entity {
        var seeded = item
        if seeded.shapeKeys?[key.name] == nil { seeded.shapeKeys = (seeded.shapeKeys ?? [:]).merging([key.name: key.value ?? 0]) { a, _ in a } }
        return seeded
    }

    private func shapeKey(_ name: String, on id: String) -> (item: Entity, key: ShapeKey)? {
        guard let item = game.entities[id], let key = game.bindings[item.mesh]?.keys?.first(where: { $0.name == name }) else { return nil }
        return (item, key)
    }

    private func uniqueShapeKeyName(_ base: String, in binding: String) -> String {
        let stem = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = stem.isEmpty ? "Key" : stem
        var candidate = root, n = 2
        while game.bindings[binding]?.keys?.contains(where: { $0.name == candidate }) == true {
            candidate = "\(root) \(n)"
            n += 1
        }
        return candidate
    }

    func setShapeKeyValue(_ name: String, _ value: Float, on id: String) {
        guard let (item, key) = shapeKey(name, on: id) else { return }
        let value = min(max(value, key.range.lowerBound), key.range.upperBound)
        // A track animates the object's own value, so it carries one before it is keyed.
        if modifyKeyed(carrying(key, item), { $0.shapeKeys?[name] = value }) { return }
        guard item.shapeKeys?[name] != value else { return }
        edit("Set \(name)", coalesce: "shapeKey·\(id)·\(name)") { try $0.setShapeKeyValue(name, value, on: item.mesh, entity: id) }
    }

    /// Return an object to the key's resting value. Refused while a track animates it.
    func clearShapeKeyValue(_ name: String, on id: String) {
        guard let (item, _) = shapeKey(name, on: id), item.shapeKeys?[name] != nil else { return }
        edit("Reset \(name)") { try $0.setShapeKeyValue(name, nil, on: item.mesh, entity: id) }
    }

    /// The diamond beside a slider: key the shown value, or remove the key at the playhead.
    func toggleShapeKeyKey(_ name: String, on id: String) {
        guard keyingActive, let doc = timelineDocument, let (item, key) = shapeKey(name, on: id) else { return }
        let target = AnimationTarget.entity(id), path = AnimationRegistry.shapeKeyPath(name)
        if item.shapeKeys?[name] != nil { toggleKey(target, path); return }
        let seeded = carrying(key, item), t = keyTick
        edit("Key \(path)") { game in
            try game.upsert(seeded)
            try storeTimeline(try keyed(doc, [(target, path, [Double(key.value ?? 0)])], at: t))
        }
    }

    // MARK: Solo / Pin preview

    private static func soloTargetValue(for key: ShapeKey) -> Float {
        min(max(1, key.range.lowerBound), key.range.upperBound)
    }

    /// True while `name` is pinned/soloed on `entityID`.
    func isShapeKeySolo(_ name: String, on entityID: String) -> Bool {
        guard let solo = soloShapeKeys[entityID], solo.key == name,
              let item = game.entities[entityID],
              let key = game.bindings[item.mesh]?.keys?.first(where: { $0.name == name }),
              let value = item.shapeKeys?[name] else { return false }
        return abs(value - Self.soloTargetValue(for: key)) < 1e-5
    }

    /// Toggle solo/pin preview for `name` on `entityID`. Routed through `edit { }`
    /// so toggling solo on/off is undoable.
    func toggleSoloShapeKey(_ name: String, on entityID: String) {
        guard let item = game.entities[entityID],
              let binding = game.bindings[item.mesh],
              let keys = binding.keys,
              keys.contains(where: { $0.name == name }) else { return }
        if isShapeKeySolo(name, on: entityID) {
            let saved = soloShapeKeys[entityID]?.saved
            edit("End solo \(name)") { game in
                for key in keys {
                    let restored = saved?[key.name]
                    if game.entities[entityID]?.shapeKeys?[key.name] != restored {
                        try game.setShapeKeyValue(key.name, restored, on: item.mesh, entity: entityID)
                    }
                }
            }
            soloShapeKeys.removeValue(forKey: entityID)
        } else {
            let backup = soloShapeKeys[entityID]?.saved ?? item.shapeKeys
            edit("Solo \(name)") { game in
                for key in keys {
                    let target: Float = key.name == name ? Self.soloTargetValue(for: key) : 0
                    if game.entities[entityID]?.shapeKeys?[key.name] != target {
                        try game.setShapeKeyValue(key.name, target, on: item.mesh, entity: entityID)
                    }
                }
            }
            if game.entities[entityID]?.shapeKeys?[name] != nil {
                soloShapeKeys[entityID] = ShapeKeySolo(key: name, saved: backup)
            }
        }
    }

    // MARK: The list

    /// Shapes whose cage matches a binding's, so each can become a key.
    func shapeKeySources(for binding: String) -> [String] {
        guard let bound = game.bindings[binding], let cage = try? game.bindingCage(binding) else { return [] }
        return game.shapes.keys.sorted().filter { name in
            guard name != bound.shape, let other = try? game.cage(ofShape: name) else { return false }
            return other.faceStart == cage.faceStart && other.corners == cage.corners
        }
    }

    /// Bindings whose cage topology matches the currently open mesh-edit session.
    func shapeKeyBindingsForMeshEdit() -> [String] {
        guard let session = meshShown else { return [] }
        let cage = session.mesh
        return game.bindings.keys.sorted().filter { key in
            guard let base = try? game.bindingCage(key) else { return false }
            return base.faceStart == cage.faceStart && base.corners == cage.corners && base.vertexCount == cage.vertexCount
        }
    }

    func addShapeKey(from shape: String, to binding: String) {
        let name = uniqueShapeKeyName(shape, in: binding)
        edit("Add shape key \(name)") { try $0.setShapeKey(name, on: binding, from: .shape(shape)) }
    }

    /// Capture the active mesh-edit cage as a new shape key on `binding` using
    /// the engine's shared `Game.setShapeKey(_:on:fromCage:)` path.
    @discardableResult
    func addShapeKeyFromMeshEditCage(to binding: String, named proposed: String? = nil) -> String? {
        guard let session = meshEdit else {
            message = "Open a matching shape in mesh edit mode first."
            return nil
        }
        let cage = session.mesh
        let name = uniqueShapeKeyName(proposed ?? "Key", in: binding)
        edit("Add shape key \(name)") { try $0.setShapeKey(name, on: binding, fromCage: cage) }
        return game.bindings[binding]?.keys?.contains(where: { $0.name == name }) == true ? name : nil
    }

    /// Start editing a temporary duplicate of `binding`'s cage in mesh-edit mode
    /// so the user can sculpt a new shape key directly and click Save shape key.
    func beginShapeKeyFromMeshEditCage(for bindingKey: String, on entityID: String, named proposed: String? = nil) {
        guard !playing, let item = game.entities[entityID], item.mesh == bindingKey,
              let binding = game.bindings[bindingKey],
              let recipe = game.shapes[binding.shape] else { return }
        if shapeKeyDraft != nil { cancelShapeKeyFromMeshEditCage() }
        finishGesture()
        if poseMode != nil { exitPoseMode() }
        if boneEdit != nil { leaveBoneEdit() }
        if weightPaint != nil { leaveWeightPaint() }
        if sculptMode != nil { leaveSculptMode() }
        if paintMode != nil { leavePaintMode() }
        if groomMode != nil { leaveGroomMode() }
        if curveEdit != nil { leaveCurveEdit() }
        let keyName = uniqueShapeKeyName(proposed ?? "Key", in: bindingKey)
        let draftShape = name("\(binding.shape) key draft", asset: true)
        let draftEntityID = name("\(entityID) key draft")
        var cageRecipe = recipe
        let cageCount = recipe.cageEditCount
        let trimmedEdits = Array((recipe.edits ?? []).prefix(cageCount))
        cageRecipe.edits = trimmedEdits.isEmpty ? nil : trimmedEdits
        let worldPose = Pose.world(entityID, in: game.entities) ?? Pose(item)
        var draftEntity = Entity(id: draftEntityID, mesh: draftShape, position: worldPose.position,
                                 scale: V3(worldPose.scale), color: item.color,
                                 metallic: item.metallic, roughness: item.roughness)
        worldPose.write(to: &draftEntity)
        let wasHidden = item.hidden
        let depth = history.undo.count
        do {
            try game.modelShape(cageRecipe, as: draftShape)
            try game.upsert(draftEntity)
            var hiddenItem = item
            hiddenItem.hidden = true
            try game.upsert(hiddenItem)
        } catch {
            _ = game.remove(draftEntityID)
            try? game.removeShape(draftShape)
            report(error)
            return
        }
        shapeKeyDraft = ShapeKeyDraft(binding: bindingKey, entity: entityID, draftEntity: draftEntityID,
                                      draftShape: draftShape, name: keyName, wasHidden: wasHidden,
                                      historyDepth: depth)
        choose(.entity(draftEntityID))
        enterMeshEdit()
        invalidate()
    }

    /// Save the active `shapeKeyDraft` mesh-edit cage as a new shape key,
    /// remove the temporary draft entity and shape, and restore the bound entity.
    @discardableResult
    func commitShapeKeyFromMeshEditCage(named proposed: String? = nil) -> String? {
        guard let draft = shapeKeyDraft else { return nil }
        let editedCage = meshEdit?.key == draft.draftShape ? meshEdit?.mesh : (try? game.cage(ofShape: draft.draftShape))
        guard let editedCage else {
            cancelShapeKeyFromMeshEditCage()
            return nil
        }
        let keyName = uniqueShapeKeyName(proposed ?? draft.name, in: draft.binding)
        cleanupShapeKeyDraft(draft)
        edit("Add shape key \(keyName)") { try $0.setShapeKey(keyName, on: draft.binding, fromCage: editedCage) }
        return game.bindings[draft.binding]?.keys?.contains(where: { $0.name == keyName }) == true ? keyName : nil
    }

    /// Discard the temporary shape-key cage draft without creating a shape key.
    func cancelShapeKeyFromMeshEditCage() {
        guard let draft = shapeKeyDraft else { return }
        cleanupShapeKeyDraft(draft)
    }

    private func cleanupShapeKeyDraft(_ draft: ShapeKeyDraft) {
        shapeKeyDraft = nil
        if meshEdit?.entity == draft.draftEntity { leaveMeshEdit() }
        finishGesture(cancel: true)
        if var item = game.entities[draft.entity] {
            item.hidden = draft.wasHidden
            try? game.upsert(item)
        }
        _ = game.remove(draft.draftEntity)
        try? game.removeShape(draft.draftShape)
        updateHistory { h in
            while h.undo.count > draft.historyDepth { _ = h.popUndo() }
            while h.popRedo() != nil {}
        }
        if game.entities[draft.entity] != nil { choose(.entity(draft.entity)) }
        invalidate()
    }

    func renameShapeKey(_ name: String, to proposed: String, in binding: String) {
        let new = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != name else { return }
        edit("Rename shape key \(name)") { try $0.renameShapeKey(name, to: new, on: binding) }
        if game.bindings[binding]?.keys?.contains(where: { $0.name == new }) == true {
            for id in Array(soloShapeKeys.keys) {
                guard let solo = soloShapeKeys[id], game.entities[id]?.mesh == binding else { continue }
                var saved = solo.saved
                if let value = saved?.removeValue(forKey: name) { saved?[new] = value }
                soloShapeKeys[id] = ShapeKeySolo(key: solo.key == name ? new : solo.key, saved: saved)
            }
        }
    }

    @discardableResult
    func duplicateShapeKey(_ name: String, as proposed: String? = nil, in binding: String) -> String? {
        let copyName = uniqueShapeKeyName(proposed ?? "\(name) copy", in: binding)
        edit("Duplicate shape key \(name)") { try $0.duplicateShapeKey(name, as: copyName, on: binding) }
        return game.bindings[binding]?.keys?.contains(where: { $0.name == copyName }) == true ? copyName : nil
    }

    func removeShapeKey(_ name: String, from binding: String) {
        edit("Remove shape key \(name)") { try $0.removeShapeKey(name, on: binding) }
        if game.bindings[binding]?.keys?.contains(where: { $0.name == name }) != true {
            for id in Array(soloShapeKeys.keys) where game.entities[id]?.mesh == binding {
                if soloShapeKeys[id]?.key == name { soloShapeKeys.removeValue(forKey: id) }
            }
        }
    }

    func moveShapeKey(_ name: String, by offset: Int, in binding: String) {
        guard let keys = game.bindings[binding]?.keys, let index = keys.firstIndex(where: { $0.name == name }),
              keys.indices.contains(index + offset) else { return }
        edit("Reorder shape keys") { try $0.moveShapeKey(name, to: index + offset, on: binding) }
    }

    /// Mirror across `axis` (0 x, 1 y, 2 z) into the left/right counterpart, or
    /// in place for a key without a side.
    func mirrorShapeKey(_ name: String, axis: Int = 0, in binding: String) {
        let twin = Skeleton.mirroredName(name)
        let label = ["X", "Y", "Z"].indices.contains(axis) ? ["X", "Y", "Z"][axis] : "X"
        edit("Mirror shape key \(name) across \(label)") { game in
            if let twin, game.bindings[binding]?.keys?.contains(where: { $0.name == twin }) == true { try game.removeShapeKey(twin, on: binding) }
            try game.mirrorShapeKey(name, on: binding, as: twin, axis: axis)
        }
    }
}
#endif
