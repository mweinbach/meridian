import Foundation
import XCTest
@testable import Meridian

final class EditPassTests: XCTestCase {
    private let center = 9 * 32 + 16

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Two shots looking down the same axis. Each shot hides the other's cube.
    /// Tick 4 opens a four-tick dissolve. The far shot has one extra display stop.
    private func stage(grade: CompositeStack? = nil) throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "near", mesh: "cube", position: D3(0, 1, -3), scale: V3(repeating: 2)))
        try game.upsert(Entity(id: "far", mesh: "cube", position: D3(0, 1, -8), scale: V3(repeating: 2)))
        var scene = Cutscene(duration: 24, cameras: [CameraKey(tick: 0, position: D3(0, 1, 0))])
        var a = Shot(name: "A", start: 0, end: 12), b = Shot(name: "B", start: 12, end: 24)
        a.hide = ["far"]
        b.hide = ["near"]
        b.exposure = 1
        scene.shots = [a, b]
        try game.setCutscene(scene, named: "scene")
        var outgoing = EditClip(sequence: "scene", shot: "A"), incoming = EditClip(sequence: "scene", shot: "B")
        outgoing.trimEnd = 8
        incoming.dissolve = 4
        try game.setEdit(Edit(clips: [outgoing, incoming], grade: grade), named: "cut")
        return game
    }

    private var probe: FrameRenderer {
        FrameRenderer(name: "neutral", indirect: false) { _, settings, _ in
            HDRFrame(width: settings.renderWidth, height: settings.renderHeight,
                     pixels: Array(repeating: V3(repeating: 0.25), count: settings.renderWidth * settings.renderHeight))
        }
    }

    private func job(_ output: String) -> RenderJobItem {
        var job = RenderJobItem(output: output)
        job.edit = "cut"
        job.width = 32
        job.height = 18
        job.renderer = .software
        job.fps = 30
        job.frameRange = [3, 3]
        job.passes = [.depth, .normal, .object]
        job.matteSamples = 1
        return job
    }

    private func check(_ image: ImageLayers, far: Float, file: StaticString = #filePath, line: UInt = #line) throws {
        let result = try image.extractCompositeInputs()
        XCTAssertEqual(result.passes.coverage(of: "near")[center], 1 - far, accuracy: 0.0001, file: file, line: line)
        XCTAssertEqual(result.passes.coverage(of: "far")[center], far, accuracy: 0.0001, file: file, line: line)
        XCTAssertEqual(result.passes.depth[center], 2, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(result.frame.pixels[center].x, 0.25 * (1 + far), accuracy: 0.001, file: file, line: line)
        XCTAssertNotNil(image.channels["N.Z"], file: file, line: line)
        let manifest = try XCTUnwrap(image.attributes["cryptomatte/" + ObjectMatte.key + "/manifest"])
        XCTAssertTrue(manifest.contains("\"near\"") && manifest.contains("\"far\""), file: file, line: line)
    }

    private func read(_ name: String, in root: URL) throws -> ImageLayers {
        try ImageLayers(exr: Data(contentsOf: root.appendingPathComponent(name)))
    }

    private func streamedStage() throws -> Game {
        let game = try stage()
        var marker = Entity(id: "marker", position: D3(0, 1, -1), scale: V3(repeating: 0.5))
        marker.streamed = true
        try game.upsert(marker)
        try game.setWorldStreaming(WorldStreaming())
        return game
    }

    func testFirstOfflineEditFrameKeepsStreamedPropInObjectPass() throws {
        let root = try folder(), game = try streamedStage()
        var item = job("streamed.####.exr")
        item.frameRange = [1, 1]
        let plan = try item.plan()

        let preview = try EditPlayer(game, edit: "cut")
        _ = try preview.picture(probe, settings: plan.settings, display: true, fresh: false)
        XCTAssertEqual(try preview.game(clip: 0).worldPager?.manifest.cells.count, 1)

        let export = try EditPlayer(game, edit: "cut")
        _ = try RenderEdit.run(plan, player: export, game: game, base: root, renderer: probe)
        let passes = try read("streamed.0001.exr", in: root).extractCompositeInputs().passes
        XCTAssertEqual(passes.coverage(of: "marker")[center], 1)
        XCTAssertEqual(passes.depth[center], 0.75, accuracy: 0.01)
    }

    #if os(macOS)
    @MainActor func testMovieUsesAuthoredGeometryAcrossDissolve() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie encoding requires macOS 26") }
        let root = try folder(), game = try streamedStage()
        let player = try EditPlayer(game, edit: "cut")
        let software = try FrameRenderer.portable(.software, samples: 1, bounces: 1)
        let frames = FrameRenderer(name: "streaming", indirect: false) { scene, settings, seed in
            XCTAssertNil(scene.worldFrame)
            XCTAssertTrue(scene.allDraws.contains { $0.object == ObjectMatte.id("marker") })
            return try software.render(scene, settings, seed)
        }
        let report = try await AppleEditMovie.export(player, base: game, to: root.appendingPathComponent("cut.mov"),
                                                    frames: frames, settings: RenderSettings(width: 32, height: 18),
                                                    fps: 30, audio: false)
        XCTAssertEqual(report.frames, player.duration / 2)
    }
    #endif

    func testPreviewAndSteppedShutterMixMasksAndWriteLayeredEXR() throws {
        let root = try folder()
        let far = CompositeMask(objects: ["far"], depth: CompositeDepthMask(near: 4, far: 6))
        let master = CompositeStack(layers: [CompositeLayer(mask: far, kind: .exposure(ExposureGrade(stops: 1)))])
        let game = try stage(grade: master)
        var item = job("cut.####.exr")
        item.passFiles = true
        item.shutter = 360
        let plan = try item.plan()
        let player = try EditPlayer(game, edit: "cut")
        for _ in 0..<4 { player.skip() }
        let preview = try player.picture(probe, settings: plan.settings, display: false)
        XCTAssertEqual(preview.pixels[center].x, 0.25 * 1.125, accuracy: 0.0001)
        let display = try player.picture(probe, settings: plan.settings, display: true)
        XCTAssertEqual(display.pixels[center].x, 0.25 * 1.125 * 1.125, accuracy: 0.0001)

        let report = try RenderSequence.render(plan, base: root, live: game, renderer: probe)
        XCTAssertEqual(report.passes, plan.passes)
        XCTAssertEqual(report.integratedFrames, 1)
        // Ticks 4, 5, 6 with shutter weights 1/2, 1, 1/2. First pose alone would give 1/8.
        try check(read("cut.0003.exr", in: root), far: 0.375)
        let objects = try read("cut.object.0003.exr", in: root)
        XCTAssertEqual(Set(objects.channels.keys), Set(RenderPass.object.channels))
        XCTAssertEqual(try XCTUnwrap(objects.channels[ObjectMatte.layer + "00.A"])[center], 0.375, accuracy: 0.0001)
        XCTAssertEqual(try read("cut.depth.0003.exr", in: root).channels.keys.sorted(), ["Z"])
    }

    func testTimedDissolveIntegratesEverySampleAndKeepsGradeOnlyChannelsPrivate() throws {
        let root = try folder()
        let game = try stage()
        var item = job("timed.####.exr")
        item.shutter = 360
        item.shutterSamples = 4
        item.subTick = .blend
        item.matteSamples = nil
        item.passSamples = 16
        item.grade = CompositeStack(layers: [
            CompositeLayer(mask: CompositeMask(objects: ["far"]), kind: .exposure(ExposureGrade(stops: 1)))
        ])
        let plan = try item.plan()
        let times = try TimedEdit(plan, game: game, base: root).times(frame: 2)
        let share = Float(times.map { ($0 - 4 + 0.5) / 4 }.reduce(0, +) / Double(times.count))
        XCTAssertEqual(times.count, 4)
        XCTAssertGreaterThan(share, 0.375)
        XCTAssertLessThan(share, 0.625)
        let report = try RenderSequence.render(plan, base: root, live: game, renderer: probe)
        XCTAssertEqual(report.passes, plan.passes)
        XCTAssertEqual(report.renderedPoses, 8)
        try check(read("timed.0003.exr", in: root), far: share)

        item.output = "private.####.exr"
        item.passes = [.normal]
        let onlyNormal = try item.plan()
        _ = try RenderSequence.render(onlyNormal, base: root, live: game, renderer: probe)
        let saved = try read("private.0003.exr", in: root)
        XCTAssertEqual(Set(saved.channels.keys), Set(["R", "G", "B"] + RenderPass.normal.channels))
        XCTAssertEqual(try XCTUnwrap(saved.channels["R"])[center], 0.25 * (1 + share), accuracy: 0.001)
    }

    func testIndependentTrackPassesFollowPositionScaleAndOcclusion() throws {
        let root = try folder(), game = try stage()
        let bottom = EditClip(sequence: "scene", shot: "A")
        let upper = EditClip(sequence: "scene", shot: "B")
        let master = CompositeStack(layers: [
            CompositeLayer(mask: CompositeMask(objects: ["far"], depth: .init(near: 4, far: 6)),
                           kind: .exposure(.init(stops: 1)))
        ])
        let inset = EditVideoClip(clip: upper, at: 0, position: [0.625, 0.5], scale: 0.5)
        try game.setEdit(Edit(clips: [bottom], grade: master, videoTracks: [inset]), named: "cut")
        let inside = center + 4, outside = center - 6
        let player = try EditPlayer(game, edit: "cut")
        let settings = try RenderSettings(width: 32, height: 18)
        let preview = try player.picture(probe, settings: settings, display: false)
        XCTAssertEqual(preview.pixels[inside].x, 0.5, accuracy: 0.001)
        XCTAssertEqual(preview.pixels[center].x, 0.25, accuracy: 0.001)
        for timed in [false, true] {
            let name = timed ? "timed" : "stepped"
            var item = job(name + ".####.exr")
            if timed { item.shutterSamples = 2; item.shutter = 180 }
            _ = try RenderSequence.render(item.plan(), base: root, live: game, renderer: probe)
            let result = try read(name + ".0003.exr", in: root).extractCompositeInputs()
            let far = result.passes.coverage(of: "far"), near = result.passes.coverage(of: "near")
            XCTAssertEqual(far[inside], 1)
            XCTAssertEqual(near[inside], 0)
            XCTAssertEqual(result.passes.depth[inside], 7, accuracy: 0.01)
            XCTAssertEqual(result.frame.pixels[inside].x, 0.5, accuracy: 0.001)
            XCTAssertEqual(far[center], 0)
            XCTAssertEqual(near[center], 0)
            XCTAssertEqual(result.passes.depth[center], PassFrame.background)
            XCTAssertEqual(near[outside], 1)
            XCTAssertEqual(result.passes.depth[outside], 2, accuracy: 0.01)
        }
    }

    func testIndependentTrackOpacityAttenuatesUnderlyingPasses() throws {
        let root = try folder(), game = try stage()
        let bottom = EditClip(sequence: "scene", shot: "A")
        let upper = EditClip(sequence: "scene", shot: "B")
        for opacity: Float in [1, 0.25] {
            let video = EditVideoClip(clip: upper, at: 0, opacity: opacity)
            try game.setEdit(Edit(clips: [bottom], videoTracks: [video]), named: "cut")
            let item = job("over.####.exr")
            _ = try RenderSequence.render(item.plan(), base: root, live: game, renderer: probe)
            let result = try read("over.0003.exr", in: root).extractCompositeInputs()
            XCTAssertEqual(result.passes.coverage(of: "near")[center], 1 - opacity)
            XCTAssertEqual(result.passes.coverage(of: "far")[center], opacity)
            XCTAssertEqual(result.passes.depth[center], opacity == 1 ? 7 : 2, accuracy: 0.01)
        }
    }

    func testTrackMotionAndLightingUseVisiblePicturePixels() throws {
        var base = PassFrame(width: 4, height: 2)
        base.depth = Array(repeating: 8, count: 8)
        base.motion = Array(repeating: V2(1, 0), count: 8)
        base.albedo = Array(repeating: V3(repeating: 1), count: 8)
        var top = base
        top.depth = Array(repeating: 3, count: 8)
        top.motion = Array(repeating: V2(4, -2), count: 8)
        top.albedo = (0..<8).map { V3(Float($0), 0, 0) }
        let inset = EditVideoClip(clip: EditClip(sequence: "inset"), at: 0, position: [0.75, 0.25], scale: 0.5)
        let film = EditVideoClip(clip: EditClip(video: "plate"), at: 0, track: 2)
        var exposure = EditPassExposure(master: nil, requested: [.albedo, .motion, .depth])
        exposure.add([.init(base, 1), .init(top, 0.5, track: inset), .init(nil, 0.5, track: film)], weight: 1)
        let result = try XCTUnwrap(exposure.finish())
        XCTAssertEqual(result.albedo[0], V3(repeating: 0.5))
        // Inset pixels 2 and 3 sample source pixels 5 and 7. The movie covers half of each.
        XCTAssertEqual(result.albedo[2], V3(1.5, 0.25, 0.25))
        XCTAssertEqual(result.albedo[3], V3(2, 0.25, 0.25))
        XCTAssertEqual(result.motion[2], V2(2, -1))
        XCTAssertEqual(result.motion[0], V2(1, 0))
        XCTAssertEqual(result.depth, [8, 8, 3, 3, 8, 8, 8, 8])
    }

    func testMaskIntersectionUsesMatchingSourceAndTheWholeShutter() throws {
        let settings = try RenderSettings(width: 16, height: 16)
        let input = HDRFrame(width: 16, height: 16, pixels: Array(repeating: V3(repeating: 1), count: 256))
        func plane(_ name: String, z: Float) -> PassFrame {
            var data = PassFrame(width: 16, height: 16)
            data.depth = Array(repeating: z, count: 256)
            data.matte = Array(repeating: (0, 0), count: 256 * PassFrame.matteRanks)
            for i in 0..<256 { data.matte[i * PassFrame.matteRanks] = (ObjectMatte.id(name), 1) }
            return data
        }
        let a = plane("hero", z: 1), b = plane("other", z: 9)
        let ramp = CompositeDepthMask(near: 3, far: 7)
        for (mask, expected) in [(CompositeMask(objects: ["hero"]), Float(1.25)),
                                 (CompositeMask(depth: ramp), 1.75),
                                 (CompositeMask(objects: ["hero"], depth: ramp), 1)] {
            let grade = CompositeStack(layers: [CompositeLayer(mask: mask, kind: .exposure(ExposureGrade(stops: 1)))])
            var frame = EditPassExposure(master: grade)
            frame.add([.init(a, 0.5), .init(b, 0.5)], weight: 1)
            frame.add([.init(b, 1)], weight: 1)
            XCTAssertNil(frame.finish())
            let result = try frame.grade(input, settings: settings, frameIndex: 0, assetRoot: nil)
            XCTAssertEqual(result.pixels[0].x, expected, accuracy: 0.00001)
        }
    }

    func testCoverageMergesIDsBeforeRankingAndGeometryStaysOnOneSurface() throws {
        var data = EditPassExposure(master: nil, requested: [.object, .position, .normal, .depth, .albedo])
        func sample(_ id: UInt32, _ depth: Float) -> PassFrame {
            var p = PassFrame(width: 1, height: 1)
            p.depth = [depth]
            p.position = [V3(0, 0, -depth)]
            p.normal = [depth < 5 ? V3(0, 0, 1) : V3(1, 0, 0)]
            p.albedo = [V3(repeating: depth)]
            p.matte = [(id, 1), (0, 0), (0, 0), (0, 0)]
            return p
        }
        for id: UInt32 in [4, 2, 3, 1, 7, 7] {
            data.add([.init(sample(id, id == 7 ? 2 : 8), 0.75)], weight: 1)
        }
        let result = try XCTUnwrap(data.finish())
        XCTAssertEqual(result.matte.map(\.id), [7, 1, 2, 3])
        XCTAssertEqual(result.matte[0].coverage, 0.25, accuracy: 0.00001)
        XCTAssertEqual(result.albedo[0].x, 4.5, accuracy: 0.00001)
        XCTAssertEqual(result.depth, [2])
        XCTAssertEqual(result.position[0], V3(0, 0, -2))
        XCTAssertEqual(result.normal[0], V3(0, 0, 1))
    }

    func testDissolveEntrySharesTheOutgoingShutterButHardCutClosesIt() throws {
        let root = try folder()
        let game = try stage()
        var item = job("entry.####.exr")
        item.shutter = 360
        item.frameRange = [2, 2]
        let plan = try item.plan()
        _ = try RenderSequence.render(plan, base: root, live: game, renderer: probe)
        let entry = try read("entry.0002.exr", in: root).extractCompositeInputs()
        // The final half tick carries 1/8 of B over a two-tick shutter.
        XCTAssertEqual(entry.passes.coverage(of: "far")[center], 0.03125, accuracy: 0.0001)

        var outgoing = EditClip(sequence: "scene", shot: "A")
        outgoing.trimEnd = 8
        let incoming = EditClip(sequence: "scene", shot: "B")
        try game.setEdit(Edit(clips: [outgoing, incoming]), named: "hard")
        item.edit = "hard"
        item.output = "hard.####.exr"
        _ = try RenderSequence.render(item.plan(), base: root, live: game, renderer: probe)
        let hard = try read("hard.0002.exr", in: root).extractCompositeInputs()
        XCTAssertEqual(hard.passes.coverage(of: "far")[center], 0, accuracy: 0.0001)
        XCTAssertEqual(hard.passes.coverage(of: "near")[center], 1, accuracy: 0.0001)
    }

    func testPassValidationForEditSequencesAndUnsupportedOutputs() throws {
        var item = job("mix.####.exr")
        XCTAssertNoThrow(try RenderJob(items: [item]).plans())
        item.passes = [.object, .object]
        XCTAssertThrowsError(try item.plan())
        item.passes = [.depth]
        item.matteSamples = nil
        item.output = "mix.####.png"
        item.passFiles = false
        XCTAssertThrowsError(try item.plan())
        item.passFiles = nil
        item.frameRange = nil
        item.animatic = true
        XCTAssertThrowsError(try item.plan())
        item.animatic = nil
        item.output = "mix.mov"
        XCTAssertThrowsError(try item.plan())
        item.output = "board.png"
        item.fps = nil
        item.contactSheet = true
        XCTAssertThrowsError(try item.plan())
    }

    func testPNGSidecarsAndShotParity() throws {
        let root = try folder(), game = try stage()
        var item = job("cut.####.png")
        item.shutterSamples = 1
        let plan = try item.plan()
        let result = try RenderSequence.render(plan, base: root, live: game, renderer: probe)
        XCTAssertEqual(result.written, 1)
        let matteURL = root.appendingPathComponent(plan.path(frame: 2, pass: .object))
        try FileManager.default.removeItem(at: matteURL)
        let repair = try RenderSequence.render(plan, base: root, live: game, renderer: probe)
        XCTAssertEqual(repair.written, 1)
        XCTAssertTrue(FrameFile.isComplete(matteURL))
        XCTAssertTrue(FrameFile.isComplete(root.appendingPathComponent("cut.0003.png")))
        XCTAssertEqual(try read("cut.depth.0003.exr", in: root).channels.keys.sorted(), ["Z"])
        let layer = try read("cut.object.0003.exr", in: root)
        XCTAssertEqual(try XCTUnwrap(layer.channels[ObjectMatte.layer + "00.A"])[center], 0.125, accuracy: 0.0001)

        item = job("shot.####.exr")
        item.edit = nil
        item.sequence = "scene"
        item.shot = "A"
        item.frameRange = nil
        item.fps = 24
        item.passes = [.depth, .object]
        let shot = try item.plan()
        XCTAssertFalse(RenderEdit.handles(shot))
        let single = try RenderSequence.render(shot, base: root, live: game, renderer: probe)
        XCTAssertEqual(single.passes, shot.passes)
        XCTAssertGreaterThan(single.written, 0)
        let saved = try read("shot.0001.exr", in: root).extractCompositeInputs()
        XCTAssertEqual(saved.passes.coverage(of: "near")[center], 1, accuracy: 0.0001)
    }
}
