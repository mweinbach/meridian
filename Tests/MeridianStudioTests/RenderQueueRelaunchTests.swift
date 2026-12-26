#if os(macOS)
import Foundation
import XCTest
import Meridian
@testable import MeridianStudio

final class RenderQueueRelaunchTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func shot(_ name: String) -> RenderJobItem {
        var item = RenderJobItem(output: name + ".####.png")
        item.width = 32
        item.height = 16
        item.ticks = 4
        item.renderer = .software
        return item
    }

    /// Capture the durable index before the first worker has a chance to
    /// run, then stop the original worker before the second queue writes.
    @MainActor func testRelaunchWaitsForRetryAndRendersTheQueuedScene() async throws {
        let out = try folder(), directory = out.appendingPathComponent("store", isDirectory: true)
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Original", position: D3(0, 0, -4)))
        let queue = RenderQueue(directory: directory)
        let first = try queue.enqueue(shot("first"), from: game, base: out)
        let second = try queue.enqueue(shot("second"), from: game, base: out)
        XCTAssertEqual(first.status, .running)
        XCTAssertEqual(second.status, .queued)
        try game.upsert(Entity(id: "Later", position: D3(3, 0, 0)))
        let relaunched = RenderQueue(directory: directory)
        XCTAssertNil(relaunched.storageWarning)
        XCTAssertFalse(relaunched.running)
        XCTAssertEqual(relaunched.entries.map(\.id), [first.id, second.id])
        XCTAssertEqual(relaunched.entries.map(\.status), [.interrupted, .interrupted])
        queue.cancel(second)
        queue.cancel(first)
        await queue.idle()
        let restored = try XCTUnwrap(relaunched.entries.first)
        XCTAssertEqual(restored.plan, first.plan)
        XCTAssertEqual(restored.outputURL, first.outputURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: restored.outputURL.path))
        // Simulate the first committed frame of an interrupted process.
        let original = Game(terrain: false)
        try original.upsert(Entity(id: "Original", position: D3(0, 0, -4)))
        let plan = first.plan
        _ = try RenderSequence.render(plan, base: out, live: original, renderer: FrameRenderer.portable(plan))
        try FileManager.default.removeItem(atPath: out.appendingPathComponent("first.0002.png").path)
        relaunched.resume(restored)
        await relaunched.idle()
        XCTAssertEqual(restored.status, .done)
        XCTAssertEqual(restored.written, 1)
        XCTAssertEqual(restored.skipped, 1, "a later document edit must not invalidate the queued shot")
        XCTAssertEqual(relaunched.entries.last?.status, .interrupted, "retry is per job")
        let again = RenderQueue(directory: directory)
        XCTAssertEqual(again.entries.map(\.status), [.done, .interrupted])
        again.remove(try XCTUnwrap(again.entries.last))
        XCTAssertEqual(RenderQueue(directory: directory).entries.map(\.id), [first.id])
        again.clearFinished()
        XCTAssertTrue(RenderQueue(directory: directory).entries.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["queue.json"])
    }

    @MainActor func testCancelledFailedAndCompletedRowsSurviveAndMissingSnapshotFailsClosed() async throws {
        let root = try folder(), directory = root.appendingPathComponent("queue")
        let game = Game(terrain: false)
        let queue = RenderQueue(directory: directory)
        let done = try queue.enqueue(shot("ok"), from: game, base: root)
        let cancelled = try queue.enqueue(shot("stop"), from: game, base: root)
        queue.cancel(cancelled)
        await queue.idle()
        XCTAssertEqual(done.status, .done)
        let next = RenderQueue(directory: directory)
        XCTAssertEqual(next.entries.map(\.status), [.done, .cancelled])
        let retry = try XCTUnwrap(next.entries.last)
        let scene = directory.appendingPathComponent(retry.id.uuidString).appendingPathComponent("scene.json")
        try FileManager.default.removeItem(at: scene)
        next.resume(retry)
        await next.idle()
        guard case .failed = retry.status else { return XCTFail("missing scene must be reported") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: retry.outputURL.path))
        let restored = RenderQueue(directory: directory)
        XCTAssertEqual(restored.entries.last?.status, retry.status)
        XCTAssertFalse(restored.running)
    }

    @MainActor func testRestoredAssetsMustMatchAndStagingSurvivesCleanup() async throws {
        let root = try folder()
        for temporary in [false, true] {
            let out = root.appendingPathComponent(String(temporary), isDirectory: true)
            let source = out.appendingPathComponent("project", isDirectory: true)
            let directory = out.appendingPathComponent("store", isDirectory: true)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            let path = source.appendingPathComponent("map.png")
            let original = HDRFrame.png(width: 2, height: 2, rgb: [UInt8](repeating: 17, count: 12))
            try original.write(to: path)
            let game = Game(terrain: false)
            try game.register(SceneAsset(kind: "texture", path: "map.png"), as: "map", assetRoot: source)
            try game.upsert(Entity(id: "Cube", position: D3(0, 0, -3), texture: "map"))
            let queue = RenderQueue(directory: directory)
            let old = try queue.enqueue(shot("asset"), from: game, base: out, assetRoot: source, copyAssets: temporary)
            queue.cancel(old)
            await queue.idle()
            if temporary { try FileManager.default.removeItem(at: source) }
            else { try HDRFrame.png(width: 2, height: 2, rgb: [UInt8](repeating: 53, count: 12)).write(to: path) }
            let restored = RenderQueue(directory: directory)
            let row = try XCTUnwrap(restored.entries.first)
            restored.resume(row)
            await restored.idle()
            if !temporary {
                guard case .failed = row.status else { return XCTFail("must not render substituted project files") }
                XCTAssertFalse(FileManager.default.fileExists(atPath: row.outputURL.path))
                try original.write(to: path)
                restored.resume(row)
                await restored.idle()
            }
            XCTAssertEqual(row.status, .done)
            XCTAssertEqual(row.written, 2)
        }
    }

    @MainActor func testInvalidQueueIndexRemainsIntact() throws {
        let root = try folder(), path = root.appendingPathComponent("queue.json")
        let garbage = Data("unreadable queue".utf8)
        try garbage.write(to: path)
        let queue = RenderQueue(directory: root)
        XCTAssertNotNil(queue.storageWarning)
        XCTAssertTrue(queue.entries.isEmpty)
        queue.clearFinished()
        XCTAssertEqual(try Data(contentsOf: path), garbage)
    }
}
#endif
