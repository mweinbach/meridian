import Foundation
import XCTest
@testable import Meridian

final class SimulationRenderTests: XCTestCase {
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-render-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func item(_ output: String, _ edit: (inout RenderJobItem) -> Void = { _ in }) -> RenderJobItem {
        var item = RenderJobItem(output: output)
        item.sequence = "take"
        item.ticks = 30
        item.width = 64
        item.height = 36
        item.renderer = .software
        edit(&item)
        return item
    }

    /// Render an item against a fresh copy of `scene`, as a job would.
    @discardableResult
    func render(_ item: RenderJobItem, scene: Game, base: URL, renderer: FrameRenderer? = nil) throws -> RenderItemReport {
        let plan = try item.plan()
        let (game, ticks) = try RenderSequence.prepare(plan, base: base, game: try scene.fork())
        return try RenderSequence.run(plan, game: game, ticks: ticks, base: base, renderer: renderer ?? FrameRenderer.portable(plan))
    }

    func frames(_ base: URL, _ prefix: String) throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: base.path).filter { $0.hasPrefix(prefix + ".") }
        return Dictionary(uniqueKeysWithValues: try names.map { name in
            (String(name.dropFirst(prefix.count)), try Data(contentsOf: base.appendingPathComponent(name)))
        })
    }

    func testCachedFramesRenderExactlyLikeSteppedFrames() throws {
        let scene = try CacheStage.workshop(ocean: false), base = try folder()
        try render(item("legacy.####.exr"), scene: scene, base: base)
        try render(item("stepped.####.exr") { $0.subTick = .nearest; $0.frameRange = [1, 9] }, scene: scene, base: base)
        let cached = try render(item("cached.####.exr") { $0.cache = "take.mcache"; $0.bake = true }, scene: scene, base: base)
        XCTAssertEqual(cached.frames, 15)
        let legacy = try frames(base, "legacy"), stepped = try frames(base, "stepped"), fromCache = try frames(base, "cached")
        XCTAssertEqual(legacy.count, 15)
        XCTAssertEqual(fromCache, legacy, "a cached render must equal the stepped render, byte for byte")
        XCTAssertEqual(stepped.count, 9)
        for (name, data) in stepped { XCTAssertEqual(data, legacy[name], name) }

        // Blurred, between ticks: cache and stepping blend the same states.
        let blur: (inout RenderJobItem) -> Void = { $0.fps = 24; $0.shutter = 180; $0.shutterSamples = 5 }
        try render(item("steppedBlur.####.exr", blur), scene: scene, base: base)
        let report = try render(item("cachedBlur.####.exr") { blur(&$0); $0.cache = "take.mcache" }, scene: scene, base: base)
        XCTAssertEqual(report.frames, 12)
        XCTAssertEqual(report.integratedFrames, 12)
        XCTAssertEqual(report.renderedPoses, 60)
        XCTAssertEqual(try frames(base, "cachedBlur"), try frames(base, "steppedBlur"))
        XCTAssertNotEqual(try frames(base, "cachedBlur")[".0005.exr"], legacy[".0005.exr"])
    }

    func testCachedFramesRenderInAnyOrderAndAlone() throws {
        let scene = try CacheStage.workshop(ocean: false), base = try folder()
        let blur: (inout RenderJobItem) -> Void = {
            $0.cache = "take.mcache"; $0.bake = true; $0.fps = 24; $0.shutter = 90; $0.shutterSamples = 3; $0.subTick = .velocity
        }
        try render(item("whole.####.png", blur), scene: scene, base: base)
        // Two "processes", each with its own scene, render disjoint ranges out of order.
        for range in [[9, 12], [2, 4]] {
            let other = try CacheStage.workshop(ocean: false)
            let report = try render(item("parts.####.png") { blur(&$0); $0.frameRange = range }, scene: other, base: base)
            XCTAssertEqual(report.frames, range[1] - range[0] + 1)
        }
        let whole = try frames(base, "whole"), parts = try frames(base, "parts")
        XCTAssertEqual(parts.count, 7)
        for (name, data) in parts { XCTAssertEqual(data, whole[name], name) }
        // A single frame re-rendered alone matches.
        try FileManager.default.removeItem(at: base.appendingPathComponent("parts.0010.png"))
        let one = try render(item("parts.####.png") { blur(&$0); $0.frameRange = [9, 12] }, scene: scene, base: base)
        XCTAssertEqual([one.written, one.skipped], [1, 3])
        XCTAssertEqual(try frames(base, "parts")[".0010.png"], whole[".0010.png"])
    }

    func testPathTracerSplitsSamplesAcrossTimeStrataAndMatchesFromCache() throws {
        let scene = try CacheStage.workshop(ocean: false), base = try folder()
        let traced: (inout RenderJobItem) -> Void = {
            $0.renderer = .cpuPath; $0.samples = 8; $0.bounces = 1; $0.width = 32; $0.height = 18
            $0.fps = 24; $0.shutter = 180; $0.shutterSamples = 4; $0.frameRange = [3, 4]; $0.shutterCurve = .triangle
        }
        let stepped = try render(item("ray.####.exr", traced), scene: scene, base: base)
        XCTAssertEqual(stepped.samples, 8)
        XCTAssertEqual(stepped.renderedPoses, 8)
        try render(item("rayCached.####.exr") { traced(&$0); $0.cache = "take.mcache"; $0.bake = true }, scene: scene, base: base)
        XCTAssertEqual(try frames(base, "ray"), try frames(base, "rayCached"))
    }

    func testEditClipsStartFromTheCacheAndMatchStepping() throws {
        let scene = try CacheStage.workshop(ocean: false), base = try folder()
        try scene.setEdit(Edit(clips: [EditClip(sequence: "take", start: 50, end: 62), EditClip(sequence: "take", start: 90, end: 100)]),
                          named: "cut")
        func edit(_ output: String, _ change: (inout RenderJobItem) -> Void = { _ in }) -> RenderJobItem {
            var item = RenderJobItem(output: output)
            (item.edit, item.width, item.height, item.renderer) = ("cut", 64, 36, .software)
            change(&item)
            return item
        }
        func run(_ item: RenderJobItem) throws -> RenderItemReport {
            try RenderSequence.render(try item.plan(), base: base, live: scene, renderer: FrameRenderer.portable(item.plan()))
        }
        _ = try run(edit("stepped.####.exr"))
        let player = try RenderEdit.player(try edit("x.####.exr").plan(), game: scene)
        XCTAssertTrue(player.caches.isEmpty)
        _ = try run(edit("cached.####.exr") { $0.cache = "{sequence}.mcache"; $0.bake = true })
        XCTAssertEqual(SimulationCache.status(of: base.appendingPathComponent("take.mcache"), scene: scene, source: .init(sequence: "take")),
                       .ready(frames: 100, finished: true))
        let stepped = try frames(base, "stepped")
        XCTAssertEqual(stepped.count, 11)
        XCTAssertEqual(try frames(base, "cached"), stepped)
    }

    func testShutterTimesAreExactStratifiedAndRepeatable() {
        let sampler = ShutterSampler(fps: 24, degrees: 180, samples: 4)
        XCTAssertEqual((0..<5).map(sampler.open), [0, 2.5, 5, 7.5, 10])
        XCTAssertEqual(ShutterSampler(fps: 25, degrees: 0, samples: 1).open(7), 16.8)
        XCTAssertEqual(ShutterSampler(fps: 30, degrees: 0, samples: 1).open(7), 14)
        let times = sampler.times(3)
        XCTAssertEqual(times, sampler.times(3))
        XCTAssertNotEqual(times.map { $0 - 7.5 }, sampler.times(5).map { $0 - 12.5 })
        for (i, t) in times.enumerated() {
            // One sample in each quarter of the 1.25-tick exposure.
            XCTAssertGreaterThanOrEqual(t, 7.5 + 1.25 * Double(i) / 4)
            XCTAssertLessThan(t, 7.5 + 1.25 * Double(i + 1) / 4)
        }
        for curve in ShutterCurve.allCases {
            let warped = stride(from: 0.0, through: 1, by: 0.05).map(curve.warp)
            XCTAssertEqual(warped.first!, 0, accuracy: 1e-9)
            XCTAssertEqual(warped.last!, 1, accuracy: 1e-9)
            XCTAssertEqual(curve.warp(0.5), 0.5, accuracy: 1e-9)
            XCTAssertEqual(warped, warped.sorted())
        }
        // Triangle and cosine gather samples toward the middle of the exposure.
        XCTAssertGreaterThan(ShutterCurve.triangle.warp(0.1), 0.1)
        XCTAssertGreaterThan(ShutterCurve.cosine.warp(0.1), ShutterCurve.triangle.warp(0.1))
        XCTAssertEqual(ShutterSampler(fps: 24, degrees: 0, samples: 8).times(2), [5])
    }

    /// A camera cut between ticks 33 and 34: no exposure may hold a time from the other side.
    func testASequenceShutterClosesOnTheLastTickBeforeACut() throws {
        let game = Game(terrain: false)
        try game.setCutscene(Cutscene(duration: 60, cameras: [
            CameraKey(tick: 0, position: D3(0, 2, 7), interpolation: .cut), CameraKey(tick: 34, position: D3(5, 2, 0), yaw: 1)]), named: "take")
        func times(_ frame: Int, _ change: (inout RenderJobItem) -> Void = { _ in }) throws -> [Double] {
            let plan = try item("a.####.exr") { $0.ticks = 60; $0.fps = 24; $0.shutter = 180; $0.shutterSamples = 8; change(&$0) }.plan()
            return RenderTimed.times(plan, game: game, ticks: 60, frame: frame)
        }
        // Frame 13 opens at 32.5 and would close at 33.75, in the half tick nearer the new shot.
        let last = try times(13)
        XCTAssertEqual(last.count, 8)
        XCTAssertTrue(last.allSatisfy { (32.5...33).contains($0) }, "\(last)")
        XCTAssertTrue(try times(12).allSatisfy { (30..<31.25).contains($0) })
        XCTAssertTrue(try times(14).allSatisfy { (35..<36.25).contains($0) })
        XCTAssertTrue(try times(13) { $0.shutter = 360 }.allSatisfy { (32.5...33).contains($0) })
        // A frame that opens between the two sides is one sharp picture of the nearer side.
        XCTAssertEqual(try times(14) { $0.fps = 25 }, [34])
        XCTAssertEqual(try times(7) { $0.fps = 30; $0.ticks = 60; $0.shutter = 0; $0.shutterSamples = 1; $0.subTick = .blend }, [14])
    }

    func testVelocitySubTicksTurnFastSpinnersTheRightWay() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        var spinner = Entity(id: "spinner", position: D3(0, 5, 0), body: Body(mass: 1, gravity: 0))
        spinner.body?.angularVelocity = V3(0, 240, 0) // Four radians a tick: more than half a turn.
        spinner.velocity = D3(6, 0, 0)
        try game.upsert(spinner)
        let a = try game.simulationColumns()
        let before = try XCTUnwrap(game.entities["spinner"])
        game.step()
        let b = try game.simulationColumns(), after = try XCTUnwrap(game.entities["spinner"])
        let view = try game.fork()
        func spin(_ columns: SimulationColumns) throws -> (Quaternion, D3) {
            try view.restoreSimulation(columns, blended: true)
            let e = try XCTUnwrap(view.entities["spinner"])
            let q = try XCTUnwrap(e.orientation)
            // Renderers read the angles; they must show the same turn.
            let shown = Quaternion(pitch: Double(e.pitch ?? 0), yaw: Double(e.yaw), roll: Double(e.roll ?? 0))
            XCTAssertLessThan(abs(abs(shown.x * q.x + shown.y * q.y + shown.z * q.z + shown.w * q.w) - 1), 1e-5)
            return (q, e.position)
        }
        let w = D3(try XCTUnwrap(after.body?.angularVelocity))
        let start = before.orientation ?? .identity
        let expected = start.turned(by: w * (0.5 * Game.timeStep))
        let (fast, position) = try spin(SimulationBlend.blend(a, b, 0.5, velocity: true))
        let (short, _) = try spin(SimulationBlend.blend(a, b, 0.5))
        func angle(_ p: Quaternion, _ q: Quaternion) -> Double { 2 * acos(min(1, abs(p.x * q.x + p.y * q.y + p.z * q.z + p.w * q.w))) }
        XCTAssertLessThan(angle(fast, expected), 0.05)
        XCTAssertGreaterThan(angle(short, expected), 1, "slerp takes the short way round")
        XCTAssertEqual(position.x, (before.position.x + after.position.x) / 2, accuracy: 1e-6)
    }

    /// A blend past the midpoint keeps the later tick's counters; the camera
    /// must still sit at the exact time, not a tick ahead of it.
    func testSubTickCamerasMoveSmoothlyThroughAWhip() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "box", position: D3(0, 2, 0), body: Body(mass: 1, gravity: 0)))
        try game.setCutscene(Cutscene(duration: 24, cameras: [
            CameraKey(tick: 0, position: D3(0, 2, 7), yaw: 0, pitch: 0, interpolation: .linear),
            CameraKey(tick: 20, position: D3(0, 2, 7), yaw: -2, pitch: 0)]), named: "whip")
        try game.playCutscene("whip")
        for mode in [SubTickMode.blend, .velocity] {
            let source = SteppedTimeSource(try game.fork(), ticks: 24, mode: mode)
            for t in stride(from: 4.0, through: 8.0, by: 0.125) {
                let yaw = Double(try source.present(at: t).viewCamera.yaw)
                XCTAssertEqual(yaw, -0.1 * t, accuracy: 1e-5, "\(mode) at \(t)")
            }
        }
    }

    func testTimingFieldsAreValidated() {
        func error(_ edit: (inout RenderJobItem) -> Void) -> String? {
            var item = RenderJobItem(output: "out/a.####.exr")
            item.sequence = "take"
            edit(&item)
            do { _ = try item.plan(); return nil } catch { return (error as? RenderJobError)?.message ?? "\(error)" }
        }
        XCTAssertNil(error { $0.fps = 24; $0.shutter = 45; $0.shutterSamples = 4 })
        XCTAssertNotNil(error { $0.fps = 24; $0.shutter = 45 }, "a short shutter needs sub-tick sampling")
        XCTAssertEqual(error { $0.shutterSamples = 65 }, "shutterSamples must be 1...64")
        XCTAssertEqual(error { $0.shutterSamples = 4 }, "shutterSamples above 1 need a shutter above 0°")
        XCTAssertEqual(error { $0.shutterCurve = .cosine }, "shutterCurve needs shutterSamples")
        XCTAssertEqual(error { $0.frameRange = [5, 2] }, "frameRange is [first, last] with first ≤ last")
        XCTAssertEqual(error { $0.frameRange = [0, 2] }, "frameRange starts before firstFrame")
        XCTAssertEqual(error { $0.cache = "take.bin" }, "cache must end in .mcache")
        XCTAssertEqual(error { $0.bake = true }, "bake needs a cache")
        XCTAssertEqual(error { $0.sequence = nil; $0.edit = "cut"; $0.cache = "c.mcache" },
                       "an edit's cache names one file per sequence with {sequence}")
        XCTAssertNil(error { $0.sequence = nil; $0.edit = "cut"; $0.subTick = .blend })
        XCTAssertEqual(error { $0.animatic = true; $0.subTick = .blend },
                       "sub-tick sampling renders a sequence, a shot or an edit; animatics and contact sheets hold whole ticks")
        let json = #"{"items":[{"output":"a.####.exr","sequence":"take","shutterSampels":4}]}"#
        XCTAssertThrowsError(try JSONDecoder().decode(RenderJob.self, from: Data(json.utf8)))
    }
}

/// Writes the motion-blur comparison stage: MERIDIAN_BLUR_STAGE=/path/blur.scene.json.
final class BlurStageTests: XCTestCase {
    func testWriteBlurStage() throws {
        guard let path = ProcessInfo.processInfo.environment["MERIDIAN_BLUR_STAGE"] else {
            throw XCTSkip("Set MERIDIAN_BLUR_STAGE to write the blur stage")
        }
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        for i in -6...6 {
            try game.upsert(Entity(id: "post\(i + 6)", position: D3(Double(i) * 1.5, 1.5, -6), scale: V3(0.25, 3, 0.25), solid: true))
        }
        // A propeller at 60 rad/s (one radian a tick) and one at 240 rad/s (four radians a tick).
        for (name, x, spin) in [("prop", -2.2, Float(60)), ("rotor", 2.2, Float(240))] {
            var blade = Entity(id: name, position: D3(x, 2, 0), scale: V3(2.6, 0.22, 0.12), body: Body(mass: 1, gravity: 0))
            blade.body?.angularVelocity = V3(0, 0, spin)
            try game.upsert(blade)
        }
        // Hold, whip right through 1.2 rad in six ticks, hold.
        try game.setCutscene(Cutscene(duration: 72, cameras: [
            CameraKey(tick: 0, position: D3(0, 2, 7), yaw: 0, pitch: -0.05, interpolation: .linear),
            CameraKey(tick: 36, position: D3(0, 2, 7), yaw: 0, pitch: -0.05, interpolation: .linear),
            CameraKey(tick: 42, position: D3(0, 2, 7), yaw: -1.2, pitch: -0.05, interpolation: .linear),
            CameraKey(tick: 71, position: D3(0, 2, 7), yaw: -1.2, pitch: -0.05)]), named: "whip")
        try game.save().write(to: URL(fileURLWithPath: path))
    }
}
