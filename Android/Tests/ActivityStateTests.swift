import Foundation
import XCTest
import Meridian
@testable import MeridianAndroid

final class ActivityStateTests: XCTestCase {
    private func storage() throws -> ActivityState {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return ActivityState(directory: directory)
    }

    func testSmallAndLegacyInlineSnapshotsDoNotNeedAFile() throws {
        let store = try storage()
        let snapshot = try Game(terrain: false).save()
        XCTAssertEqual(try store.save(snapshot), snapshot)
        XCTAssertEqual(try store.restore(snapshot), snapshot)
        let legacy = snapshot + Data(repeating: 32, count: 65_536)
        XCTAssertEqual(try store.restore(legacy), legacy)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).isEmpty)
    }

    func testLargeSceneRestoresAfterAssetExtractionEndsAndCanRestart() throws {
        let store = try storage()
        let texture = store.directory.appendingPathComponent("flag.ppm")
        try Data("P3\n1 1\n255\n255 0 0\n".utf8).write(to: texture)
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "texture", path: "flag.ppm"), as: "Flag", assetRoot: store.directory)
        for i in 0..<512 {
            try game.upsert(Entity(id: "pole-\(i)", position: D3(Double(i), 0, -2)))
        }
        let start = try game.save()
        game.step(ticks: 30)
        let progress = try game.save()
        XCTAssertGreaterThan(progress.count, 65_536)
        let token = try store.save(progress)
        XCTAssertLessThan(token.count, 128)

        let next = Game(terrain: false)
        try next.load(start, assetRoot: store.directory)
        try next.markLevelStart()
        try FileManager.default.removeItem(at: texture)
        let reopened = ActivityState(directory: store.directory)
        try next.load(reopened.restore(token), asProgress: true)
        XCTAssertEqual(try next.save(), progress)
        XCTAssertNotNil(next.texture("Flag"))
        XCTAssertTrue(next.playAgain())
        XCTAssertEqual(try next.save(), start)
    }

    func testOnePrivateSlotRejectsStaleAndMissingReferences() throws {
        let store = try storage()
        let first = try store.save(Data(repeating: 1, count: 1_100_000))
        let latest = Data(repeating: 2, count: 90_000)
        let second = try store.save(latest)
        XCTAssertThrowsError(try store.restore(first))
        XCTAssertEqual(try store.restore(second), latest)
        let files = try FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        try FileManager.default.removeItem(at: XCTUnwrap(files.first))
        XCTAssertThrowsError(try store.restore(second))
    }
}
