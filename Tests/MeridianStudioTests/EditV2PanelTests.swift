#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import Meridian
@testable import MeridianStudio

final class EditV2PanelTests: XCTestCase {
    @MainActor func testSpeedGradeOverlaysAndAudioTracksUndoRedo() throws {
        let editor = try ShotFixture.editor()
        let tex = try Texture2D(width: 4, height: 4, pixels: [V4](repeating: V4(1, 1, 1, 1), count: 16))
        let snd = try AudioClip(sampleRate: 48_000, frames: [V2](repeating: V2(0.2, 0.2), count: 4_800))
        editor.game.register(texture: tex, as: "logo")
        editor.game.register(sound: snd, as: "bed")
        editor.game.environment.grade = CompositeStack(transform: .agx, layers: [
            CompositeLayer(name: "Warm", kind: .cdl(CDLGrade(slope: V3(1.2, 1.0, 0.8))))
        ])

        editor.newEdit()
        let baseDuration = try XCTUnwrap(editor.openEditTimeline?.duration)

        // Speed 0.5x extends first clip duration; undo restores.
        editor.setClipSpeed(0.5, on: 0)
        XCTAssertEqual(editor.openEdit?.clips[0].speed, 0.5)
        XCTAssertGreaterThan(editor.openEditTimeline?.duration ?? 0, baseDuration)
        editor.undo()
        XCTAssertNil(editor.openEdit?.clips[0].speed)
        XCTAssertEqual(editor.openEditTimeline?.duration, baseDuration)
        editor.redo()
        XCTAssertEqual(editor.openEdit?.clips[0].speed, 0.5)

        // Copy / toggle / clear clip and master grades with undo.
        editor.copySceneGradeToClip(0)
        XCTAssertEqual(editor.openEdit?.clips[0].grade, editor.game.environment.grade)
        editor.toggleClipGradeEnabled(on: 0)
        XCTAssertEqual(editor.openEdit?.clips[0].grade?.isEnabled, false)
        editor.setClipGrade(nil, on: 0)
        XCTAssertNil(editor.openEdit?.clips[0].grade)
        editor.undo()
        XCTAssertNotNil(editor.openEdit?.clips[0].grade)

        editor.copySceneGradeToEdit()
        XCTAssertEqual(editor.openEdit?.grade, editor.game.environment.grade)
        editor.toggleEditGradeEnabled()
        XCTAssertEqual(editor.openEdit?.grade?.isEnabled, false)
        editor.setEditGrade(nil)
        XCTAssertNil(editor.openEdit?.grade)
        editor.undo()
        XCTAssertNotNil(editor.openEdit?.grade)

        // Add / edit / remove overlays with undo/redo.
        editor.addOverlay(.text)
        editor.addOverlay(.image)
        XCTAssertEqual(editor.openEdit?.overlays?.count, 2)
        XCTAssertEqual(editor.openEdit?.overlays?[0].kind, .text)
        XCTAssertEqual(editor.openEdit?.overlays?[1].texture, "logo")
        editor.updateOverlay(0) { $0.text = "Updated Title" }
        XCTAssertEqual(editor.openEdit?.overlays?[0].text, "Updated Title")
        editor.removeOverlay(1)
        XCTAssertEqual(editor.openEdit?.overlays?.count, 1)
        editor.undo()
        XCTAssertEqual(editor.openEdit?.overlays?.count, 2)
        editor.removeOverlay(1)
        editor.removeOverlay(0)
        XCTAssertNil(editor.openEdit?.overlays)

        // Add / edit / remove audio track with undo/redo.
        editor.addAudioTrack(audio: "bed")
        XCTAssertEqual(editor.openEdit?.audioTracks?.count, 1)
        editor.updateAudioTrack(0) { $0.gain = 0.6; $0.loop = true }
        XCTAssertEqual(editor.openEdit?.audioTracks?[0].gain, 0.6)
        XCTAssertEqual(editor.openEdit?.audioTracks?[0].loop, true)
        editor.removeAudioTrack(0)
        XCTAssertNil(editor.openEdit?.audioTracks)
        editor.undo()
        XCTAssertEqual(editor.openEdit?.audioTracks?.count, 1)
    }

    @MainActor func testSpeedCurveGainCurveOverlayTracksWaveformsAndSnapshot() async throws {
        let editor = try ShotFixture.editor()
        let wave = try AudioClip(sampleRate: 48_000, frames: (0..<96_000).map { i in
            let t = Float(i) / 48_000.0
            let env = 0.25 + 0.7 * (0.5 + 0.5 * sinf(t * 2 * .pi * 3.0))
            let s = env * sinf(t * 2 * .pi * 180.0)
            return V2(s, s * 0.85)
        })
        editor.game.register(sound: wave, as: "score")
        editor.newEdit()
        editor.shots.clip = 0

        // Speed ramp toggle, add/move (single undo gesture)/interpolation/remove.
        editor.toggleClipSpeedCurve(on: 0)
        XCTAssertNotNil(editor.openEdit?.clips[0].speedCurve)
        XCTAssertNil(editor.openEdit?.clips[0].speed)
        XCTAssertEqual(editor.openEdit?.clips[0].speedCurve?.keys.count, 2)

        editor.addClipSpeedKey(on: 0, tick: 15, value: 0.5)
        XCTAssertEqual(editor.openEdit?.clips[0].speedCurve?.keys.count, 3)

        let startEdit = try XCTUnwrap(editor.openEdit)
        let startCurve = try XCTUnwrap(startEdit.clips[0].speedCurve)
        editor.moveClipSpeedKey(on: 0, key: 1, tick: 18, value: 2.0, from: startCurve, startEdit: startEdit)
        editor.moveClipSpeedKey(on: 0, key: 1, tick: 20, value: 3.0, from: startCurve, startEdit: startEdit)
        editor.endEditDrag("Move speed key")
        XCTAssertEqual(editor.openEdit?.clips[0].speedCurve?.keys[1].value ?? 0, 3.0, accuracy: 1e-4)
        // One undo reverts the whole drag gesture.
        editor.undo()
        XCTAssertEqual(editor.openEdit?.clips[0].speedCurve?.keys[1].value ?? 0, 0.5, accuracy: 1e-4)
        editor.redo()
        editor.setClipSpeedKeyInterpolation(on: 0, key: 1, .bezier)
        XCTAssertEqual(editor.openEdit?.clips[0].speedCurve?.keys[1].interpolation, .bezier)
        editor.removeClipSpeedKey(on: 0, key: 1)
        XCTAssertEqual(editor.openEdit?.clips[0].speedCurve?.keys.count, 2)
        // Put a curved ramp back for visual snapshot.
        editor.setClipSpeedCurve(Curve(keys: [
            CurveKey(tick: 0, value: 0.5, interpolation: .linear),
            CurveKey(tick: 25, value: 2.5, interpolation: .linear),
            CurveKey(tick: 50, value: 0.75, interpolation: .linear)
        ]), on: 0)

        // Multi-track overlay ordering & normalization.
        editor.addOverlay(.text)
        editor.updateOverlay(0) { $0.text = "Lower Third"; $0.start = 0; $0.duration = 40 }
        editor.addOverlay(.text)
        editor.updateOverlay(1) { $0.text = "Top Title"; $0.start = 10; $0.duration = 40 }
        editor.setOverlayTrack(2, on: 1)
        XCTAssertEqual(editor.openEdit?.overlays?[1].track, 2)
        editor.setOverlayTrack(0, on: 1)
        XCTAssertNil(editor.openEdit?.overlays?[1].track, "track 0 normalizes to nil")
        editor.undo()
        XCTAssertEqual(editor.openEdit?.overlays?[1].track, 2)

        // Audio track gainCurve & waveform cache.
        editor.addAudioTrack(audio: "score")
        editor.updateAudioTrack(0) { $0.start = 0; $0.duration = 60 }
        editor.toggleAudioGainCurve(on: 0, duration: 60)
        XCTAssertEqual(editor.openEdit?.audioTracks?[0].gainCurve?.keys.count, 2)
        editor.addAudioGainKey(on: 0, tick: 20, value: 2.4)
        let gStartEdit = try XCTUnwrap(editor.openEdit)
        let gStartCurve = try XCTUnwrap(gStartEdit.audioTracks?[0].gainCurve)
        editor.moveAudioGainKey(on: 0, key: 1, tick: 24, value: 0.35, from: gStartCurve, startEdit: gStartEdit)
        editor.moveAudioGainKey(on: 0, key: 1, tick: 30, value: 0.25, from: gStartCurve, startEdit: gStartEdit)
        editor.endEditDrag("Move gain key")
        XCTAssertEqual(editor.openEdit?.audioTracks?[0].gainCurve?.keys[1].value ?? 0, 0.25, accuracy: 1e-4)
        editor.undo()
        XCTAssertEqual(editor.openEdit?.audioTracks?[0].gainCurve?.keys[1].value ?? 0, 2.4, accuracy: 1e-4)
        editor.redo()
        editor.setAudioGainKeyInterpolation(on: 0, key: 1, .bezier)
        XCTAssertEqual(editor.openEdit?.audioTracks?[0].gainCurve?.keys[1].interpolation, .bezier)
        editor.removeAudioGainKey(on: 0, key: 2)
        XCTAssertEqual(editor.openEdit?.audioTracks?[0].gainCurve?.keys.count, 2)
        editor.addAudioGainKey(on: 0, tick: 48, value: 1.8)

        let p1 = editor.shotCache.waveformPeaks(for: wave, audio: "score", buckets: 64,
                                                trimStart: 0, durationSeconds: 1.0, loop: false, token: editor.token)
        let p2 = editor.shotCache.waveformPeaks(for: wave, audio: "score", buckets: 64,
                                                trimStart: 0, durationSeconds: 1.0, loop: false, token: editor.token)
        XCTAssertEqual(p1, p2)
        XCTAssertEqual(p1.count, 64)

        // Render EditPanel offscreen and verify non-empty bitmap.
        func snapshot(_ tab: EditInspectorTab) -> NSBitmapImageRep? {
            let view = EditPanel(editor: editor, inspector: tab)
                .frame(width: 1240, height: 268)
                .preferredColorScheme(.dark)
            let hosting = NSHostingView(rootView: view)
            hosting.appearance = NSAppearance(named: .darkAqua)
            hosting.frame = NSRect(x: 0, y: 0, width: 1240, height: 268)
            hosting.layoutSubtreeIfNeeded()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            return rep
        }
        let audioRep = try XCTUnwrap(snapshot(.audio))
        XCTAssertGreaterThanOrEqual(audioRep.pixelsWide, 1240)
        XCTAssertGreaterThanOrEqual(audioRep.pixelsHigh, 268)
        let clipRep = try XCTUnwrap(snapshot(.clip))
        let overlaysRep = try XCTUnwrap(snapshot(.overlays))
        if let dir = ProcessInfo.processInfo.environment["MERIDIAN_DUMP_PNG_DIR"] {
            let base = URL(fileURLWithPath: dir)
            try audioRep.representation(using: .png, properties: [:])?.write(to: base.appendingPathComponent("edit-panel-audio.png"))
            try clipRep.representation(using: .png, properties: [:])?.write(to: base.appendingPathComponent("edit-panel-clip.png"))
            try overlaysRep.representation(using: .png, properties: [:])?.write(to: base.appendingPathComponent("edit-panel-overlays.png"))
        }
    }

    func testRampedClipTrimAndRollIntegrateSpeedCurve() throws {
        let cut = Cutscene(duration: 600, cameras: [CameraKey(tick: 0, position: D3(0, 1, 5))])
        let ops = EditOperations(sequences: ["main": cut])
        let rampCurve = Curve(keys: [
            CurveKey(tick: 0, value: 1.0, interpolation: .linear),
            CurveKey(tick: 120, value: 4.0, interpolation: .linear),
        ])
        let rampedClip = EditClip(sequence: "main", start: 0, end: 300, speedCurve: rampCurve)
        let normalClip = EditClip(sequence: "main", start: 200, end: 300)
        let edit = Edit(clips: [rampedClip, normalClip], fps: 60)
        let initial = try ops.spans(edit)
        XCTAssertEqual(initial[0].record.count, 120)
        let total = initial[0].record.count + initial[1].record.count

        // Shortening tail by 30 record ticks lands on 90 ticks (not ~100 from averageSpeed).
        let trimmed = try ops.trimming(0, tail: true, by: -30, mode: .ripple, in: edit)
        let trimmedSpans = try ops.spans(trimmed)
        XCTAssertEqual(trimmedSpans[0].record.count, 90)

        // Rolling the cut left by 30 ticks preserves combined duration.
        let rolled = try ops.trimming(0, tail: true, by: -30, mode: .roll, in: edit)
        let rolledSpans = try ops.spans(rolled)
        XCTAssertEqual(rolledSpans[0].record.count + rolledSpans[1].record.count, total)
        XCTAssertEqual(rolledSpans[0].record.count, 90)
    }
}
#endif
