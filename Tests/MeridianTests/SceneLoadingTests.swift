import XCTest
@testable import Meridian

final class SceneLoadingTests: XCTestCase {
    @MainActor func testBackgroundPreparationResolvesProjectAndDoesNotMutateActiveScene() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Worlds", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("map.ppm")
        try Data("P3\n1 1\n255\n255 42 15\n".utf8).write(to: file)
        let active = Game(terrain: false)
        try active.register(SceneAsset(kind: "texture", path: "Worlds/map.ppm"), as: "map", assetRoot: root)
        try active.upsert(Entity(id: "cube", position: D3(0, 0, -4), spin: 1, texture: "map", solid: true))
        let scene = folder.appendingPathComponent("main.scene.json")
        try active.save().write(to: scene)
        let loading = Task { @MainActor in
            let ready = try await Game.prepareScene(at: scene)
            XCTAssertEqual(ready.assetRoot.standardizedFileURL.path, root.standardizedFileURL.path)
            XCTAssertEqual(ready.game.tick, 0)
            XCTAssertNotNil(ready.game.spatialIndex)
            XCTAssertEqual(ready.game.scene().allDraws.first?.material.albedo?.levels[0].pixels[0].x, 1)
            ready.game.step(ticks: 80)
        }
        active.step(ticks: 5)
        try await loading.value
        XCTAssertEqual(active.tick, 5)
        let saved = try active.save()
        try FileManager.default.removeItem(at: file)
        do {
            _ = try await Game.prepareScene(at: scene)
            XCTFail("Missing scene dependency should prevent activation")
        } catch {}
        XCTAssertEqual(try active.save(), saved)
    }

    @MainActor func testCancelledLoadDoesNotPublishAndForkSharesImmutableShapes() async throws {
        let source = Game(terrain: false)
        try source.modelShape(ShapeRecipe(kind: "hair", thickness: 0.015, segments: 8), as: "tuft")
        try source.upsert(Entity(id: "tuft", mesh: "tuft", position: D3(0, 0, -4)))
        source.environment.weather = Weather(wind: V3(2, 0, 0))
        source.step(ticks: 6)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".scene.json")
        defer { try? FileManager.default.removeItem(at: url) }
        let before = try source.save()
        try before.write(to: url)
        let load = Task { @MainActor in
            _ = try await Game.prepareScene(at: url)
        }
        load.cancel()
        do { try await load.value; XCTFail("A cancelled load completed") }
        catch is CancellationError {}
        let copy = try source.fork()
        XCTAssertTrue(source.mesh("tuft") === copy.mesh("tuft"))
        copy.step(ticks: 30)
        XCTAssertEqual(try source.save(), before)
        XCTAssertNotEqual(try copy.save(), before)
    }
}
