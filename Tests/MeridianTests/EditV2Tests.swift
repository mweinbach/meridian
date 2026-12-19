import Foundation
import XCTest
@testable import Meridian
#if os(macOS)
import AVFoundation
import CoreGraphics
#endif

final class EditV2Tests: XCTestCase {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("meridian-edit-v2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func stage() throws -> Game {
        let game = Game(seed: 7, terrain: false)
        game.environment.soundMix = SoundMix(master: 0, ambience: 0, effects: 0, interface: 0)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                               scale: V3(12, 1, 12), color: V3(0.45, 0.45, 0.48), roughness: 0.7))
        try game.upsert(Entity(id: "hero", mesh: "sphere", position: D3(-1.5, 0.8, 0),
                               scale: V3(1.2, 1.2, 1.2), velocity: D3(1.5, 0, 0),
                               color: V3(0.75, 0.72, 0.68), roughness: 0.4))
        try game.upsert(Entity(id: "pillar", mesh: "cube", position: D3(1.6, 1.0, -0.8),
                               scale: V3(0.9, 2.0, 0.9), color: V3(0.62, 0.64, 0.68), roughness: 0.5))
        var cut = Cutscene(duration: 180, cameras: [
            CameraKey(tick: 0, position: D3(0, 1.8, 5.5), yaw: 0, pitch: -0.18, fovY: 0.9),
            CameraKey(tick: 179, position: D3(0.6, 1.8, 5.0), yaw: 0.08, pitch: -0.18, fovY: 0.9),
        ])
        cut.shots = [
            Shot(name: "a", start: 0, end: 60),
            Shot(name: "b", start: 60, end: 120),
            Shot(name: "c", start: 120, end: 180),
        ]
        try game.setCutscene(cut, named: "main")
        return game
    }

    private func constantClip(sampleRate: Int, seconds: Double, left: Float, right: Float) throws -> AudioClip {
        let count = Int((Double(sampleRate) * seconds).rounded())
        return try AudioClip(sampleRate: sampleRate, frames: [V2](repeating: V2(left, right), count: count))
    }

    private func rampClip(sampleRate: Int, seconds: Double) throws -> AudioClip {
        let count = max(2, Int((Double(sampleRate) * seconds).rounded()))
        let frames = (0..<count).map { i -> V2 in
            let v = Float(i) / Float(count - 1)
            return V2(v, v)
        }
        return try AudioClip(sampleRate: sampleRate, frames: frames)
    }

    private func badgeTexture(size: Int = 64) throws -> Texture2D {
        var pixels = [V4](repeating: .zero, count: size * size)
        let c = Float(size - 1) * 0.5
        let rOuter = Float(size) * 0.44
        let rInner = Float(size) * 0.22
        for y in 0..<size {
            for x in 0..<size {
                let dx = Float(x) - c, dy = Float(y) - c
                let d = (dx * dx + dy * dy).squareRoot()
                if d <= rOuter {
                    let edge = min(1, max(0, rOuter - d + 0.5))
                    if d <= rInner {
                        pixels[y * size + x] = V4(0.95, 0.72, 0.12, edge)
                    } else {
                        pixels[y * size + x] = V4(0.08, 0.62, 0.78, edge * 0.9)
                    }
                }
            }
        }
        return try Texture2D(width: size, height: size, pixels: pixels)
    }

    func testSpeedScalesDurationMapsFractionalSourceTickAndValidatesDissolve() throws {
        let game = try stage()
        var slow = EditClip(sequence: "main", start: 10, end: 50) // 40 source ticks
        slow.speed = 0.5
        var fast = EditClip(sequence: "main", start: 60, end: 100) // 40 source ticks
        fast.speed = 2.0
        fast.dissolve = 8
        let edit = Edit(clips: [slow, fast], fps: 30)
        let timeline = try edit.timeline(game.cutscenes)
        XCTAssertEqual(timeline.spans[0].length, 80, "0.5x doubles 40 ticks to 80")
        XCTAssertEqual(timeline.spans[1].length, 20, "2.0x halves 40 ticks to 20")
        XCTAssertEqual(timeline.duration, 100)

        var prevSource = -Double.infinity
        for t in 0..<80 {
            let layer = try XCTUnwrap(timeline.layers(at: t).last)
            XCTAssertGreaterThanOrEqual(layer.sourceTick, prevSource)
            XCTAssertGreaterThanOrEqual(layer.sourceTick, 10.0)
            XCTAssertLessThanOrEqual(layer.sourceTick, 49.0)
            XCTAssertTrue((10...49).contains(layer.tick))
            prevSource = layer.sourceTick
        }
        XCTAssertEqual(timeline.layers(at: 1)[0].sourceTick, 10.5, accuracy: 1e-12)
        XCTAssertEqual(timeline.layers(at: 79)[0].sourceTick, 49.0, accuracy: 1e-12)

        // Sub-tick slow-mo at 0.25x advances smoothly.
        var quarter = EditClip(sequence: "main", start: 0, end: 20)
        quarter.speed = 0.25
        let qTimeline = try Edit(clips: [quarter]).timeline(game.cutscenes)
        XCTAssertEqual(qTimeline.duration, 80)
        XCTAssertEqual(qTimeline.layers(time: 1)[0].tick, 0.25, accuracy: 1e-12)
        XCTAssertEqual(qTimeline.layers(time: 2)[0].tick, 0.5, accuracy: 1e-12)
        XCTAssertEqual(qTimeline.layers(time: 3)[0].tick, 0.75, accuracy: 1e-12)

        // EditPlayer advances source ticks without over-stepping at 0.5x or under-stepping at 2.0x.
        let player = try EditPlayer(game, edit: edit)
        for _ in 0..<5 { try player.step() }
        XCTAssertEqual(try player.game(clip: 0).playback?.tick, timeline.layers(at: 5)[0].tick)
        for _ in 5..<85 { try player.step() }
        let fastLayer = try XCTUnwrap(timeline.layers(at: 85).first { $0.clip == 1 })
        XCTAssertEqual(try player.game(clip: 1).playback?.tick, fastLayer.tick)

        // Dissolve bounds respect scaled record length (20 ticks at 2.0x).
        var tooLongDissolve = fast
        tooLongDissolve.dissolve = 22
        XCTAssertThrowsError(try Edit(clips: [slow, tooLongDissolve]).timeline(game.cutscenes))

        // Outgoing 2.0x clip near end of sequence needs ceil(dissolve * 2.0) tail ticks.
        var nearEnd = EditClip(sequence: "main", start: 130, end: 170) // 10 source ticks left
        nearEnd.speed = 2.0
        var incoming = EditClip(sequence: "main", start: 0, end: 40)
        incoming.dissolve = 6 // needs 12 source ticks > 10
        XCTAssertThrowsError(try Edit(clips: [nearEnd, incoming]).timeline(game.cutscenes))
        incoming.dissolve = 5 // needs 10 source ticks <= 10
        XCTAssertNoThrow(try Edit(clips: [nearEnd, incoming]).timeline(game.cutscenes))

        // Out-of-range speed rejected.
        var badLow = EditClip(sequence: "main", start: 0, end: 10); badLow.speed = 0.05
        var badHigh = EditClip(sequence: "main", start: 0, end: 10); badHigh.speed = 20
        XCTAssertThrowsError(try Edit(clips: [badLow]).timeline(game.cutscenes))
        XCTAssertThrowsError(try Edit(clips: [badHigh]).timeline(game.cutscenes))
    }

    func testPerClipAndMasterGradesBlendInDissolveAndRespectPrecedence() throws {
        let game = try stage()
        let neutral = FrameRenderer(name: "flat", indirect: false) { _, settings, _ in
            HDRFrame(width: settings.renderWidth, height: settings.renderHeight,
                     pixels: [V3](repeating: V3(0.5, 0.5, 0.5), count: settings.renderWidth * settings.renderHeight))
        }
        let settings = try RenderSettings(width: 16, height: 16)
        let cool = CompositeStack(layers: [CompositeLayer(kind: .cdl(CDLGrade(slope: V3(0.2, 0.5, 1.8))))])
        let warm = CompositeStack(layers: [CompositeLayer(kind: .cdl(CDLGrade(slope: V3(1.8, 0.5, 0.2))))])
        let master = CompositeStack(exposure: 1.0) // multiplies blended result by 2 once

        var clipA = EditClip(sequence: "main", shot: "a", grade: cool)
        clipA.trimEnd = 0
        var clipB = EditClip(sequence: "main", shot: "b", grade: warm)
        clipB.dissolve = 10
        let edit = Edit(clips: [clipA, clipB], grade: master)

        let player = try EditPlayer(game, edit: edit)
        let frameA = try player.picture(neutral, settings: settings, display: true).pixels[0]
        // 0.5 * cool * 2 = (0.2, 0.5, 1.8)
        XCTAssertEqual(frameA.x, 0.2, accuracy: 1e-4)
        XCTAssertEqual(frameA.z, 1.8, accuracy: 1e-4)

        // Mid-dissolve tick 64: local = 4, mix = 4.5 / 10 = 0.45
        for _ in 0..<64 { player.skip() }
        let frameMid = try player.picture(neutral, settings: settings, display: true).pixels[0]
        let w = Float(0.45)
        let expectedR = (0.5 * 0.2 * (1 - w) + 0.5 * 1.8 * w) * 2
        let expectedB = (0.5 * 1.8 * (1 - w) + 0.5 * 0.2 * w) * 2
        XCTAssertEqual(frameMid.x, expectedR, accuracy: 1e-4)
        XCTAssertEqual(frameMid.z, expectedB, accuracy: 1e-4)

        // Disabled higher grade suppresses lower shot/scene grade.
        game.environment.grade = warm
        var disabledClip = EditClip(sequence: "main", shot: "a", grade: CompositeStack(enabled: false, layers: cool.layers))
        let suppressed = try EditPlayer(game, edit: Edit(clips: [disabledClip]))
            .picture(neutral, settings: settings, display: true).pixels[0]
        XCTAssertEqual(suppressed, V3(0.5, 0.5, 0.5), "disabled clip grade suppresses scene grade")

        // Disabled job grade suppresses clip, shot, scene and master grade.
        disabledClip.grade = cool
        let jobOff = try EditPlayer(game, edit: Edit(clips: [disabledClip], grade: master))
            .picture(neutral, settings: settings, display: true, grade: CompositeStack(enabled: false)).pixels[0]
        XCTAssertEqual(jobOff, V3(0.5, 0.5, 0.5))

        // Enabled job grade overrides clip grade and runs once.
        let jobOn = try EditPlayer(game, edit: Edit(clips: [clipA, clipB], grade: master))
            .picture(neutral, settings: settings, display: true, grade: warm).pixels[0]
        XCTAssertEqual(jobOn.x, 0.9, accuracy: 1e-4)
        XCTAssertEqual(jobOn.z, 0.1, accuracy: 1e-4)
    }

    func testOverlaysEnvelopesAnchorsMultilineClippingBoundsAndDeterminism() throws {
        var text = EditOverlay(kind: .text, start: 10, duration: 30, name: "title", text: "Hello\nWorld")
        text.fadeIn = 10
        text.fadeOut = 10
        text.opacity = 0.8
        text.fontSize = 180
        text.color = V3(1, 1, 1)
        text.background = V3(0.1, 0.2, 0.3)
        text.backgroundOpacity = 0.5
        text.padding = 20

        XCTAssertEqual(text.opacity(at: 9), 0)
        XCTAssertEqual(text.opacity(at: 40), 0)
        let fadeInMid = text.opacity(at: 14) // local = 4.5 -> 0.45 * 0.8 = 0.36
        XCTAssertEqual(fadeInMid, 0.36, accuracy: 1e-4)
        XCTAssertEqual(text.opacity(at: 20), 0.8, accuracy: 1e-4)
        let fadeOutMid = text.opacity(at: 35) // local = 25.5 -> 0.45 * 0.8 = 0.36
        XCTAssertEqual(fadeOutMid, 0.36, accuracy: 1e-4)

        let w = 240, h = 135
        func render(_ ov: EditOverlay, at tick: Int = 20, tex: Texture2D? = nil) -> [UInt8] {
            var rgb = [UInt8](repeating: 0, count: w * h * 3)
            EditOverlayRenderer.apply([ov], at: tick, toRGB8: &rgb, width: w, height: h,
                                      transform: .agx, texture: { _ in tex })
            return rgb
        }
        func bounds(_ rgb: [UInt8]) -> (minX: Int, maxX: Int, minY: Int, maxY: Int, count: Int) {
            var minX = w, maxX = -1, minY = h, maxY = -1, count = 0
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 3
                    if rgb[i] > 0 || rgb[i + 1] > 0 || rgb[i + 2] > 0 {
                        minX = min(minX, x); maxX = max(maxX, x)
                        minY = min(minY, y); maxY = max(maxY, y)
                        count += 1
                    }
                }
            }
            return (minX, maxX, minY, maxY, count)
        }

        // Determinism
        let run1 = render(text)
        let run2 = render(text)
        XCTAssertEqual(run1, run2)

        // Multi-line taller than single-line
        var single = text; single.text = "Hello"
        let bMulti = bounds(run1), bSingle = bounds(render(single))
        XCTAssertGreaterThan(bMulti.maxY - bMulti.minY, bSingle.maxY - bSingle.minY)

        // All 5 anchors place a solid image overlay at the exact expected quadrant/corner.
        let solid = try Texture2D(width: 8, height: 8, pixels: [V4](repeating: V4(1, 1, 1, 1), count: 64))
        var img = EditOverlay(kind: .image, start: 0, duration: 10, texture: "logo")
        img.position = [0.5, 0.5]
        img.scale = 0.2 // ~27x27 px
        for (anchor, check) in [
            (EditOverlayAnchor.center, { (b: (Int, Int, Int, Int, Int)) in b.0 < 120 && b.1 > 120 && b.2 < 67 && b.3 > 67 }),
            (.topLeft, { $0.0 >= 119 && $0.2 >= 66 }),
            (.topRight, { $0.1 <= 121 && $0.2 >= 66 }),
            (.bottomLeft, { $0.0 >= 119 && $0.3 <= 68 }),
            (.bottomRight, { $0.1 <= 121 && $0.3 <= 68 }),
        ] {
            img.anchor = anchor
            let b = bounds(render(img, at: 5, tex: solid))
            XCTAssertGreaterThan(b.count, 500, "\(anchor)")
            XCTAssertTrue(check(b), "anchor \(anchor) bounds \(b)")
            // Zero pixels modified outside the overlay rect.
            let expectedMax = Int(ceilf(27)) * Int(ceilf(27)) + 4 * 28
            XCTAssertLessThanOrEqual(b.count, expectedMax)
        }

        // Out-of-bounds clamping near corner never crashes and stays within frame.
        img.position = [0.99, 0.99]
        img.anchor = .topLeft
        let clipped = bounds(render(img, at: 5, tex: solid))
        XCTAssertGreaterThan(clipped.count, 0)
        XCTAssertLessThan(clipped.maxX, w)
        XCTAssertLessThan(clipped.maxY, h)

        // Post-display white stays crisp 255 even under AgX.
        var white = EditOverlay(kind: .text, start: 0, duration: 10, text: "H")
        white.fontSize = 256
        white.position = [0.5, 0.5]
        let whiteRGB = render(white, at: 5)
        XCTAssertEqual(whiteRGB.max(), 255)
    }

    func testAudioTracksMixFadeDuckLoopTrimAndValidate() throws {
        let game = try stage()
        let dc = try constantClip(sampleRate: 24_000, seconds: 2.0, left: 0.5, right: 0.25)
        let ramp = try rampClip(sampleRate: 48_000, seconds: 1.0)
        let short = try constantClip(sampleRate: 48_000, seconds: 0.1, left: 0.4, right: 0.4) // 6 ticks
        game.register(sound: dc, as: "dc")
        game.register(sound: ramp, as: "ramp")
        game.register(sound: short, as: "short")

        // Fade in / hold / fade out
        let faded = EditAudioClip(audio: "dc", start: 0, duration: 30, fadeIn: 10, fadeOut: 10, gain: 1.0)
        func rmsLeft(_ tracks: [EditAudioClip], tick: Int) -> Float {
            var buf = [Float](repeating: 0, count: 1600)
            EditAudioMixer.mix(tracks, at: tick, editDuration: 120, into: &buf, sound: game.sound)
            var sum: Float = 0
            for i in 0..<800 { sum += buf[i * 2] * buf[i * 2] }
            return (sum / 800).squareRoot()
        }
        let rStart = rmsLeft([faded], tick: 0)
        let rMid = rmsLeft([faded], tick: 15)
        let rEnd = rmsLeft([faded], tick: 29)
        XCTAssertLessThan(rStart, rMid * 0.2)
        XCTAssertEqual(rMid, 0.5, accuracy: 1e-4, "24 kHz resamples cleanly to unity gain")
        XCTAssertLessThan(rEnd, rMid * 0.2)

        // Stereo channel separation preserved.
        var stereo = [Float](repeating: 0, count: 1600)
        EditAudioMixer.mix([faded], at: 15, editDuration: 120, into: &stereo, sound: game.sound)
        XCTAssertEqual(stereo[0], 0.5, accuracy: 1e-4)
        XCTAssertEqual(stereo[1], 0.25, accuracy: 1e-4)

        // gainCurve ducking
        let duck = Curve(keys: [
            CurveKey(tick: 0, value: 1.0, interpolation: .linear),
            CurveKey(tick: 10, value: 0.2, interpolation: .linear),
            CurveKey(tick: 20, value: 1.0, interpolation: .linear),
        ])
        let ducked = EditAudioClip(audio: "dc", start: 0, duration: 30, gain: 1.0, gainCurve: duck)
        let rLoud = rmsLeft([ducked], tick: 0)
        let rDucked = rmsLeft([ducked], tick: 10)
        XCTAssertGreaterThan(rLoud, 0.45)
        XCTAssertLessThan(rDucked, 0.16)

        // loop wraps past end of short clip
        let looping = EditAudioClip(audio: "short", start: 0, duration: 30, gain: 1.0, loop: true)
        XCTAssertEqual(rmsLeft([looping], tick: 20), 0.4, accuracy: 1e-4)
        let nonLooping = EditAudioClip(audio: "short", start: 0, duration: 30, gain: 1.0, loop: false)
        XCTAssertEqual(rmsLeft([nonLooping], tick: 20), 0.0, accuracy: 1e-6)

        // trimStart offsets into ramp clip (0.5 s of 1.0 s ramp -> ~0.5)
        let trimmed = EditAudioClip(audio: "ramp", start: 0, trimStart: 0.5, duration: 10, gain: 1.0)
        var tBuf = [Float](repeating: 0, count: 1600)
        EditAudioMixer.mix([trimmed], at: 0, editDuration: 60, into: &tBuf, sound: game.sound)
        XCTAssertGreaterThan(tBuf[0], 0.49)
        XCTAssertLessThan(tBuf[0], 0.51)

        // Validation refusals for missing assets and invalid ranges.
        let clip = EditClip(sequence: "main", shot: "a")
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [clip], audioTracks: [EditAudioClip(audio: "missing", start: 0)]), named: "e"))
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [clip], audioTracks: [EditAudioClip(audio: "dc", start: -1)]), named: "e"))
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [clip], audioTracks: [EditAudioClip(audio: "dc", start: 0, gain: 5.0)]), named: "e"))
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [clip], audioTracks: [EditAudioClip(audio: "dc", start: 0, duration: 10, fadeIn: 6, fadeOut: 6)]), named: "e"))
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [clip], overlays: [EditOverlay(kind: .image, start: 0, duration: 10, texture: "missing")]), named: "e"))
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [clip], overlays: [EditOverlay(kind: .text, start: 0, duration: 10, text: "")]), named: "e"))
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [clip], overlays: [EditOverlay](repeating: EditOverlay(kind: .text, start: 0, duration: 10, text: "x"), count: 129)), named: "e"))
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [clip], audioTracks: [EditAudioClip](repeating: EditAudioClip(audio: "dc", start: 0), count: 65)), named: "e"))
    }

    func testBackwardCompatibilityOmitsNewKeysAndMatchesBaseline() throws {
        let game = try stage()
        let plain = Edit(clips: [EditClip(sequence: "main", shot: "a")], fps: 30)
        var emptyArrays = plain
        emptyArrays.overlays = []
        emptyArrays.audioTracks = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let d1 = try encoder.encode(plain)
        let d2 = try encoder.encode(emptyArrays)
        XCTAssertEqual(d1, d2)
        let json = String(decoding: d1, as: UTF8.self)
        for key in ["speed", "grade", "overlays", "audioTracks"] {
            XCTAssertFalse(json.contains("\"\(key)\""), "unexpected key \(key) in \(json)")
        }

        // EDL / OTIO emit speed and extra audio only when present.
        let conform = EditConform(title: "Cut", fps: 30)
        let edlPlain = try EditExport.edl(plain, sequences: game.cutscenes, conform: conform)
        XCTAssertFalse(edlPlain.contains("* SPEED:"))
        var retimed = plain
        retimed.clips[0].speed = 0.5
        retimed.audioTracks = [EditAudioClip(audio: "bed", start: 0, duration: 60)]
        let edlFast = try EditExport.edl(retimed, sequences: game.cutscenes, conform: conform)
        XCTAssertTrue(edlFast.contains("* SPEED: 0.5x"), edlFast)
        let otio = String(decoding: try EditExport.otio(retimed, sequences: game.cutscenes, conform: conform), as: UTF8.self)
        XCTAssertTrue(otio.contains("LinearTimeWarp.1"))
        XCTAssertTrue(otio.contains("\"Audio\""))
    }

    func testVisualShowcaseRendersCleanGradedDissolveSlowMoAndOverlays() throws {
        let game = try stage()
        game.register(texture: try badgeTexture(size: 96), as: "badge")
        let cool = CompositeStack(layers: [
            CompositeLayer(name: "Cool", kind: .cdl(CDLGrade(slope: V3(0.65, 0.92, 1.45), saturation: 1.15)))
        ])
        let warm = CompositeStack(layers: [
            CompositeLayer(name: "Warm", kind: .cdl(CDLGrade(slope: V3(1.55, 1.0, 0.55), saturation: 1.18)))
        ])
        let master = CompositeStack(transform: .agx, layers: [
            CompositeLayer(name: "Vignette", kind: .lens(LensGrade(vignette: 0.18)))
        ])
        var clipA = EditClip(sequence: "main", start: 0, end: 20, speed: 0.5, grade: cool) // 40 record ticks
        clipA.name = "CoolSlow"
        var clipB = EditClip(sequence: "main", start: 60, end: 90, grade: warm) // 30 record ticks
        clipB.name = "Warm"
        clipB.dissolve = 12 // dissolve at record ticks 40..<52

        var title = EditOverlay(kind: .text, start: 6, duration: 54, name: "LowerThird",
                                text: "Stormwatch — Chapter One\n0.5x Slow Motion & Graded Dissolve")
        title.fadeIn = 12
        title.fadeOut = 10
        title.fontSize = 36
        title.position = [0.06, 0.88]
        title.anchor = .bottomLeft
        title.color = V3(0.98, 0.96, 0.92)
        title.background = V3(0.03, 0.05, 0.09)
        title.backgroundOpacity = 0.72
        title.padding = 18

        var logo = EditOverlay(kind: .image, start: 0, duration: 70, name: "Watermark", texture: "badge")
        logo.position = [0.95, 0.07]
        logo.anchor = .topRight
        logo.scale = 0.14
        logo.opacity = 0.9

        let edit = Edit(clips: [clipA, clipB], fps: 30, grade: master, overlays: [title, logo])
        try game.setEdit(edit, named: "showcase")

        let envDir = ProcessInfo.processInfo.environment["MERIDIAN_EDIT_V2_VISUAL_DIR"]
        let outDir = try envDir.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? tempDir()
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        var item = RenderJobItem(output: "frame.####.png")
        item.edit = "showcase"
        item.width = envDir != nil ? 640 : 160
        item.height = envDir != nil ? 360 : 90
        item.fps = 30
        item.renderer = .software
        item.overwrite = true
        item.subTick = .blend

        let renderer = try FrameRenderer.portable(.software, samples: 1, bounces: 1)
        let plan = try item.plan()
        let report = try RenderSequence.render(plan, base: outDir, live: game, renderer: renderer)
        XCTAssertEqual(report.frames, 35)
        // Frame 6 (tick 10, mid fade-in of title, cool slow-mo), frame 14 (tick 26, full title),
        // frame 23 (tick 44, mid dissolve cool->warm), frame 31 (tick 60, warm clip B)
        for f in [6, 14, 23, 31] {
            let path = outDir.appendingPathComponent(String(format: "frame.%04d.png", f))
            XCTAssertTrue(FileManager.default.fileExists(atPath: path.path), path.path)
        }
        // Check a single PNG decode shows cool clip A bluer than warm clip B.
        let coolTex = try Texture2D(data: Data(contentsOf: outDir.appendingPathComponent("frame.0014.png")))
        let warmTex = try Texture2D(data: Data(contentsOf: outDir.appendingPathComponent("frame.0031.png")))
        let centerCool = coolTex.levels[0][coolTex.levels[0].height / 2 * coolTex.levels[0].width + coolTex.levels[0].width / 2]
        let centerWarm = warmTex.levels[0][warmTex.levels[0].height / 2 * warmTex.levels[0].width + warmTex.levels[0].width / 2]
        XCTAssertGreaterThan(centerCool.z - centerCool.x, 0.01, "clip A should be cool-tinted")
        XCTAssertGreaterThan(centerWarm.x - centerWarm.z, 0.01, "clip B should be warm-tinted")
    }

    #if os(macOS)
    private func meanRGB(_ image: CGImage) throws -> (r: Double, g: Double, b: Double) {
        let w = image.width, h = image.height
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let ptr = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var r = 0.0, g = 0.0, b = 0.0
        for i in 0..<(w * h) {
            r += Double(ptr[i * 4])
            g += Double(ptr[i * 4 + 1])
            b += Double(ptr[i * 4 + 2])
        }
        let n = Double(w * h)
        return (r / n, g / n, b / n)
    }

    @MainActor func testOfflineMovieExportAppliesGradeAndEditAudioEnvelope() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie encoding requires macOS 26") }
        let root = try tempDir()
        let game = try stage()
        let settings = try RenderSettings(width: 64, height: 36)
        let flat = FrameRenderer(name: "flat", indirect: false) { _, s, _ in
            HDRFrame(width: s.renderWidth, height: s.renderHeight,
                     pixels: [V3](repeating: V3(0.45, 0.45, 0.45), count: s.renderWidth * s.renderHeight))
        }
        let warm = CompositeStack(layers: [
            CompositeLayer(kind: .cdl(CDLGrade(slope: V3(2.2, 1.0, 0.25))))
        ])

        let baseURL = root.appendingPathComponent("base.mov")
        let gradedURL = root.appendingPathComponent("graded.mov")
        _ = try await AppleMovie.export(game, to: baseURL, frames: flat, settings: settings, ticks: 60,
                                        fps: 30, hud: false, audio: false, codec: .prores422HQ, transform: .agx)
        _ = try await AppleMovie.export(game, to: gradedURL, frames: flat, settings: settings, ticks: 60,
                                        fps: 30, hud: false, audio: false, codec: .prores422HQ, transform: .agx,
                                        grade: warm)

        func decodeFrame(_ url: URL, frame: Int) async throws -> (r: Double, g: Double, b: Double) {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            let img = try await gen.image(at: CMTime(value: Int64(frame), timescale: 30)).image
            return try meanRGB(img)
        }
        let baseMean = try await decodeFrame(baseURL, frame: 10)
        let gradedMean = try await decodeFrame(gradedURL, frame: 10)
        XCTAssertLessThan(abs(baseMean.r - baseMean.b), 6, "baseline neutral: \(baseMean)")
        XCTAssertGreaterThan(gradedMean.r - gradedMean.b, 60, "warm grade must shift R >> B: \(gradedMean)")

        // AppleMovie with depth-requiring mist layer succeeds via shared PassTracer.
        let mist = CompositeStack(layers: [
            CompositeLayer(kind: .mist(MistGrade(start: 0, depth: 5, color: V3(0, 1, 0), intensity: 0.9)))
        ])
        let mistURL = root.appendingPathComponent("mist.mov")
        _ = try await AppleMovie.export(game, to: mistURL, frames: try FrameRenderer.portable(.software, samples: 1, bounces: 1),
                                        settings: settings, ticks: 12, fps: 30, hud: false, audio: false,
                                        codec: .prores422HQ, transform: .agx, grade: mist)
        let mistMean = try await decodeFrame(mistURL, frame: 2)
        XCTAssertGreaterThan(mistMean.g, mistMean.r + 30, "mist tint applied: \(mistMean)")

        // AppleMovie with film grain advances frameIndex deterministically per movie frame.
        let grain = CompositeStack(layers: [
            CompositeLayer(kind: .lens(LensGrade(grain: 0.6, grainSize: 2, grainSeed: 19)))
        ])
        let grainURL = root.appendingPathComponent("grain.mov")
        _ = try await AppleMovie.export(game, to: grainURL, frames: flat, settings: settings, ticks: 10,
                                        fps: 30, hud: false, audio: false, codec: .prores422HQ, transform: .agx,
                                        grade: grain)
        func decodeBytes(_ url: URL, frame: Int) async throws -> [UInt8] {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            let img = try await gen.image(at: CMTime(value: Int64(frame), timescale: 30)).image
            let ctx = try XCTUnwrap(CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8,
                                              bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: img.width * img.height * 4))
        }
        let g0 = try await decodeBytes(grainURL, frame: 0)
        let g1 = try await decodeBytes(grainURL, frame: 1)
        XCTAssertNotEqual(g0, g1, "animated grain should differ between consecutive frames")

        // AppleTimedMovie honors job grade for a sequence/shot and edit grade for TimedEdit.
        var timedItem = RenderJobItem(output: "timed-graded.mov")
        timedItem.sequence = "main"
        timedItem.ticks = 12
        timedItem.width = 64
        timedItem.height = 36
        timedItem.fps = 30
        timedItem.codec = .prores422HQ
        timedItem.transform = .agx
        timedItem.audio = false
        timedItem.subTick = .blend
        timedItem.grade = warm
        let timedPlan = try timedItem.plan()
        let timedURL = root.appendingPathComponent("timed-graded.mov")
        let (timedGame, timedTicks) = try RenderSequence.prepare(timedPlan, base: root, game: try game.fork())
        _ = try await AppleTimedMovie.export(timedPlan, game: timedGame, ticks: timedTicks, base: root, to: timedURL, frames: flat)
        let timedMean = try await decodeFrame(timedURL, frame: 2)
        XCTAssertGreaterThan(timedMean.r - timedMean.b, 60, "timed movie grade applied: \(timedMean)")

        // AppleEditMovie with audio overlay writes non-silent stereo audio matching fade envelope.
        let tone = try AudioClip(sampleRate: 48_000, frames: (0..<48_000).map { i in
            let s = 0.5 * sinf(Float(i) * 2 * .pi * 440 / 48_000)
            return V2(s, s)
        })
        game.register(sound: tone, as: "bed")
        var text = EditOverlay(kind: .text, start: 0, duration: 60, text: "LIVE")
        text.fontSize = 180
        let edit = Edit(
            clips: [EditClip(sequence: "main", start: 0, end: 60, grade: warm)],
            fps: 30,
            overlays: [text],
            audioTracks: [EditAudioClip(audio: "bed", start: 0, duration: 60, fadeIn: 20, fadeOut: 20, gain: 0.8)]
        )
        let editURL = root.appendingPathComponent("edit.mov")
        let player = try EditPlayer(game, edit: edit)
        _ = try await AppleEditMovie.export(player, base: game, to: editURL, frames: flat, settings: settings,
                                            fps: 30, hud: false, audio: true, codec: .prores422HQ, transform: .agx)
        let asset = AVURLAsset(url: editURL)
        let loadedAudio = try await asset.loadTracks(withMediaType: .audio)
        let audioTrack = try XCTUnwrap(loadedAudio.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var samples = [Float]()
        while let buf = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buf) {
            let len = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: len / 4)
            _ = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: len, destination: $0.baseAddress!) }
            samples.append(contentsOf: chunk)
        }
        XCTAssertGreaterThan(samples.count, 40_000)
        func windowRMS(_ startFrame: Int, _ endFrame: Int) -> Float {
            let lo = max(0, startFrame * 2), hi = min(samples.count, endFrame * 2)
            guard hi > lo else { return 0 }
            var sum: Float = 0
            for i in lo..<hi { sum += samples[i] * samples[i] }
            return (sum / Float(hi - lo)).squareRoot()
        }
        let early = windowRMS(0, 3_000)
        let middle = windowRMS(20_000, 28_000)
        let late = windowRMS(44_000, 47_500)
        XCTAssertGreaterThan(middle, 0.15, "middle audio should be clearly audible")
        XCTAssertLessThan(early, middle * 0.45, "fadeIn should start quiet: early=\(early), middle=\(middle)")
        XCTAssertLessThan(late, middle * 0.45, "fadeOut should end quiet: late=\(late), middle=\(middle)")
    }
    #endif
}
