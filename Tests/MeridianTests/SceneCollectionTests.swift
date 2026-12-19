import Foundation
import XCTest
import Meridian

final class SceneCollectionTests: XCTestCase {
    private func makeGame() throws -> Game {
        let game = Game(seed: 7, terrain: false)
        game.camera = Camera(position: D3(0, 2, 10), yaw: 0, pitch: -0.1)
        try game.upsert(Entity(id: "hero", mesh: "cube", position: D3(0, 0, 0)))
        try game.upsert(Entity(id: "prop", mesh: "cube", position: D3(3, 0, 0)))
        try game.upsert(Entity(id: "crate", mesh: "sphere", position: D3(-3, 0, 0)))
        return game
    }

    func testEmptyCollectionsOmittedFromJSONAndBitIdenticalScene() throws {
        let game = try makeGame()
        let baseline = try game.save()
        let text = String(decoding: baseline, as: UTF8.self)
        XCTAssertFalse(text.contains("\"collections\""), "Empty collections must be omitted from JSON")
        XCTAssertNil(game.collections)
        XCTAssertFalse(game.isHiddenByCollection("hero", forRender: false))
        XCTAssertFalse(game.isHiddenByCollection("hero", forRender: true))
        XCTAssertFalse(game.isLockedByCollection("hero"))

        let drawsBefore = game.scene(forRender: false).draws.count
        try game.setCollection(SceneCollection(name: "Temp", entities: ["prop"]))
        try game.removeCollection("Temp")
        XCTAssertNil(game.collections)
        XCTAssertEqual(try game.save(), baseline)
        XCTAssertEqual(game.scene(forRender: false).draws.count, drawsBefore)
    }

    func testCRUDRenameAddRemoveDeduplicateAndSort() throws {
        let game = try makeGame()
        try game.setCollection(SceneCollection(name: "Props", entities: ["prop", "crate", "prop"], color: .orange))
        try game.setCollection(SceneCollection(name: "Cast", entities: ["hero"], color: .blue))
        XCTAssertEqual(game.collections?.map(\.name), ["Cast", "Props"])
        XCTAssertEqual(game.collections?[1].entities, ["crate", "prop"])

        try game.addEntities(["hero", "crate"], toCollection: "Props")
        XCTAssertEqual(game.collections?[1].entities, ["crate", "hero", "prop"])

        try game.removeEntities(["hero", "notMember"], fromCollection: "Props")
        XCTAssertEqual(game.collections?[1].entities, ["crate", "prop"])
        XCTAssertNotNil(game.entities["hero"], "Removing from a collection must not delete the entity")

        try game.renameCollection("Props", to: "Assets")
        XCTAssertEqual(game.collections?.map(\.name), ["Assets", "Cast"])
        XCTAssertEqual(game.collections?[0].color, .orange)

        // Removing a collection leaves its entities intact.
        try game.removeCollection("Assets")
        XCTAssertEqual(game.collections?.map(\.name), ["Cast"])
        XCTAssertNotNil(game.entities["crate"])
        XCTAssertNotNil(game.entities["prop"])
    }

    func testVisibilityRuleMultiCollectionAndRenderHidden() throws {
        let game = try makeGame()
        // Hero belongs to both Cast (visible) and Stunts (viewport-hidden).
        // Prop belongs only to Stunts (viewport-hidden, renderHidden nil -> still renders).
        // Crate belongs to Guide (viewport-visible, renderHidden true).
        try game.setCollection(SceneCollection(name: "Cast", entities: ["hero"], hidden: false))
        try game.setCollection(SceneCollection(name: "Stunts", entities: ["hero", "prop"], hidden: true))
        try game.setCollection(SceneCollection(name: "Guide", entities: ["crate"], renderHidden: true))

        XCTAssertFalse(game.isHiddenByCollection("hero", forRender: false), "Visible if at least one containing collection is visible")
        XCTAssertTrue(game.isHiddenByCollection("prop", forRender: false), "Hidden when every containing collection is hidden")
        XCTAssertFalse(game.isHiddenByCollection("prop", forRender: true), "renderHidden nil defaults to false")
        XCTAssertFalse(game.isHiddenByCollection("crate", forRender: false))
        XCTAssertTrue(game.isHiddenByCollection("crate", forRender: true))

        let viewportDraws = game.scene(forRender: false).draws
        let renderDraws = game.scene(forRender: true).draws
        XCTAssertEqual(viewportDraws.count, 2, "hero and crate visible in viewport; prop hidden")
        XCTAssertEqual(renderDraws.count, 2, "hero and prop visible in render; crate renderHidden")

        // Hiding Cast as well hides hero in viewport.
        try game.setCollection(SceneCollection(name: "Cast", entities: ["hero"], hidden: true))
        XCTAssertTrue(game.isHiddenByCollection("hero", forRender: false))
        XCTAssertEqual(game.scene(forRender: false).draws.count, 1)

        // Solo collection temporarily overrides to show only Stunts members.
        let soloDraws = game.scene(forRender: false, soloCollection: "Stunts").draws
        XCTAssertEqual(soloDraws.count, 2, "Solo shows both hero and prop even though Stunts is hidden")

        // Unknown solo collection name does not hide the scene.
        XCTAssertEqual(game.scene(forRender: false, soloCollection: "Missing").draws.count, 1)
    }

    func testLockRuleAnyContainingCollectionLocked() throws {
        let game = try makeGame()
        try game.setCollection(SceneCollection(name: "Cast", entities: ["hero"], locked: false))
        try game.setCollection(SceneCollection(name: "Frozen", entities: ["hero", "prop"], locked: true))
        XCTAssertTrue(game.isLockedByCollection("hero"))
        XCTAssertTrue(game.isLockedByCollection("prop"))
        XCTAssertFalse(game.isLockedByCollection("crate"))

        try game.removeEntities(["hero"], fromCollection: "Frozen")
        XCTAssertFalse(game.isLockedByCollection("hero"))
    }

    func testAutoPruneOnRemoveAndDanglingEntityRefusal() throws {
        let game = try makeGame()
        try game.upsert(Entity(id: "child", mesh: "cube", position: D3(0, 1, 0), parent: "prop"))
        try game.setCollection(SceneCollection(name: "Props", entities: ["prop", "child", "crate"]))
        let before = try game.save()

        // Dangling entity in setCollection and addEntities fails atomically.
        XCTAssertThrowsError(try game.setCollection(SceneCollection(name: "Bad", entities: ["hero", "ghost"])))
        XCTAssertThrowsError(try game.addEntities(["hero", "ghost"], toCollection: "Props"))
        XCTAssertEqual(try game.save(), before)

        // Invalid names and duplicate rename target fail atomically.
        XCTAssertThrowsError(try game.setCollection(SceneCollection(name: "")))
        XCTAssertThrowsError(try game.setCollection(SceneCollection(name: "   ")))
        XCTAssertThrowsError(try game.setCollection(SceneCollection(name: String(repeating: "a", count: 121))))
        try game.setCollection(SceneCollection(name: "Other", entities: []))
        XCTAssertThrowsError(try game.renameCollection("Props", to: "Other"))
        XCTAssertThrowsError(try game.removeCollection("Missing"))
        try game.removeCollection("Other")

        // Removing prop removes its subtree and prunes both IDs from Props.
        XCTAssertTrue(game.remove("prop"))
        XCTAssertEqual(game.collections?.first?.entities, ["crate"])

        // Restoring a snapshot with a dangling entity reference in collections fails without mutating target.
        let savedWithCollection = try game.save()
        let raw = try XCTUnwrap(String(data: savedWithCollection, encoding: .utf8))
        let corrupted = raw.replacingOccurrences(of: "\"entities\":[\"crate\"]", with: "\"entities\":[\"ghost\"]")
        let target = try makeGame()
        let targetBefore = try target.save()
        XCTAssertThrowsError(try target.load(Data(corrupted.utf8)))
        XCTAssertEqual(try target.save(), targetBefore)
    }

    func testCodableRoundTripAndDeterminism() throws {
        let a = try makeGame()
        try a.setCollection(SceneCollection(name: "Zebra", entities: ["prop", "hero"], color: .purple, hidden: true, renderHidden: false, locked: true))
        try a.setCollection(SceneCollection(name: "Alpha", entities: ["crate"], color: SceneCollectionColor.none))

        let b = try makeGame()
        try b.setCollection(SceneCollection(name: "Alpha", entities: ["crate"]))
        try b.setCollection(SceneCollection(name: "Zebra", entities: ["hero", "prop", "hero"], color: .purple, hidden: true, locked: true))

        let bytesA = try a.save()
        let bytesB = try b.save()
        XCTAssertEqual(bytesA, bytesB, "Collection encoding must be deterministic regardless of insertion order")

        let restored = Game(terrain: false)
        try restored.load(bytesA)
        XCTAssertEqual(restored.collections, a.collections)
        XCTAssertEqual(restored.collections?.count, 2)
        XCTAssertEqual(restored.collections?[0].color, nil)
        XCTAssertEqual(restored.collections?[1].color, .purple)
        XCTAssertEqual(restored.collections?[1].isHidden, true)
        XCTAssertEqual(restored.collections?[1].isRenderHidden, false)
        XCTAssertEqual(restored.collections?[1].isLocked, true)
    }

    func testPickWithPredicatePassesThroughExcludedEntity() throws {
        let game = Game(seed: 1, terrain: false)
        game.camera = Camera(position: D3(0, 0, 5), yaw: 0, pitch: 0)
        try game.upsert(Entity(id: "front", mesh: "cube", position: D3(0, 0, 2)))
        try game.upsert(Entity(id: "back", mesh: "cube", position: D3(0, 0, -2)))

        XCTAssertEqual(game.pick(uv: V2(0.5, 0.5), aspect: 1), "front")
        XCTAssertEqual(game.pick(uv: V2(0.5, 0.5), aspect: 1) { $0 != "front" }, "back")
        XCTAssertNil(game.pick(uv: V2(0.5, 0.5), aspect: 1) { _ in false })

        // Hidden collection skipped automatically by pick(where:).
        try game.setCollection(SceneCollection(name: "FrontCol", entities: ["front"], hidden: true))
        XCTAssertEqual(game.pick(uv: V2(0.5, 0.5), aspect: 1) { _ in true }, "back")
        XCTAssertEqual(game.pick(uv: V2(0.5, 0.5), aspect: 1, soloCollection: "FrontCol") { _ in true }, "front")
    }

    func testCollectionVisibilityFiltersAreaLightsAndSmokeVolumes() throws {
        let game = Game(seed: 2, terrain: false)
        var lamp = Entity(id: "key", mesh: "cube", position: D3(0, 2, -2), hidden: true)
        lamp.areaLight = AreaLight(shape: .rectangle, intensity: 10, width: 1, height: 1)
        try game.upsert(lamp)
        var fog = Entity(id: "fog", mesh: "cube", position: D3(0, 1, -2), scale: V3(2, 2, 2))
        fog.smokeVolume = SmokeVolume(resolution: [8, 8, 8], ambientDensity: 1.0)
        try game.upsert(fog)

        try game.setCollection(SceneCollection(name: "FX", entities: ["key", "fog"], hidden: true, renderHidden: false))
        let viewHidden = game.scene(indirect: false, forRender: false)
        XCTAssertTrue(viewHidden.areaLights.isEmpty)
        XCTAssertTrue(viewHidden.volumes.isEmpty)

        let renderVisible = game.scene(indirect: false, forRender: true)
        XCTAssertEqual(renderVisible.areaLights.count, 1)
        XCTAssertEqual(renderVisible.volumes.count, 1)

        try game.setCollection(SceneCollection(name: "FX", entities: ["key", "fog"], hidden: false, renderHidden: true))
        let renderHidden = game.scene(indirect: false, forRender: true)
        XCTAssertTrue(renderHidden.areaLights.isEmpty)
        XCTAssertTrue(renderHidden.volumes.isEmpty)
    }

    func testMaximumCollectionCapacity() throws {
        let game = try makeGame()
        for i in 0..<SceneCollection.maximumCount {
            try game.setCollection(SceneCollection(name: String(format: "C%03d", i)))
        }
        XCTAssertThrowsError(try game.setCollection(SceneCollection(name: "Overflow")))
        // Updating an existing collection at capacity succeeds.
        try game.setCollection(SceneCollection(name: "C000", entities: ["hero"]))
        XCTAssertEqual(game.collections?.first?.entities, ["hero"])
    }
}
