#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class CacheScrubTests: XCTestCase {
    /// The preview's state after stepping the sequence `t` ticks from its start.
    @MainActor private func stepped(_ start: Game, _ t: Int) throws -> Game {
        let expected = try start.fork()
        expected.pauseCutscene(false)
        expected.step(ticks: t)
        expected.pauseCutscene()
        return expected
    }

    @MainActor private func waitForPlayer(_ editor: Editor) async throws {
        XCTAssertFalse(editor.advanceCached(seconds: 0), "the first call opens the player and steps live")
        for _ in 0..<500 where editor.caches.playback == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(editor.caches.playback)
    }

    @MainActor func testScrubbingAndPlayingFromACacheMatchStepping() async throws {
        let editor = try CacheScene.editor(self)
        editor.caches.start(.bake, editor: editor)
        await editor.caches.bakeTask?.value
        XCTAssertEqual(editor.caches.lane("Drop")?.kind, .ready)
        let baseline = try editor.game.save(), dirty = editor.dirty
        let undo = editor.history.undo.count, redo = editor.history.redo.count

        editor.previewSequence(at: 0, paused: true)
        let start = try editor.game.fork()
        for t in [60, 7, 89, 30] {
            editor.previewSequence(at: t, paused: true)
            await editor.sequenceSeek?.value
            XCTAssertTrue(editor.caches.presenting, "tick \(t) comes from the cache")
            XCTAssertEqual(editor.game.playback?.tick, t)
            XCTAssertEqual(try editor.game.save(), try stepped(start, t).save(), "tick \(t)")
        }

        editor.playOrPauseSequence()
        XCTAssertEqual(editor.game.playback?.paused, false)
        try await waitForPlayer(editor)
        XCTAssertTrue(editor.advanceCached(seconds: 3.0 / 60 + 0.001))
        XCTAssertTrue(editor.caches.presenting)
        XCTAssertEqual(editor.game.playback?.tick, 33)
        let expected = try stepped(start, 33)
        expected.pauseCutscene(false)
        XCTAssertEqual(try editor.game.save(), try expected.save(), "play restores the next cached ticks in place")

        editor.togglePlay()
        XCTAssertFalse(editor.playing)
        XCTAssertEqual(try editor.game.save(), baseline, "presenting cached frames never changes the scene")
        XCTAssertEqual(editor.dirty, dirty)
        XCTAssertEqual(editor.history.undo.count, undo)
        XCTAssertEqual(editor.history.redo.count, redo)
    }

    @MainActor func testPlayStepsLivePastAPartialCache() async throws {
        let editor = try CacheScene.editor(self)
        let url = try XCTUnwrap(editor.sequenceCacheURL)
        try SimulationCache.bake(editor.game, source: SimulationCacheSource(sequence: "Drop"), frames: 40, to: url)
        editor.previewSequence(at: 0, paused: true)
        let start = try editor.game.fork()
        editor.previewSequence(at: 70, paused: true)
        await editor.sequenceSeek?.value
        XCTAssertFalse(editor.caches.presenting, "tick 70 is past the cache, so it is stepped")
        XCTAssertEqual(try editor.game.save(), try stepped(start, 70).save(), "stepping on from the last cached frame")
        editor.previewSequence(at: 38, paused: false)
        await editor.sequenceSeek?.value
        XCTAssertTrue(editor.caches.presenting)
        try await waitForPlayer(editor)
        XCTAssertFalse(editor.advanceCached(seconds: 4.0 / 60), "tick 42 is past the cache, so play steps live")
        XCTAssertFalse(editor.caches.presenting)
        editor.togglePlay()
    }

    @MainActor func testScrubbingWithoutACacheIsUnchanged() async throws {
        let editor = try CacheScene.editor(self)
        let baseline = try editor.game.save()
        editor.previewSequence(at: 0, paused: true)
        let start = try editor.game.fork()
        editor.previewSequence(at: 45, paused: true)
        await editor.sequenceSeek?.value
        XCTAssertFalse(editor.caches.presenting)
        XCTAssertEqual(try editor.game.save(), try stepped(start, 45).save())
        editor.playOrPauseSequence()
        XCTAssertFalse(editor.advanceCached(seconds: 0.05))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(editor.caches.playback)
        editor.togglePlay()
        XCTAssertEqual(try editor.game.save(), baseline)
    }

    @MainActor func testLossyAndMutedPreviewsStepLive() async throws {
        let editor = try CacheScene.editor(self)
        editor.caches.floatBits = 12
        editor.caches.start(.bake, editor: editor)
        await editor.caches.bakeTask?.value
        editor.previewSequence(at: 50, paused: true)
        await editor.sequenceSeek?.value
        XCTAssertFalse(editor.caches.presenting, "lossy caches are for renders only")
        editor.togglePlay()

        editor.caches.floatBits = nil
        editor.caches.start(.rebake, editor: editor)
        await editor.caches.bakeTask?.value
        editor.timeline.muted = ["camera"]
        XCTAssertNil(editor.previewCache, "a muted preview is not the baked scene")
        editor.timeline.muted = []
        XCTAssertNotNil(editor.previewCache)
    }

    @MainActor func testBakedPlaybackIsSessionStateForInGamePlay() throws {
        let editor = try CacheScene.editor(self)
        editor.showingDirector = false
        let saved = try editor.game.save()
        editor.caches.bakedPlayback = true
        editor.togglePlay()
        XCTAssertEqual(editor.game.bakedPlayback?.folder, CacheSession.folder(root: editor.root))
        editor.togglePlay()
        XCTAssertEqual(try editor.game.save(), saved)
        editor.caches.bakedPlayback = false
        editor.togglePlay()
        XCTAssertNil(editor.game.bakedPlayback)
        editor.togglePlay()
    }
}
#endif
