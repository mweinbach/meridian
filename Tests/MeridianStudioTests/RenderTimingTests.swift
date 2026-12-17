#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class RenderTimingTests: XCTestCase {
    func testTimingFieldsRoundTripIntoJobItems() throws {
        let caches = URL(fileURLWithPath: "/tmp/Project/Caches")
        var draft = RenderDraft(sequence: "Tidal release", folder: URL(fileURLWithPath: "/tmp/out"))
        draft.output = .exr
        draft.fps = 24
        draft.shutter = 180
        XCTAssertNil(draft.item().cache, "renders step by default")
        draft.timing = RenderTiming(cache: .project(caches), bake: true, subTick: .velocity, shutterSamples: 8,
                                    shutterCurve: .cosine, frameRange: [1, 48])
        let item = draft.item()
        XCTAssertEqual(item.cache, "/tmp/Project/Caches/{sequence}.mcache")
        XCTAssertEqual(item.bake, true)
        XCTAssertEqual(item.subTick, .velocity)
        XCTAssertEqual(item.shutterSamples, 8)
        XCTAssertEqual(item.shutterCurve, .cosine)
        XCTAssertEqual(item.frameRange, [1, 48])
        XCTAssertNil(draft.problem)
        let plan = try item.plan()
        XCTAssertEqual(plan.cacheURL(base: draft.folder, sequence: "Tidal release"),
                       CacheSession.url(root: URL(fileURLWithPath: "/tmp/Project"), sequence: "Tidal release"),
                       "the form names the file the timeline bakes")
        XCTAssertEqual(CacheSession.url(root: URL(fileURLWithPath: "/tmp/Project"), sequence: "a/b:c").lastPathComponent, "a_b_c.mcache")
        let decoded = try JSONDecoder().decode(RenderJob.self, from: JSONEncoder().encode(RenderJob(items: [item])))
        XCTAssertEqual(decoded.items, [item])

        draft.timing.cache = .none
        XCTAssertNil(draft.item().cache)
        XCTAssertNil(draft.item().bake, "bake needs a cache")
        draft.timing.shutterCurve = .box
        XCTAssertNil(draft.item().shutterCurve, "box is the core's default")
        draft.timing.shutterSamples = nil
        draft.timing.shutterCurve = .triangle
        XCTAssertNil(draft.item().shutterCurve, "a curve without samples is not written")
    }

    func testTimingFieldsValidateLikeTheCore() {
        var draft = RenderDraft(sequence: "Intro", folder: URL(fileURLWithPath: "/tmp/out"))
        draft.output = .png
        draft.timing.shutterSamples = 0
        XCTAssertEqual(draft.problem, "shutterSamples must be 1...64")
        draft.timing.shutterSamples = 65
        XCTAssertEqual(draft.problem, "shutterSamples must be 1...64")
        draft.timing.shutterSamples = 8
        XCTAssertEqual(draft.problem, "shutterSamples above 1 need a shutter above 0°")
        draft.shutter = 90
        draft.fps = 24
        XCTAssertNil(draft.problem, "with samples, a short shutter works at 24 fps")
        draft.timing.frameRange = [9, 3]
        XCTAssertEqual(draft.problem, "frameRange is [first, last] with first ≤ last")
        draft.timing.frameRange = [0, 3]
        XCTAssertEqual(draft.problem, "frameRange starts before firstFrame")
        draft.timing.frameRange = [2, 3]
        draft.output = .mov
        draft.hud = false
        XCTAssertEqual(draft.problem, "frameRange applies to EXR and PNG sequences")
        draft.timing.frameRange = nil
        draft.hud = true
        XCTAssertEqual(draft.problem, "hud draws captions on whole ticks; it does not combine with cache, shutterSamples or subTick blend or velocity")
        draft.hud = false
        draft.timing.cache = .file(URL(fileURLWithPath: "/tmp/cache.bin"))
        XCTAssertEqual(draft.problem, "cache must end in .mcache")
        draft.timing.cache = .file(URL(fileURLWithPath: "/tmp/Drop.mcache"))
        XCTAssertNil(draft.problem)
        draft.cut.source = .everyShot
        draft.cut.contactSheet = false
        XCTAssertNil(draft.problem)
    }

    @MainActor func testQueuedJobsFlagMissingStaleAndShortCaches() async throws {
        let editor = try CacheScene.editor(self)
        let base = editor.root.appendingPathComponent("Renders")
        var draft = RenderDraft(sequence: "Drop", folder: base)
        draft.output = .png
        draft.timing.cache = .project(CacheSession.folder(root: editor.root))
        let item = draft.item()
        XCTAssertNil(draft.problem)

        var warnings = await RenderCacheCheck.warnings(item, base: base, scene: try editor.game.fork())
        XCTAssertEqual(warnings, ["No cache at Drop.mcache. Bake it on the timeline, or turn on Bake if needed."])

        let url = try XCTUnwrap(editor.sequenceCacheURL)
        try SimulationCache.bake(editor.game, source: SimulationCacheSource(sequence: "Drop"), frames: 30, to: url)
        warnings = await RenderCacheCheck.warnings(item, base: base, scene: try editor.game.fork())
        XCTAssertEqual(warnings, ["The cache holds 30 frames; this render needs 90."])

        try SimulationCache.bake(editor.game, source: SimulationCacheSource(sequence: "Drop"), frames: 91, to: url)
        warnings = await RenderCacheCheck.warnings(item, base: base, scene: try editor.game.fork())
        XCTAssertEqual(warnings, [nil])

        CacheScene.nudge(editor)
        warnings = await RenderCacheCheck.warnings(item, base: base, scene: try editor.game.fork())
        XCTAssertEqual(warnings, ["The cache is stale: entity crate1 changed"])

        var baking = item
        baking.bake = true
        warnings = await RenderCacheCheck.warnings(baking, base: base, scene: try editor.game.fork())
        XCTAssertEqual(warnings, [nil], "bake-if-needed fixes it when the job runs")

        editor.updateSequence { $0.shots = [Shot(name: "A", start: 0, end: 30), Shot(name: "B", start: 30, end: 90)] }
        draft.cut.source = .everyShot
        warnings = await RenderCacheCheck.warnings(draft.item(), base: base, scene: try editor.game.fork())
        XCTAssertEqual(warnings.count, 2, "one warning for each queued shot")
        XCTAssertTrue(warnings.allSatisfy { $0?.hasPrefix("The cache is stale: ") == true })
    }
}
#endif
