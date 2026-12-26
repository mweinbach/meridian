#if os(macOS)
import AppKit
import CoreTransferable
import Foundation
import Meridian
import SwiftUI
import UniformTypeIdentifiers

/// Typed drag payload exported by Asset Browser tiles and rows.
struct AssetDragPayload: Codable, Equatable, Hashable, Sendable, Transferable {
    static let wirePrefix = "meridian-asset:"
    static let pasteboardType = NSPasteboard.PasteboardType(UTType.json.identifier)

    let category: AssetBrowserCategory
    let name: String

    init(category: AssetBrowserCategory, name: String) {
        self.category = category
        self.name = name
    }

    init?(item: AssetBrowserItem) {
        guard item.isRegistered, item.category != .all else { return nil }
        self.category = item.category
        self.name = item.name
    }

    /// Prefixed JSON string used for reliable cross-target SwiftUI/AppKit drops
    /// without custom Info.plist UTType registration.
    var wireString: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return Self.wirePrefix + text
    }

    static func decode(from wire: String) -> AssetDragPayload? {
        guard wire.hasPrefix(wirePrefix) else { return nil }
        let json = String(wire.dropFirst(wirePrefix.count))
        return decode(from: Data(json.utf8))
    }

    static func decode(from data: Data) -> AssetDragPayload? {
        try? JSONDecoder().decode(AssetDragPayload.self, from: data)
    }

    static func decode(from pasteboard: NSPasteboard) -> AssetDragPayload? {
        if let string = pasteboard.string(forType: .string),
           let decoded = decode(from: string) {
            return decoded
        }
        if let data = pasteboard.data(forType: pasteboardType),
           let decoded = decode(from: data) {
            return decoded
        }
        return nil
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
        ProxyRepresentation(exporting: \.wireString)
    }
}

/// Pure resolved outcome of dropping an `AssetDragPayload` onto a Studio target.
enum AssetDropAction: Equatable, Sendable {
    case spawnMesh(key: String, at: D3, collection: String?)
    case assignMaterial(name: String, to: String)
    case assignMesh(key: String, to: String)
    case assignTexture(name: String, to: String)
    case setSkyLight(name: String)
    case applyEnvironmentPreset(name: String)
    case none
}

/// Pure drop resolution and undoable application for Asset Browser drag-and-drop.
enum AssetDropHandler {
    static let defaultFallbackDistance: Double = 6.0
    static let maximumGroundDistance: Double = 500.0

    /// Resolve a 3D drop position: raycast hit first, then ground plane `y = 0`,
    /// otherwise `fallbackDistance` metres forward along the ray.
    static func spawnPosition(hitPoint: D3?, rayOrigin: D3, rayDirection: D3,
                              fallbackDistance: Double = defaultFallbackDistance) -> D3 {
        if let hitPoint { return hitPoint }
        let dirLen = (rayDirection.x * rayDirection.x
            + rayDirection.y * rayDirection.y
            + rayDirection.z * rayDirection.z).squareRoot()
        guard dirLen > 1e-9 else { return rayOrigin }
        let dir = rayDirection / dirLen
        if abs(dir.y) > 1e-5 {
            let t = -rayOrigin.y / dir.y
            if t.isFinite, t > 0.05, t <= maximumGroundDistance {
                return rayOrigin + dir * t
            }
        }
        return rayOrigin + dir * max(0.5, fallbackDistance)
    }

    private static func hasGeometry(_ key: String, in game: Game) -> Bool {
        game.mesh(key) != nil || game.model(key) != nil
    }

    private static func isEnvironmentTexture(_ name: String, in game: Game) -> Bool {
        if game.environmentProbe(name) != nil { return true }
        guard let asset = game.meridianAssets[name] else { return false }
        let lower = asset.path.lowercased()
        return asset.kind == "environment" || lower.hasSuffix(".hdr") || lower.hasSuffix(".exr")
    }

    static func resolveViewportDrop(_ payload: AssetDragPayload, in game: Game,
                                    hitEntity: String?, hitPoint: D3?,
                                    rayOrigin: D3, rayDirection: D3) -> AssetDropAction {
        switch payload.category {
        case .models, .shapes, .sculpts, .grooms:
            guard hasGeometry(payload.name, in: game) else { return .none }
            let point = spawnPosition(hitPoint: hitPoint, rayOrigin: rayOrigin, rayDirection: rayDirection)
            return .spawnMesh(key: payload.name, at: point, collection: nil)
        case .materials:
            guard let hitEntity, game.entities[hitEntity] != nil,
                  game.visualMaterial(named: payload.name) != nil else { return .none }
            return .assignMaterial(name: payload.name, to: hitEntity)
        case .textures:
            if let hitEntity, game.entities[hitEntity] != nil,
               game.texture(payload.name) != nil {
                return .assignTexture(name: payload.name, to: hitEntity)
            }
            if hitEntity == nil, game.environmentProbe(payload.name) != nil,
               isEnvironmentTexture(payload.name, in: game) {
                return .setSkyLight(name: payload.name)
            }
            return .none
        case .environments:
            if game.environmentProbe(payload.name) != nil {
                return .setSkyLight(name: payload.name)
            }
            if game.environmentPresets[payload.name] != nil {
                return .applyEnvironmentPreset(name: payload.name)
            }
            return .none
        case .all, .textureGraphs, .poseClips, .audio:
            return .none
        }
    }

    static func resolveInspectorDrop(_ payload: AssetDragPayload, in game: Game,
                                     selectedEntity: String?) -> AssetDropAction {
        if payload.category == .environments {
            if game.environmentProbe(payload.name) != nil {
                return .setSkyLight(name: payload.name)
            }
            if game.environmentPresets[payload.name] != nil {
                return .applyEnvironmentPreset(name: payload.name)
            }
            return .none
        }
        guard let id = selectedEntity, let entity = game.entities[id] else { return .none }
        switch payload.category {
        case .materials:
            guard game.visualMaterial(named: payload.name) != nil else { return .none }
            return .assignMaterial(name: payload.name, to: id)
        case .models, .shapes, .sculpts:
            guard entity.fracture == nil, hasGeometry(payload.name, in: game) else { return .none }
            return .assignMesh(key: payload.name, to: id)
        case .textures:
            guard game.texture(payload.name) != nil else { return .none }
            return .assignTexture(name: payload.name, to: id)
        case .all, .textureGraphs, .grooms, .environments, .poseClips, .audio:
            return .none
        }
    }

    static func resolveCollectionDrop(_ payload: AssetDragPayload, in game: Game,
                                      collection: String, at position: D3 = .zero) -> AssetDropAction {
        guard game.collections?.contains(where: { $0.name == collection }) == true else { return .none }
        switch payload.category {
        case .models, .shapes, .sculpts, .grooms:
            guard hasGeometry(payload.name, in: game) else { return .none }
            return .spawnMesh(key: payload.name, at: position, collection: collection)
        default:
            return .none
        }
    }

    static func resolveEntityRowDrop(_ payload: AssetDragPayload, in game: Game,
                                     entityID: String) -> AssetDropAction {
        guard game.entities[entityID] != nil else { return .none }
        switch payload.category {
        case .materials:
            guard game.visualMaterial(named: payload.name) != nil else { return .none }
            return .assignMaterial(name: payload.name, to: entityID)
        case .textures:
            guard game.texture(payload.name) != nil else { return .none }
            return .assignTexture(name: payload.name, to: entityID)
        default:
            return .none
        }
    }

    @MainActor @discardableResult
    static func apply(_ action: AssetDropAction, in editor: Editor) -> Bool {
        guard !editor.playing else { return false }
        switch action {
        case let .spawnMesh(key, position, collection):
            guard hasGeometry(key, in: editor.game) else { return false }
            let entityID = editor.name(key)
            let label = collection.map { "Place \(key) in \($0)" } ?? "Place \(key)"
            editor.edit(label) { game in
                try game.upsert(Entity(id: entityID, mesh: key, position: position))
                if let collection {
                    try game.addEntities([entityID], toCollection: collection)
                }
                editor.choose(.entity(entityID))
                editor.tool = .move
            }
            if let collection { editor.collapsedCollections.remove(collection) }
            return editor.game.entities[entityID] != nil

        case let .assignMaterial(name, targetID):
            guard editor.game.entities[targetID] != nil,
                  editor.game.visualMaterial(named: name) != nil else { return false }
            let targets = editor.selectedIDs.contains(targetID) ? editor.selectedIDs : [targetID]
            editor.assignMaterial(name, to: targets)
            return true

        case let .assignMesh(key, targetID):
            guard editor.game.entities[targetID] != nil,
                  hasGeometry(key, in: editor.game) else { return false }
            if editor.selection != .entity(targetID) { editor.choose(.entity(targetID)) }
            editor.replaceMesh(with: key)
            return editor.game.entities[targetID]?.mesh == key

        case let .assignTexture(name, targetID):
            guard editor.game.entities[targetID] != nil,
                  editor.game.texture(name) != nil else { return false }
            let targets = editor.selectedIDs.contains(targetID) ? editor.selectedIDs : [targetID]
            editor.assignTextureAsAlbedo(name, to: targets)
            return true

        case let .setSkyLight(name):
            guard editor.game.environmentProbe(name) != nil else { return false }
            editor.edit("Set sky light \(name)") { game in
                var env = game.environment
                var sky = env.skyLight ?? SkyLight(map: name)
                sky.map = name
                env.skyLight = sky
                game.environment = env
            }
            editor.showNotice("Applied HDR sky “\(name)”")
            return true

        case let .applyEnvironmentPreset(name):
            guard editor.game.environmentPresets[name] != nil else { return false }
            editor.edit("Apply environment \(name)") { try $0.applyEnvironment(named: name) }
            editor.showNotice("Applied environment preset “\(name)”")
            return true

        case .none:
            return false
        }
    }
}

extension Editor {
    /// Drop an Asset Browser payload onto the viewport at a view point (in points, top-left origin).
    @discardableResult
    func dropAsset(_ payload: AssetDragPayload, at point: CGPoint, in size: CGSize) -> Bool {
        guard !playing, size.width > 0, size.height > 0 else { return false }
        let camera: Camera
        let uv: V2
        let aspect: Float
        if quadView,
           let pane = QuadViewLayout.pane(at: point, in: size),
           let rect = QuadViewLayout.rects(in: size)[pane],
           rect.width > 0, rect.height > 0 {
            aspect = Float(rect.width / rect.height)
            uv = QuadViewLayout.localUV(for: point, in: rect)
            camera = quadViewCamera(for: pane, aspect: aspect)
        } else {
            aspect = Float(size.width / size.height)
            uv = V2(Float(point.x / size.width), Float(point.y / size.height))
            camera = game.camera
        }
        guard camera.isValid else { return false }
        let rayDir = D3(camera.ray(through: uv, aspect: aspect))
        let saved = game.camera
        game.camera = camera
        let hit = game.surfaceHit(uv: uv, aspect: aspect)
        let terrain = hit == nil ? game.terrainPoint(uv: uv, aspect: aspect) : nil
        game.camera = saved
        let action = AssetDropHandler.resolveViewportDrop(
            payload, in: game, hitEntity: hit?.id, hitPoint: hit?.point ?? terrain,
            rayOrigin: camera.rayOrigin(through: uv, aspect: aspect), rayDirection: rayDir
        )
        return AssetDropHandler.apply(action, in: self)
    }

    @discardableResult
    func dropAssetOnInspector(_ payload: AssetDragPayload) -> Bool {
        let action = AssetDropHandler.resolveInspectorDrop(payload, in: game, selectedEntity: entity?.id)
        return AssetDropHandler.apply(action, in: self)
    }

    @discardableResult
    func dropAssetOnCollection(_ payload: AssetDragPayload, collection: String) -> Bool {
        let action = AssetDropHandler.resolveCollectionDrop(payload, in: game, collection: collection, at: cursor3D)
        return AssetDropHandler.apply(action, in: self)
    }

    @discardableResult
    func dropAssetOnEntity(_ payload: AssetDragPayload, entityID: String) -> Bool {
        let action = AssetDropHandler.resolveEntityRowDrop(payload, in: game, entityID: entityID)
        return AssetDropHandler.apply(action, in: self)
    }
}
#endif
