import Foundation
import XCTest
import Meridian

final class NestedCollectionTests: XCTestCase {
    private func makeGame() throws -> Game {
        let game = Game(seed: 11, terrain: false)
        game.camera = Camera(position: D3(0, 2, 10), yaw: 0, pitch: -0.1)
        for (id, pos) in [
            ("rootBox", D3(-4, 0, 0)),
            ("childBox", D3(-1.5, 0, 0)),
            ("grandBox", D3(1.5, 0, 0)),
            ("sharedBox", D3(4, 0, 0)),
            ("freeBox", D3(0, 2, 0)),
        ] {
            try game.upsert(Entity(id: id, mesh: "cube", position: pos))
        }
        return game
    }

    func testNilParentOmittedFromJSONAndBitIdentical() throws {
        let game = try makeGame()
        try game.setCollection(SceneCollection(name: "Root", entities: ["rootBox"], color: .blue))
        let baseline = try game.save()
        let text = String(decoding: baseline, as: UTF8.self)
        XCTAssertFalse(text.contains("\"parent\""), "nil parent must be omitted from JSON")

        try game.setCollection(SceneCollection(name: "Child", entities: ["childBox"], parent: "Root"))
        try game.removeCollection("Child")
        XCTAssertEqual(try game.save(), baseline)
    }

    func testParentValidationSelfCycleMissingAndDepthCap() throws {
        let game = try makeGame()
        try game.setCollection(SceneCollection(name: "a", entities: ["rootBox"]))
        try game.setCollection(SceneCollection(name: "b", entities: ["childBox"], parent: "a"))
        try game.setCollection(SceneCollection(name: "c", entities: ["grandBox"], parent: "b"))
        let snapshot = try game.save()

        // Missing parent.
        XCTAssertThrowsError(try game.setCollection(SceneCollection(name: "orphan", parent: "nope"))) { error in
            XCTAssertTrue("\(error)".contains("missing parent"))
        }
        // Self-parenting.
        XCTAssertThrowsError(try game.setCollection(SceneCollection(name: "a", parent: "a"))) { error in
            XCTAssertTrue("\(error)".contains("own parent"))
        }
        // Blank / untrimmed parent.
        XCTAssertThrowsError(try game.setCollection(SceneCollection(name: "a", parent: "   ")))
        // 3-cycle deterministic message regardless of starting node.
        XCTAssertThrowsError(try game.setCollection(SceneCollection(name: "a", entities: ["rootBox"], parent: "c"))) { error in
            XCTAssertTrue("\(error)".contains("a -> c -> b -> a") || "\(error)".contains("a -> b -> c -> a"), "\(error)")
        }
        // 2-cycle deterministic message.
        try game.setCollection(SceneCollection(name: "x"))
        try game.setCollection(SceneCollection(name: "y", parent: "x"))
        let beforeTwoCycle = try game.save()
        var msg1 = ""
        XCTAssertThrowsError(try game.setCollection(SceneCollection(name: "x", parent: "y"))) { msg1 = "\($0)" }
        XCTAssertTrue(msg1.contains("x -> y -> x"), "Expected deterministic cycle message, got: \(msg1)")
        XCTAssertEqual(try game.save(), beforeTwoCycle)

        // Restore cleanup and test depth cap.
        try game.removeCollection("y")
        try game.removeCollection("x")
        XCTAssertEqual(try game.save(), snapshot, "Failed calls must leave scene untouched")

        let deep = Game(seed: 1, terrain: false)
        XCTAssertEqual(SceneCollection.maximumDepth, 16)
        try deep.setCollection(SceneCollection(name: "L00"))
        for i in 1...SceneCollection.maximumDepth {
            try deep.setCollection(SceneCollection(
                name: String(format: "L%02d", i),
                parent: String(format: "L%02d", i - 1)
            ))
        }
        XCTAssertEqual(SceneCollection.depth(of: "L00", in: deep.collections ?? []), 0)
        XCTAssertEqual(SceneCollection.depth(of: "L16", in: deep.collections ?? []), 16)

        let atCap = try deep.save()
        XCTAssertThrowsError(try deep.setCollection(SceneCollection(name: "L17", parent: "L16"))) { error in
            XCTAssertTrue("\(error)".contains("maximum nesting depth"))
        }
        XCTAssertEqual(try deep.save(), atCap)

        // Reparenting a subtree so its leaf would exceed depth 16 is also refused atomically.
        try deep.setCollection(SceneCollection(name: "SubRoot"))
        try deep.setCollection(SceneCollection(name: "SubLeaf", parent: "SubRoot"))
        XCTAssertThrowsError(try deep.setCollection(SceneCollection(name: "SubRoot", parent: "L16")))
        XCTAssertNil(deep.collections?.first(where: { $0.name == "SubRoot" })?.parent)

        // Snapshot load validation rejects cycles without mutating target.
        let bytes = try game.save()
        let raw = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        let corrupted = raw.replacingOccurrences(of: "\"name\":\"a\"", with: "\"name\":\"a\",\"parent\":\"c\"")
        let target = try makeGame()
        let targetBefore = try target.save()
        XCTAssertThrowsError(try target.load(Data(corrupted.utf8)))
        XCTAssertEqual(try target.save(), targetBefore)
    }

    func testRecursiveVisibilityRenderHiddenSoloAndLocking() throws {
        let game = try makeGame()
        try game.setCollection(SceneCollection(name: "World", entities: ["rootBox"]))
        try game.setCollection(SceneCollection(name: "Props", entities: ["childBox", "sharedBox"], parent: "World"))
        try game.setCollection(SceneCollection(name: "Small", entities: ["grandBox"], parent: "Props"))
        try game.setCollection(SceneCollection(name: "AlwaysVisible", entities: ["sharedBox"]))

        // Hide World in viewport -> hides rootBox, childBox, grandBox; sharedBox stays visible via AlwaysVisible; freeBox stays visible.
        try game.setCollection(SceneCollection(name: "World", entities: ["rootBox"], hidden: true))
        XCTAssertTrue(game.isHiddenByCollection("rootBox", forRender: false))
        XCTAssertTrue(game.isHiddenByCollection("childBox", forRender: false))
        XCTAssertTrue(game.isHiddenByCollection("grandBox", forRender: false))
        XCTAssertFalse(game.isHiddenByCollection("sharedBox", forRender: false))
        XCTAssertFalse(game.isHiddenByCollection("freeBox", forRender: false))
        XCTAssertFalse(game.isHiddenByCollection("grandBox", forRender: true), "renderHidden defaults to false")
        XCTAssertEqual(game.scene(forRender: false).draws.count, 2) // sharedBox + freeBox
        XCTAssertEqual(game.scene(forRender: true).draws.count, 5)

        // Render-hide Props -> hides childBox and grandBox in renders; rootBox stays visible in renders.
        try game.setCollection(SceneCollection(name: "Props", entities: ["childBox", "sharedBox"], renderHidden: true, parent: "World"))
        XCTAssertFalse(game.isHiddenByCollection("rootBox", forRender: true))
        XCTAssertTrue(game.isHiddenByCollection("childBox", forRender: true))
        XCTAssertTrue(game.isHiddenByCollection("grandBox", forRender: true))
        XCTAssertFalse(game.isHiddenByCollection("sharedBox", forRender: true))

        // Solo parent includes all descendants even while hidden.
        XCTAssertEqual(game.scene(forRender: false, soloCollection: "World").draws.count, 4)
        XCTAssertEqual(game.scene(forRender: false, soloCollection: "Props").draws.count, 3)

        // Solo child reveals only the child (and its descendants) even while parent is hidden.
        XCTAssertEqual(game.scene(forRender: false, soloCollection: "Small").draws.count, 1)

        // Locking parent recursively locks all descendants.
        try game.setCollection(SceneCollection(name: "World", entities: ["rootBox"], locked: true))
        XCTAssertTrue(game.isLockedByCollection("rootBox"))
        XCTAssertTrue(game.isLockedByCollection("childBox"))
        XCTAssertTrue(game.isLockedByCollection("grandBox"))
        XCTAssertTrue(game.isLockedByCollection("sharedBox"))
        XCTAssertFalse(game.isLockedByCollection("freeBox"))
    }

    func testEffectiveEntitiesAndLightLinkingResolution() throws {
        let game = try makeGame()
        try game.setCollection(SceneCollection(name: "Set", entities: ["rootBox"]))
        try game.setCollection(SceneCollection(name: "Furniture", entities: ["childBox", "rootBox"], parent: "Set"))
        try game.setCollection(SceneCollection(name: "Decor", entities: ["grandBox"], parent: "Furniture"))
        try game.setCollection(SceneCollection(name: "Outside", entities: ["freeBox"]))

        let cols = try XCTUnwrap(game.collections)
        XCTAssertEqual(SceneCollection.effectiveEntities(of: "Set", in: cols), ["childBox", "grandBox", "rootBox"])
        XCTAssertEqual(SceneCollection.effectiveEntities(of: "Furniture", in: cols), ["childBox", "grandBox", "rootBox"])
        XCTAssertEqual(SceneCollection.effectiveEntities(of: "Decor", in: cols), ["grandBox"])
        XCTAssertEqual(SceneCollection.effectiveEntities(of: "Missing", in: cols), [])

        var light = PointLight(position: D3(0, 5, 0), color: V3(1, 1, 1), intensity: 20, radius: 30)
        light.includeCollections = ["Set"]
        var scene = game.scene(forRender: true)
        var draws = scene.allDraws
        let resolved = LightLinking.resolve(draws: &draws, lights: [light], areaLights: [], collections: cols)
        let bit = resolved.pointBits[0]
        XCTAssertNotEqual(bit, 0)

        func mask(for id: String) -> UInt32? {
            let obj = ObjectMatte.id(id)
            return draws.first(where: { $0.object == obj })?.lightMask
        }
        XCTAssertEqual((mask(for: "rootBox") ?? 0) & bit, bit)
        XCTAssertEqual((mask(for: "childBox") ?? 0) & bit, bit)
        XCTAssertEqual((mask(for: "grandBox") ?? 0) & bit, bit)
        XCTAssertEqual((mask(for: "freeBox") ?? 0) & bit, 0)
        _ = scene
    }

    func testRenameUpdatesChildrenAndRemoveReparentsToGrandparent() throws {
        let game = try makeGame()
        try game.setCollection(SceneCollection(name: "Root", entities: ["rootBox"]))
        try game.setCollection(SceneCollection(name: "Mid", entities: ["childBox"], parent: "Root"))
        try game.setCollection(SceneCollection(name: "Leaf", entities: ["grandBox"], parent: "Mid"))

        // Rename Mid -> Middle updates Leaf.parent.
        try game.renameCollection("Mid", to: "Middle")
        XCTAssertEqual(game.collections?.first(where: { $0.name == "Leaf" })?.parent, "Middle")
        XCTAssertEqual(game.collections?.first(where: { $0.name == "Middle" })?.parent, "Root")

        // Remove Middle reparents Leaf to Root and preserves childBox.
        try game.removeCollection("Middle")
        XCTAssertEqual(game.collections?.first(where: { $0.name == "Leaf" })?.parent, "Root")
        XCTAssertNotNil(game.entities["childBox"])
        XCTAssertNotNil(game.entities["grandBox"])

        // Remove Root reparents Leaf to nil.
        try game.removeCollection("Root")
        XCTAssertNil(game.collections?.first(where: { $0.name == "Leaf" })?.parent)
        XCTAssertNotNil(game.entities["rootBox"])

        // Codable round-trip preserves parent field.
        try game.setCollection(SceneCollection(name: "Top"))
        try game.setCollection(SceneCollection(name: "Sub", parent: "Top"))
        let saved = try game.save()
        let restored = Game(terrain: false)
        try restored.load(saved)
        XCTAssertEqual(restored.collections?.first(where: { $0.name == "Sub" })?.parent, "Top")
    }
}
