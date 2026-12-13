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

    @MainActor func testMoviesEncodeOffTheMainThreadAndACancelLeavesNothingBehind() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie output needs macOS 26") }
        let out = try folder(), files = FileManager.default
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Box", position: D3(0, 0, -3), velocity: D3(0.2, 0, 0)))
        try game.setCutscene(Cutscene(duration: 3_600, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))]), named: "Long")
        try game.setEdit(Edit(clips: [EditClip(sequence: "Long")]), named: "Whole")
        func movie(_ name: String) -> RenderDraft {
            var draft = RenderDraft(sequence: "Long", folder: out)
            draft.name = name
            draft.output = .mp4
            draft.renderer = .software
            draft.width = 32
            draft.height = 18
            draft.fps = 60
            return draft
        }
        var whole = movie("Cut")
        whole.cut.source = .edit("Whole")
        var short = movie("Next")
        short.frames = 30
        let queue = RenderQueue()
        let cut = try queue.enqueue(whole.item(), from: game, base: out)
        let next = try queue.enqueue(short.item(), from: game, base: out)
        let deadline = Date().addingTimeInterval(20)
        while cut.frame == 0 && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertGreaterThan(cut.frame, 0, "progress reaches the panel")
        XCTAssertEqual(next.status, .queued, "jobs run one at a time, in order")

        // Hold the main thread: an encoder that needed it could not write a byte.
        func written() -> Int {
            ((try? files.contentsOfDirectory(at: out, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
                .reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        let before = written()
        var grew = false
        while !grew && Date() < deadline { usleep(2_000); grew = written() > before }
        XCTAssertTrue(grew, "the movie keeps encoding while the main thread is busy")

        queue.cancel(cut)
        await queue.idle()
        XCTAssertEqual(cut.status, .cancelled)
        XCTAssertEqual(next.status, .done, "a cancelled job does not stop the next")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: out.path), ["Next.mp4"], "no partial movie or temporary file is left")
    }
}
#endif
