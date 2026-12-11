import Foundation
import XCTest
@testable import Meridian

final class GameTests: XCTestCase {
    func testPrecisionAndFrustumAtTrillionMetres() throws {
        let game = Game(terrain: false)
        let origin = D3(1e12, 1e12, -1e12)
        game.camera = Camera(position: origin, far: 10)
        try game.upsert(Entity(id: "local", position: origin + D3(0.125, 0, -2)))
        try game.upsert(Entity(id: "behind", position: origin + D3(0, 0, 2)))
        try game.upsert(Entity(id: "distant", position: .zero))
        try game.upsert(Entity(id: "side", position: origin + D3(9, 0, -9)))
        let scene = game.scene()
        XCTAssertEqual(scene.visibleDraws(aspect: 1).map(\.offset), [V3(0.125, 0, -2)])
        XCTAssertEqual(scene.visibleDraws(aspect: 2).map(\.offset), [V3(0.125, 0, -2), V3(9, 0, -9)])
        game.step(Input(move: V3(7.5, 0, 0)))
        XCTAssertEqual(game.scene().draws.first?.offset.x, 0)
    }

    func testFixedTicksSurviveSaveAndLoad() throws {
        let game = Game(seed: .max, terrain: false)
        try game.upsert(Entity(id: "probe", position: D3(1, 2, -3), velocity: D3(0, 6, 0), spin: 0.1))
        let input = Input(move: V3(0, 0, 6), look: V2(0.4, 0.25))
        game.advance(input, seconds: 1 / 120)
        let restored = Game()
        try restored.load(game.save())
        XCTAssertFalse(restored.terrainEnabled)
        XCTAssertEqual(restored.seed, UInt64.max)
        restored.advance(input, seconds: 1 / 120)
        restored.step(input, ticks: 59)
        game.advance(input, seconds: 1 / 120)
        game.step(input, ticks: 59)
        XCTAssertEqual(restored.tick, 60)
        XCTAssertEqual(try restored.save(), try game.save())
        XCTAssertEqual(try XCTUnwrap(game.entities["probe"]).position.y, 8, accuracy: 1e-10)
        game.advance(input, seconds: 10)
        XCTAssertEqual(game.tick, 75)
    }

    func testLogicMayRemoveMovingEntityAndSpawnAnother() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "old", position: .zero, spin: 1))
        game.onTick = { state, _ in
            if state.tick == 1 {
                state.remove("old")
                do { try state.upsert(Entity(id: "new", position: .zero, velocity: D3(60, 0, 0))) }
                catch { XCTFail("\(error)") }
            }
        }
        game.step(ticks: 4)
        XCTAssertNil(game.entities["old"])
        XCTAssertEqual(game.entities["new"]?.position.x, 3)
    }

    func testFailedReloadDoesNotReplaceLiveResources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = Game(terrain: false)
        let frame = HDRFrame(width: 1, height: 1, pixels: [V3(1, 0, 0)])
        let texture = root.appendingPathComponent("red.png")
        try frame.png(settings: RenderSettings(width: 2, height: 2)).write(to: texture)
        try source.register(SceneAsset(kind: "texture", path: "red.png"), as: "red", assetRoot: root)
        try source.upsert(Entity(id: "box", position: D3(0, 0, -5), texture: "red"))
        let snapshot = try source.save()
        let live = Game()
        try live.load(snapshot, assetRoot: root)
        live.step(ticks: 8)
        try Data([0]).write(to: texture)
        XCTAssertThrowsError(try live.load(snapshot, assetRoot: root))
        XCTAssertEqual(live.tick, 8)
        let texel = try XCTUnwrap(live.scene().draws.first?.material.albedo).sample(.zero, lod: 1)
        XCTAssertGreaterThan(texel.x, 0.7)
        XCTAssertEqual(texel.y, 0)
        XCTAssertThrowsError(try live.upsert(Entity(id: "box", position: .zero, scale: .zero)))
        XCTAssertEqual(live.entities["box"]?.texture, "red")
    }

    func testCameraRayAndInverseTranspose() {
        let camera = Camera(yaw: .pi / 2)
        XCTAssertEqual(camera.ray(through: V2(0.5,0.5), aspect: 1).x, 1, accuracy: 1e-6)
        XCTAssertGreaterThan(camera.ray(through: V2(0.5,0), aspect: 1).y, 0)
        let draw = Draw(mesh: Mesh.cube(), material: Material(), offset: .zero, scale: V3(2,3,1), yaw: 0.7)
        XCTAssertEqual(dot(draw.transform(V3(1,1,0)), draw.transformNormal(V3(1,-1,0))), 0, accuracy: 1e-6)
    }
}
