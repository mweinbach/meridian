#if os(macOS)
import Foundation
import Meridian

/// What happens to the objects that use a material when it is deleted.
enum MaterialRemoval: Equatable {
    /// Users keep their current look as inline fields and lose the binding.
    case bake
    /// Users switch to another library material or preset, keeping their overrides.
    case reassign(String)
    /// Users lose the binding and fall back to their own inline fields.
    case unbind
}

enum MaterialSort: String, CaseIterable { case name = "Name", users = "Users" }

/// A per-object field layered over a bound material. See `VisualMaterial.resolve`.
enum MaterialField: String, CaseIterable {
    case color, emission, emissionMap, emissionStrength, metallic, roughness, texture, normalMap, orm, shading, alphaCutoff, uv, physicalMaterial

    var title: String {
        switch self {
        case .color: "Tint"
        case .emission: "Added emission"
        case .emissionMap: "Emission map"
        case .emissionStrength: "Emission strength"
        case .metallic: "Metallic"
        case .roughness: "Roughness"
        case .texture: "Albedo map"
        case .normalMap: "Normal map"
        case .orm: "ORM map"
        case .shading: "Shader"
        case .alphaCutoff: "Cutout"
        case .uv: "UV mapping"
        case .physicalMaterial: "Physical material"
        }
    }

    func isSet(on e: Entity) -> Bool {
        switch self {
        case .color: e.color != V3(repeating: 1)
        case .emission: e.emission != .zero
        case .emissionMap: e.emissionMap != nil
        case .emissionStrength: e.emissionStrength != nil
        case .metallic: e.metallic != 0 || e.pins("metallic")
        case .roughness: e.roughness != 0.7 || e.pins("roughness")
        case .texture: e.texture != nil
        case .normalMap: e.normalMap != nil
        case .orm: e.orm != nil
        case .shading: e.shading != nil
        case .alphaCutoff: e.alphaCutoff != nil
        case .uv: e.uv != nil
        case .physicalMaterial: e.physicalMaterial != nil
        }
    }

    /// Return the field to the value that lets the material show through.
    func clear(_ e: inout Entity) {
        switch self {
        case .color: e.color = V3(repeating: 1)
        case .emission: e.emission = .zero
        case .emissionMap: e.emissionMap = nil
        case .emissionStrength: e.emissionStrength = nil
        case .metallic: e.metallic = 0; e.pin("metallic", false)
        case .roughness: e.roughness = 0.7; e.pin("roughness", false)
        case .texture: e.texture = nil
        case .normalMap: e.normalMap = nil
        case .orm: e.orm = nil
        case .shading: e.shading = nil
        case .alphaCutoff: e.alphaCutoff = nil
        case .uv: e.uv = nil
        case .physicalMaterial: e.physicalMaterial = nil
        }
    }
}

extension Editor {
    static let materialDragPrefix = "meridian-material:"

    func materialNames(matching query: String = "", sort: MaterialSort = .name) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let names = game.visualMaterials.keys.filter { trimmed.isEmpty || $0.localizedCaseInsensitiveContains(trimmed) }
        guard sort == .users else { return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
        let counts = materialUseCounts
        return names.sorted { (counts[$0] ?? 0, $1) > (counts[$1] ?? 0, $0) }
    }

    /// Users per material in one pass over the scene.
    var materialUseCounts: [String: Int] {
        game.entities.values.reduce(into: [:]) { counts, e in if let key = e.visualMaterial { counts[key, default: 0] += 1 } }
    }

    var materialChoices: [String] { game.visualMaterials.keys.sorted() + VisualMaterial.presets.keys.sorted() }

    func unusedMaterialName(_ base: String) -> String {
        var result = base, number = 1
        while game.visualMaterial(named: result) != nil { number += 1; result = "\(base) \(number)" }
        return result
    }

    private func materialName(_ proposed: String) -> String? {
        let key = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard VisualMaterial.validName(key), game.visualMaterials[key] == nil else {
            message = "Choose an unused material name of 1 to 160 characters that is not a preset."
            return nil
        }
        return key
    }

    /// A new library material, copied from a preset or a neutral default.
    @discardableResult func createMaterial(from preset: String? = nil) -> String? {
        guard !playing else { return nil }
        let key = unusedMaterialName(preset.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Material")
        let look = preset.flatMap { VisualMaterial.presets[$0] } ?? VisualMaterial()
        edit("New material \(key)") { try $0.setVisualMaterial(look, named: key) }
        return game.visualMaterials[key] == nil ? nil : key
    }

    /// Move the active object's resolved look into a new material and bind every selected object to it.
    @discardableResult func saveSelectionAsMaterial(_ proposed: String? = nil) -> String? {
        guard !playing, let item = entity else { return nil }
        guard let key = materialName(proposed ?? unusedMaterialName(item.visualMaterial.map { "\($0) \(item.id)" } ?? item.id))
        else { return nil }
        let others = selectedIDs.filter { $0 != item.id }
        edit("Save \(key)") { game in
            try game.extractVisualMaterial(from: item.id, as: key)
            if !others.isEmpty { try game.assignVisualMaterial(key, to: others) }
        }
        return game.visualMaterials[key] == nil ? nil : key
    }

    func renameMaterial(_ old: String, to proposed: String) {
        guard proposed.trimmingCharacters(in: .whitespacesAndNewlines) != old, let key = materialName(proposed) else { return }
        edit("Rename \(old) to \(key)") { try $0.renameVisualMaterial(old, to: key) }
    }

    @discardableResult func duplicateMaterial(_ name: String) -> String? {
        guard let look = game.visualMaterial(named: name) else { return nil }
        let key = unusedMaterialName(name + " copy")
        edit("Duplicate \(name)") { try $0.setVisualMaterial(look, named: key) }
        return game.visualMaterials[key] == nil ? nil : key
    }

    func deleteMaterial(_ name: String, users removal: MaterialRemoval = .bake) {
        guard game.visualMaterials[name] != nil else { return }
        if case .bake = removal, game.visualMaterials[name]?.shaderGraph != nil, !game.visualMaterialUsers(name).isEmpty {
            message = "A live shader needs a library material. Reassign its users or show their own surfaces before deleting it."
            return
        }
        if case .reassign(let other) = removal, other == name || game.visualMaterial(named: other) == nil { return }
        edit("Delete \(name)") { game in
            let users = game.visualMaterialUsers(name)
            switch removal {
            case .bake:
                for id in users {
                    guard let e = game.entities[id] else { continue }
                    var baked = game.appearance(of: e)
                    baked.visualMaterial = nil
                    baked.materialOverrides = nil
                    try game.upsert(baked)
                }
            case .reassign(let other): try game.assignVisualMaterial(other, to: users)
            case .unbind: try game.assignVisualMaterial(nil, to: users)
            }
            try game.setVisualMaterial(nil, named: name)
        }
    }

    func selectMaterialUsers(_ name: String) {
        let users = game.visualMaterialUsers(name)
        guard let first = users.first else { return }
        setSelection(Set(users.map(Selection.entity)), active: .entity(first))
    }

    /// Bind objects without changing their overrides. `nil` unbinds.
    func assignMaterial(_ name: String?, to ids: [String]) {
        let targets = ids.filter { game.entities[$0] != nil && game.entities[$0]?.visualMaterial != name }
        guard !targets.isEmpty else { return }
        let label = name.map { "Assign \($0)" } ?? "Remove material"
        edit(targets.count == 1 ? "\(label) to \(targets[0])" : "\(label) to \(targets.count) objects") {
            try $0.assignVisualMaterial(name, to: targets)
        }
    }

    /// Handle a material dragged from the library onto an object.
    @discardableResult func dropMaterial(_ payload: String, on id: String?) -> Bool {
        guard payload.hasPrefix(Self.materialDragPrefix), let id, game.entities[id] != nil, !playing else { return false }
        let name = String(payload.dropFirst(Self.materialDragPrefix.count))
        guard game.visualMaterial(named: name) != nil else { return false }
        // Dropping on a selected object assigns to the whole selection, as in most editors.
        let ids = selectedIDs.contains(id) ? selectedIDs : [id]
        assignMaterial(name, to: ids)
        return true
    }

    /// Give the selected objects their own copy of their material so later edits affect only them.
    @discardableResult func makeMaterialUnique() -> String? {
        guard let item = entity, let source = item.visualMaterial, let look = game.visualMaterial(named: source) else { return nil }
        let ids = selectedIDs.filter { game.entities[$0]?.visualMaterial == source }
        let key = unusedMaterialName(ids.count == 1 ? "\(source) \(item.id)" : "\(source) copy")
        edit("Make \(source) unique") { game in
            try game.setVisualMaterial(look, named: key)
            try game.assignVisualMaterial(key, to: ids)
        }
        return game.visualMaterials[key] == nil ? nil : key
    }

    func clearOverride(_ field: MaterialField, on ids: [String]) {
        var changed = [Entity]()
        for id in ids {
            guard var e = game.entities[id], field.isSet(on: e) else { continue }
            field.clear(&e)
            changed.append(e)
        }
        guard !changed.isEmpty else { return }
        edit("Clear \(field.title.lowercased())") { game in for e in changed { try game.upsert(e) } }
    }

    func clearAllOverrides(on ids: [String]) {
        var changed = [Entity]()
        for id in ids {
            guard let e = game.entities[id], e.visualMaterial != nil else { continue }
            var next = e
            for field in MaterialField.allCases { field.clear(&next) }
            if next != e { changed.append(next) }
        }
        guard !changed.isEmpty else { return }
        edit("Clear overrides") { game in for e in changed { try game.upsert(e) } }
    }

    /// Override metallic or roughness exactly, including at the value that would otherwise inherit.
    func setPinned(_ field: MaterialField, _ value: Float) {
        guard field == .metallic || field == .roughness else { return }
        modifyAll("Set \(field.rawValue)") { e in
            if field == .metallic { e.metallic = value } else { e.roughness = value }
            e.pin(field.rawValue, e.visualMaterial != nil)
        }
    }

    /// Change one library material. Every user follows. A drag of the same field
    /// in quick succession joins one undo step. With the timeline open, animated
    /// fields key at the playhead instead, like object properties.
    func updateMaterial(_ name: String, field: String, _ change: (inout VisualMaterial) -> Void) {
        guard !playing, let stored = game.visualMaterials[name] else { return }
        if materialKeyed(name, change) { return }
        var next = stored
        change(&next)
        guard next != stored else { return }
        if let reason = next.validationError { message = reason + "."; return }
        edit("Edit \(name) \(field)", coalesce: "material:\(name):\(field)") { game in
            do { try game.setVisualMaterial(next, named: name) }
            catch SceneError.invalidEntity(let id, let reason) {
                throw StudioError.message(reason.map { "“\(id)”: \($0)." }
                    ?? "That physical material would put the mass of \(id) outside 0.001–1,000,000 kg.")
            }
        }
    }

    /// The material as the open timeline stages it at the playhead.
    func shownMaterial(_ name: String) -> VisualMaterial? {
        guard let look = game.visualMaterials[name] else { return nil }
        guard keyingActive, let doc = timelineDocument else { return look }
        return doc.staging(look, named: name, at: keyTick)
    }

    private func materialKeyed(_ name: String, _ change: (inout VisualMaterial) -> Void) -> Bool {
        guard keyingActive, let doc = timelineDocument, let base = game.visualMaterials[name] else { return false }
        let target = AnimationTarget.material(name)
        let start = doc.staging(base, named: name, at: keyTick)
        var result = start
        change(&result)
        guard result != start else { return true }
        var stored = result, keys = [(target: AnimationTarget, path: String, value: [Double])]()
        for property in AnimationRegistry.properties(for: target) {
            let path = property.path
            guard let from = AnimationRegistry.value(path, of: start), let to = AnimationRegistry.value(path, of: result),
                  let rest = AnimationRegistry.value(path, of: base) else { continue }
            if from != to, doc.track(target, path) != nil || timeline.autoKey {
                keys.append((target, path, to))
                AnimationRegistry.set(rest, path, on: &stored)
            } else if from == to, from != rest { AnimationRegistry.set(rest, path, on: &stored) }
        }
        if let reason = stored.validationError { message = reason + "."; return true }
        let t = keyTick
        edit(keys.isEmpty ? "Edit \(name)" : "Key \(name) \(keys.map(\.path).joined(separator: ", "))") { game in
            if game.visualMaterials[name] != stored { try game.setVisualMaterial(stored, named: name) }
            if !keys.isEmpty { try storeTimeline(try keyed(doc, keys, at: t)) }
        }
        return true
    }
}
#endif
