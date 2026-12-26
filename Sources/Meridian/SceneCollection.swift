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
    /// Maximum nesting depth below a root collection (roots have depth 0).
    public static let maximumDepth = 16

    public var name: String
    /// Optional parent collection name for nested hierarchies. Omitted when `nil`
    /// so existing saved scenes remain bit-identical.
    public var parent: String? = nil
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
                hidden: Bool? = nil, renderHidden: Bool? = nil, locked: Bool? = nil,
                parent: String? = nil) {
        self.name = name
        self.parent = parent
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
                        hidden: hidden, renderHidden: renderHidden, locked: locked,
                        parent: parent)
    }

    /// Validate that every parent link exists, has no self-parenting or cycles,
    /// and stays within `maximumDepth`. Cycle errors are formatted deterministically
    /// starting at the lexicographically smallest collection name in the cycle.
    public static func validateHierarchy(_ collections: [SceneCollection], prefix: String = "") throws {
        var byName = [String: SceneCollection](minimumCapacity: collections.count)
        for item in collections { byName[item.name] = item }
        for item in collections.sorted(by: { $0.name < $1.name }) {
            guard let parentName = item.parent else { continue }
            guard validName(parentName) else {
                throw SceneError.invalidSnapshot(
                    reason: "\(prefix)collection \(item.name) has an invalid parent name; must be non-blank, trimmed, and at most \(maximumNameLength) characters"
                )
            }
            guard parentName != item.name else {
                throw SceneError.invalidSnapshot(
                    reason: "\(prefix)collection \(item.name) cannot be its own parent"
                )
            }
            guard byName[parentName] != nil else {
                throw SceneError.invalidSnapshot(
                    reason: "\(prefix)collection \(item.name) references missing parent collection \(parentName)"
                )
            }
            var chain: [String] = [item.name]
            var seen: Set<String> = [item.name]
            var cursor: String? = parentName
            while let current = cursor {
                if !seen.insert(current).inserted {
                    if let start = chain.firstIndex(of: current) {
                        let loop = Array(chain[start...])
                        let minIndex = loop.indices.min(by: { loop[$0] < loop[$1] }) ?? 0
                        let rotated = Array(loop[minIndex...]) + Array(loop[..<minIndex]) + [loop[minIndex]]
                        let cycle = rotated.joined(separator: " -> ")
                        throw SceneError.invalidSnapshot(
                            reason: "\(prefix)collection hierarchy contains a cycle: \(cycle)"
                        )
                    }
                }
                chain.append(current)
                let depth = chain.count - 1
                guard depth <= maximumDepth else {
                    throw SceneError.invalidSnapshot(
                        reason: "\(prefix)collection \(item.name) exceeds maximum nesting depth of \(maximumDepth)"
                    )
                }
                cursor = byName[current]?.parent
            }
        }
    }

    /// Nesting depth of `name` inside `collections` (0 for a root collection).
    /// Cycle-safe; returns 0 when `name` is missing.
    public static func depth(of name: String, in collections: [SceneCollection]) -> Int {
        var byName = [String: SceneCollection](minimumCapacity: collections.count)
        for item in collections { byName[item.name] = item }
        var seen: Set<String> = [name]
        var cursor = byName[name]?.parent
        var count = 0
        while let current = cursor, seen.insert(current).inserted, let parent = byName[current] {
            count += 1
            cursor = parent.parent
        }
        return count
    }

    /// Names of all descendant collections below `name` (excluding `name` itself).
    public static func descendants(of name: String, in collections: [SceneCollection]) -> Set<String> {
        var children = [String: [String]]()
        for item in collections {
            if let parent = item.parent { children[parent, default: []].append(item.name) }
        }
        var result = Set<String>()
        var stack = children[name] ?? []
        while let current = stack.popLast() {
            guard current != name, result.insert(current).inserted else { continue }
            if let nested = children[current] { stack.append(contentsOf: nested) }
        }
        return result
    }

    /// Sorted, deduplicated entity IDs belonging directly to `name` or any descendant collection.
    public static func effectiveEntities(of name: String, in collections: [SceneCollection]) -> [String] {
        var byName = [String: SceneCollection](minimumCapacity: collections.count)
        var children = [String: [String]]()
        for item in collections {
            byName[item.name] = item
            if let parent = item.parent { children[parent, default: []].append(item.name) }
        }
        guard byName[name] != nil else { return [] }
        var visited = Set<String>()
        var stack = [name]
        var ids = Set<String>()
        while let current = stack.popLast() {
            guard visited.insert(current).inserted, let item = byName[current] else { continue }
            ids.formUnion(item.entities)
            if let nested = children[current] { stack.append(contentsOf: nested) }
        }
        return ids.sorted()
    }

    /// True when `collection` or any ancestor is hidden for the requested mode.
    public static func isEffectivelyHidden(_ collection: SceneCollection, in collections: [SceneCollection],
                                           forRender: Bool) -> Bool {
        var byName = [String: SceneCollection](minimumCapacity: collections.count)
        for item in collections { byName[item.name] = item }
        return isEffectivelyHidden(collection, lookup: byName, forRender: forRender)
    }

    /// True when `collection` or any ancestor is locked.
    public static func isEffectivelyLocked(_ collection: SceneCollection, in collections: [SceneCollection]) -> Bool {
        var byName = [String: SceneCollection](minimumCapacity: collections.count)
        for item in collections { byName[item.name] = item }
        return isEffectivelyLocked(collection, lookup: byName)
    }

    fileprivate static func isEffectivelyHidden(_ collection: SceneCollection,
                                                lookup: [String: SceneCollection],
                                                forRender: Bool) -> Bool {
        var seen: Set<String> = [collection.name]
        var current: SceneCollection? = collection
        while let item = current {
            if forRender ? item.isRenderHidden : item.isHidden { return true }
            guard let parent = item.parent, seen.insert(parent).inserted else { break }
            current = lookup[parent]
        }
        return false
    }

    fileprivate static func isEffectivelyLocked(_ collection: SceneCollection,
                                                lookup: [String: SceneCollection]) -> Bool {
        var seen: Set<String> = [collection.name]
        var current: SceneCollection? = collection
        while let item = current {
            if item.isLocked { return true }
            guard let parent = item.parent, seen.insert(parent).inserted else { break }
            current = lookup[parent]
        }
        return false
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
           collections.contains(where: { $0.name == soloName }) {
            soloMembers = Set(SceneCollection.effectiveEntities(of: soloName, in: collections))
            hiddenMembers = []
            return
        }
        soloMembers = nil
        var lookup = [String: SceneCollection](minimumCapacity: collections.count)
        for collection in collections { lookup[collection.name] = collection }
        var allMembers = Set<String>()
        var visibleMembers = Set<String>()
        for collection in collections {
            let hidden = SceneCollection.isEffectivelyHidden(collection, lookup: lookup, forRender: forRender)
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
        try SceneCollection.validateHierarchy(next)
        collections = next
    }

    /// Remove a collection by name without deleting its member entities.
    /// Any direct child collections are atomically reparented to the removed
    /// collection's parent (grandparent or `nil`).
    public func removeCollection(_ name: String) throws {
        guard var next = collections, let index = next.firstIndex(where: { $0.name == name }) else {
            throw SceneError.missingAsset(name)
        }
        let grandparent = next[index].parent
        next.remove(at: index)
        for i in next.indices where next[i].parent == name {
            next[i].parent = grandparent
        }
        collections = next.isEmpty ? nil : next
    }

    /// Rename an existing collection, preserving its members and flags and
    /// updating any child collections whose `parent` referenced it.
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
        for i in next.indices where next[i].parent == old {
            next[i].parent = new
        }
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
        var lookup = [String: SceneCollection](minimumCapacity: collections.count)
        for collection in collections { lookup[collection.name] = collection }
        var inAny = false
        for collection in collections where collection.containsEntity(id) {
            inAny = true
            if !SceneCollection.isEffectivelyHidden(collection, lookup: lookup, forRender: forRender) {
                return false
            }
        }
        return inAny
    }

    /// True when any collection containing `id` (or one of its ancestors) is locked.
    public func isLockedByCollection(_ id: String) -> Bool {
        guard let collections, !collections.isEmpty else { return false }
        var lookup = [String: SceneCollection](minimumCapacity: collections.count)
        for collection in collections { lookup[collection.name] = collection }
        return collections.contains {
            $0.containsEntity(id) && SceneCollection.isEffectivelyLocked($0, lookup: lookup)
        }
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
        try SceneCollection.validateHierarchy(result, prefix: "The saved scene is invalid: ")
        return result
    }

    /// Nearest visible, double-sided triangle matching `include`, so callers can
    /// skip locked or solo-filtered entities and pass through to objects behind.
    public func pick(uv: V2, aspect: Float, soloCollection: String? = nil,
                     where include: (String) -> Bool) -> String? {
        pick(uv: uv, aspect: aspect, from: viewCamera, soloCollection: soloCollection, where: include)
    }

    /// An editor can inspect a posed shot from a free camera without changing playback.
    public func pick(uv: V2, aspect: Float, from camera: Camera, soloCollection: String? = nil,
                     where include: (String) -> Bool) -> String? {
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
    /// Sorted asset keys registered as HDR environment probes.
    public var environmentProbeNames: [String] { assets.probes.keys.sorted() }
}
