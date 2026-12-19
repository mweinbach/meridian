import Foundation

/// Color tag assigned to a scene collection in the outliner.
public enum SceneCollectionColor: String, Codable, CaseIterable, Sendable {
    case none, red, orange, yellow, green, blue, purple, pink, brown
}

/// A named group of entity IDs used to control viewport visibility, render
/// visibility, and editor locking without changing the transform hierarchy.
///
/// Visibility follows Blender's rule: an entity is hidden for a given mode
/// (`forRender: false` using `hidden`, or `forRender: true` using `renderHidden`)
/// only when it belongs to at least one collection and every collection
/// containing it is hidden for that mode. When `renderHidden` is `nil`, it
/// defaults to `false` so a collection hidden in the viewport still renders.
///
/// Locking is conservative: an entity is locked when any collection containing
/// it has `locked == true`.
public struct SceneCollection: Codable, Equatable, Sendable {
    public static let maximumCount = 256
    public static let maximumNameLength = 120

    public var name: String
    public var color: SceneCollectionColor?
    public var hidden: Bool?
    public var renderHidden: Bool?
    public var locked: Bool?
    /// Sorted, deduplicated entity IDs belonging to this collection.
    public var entities: [String]

    public var isHidden: Bool { hidden == true }
    public var isRenderHidden: Bool { renderHidden == true }
    public var isLocked: Bool { locked == true }
    public var effectiveColor: SceneCollectionColor { color ?? .none }

    public init(name: String, entities: [String] = [], color: SceneCollectionColor? = nil,
                hidden: Bool? = nil, renderHidden: Bool? = nil, locked: Bool? = nil) {
        self.name = name
        self.entities = Array(Set(entities)).sorted()
        self.color = color == SceneCollectionColor.none ? nil : color
        self.hidden = hidden == true ? true : nil
        self.renderHidden = renderHidden == true ? true : nil
        self.locked = locked == true ? true : nil
    }

    /// True when `name` is non-blank, within `maximumNameLength`, and has no
    /// leading or trailing whitespace.
    public static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= maximumNameLength
            && name.trimmingCharacters(in: .whitespacesAndNewlines) == name
    }

    /// Canonical form with sorted, deduplicated entities and default flags omitted.
    public func normalized() -> SceneCollection {
        SceneCollection(name: name, entities: entities, color: color,
                        hidden: hidden, renderHidden: renderHidden, locked: locked)
    }

    /// Fast sorted membership lookup.
    func containsEntity(_ id: String) -> Bool {
        var low = 0, high = entities.count
        while low < high {
            let mid = low + (high - low) / 2
            let current = entities[mid]
            if current == id { return true }
            if current < id { low = mid + 1 } else { high = mid }
        }
        return false
    }
}

/// Per-frame precomputed visibility mask built once when a scene has collections.
struct CollectionVisibilityFilter {
    private let soloMembers: Set<String>?
    private let hiddenMembers: Set<String>

    init(collections: [SceneCollection], forRender: Bool, soloCollection: String?) {
        if let soloName = soloCollection,
           let solo = collections.first(where: { $0.name == soloName }) {
            soloMembers = Set(solo.entities)
            hiddenMembers = []
            return
        }
        soloMembers = nil
        var allMembers = Set<String>()
        var visibleMembers = Set<String>()
        for collection in collections {
            let hidden = forRender ? collection.isRenderHidden : collection.isHidden
            for id in collection.entities {
                allMembers.insert(id)
                if !hidden { visibleMembers.insert(id) }
            }
        }
        hiddenMembers = allMembers.subtracting(visibleMembers)
    }

    func isHidden(_ id: String) -> Bool {
        if let soloMembers { return !soloMembers.contains(id) }
        return hiddenMembers.contains(id)
    }
}

extension Game {
    /// Create or replace a collection by name. Validates the name, capacity, and
    /// every referenced entity ID before mutating the scene.
    public func setCollection(_ collection: SceneCollection) throws {
        guard SceneCollection.validName(collection.name) else {
            throw SceneError.invalidSnapshot(reason: "Collection name must be non-blank, trimmed, and at most \(SceneCollection.maximumNameLength) characters")
        }
        let clean = collection.normalized()
        for id in clean.entities where entities[id] == nil {
            throw SceneError.invalidEntity(id, reason: "does not exist; cannot add to collection \(clean.name)")
        }
        var next = collections ?? []
        if let index = next.firstIndex(where: { $0.name == clean.name }) {
            next[index] = clean
        } else {
            guard next.count < SceneCollection.maximumCount else {
                throw SceneError.invalidSnapshot(reason: "The scene already has \(SceneCollection.maximumCount) collections")
            }
            next.append(clean)
            next.sort { $0.name < $1.name }
        }
        collections = next
    }

    /// Remove a collection by name without deleting its member entities.
    public func removeCollection(_ name: String) throws {
        guard var next = collections, let index = next.firstIndex(where: { $0.name == name }) else {
            throw SceneError.missingAsset(name)
        }
        next.remove(at: index)
        collections = next.isEmpty ? nil : next
    }

    /// Rename an existing collection, preserving its members and flags.
    public func renameCollection(_ old: String, to new: String) throws {
        guard SceneCollection.validName(new) else {
            throw SceneError.invalidSnapshot(reason: "Collection name must be non-blank, trimmed, and at most \(SceneCollection.maximumNameLength) characters")
        }
        guard var next = collections, let index = next.firstIndex(where: { $0.name == old }) else {
            throw SceneError.missingAsset(old)
        }
        guard old != new else { return }
        guard !next.contains(where: { $0.name == new }) else {
            throw SceneError.invalidSnapshot(reason: "A collection named \(new) already exists")
        }
        next[index].name = new
        next.sort { $0.name < $1.name }
        collections = next
    }

    /// Add existing entity IDs to a collection without removing current members.
    public func addEntities(_ ids: [String], toCollection name: String) throws {
        guard var next = collections, let index = next.firstIndex(where: { $0.name == name }) else {
            throw SceneError.missingAsset(name)
        }
        for id in ids where entities[id] == nil {
            throw SceneError.invalidEntity(id, reason: "does not exist; cannot add to collection \(name)")
        }
        guard !ids.isEmpty else { return }
        var members = Set(next[index].entities)
        members.formUnion(ids)
        next[index].entities = members.sorted()
        collections = next
    }

    /// Remove entity IDs from a collection without deleting the entities themselves.
    public func removeEntities(_ ids: [String], fromCollection name: String) throws {
        guard var next = collections, let index = next.firstIndex(where: { $0.name == name }) else {
            throw SceneError.missingAsset(name)
        }
        guard !ids.isEmpty else { return }
        let drop = Set(ids)
        next[index].entities.removeAll { drop.contains($0) }
        collections = next
    }

    /// True when `id` belongs to at least one collection and every collection
    /// containing it is hidden for the requested mode.
    ///
    /// When `forRender` is `false`, `hidden` is checked (nil means visible).
    /// When `forRender` is `true`, `renderHidden` is checked (nil means visible).
    public func isHiddenByCollection(_ id: String, forRender: Bool) -> Bool {
        guard let collections, !collections.isEmpty else { return false }
        var inAny = false
        for collection in collections where collection.containsEntity(id) {
            inAny = true
            let hidden = forRender ? collection.isRenderHidden : collection.isHidden
            if !hidden { return false }
        }
        return inAny
    }

    /// True when any collection containing `id` is locked.
    public func isLockedByCollection(_ id: String) -> Bool {
        guard let collections, !collections.isEmpty else { return false }
        return collections.contains { $0.isLocked && $0.containsEntity(id) }
    }

    /// Replace an entity ID inside all collections when an entity is renamed.
    public func renameEntityInCollections(_ old: String, to new: String) {
        guard old != new, var next = collections else { return }
        var modified = false
        for i in next.indices where next[i].containsEntity(old) {
            var members = Set(next[i].entities)
            members.remove(old)
            members.insert(new)
            next[i].entities = members.sorted()
            modified = true
        }
        if modified { collections = next }
    }

    func pruneCollections(removing removed: Set<String>) {
        guard var next = collections, !removed.isEmpty else { return }
        var modified = false
        for i in next.indices {
            let before = next[i].entities.count
            next[i].entities.removeAll { removed.contains($0) }
            if next[i].entities.count != before { modified = true }
        }
        if modified { collections = next }
    }

    func collectionVisibilityFilter(forRender: Bool, soloCollection: String?) -> CollectionVisibilityFilter? {
        guard let collections, !collections.isEmpty else { return nil }
        return CollectionVisibilityFilter(collections: collections, forRender: forRender, soloCollection: soloCollection)
    }

    static func validateCollections(_ raw: [SceneCollection]?, in entities: [String: Entity]) throws -> [SceneCollection]? {
        guard let raw, !raw.isEmpty else { return nil }
        guard raw.count <= SceneCollection.maximumCount else {
            throw SceneError.invalidSnapshot(reason: "The saved scene is invalid: it has \(raw.count) collections; at most \(SceneCollection.maximumCount)")
        }
        var seen = Set<String>()
        var result: [SceneCollection] = []
        result.reserveCapacity(raw.count)
        for item in raw {
            guard SceneCollection.validName(item.name) else {
                throw SceneError.invalidSnapshot(reason: "The saved scene is invalid: collection name must be non-blank, trimmed, and at most \(SceneCollection.maximumNameLength) characters")
            }
            guard seen.insert(item.name).inserted else {
                throw SceneError.invalidSnapshot(reason: "The saved scene is invalid: collection \(item.name) appears twice")
            }
            let clean = item.normalized()
            for id in clean.entities where entities[id] == nil {
                throw SceneError.invalidEntity(id, reason: "referenced by collection \(clean.name) does not exist")
            }
            result.append(clean)
        }
        result.sort { $0.name < $1.name }
        return result
    }

    /// Nearest visible, double-sided triangle matching `include`, so callers can
    /// skip locked or solo-filtered entities and pass through to objects behind.
    public func pick(uv: V2, aspect: Float, soloCollection: String? = nil,
                     where include: (String) -> Bool) -> String? {
        let camera = viewCamera
        guard camera.isValid, aspect.isFinite, aspect > 0, (0...1).contains(uv.x), (0...1).contains(uv.y) else { return nil }
        let direction = camera.ray(through: uv, aspect: aspect)
        let depth = dot(direction, camera.forward)
        guard depth > 0, (camera.far / depth).isFinite else { return nil }
        let near = camera.near / depth
        let far = camera.far / depth
        let mask = collectionVisibilityFilter(forRender: false, soloCollection: soloCollection)
        var candidates: [Draw] = []
        var owners: [String] = []
        for id in orderedIDs where include(id) && mask?.isHidden(id) != true {
            guard let entity = presentedEntity(id), entity.hidden != true else { continue }
            for draw in draws(for: entity, eye: camera.position) {
                let along = dot(draw.offset, direction), radius = draw.radius
                guard along + radius >= near, along - radius <= far else { continue }
                let delta = draw.offset - direction * along
                guard dot(delta, delta) <= radius * radius else { continue }
                candidates.append(draw)
                owners.append(id)
            }
        }
        guard !candidates.isEmpty,
              let hit = queryCache.world(candidates).hit(origin: .zero, direction: direction,
                                                          minimum: near, maximum: far) else { return nil }
        return owners[hit.draw]
    }

    /// Sorted asset keys registered as glTF/GLB or rigged models.
    public var modelNames: [String] { assets.models.keys.sorted() }
    /// Sorted asset keys registered as hair grooms.
    public var groomNames: [String] { assets.grooms.keys.sorted() }
    /// Sorted asset keys registered as audio clips.
    public var soundNames: [String] { assets.sounds.keys.sorted() }
    /// Sorted asset keys registered as HDR environment probes.
    public var environmentProbeNames: [String] { assets.probes.keys.sorted() }
}
