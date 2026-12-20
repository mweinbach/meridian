#if os(macOS)
import Foundation
import Meridian
import XCTest
@testable import MeridianStudio

final class AssetBrowserDragTests: XCTestCase {
    @MainActor
    private func makeEditor() throws -> (Editor, URL) {
        let editor = try Editor(url: nil, audioEnabled: false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let game = Game(seed: 5, terrain: false)
        game.camera = Camera(position: D3(0, 2, 8), yaw: 0, pitch: -0.15)
        try game.upsert(Entity(id: "Hero", mesh: "cube", position: D3(0, 0, 0)))
        try game.setCollection(SceneCollection(name: "Props", entities: []))

        var pillar = ShapeRecipe(kind: "cylinder")
        pillar.radius = 0.4
        pillar.height = 2.0
        try game.modelShape(pillar, as: "Pillar")

        var gold = VisualMaterial()
        gold.color = V3(0.9, 0.72, 0.28)
        gold.metallic = 0.9
        try game.setVisualMaterial(gold, named: "Gold")

        let pixels = [V4](repeating: V4(0.2, 0.6, 0.8, 1), count: 16)
        game.register(texture: try Texture2D(width: 4, height: 4, pixels: pixels), as: "TileTex")
        game.register(texture: try Texture2D(width: 4, height: 4, pixels: pixels), as: "LogoTex")

        let frames = [V2](repeating: V2(0.1, -0.1), count: 480)
        game.register(sound: try AudioClip(sampleRate: 48_000, frames: frames), as: "MusicBed")
        try game.storeEnvironment(as: "Sunset")

        editor.install(game, url: nil, root: root, name: "DragTest", selection: .entity("Hero"))
        return (editor, root)
    }

    func testPayloadWireRoundTrip() {
        let payload = AssetDragPayload(category: .materials, name: "BrushedBrass")
        let wire = payload.wireString
        XCTAssertTrue(wire.hasPrefix(AssetDragPayload.wirePrefix))
        XCTAssertEqual(AssetDragPayload.decode(from: wire), payload)
        XCTAssertNil(AssetDragPayload.decode(from: "meridian-material:BrushedBrass"))
        XCTAssertNil(AssetDragPayload.decode(from: "not-a-payload"))
    }

    func testSpawnPositionFallbackOrder() {
        let hit = D3(1, 2, 3)
        XCTAssertEqual(AssetDropHandler.spawnPosition(hitPoint: hit, rayOrigin: .zero, rayDirection: D3(0, 0, -1)), hit)

        // Hits y = 0 plane at t = 4 -> (0, 0, -4)
        let ground = AssetDropHandler.spawnPosition(
            hitPoint: nil,
            rayOrigin: D3(0, 4, 0),
            rayDirection: D3(0, -1, -1)
        )
        XCTAssertEqual(ground.x, 0, accuracy: 1e-6)
        XCTAssertEqual(ground.y, 0, accuracy: 1e-6)
        XCTAssertEqual(ground.z, -4, accuracy: 1e-6)

        // Looking upward -> camera-forward fallback at 6 m.
        let sky = AssetDropHandler.spawnPosition(
            hitPoint: nil,
            rayOrigin: D3(0, 2, 0),
            rayDirection: D3(0, 1, 0),
            fallbackDistance: 6
        )
        XCTAssertEqual(sky.y, 8, accuracy: 1e-6)
    }

    @MainActor
    func testEditOverlayAndAudioUsageIndexing() async throws {
        let (editor, root) = try makeEditor()
        defer { try? FileManager.default.removeItem(at: root) }

        let before = AssetBrowserIndex.items(in: editor.game, root: root)
        XCTAssertEqual(before.first { $0.category == .textures && $0.name == "LogoTex" }?.usageCount, 0)
        XCTAssertEqual(before.first { $0.category == .audio && $0.name == "MusicBed" }?.usageCount, 0)

        let shot = Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: D3(0, 2, 6))])
        try editor.game.setCutscene(shot, named: "Intro")
        let edit = Edit(
            clips: [EditClip(sequence: "Intro")],
            overlays: [
                EditOverlay(kind: .image, start: 0, duration: 60, name: "Bug", texture: "LogoTex"),
                EditOverlay(kind: .text, start: 0, duration: 30, name: "Title", text: "Hello"),
            ],
            audioTracks: [
                EditAudioClip(audio: "MusicBed", start: 0),
                EditAudioClip(audio: "MusicBed", start: 60),
            ]
        )
        try editor.game.setEdit(edit, named: "MainCut")

        let after = AssetBrowserIndex.items(in: editor.game, root: root)
        XCTAssertEqual(after.first { $0.category == .textures && $0.name == "LogoTex" }?.usageCount, 1)
        XCTAssertEqual(after.first { $0.category == .audio && $0.name == "MusicBed" }?.usageCount, 2)
    }

    @MainActor
    func testDropTargetsAndUndoRedo() async throws {
        let (editor, root) = try makeEditor()
        defer { try? FileManager.default.removeItem(at: root) }

        // Viewport drop: spawn shape.
        let countBefore = editor.game.entities.count
        let shapePayload = AssetDragPayload(category: .shapes, name: "Pillar")
        let spawnAction = AssetDropHandler.resolveViewportDrop(
            shapePayload, in: editor.game, hitEntity: nil, hitPoint: D3(3, 0, -2),
            rayOrigin: D3(0, 2, 8), rayDirection: D3(0, 0, -1)
        )
        XCTAssertEqual(spawnAction, .spawnMesh(key: "Pillar", at: D3(3, 0, -2), collection: nil))
        XCTAssertTrue(AssetDropHandler.apply(spawnAction, in: editor))
        XCTAssertEqual(editor.game.entities.count, countBefore + 1)
        editor.undo()
        XCTAssertEqual(editor.game.entities.count, countBefore)

        // Viewport drop: material onto Hero.
        let matPayload = AssetDragPayload(category: .materials, name: "Gold")
        XCTAssertEqual(
            AssetDropHandler.resolveViewportDrop(matPayload, in: editor.game, hitEntity: "Hero", hitPoint: .zero, rayOrigin: .zero, rayDirection: D3(0, 0, -1)),
            .assignMaterial(name: "Gold", to: "Hero")
        )
        XCTAssertTrue(AssetDropHandler.apply(.assignMaterial(name: "Gold", to: "Hero"), in: editor))
        XCTAssertEqual(editor.game.entities["Hero"]?.visualMaterial, "Gold")
        editor.undo()
        XCTAssertNil(editor.game.entities["Hero"]?.visualMaterial)

        // Inspector drop: texture and mesh onto selected entity.
        editor.choose(.entity("Hero"))
        XCTAssertTrue(editor.dropAssetOnInspector(AssetDragPayload(category: .textures, name: "TileTex")))
        XCTAssertEqual(editor.game.entities["Hero"]?.texture, "TileTex")
        editor.undo()
        XCTAssertNil(editor.game.entities["Hero"]?.texture)

        XCTAssertTrue(editor.dropAssetOnInspector(shapePayload))
        XCTAssertEqual(editor.game.entities["Hero"]?.mesh, "Pillar")
        editor.undo()
        XCTAssertEqual(editor.game.entities["Hero"]?.mesh, "cube")

        // CollectionOutliner drop: spawn into target collection in one undo step.
        editor.cursor3D = D3(-1, 0, 2)
        XCTAssertTrue(editor.dropAssetOnCollection(shapePayload, collection: "Props"))
        let spawnedID = try XCTUnwrap(editor.entity?.id)
        XCTAssertEqual(editor.game.collections?.first(where: { $0.name == "Props" })?.entities, [spawnedID])
        editor.undo()
        XCTAssertNil(editor.game.entities[spawnedID])
        XCTAssertEqual(editor.game.collections?.first(where: { $0.name == "Props" })?.entities, [])

        // CollectionOutliner entity row drop: assign material.
        XCTAssertTrue(editor.dropAssetOnEntity(matPayload, entityID: "Hero"))
        XCTAssertEqual(editor.game.entities["Hero"]?.visualMaterial, "Gold")
        editor.undo()
        XCTAssertNil(editor.game.entities["Hero"]?.visualMaterial)

        // Environment preset drop.
        XCTAssertTrue(editor.dropAssetOnInspector(AssetDragPayload(category: .environments, name: "Sunset")))
    }
}
#endif
