import Foundation
import XCTest
@testable import Meridian
#if os(macOS)
import AVFoundation
import CoreMedia
#endif

final class EditV25Tests: XCTestCase {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("meridian-edit-v25-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func stage() throws -> Game {
        let game = Game(seed: 11, terrain: false)
        game.environment.soundMix = SoundMix(master: 0, ambience: 0, effects: 0, interface: 0)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                               scale: V3(12, 1, 12), color: V3(0.32, 0.34, 0.38), roughness: 0.7))
        try game.upsert(Entity(id: "runner", mesh: "sphere", position: D3(-2.5, 0.7, 0),
                               scale: V3(0.9, 0.9, 0.9), color: V3(0.92, 0.45, 0.16), roughness: 0.35))
        let xCurve = Curve(keys: [
            CurveKey(tick: 0, value: -2.5, interpolation: .linear),
            CurveKey(tick: 120, value: 2.5, interpolation: .linear)
        ])
        let yCurve = Curve(constant: 0.7)
        let zCurve = Curve(constant: 0.0)
        let track = PropertyTrack(target: .entity("runner"), path: "position", channels: [xCurve, yCurve, zCurve])
        var cut = Cutscene(duration: 180, cameras: [
            CameraKey(tick: 0, position: D3(0, 1.8, 5.8), yaw: 0, pitch: -0.18, fovY: 0.9)
        ], tracks: [track])
        cut.shots = [
            Shot(name: "a", start: 0, end: 60),
            Shot(name: "b", start: 60, end: 120),
            Shot(name: "c", start: 120, end: 180),
        ]
        try game.setCutscene(cut, named: "main")
        return game
    }

    func testSpeedCurveMonotonicityDeterminismValidationAndBitIdentityWhenNil() throws {
        let game = try stage()
        let baseClip = EditClip(sequence: "main", start: 0, end: 60, speed: 2.0)
        let encoded = try JSONEncoder().encode(baseClip)
        let text = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(text.contains("speedCurve"), "nil speedCurve must be omitted from JSON")

        let baseTimeline = try Edit(clips: [baseClip], fps: 30).timeline(game.cutscenes)
        XCTAssertEqual(baseTimeline.duration, 30)
        XCTAssertNil(baseTimeline.spans[0].speedRamp)

        // Constant speedCurve matches constant speed 2.0.
        let constCurve = Curve(constant: 2.0)
        let constEdit = Edit(clips: [EditClip(sequence: "main", start: 0, end: 60, speedCurve: constCurve)], fps: 30)
        let constTimeline = try constEdit.timeline(game.cutscenes)
        XCTAssertEqual(constTimeline.duration, 30)
        for t in 0..<30 {
            XCTAssertEqual(constTimeline.layers(at: t)[0].sourceTick,
                           baseTimeline.layers(at: t)[0].sourceTick, accuracy: 1e-6)
        }

        // Linear speed ramp 0.5 -> 1.5 over 80 record ticks, source length 40:
        // u(t) = 0.5 t + (1/160) t^2 = 40 => t = -40 + sqrt(8000) ≈ 49.4427191
        let rampCurve = Curve(keys: [
            CurveKey(tick: 0, value: 0.5, interpolation: .linear),
            CurveKey(tick: 80, value: 1.5, interpolation: .linear)
        ])
        let rampA = try EditSpeedRamp(curve: rampCurve, sourceCount: 40)
        let rampB = try EditSpeedRamp(curve: rampCurve, sourceCount: 40)
        XCTAssertEqual(rampA, rampB, "LUT construction must be deterministic")
        XCTAssertEqual(rampA.duration, -40.0 + sqrt(8000.0), accuracy: 1e-4)
        XCTAssertEqual(rampA.recordLength, 49)

        var prev = -Double.infinity
        for i in 0...500 {
            let t = rampA.duration * Double(i) / 500.0
            let u = rampA.sourceOffset(at: t)
            XCTAssertGreaterThanOrEqual(u, prev, "sourceOffset must be monotonic at sample \(i)")
            let expected = 0.5 * t + (1.0 / 160.0) * t * t
            XCTAssertEqual(u, expected, accuracy: 5e-3)
            prev = u
        }

        // Constant-step speed ramp (16x -> 0.1x) stays strictly monotonic.
        let stepCurve = Curve(keys: [
            CurveKey(tick: 0, value: 16.0, interpolation: .constant),
            CurveKey(tick: 2, value: 0.1, interpolation: .constant)
        ])
        let stepRamp = try EditSpeedRamp(curve: stepCurve, sourceCount: 40)
        prev = -Double.infinity
        for i in 0...1000 {
            let t = stepRamp.duration * Double(i) / 1000.0
            let u = stepRamp.sourceOffset(at: t)
            XCTAssertGreaterThanOrEqual(u, prev)
            prev = u
        }

        // Cross-component agreement: EditTimeline, EditPlayer, TimedEdit, EditExport.
        let fastCurve = Curve(keys: [
            CurveKey(tick: 0, value: 0.5, interpolation: .linear),
            CurveKey(tick: 30, value: 2.0, interpolation: .linear)
        ])
        let clip = EditClip(sequence: "main", start: 0, end: 60, speedCurve: fastCurve)
        let edit = Edit(clips: [clip], fps: 60)
        let tl = try edit.timeline(game.cutscenes)
        let player = try EditPlayer(game, edit: edit)
        let root = try tempDir()
        var item = RenderJobItem(output: "r.####.png")
        item.edit = "ramp"
        item.fps = 60
        item.width = 32; item.height = 18
        item.renderer = .software
        item.subTick = .blend
        try game.setEdit(edit, named: "ramp")
        let timed = try TimedEdit(try item.plan(), game: game, base: root)
        for t in 0..<tl.duration {
            let l1 = tl.layers(at: t)[0]
            let l2 = tl.layers(time: Double(t))[0]
            let l3 = player.layers[0]
            let l4 = timed.timeline.layers(at: t)[0]
            XCTAssertEqual(l1.sourceTick, l2.tick, accuracy: 1e-12)
            XCTAssertEqual(l1.sourceTick, l3.sourceTick, accuracy: 1e-12)
            XCTAssertEqual(l1.sourceTick, l4.sourceTick, accuracy: 1e-12)
            try player.step()
        }
        let events = try EditExport.events(edit, sequences: game.cutscenes, conform: EditConform(title: "ramp", fps: 60))
        XCTAssertEqual(events[0].recordOut, tl.duration)
        XCTAssertNotNil(events[0].speedCurve)
        let edl = try EditExport.edl(edit, sequences: game.cutscenes, conform: EditConform(title: "ramp", fps: 60))
        XCTAssertTrue(edl.contains("* SPEED RAMP: 2 keys"))
        let otio = String(decoding: try EditExport.otio(edit, sequences: game.cutscenes, conform: EditConform(title: "ramp", fps: 60)), as: UTF8.self)
        XCTAssertTrue(otio.contains("SpeedRamp"))

        // Validation rejections.
        XCTAssertThrowsError(try Edit(clips: [EditClip(sequence: "main", start: 0, end: 30, speedCurve: Curve(keys: []))]).timeline(game.cutscenes))
        XCTAssertThrowsError(try Edit(clips: [EditClip(sequence: "main", start: 0, end: 30, speedCurve: Curve(constant: 0.05))]).timeline(game.cutscenes))
        XCTAssertThrowsError(try Edit(clips: [EditClip(sequence: "main", start: 0, end: 30, speedCurve: Curve(constant: 16.5))]).timeline(game.cutscenes))
        XCTAssertThrowsError(try Edit(clips: [EditClip(sequence: "main", start: 0, end: 30, speedCurve: Curve(constant: .nan))]).timeline(game.cutscenes))
        XCTAssertThrowsError(try Edit(clips: [EditClip(sequence: "main", start: 0, end: 30, speed: 1.0, speedCurve: Curve(constant: 1.0))]).timeline(game.cutscenes))
        // Bezier overshoot past 16.0 is rejected.
        let overshoot = Curve(keys: [
            CurveKey(tick: 0, value: 15.0, interpolation: .bezier, handleMode: .free, outHandle: CurveHandle(ticks: 10, value: 20)),
            CurveKey(tick: 20, value: 15.0, interpolation: .bezier, handleMode: .free, inHandle: CurveHandle(ticks: -10, value: 20))
        ])
        XCTAssertThrowsError(try Edit(clips: [EditClip(sequence: "main", start: 0, end: 30, speedCurve: overshoot)]).timeline(game.cutscenes))
        // Dissolve tail exceeding sequence end is rejected.
        var tailClip = EditClip(sequence: "main", start: 0, end: 175, speedCurve: Curve(constant: 4.0))
        var nextClip = EditClip(sequence: "main", start: 0, end: 20)
        nextClip.dissolve = 4 // needs 16 ticks past 175 = 191 > 180
        XCTAssertThrowsError(try Edit(clips: [tailClip, nextClip]).timeline(game.cutscenes))
        tailClip = EditClip(sequence: "main", start: 0, end: 60, speedCurve: Curve(constant: 2.0))
        XCTAssertNoThrow(try Edit(clips: [tailClip, nextClip]).timeline(game.cutscenes))
    }

    func testSpeedCurveAudioResamplingFollowsRamp() throws {
        // Linear ramp audio clip: sample i has value i / 48000.
        let frames = (0..<48_000).map { i -> V2 in
            let v = Float(i) / 48_000.0
            return V2(v, -v)
        }
        let clip = try AudioClip(sampleRate: 48_000, frames: frames)
        let ramp = try EditSpeedRamp(curve: Curve(keys: [
            CurveKey(tick: 0, value: 0.5, interpolation: .linear),
            CurveKey(tick: 20, value: 2.0, interpolation: .linear)
        ]), sourceCount: 30)

        let out0 = EditAudioMixer.resample(clip: clip) { frame in
            ramp.sourceOffset(at: (Double(frame) + 0.5) / 800.0)
        }
        let out0Again = EditAudioMixer.resample(clip: clip) { frame in
            ramp.sourceOffset(at: (Double(frame) + 0.5) / 800.0)
        }
        XCTAssertEqual(out0, out0Again, "resampling must be deterministic")
        XCTAssertEqual(out0.count, 1600)
        // At tick 0.5 (frame 400), sourceOffset ≈ 0.25 ticks = 200 samples => value ≈ 200/48000.
        let expectedMid = Float(ramp.sourceOffset(at: 400.5 / 800.0) * 800.0 / 48_000.0)
        XCTAssertEqual(out0[400 * 2], expectedMid, accuracy: 1e-4)
        XCTAssertEqual(out0[400 * 2 + 1], -expectedMid, accuracy: 1e-4)

        // Chunk resampling inside EditPlayer.sound() with an emitter on a speed-ramped clip.
        let game = try stage()
        game.environment.soundMix = SoundMix(master: 1, ambience: 0, effects: 1, interface: 0)
        let tone = try AudioClip(sampleRate: 48_000, frames: (0..<96_000).map { i in
            let s = 0.6 * sinf(Float(i) * 2 * .pi * 220 / 48_000)
            return V2(s, s)
        })
        game.register(sound: tone, as: "hum")
        var speaker = Entity(id: "spk", position: D3(0, 1.8, 5.5), hidden: true)
        var emitter = SoundEmitter(clip: "hum", spatial: false)
        emitter.loop = true
        speaker.audio = emitter
        try game.upsert(speaker)

        let rampedEdit = Edit(clips: [EditClip(sequence: "main", start: 0, end: 40, speedCurve: ramp.curve)], fps: 60)
        let playerA = try EditPlayer(game, edit: rampedEdit, warmup: 0)
        let playerB = try EditPlayer(game, edit: rampedEdit, warmup: 0)
        var energy: Float = 0
        let renderer = try FrameRenderer.portable(.software, samples: 1, bounces: 1)
        let settings = try RenderSettings(width: 16, height: 16)
        for _ in 0..<10 {
            _ = try playerA.picture(renderer, settings: settings, display: true)
            let sa = try playerA.sound()
            let sb = try playerB.sound()
            XCTAssertEqual(sa.count, 1600)
            XCTAssertEqual(sa, sb)
            XCTAssertTrue(sa.allSatisfy(\.isFinite))
            for v in sa { energy += v * v }
            try playerA.step()
            try playerB.step()
        }
        XCTAssertGreaterThan(energy, 0.1, "ramped clip audio must emit non-silent samples")

        // Dump speed-ramped edit contact sheet PNG if requested.
        if let dir = ProcessInfo.processInfo.environment["MERIDIAN_DUMP_PNG_DIR"] {
            let dumpEdit = Edit(clips: [EditClip(sequence: "main", start: 0, end: 120, speedCurve: Curve(keys: [
                CurveKey(tick: 0, value: 0.25, interpolation: .linear),
                CurveKey(tick: 80, value: 4.0, interpolation: .linear)
            ]))], fps: 30)
            let p = try EditPlayer(game, edit: dumpEdit, warmup: 0)
            let rs = try RenderSettings(width: 200, height: 112)
            let sampleTicks = [0, p.duration / 4, p.duration / 2, (p.duration * 3) / 4, p.duration - 1]
            let sw = sampleTicks.count * 200, sh = 112
            var sheet = [UInt8](repeating: 0, count: sw * sh * 3)
            for (idx, target) in sampleTicks.enumerated() {
                while p.tick < target { try p.step() }
                let hdr = try p.picture(renderer, settings: rs, display: true)
                var rgb = DisplayTransform.filmic.rgb8(hdr, settings: rs)
                var lbl = EditOverlay(kind: .text, start: 0, duration: 1000,
                                      text: String(format: "T%d S%.1f", target, p.layers[0].sourceTick))
                lbl.fontSize = 135; lbl.position = [0.05, 0.08]; lbl.anchor = .topLeft
                lbl.background = V3(0, 0, 0); lbl.backgroundOpacity = 0.72; lbl.padding = 20
                EditOverlayRenderer.apply([lbl], at: target, toRGB8: &rgb, width: 200, height: 112, texture: { _ in nil })
                for y in 0..<112 {
                    let src = y * 200 * 3
                    let dst = (y * sw + idx * 200) * 3
                    sheet.replaceSubrange(dst..<(dst + 200 * 3), with: rgb[src..<(src + 200 * 3)])
                }
            }
            let outURL = URL(fileURLWithPath: dir).appendingPathComponent("edit-speed-ramp.png")
            try HDRFrame.png(width: sw, height: sh, rgb: sheet, compress: true).write(to: outURL)
        }
    }

    func testOverlayTrackZOrderAndValidation() throws {
        let game = try stage()
        let plain = EditOverlay(kind: .text, start: 0, duration: 10, text: "A")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("\"track\""))

        let red = try Texture2D(width: 4, height: 4, pixels: [V4](repeating: V4(1, 0, 0, 1), count: 16))
        let green = try Texture2D(width: 4, height: 4, pixels: [V4](repeating: V4(0, 1, 0, 1), count: 16))
        let blue = try Texture2D(width: 4, height: 4, pixels: [V4](repeating: V4(0, 0, 1, 1), count: 16))
        let textures = ["red": red, "green": green, "blue": blue]

        var top = EditOverlay(kind: .image, start: 0, duration: 30, name: "BlueTop", texture: "blue", track: 2)
        top.position = [0.5, 0.5]; top.scale = 0.4
        var mid = EditOverlay(kind: .image, start: 0, duration: 30, name: "GreenMid", texture: "green", track: 1)
        mid.position = [0.5, 0.5]; mid.scale = 0.65
        var base = EditOverlay(kind: .image, start: 0, duration: 30, name: "RedBase", texture: "red") // track nil -> 0
        base.position = [0.5, 0.5]; base.scale = 0.9

        let active = EditOverlayRenderer.active([top, base, mid], at: 5)
        XCTAssertEqual(active.map(\.overlay.name), ["RedBase", "GreenMid", "BlueTop"])

        var rgb = [UInt8](repeating: 20, count: 100 * 100 * 3)
        EditOverlayRenderer.apply([top, base, mid], at: 5, toRGB8: &rgb, width: 100, height: 100, texture: { textures[$0] })
        func px(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
            let i = (y * 100 + x) * 3
            return (rgb[i], rgb[i + 1], rgb[i + 2])
        }
        // Center (50,50) is inside all 3 -> BlueTop (track 2) wins.
        let center = px(50, 50)
        XCTAssertGreaterThan(center.2, 200); XCTAssertLessThan(center.0, 20); XCTAssertLessThan(center.1, 20)
        // (25, 50) is inside RedBase & GreenMid -> GreenMid (track 1) wins.
        let ringMid = px(25, 50)
        XCTAssertGreaterThan(ringMid.1, 200); XCTAssertLessThan(ringMid.0, 20); XCTAssertLessThan(ringMid.2, 20)
        // (10, 50) is inside RedBase only -> RedBase (track 0) wins.
        let ringBase = px(10, 50)
        XCTAssertGreaterThan(ringBase.0, 200); XCTAssertLessThan(ringBase.1, 20); XCTAssertLessThan(ringBase.2, 20)

        // Track == nil tie-break matches author order.
        let tA = EditOverlay(kind: .text, start: 0, duration: 10, name: "First", text: "1")
        let tB = EditOverlay(kind: .text, start: 0, duration: 10, name: "Second", text: "2")
        XCTAssertEqual(EditOverlayRenderer.active([tA, tB], at: 0).map(\.overlay.name), ["First", "Second"])

        // Validation: 0...63 only.
        var badLow = plain; badLow.track = -1
        var badHigh = plain; badHigh.track = 64
        var okMax = plain; okMax.track = 63
        XCTAssertThrowsError(try Edit(clips: [EditClip(sequence: "main", start: 0, end: 20)], overlays: [badLow]).timeline(game.cutscenes))
        XCTAssertThrowsError(try Edit(clips: [EditClip(sequence: "main", start: 0, end: 20)], overlays: [badHigh]).timeline(game.cutscenes))
        XCTAssertNoThrow(try Edit(clips: [EditClip(sequence: "main", start: 0, end: 20)], overlays: [okMax]).timeline(game.cutscenes))

        if let dir = ProcessInfo.processInfo.environment["MERIDIAN_DUMP_PNG_DIR"] {
            let w = 320, h = 240
            var canvas = [UInt8](repeating: 28, count: w * h * 3)
            var o0 = EditOverlay(kind: .image, start: 0, duration: 30, texture: "red", track: 0)
            o0.position = [0.38, 0.5]; o0.scale = 0.72
            var o1 = EditOverlay(kind: .image, start: 0, duration: 30, texture: "green", track: 1)
            o1.position = [0.50, 0.5]; o1.scale = 0.58
            var o2 = EditOverlay(kind: .image, start: 0, duration: 30, texture: "blue", track: 2)
            o2.position = [0.62, 0.5]; o2.scale = 0.44
            var label = EditOverlay(kind: .text, start: 0, duration: 30, text: "T0 RED < T1 GREEN < T2 BLUE", track: 3)
            label.fontSize = 48; label.position = [0.5, 0.12]; label.background = V3(0, 0, 0); label.backgroundOpacity = 0.75; label.padding = 12
            // Intentionally pass out of track order to prove z-sorting.
            EditOverlayRenderer.apply([label, o2, o0, o1], at: 0, toRGB8: &canvas, width: w, height: h, texture: { textures[$0] })
            try HDRFrame.png(width: w, height: h, rgb: canvas, compress: true)
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("edit-overlay-tracks.png"))
        }
    }

    func testEditFrameRangeValidationAndSequenceExport() throws {
        let game = try stage()
        let root = try tempDir()
        try game.setEdit(Edit(clips: [EditClip(sequence: "main", start: 0, end: 20)], fps: 30), named: "short") // 10 frames (1...10)
        let renderer = try FrameRenderer.portable(.software, samples: 1, bounces: 1)

        func makeItem(_ out: String, range: [Int]? = nil, first: Int? = nil, subTick: SubTickMode? = nil) -> RenderJobItem {
            var item = RenderJobItem(output: out)
            item.edit = "short"; item.fps = 30; item.width = 24; item.height = 16
            item.renderer = .software; item.frameRange = range; item.firstFrame = first; item.subTick = subTick
            return item
        }

        // Validation errors.
        XCTAssertThrowsError(try makeItem("bad.####.png", range: [5, 2]).plan())
        XCTAssertThrowsError(try makeItem("bad.####.png", range: [1]).plan())
        XCTAssertThrowsError(try makeItem("bad.####.png", range: [0, 3]).plan())
        var anim = makeItem("bad.####.png", range: [1, 3]); anim.animatic = true
        XCTAssertThrowsError(try anim.plan())
        var sheet = makeItem("bad.png", range: [1, 1]); sheet.contactSheet = true
        XCTAssertThrowsError(try sheet.plan())
        // Out of total edit frames (10).
        XCTAssertThrowsError(try RenderSequence.render(try makeItem("oob.####.png", range: [8, 11]).plan(), base: root, live: game, renderer: renderer))
        XCTAssertThrowsError(try RenderSequence.render(try makeItem("oob2.####.png", range: [11, 12], subTick: .blend).plan(), base: root, live: game, renderer: renderer))

        // Full vs ranged non-timed PNG sequence.
        let fullReport = try RenderSequence.render(try makeItem("full/f.####.png").plan(), base: root, live: game, renderer: renderer)
        XCTAssertEqual(fullReport.frames, 10)
        let rangePlan = try makeItem("part/f.####.png", range: [4, 7]).plan()
        XCTAssertFalse(rangePlan.timed)
        let partReport = try RenderSequence.render(rangePlan, base: root, live: game, renderer: renderer)
        XCTAssertEqual(partReport.frames, 4)
        XCTAssertEqual(partReport.written, 4)
        XCTAssertEqual(partReport.skipped, 0)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("part").path).filter { $0 != ".meridian-resume" }.sorted()
        XCTAssertEqual(files, ["f.0004.png", "f.0005.png", "f.0006.png", "f.0007.png"])
        for f in files {
            let a = try Data(contentsOf: root.appendingPathComponent("full/\(f)"))
            let b = try Data(contentsOf: root.appendingPathComponent("part/\(f)"))
            XCTAssertEqual(a, b, "ranged frame \(f) must be byte-identical to full render")
        }

        // Timed edit PNG sequence with custom firstFrame.
        let timedFull = try RenderSequence.render(try makeItem("tfull/t.####.png", first: 100, subTick: .blend).plan(), base: root, live: game, renderer: renderer)
        XCTAssertEqual(timedFull.frames, 10)
        let timedPart = try RenderSequence.render(try makeItem("tpart/t.####.png", range: [102, 104], first: 100, subTick: .blend).plan(), base: root, live: game, renderer: renderer)
        XCTAssertEqual(timedPart.frames, 3)
        let tfiles = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tpart").path).filter { $0 != ".meridian-resume" }.sorted()
        XCTAssertEqual(tfiles, ["t.0102.png", "t.0103.png", "t.0104.png"])
        for f in tfiles {
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("tfull/\(f)")),
                           try Data(contentsOf: root.appendingPathComponent("tpart/\(f)")))
        }
    }

    #if os(macOS)
    @MainActor func testEditFrameRangeMovieExportAndTrimmedAudio() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie encoding requires macOS 26") }
        let root = try tempDir()
        let game = try stage()
        let tone = try AudioClip(sampleRate: 48_000, frames: (0..<48_000).map { i in
            let s = 0.6 * sinf(Float(i) * 2 * .pi * 440 / 48_000)
            return V2(s, s)
        })
        game.register(sound: tone, as: "beep")
        // Silent during ticks 0..<20 (frames 0...9 @ 30fps), loud during ticks 20..<40 (frames 10...19 @ 30fps).
        let edit = Edit(
            clips: [EditClip(sequence: "main", start: 0, end: 60)],
            fps: 30,
            audioTracks: [EditAudioClip(audio: "beep", start: 20, duration: 20, gain: 1.0)]
        )
        try game.setEdit(edit, named: "cut")
        let settings = try RenderSettings(width: 32, height: 18)
        let flat = FrameRenderer(name: "flat", indirect: false) { _, s, _ in
            HDRFrame(width: s.renderWidth, height: s.renderHeight,
                     pixels: [V3](repeating: V3(0.3, 0.3, 0.3), count: s.renderWidth * s.renderHeight))
        }

        func readMovie(_ url: URL) async throws -> (frames: Int, duration: Double, rms: Float) {
            let asset = AVURLAsset(url: url)
            let dur = try await asset.load(.duration).seconds
            let vTracks = try await asset.loadTracks(withMediaType: .video)
            let aTracks = try await asset.loadTracks(withMediaType: .audio)
            let vTrack = try XCTUnwrap(vTracks.first)
            let aTrack = try XCTUnwrap(aTracks.first)
            let vr = try AVAssetReader(asset: asset)
            let vo = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            vr.add(vo); XCTAssertTrue(vr.startReading())
            var count = 0
            while vo.copyNextSampleBuffer() != nil { count += 1 }

            let ar = try AVAssetReader(asset: asset)
            let ao = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2
            ])
            ar.add(ao); XCTAssertTrue(ar.startReading())
            var sum: Float = 0, n = 0
            while let buf = ao.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buf) {
                let len = CMBlockBufferGetDataLength(block)
                var chunk = [Float](repeating: 0, count: len / 4)
                _ = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: len, destination: $0.baseAddress!) }
                for v in chunk { sum += v * v }
                n += chunk.count
            }
            return (count, dur, n > 0 ? (sum / Float(n)).squareRoot() : 0)
        }

        let silentURL = root.appendingPathComponent("silent.mov")
        let silentReport = try await AppleEditMovie.export(
            try EditPlayer(game, edit: edit), base: game, to: silentURL, frames: flat, settings: settings,
            fps: 30, audio: true, frameRange: 0...4
        )
        XCTAssertEqual(silentReport.frames, 5)
        let silent = try await readMovie(silentURL)
        XCTAssertEqual(silent.frames, 5)
        XCTAssertEqual(silent.duration, 5.0 / 30.0, accuracy: 0.02)
        XCTAssertLessThan(silent.rms, 0.01)

        let loudURL = root.appendingPathComponent("loud.mov")
        let loudReport = try await AppleEditMovie.export(
            try EditPlayer(game, edit: edit), base: game, to: loudURL, frames: flat, settings: settings,
            fps: 30, audio: true, frameRange: 10...19
        )
        XCTAssertEqual(loudReport.frames, 10)
        let loud = try await readMovie(loudURL)
        XCTAssertEqual(loud.frames, 10)
        XCTAssertEqual(loud.duration, 10.0 / 30.0, accuracy: 0.02)
        XCTAssertGreaterThan(loud.rms, 0.25)

        // Timed edit movie via RenderJobItem.frameRange (1-based: [11, 20] -> 0-based 10...19).
        var item = RenderJobItem(output: "timed-loud.mov")
        item.edit = "cut"; item.fps = 30; item.width = 32; item.height = 18
        item.subTick = .blend; item.frameRange = [11, 20]
        let plan = try item.plan()
        let timedURL = root.appendingPathComponent("timed-loud.mov")
        let timedReport = try await AppleTimedMovie.export(try TimedEdit(plan, game: game, base: root), to: timedURL, frames: flat)
        XCTAssertEqual(timedReport.frames, 10)
        let timedInfo = try await readMovie(timedURL)
        XCTAssertEqual(timedInfo.frames, 10)
        XCTAssertGreaterThan(timedInfo.rms, 0.25)

        // Both movie paths must hear the same bus attenuation over the same
        // trimmed interval. The AAC round trip permits a small level error.
        var routed = edit
        routed.audioMix = EditAudioMix(buses: [.init("Line", gain: 0.5)], defaultBus: "Line")
        try game.setEdit(routed, named: "cut")
        let mixURL = root.appendingPathComponent("mix.mov")
        let mixPlayer = try EditPlayer(game, edit: routed)
        try await AppleEditMovie.export(mixPlayer, base: game, to: mixURL, frames: flat, settings: settings,
                                       fps: 30, audio: true, frameRange: 10...19)
        let mix = try await readMovie(mixURL)
        XCTAssertEqual(mix.frames, loud.frames)
        XCTAssertEqual(mix.rms, loud.rms * 0.5, accuracy: 0.025)
        let timedMixURL = root.appendingPathComponent("mix-timed.mov")
        try await AppleTimedMovie.export(try TimedEdit(plan, game: game, base: root), to: timedMixURL, frames: flat)
        let timedMix = try await readMovie(timedMixURL)
        XCTAssertEqual(timedMix.frames, timedInfo.frames)
        XCTAssertEqual(timedMix.rms, timedInfo.rms * 0.5, accuracy: 0.025)

        // 24 fps sample-accurate range export.
        let fps24URL = root.appendingPathComponent("fps24.mov")
        let fps24Report = try await AppleEditMovie.export(
            try EditPlayer(game, edit: edit), base: game, to: fps24URL, frames: flat, settings: settings,
            fps: 24, audio: true, frameRange: 1...3
        )
        XCTAssertEqual(fps24Report.frames, 3)

        // Out-of-bounds frameRange fails cleanly.
        do {
            _ = try await AppleEditMovie.export(
                try EditPlayer(game, edit: edit), base: game, to: root.appendingPathComponent("oob.mov"),
                frames: flat, settings: settings, fps: 30, audio: false, frameRange: 20...30
            )
            XCTFail("Expected invalidSettings for out-of-range movie frameRange")
        } catch let error as AppleMovie.Failure {
            XCTAssertEqual(error, .invalidSettings)
        }
    }
    #endif

    func testWaveformPeakDeterminismAndLooping() throws {
        let frames = (0..<1000).map { i -> V2 in
            let s = sinf(Float(i) * 2 * .pi * 5 / 1000.0)
            return V2(s, s * 0.5) // mono = 0.75 * s
        }
        let clip = try AudioClip(sampleRate: 10_000, frames: frames) // 0.1 s
        XCTAssertTrue(EditWaveform.peaks(for: clip, buckets: 0).isEmpty)

        let a = EditWaveform.peaks(for: clip, buckets: 50)
        let b = EditWaveform.peaks(for: clip, buckets: 50)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.count, 50)
        for p in a { XCTAssertLessThanOrEqual(p.min, p.max) }
        XCTAssertGreaterThan(a.map(\.max).max() ?? 0, 0.7)
        XCTAssertLessThan(a.map(\.min).min() ?? 0, -0.7)

        // Non-looping past end yields silence.
        let past = EditWaveform.peaks(for: clip, buckets: 20, trimStart: 0.05, durationSeconds: 0.15, loop: false)
        XCTAssertEqual(past.last, WaveformPeak(min: 0, max: 0))

        // Looping past end stays non-silent, including when a bucket spans >= 1 full period.
        let looped = EditWaveform.peaks(for: clip, buckets: 4, trimStart: 0, durationSeconds: 2.0, loop: true)
        for p in looped {
            XCTAssertGreaterThan(p.max, 0.7)
            XCTAssertLessThan(p.min, -0.7)
        }
    }

    func testConstantSpeedCurveDiscontinuitiesIntegrateExactly() throws {
        // 16x for 2 ticks = 32 source ticks, then 0.1x for 80 ticks = 8 source ticks -> total 82 ticks.
        let stepCurve = Curve(keys: [
            CurveKey(tick: 0, value: 16.0, interpolation: .constant),
            CurveKey(tick: 2, value: 0.1, interpolation: .constant),
            CurveKey(tick: 85, value: 4.0, interpolation: .constant),
        ])
        let ramp = try EditSpeedRamp(curve: stepCurve, sourceCount: 40)
        XCTAssertEqual(ramp.duration, 82.0, accuracy: 1e-9)
        XCTAssertEqual(ramp.recordLength, 82)
        XCTAssertEqual(ramp.sourceOffset(at: 1.0), 16.0, accuracy: 1e-6)
        // Inside the single uniform LUT bucket straddling the 16x -> 0.1x corner,
        // linear interpolation stays within one bucket chord, then returns to exact.
        XCTAssertEqual(ramp.sourceOffset(at: 2.0), 32.0, accuracy: 0.05)
        XCTAssertEqual(ramp.sourceOffset(at: 3.0), 32.1, accuracy: 1e-6)
        XCTAssertEqual(ramp.sourceOffset(at: 42.0), 36.0, accuracy: 1e-6)
        XCTAssertEqual(ramp.sourceOffset(at: 82.0), 40.0, accuracy: 1e-9)
        // Tail spans 82..87: 3 ticks at 0.1x (0.3) + 2 ticks at 4.0x (8.0) = 8.3.
        XCTAssertEqual(ramp.tailOffset(after: 5.0), 8.3, accuracy: 1e-9)
    }
}
