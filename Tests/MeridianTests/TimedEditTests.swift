import Foundation
import XCTest
@testable import Meridian
#if os(macOS)
import AVFoundation
#endif

final class TimedEditTests: XCTestCase {
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-timed-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// The workshop as two shots, the second through its own camera and a stop brighter, cut three ways:
    /// a faded-in trim of the wide shot (edit ticks 0..<16), the side shot dissolving in over 8 ticks
    /// (16..<32), then a hard cut to a tick range that fades out (32..<46).
    func stage() throws -> Game {
        let game = try CacheStage.workshop(ocean: false)
        var rig = Entity(id: "side", position: D3(-7, 2.5, 4), yaw: -1)
        rig.camera = CameraRig(focalLength: 28)
        try game.upsert(rig)
        var take = try XCTUnwrap(game.cutscenes["take"])
        var side = Shot(name: "side", start: 28, end: 120, camera: "side")
        side.exposure = 1
        take.shots = [Shot(name: "wide", start: 0, end: 28), side]
        try game.setCutscene(take, named: "take")
        var a = EditClip(sequence: "take", shot: "wide"), b = EditClip(sequence: "take", shot: "side")
        var c = EditClip(sequence: "take", start: 50, end: 64)
        (a.trimStart, a.trimEnd, a.fadeIn) = (8, 4, 4)
        (b.trimEnd, b.dissolve) = (76, 8)
        c.fadeOut = 5
        try game.setEdit(Edit(clips: [a, b, c]), named: "cut")
        return game
    }

    func item(_ output: String, _ change: (inout RenderJobItem) -> Void = { _ in }) -> RenderJobItem {
        var item = RenderJobItem(output: output)
        (item.edit, item.width, item.height, item.renderer, item.fps) = ("cut", 64, 36, .software, 24)
        change(&item)
        return item
    }

    @discardableResult
    func render(_ item: RenderJobItem, scene: Game, base: URL) throws -> RenderItemReport {
        try RenderSequence.render(try item.plan(), base: base, live: scene, renderer: FrameRenderer.portable(item.plan()))
    }

    func frames(_ base: URL, _ prefix: String) throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: base.path).filter { $0.hasPrefix(prefix + ".") }
        return Dictionary(uniqueKeysWithValues: try names.map { name in
            (String(name.dropFirst(prefix.count)), try Data(contentsOf: base.appendingPathComponent(name)))
        })
    }

    func testLayersAtAFractionalTimeContinueTheWholeTicks() throws {
        let timeline = try stage().editTimeline("cut")
        XCTAssertEqual(timeline.duration, 46)
        for tick in 0..<timeline.duration {
            let whole = timeline.layers(at: tick), exact = timeline.layers(time: Double(tick))
            XCTAssertEqual(exact.map(\.clip), whole.map(\.clip))
            XCTAssertEqual(exact.map(\.tick), whole.map { Double($0.tick) })
            XCTAssertEqual(exact.map(\.weight), whole.map(\.weight), "tick \(tick)")
        }
        // Halfway through a tick of the dissolve: both clips half a tick on, the mix halfway between its neighbours.
        let before = timeline.layers(time: 19), middle = timeline.layers(time: 19.5), after = timeline.layers(time: 20)
        XCTAssertEqual(middle.map(\.clip), [0, 1])
        XCTAssertEqual(middle.map(\.tick), [27.5, 31.5])
        XCTAssertEqual(middle[1].weight, (before[1].weight + after[1].weight) / 2, accuracy: 1e-12)
        XCTAssertEqual(middle[0].weight + middle[1].weight, 1, accuracy: 1e-12)
        // The outgoing clip is gone once its weight reaches zero, half a tick before the dissolve's end.
        XCTAssertEqual(timeline.layers(time: 23.75).map(\.weight), [0, 1])
        XCTAssertEqual(timeline.layers(time: 24.25).map(\.clip), [1])
        XCTAssertEqual(timeline.layers(time: 45.5)[0].tick, 63.5)
    }

    func testTheShutterClosesAtCutsAndStaysOpenThroughDissolves() throws {
        let scene = try stage(), base = try folder()
        func times(_ frame: Int, _ change: @escaping (inout RenderJobItem) -> Void) throws -> [Double] {
            try TimedEdit(item("x.####.exr") { $0.shutter = 360; $0.shutterSamples = 6; change(&$0) }.plan(), game: scene, base: base)
                .times(frame: frame)
        }
        // 24 fps frame 12 opens at tick 30 and would close at 32.5; the hard cut lies after tick 31.
        let cut = try times(12) { _ in }
        XCTAssertEqual(cut.count, 6)
        XCTAssertTrue(cut.allSatisfy { (30...31).contains($0) }, "\(cut)")
        XCTAssertEqual(cut, cut.sorted())
        XCTAssertTrue(try times(13) { _ in }.allSatisfy { (32.5..<35).contains($0) })
        // A shutter that would close in the half tick before the cut still ends on tick 31, with no time snapped across it.
        XCTAssertTrue(try times(12) { $0.shutter = 270 }.allSatisfy { (30...31).contains($0) })
        // A 25 fps frame opening between the two sides of the cut shows the nearer side.
        XCTAssertEqual(try times(13) { $0.fps = 25 }, [31])
        XCTAssertEqual(try times(13) { $0.fps = 25; $0.shutter = 0; $0.shutterSamples = 1; $0.subTick = .blend }, [31])
        // The dissolve starts at tick 16 and ends at 24: no cut at either end.
        let into = try times(6) { _ in }, out = try times(9) { _ in }
        XCTAssertTrue(into.first! < 16 && into.last! > 16, "\(into)")
        XCTAssertTrue(out.first! < 24 && out.last! > 24, "\(out)")
        // A cut inside a clip: a tick range played across the shot boundary at sequence tick 28, edit tick 8.
        try scene.setEdit(Edit(clips: [EditClip(sequence: "take", start: 20, end: 36)]), named: "through")
        XCTAssertTrue(try times(2) { $0.edit = "through" }.allSatisfy { (5...7).contains($0) })
        XCTAssertEqual(try times(3) { $0.edit = "through" }, [8], "tick 7.5 lies between the shots and shows the later one")
        XCTAssertTrue(try times(4) { $0.edit = "through" }.allSatisfy { (10..<12.5).contains($0) })
        // Whole-tick sampling floors every time; the last frame holds the edit's last tick.
        XCTAssertEqual(Set(try times(6) { $0.subTick = .nearest }), [15, 16, 17])
        XCTAssertTrue(try times(18) { _ in }.allSatisfy { $0 == 45 })
    }

    /// A probe renderer that only says which camera a clip was seen through shows the arithmetic of a frame.
    func testADissolveFrameAveragesTheMixOfBothClipsOverTheShutter() throws {
        let scene = try stage(), base = try folder()
        let probe = FrameRenderer(name: "probe", indirect: false) { scene, settings, _ in
            let side = scene.camera.position.x < -5
            return HDRFrame(width: settings.renderWidth, height: settings.renderHeight,
                            pixels: [V3](repeating: side ? V3(1, 0, 0) : V3(0, 1, 0), count: settings.renderWidth * settings.renderHeight))
        }
        let plan = try item("x.####.exr") { $0.shutter = 360; $0.shutterSamples = 8 }.plan()
        let edit = try TimedEdit(plan, game: scene, base: base)
        let times = edit.times(frame: 7)
        XCTAssertTrue(times.allSatisfy { (17.5..<20).contains($0) })
        let mix = times.map { ($0 - 16 + 0.5) / 8 }.reduce(0, +) / 8
        let linear = try edit.frame(7, renderer: probe, settings: plan.settings, display: false)
        XCTAssertEqual(linear.samples, 8)
        XCTAssertEqual(linear.renders, 16)
        XCTAssertEqual(Double(linear.image.pixels[0].x), mix, accuracy: 1e-5)
        XCTAssertEqual(Double(linear.image.pixels[0].y), 1 - mix, accuracy: 1e-5)
        // A display picture carries the side shot's extra stop.
        let shown = try TimedEdit(plan, game: scene, base: base).frame(7, renderer: probe, settings: plan.settings, display: true)
        XCTAssertEqual(Double(shown.image.pixels[0].x), 2 * mix, accuracy: 1e-5)
        XCTAssertEqual(Double(shown.image.pixels[0].y), 1 - mix, accuracy: 1e-5)
        // The fade in: half a tick into a four-tick fade is an eighth of the picture.
        let fade = try TimedEdit(try item("x.####.exr") { $0.shutterSamples = 1 }.plan(), game: scene, base: base)
            .frame(0, renderer: probe, settings: plan.settings, display: false)
        XCTAssertEqual(fade.image.pixels[0], V3(0, 0.125, 0))
    }

    func testOneWholeTickSampleEqualsTheSteppedEdit() throws {
        let scene = try stage(), base = try folder()
        for format in ["exr", "png"] {
            let stepped = try render(item("stepped.####.\(format)"), scene: scene, base: base)
            let timed = try render(item("timed.####.\(format)") { $0.shutterSamples = 1 }, scene: scene, base: base)
            XCTAssertEqual(timed.frames, 19)
            XCTAssertEqual(timed.frames, stepped.frames)
            XCTAssertEqual(timed.renderedPoses, stepped.renderedPoses)
            XCTAssertEqual(timed.timeSamples, 1)
            XCTAssertNil(stepped.timeSamples)
            XCTAssertEqual(try frames(base, "timed"), try frames(base, "stepped"), format)
        }
    }

    func testCachedAndSteppedTimedEditsAreByteIdentical() throws {
        let scene = try stage(), base = try folder()
        let sharp = try { try self.render(self.item("sharp.####.exr"), scene: scene, base: base); return try self.frames(base, "sharp") }()
        // Raster EXR, a triangle shutter on rigid-body velocities, and a path-traced PNG with the shots' display gains.
        let cases: [(name: String, format: String, change: (inout RenderJobItem) -> Void)] = [
            ("blend", "exr", { $0.shutter = 180; $0.shutterSamples = 3 }),
            ("velocity", "exr", { $0.shutter = 270; $0.shutterSamples = 2; $0.subTick = .velocity; $0.shutterCurve = .triangle; $0.fps = 30 }),
            ("traced", "png", { $0.shutter = 180; $0.shutterSamples = 2; $0.renderer = .cpuPath; $0.samples = 4; $0.bounces = 2 })
        ]
        for (name, format, change) in cases {
            let stepped = try render(item("\(name)-stepped.####.\(format)", change), scene: scene, base: base)
            let cached = try render(item("\(name)-cached.####.\(format)") { change(&$0); $0.cache = "{sequence}.mcache"; $0.bake = true },
                                    scene: scene, base: base)
            let a = try frames(base, "\(name)-stepped"), b = try frames(base, "\(name)-cached")
            XCTAssertEqual(a.count, stepped.frames)
            XCTAssertEqual(b, a, "\(name): a cached edit must equal the stepped edit, byte for byte")
            XCTAssertNil(stepped.cache)
            XCTAssertEqual(cached.cache, "{sequence}.mcache")
            XCTAssertEqual(cached.renderedPoses, stepped.renderedPoses)
            XCTAssertEqual(cached.integratedFrames, stepped.integratedFrames)
            if name == "blend" {
                XCTAssertEqual(stepped.timeSamples, 3)
                XCTAssertEqual(stepped.frames, 19)
                // Every frame but the held last one integrates three times; the dissolve renders two clips per time.
                XCTAssertEqual(stepped.integratedFrames, 18)
                XCTAssertGreaterThan(stepped.renderedPoses, 19 * 3)
                XCTAssertNotEqual(a[".0004.exr"], sharp[".0004.exr"], "a moving frame must be blurred")
            }
        }
        // The cache covers every clip with its dissolve tail, and a rerun reads it without baking.
        XCTAssertEqual(SimulationCache.status(of: base.appendingPathComponent("take.mcache"), scene: scene, source: .init(sequence: "take")),
                       .ready(frames: 64, finished: true))
        // A cache that stops short of a clip is refused before any frame is rendered.
        let short = base.appendingPathComponent("short/take.mcache")
        try FileManager.default.createDirectory(at: short.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SimulationCache.bake(scene, source: SimulationCacheSource(sequence: "take"), frames: 40, to: short)
        XCTAssertThrowsError(try render(item("short.####.exr") { $0.shutterSamples = 1; $0.cache = "short/{sequence}.mcache" }, scene: scene, base: base)) {
            XCTAssertEqual(($0 as? RenderJobError)?.message,
                           "short.####: take.mcache holds 40 frames; this edit plays take to frame 64. Set bake true or resume the bake to frame 64.")
        }
        XCTAssertTrue(try frames(base, "short").isEmpty)
        // Rendering again skips complete frames and still reports them.
        let again = try render(item("blend-stepped.####.exr", cases[0].change), scene: scene, base: base)
        XCTAssertEqual(again.written, 0)
        XCTAssertEqual(again.skipped, 19)
        // A resumed render fills the gap with the same bytes.
        let before = try frames(base, "blend-stepped")
        try FileManager.default.removeItem(at: base.appendingPathComponent("blend-stepped.0010.exr"))
        XCTAssertEqual(try render(item("blend-stepped.####.exr", cases[0].change), scene: scene, base: base).written, 1)
        XCTAssertEqual(try frames(base, "blend-stepped"), before)
    }

    func testTimedEditFieldsAreValidated() throws {
        func error(_ change: (inout RenderJobItem) -> Void) -> String? {
            do { _ = try item("out/a.####.exr", change).plan(); return nil } catch { return (error as? RenderJobError)?.message ?? "\(error)" }
        }
        XCTAssertNil(error { $0.shutter = 45; $0.shutterSamples = 4 })
        XCTAssertNil(error { $0.subTick = .velocity })
        XCTAssertTrue(try item("a.####.exr") { $0.subTick = .blend }.plan().timed)
        XCTAssertFalse(try item("a.####.exr") { $0.cache = "{sequence}.mcache" }.plan().timed, "a cache alone only starts each clip")
        XCTAssertNotNil(error { $0.shutter = 45 }, "a short shutter still needs sub-tick sampling")
        let held = "sub-tick sampling renders a sequence, a shot or an edit; animatics and contact sheets hold whole ticks"
        XCTAssertEqual(error { $0.animatic = true; $0.shutterSamples = 1 }, held)
        XCTAssertEqual(error { $0.output = "sheet.png"; $0.contactSheet = true; $0.subTick = .blend }, held)
        XCTAssertNil(error { $0.frameRange = [1, 4] })
        XCTAssertEqual(error { $0.animatic = true; $0.frameRange = [1, 4] },
                       "frameRange applies to sequence, shot and edit renders")
        XCTAssertEqual(error { $0.shutterSamples = 2; $0.shutter = 90; $0.cache = "take.mcache" },
                       "an edit's cache names one file per sequence with {sequence}")
    }

    #if os(macOS)
    @MainActor func testTimedEditMoviesCarryEveryFrameAndTheEditsSound() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie encoding requires macOS 26") }
        let scene = try stage(), base = try folder()
        let plan = try item("cut.mp4") { $0.shutter = 180; $0.shutterSamples = 2 }.plan()
        let url = base.appendingPathComponent("cut.mp4")
        let report = try await AppleTimedMovie.export(TimedEdit(plan, game: scene, base: base), to: url, frames: FrameRenderer.portable(plan))
        XCTAssertEqual(report.frames, 19)
        XCTAssertEqual(report.integratedFrames, 18)
        XCTAssertGreaterThan(report.renderedPoses, 38)
        let movie = AVURLAsset(url: url)
        let duration = try await movie.load(.duration)
        XCTAssertEqual(duration.seconds, 46.0 / 60, accuracy: 0.001)
        let video = try await movie.loadTracks(withMediaType: .video), sound = try await movie.loadTracks(withMediaType: .audio)
        XCTAssertEqual(video.count, 1)
        XCTAssertEqual(sound.count, 1)
        let reader = try AVAssetReader(asset: movie)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(video.first),
                                              outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var count = 0
        while output.copyNextSampleBuffer() != nil { count += 1 }
        XCTAssertEqual(count, 19)
    }
    #endif
}
