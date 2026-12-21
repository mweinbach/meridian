#if os(macOS)
import Meridian

/// The outliner's rows: objects under their parents, and a ragdoll's bodies folded under the character they move.
enum OutlineTree {
    struct Node: Identifiable, Equatable {
        let id: String
        let depth: Int
        let branch: Bool
    }

    /// The row an object sits under: its parent, or for a ragdoll body with no parent, its character.
    static func owners(in game: Game) -> [String: String] {
        var owners = [String: String]()
        for (actor, ragdoll) in game.ragdolls where game.entities[actor] != nil {
            for bone in ragdoll.bones where bone.body != actor && game.entities[bone.body]?.parent == nil {
                owners[bone.body] = actor
            }
        }
        for (key, entity) in game.entities { if let parent = entity.parent { owners[key] = parent } }
        return owners
    }

    /// Every row above `name`, nearest first.
    static func ancestors(of name: String, in game: Game) -> [String] {
        let owners = owners(in: game)
        var result = [String](), seen: Set<String> = [name], next = owners[name]
        while let id = next, seen.insert(id).inserted {
            result.append(id)
            next = owners[id]
        }
        return result
    }

    struct CollectionGroup: Identifiable, Equatable {
        let collection: SceneCollection
        let rows: [Node]
        let depth: Int
        let hasChildren: Bool
        var id: String { collection.name }

        init(collection: SceneCollection, rows: [Node], depth: Int = 0, hasChildren: Bool = false) {
            self.collection = collection
            self.rows = rows
            self.depth = depth
            self.hasChildren = hasChildren
        }
    }

    static func rows(in game: Game, collapsed: Set<String>, query: String = "") -> [Node] {
        let keys = game.entities.keys.sorted()
        if !query.isEmpty {
            return keys.filter { $0.localizedCaseInsensitiveContains(query) }.map { Node(id: $0, depth: 0, branch: false) }
        }
        let owners = owners(in: game)
        let children = Dictionary(grouping: keys) { owners[$0] }
        var result = [Node]()
        func visit(_ parent: String?, depth: Int) {
            for key in children[parent] ?? [] {
                let branch = children[key] != nil
                result.append(Node(id: key, depth: depth, branch: branch))
                if branch && !collapsed.contains(key) { visit(key, depth: depth + 1) }
            }
        }
        visit(nil, depth: 0)
        return result
    }

    /// Sorted collections in nested hierarchy order with their visible member rows.
    /// When `query` is non-empty, collections whose name matches, that contain a
    /// matching member, or that have a matching descendant are returned.
    static func collectionGroups(in game: Game, collapsedCollections: Set<String>,
                                 collapsedEntities: Set<String>, query: String = "") -> [CollectionGroup] {
        guard let collections = game.collections, !collections.isEmpty else { return [] }
        let sorted = collections.sorted { $0.name < $1.name }
        let knownNames = Set(sorted.map(\.name))
        let childMap = Dictionary(grouping: sorted) { item -> String? in
            guard let parent = item.parent, knownNames.contains(parent), parent != item.name else { return nil }
            return parent
        }
        let owners = owners(in: game)

        func memberNodes(for collection: SceneCollection) -> [Node] {
            let memberSet = Set(collection.entities.filter { game.entities[$0] != nil })
            let children = Dictionary(grouping: memberSet.sorted()) { id -> String? in
                guard let owner = owners[id], memberSet.contains(owner) else { return nil }
                return owner
            }
            var nodes = [Node]()
            func visit(_ parent: String?, depth: Int) {
                for key in children[parent] ?? [] {
                    let branch = children[key] != nil
                    nodes.append(Node(id: key, depth: depth, branch: branch))
                    if branch && !collapsedEntities.contains(key) { visit(key, depth: depth + 1) }
                }
            }
            visit(nil, depth: 0)
            return nodes
        }

        var groups = [CollectionGroup]()
        groups.reserveCapacity(sorted.count)

        if !query.isEmpty {
            var directMatch = [String: (nameMatches: Bool, members: [String])]()
            for collection in sorted {
                let nameMatches = collection.name.localizedCaseInsensitiveContains(query)
                let matching = collection.entities.filter {
                    game.entities[$0] != nil && (nameMatches || $0.localizedCaseInsensitiveContains(query))
                }
                directMatch[collection.name] = (nameMatches, matching)
            }
            var subtreeMatches = Set<String>()
            var visiting = Set<String>()
            func check(_ name: String) -> Bool {
                if subtreeMatches.contains(name) { return true }
                guard visiting.insert(name).inserted else { return false }
                let info = directMatch[name] ?? (false, [])
                var hit = info.nameMatches || !info.members.isEmpty
                for child in childMap[name] ?? [] {
                    if check(child.name) { hit = true }
                }
                if hit { subtreeMatches.insert(name) }
                return hit
            }
            for collection in sorted { _ = check(collection.name) }

            var visited = Set<String>()
            func visitSearch(_ parent: String?, depth: Int) {
                for collection in childMap[parent] ?? [] where subtreeMatches.contains(collection.name) {
                    guard visited.insert(collection.name).inserted else { continue }
                    let nested = (childMap[collection.name] ?? []).filter { subtreeMatches.contains($0.name) }
                    let info = directMatch[collection.name] ?? (false, [])
                    let collapsed = collapsedCollections.contains(collection.name) && info.nameMatches
                        && info.members.count == collection.entities.count && nested.isEmpty
                    let nodes = collapsed ? [] : info.members.map { Node(id: $0, depth: 0, branch: false) }
                    groups.append(CollectionGroup(collection: collection, rows: nodes, depth: depth,
                                                  hasChildren: !(childMap[collection.name] ?? []).isEmpty))
                    visitSearch(collection.name, depth: depth + 1)
                }
            }
            visitSearch(nil, depth: 0)
            return groups
        }

        var visited = Set<String>()
        func visitTree(_ parent: String?, depth: Int) {
            for collection in childMap[parent] ?? [] {
                guard visited.insert(collection.name).inserted else { continue }
                let nested = childMap[collection.name] ?? []
                let hasChildren = !nested.isEmpty
                if collapsedCollections.contains(collection.name) {
                    groups.append(CollectionGroup(collection: collection, rows: [], depth: depth, hasChildren: hasChildren))
                    continue
                }
                groups.append(CollectionGroup(collection: collection, rows: memberNodes(for: collection),
                                              depth: depth, hasChildren: hasChildren))
                visitTree(collection.name, depth: depth + 1)
            }
        }
        visitTree(nil, depth: 0)
        return groups
    }
}
#endif
