#if os(macOS)
import Foundation
import Meridian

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

    // MARK: The list

    /// Shapes whose cage matches a binding's, so each can become a key.
    func shapeKeySources(for binding: String) -> [String] {
        guard let bound = game.bindings[binding], let cage = try? game.bindingCage(binding) else { return [] }
        return game.shapes.keys.sorted().filter { name in
            guard name != bound.shape, let other = try? game.cage(ofShape: name) else { return false }
            return other.faceStart == cage.faceStart && other.corners == cage.corners
        }
    }

    func addShapeKey(from shape: String, to binding: String) {
        var name = shape, n = 2
        while game.bindings[binding]?.keys?.contains(where: { $0.name == name }) == true { name = "\(shape) \(n)"; n += 1 }
        edit("Add shape key \(name)") { try $0.setShapeKey(name, on: binding, from: .shape(shape)) }
    }

    func removeShapeKey(_ name: String, from binding: String) {
        edit("Remove shape key \(name)") { try $0.removeShapeKey(name, on: binding) }
    }

    func moveShapeKey(_ name: String, by offset: Int, in binding: String) {
        guard let keys = game.bindings[binding]?.keys, let index = keys.firstIndex(where: { $0.name == name }),
              keys.indices.contains(index + offset) else { return }
        edit("Reorder shape keys") { try $0.moveShapeKey(name, to: index + offset, on: binding) }
    }

    /// Mirror across X into the left/right counterpart, or in place for a key without a side.
    func mirrorShapeKey(_ name: String, in binding: String) {
        let twin = Skeleton.mirroredName(name)
        edit("Mirror shape key \(name)") { game in
            if let twin, game.bindings[binding]?.keys?.contains(where: { $0.name == twin }) == true { try game.removeShapeKey(twin, on: binding) }
            try game.mirrorShapeKey(name, on: binding, as: twin)
        }
    }
}
#endif
