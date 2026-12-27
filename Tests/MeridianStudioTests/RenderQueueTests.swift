#if os(macOS)
import AVFoundation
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

    func testWholeEditKeepsSelectedPassesForFrameSequences() throws {
        var draft = RenderDraft(sequence: "Intro", folder: try folder())
        draft.cut.source = .edit("Cut")
        draft.renderer = .software
        draft.output = .exr
        draft.passes = [.object, .depth]
        XCTAssertTrue(draft.supportsPasses)
        XCTAssertNil(draft.problem)
        XCTAssertEqual(try draft.item().plan().passes, [.depth, .object])
        draft.output = .png
        XCTAssertTrue(try draft.item().plan().passFiles)
        draft.cut.animatic = true
        XCTAssertFalse(draft.supportsPasses)
        XCTAssertNil(draft.item().passes)
        draft.cut.animatic = false
        draft.cut.source = .shot("wide")
        XCTAssertEqual(try draft.item().plan().passes, [.depth, .object])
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

    /// A frame sampled at several times shares its paths between them, as on the command line.
    @MainActor func testPathTracersSplitTheirSamplesAcrossTheShutter() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Box", position: D3(0, 0, -3)))
        let scene = game.scene(indirect: false)
        func frames(_ renderer: RenderJobRenderer) throws -> (RenderJobPlan, FrameRenderer) {
            var item = RenderJobItem(output: "####.png")
            (item.width, item.height, item.renderer) = (16, 16, renderer)
            if renderer != .software { item.samples = 16 }
            let plan = try item.plan()
            return (plan, try RenderQueue.frames(plan, raster: nil))
        }
        let (plan, cpu) = try frames(.cpuPath)
        let split = try XCTUnwrap(cpu.traced)(scene, plan.settings, 1, 2)
        let two = try RayRenderer().render(scene, settings: plan.settings, samples: 2, bounces: plan.bounces, seed: 1)
        XCTAssertEqual(split.pixels, two.pixels, "traces the share it is given")
        XCTAssertNotEqual(split.pixels, try cpu.render(scene, plan.settings, 1).pixels)
        XCTAssertNil(try frames(.software).1.traced)
        if (try? MetalRayRenderer()) != nil { XCTAssertNotNil(try frames(.metalPath).1.traced) }
    }

    @MainActor func testMovieJobsSampleBetweenTicks() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie output needs macOS 26") }
        let out = try folder()
        let game = Game(terrain: false)
        // Half a tick is half a metre at this speed: several pixels at this size.
        try game.upsert(Entity(id: "Box", position: D3(-12.5, 0, -4), velocity: D3(60, 0, 0)))
        try game.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))]), named: "Pass")
        func movie(_ name: String, blend: Bool) -> RenderDraft {
            var draft = RenderDraft(sequence: "Pass", folder: out)
            draft.name = name
            draft.output = .mp4
            draft.renderer = .software
            draft.width = 128
            draft.height = 72
            draft.fps = 24
            draft.frames = 30
            draft.timing.subTick = blend ? .blend : nil
            return draft
        }
        let queue = RenderQueue()
        let stepped = try queue.enqueue(movie("Stepped", blend: false).item(), from: game, base: out)
        let blended = try queue.enqueue(movie("Blended", blend: true).item(), from: game, base: out)
        await queue.idle()
        XCTAssertEqual(stepped.status, .done)
        XCTAssertEqual(blended.status, .done)

        /// Where the box is in frame 5, which falls at tick 12.5: the mean column of the darkest pixels below the
        /// horizon. The box sits on the horizon; above it a clear sky can be darker than the box, below it is pale haze.
        func box(_ name: String) async throws -> Double {
            let reader = AVAssetImageGenerator(asset: AVURLAsset(url: out.appendingPathComponent("\(name).mp4")))
            reader.requestedTimeToleranceBefore = .zero
            reader.requestedTimeToleranceAfter = .zero
            let image = try await reader.image(at: CMTime(value: 5, timescale: 24)).image
            var gray = [UInt8](repeating: 0, count: image.width * image.height)
            let context = try XCTUnwrap(CGContext(data: &gray, width: image.width, height: image.height, bitsPerComponent: 8,
                                                  bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let below = (image.width * image.height / 2)..<gray.count
            let darkest = Int(try XCTUnwrap(gray[below].min()))
            let columns = below.filter { Int(gray[$0]) < darkest + 12 }.map { Double($0 % image.width) }
            XCTAssertGreaterThan(columns.count, 20, "the box is in view")
            return columns.reduce(0, +) / Double(columns.count)
        }
        let whole = try await box("Stepped"), between = try await box("Blended")
        XCTAssertGreaterThan(abs(whole - between), 1.5, "a blended frame shows tick 12.5; whole ticks show 12 or 13")
        XCTAssertEqual(between, 64, accuracy: 2, "at tick 12.5 the box is in the middle of the view")
    }

    /// Where the box is in a movie's frame 5: the mean column of the darkest pixels below the horizon.
    /// The box sits on the horizon; above it a clear sky can be darker than the box, below it is pale haze.
    private static func darkColumn(_ url: URL) async throws -> Double {
        let reader = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        reader.requestedTimeToleranceBefore = .zero
        reader.requestedTimeToleranceAfter = .zero
        let image = try await reader.image(at: CMTime(value: 5, timescale: 24)).image
        var gray = [UInt8](repeating: 0, count: image.width * image.height)
        let context = try XCTUnwrap(CGContext(data: &gray, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let below = (image.width * image.height / 2)..<gray.count
        let darkest = Int(try XCTUnwrap(gray[below].min()))
        let columns = below.filter { Int(gray[$0]) < darkest + 12 }.map { Double($0 % image.width) }
        XCTAssertGreaterThan(columns.count, 20, "the box is in view")
        return columns.reduce(0, +) / Double(columns.count)
    }

    @MainActor func testEditMovieJobsSampleBetweenTicksAndCarryHDRMetadata() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie output needs macOS 26") }
        let out = try folder()
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Box", position: D3(-12.5, 0, -4), velocity: D3(60, 0, 0)))
        try game.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 0, 2))]), named: "Pass")
        try game.setEdit(Edit(clips: [EditClip(sequence: "Pass")]), named: "Cut")
        func movie(_ name: String, blend: Bool) -> RenderJobItem {
            var draft = RenderDraft(sequence: "Pass", folder: out)
            draft.name = name
            draft.output = .mp4
            draft.renderer = .software
            draft.width = 128
            draft.height = 72
            draft.fps = 24
            draft.cut.source = .edit("Cut")
            draft.timing.subTick = blend ? .blend : nil
            return draft.item()
        }
        var graded = movie("Graded", blend: true)
        graded.codec = .hevc10
        graded.transform = .pq
        graded.masteringPrimaries = .p3D65
        graded.masteringLuminance = [0.005, 1000]
        graded.maxCLL = 800
        graded.maxFALL = 120
        let queue = RenderQueue()
        let jobs = try [movie("Stepped", blend: false), movie("Blended", blend: true), graded].map { try queue.enqueue($0, from: game, base: out) }
        await queue.idle()
        XCTAssertEqual(jobs.map(\.status), [.done, .done, .done], "\(jobs.map(\.status))")
        let whole = try await Self.darkColumn(out.appendingPathComponent("Stepped.mp4"))
        let between = try await Self.darkColumn(out.appendingPathComponent("Blended.mp4"))
        XCTAssertGreaterThan(abs(whole - between), 1.5, "a blended edit frame shows tick 12.5; whole ticks show 12 or 13")
        XCTAssertEqual(between, 64, accuracy: 2, "at tick 12.5 the box is in the middle of the view")
        let carried = try await AppleMovie.hdr(of: out.appendingPathComponent("Graded.mp4"))
        XCTAssertEqual(carried.light, ContentLight(maxCLL: 800, maxFALL: 120))
        XCTAssertEqual(carried.mastering?.maxLuminance, 1000)
    }
}
#endif
