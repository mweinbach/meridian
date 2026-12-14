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
}
#endif
