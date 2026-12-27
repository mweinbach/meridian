import Foundation
import XCTest
@testable import Meridian

final class EditVideoTests: XCTestCase {
    private func scene(duration: Int = 180) throws -> Game {
        let game = Game(seed: 11, terrain: false)
        let camera = CameraKey(tick: 0, position: D3(0, 1, 4), yaw: 0, pitch: 0, fovY: 0.9)
        try game.setCutscene(Cutscene(duration: duration, cameras: [camera]), named: "base")
        return game
    }

    func testTimelineOrderingSourceClockGapsAndPersistence() throws {
        let game = try scene()
        var a = EditClip(video: "rush", start: 3, end: 29, speed: 2)
        a.trimStart = 1
        a.trimEnd = 1
        var b = EditClip(video: "rush", start: 10, end: 34)
        b.speedCurve = Curve(constant: 2)
        let edit = Edit(clips: [EditClip(sequence: "base", end: 8)], videoTracks: [
            EditVideoClip(clip: b, at: 4, track: 2, opacity: 0.5),
            EditVideoClip(clip: a, at: 2, track: 1, scale: 0.5)
        ])
        let metadata = VideoInfo(width: 32, height: 18, ticks: 40, fps: 30, hasAudio: true)
        let timeline = try edit.timeline(game.cutscenes, videos: ["rush": metadata])
        XCTAssertEqual(timeline.duration, 16)
        XCTAssertEqual(timeline.allSpans[2].source, 4..<28)
        XCTAssertEqual(timeline.videoSpans.map(\.index), [2, 1])
        XCTAssertEqual(timeline.layers(at: 5).map(\.clip), [0, 2, 1])
        XCTAssertEqual(timeline.layers(at: 5)[1].sourceTick, 10, accuracy: 1e-6)
        XCTAssertEqual(timeline.layers(time: 5.25).last!.tick, 12.5, accuracy: 1e-5)
        XCTAssertEqual(timeline.layers(at: 15).map(\.clip), [1])
        XCTAssertEqual(timeline.audio(at: 15).map(\.clip), [1])
        XCTAssertTrue(timeline.layers(at: 16).isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(Edit.self, from: JSONEncoder().encode(edit)), edit)
        let legacy = Data(#"{"clips":[{"sequence":"base"}]}"#.utf8)
        let old = try JSONDecoder().decode(Edit.self, from: legacy)
        XCTAssertEqual(old, Edit(clips: [EditClip(sequence: "base")]))
        XCTAssertNil(old.videoTracks)
        XCTAssertThrowsError(try game.setEdit(edit, named: "bad")) { error in
            XCTAssertTrue(String(describing: error).contains("rush"))
        }
        var bad = edit
        bad.videoTracks?[0].position = [0.2]
        XCTAssertThrowsError(try bad.timeline(game.cutscenes, videos: ["rush": metadata]))
        bad = edit
        bad.videoTracks?[1].clip.end = 41
        XCTAssertThrowsError(try bad.timeline(game.cutscenes, videos: ["rush": metadata]))
        bad = edit
        bad.videoTracks?[0].clip.shot = "invalid"
        XCTAssertThrowsError(try bad.timeline(game.cutscenes, videos: ["rush": metadata]))
    }

    func testTwoSimulatedLanesExtendPastCutAndKeepTheirOwnSourceTime() throws {
        let game = try scene()
        let edit = Edit(clips: [EditClip(sequence: "base", end: 3)], videoTracks: [
            .init(clip: EditClip(sequence: "base", start: 4, end: 14), at: 2, track: 1),
            .init(clip: EditClip(sequence: "base", start: 23, end: 29), at: 4, track: 2, opacity: 0.5)
        ])
        try game.setEdit(edit, named: "cut")
        let player = try EditPlayer(game, edit: "cut")
        try player.seek(to: 6)
        XCTAssertEqual(player.layers.map(\.tick), [8, 25])
        XCTAssertEqual(try player.game(clip: 2).tick, 25)
        XCTAssertThrowsError(try game.setCutscene(nil, named: "base"))
        try player.seek(to: 2)
        XCTAssertEqual(player.layers.map(\.tick), [2, 4])
    }

    func testNonlinearSeeksRestoreBoundedSimulationAndSoundHistory() throws {
        let game = try scene(duration: 1100)
        let tone = try AudioClip(sampleRate: 24_000, frames: (0..<240).map { i in
            V2(repeating: 0.15 * sinf(Float(i) * .pi / 12))
        })
        game.register(sound: tone, as: "tone")
        try game.upsert(Entity(id: "horn", position: D3(0, 1, -2), velocity: D3(0.05, 0, 0),
                               audio: SoundEmitter(clip: "tone")))
        let edit = Edit(clips: [EditClip(sequence: "base", start: 10, end: 1010)], videoTracks: [
            .init(clip: EditClip(sequence: "base", end: 120, speedCurve: Curve(constant: 1.5)), at: 740, track: 1, opacity: 0.4)
        ])
        let linear = try EditPlayer(game, edit: edit)
        let scrub = try EditPlayer(game, edit: edit)
        let targets = [876, 748, 787, 731, 240, 778, 120, 0, 758]
        var snapshots = [Int: Data](), sound = [Int: [Float]]()
        for t in 0...876 {
            if targets.contains(t) { snapshots[t] = try linear.game(clip: 0).save() }
            let pcm = try linear.sound()
            if targets.contains(t) { sound[t] = pcm }
            try linear.step()
        }
        for t in targets {
            try scrub.seek(to: t)
            if t == 748 { XCTAssertLessThanOrEqual(scrub.lastSeekSteps, 119) }
            XCTAssertEqual(scrub.tick, t)
            XCTAssertLessThanOrEqual(scrub.checkpointTicks.count, 6)
            XCTAssertEqual(try scrub.game(clip: 0).save(), snapshots[t], "picture at \(t)")
            XCTAssertEqual(try scrub.sound(), sound[t], "sound at \(t)")
            try scrub.step()
        }
        XCTAssertFalse(scrub.checkpointTicks.isEmpty)
        XCTAssertEqual(game.tick, 0)
    }

    func testMissingAndMalformedFootageIdentifyTheAsset() throws {
        let game = try scene()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let asset = SceneAsset(kind: "video", path: "broken.mov")
        for attempt in 0..<2 {
            if attempt == 1 { try Data("invalid".utf8).write(to: root.appendingPathComponent(asset.path)) }
            XCTAssertThrowsError(try game.register(asset, as: "birds", assetRoot: root)) { error in
                XCTAssertTrue(String(describing: error).contains("birds"))
                XCTAssertTrue(String(describing: error).contains(asset.path))
            }
            XCTAssertNil(game.videos["birds"])
        }
    }

    #if os(macOS)
    /// A 0.4-second original movie. Left camera is red and silent. Right is
    /// blue with a 440 Hz tone. Decode the frames and soundtrack from disk.
    @MainActor func testMovieClipLinkedSoundLayerOrderOfflineFramesAndSeeks() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("The fixture writer requires macOS 26") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try scene()
        var shot = try XCTUnwrap(source.cutscenes["base"])
        shot.cameras = [
            CameraKey(tick: 0, position: D3(-1, 1, 4), yaw: 0, pitch: 0, fovY: 0.9),
            CameraKey(tick: 24, position: D3(1, 1, 4), yaw: 0, pitch: 0, fovY: 0.9)
        ]
        try source.setCutscene(shot, named: "base")
        let tone = try AudioClip(sampleRate: 48_000, frames: (0..<12_800).map { i -> V2 in
            V2(repeating: 0.5 * sinf(Float(i) * 2 * .pi * 440 / 48_000))
        })
        source.register(sound: tone, as: "beep")
        let original = Edit(clips: [EditClip(sequence: "base", end: 24)], fps: 30,
                            audioTracks: [EditAudioClip(audio: "beep", start: 12, duration: 12)])
        let settings = try RenderSettings(width: 32, height: 18)
        let swatches = FrameRenderer(name: "swatches", indirect: false) { scene, s, _ in
            let color = scene.camera.position.x < 0 ? V3(1, 0, 0) : V3(0, 0, 1)
            return HDRFrame(width: s.renderWidth, height: s.renderHeight,
                            pixels: [V3](repeating: color, count: s.renderWidth * s.renderHeight))
        }
        let movie = root.appendingPathComponent("rush.mov")
        _ = try await AppleEditMovie.export(EditPlayer(source, edit: original), base: source, to: movie,
                                            frames: swatches, settings: settings, fps: 30, audio: true)

        let game = Game(seed: 8, terrain: false)
        try game.register(SceneAsset(kind: "video", path: "rush.mov"), as: "rush", assetRoot: root)
        let info = try XCTUnwrap(game.videos["rush"])
        XCTAssertTrue(info.hasAudio)
        XCTAssertEqual([info.width, info.height, info.ticks], [32, 18, 24])
        var base = EditClip(video: "rush", speed: 2)
        base.trimStart = 2
        base.trimEnd = 2
        let inset = EditClip(video: "rush", start: 2, end: 10, speed: 1, gain: 0)
        let cover = EditClip(video: "rush", start: 14, end: 22, gain: 0)
        let cut = Edit(clips: [base], fps: 60, videoTracks: [
            .init(clip: inset, at: 1, track: 2, opacity: 0.5, position: [0.25, 0.5], scale: 0.5),
            .init(clip: cover, at: 2, track: 1)
        ])
        try game.setEdit(cut, named: "rushes")
        let saved = try game.save()
        let reopened = Game(seed: 9, terrain: false)
        try reopened.load(saved, assetRoot: root)
        XCTAssertEqual(reopened.edits["rushes"], cut)
        let conform = EditConform(title: "rushes", fps: 60)
        let exchange = try EditExport.exchange(cut, game: reopened, assetRoot: root, conform: conform, format: .otio)
        XCTAssertEqual(exchange.frames, 10)
        XCTAssertEqual(exchange.events, 3)
        let imported = try EditImport.otio(exchange.data, game: reopened, assetRoot: root)
        XCTAssertEqual(imported.edit, cut)
        XCTAssertTrue(String(decoding: exchange.data, as: UTF8.self).contains(movie.absoluteString))
        let player = try EditPlayer(reopened, edit: "rushes")
        XCTAssertEqual(player.duration, 10)
        let unexpected = FrameRenderer(name: "no simulated sources", indirect: false) { _, _, _ in
            throw TrackError("Movie-only edits must not simulate")
        }
        func frame(_ tick: Int) throws -> HDRFrame {
            try player.seek(to: tick)
            return try player.picture(unexpected, settings: settings, display: false)
        }
        let red = try frame(0)
        XCTAssertGreaterThan(red.pixels[9 * 32 + 8].x, 0.2)
        XCTAssertLessThan(red.pixels[9 * 32 + 8].z, 0.04)
        let quiet = try player.sound().map { abs($0) }.max() ?? 0
        let blend = try frame(3)
        let left = blend.pixels[9 * 32 + 8], right = blend.pixels[9 * 32 + 24]
        XCTAssertGreaterThan(left.x, 0.1)
        XCTAssertGreaterThan(left.z, 0.1)
        XCTAssertGreaterThan(right.z, left.z * 1.7)
        XCTAssertLessThan(right.x, 0.04)
        XCTAssertEqual(player.layers.map(\.clip), [0, 2, 1])
        XCTAssertLessThan(quiet, 0.03)
        let _ = try frame(7)
        let loud = try player.sound().map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(loud, 0.08)
        XCTAssertEqual(try frame(3).pixels, blend.pixels)
        XCTAssertEqual(try frame(0).pixels, red.pixels)
        XCTAssertEqual(player.lastSeekSteps, 0)

        var item = RenderJobItem(output: "frames/picture.####.png")
        item.edit = "rushes"
        item.cache = root.appendingPathComponent("cache-{sequence}.mcache").path
        item.fps = 60
        item.width = 32
        item.height = 18
        item.renderer = .software
        let plan = try item.plan()
        let timed = try TimedEdit(plan, game: reopened, base: root)
        let linear = try timed.frame(3, renderer: unexpected, settings: settings, display: false)
        XCTAssertEqual(linear.image.pixels, blend.pixels)
        let sheet = try RenderSequence.render(plan, base: root, live: reopened, renderer: unexpected)
        XCTAssertEqual(sheet.written, 10)
        // Footage has no simulation sequence. An empty-name cache is unrelated.
        try Data("unrelated".utf8).write(to: root.appendingPathComponent("cache-.mcache"))
        XCTAssertEqual(try RenderSequence.render(plan, base: root, live: reopened, renderer: unexpected).skipped, 10)
        let pngs = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("frames").path).filter { $0 != ".meridian-resume" }
        XCTAssertEqual(pngs.count, 10)

        // Reopen the encoded result and verify the mixed audio survives offline export.
        let output = root.appendingPathComponent("mixed.mov")
        _ = try await AppleEditMovie.export(EditPlayer(reopened, edit: "rushes"), base: reopened, to: output,
                                            frames: unexpected, settings: settings, fps: 30, audio: true)
        try reopened.register(SceneAsset(kind: "video", path: "mixed.mov"), as: "mixed", assetRoot: root)
        let encoded = try EditPlayer(reopened, edit: Edit(clips: [EditClip(video: "mixed")]))
        try encoded.seek(to: 7)
        XCTAssertGreaterThan(try encoded.sound().map { abs($0) }.max() ?? 0, 0.03)
        let printed = try encoded.picture(unexpected, settings: settings, display: false)
        XCTAssertGreaterThan(printed.pixels[9 * 32 + 24].z, printed.pixels[9 * 32 + 24].x)
        try FileManager.default.removeItem(at: movie)
        XCTAssertThrowsError(try EditExport.otio(cut, game: reopened, assetRoot: root, conform: conform))
        XCTAssertThrowsError(try EditImport.otio(exchange.data, game: reopened, assetRoot: root))
        XCTAssertThrowsError(try Game(terrain: false).load(saved, assetRoot: root)) { error in
            XCTAssertTrue(String(describing: error).contains("rush.mov"))
        }
    }
    #endif
}
