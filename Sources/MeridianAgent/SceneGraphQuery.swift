import Foundation
import Meridian

struct SceneGraphPage: Encodable {
    enum Component: String, CaseIterable, Encodable {
        case audio, avatar, basin, cloth, collider, dynamicBody, fixture, garment, hair, light, liquid, model
        case physicalMaterial, shape, trigger, vibration

        func matches(_ entity: Entity, in game: Game) -> Bool {
            switch self {
            case .audio: entity.audio != nil
            case .avatar: game.avatar?.entity == entity.id
            case .basin: entity.basin != nil
            case .cloth: entity.cloth != nil
            case .collider: entity.solid == true || entity.body != nil
            case .dynamicBody: entity.body?.kind == .dynamic
            case .fixture: entity.parent != nil && game.dynamicOwner(of: entity.id) != nil
            case .garment: entity.garment != nil
            case .hair: entity.hair != nil || game.shapes[entity.mesh]?.kind == "hair" || game.groom(entity.mesh) != nil
            case .light: entity.light != nil
            case .liquid: entity.liquid != nil
            case .model: game.model(entity.mesh) != nil
            case .physicalMaterial: game.physicalMaterialName(of: entity) != nil
            case .shape: game.shapes[entity.mesh] != nil
            case .trigger: entity.body?.kind == .trigger
            case .vibration: entity.vibration != nil
            }
        }
    }

    struct Node: Encodable {
        let id, mesh: String
        let parent, joint: String?
        let components: [Component]
        let hidden: Bool
        let worldPosition: D3
        let childCount: Int
        let texture, normalMap, orm, audioClip, retargetSource: String?
        let physicalMaterial, dynamicOwner, vibrationMesh: String?
    }

    let entityCount, rootCount, matchedCount: Int
    let offset: Int
    let nextOffset: Int?
    let nodes: [Node]
}

extension AgentSession {
    func sceneGraph(_ args: Arguments) throws -> SceneGraphPage {
        typealias Component = SceneGraphPage.Component
        let root = try args.optionalString("root"), query = try args.string("query", default: "")
        let offset = try args.integer("offset", default: 0), limit = try args.integer("limit", default: 40)
        guard offset >= 0, (1...500).contains(limit) else { throw Fault("Use a nonnegative offset and a limit of 1...500") }
        let substance = try args.optionalString("material")
        let component = try args.optionalString("component").map { name in
            guard let value = Component(rawValue: name) else { throw Fault("Unknown scene component \(name)") }
            return value
        }
        let entities = game.entities
        if let root, entities[root] == nil { throw Fault("No entity named \(root)", code: "notFound") }

        // Sorting once gives a stable order for both roots and each sibling set.
        var roots: [String] = [], children: [String: [String]] = [:]
        for id in entities.keys.sorted() {
            if let parent = entities[id]?.parent { children[parent, default: []].append(id) }
            else { roots.append(id) }
        }
        var order = root.map { [$0] } ?? roots
        var index = 0, matches = 0
        var nodes: [SceneGraphPage.Node] = []
        while index < order.count {
            let id = order[index]
            index += 1
            let descendants = children[id] ?? []
            order.append(contentsOf: descendants)
            guard let entity = entities[id],
                  query.isEmpty || id.localizedCaseInsensitiveContains(query) || entity.mesh.localizedCaseInsensitiveContains(query),
                  substance == nil || game.physicalMaterialName(of: entity) == substance,
                  component?.matches(entity, in: game) != false else { continue }
            matches += 1
            // Resolving animated joint attachments can sample a rig. Only do
            // that for rows on this page, independent of camera culling.
            guard matches > offset, nodes.count < limit else { continue }
            guard let posed = game.presentedEntity(id) else { throw Fault("Cannot resolve the pose of \(id)") }
            nodes.append(.init(id: id, mesh: entity.mesh, parent: entity.parent, joint: entity.joint,
                               components: Component.allCases.filter { $0.matches(entity, in: game) },
                               hidden: posed.hidden == true, worldPosition: posed.position, childCount: descendants.count,
                               texture: game.appearance(of: entity).texture, normalMap: game.appearance(of: entity).normalMap,
                               orm: game.appearance(of: entity).orm,
                               audioClip: entity.audio?.clip, retargetSource: entity.retarget?.source,
                               physicalMaterial: game.physicalMaterialName(of: entity), dynamicOwner: game.dynamicOwner(of: id),
                               vibrationMesh: entity.vibration.map { $0.mesh ?? entity.mesh }))
        }
        let next = offset + nodes.count
        return SceneGraphPage(entityCount: entities.count, rootCount: roots.count, matchedCount: matches,
                              offset: offset, nextOffset: next < matches ? next : nil, nodes: nodes)
    }
}
