#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

/// A blank scene with three dropped crates and a 90-tick sequence, small
/// enough to bake in a moment.
@MainActor enum CacheScene {
    static let duration = 90

    static func editor(_ test: XCTestCase) throws -> Editor {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        editor.mode = .fly
        editor.toggleDirector()
        editor.newSequence("Drop")
        editor.updateSequence { $0.duration = duration }
        editor.edit { game in
            try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
            for i in 0..<3 {
                try game.upsert(Entity(id: "crate\(i)", position: D3(Double(i) * 0.3, 1 + Double(i) * 1.1, 0),
                                       velocity: D3(0.4, 0, 0), body: Body(mass: 1)))
            }
        }
        let root = editor.root
        test.addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return editor
    }

    static func nudge(_ editor: Editor) {
        editor.edit { game in
            guard var crate = game.entities["crate1"] else { return }
            crate.position.x += 0.25
            try game.upsert(crate)
        }
    }

    static func refreshed(_ editor: Editor) async -> CacheLaneState? {
        editor.caches.forget(editor.sequenceName)
        await editor.caches.refresh(editor)
        return editor.caches.lane(editor.sequenceName)
    }
}

final class CacheLaneTests: XCTestCase {
    @MainActor func testLaneShowsMissingPartialReadyStaleAndDamaged() async throws {
        let editor = try CacheScene.editor(self)
        let url = try XCTUnwrap(editor.sequenceCacheURL)
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Caches")
        XCTAssertTrue(url.path.hasPrefix(editor.root.path), "caches live in the project, not the working directory")
        let needed = CacheScene.duration + 1

        var lane = await CacheScene.refreshed(editor)
        XCTAssertEqual(lane, CacheLaneState(kind: .missing, needed: needed))

        try SimulationCache.bake(editor.game, source: SimulationCacheSource(sequence: "Drop"), frames: 20, to: url)
        lane = await CacheScene.refreshed(editor)
        XCTAssertEqual(lane?.kind, .partial)
        XCTAssertEqual(lane?.frames, 20)
        XCTAssertEqual(lane?.fraction ?? 0, 20 / Double(needed), accuracy: 1e-9)

        try SimulationCache.bake(editor.game, source: SimulationCacheSource(sequence: "Drop"), frames: needed, to: url)
        lane = await CacheScene.refreshed(editor)
        XCTAssertEqual(lane, CacheLaneState(kind: .ready, frames: needed, needed: needed))

        CacheScene.nudge(editor)
        lane = await CacheScene.refreshed(editor)
        XCTAssertEqual(lane?.kind, .stale)
        guard case .stale(let reasons) = SimulationCache.status(of: url, scene: editor.game, source: SimulationCacheSource(sequence: "Drop")) else {
            return XCTFail("the core should call the cache stale")
        }
        XCTAssertEqual(lane?.reasons, reasons, "the bar shows the core's reasons verbatim")
        XCTAssertEqual(reasons, ["entity crate1 changed"])
        XCTAssertTrue(lane?.detail.contains("entity crate1 changed") == true)

        try Data("not a cache".utf8).write(to: url)
        lane = await CacheScene.refreshed(editor)
        XCTAssertEqual(lane?.kind, .damaged)
        XCTAssertEqual(lane?.reasons.count, 1)
    }

    @MainActor func testRefreshSkipsUnchangedScenesAndPreviews() async throws {
        let editor = try CacheScene.editor(self)
        await editor.caches.refresh(editor)
        XCTAssertEqual(editor.caches.lane("Drop")?.kind, .missing)
        let url = try XCTUnwrap(editor.sequenceCacheURL)
        try SimulationCache.bake(editor.game, source: SimulationCacheSource(sequence: "Drop"), frames: 5, to: url)
        // The file changed, so the same token is checked again.
        await editor.caches.refresh(editor)
        XCTAssertEqual(editor.caches.lane("Drop")?.kind, .partial)
        editor.previewSequence(at: 0, paused: true)
        try FileManager.default.removeItem(at: url)
        await editor.caches.refresh(editor)
        XCTAssertEqual(editor.caches.lane("Drop")?.kind, .partial, "a preview's copy is never checked against the cache")
        editor.togglePlay()
    }

    @MainActor func testCancelledBakeResumesToTheSameFramesAsOneBake() async throws {
        let editor = try CacheScene.editor(self)
        let url = try XCTUnwrap(editor.sequenceCacheURL)
        let reference = editor.root.appendingPathComponent("reference.mcache")
        try SimulationCache.bake(try editor.game.fork(), source: SimulationCacheSource(sequence: "Drop"),
                                 frames: CacheScene.duration + 1, to: reference)

        editor.caches.start(.bake, editor: editor)
        XCTAssertEqual(editor.caches.lane("Drop")?.kind, .baking)
        editor.caches.cancelBake()
        await editor.caches.bakeTask?.value
        XCTAssertNil(editor.caches.bake)
        let partial = try XCTUnwrap(editor.caches.lane("Drop"))
        XCTAssertEqual(partial.kind, .partial, "a cancelled bake leaves a readable, resumable file")
        XCTAssertLessThan(partial.frames, CacheScene.duration + 1)

        editor.caches.start(.resume, editor: editor)
        await editor.caches.bakeTask?.value
        XCTAssertEqual(editor.caches.lane("Drop")?.kind, .ready)
        XCTAssertEqual(SimulationCache.info(of: url)?.sessions, 2)
        XCTAssertEqual(try Self.frameBytes(url), try Self.frameBytes(reference),
                       "resumed frames are byte-identical to an uninterrupted bake")
        XCTAssertEqual(SimulationCache.manifest(of: url), SimulationCache.manifest(of: reference))
        XCTAssertEqual(SimulationCache.info(of: url)?.frames, SimulationCache.info(of: reference)?.frames)
    }

    @MainActor func testEditDuringABakeLeavesTheCacheStale() async throws {
        let editor = try CacheScene.editor(self)
        editor.caches.start(.bake, editor: editor)
        CacheScene.nudge(editor)
        XCTAssertEqual(editor.caches.lane("Drop")?.kind, .baking, "the editor stays usable while baking")
        await editor.caches.bakeTask?.value
        let lane = try XCTUnwrap(editor.caches.lane("Drop"))
        XCTAssertEqual(lane.kind, .stale)
        XCTAssertEqual(lane.reasons, ["entity crate1 changed"])
    }

    @MainActor func testRebakeAndDelete() async throws {
        let editor = try CacheScene.editor(self)
        let url = try XCTUnwrap(editor.sequenceCacheURL)
        editor.caches.start(.bake, editor: editor)
        await editor.caches.bakeTask?.value
        CacheScene.nudge(editor)
        editor.caches.start(.rebake, editor: editor)
        await editor.caches.bakeTask?.value
        XCTAssertEqual(editor.caches.lane("Drop")?.kind, .ready)
        XCTAssertEqual(SimulationCache.info(of: url)?.sessions, 1)
        editor.caches.delete(editor: editor)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let lane = await CacheScene.refreshed(editor)
        XCTAssertEqual(lane?.kind, .missing)
    }

    @MainActor func testBakeThroughAShotStopsAtItsEnd() async throws {
        let editor = try CacheScene.editor(self)
        editor.updateSequence { $0.shots = [Shot(name: "A", start: 0, end: 30), Shot(name: "B", start: 30, end: 90)] }
        editor.caches.start(.bake, editor: editor, shot: "A")
        await editor.caches.bakeTask?.value
        XCTAssertEqual(editor.caches.lane("Drop"), CacheLaneState(kind: .partial, frames: 31, needed: CacheScene.duration + 1))
    }

    @MainActor func testOfflineQualityAndPrecisionNeverReachTheScene() async throws {
        let editor = try CacheScene.editor(self)
        let saved = try editor.game.save(), dirty = editor.dirty, undo = editor.history.undo.count
        editor.caches.quality = SimulationQuality(rate: 4, velocityIterations: 32)
        editor.caches.floatBits = 12
        editor.caches.start(.bake, editor: editor)
        await editor.caches.bakeTask?.value
        let manifest = try XCTUnwrap(SimulationCache.manifest(of: try XCTUnwrap(editor.sequenceCacheURL)))
        XCTAssertEqual(manifest.quality, SimulationQuality(rate: 4, velocityIterations: 32))
        XCTAssertEqual(manifest.floatBits, 12)
        XCTAssertEqual(try editor.game.save(), saved)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("velocityIterations\":32"))
        XCTAssertEqual(editor.dirty, dirty)
        XCTAssertEqual(editor.history.undo.count, undo)
        XCTAssertEqual(editor.caches.lane("Drop")?.kind, .ready, "a cache at another quality still serves the scene")
    }

    /// The frame chunks: after the header and manifest, whose JSON key order
    /// varies, and before the index, which records bake times and sessions.
    static func frameBytes(_ url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        let manifest = data.subdata(in: 12..<16).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        let index = data.suffix(8).withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
        return data.subdata(in: (24 + Int(manifest))..<Int(index))
    }
}
#endif
