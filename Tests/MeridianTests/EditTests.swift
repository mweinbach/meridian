import Foundation
import XCTest
@testable import Meridian

final class EditTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func cut() -> Edit {
        var close = EditClip(sequence: "scene", shot: "close")
        close.dissolve = 12
        var wide = EditClip(sequence: "scene", shot: "wide")
        wide.trimStart = 10
        wide.fadeIn = 6
        return Edit(clips: [wide, close], fps: 30, handles: 6)
    }

    func testTimelinePlacesClipsDissolvesInLinearLightAndCrossfadesSoundAtEqualPower() throws {
        let game = try ShotTests.staged()
        let timeline = try cut().timeline(game.cutscenes)
        XCTAssertEqual(timeline.duration, 50 + 60)
        XCTAssertEqual(timeline.spans.map(\.source), [10..<60, 60..<120])
        XCTAssertEqual(timeline.spans.map(\.record), [0..<50, 50..<110])
        XCTAssertEqual(timeline.layers(at: 0), [.init(clip: 0, tick: 10, weight: 0.5 / 6)], "fade from black")
        XCTAssertEqual(timeline.layers(at: 20), [.init(clip: 0, tick: 30, weight: 1)])
        // The outgoing clip runs on past its out point under the dissolve.
        let mixed = timeline.layers(at: 53)
        XCTAssertEqual(mixed.map(\.clip), [0, 1])
        XCTAssertEqual(mixed.map(\.tick), [63, 63])
        XCTAssertEqual(mixed[1].weight, 3.5 / 12, accuracy: 1e-12)
        XCTAssertEqual(mixed.map(\.weight).reduce(0, +), 1, accuracy: 1e-12)
        XCTAssertEqual(timeline.layers(at: 62), [.init(clip: 1, tick: 72, weight: 1)])
        XCTAssertEqual(timeline.layers(at: 110), [])
        for voice in timeline.audio(at: 55) where voice.clip == 0 {
            let incoming = timeline.audio(at: 55).first { $0.clip == 1 }!.gain
            XCTAssertEqual(voice.gain.0 * voice.gain.0 + incoming.0 * incoming.0, 1, accuracy: 1e-12)
        }

        func rejects(_ change: (inout Edit) -> Void, _ message: String) {
            var edit = cut()
            change(&edit)
            XCTAssertThrowsError(try edit.timeline(game.cutscenes), message)
        }
        rejects({ $0.clips[0].dissolve = 4; $0.clips[0].fadeIn = nil }, "the first clip cannot dissolve")
        rejects({ $0.clips = [EditClip(sequence: "scene", shot: "close"), $0.clips[1]] }, "no material after the sequence ends")
        rejects({ $0.clips[0].trimEnd = 50 }, "trims leave nothing")
        rejects({ $0.clips[0].shot = "missing" }, "unknown shot")
        rejects({ $0.clips[0].start = 0 }, "shot and range together")
        rejects({ $0.clips[0].fadeOut = 2 }, "a fade-out cannot dissolve")
        rejects({ $0.fps = 23 }, "conform rates")
        rejects({ $0.clips = [] }, "empty")
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [EditClip(sequence: "nowhere")]), named: "bad"))
    }

    func testPlayerMatchesShotRendersIsDeterministicAndLeavesTheGameAlone() throws {
        let game = try ShotTests.staged()
        let tick = game.tick
        let renderer = try FrameRenderer.portable(.software, samples: 1, bounces: 1)
        let settings = try RenderSettings(width: 32, height: 18)
        let player = try EditPlayer(game, edit: cut())
        var pictures = [HDRFrame](), sound = [[Float]]()
        while !player.finished {
            if [20, 53, 80].contains(player.tick) { pictures.append(try player.picture(renderer, settings: settings, display: false)) }
            sound.append(try player.sound())
            try player.step()
        }
        XCTAssertEqual(game.tick, tick, "clips play on forks")
        XCTAssertNil(game.playback)

        func shot(_ name: String, at source: Int) throws -> HDRFrame {
            let view = try game.posed(sequence: "scene", at: source, shot: name)
            return try renderer.render(view.scene(indirect: renderer.indirect, aspect: settings.renderAspect), settings, 0)
        }
        XCTAssertEqual(pictures[0].pixels, try shot("wide", at: 30).pixels, "a clip looks like its shot render")
        XCTAssertEqual(pictures[2].pixels, try shot("close", at: 90).pixels)
        let a = try shot("wide", at: 63), b = try shot("close", at: 63), w = Float(3.5 / 12)
        for (i, p) in pictures[1].pixels.enumerated() {
            let expected = a.pixels[i] * (1 - w) + b.pixels[i] * w
            let d: V3 = p - expected
            XCTAssertLessThan(Swift.max(Swift.abs(d.x), Swift.abs(d.y), Swift.abs(d.z)), 1e-3)
        }

        let again = try EditPlayer(game, edit: cut())
        for samples in sound {
            XCTAssertEqual(try again.sound(), samples)
            try again.step()
        }
    }

    func testCaptionsFollowThePictureThroughADissolve() throws {
        let game = try ShotTests.staged()
        var scene = try XCTUnwrap(game.cutscenes["scene"])
        scene.cues = [CutsceneCue(tick: 50, duration: 30, caption: "Scene")]
        try game.setCutscene(scene, named: "scene")
        var other = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 2, 6))])
        other.cues = [CutsceneCue(tick: 0, duration: 60, caption: "Other")]
        try game.setCutscene(other, named: "other")
        var next = EditClip(sequence: "other", start: 0, end: 60)
        next.dissolve = 12
        let player = try EditPlayer(game, edit: Edit(clips: [EditClip(sequence: "scene", shot: "wide"), next], fps: 30))
        var captions = [Int: String?]()
        while !player.finished {
            if [30, 55, 65, 66, 100].contains(player.tick) { captions[player.tick] = player.caption }
            player.skip()
        }
        // Each clip reads its own sequence's cues; the dissolve hands over at its midpoint.
        XCTAssertEqual(captions, [30: nil, 55: "Scene", 65: "Scene", 66: "Other", 100: "Other"])
    }

    func testLookingAheadPreparesTheSameSourcesEarly() throws {
        let game = try ShotTests.staged()
        let renderer = try FrameRenderer.portable(.software, samples: 1, bounces: 1)
        let settings = try RenderSettings(width: 16, height: 10)
        let cold = try EditPlayer(game, edit: cut()), warm = try EditPlayer(game, edit: cut())
        XCTAssertEqual(warm.upcoming?.clip, 0, "the first clip is prepared like any other")
        while !cold.finished {
            try warm.prepareAhead(steps: 3)
            if warm.tick == 49 { XCTAssertNil(warm.upcoming, "the dissolve's clip is ready before it starts") }
            if [0, 50, 53, 80].contains(cold.tick) {
                XCTAssertEqual(try warm.picture(renderer, settings: settings, display: true).pixels,
                               try cold.picture(renderer, settings: settings, display: true).pixels, "tick \(cold.tick)")
            }
            if cold.tick == 50 { XCTAssertEqual(try warm.game(clip: 1).save(), try cold.game(clip: 1).save()) }
            XCTAssertEqual(try warm.sound(), try cold.sound(), "tick \(cold.tick)")
            try cold.step()
            try warm.step()
        }
        XCTAssertNil(warm.upcoming)

        // A seek past a prepared clip drops it; one that lands mid-clip starts cold.
        let seek = try EditPlayer(game, edit: cut())
        for _ in 0..<30 { try seek.prepareAhead(steps: 100) }
        for _ in 0..<70 { seek.skip() }
        XCTAssertNil(seek.upcoming)
        XCTAssertEqual(try seek.game(clip: 1).save(), try EditPlayer.prepare(game, span: seek.timeline.spans[1], at: 80).save())
    }

    func testCachedClipsAreReadyInOneStepAndMatchSteppedSources() throws {
        let game = try ShotTests.staged()
        let url = CacheStage.temporary("edit")
        let length = try XCTUnwrap(game.cutscenes["scene"]).duration
        try SimulationCache.bake(game, source: SimulationCacheSource(sequence: "scene"), frames: length, to: url)
        let cached = try EditPlayer(game, edit: cut()), stepped = try EditPlayer(game, edit: cut())
        cached.caches["scene"] = try SimulationCachePlayer(url: url, scene: game)
        XCTAssertEqual(cached.upcoming?.steps, 1, "a cached start only forks")
        XCTAssertGreaterThan(stepped.upcoming?.steps ?? 0, 1, "an uncached start steps from the sequence's first tick")
        while !stepped.finished {
            try cached.prepareAhead(steps: 1)
            if [0, 49, 50, 53, 80].contains(stepped.tick) {
                XCTAssertEqual(cached.primary?.clip, stepped.primary?.clip)
                XCTAssertEqual(try cached.primary?.game.save(), try stepped.primary?.game.save(), "tick \(stepped.tick)")
            }
            if stepped.tick == 40 { XCTAssertNil(cached.upcoming, "the next clip was ready a tick after it came up") }
            try cached.step()
            try stepped.step()
        }
    }

    func testRenderJobsExpandShotsWithHandlesAndRenderEditsAndContactSheets() throws {
        let game = try ShotTests.staged()
        try game.setEdit(cut(), named: "cut")
        var item = RenderJobItem(output: "shots/{shot}.####.png")
        item.sequence = "scene"
        item.shot = "*"
        item.handles = 6
        item.name = "pass"
        let expanded = try RenderJob(items: [item]).expandingShots { _ in game }
        XCTAssertEqual(expanded.items.map(\.output), ["shots/wide.####.png", "shots/close.####.png"])
        XCTAssertEqual(expanded.items.map(\.name), ["pass · wide", "pass · close"])
        let plans = try expanded.plans()
        let sequence = try XCTUnwrap(game.cutscenes["scene"])
        XCTAssertEqual(plans.map { $0.range(of: sequence.shot(named: $0.item.shot!)!, in: sequence) }, [0..<66, 54..<120])

        func invalid(_ change: (inout RenderJobItem) -> Void) {
            var bad = RenderJobItem(output: "x.####.png")
            bad.sequence = "scene"
            change(&bad)
            XCTAssertThrowsError(try RenderJob(items: [bad]).plans())
        }
        invalid { $0.shot = "*" }
        invalid { $0.shot = "wide"; $0.ticks = 4 }
        invalid { $0.handles = 3 }
        invalid { $0.edit = "cut" }
        invalid { $0.animatic = true; $0.shutter = 180 }
        invalid { $0.contactSheet = true }

        var edit = RenderJobItem(output: "edit/cut.####.png")
        edit.edit = "cut"
        edit.fps = 30
        edit.renderer = .software
        edit.width = 32
        edit.height = 18
        var sheet = RenderJobItem(output: "sheet.png")
        sheet.edit = "cut"
        sheet.contactSheet = true
        sheet.renderer = .software
        sheet.width = 32
        sheet.height = 18
        let renderer = try FrameRenderer.portable(.software, samples: 1, bounces: 1)
        let report = try RenderSequence.render(RenderJobPlan(edit), base: root, live: game, renderer: renderer)
        XCTAssertEqual(report.frames, 55)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("edit").path).filter { $0 != ".meridian-resume" }.count, 55)
        let contact = try RenderSequence.render(RenderJobPlan(sheet), base: root, live: game, renderer: renderer)
        XCTAssertEqual([contact.width, contact.height, contact.renderedPoses], [2 * 32 + 3 * 8, 18 + 2 * 8, 2])
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("sheet.png").path))
    }

    func testConformExportsWriteFrameAccurateEDLAndOTIO() throws {
        let game = try ShotTests.staged()
        let conform = EditConform(title: "Cut", fps: 30, handles: 12, media: "renders/{shot}.mov")
        let edl = try EditExport.edl(cut(), sequences: game.cutscenes, conform: conform)
        XCTAssertTrue(edl.hasPrefix("TITLE: Cut\nFCM: NON-DROP FRAME\n"))
        XCTAssertTrue(edl.contains("001  BL       V     C        00:00:00:00 00:00:00:00 01:00:00:00 01:00:00:00"))
        XCTAssertTrue(edl.contains("001  AX       V     D    003 00:00:00:05 00:00:01:00 01:00:00:00 01:00:00:25"), edl)
        // The close shot's media starts 12 ticks (6 frames) before the shot.
        XCTAssertTrue(edl.contains("002  AX       V     D    006 00:00:00:06 00:00:01:06 01:00:00:25 01:00:01:25"), edl)
        XCTAssertTrue(edl.contains("* SOURCE FILE: renders/close.mov"))

        var media = conform
        media.media = "frames/{shot}/{shot}.####.exr"
        let data = try EditExport.otio(cut(), sequences: game.cutscenes, conform: media)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["OTIO_SCHEMA"] as? String, "Timeline.1")
        let stack = try XCTUnwrap(json["tracks"] as? [String: Any])
        let track = try XCTUnwrap((stack["children"] as? [[String: Any]])?.first)
        let kinds = try XCTUnwrap(track["children"] as? [[String: Any]]).map { $0["OTIO_SCHEMA"] as? String }
        XCTAssertEqual(kinds, ["Gap.1", "Transition.1", "Clip.2", "Transition.1", "Clip.2"])
        let clip = try XCTUnwrap((track["children"] as? [[String: Any]])?[4])
        let reference = try XCTUnwrap((clip["media_references"] as? [String: Any])?["DEFAULT_MEDIA"] as? [String: Any])
        XCTAssertEqual(reference["OTIO_SCHEMA"] as? String, "ImageSequenceReference.1")
        XCTAssertEqual(reference["name_prefix"] as? String, "close.")
        XCTAssertEqual(reference["frame_zero_padding"] as? Int, 4)

        // At 24 fps a frame lasts 2.5 ticks: a 6-tick fade does not land on a frame.
        var film = conform
        film.fps = 24
        XCTAssertThrowsError(try EditExport.edl(cut(), sequences: game.cutscenes, conform: film))
        var short = conform
        short.handles = 6
        XCTAssertThrowsError(try EditExport.edl(cut(), sequences: game.cutscenes, conform: short)) {
            XCTAssertTrue(($0 as? TrackError)?.message.contains("raise handles to at least 12 ticks") == true, "\($0)")
        }
        // The edit itself says so before anything renders.
        let timeline = try cut().timeline(game.cutscenes)
        XCTAssertEqual(timeline.dissolveHandles.map(\.ticks), [12])
        XCTAssertEqual(timeline.handleWarnings(6).count, 1)
        XCTAssertEqual(timeline.handleWarnings(12), [])
        XCTAssertEqual(EditExport.timecode(3600 * 30 + 31, fps: 30), "01:00:01:01")
    }
}
