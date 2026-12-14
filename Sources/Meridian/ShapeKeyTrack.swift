import Foundation

/// One shape key value carried by a pose sample.
struct ShapeKeySample: Hashable, Sendable {
    let name: String
    let value: Float

    /// An entity's values in name order, so equal settings hash equally.
    static func list(_ values: [String: Float]?) -> [ShapeKeySample] {
        guard let values, !values.isEmpty else { return [] }
        return values.keys.sorted().map { ShapeKeySample(name: $0, value: values[$0]!) }
    }
}

extension GLTFScene {
    /// Set named morph targets on every mesh that has them. Applied last, so
    /// an entity's value wins over a clip's morph curve.
    func apply(_ keys: [ShapeKeySample], to local: inout [GLTFPose]) {
        guard !keys.isEmpty else { return }
        for n in local.indices where !morphNames[n].isEmpty {
            for key in keys {
                if let target = morphNames[n].firstIndex(of: key.name) { local[n].weights[target] = key.value }
            }
        }
    }
}

extension Model {
    /// Named morph targets, in the order their meshes list them: the shape
    /// keys of a bound shape, or the `targetNames` of an imported file.
    public var shapeKeyNames: [String] {
        var seen = Set<String>()
        return (scene?.morphNames ?? []).flatMap { $0 }.filter { seen.insert($0).inserted }
    }
}

extension Assets {
    /// An entity may only set keys its model has, within each key's range.
    func validateShapeKeys(_ keys: [String: Float], on entity: Entity) throws {
        let names = models[entity.mesh]?.shapeKeyNames ?? []
        for name in keys.keys.sorted() {
            guard names.contains(name) else {
                throw ModelingError("Entity \(entity.id): model \(entity.mesh) has no shape key '\(name)'")
            }
            let limit = ShapeKey.valueLimit
            let range = rigging.bindings[entity.mesh]?.keys?.first { $0.name == name }?.range ?? -limit...limit
            guard range.contains(keys[name]!) else {
                throw ModelingError("Entity \(entity.id): shape key '\(name)' must be within \(range.lowerBound)...\(range.upperBound)")
            }
        }
    }
}

extension AnimationRegistry {
    static let shapeKeyPrefix = "shapeKey."

    /// The key a `shapeKey.<name>` path animates.
    static func shapeKeyName(_ path: String) -> String? {
        path.hasPrefix(shapeKeyPrefix) && path.count > shapeKeyPrefix.count ? String(path.dropFirst(shapeKeyPrefix.count)) : nil
    }

    /// A fixed entity property, or `shapeKey.<name>` for a key the entity
    /// carries. A track may run a key to ±10 whatever its slider range.
    static func entityAccess(_ path: String) -> PropertyAccess<Entity>? {
        if let fixed = entityPaths[path] { return fixed }
        guard let name = shapeKeyName(path) else { return nil }
        let limit = Double(ShapeKey.valueLimit)
        return PropertyAccess(AnimatableProperty(path, .scalar, -limit...limit, "shape key value, 0 at rest and 1 in full"),
                              read: { $0.shapeKeys?[name].map { [Double($0)] } },
                              write: { $0.shapeKeys?[name] = Float($1[0]) })
    }

    /// The shape keys an entity carries, as animatable properties in name order.
    static func shapeKeys(of entity: Entity) -> [PropertyAccess<Entity>] {
        (entity.shapeKeys ?? [:]).keys.sorted().compactMap { entityAccess(shapeKeyPrefix + $0) }
    }

    /// The track path that animates a shape key.
    public static func shapeKeyPath(_ name: String) -> String { shapeKeyPrefix + name }

    /// An entity's own animatable properties beyond the fixed list: one per
    /// shape key it carries. Editors that walk `properties(for:)` add these.
    public static func shapeKeyProperties(of entity: Entity) -> [AnimatableProperty] { shapeKeys(of: entity).map(\.property) }
}
