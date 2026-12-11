import Foundation
import XCTest
@testable import Meridian

final class MissionTests: XCTestCase {
    func testPlayAgainRestoresTheLevelAfterSavingProgressAndFracturingACommandedWall() throws {
        let game = Game(terrain: false)
        var wall = Entity(id: "gate", position: D3(0, 1.5, -2), scale: V3(4, 3, 0.2), solid: true)
        wall.fracture = Fracture(columns: 6, rows: 5)
        try game.upsert(wall)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(Entity(id: "beacon", position: .zero, hidden: true))
        try game.setCutscene(Cutscene(duration: 32, cameras: [.init(tick: 0, position: .zero)]), named: "Opening")
        try game.setMission(title: "Start", steps: [MissionStep(target: "gate", title: "Light", radius: 3, reveal: "beacon")])
        game.setView(.firstPerson, at: .zero)
        try game.playCutscene("Opening")
        let initial = try game.save()
        try game.markLevelStart()
        XCTAssertEqual(initial, try game.save())
        XCTAssertFalse(game.playAgain())
        XCTAssertTrue(game.skipCutscene())
        _ = try game.damage(at: wall.position, radius: 1.2, energy: 3)
        game.step(ticks: 3)
        XCTAssertTrue(game.interact())
        XCTAssertTrue(game.mission!.finished)
        XCTAssertGreaterThan(game.entities.count, 3)
        XCTAssertTrue(game.entities["gate"]!.fracture!.isDamaged)
        let progress = try game.save()
        try game.load(progress, asProgress: true)
        XCTAssertTrue(game.respawn())
        XCTAssertTrue(game.entities["gate"]!.fracture!.isDamaged)
        let copy = try game.fork()
        for level in [game, copy] {
            XCTAssertTrue(level.playAgain())
            XCTAssertEqual(try level.save(), initial)
            XCTAssertEqual(level.cutsceneStatus?.tick, 0)
            XCTAssertFalse(level.entities["gate"]!.fracture!.isDamaged)
            XCTAssertTrue(level.recentFootfalls.isEmpty)
        }
        try game.load(Game(terrain: false).save())
        XCTAssertFalse(game.playAgain())
        XCTAssertTrue(game.entities.isEmpty)
    }

    func testNestedTargetsReplayAndVisibilityRollback() throws {
        let game = Game(terrain: false)
        let origin = D3(1e12, 0, -1e12)
        try game.upsert(Entity(id: "dock", position: origin, yaw: .pi / 2))
        try game.upsert(Entity(id: "stone", position: D3(0, 0, -4), parent: "dock"))
        try game.upsert(Entity(id: "lamp", position: origin, hidden: true))
        let steps = [MissionStep(target: "stone", title: "Lift", radius: 0.25, hide: true, reveal: "lamp", checkpoint: true),
                     MissionStep(target: "lamp", title: "Light", radius: 0.5, automatic: true, hide: true)]
        try game.setMission(title: "Port", steps: steps)
        XCTAssertFalse(game.remove("dock"))
        game.setView(.thirdPerson, at: origin)
        XCTAssertFalse(game.interact())
        game.setView(.firstPerson, at: origin + D3(4, 0, 0))
        XCTAssertTrue(game.interact())
        XCTAssertFalse(game.interact())
        XCTAssertEqual(game.entities["lamp"]?.hidden, false)
        let copy = Game()
        try copy.load(game.save())
        copy.setView(.fly)
        copy.step(ticks: 6)
        XCTAssertEqual(copy.mission?.elapsedTicks, 0)
        XCTAssertTrue(copy.respawn())
        XCTAssertEqual(copy.player?.feet, origin + D3(4, 0, 0))
        copy.setView(.thirdPerson, at: origin)
        copy.step(ticks: 90)
        XCTAssertEqual(copy.mission?.elapsedTicks, 1)
        XCTAssertEqual(copy.mission?.finished, true)
        XCTAssertEqual(copy.entities["lamp"]?.hidden, true)
        XCTAssertTrue(copy.restartMission())
        XCTAssertEqual(copy.player?.feet, origin)
        XCTAssertEqual(copy.entities["lamp"]?.hidden, true)
        XCTAssertNil(copy.entities["stone"]?.hidden)
        XCTAssertFalse(copy.missionStatus!.canInteract)
    }

    func testInvalidSavedProgressCannotReplaceLiveScene() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "stone", position: .zero))
        try game.setMission(title: "Sea", steps: [MissionStep(target: "stone", title: "Pick up", hide: true)])
        let saved = try game.save()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        var mission = try XCTUnwrap(json["mission"] as? [String: Any])
        mission["completedCount"] = 3
        json["mission"] = mission
        XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: json)))
        XCTAssertEqual(try game.save(), saved)
        try game.setMission(title: "", steps: [])
        XCTAssertTrue(game.remove("stone"))
    }

    func testBundlePreservesOnlyLinkedExternalModelData() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("source")
        let output = root.appendingPathComponent("portable")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let positions: [Float] = [0,0,0, 1,0,0, 0,1,0]
        try positions.withUnsafeBytes { try Data($0).write(to: folder.appendingPathComponent("triangle data.bin")) }
        let gltf = #"{"asset":{"version":"2.0"},"buffers":[{"uri":"triangle%20data.bin","byteLength":36}],"bufferViews":[{"buffer":0,"byteLength":36}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],"nodes":[{"mesh":0}],"scenes":[{"nodes":[0]}]}"#
        try Data(gltf.utf8).write(to: folder.appendingPathComponent("flag.gltf"))
        try Data([1]).write(to: folder.appendingPathComponent("unrelated"))
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "model", path: "flag.gltf"), as: "flag", assetRoot: folder)
        try game.upsert(Entity(id: "target", mesh: "flag", position: D3(0, 0, -2)))
        let scene = folder.appendingPathComponent("flag.scene.json")
        try game.save().write(to: scene)
        try Game.bundle(scene: scene, to: output)
        XCTAssertThrowsError(try Game.bundle(scene: scene, to: output))
        try FileManager.default.removeItem(at: folder)
        let loaded = Game()
        try loaded.openScene(at: output.appendingPathComponent("main.scene.json"))
        XCTAssertEqual(loaded.model("flag")?.parts.first?.mesh.indices.count, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("unrelated").path))
    }
}
