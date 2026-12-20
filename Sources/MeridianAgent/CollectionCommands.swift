import Foundation
import Meridian

extension Catalog {
    static let collectionCommands: [String: Operation] = [
        "setCollection": Operation(
            "Create or update a scene collection by name. Validates names, entity IDs, and renames atomically.",
            required: ["name"],
            [
                "name": "unique non-blank collection name, 1...\(SceneCollection.maximumNameLength) characters",
                "parent": "optional parent collection name for nesting (depth 0...\(SceneCollection.maximumDepth)), or null to move to root",
                "rename": "optional new unused collection name when renaming an existing collection",
                "entities": "optional array of entity IDs replacing the current member list (sorted and deduplicated); mutually exclusive with add/remove",
                "add": "optional array of entity IDs to add to the collection; mutually exclusive with entities",
                "remove": "optional array of entity IDs to remove from the collection without deleting them; mutually exclusive with entities",
                "color": "optional color tag: \(SceneCollectionColor.allCases.map(\.rawValue).joined(separator: " | ")) or null to clear",
                "hidden": "optional boolean; hide members in the viewport (hidden only when every containing collection is hidden)",
                "renderHidden": "optional boolean; hide members when rendering (defaults to false so viewport-hidden collections still render)",
                "locked": "optional boolean; prevent viewport picking and transforms (locked when any containing collection is locked)"
            ]
        ),
        "removeCollection": Operation(
            "Remove a scene collection by name without deleting its member entities.",
            required: ["name"],
            [
                "name": "collection name to remove",
                "ifExists": "default false; when true, removing a missing collection succeeds without error"
            ]
        ),
        "listCollections": Operation(
            "Return all scene collections sorted by name with member counts and flags.",
            [
                "entity": "optional entity ID filter returning only collections containing this entity"
            ]
        )
    ]
}

struct CollectionSummary: Encodable {
    let name: String
    let parent: String?
    let color: SceneCollectionColor?
    let hidden: Bool
    let renderHidden: Bool
    let locked: Bool
    let count: Int
    let entities: [String]

    init(from collection: SceneCollection) {
        name = collection.name
        parent = collection.parent
        color = collection.color
        hidden = collection.isHidden
        renderHidden = collection.isRenderHidden
        locked = collection.isLocked
        count = collection.entities.count
        entities = collection.entities
    }
}

struct CollectionRemovedResult: Encodable {
    let name: String
    let removed: Bool
}

extension AgentSession {
    func collectionOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "setCollection":
            let name = try a.string("name")
            let rename = try a.optionalString("rename")
            let hasEntities = a.fields["entities"] != nil && a.fields["entities"] != .null
            let hasAdd = a.fields["add"] != nil && a.fields["add"] != .null
            let hasRemove = a.fields["remove"] != nil && a.fields["remove"] != .null
            if hasEntities && (hasAdd || hasRemove) {
                throw Fault("Pass either entities or add/remove, not both")
            }
            let existing = game.collections?.first(where: { $0.name == name })
            if rename != nil && existing == nil {
                throw Fault("No collection named '\(name)'", code: "notFound")
            }
            var members: [String]
            if hasEntities {
                members = try a.strings("entities")
            } else {
                var set = Set(existing?.entities ?? [])
                if hasAdd {
                    let added = try a.strings("add")
                    for id in added where game.entities[id] == nil {
                        throw SceneError.invalidEntity(id, reason: "does not exist; cannot add to collection \(name)")
                    }
                    set.formUnion(added)
                }
                if hasRemove {
                    set.subtract(try a.strings("remove"))
                }
                members = set.sorted()
            }
            var color = existing?.color
            if let rawColor = a.fields["color"] {
                if rawColor == .null {
                    color = nil
                } else {
                    let text = try a.string("color")
                    guard let parsed = SceneCollectionColor(rawValue: text) else {
                        throw Fault("color must be one of \(SceneCollectionColor.allCases.map(\.rawValue).joined(separator: ", "))")
                    }
                    color = parsed == .none ? nil : parsed
                }
            }
            let hidden = a.fields["hidden"] == nil ? existing?.hidden : (try a.bool("hidden", default: false) ? true : nil)
            let renderHidden = a.fields["renderHidden"] == nil ? existing?.renderHidden : (try a.bool("renderHidden", default: false) ? true : nil)
            let locked = a.fields["locked"] == nil ? existing?.locked : (try a.bool("locked", default: false) ? true : nil)
            var parent = existing?.parent
            if let rawParent = a.fields["parent"] {
                parent = rawParent == .null ? nil : try a.string("parent")
            }

            let targetName = rename ?? name
            guard SceneCollection.validName(name) else {
                throw SceneError.invalidSnapshot(reason: "Collection name must be non-blank, trimmed, and at most \(SceneCollection.maximumNameLength) characters")
            }
            if let rename {
                guard SceneCollection.validName(rename) else {
                    throw SceneError.invalidSnapshot(reason: "Collection name must be non-blank, trimmed, and at most \(SceneCollection.maximumNameLength) characters")
                }
                if rename != name, game.collections?.contains(where: { $0.name == rename }) == true {
                    throw SceneError.invalidSnapshot(reason: "A collection named \(rename) already exists")
                }
            }
            let updated = SceneCollection(name: targetName, entities: members, color: color,
                                          hidden: hidden, renderHidden: renderHidden, locked: locked,
                                          parent: parent)
            for id in updated.entities where game.entities[id] == nil {
                throw SceneError.invalidEntity(id, reason: "does not exist; cannot add to collection \(targetName)")
            }
            // Validate capacity and hierarchy before mutating so rename + parent stays atomic.
            var candidate = game.collections ?? []
            if let rename, rename != name, let idx = candidate.firstIndex(where: { $0.name == name }) {
                candidate[idx].name = rename
                for i in candidate.indices where candidate[i].parent == name {
                    candidate[i].parent = rename
                }
            }
            if let idx = candidate.firstIndex(where: { $0.name == targetName }) {
                candidate[idx] = updated.normalized()
            } else {
                guard candidate.count < SceneCollection.maximumCount else {
                    throw SceneError.invalidSnapshot(reason: "The scene already has \(SceneCollection.maximumCount) collections")
                }
                candidate.append(updated.normalized())
            }
            try SceneCollection.validateHierarchy(candidate)
            // All validation succeeded; apply atomically via Game helpers.
            if let rename, rename != name {
                try game.renameCollection(name, to: rename)
            }
            try game.setCollection(updated)
            return changed(CollectionSummary(from: updated))

        case "removeCollection":
            let name = try a.string("name")
            let ifExists = try a.bool("ifExists", default: false)
            if game.collections?.contains(where: { $0.name == name }) != true {
                if ifExists { return CollectionRemovedResult(name: name, removed: false) }
                throw Fault("No collection named '\(name)'", code: "notFound")
            }
            try game.removeCollection(name)
            return changed(CollectionRemovedResult(name: name, removed: true))

        case "listCollections":
            let entityFilter = try a.optionalString("entity")
            let all = (game.collections ?? []).sorted { $0.name < $1.name }
            let filtered = entityFilter.map { id in all.filter { $0.entities.contains(id) } } ?? all
            return filtered.map(CollectionSummary.init)

        default:
            throw Fault("Unknown collection operation \(op)")
        }
    }
}

extension MCPServer {
    func collectionParameter(_ name: String, operation: String) -> [String: JSON]? {
        guard Catalog.collectionCommands[operation] != nil else { return nil }
        switch (operation, name) {
        case ("setCollection", "name"), ("setCollection", "rename"), ("removeCollection", "name"):
            return ["type": .string("string"), "minLength": .integer(1), "maxLength": .integer(SceneCollection.maximumNameLength)]
        case ("setCollection", "parent"):
            return ["type": .array([.string("string"), .string("null")]),
                    "minLength": .integer(1), "maxLength": .integer(SceneCollection.maximumNameLength)]
        case ("setCollection", "entities"), ("setCollection", "add"), ("setCollection", "remove"):
            return ["type": .string("array"), "items": .object(["type": .string("string")])]
        case ("setCollection", "color"):
            return ["type": .array([.string("string"), .string("null")]),
                    "enum": .array(SceneCollectionColor.allCases.map { .string($0.rawValue) } + [.null])]
        case ("setCollection", "hidden"), ("setCollection", "renderHidden"), ("setCollection", "locked"), ("removeCollection", "ifExists"):
            return ["type": .string("boolean")]
        case ("listCollections", "entity"):
            return ["type": .string("string")]
        default:
            return nil
        }
    }
}
