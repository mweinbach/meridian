import Foundation
import Meridian

extension AgentSession {
    func libraryOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        let project = try project()
        let scene = try link.map { try project.resolve($0.scene) }
        let root = project.root
        if op == "libraryEntities" {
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
                                              as: name, assetRoot: root, scene: scene))
        case "refreshAsset":
            return try changed(game.refreshAsset(name, assetRoot: root, scene: scene))
        case "relinkAsset":
            return try changed(game.relinkAsset(name, source: expanded(a.string("source")), entity: a.optionalString("entity"),
                                                assetRoot: root, scene: scene))
        default:
            throw Fault("Unsupported library operation \(op)")
        }
    }
}
