#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class RenderQueueTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testDraftBuildsCoreItemsAndReportsCoreMessages() throws {
        var draft = RenderDraft(sequence: "Intro", folder: URL(fileURLWithPath: "/tmp/out"))
        draft.name = "Intro"
        draft.startFrame = 12
        draft.fps = 24
        var item = draft.item()
        XCTAssertEqual(item.output, "/tmp/out/Intro.mov")
        XCTAssertEqual(item.startTick, 30)
        XCTAssertNil(item.ticks, "a sequence renders to its end")
        XCTAssertEqual(item.codec, .h264)
        XCTAssertNil(item.samples)
        XCTAssertNil(draft.problem)

        draft.output = .exr
        draft.renderer = .cpuPath
        draft.passes = [.depth, .normal]
        draft.frames = 48
        item = draft.item()
        XCTAssertEqual(item.output, "/tmp/out/Intro.####.exr")
        XCTAssertEqual(item.ticks, 120)
        XCTAssertEqual(item.samples, 64)
        XCTAssertEqual(item.passes, [.depth, .normal])
        XCTAssertNil(item.codec)
        XCTAssertNil(item.transform, "EXR stays scene-linear")
        XCTAssertNil(draft.problem)

        draft.denoise = true
        XCTAssertEqual(draft.problem, "denoise needs the metalPath renderer")
        draft.denoise = false
        draft.shutter = 90
        XCTAssertNotNil(draft.problem, "a 90° shutter at 24 fps covers less than a tick")
        draft.shutter = 180
        draft.width = 0
        XCTAssertNotNil(draft.problem)
        draft.width = 64
        draft.name = "a/b"
        XCTAssertNotNil(draft.problem)
    }

    func testDraftCountsFramesFromTheSequence() throws {
        let game = Game(terrain: false)
        try game.setCutscene(Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: .zero)]), named: "Intro")
        var draft = RenderDraft(sequence: "Intro", folder: URL(fileURLWithPath: "/tmp"))
        XCTAssertEqual(draft.frameCount(in: game), 60)
        draft.startFrame = 30
        XCTAssertEqual(draft.frameCount(in: game), 30)
        draft.startFrame = 60
        XCTAssertEqual(draft.frameCount(in: game), 0)
        draft.sequence = nil
        draft.frames = 7
        XCTAssertEqual(draft.frameCount(in: game), 7)
    }

    @MainActor func testQueueRendersForksInTheBackgroundAndResumes() async throws {
        let out = try folder()
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Box", position: D3(0, 0, -3)))
        try game.setCutscene(Cutscene(duration: 6, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))]), named: "Intro")
        let saved = try game.save()
        var draft = RenderDraft(sequence: "Intro", folder: out)
        draft.name = "Intro"
        draft.output = .png
        draft.renderer = .software
        draft.width = 32
        draft.height = 18
        draft.fps = 30
        let queue = RenderQueue()
        XCTAssertThrowsError(try queue.enqueue(RenderDraft(sequence: "Missing", folder: out).item(), from: game, base: out))
        let first = try queue.enqueue(draft.item(), from: game, base: out)
        XCTAssertThrowsError(try queue.enqueue(draft.item(), from: game, base: out), "two jobs may not write the same files")
        draft.name = "Again"
        let second = try queue.enqueue(draft.item(), from: game, base: out)
        queue.cancel(second)
        XCTAssertEqual(second.status, .cancelled)
        // The document changes while the job runs; the render keeps its fork.
        try game.upsert(Entity(id: "Late", position: .zero))
        await queue.idle()
        XCTAssertEqual(first.status, .done)
        XCTAssertEqual(first.frames, 3)
        XCTAssertEqual(first.frame, 3)
        XCTAssertEqual(first.written, 3)
        for frame in 0..<3 {
            XCTAssertTrue(FileManager.default.fileExists(atPath: first.plan.path(frame: frame)), first.plan.path(frame: frame))
        }
        XCTAssertNil(game.playback)
        XCTAssertNotEqual(try game.save(), saved)

        queue.resume(second)
        await queue.idle()
        XCTAssertEqual(second.status, .done)
        queue.resume(first)
        XCTAssertEqual(first.status, .done, "finished jobs stay finished")
        queue.clearFinished()
        XCTAssertTrue(queue.entries.isEmpty)
    }

    @MainActor func testResumingSkipsFramesAlreadyOnDisk() async throws {
        let out = try folder()
        let game = Game(terrain: false)
        try game.setCutscene(Cutscene(duration: 8, cameras: [CameraKey(tick: 0, position: .zero)]), named: "Intro")
        var draft = RenderDraft(sequence: "Intro", folder: out)
        draft.output = .png
        draft.renderer = .software
        draft.width = 16
        draft.height = 16
        let queue = RenderQueue()
        let entry = try queue.enqueue(draft.item(), from: game, base: out)
        await queue.idle()
        XCTAssertEqual(entry.written, 4)
        try FileManager.default.removeItem(atPath: entry.plan.path(frame: 2))
        queue.remove(entry)
        let rerun = try queue.enqueue(draft.item(), from: game, base: out)
        await queue.idle()
        XCTAssertEqual(rerun.status, .done)
        XCTAssertEqual(rerun.written, 1, "only the missing frame renders again")
        XCTAssertEqual(rerun.skipped, 3)
    }
}
#endif
