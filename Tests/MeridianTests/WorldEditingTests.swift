import Foundation
import XCTest
@testable import Meridian

final class WorldEditingTests: XCTestCase {
    func testAnimatedAttachmentPinsRootsAndReplaysAcrossRenderRates() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models")
        let game = Game(terrain: false)
        for model in ["Atlas", "Courier"] {
            try game.register(SceneAsset(kind: "model", path: model + ".gltf"), as: model, assetRoot: root)
        }
        var robot = Entity(id: "guide", mesh: "Atlas", position: D3(1e12, 0, -6), yaw: 0.35)
        robot.retarget = Retarget(source: "Courier", clip: "Wave")
        try game.upsert(robot)
        game.camera.position.x = 1e12
        let recipe = ShapeRecipe(kind: "hair", radius: 0.09, height: 0.33, thickness: 0.017, segments: 6)
        try game.modelShape(recipe, as: "mane")
        var mane = Entity(id: "plume", mesh: "mane", position: D3(0, 2.29, 0), parent: robot.id)
        mane.joint = "Head"
        try game.upsert(mane)
        let initial = try XCTUnwrap(game.worldEntity(mane.id))
        game.step(ticks: 33)
        let moved = try XCTUnwrap(game.worldEntity(mane.id))
        XCTAssertNotEqual(initial.position, moved.position)
        let rest = try XCTUnwrap(game.mesh(mane.mesh))
        let result = game.hairMesh(moved, rest: rest)
        XCTAssertEqual(rest.vertices.first?.position, result.vertices.first?.position)
        XCTAssertNotEqual(rest.vertices.last?.position, result.vertices.last?.position)
        let replay = Game()
        try replay.load(game.save(), assetRoot: root)
        for _ in 0..<10 {
            game.step()
            _ = game.scene()
        }
        replay.step(ticks: 10)
        XCTAssertEqual(try game.save(), try replay.save())
        let a = try XCTUnwrap(game.scene().allDraws.last), b = try XCTUnwrap(replay.scene().allDraws.last)
        XCTAssertEqual(a.mesh.vertices.last?.position, b.mesh.vertices.last?.position)
        let posed = try XCTUnwrap(game.worldEntity("plume"))
        try game.reparent("plume", to: nil)
        XCTAssertNil(game.entities["plume"]?.joint)
        XCTAssertEqual(game.worldEntity("plume")?.position, posed.position)
        robot.mesh = "cube"
        robot.retarget = nil
        try replay.load(replay.save(), assetRoot: root)
        XCTAssertThrowsError(try replay.upsert(robot))
        XCTAssertEqual(replay.worldEntity(mane.id)?.position, posed.position)
    }

    func testTerrainScreenEditsAreTransactionalAndGroundPlayerAfterRestore() throws {
        let game = Game()
        game.camera = Camera(position: D3(0, 60, 0), pitch: -.pi / 2)
        let center = V2(repeating: 0.5)
        let base = try XCTUnwrap(game.groundHeight(x: 0, z: 0))
        XCTAssertTrue(try game.sculpt(uv: center, aspect: 1, radius: 3, delta: 2.5))
        let data = try game.save()
        let bad = TerrainEdit(center: .zero, radius: .nan, mode: .raise, value: 1)
        XCTAssertThrowsError(try game.replaceTerrainEdits(game.terrainEdits + [bad]))
        XCTAssertEqual(try game.save(), data)
        try game.replaceTerrainEdits([])
        XCTAssertEqual(game.groundHeight(x: 0, z: 0), base)
        try game.load(data)
        game.setView(.firstPerson)
        XCTAssertEqual(try XCTUnwrap(game.player).feet.y, base + 2.5, accuracy: 0.001)
        game.camera.pitch = .pi / 2
        XCTAssertFalse(try game.sculpt(uv: center, aspect: 1, delta: -2.5))
        XCTAssertEqual(game.terrainEdits.count, 1)
    }

    func testOcclusionPreventsDamageAndAudioRetrigger() throws {
        let game = Game(terrain: false)
        let point = V2(repeating: 0.5)
        var wall = Entity(id: "wall", position: D3(0, 0, -6), scale: V3(5, 4, 0.3), solid: true)
        wall.fracture = Fracture(columns: 8, rows: 6)
        try game.upsert(wall)
        try game.upsert(Entity(id: "screen", position: D3(0, 0, -3)))
        let untouched = try game.save()
        XCTAssertTrue(try game.impact(uv: point, aspect: 1).affected.isEmpty)
        XCTAssertEqual(try game.save(), untouched)
        game.remove("screen")
        var mix = GameSound()
        mix.update(game)
        let report = try game.impact(uv: point, aspect: 1, radius: 1.3, energy: 4)
        XCTAssertGreaterThan(report.released, 0)
        mix.update(game)
        XCTAssertTrue(mix.render(frames: 512).contains { abs($0) > 0.1 })
        var continuous = mix
        mix.update(game)
        XCTAssertEqual(mix.render(frames: 512), continuous.render(frames: 512))
        let replay = Game()
        try replay.load(game.save())
        let plume = try XCTUnwrap(game.scene().allDraws.last)
        XCTAssertGreaterThan(plume.material.alphaCutoff, 0)
        XCTAssertEqual(replay.scene().allDraws.last?.mesh.vertices.first?.position, plume.mesh.vertices.first?.position)
        replay.step(ticks: FractureEvent.lifetime)
        // Flying blocks can strike other courses and emit their own dust. The
        // original plume must expire on time, independently of those impacts.
        XCTAssertTrue(replay.fractureEvents.allSatisfy { $0.tick > 0 })
        let active = replay.scene().allDraws.filter { $0.material.alphaCutoff > 0 }
        XCTAssertEqual(active.count, replay.fractureEvents.count)
        // Blocks still tumbling may strike again. Every plume lasts its
        // lifetime and no longer, so the dust clears once they have settled.
        var waited = 0
        repeat {
            replay.step(ticks: FractureEvent.lifetime)
            waited += 1
        } while !replay.fractureEvents.isEmpty && waited < 8
        XCTAssertFalse(replay.scene().allDraws.contains { $0.material.alphaCutoff > 0 })
        XCTAssertTrue(replay.entities["wall"]?.fracture?.isDamaged == true)
        XCTAssertTrue(replay.remove("wall"))
        XCTAssertFalse(replay.hasFractures)
    }
}
