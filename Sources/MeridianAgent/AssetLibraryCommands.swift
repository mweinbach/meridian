import Foundation
import Meridian

extension AgentSession {
    func libraryOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        let project = try project()
        let scene = try link.map { try project.resolve($0.scene) }
        let root = project.root
        func scope() throws -> LibraryScope {
            guard let value = LibraryScope(rawValue: try a.string("scope", default: "hierarchy")) else {
                throw Fault("scope must be hierarchy, collection or entity")
            }
            return value
        }
        func bindings() throws -> [String: String]? {
            guard let raw = a.fields["bindings"] else { return nil }
            guard case .object(let fields) = raw else { throw Fault("bindings must map source IDs to local IDs") }
            return try fields.mapValues { value in
                guard case .string(let target) = value, !target.isEmpty else {
                    throw Fault("Each binding needs a local entity ID")
                }
                return target
            }
        }
        if op == "libraryEntities" {
            if try scope() == .collection {
                return try Game.libraryCollections(source: expanded(a.string("source")), assetRoot: root)
            }
            return try Game.libraryEntities(source: expanded(a.string("source")), assetRoot: root)
        }
        if op == "assetLinks" {
            let names = try a.optionalString("name").map { [$0] } ?? game.assetLinks.keys.sorted()
            return try names.map { try game.assetLinkStatus($0, assetRoot: root, scene: scene) }
        }
        let name = try a.string("name")
        if op == "makeAssetUnique" {
            try game.makeAssetUnique(name)
            return changed(["name": name])
        }
        guard draftFiles == nil else {
            throw Fault("Import and refresh linked files in the active project before staging a draft.")
        }
        switch op {
        case "linkAsset":
            return try changed(game.linkAsset(source: expanded(a.string("source")), entity: a.string("entity"),
                                              as: name, assetRoot: root, scene: scene, scope: scope(), bindings: bindings() ?? [:]))
        case "refreshAsset":
            let items = try a.fields["discardRemoved"] == nil ? [] : a.array("discardRemoved")
            let removed = try items.map { item -> String in
                guard case .string(let sourceID) = item else { throw Fault("discardRemoved must contain source IDs") }
                return sourceID
            }
            return try changed(game.refreshAsset(name, assetRoot: root, scene: scene, discardRemoved: Set(removed)))
        case "relinkAsset":
            return try changed(game.relinkAsset(name, source: expanded(a.string("source")), entity: a.optionalString("entity"),
                                                assetRoot: root, scene: scene, bindings: bindings()))
        default:
            throw Fault("Unsupported library operation \(op)")
        }
    }
}
