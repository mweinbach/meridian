import Foundation
import XCTest
@testable import Meridian

final class FilmOutputTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testCryptomatteHashesMatchMurmurReferenceAndAvoidSpecialFloats() {
        XCTAssertEqual(ObjectMatte.hash(""), 0)
        XCTAssertEqual(ObjectMatte.hash("hello"), 0x248bfa47)
        XCTAssertEqual(ObjectMatte.hash("The quick brown fox jumps over the lazy dog"), 0x2e4ff723)
        for i in 0..<5000 {
            let bits = ObjectMatte.id("entity \(i)")
            let exponent = bits >> 23 & 255
            XCTAssertTrue(exponent != 0 && exponent != 255)
            XCTAssertTrue(Float(bitPattern: bits).isNormal)
        }
        XCTAssertEqual(ObjectMatte.key.count, 7)
        XCTAssertEqual(ObjectMatte.manifest(["b", "a\"q", "b"]),
                       #"{"a\"q":"\#(String(ObjectMatte.id("a\"q"), radix: 16).leftPadded(8))","b":"\#(String(ObjectMatte.id("b"), radix: 16).leftPadded(8))"}"#)
    }

    func testRunLengthCodecMatchesOpenEXRAndRoundTripsThePredictor() {
        XCTAssertEqual(EXRCompression.rle([1, 1, 1, 1, 2, 3]), [3, 1, 254, 2, 3])
        XCTAssertEqual(EXRCompression.rle([7]), [255, 7])
        let long = [UInt8](repeating: 9, count: 300)
        XCTAssertEqual(EXRCompression.rle(long), [127, 9, 127, 9, 43, 9], "runs cap at 128 bytes")
        let mixed = (0..<1000).map { UInt8(truncatingIfNeeded: $0 < 500 ? 4 : $0 * 37) }
        for codec in [EXRCompression.rle, .zip] where codec.isAvailable {
            let packed = codec.compress(mixed)!
            XCTAssertLessThan(packed.count, mixed.count)
            XCTAssertEqual(codec.decompress(packed[...], size: mixed.count), mixed)
        }
        var state: UInt32 = 1
        let noise = (0..<64).map { _ -> UInt8 in state = state &* 1_664_525 &+ 1_013_904_223; return UInt8(state >> 24) }
        XCTAssertNil(EXRCompression.rle.compress(noise), "Incompressible blocks stay raw")
    }

    func testMultiLayerEXRRoundTripsExactBitsForEveryCodec() throws {
        let width = 37, height = 21, count = width * height
        var image = ImageLayers(width: width, height: height)
        image.set(rgb: nil, (0..<count).map { i in V3(Float(i) * 0.37, i < count / 2 ? 0 : -1e-3, Float(i % 7) * 1e6) })
        image.set("Z", (0..<count).map { $0 % 5 == 0 ? PassFrame.background : Float($0) / 3 })
        image.set("motion.u", (0..<count).map { _ in .infinity })
        image.set("CryptoObject00.R", (0..<count).map { Float(bitPattern: ObjectMatte.id("e\($0 % 3)")) })
        image.attributes["cryptomatte/abc1234/name"] = "CryptoObject"
        for codec in EXRCompression.allCases where codec.isAvailable {
            let url = root.appendingPathComponent("\(codec.rawValue).exr")
            try image.writeEXR(to: url, compression: codec)
            let data = try Data(contentsOf: url)
            let back = try ImageLayers(exr: data)
            XCTAssertEqual(back.width, width)
            XCTAssertEqual(back.height, height)
            XCTAssertEqual(back.attributes, image.attributes)
            XCTAssertEqual(Set(back.channels.keys), Set(image.channels.keys))
            for (name, values) in image.channels {
                XCTAssertEqual(back.channels[name]!.map(\.bitPattern), values.map(\.bitPattern), "\(codec) \(name)")
            }
            XCTAssertEqual(data[data.firstRange(of: Data("compression".utf8))!.upperBound + 17], codec.code)
            XCTAssertTrue(FrameFile.isComplete(url))
            try data.prefix(data.count - 3).write(to: url)
            XCTAssertFalse(FrameFile.isComplete(url))
        }
        // Channel lists must be sorted by byte value, uppercase before lowercase.
        let data = try Data(contentsOf: root.appendingPathComponent("none.exr"))
        let order = ["B", "CryptoObject00.R", "G", "R", "Z", "motion.u"].map { data.firstRange(of: Data(("\0" + $0 + "\0").utf8))!.lowerBound }
        XCTAssertEqual(order, order.sorted())
        XCTAssertThrowsError(try ImageLayers(exr: Data([1, 2, 3, 4, 5, 6, 7, 8])))
    }

    func testDisplayTransformsHitReferenceLevelsAndKeepFilmicBytes() throws {
        let settings = try RenderSettings(width: 64, height: 1, exposure: 0.5)
        let frame = HDRFrame(width: 64, height: 1, pixels: (0..<64).map { V3(repeating: Float($0) / 8) })
        XCTAssertEqual(DisplayTransform.filmic.rgb8(frame, settings: settings),
                       frame.rgba8(settings: settings).enumerated().filter { $0.offset % 4 != 3 }.map(\.element))
        // BT.2408: diffuse white at 203 cd/m² is PQ 0.5807 and HLG 0.75.
        XCTAssertEqual(DisplayTransform.pq.encode(V3(repeating: 1)).x, 0.5807, accuracy: 0.0005)
        XCTAssertEqual(DisplayTransform.hlg.encode(V3(repeating: 1)).y, 0.75, accuracy: 0.0005)
        XCTAssertEqual(DisplayTransform.pq.encode(V3(1e6, 1e6, 1e6)).x, DisplayTransform.pq(DisplayTransform.pqPeak / 10000), accuracy: 1e-4)
        XCTAssertEqual(DisplayTransform.filmicRec709.encode(V3(1, 0, 0)).y, 0)
        XCTAssertEqual(DisplayTransform.linear.encode(V3(3, -1, 7)), V3(3, -1, 7))
        for transform in DisplayTransform.allCases where transform != .linear {
            var last: Float = -1
            for i in 0...400 {
                let signal = transform.encode(V3(repeating: Float(i) * 0.05)).x
                XCTAssertGreaterThanOrEqual(signal, last - 2e-5, "\(transform) is monotonic to well under a 16-bit code")
                XCTAssertLessThanOrEqual(signal, 1)
                last = signal
            }
            XCTAssertEqual(transform.rgb16(HDRFrame(width: 1, height: 1, pixels: [V3(.nan, -1, 0)]),
                                           settings: try RenderSettings(width: 1, height: 1)), [0, 0, 0])
        }
        // Rec.2020 conversion keeps neutral axes neutral.
        let gray = DisplayTransform.rec2020(V3(repeating: 0.5))
        XCTAssertEqual(gray.x, gray.z, accuracy: 1e-4)
    }

    func testJobsApplyDefaultsAndRejectAmbiguousOutputs() throws {
        let plan = try RenderJobItem(output: "shots/a.####.exr").plan()
        XCTAssertEqual(plan.format, .exr)
        XCTAssertEqual(plan.transform, .linear)
        XCTAssertEqual(plan.compression, .preferred)
        XCTAssertEqual(plan.settings.width, 1920)
        XCTAssertEqual(plan.renderer, .metal)
        XCTAssertEqual(plan.path(frame: 0), "shots/a.0001.exr")
        XCTAssertEqual(plan.path(frame: 41, pass: .depth), "shots/a.depth.0042.exr")
        var png = RenderJobItem(output: "out/b_##.png")
        png.passes = [.object, .depth]
        png.firstFrame = 1001
        let pngPlan = try png.plan()
        XCTAssertTrue(pngPlan.passFiles)
        XCTAssertEqual(pngPlan.passes, [.depth, .object])
        XCTAssertEqual(pngPlan.path(frame: 0), "out/b_1001.png")
        XCTAssertEqual(pngPlan.path(frame: 0, pass: .object), "out/b_object.1001.exr")
        var movie = RenderJobItem(output: "m.mov")
        movie.codec = .prores4444
        movie.transform = .pq
        movie.renderer = .metalPath
        movie.samples = 32
        XCTAssertEqual(try movie.plan().audio, true)

        func rejects(_ change: (inout RenderJobItem) -> Void, output: String = "s.####.exr", _ message: String) {
            var item = RenderJobItem(output: output)
            change(&item)
            XCTAssertThrowsError(try item.plan(), message) { XCTAssertTrue($0 is RenderJobError) }
        }
        rejects({ _ in }, output: "s.exr", "missing frame pattern")
        rejects({ _ in }, output: "s.##.##.exr", "two frame patterns")
        rejects({ _ in }, output: "s.####.tif", "unknown format")
        rejects({ $0.transform = .filmic }, "display-mapped EXR")
        rejects({ $0.transform = .pq }, output: "s.####.png", "HDR PNG")
        rejects({ $0.codec = .h264 }, "codec on a sequence")
        rejects({ $0.samples = 8 }, "samples without a path renderer")
        rejects({ $0.renderer = .cpuPath; $0.denoise = true }, "CPU denoise")
        rejects({ $0.renderer = .cpuPath; $0.samples = 0 }, "zero samples")
        rejects({ $0.shutter = 90; $0.fps = 24 }, "shutter shorter than a tick")
        rejects({ $0.fps = 51 }, "unsupported rate")
        rejects({ $0.passes = [.depth, .depth] }, "repeated pass")
        rejects({ $0.matteSamples = 4 }, "matte samples without the object pass")
        rejects({ $0.width = 0 }, "empty frame")
        rejects({ $0.transform = .pq }, output: "m.mp4", "PQ in H.264")
        rejects({ $0.codec = .prores422HQ }, output: "m.mp4", "ProRes in MP4")
        rejects({ $0.width = 641 }, output: "m.mov", "odd movie width")
        rejects({ $0.passes = [.depth] }, output: "m.mov", "passes on a movie")
        rejects({ $0.transform = .hlg; $0.codec = .hevc10; $0.hud = true }, output: "m.mov", "HDR HUD")
        rejects({ $0.transform = .linear }, output: "m.mov", "linear movie")
        XCTAssertThrowsError(try RenderJob(items: []).plans())
        XCTAssertThrowsError(try RenderJob(items: [RenderJobItem(output: "a.#.exr"), RenderJobItem(output: "a.#.exr")]).plans())

        let decoded = try JSONDecoder().decode(RenderJob.self, from: Data(#"{"items":[{"output":"a.####.png","fps":24,"passes":["motion"]}]}"#.utf8))
        XCTAssertEqual(decoded.items.first?.passes, [.motion])
        XCTAssertEqual(try JSONDecoder().decode(RenderJob.self, from: JSONEncoder().encode(decoded)), decoded)
        XCTAssertThrowsError(try JSONDecoder().decode(RenderJob.self, from: Data(#"{"items":[{"output":"a.####.exr","sample":4}]}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(RenderJob.self, from: Data(#"{"items":[],"extra":1}"#.utf8)))
    }

    func testJobDecodingNamesTheFieldAndWhatItExpects() throws {
        func message(_ item: String) -> String {
            do { _ = try RenderJob.decode(Data(#"{"items":[{"output":"a.mov"},"#.utf8 + Data(item.utf8) + Data("]}".utf8))) }
            catch { return (error as? RenderJobError)?.message ?? "\(error)" }
            return "decoded"
        }
        XCTAssertEqual(message(#"{"output":"b.mov","width":"wide"}"#), "items[1].width: expected a whole number, found a string")
        XCTAssertEqual(message(#"{"output":"b.mov","frameRange":[0,2.5]}"#), "items[1].frameRange: expected a whole number, found 2.5")
        XCTAssertEqual(message(#"{"width":640}"#), "items[1].output: required")
        XCTAssertEqual(message(#"{"output":"b.mov","renderer":"gpu"}"#), "items[1].renderer: expected one of metal, software, metalPath, cpuPath")
        XCTAssertTrue(message(#"{"output":"b.####.exr","passes":["depth","fog"]}"#).hasPrefix("items[1].passes[1]: expected one of "))
        for rate in ["23.976", #""24000/1001""#] {
            XCTAssertTrue(message(#"{"output":"b.mov","fps":"# + rate + "}").hasPrefix("items[1].fps: expected an integer numerator, found \(rate)."))
        }
        XCTAssertEqual(message(#"{"output":"b.mov","fps":24.0}"#), "decoded")
    }

    func testHUDErrorsNameTheFieldThatRulesItOut() {
        func problem(_ item: RenderJobItem) -> String? {
            do { _ = try item.plan() } catch { return (error as? RenderJobError)?.message }
            return nil
        }
        var still = RenderJobItem(output: "s.####.png")
        (still.hud, still.frameRange) = (true, [1, 3])
        XCTAssertEqual(problem(still), "codec, audio and hud apply to movies")
        var blurred = RenderJobItem(output: "m.mov")
        (blurred.hud, blurred.shutter, blurred.shutterSamples) = (true, 180, 4)
        XCTAssertEqual(problem(blurred), "hud draws captions on whole ticks; it does not combine with cache, shutterSamples or subTick blend or velocity")
    }

    func testPathTracerSeedsAreStableAndSequenceSeedsDecorrelate() throws {
        let scene = RenderScene(camera: Camera(position: D3(0, 1, 0), pitch: -0.3), draws: [quad(material: Material(roughness: 0.5))])
        let settings = try RenderSettings(width: 24, height: 16)
        let tracer = RayRenderer()
        let still = try tracer.render(scene, settings: settings, samples: 3, bounces: 2)
        XCTAssertEqual(try tracer.render(scene, settings: settings, samples: 3, bounces: 2, seed: 0).pixels, still.pixels)
        let first = try tracer.render(scene, settings: settings, samples: 3, bounces: 2, seed: 7)
        XCTAssertEqual(try RayRenderer().render(scene, settings: settings, samples: 3, bounces: 2, seed: 7).pixels, first.pixels)
        XCTAssertNotEqual(first.pixels, still.pixels)
        XCTAssertNotEqual(try tracer.render(scene, settings: settings, samples: 3, bounces: 2, seed: 8).pixels, first.pixels)
    }

    func testPassesMeasureDepthNormalAlbedoMatteAndMotion() throws {
        var draw = quad(material: Material(color: V3(0.2, 0.4, 0.6), emission: V3(3, 0, 0)), at: V3(0, 0, -4), size: 1)
        draw.object = ObjectMatte.id("panel")
        let camera = Camera(fovY: 1)
        let scene = RenderScene(camera: camera, draws: [draw], sunColor: .zero, fogDensity: 0)
        let tracer = PassTracer()
        let frame = tracer.render(scene, previous: nil, width: 32, height: 32, passes: Set(RenderPass.allCases),
                                  matteSamples: 4, names: ["panel"])
        let center = 16 * 32 + 16
        XCTAssertEqual(frame.depth[center], 4, accuracy: 1e-3)
        XCTAssertEqual(frame.depth[0], PassFrame.background)
        XCTAssertEqual(frame.normal[center].z, 1, accuracy: 1e-3)
        XCTAssertEqual(frame.albedo[center].y, 0.4, accuracy: 1e-3)
        XCTAssertEqual(frame.emission[center], V3(3, 0, 0))
        XCTAssertEqual(frame.motion[center], .zero)
        let coverage = frame.coverage(of: "panel")
        XCTAssertEqual(coverage[center], 1)
        XCTAssertEqual(coverage[0], 0)
        // The panel spans ±1 m at 4 m: its edge falls inside pixels, not on boundaries.
        XCTAssertTrue(coverage.contains { $0 > 0.1 && $0 < 0.9 })
        XCTAssertEqual(coverage.reduce(0, +), Float(32 * 32) * pow(2 / (8 * tanf(0.5)), 2), accuracy: 8)

        // The entity moved 0.5 m right since the previous tick; the camera turned slightly.
        var before = quad(material: Material(), at: V3(-0.5, 0, -4), size: 1)
        before.object = draw.object
        var turned = camera
        turned.yaw = 0.01
        let previous = RenderScene(camera: turned, draws: [before], sunColor: .zero, fogDensity: 0)
        let moving = tracer.render(scene, previous: previous, width: 32, height: 32, passes: [.motion])
        let pixelsPerMeter = 16 / (4 * tanf(0.5))
        XCTAssertGreaterThan(moving.motion[center].x, 0.5 * pixelsPerMeter)
        XCTAssertEqual(moving.motion[center].y, 0, accuracy: 0.05)
        // Positive yaw turns right, so the turn back to 0 slides the sky right.
        XCTAssertGreaterThan(moving.motion[0].x, 0.1)
        XCTAssertGreaterThan(moving.motion[center].x, moving.motion[0].x)
        var layers = ImageLayers(width: 32, height: 32)
        frame.write(into: &layers)
        XCTAssertEqual(Set(layers.channels.keys), Set(RenderPass.allCases.flatMap(\.channels)))
        XCTAssertEqual(layers.attributes["cryptomatte/\(ObjectMatte.key)/manifest"], ObjectMatte.manifest(["panel"]))
    }

    func testSequencesIntegrateShutterResumeAndWritePassFiles() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "runner", position: D3(-1, 0.5, -4), velocity: D3(3, 0, 0)))
        var item = RenderJobItem(output: "frames/run.####.exr")
        (item.width, item.height, item.fps, item.shutter, item.ticks) = (24, 16, 30, 180, 8)
        (item.renderer, item.samples, item.bounces) = (.cpuPath, 2, 1)
        (item.passes, item.passFiles, item.compression) = ([.depth, .motion, .object], true, .rle)
        let plan = try item.plan()
        func run(_ game: Game) throws -> RenderItemReport {
            let (copy, ticks) = try RenderSequence.prepare(plan, base: root, game: game.fork())
            return try RenderSequence.run(plan, game: copy, ticks: ticks, base: root, renderer: FrameRenderer.portable(plan))
        }
        var events = [RenderProgress]()
        let (copy, ticks) = try RenderSequence.prepare(plan, base: root, game: game.fork())
        let report = try RenderSequence.run(plan, game: copy, ticks: ticks, base: root,
                                            renderer: FrameRenderer.portable(plan)) { events.append($0) }
        XCTAssertEqual(report.frames, 4)
        XCTAssertEqual(report.written, 4)
        XCTAssertEqual(report.integratedFrames, 4)
        XCTAssertEqual(report.samples, 2)
        XCTAssertEqual(events.map(\.frame), [0, 1, 2, 3])
        let frames = root.appendingPathComponent("frames")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: frames.path).filter { $0 != ".meridian-resume" }.sorted(), [
            "run.0001.exr", "run.0002.exr", "run.0003.exr", "run.0004.exr",
            "run.depth.0001.exr", "run.depth.0002.exr", "run.depth.0003.exr", "run.depth.0004.exr",
            "run.motion.0001.exr", "run.motion.0002.exr", "run.motion.0003.exr", "run.motion.0004.exr",
            "run.object.0001.exr", "run.object.0002.exr", "run.object.0003.exr", "run.object.0004.exr"
        ])
        let third = frames.appendingPathComponent("run.0003.exr")
        let original = try Data(contentsOf: third)
        let layers = try ImageLayers(exr: original)
        XCTAssertEqual(layers.width, 24)
        XCTAssertTrue(layers.channels["R"]!.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(layers.channels["G"]!.reduce(0, +), 0)
        XCTAssertGreaterThan(layers.channels["motion.u"]!.max()!, 0.1, "the runner moves right by 5 cm a tick")
        XCTAssertTrue(layers.channels["CryptoObject00.R"]!.contains(Float(bitPattern: ObjectMatte.id("runner"))))
        XCTAssertEqual(try ImageLayers(exr: Data(contentsOf: frames.appendingPathComponent("run.depth.0003.exr"))).channels.keys.sorted(), ["Z"])

        // A missing and a truncated frame are re-rendered bit for bit; complete frames are kept.
        try FileManager.default.removeItem(at: third)
        let second = frames.appendingPathComponent("run.0002.exr")
        let kept = try Data(contentsOf: second)
        try kept.prefix(40).write(to: frames.appendingPathComponent("run.motion.0002.exr"))
        let resumed = try run(game)
        XCTAssertEqual(resumed.written, 2)
        XCTAssertEqual(resumed.skipped, 2)
        XCTAssertEqual(try Data(contentsOf: third), original)
        XCTAssertEqual(try Data(contentsOf: second), kept)
        var strict = item
        strict.resume = false
        XCTAssertThrowsError(try RenderSequence.run(strict.plan(), game: game.fork(), ticks: 8, base: root,
                                                    renderer: FrameRenderer.portable(plan)))

        var stills = item
        (stills.output, stills.passes, stills.passFiles, stills.compression, stills.shutter) = ("png/run.##.png", [.albedo], nil, nil, nil)
        stills.transform = .filmicRec709
        let pngPlan = try stills.plan()
        let (pngGame, pngTicks) = try RenderSequence.prepare(pngPlan, base: root, game: game.fork())
        let pngReport = try RenderSequence.run(pngPlan, game: pngGame, ticks: pngTicks, base: root,
                                               renderer: FrameRenderer.portable(pngPlan))
        XCTAssertEqual(pngReport.integratedFrames, 0)
        XCTAssertTrue(FrameFile.isComplete(root.appendingPathComponent("png/run.01.png")))
        XCTAssertTrue(FrameFile.isComplete(root.appendingPathComponent("png/run.albedo.04.exr")))
        XCTAssertFalse(FrameFile.isComplete(root.appendingPathComponent("png/run.05.png")))
    }

    private func quad(material: Material, at offset: V3 = V3(0, 0, -3), size: Float = 2) -> Draw {
        let vertices = [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)].map {
            Vertex(position: V3($0.x, $0.y, 0), normal: V3(0, 0, 1), uv: ($0 + 1) * 0.5)
        }
        return Draw(mesh: Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3]), material: material,
                    offset: offset, scale: V3(repeating: size))
    }
}
