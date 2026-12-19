#if os(macOS)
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
}
#endif
