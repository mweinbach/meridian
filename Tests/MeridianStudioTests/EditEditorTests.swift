#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class EditEditorTests: XCTestCase {
    /// Two sequences of 120 ticks; `s` has shots a 0..<40, b 40..<80, c 80..<120.
    private func operations() -> EditOperations {
        var s = Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: .zero)])
        s.shots = [Shot(name: "a", start: 0, end: 40), Shot(name: "b", start: 40, end: 80), Shot(name: "c", start: 80, end: 120)]
        return EditOperations(sequences: ["s": s, "t": Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: .zero)])])
    }

    private func cut(_ fps: Int = 24) -> Edit {
        Edit(clips: [EditClip(sequence: "s", shot: "a"), EditClip(sequence: "s", shot: "b"), EditClip(sequence: "t", start: 20, end: 70)], fps: fps)
    }

    func testFrameEditsConformAtEveryRate() throws {
        let ops = operations()
        for fps in [24, 25, 30, 60] {
            let rate = FrameRate(fps: fps)
            let one = Int(rate.tick(frame: 1))
            var edit = Edit(clips: [EditClip(sequence: "t", start: 0, end: 60),
                                    EditClip(sequence: "t", start: 60, end: 120)], fps: fps, handles: one)
            edit = try ops.trimming(0, tail: true, by: -one, mode: .roll, in: edit)
            edit = try ops.trimming(1, tail: false, by: -one, mode: .ripple, in: edit)
            edit = try ops.setting(.dissolve, ticks: one, on: 1, in: edit)
            edit = try ops.setting(.fadeOut, ticks: one, on: 1, in: edit)
            let conform = EditConform(title: "Frame", fps: fps, handles: one)
            let events = try EditExport.events(edit, sequences: ops.sequences, conform: conform)
            XCTAssertEqual(events[0].recordOut, fps - 1)
            XCTAssertEqual(events[1].sourceIn, fps)
            XCTAssertEqual(events[1].recordOut, 2 * fps - 1)
            XCTAssertEqual(events[1].dissolve, 1)
            XCTAssertEqual(events[1].fadeOut, 1)
            XCTAssertEqual(EditExport.record(one, fps: fps), "01:00:00:01")

            var slip = Edit(clips: [EditClip(sequence: "t", start: 0, end: one)], fps: fps)
            for frame in 1...fps {
                slip = try ops.slipping(0, by: one, in: slip)
                let event = try XCTUnwrap(EditExport.events(slip, sequences: ops.sequences, conform: conform).first)
                XCTAssertEqual(event.sourceIn, frame)
                XCTAssertEqual(event.sourceOut, frame + 1)
                XCTAssertEqual(event.recordOut, 1)
            }
        }
    }

    func testRippleTrimMovesLaterClipsAndSnapsToFrames() throws {
        let ops = operations()
        let trimmed = try ops.trimming(0, tail: true, by: -12, mode: .ripple, in: cut())
        XCTAssertEqual(trimmed.clips[0].trimEnd, 13, "five frames from the end places the out point at tick 28")
        let spans = try ops.spans(trimmed)
        XCTAssertEqual(spans.map(\.record), [0..<28, 28..<68, 68..<118], "everything after ripples earlier")
        let head = try ops.trimming(1, tail: false, by: -10, mode: .ripple, in: cut())
        XCTAssertEqual(head.clips[1].trimStart, 10)
        XCTAssertThrowsError(try ops.trimming(0, tail: true, by: -60, mode: .ripple, in: cut()), "a clip keeps at least a tick")
        let grown = try ops.trimming(2, tail: true, by: 30, mode: .ripple, in: cut())
        XCTAssertEqual(try ops.spans(grown)[2].source, 20..<100, "a range clip can grow into its sequence")
    }

    func testRollMovesACutWithoutChangingTheEditLength() throws {
        let ops = operations()
        var e = cut()
        e.clips[0].trimEnd = 20
        e.clips[1].trimStart = 10
        let rolled = try ops.trimming(0, tail: true, by: 10, mode: .roll, in: e)
        let spans = try ops.spans(rolled)
        XCTAssertEqual(spans[0].source, 0..<30)
        XCTAssertEqual(spans[1].source, 60..<80, "the incoming clip starts later by the same ticks")
        XCTAssertEqual(try ops.spans(e).last?.record.upperBound, spans.last?.record.upperBound, "the edit keeps its length")
        let back = try ops.trimming(1, tail: false, by: 10, mode: .roll, in: rolled)
        XCTAssertEqual(try ops.spans(back).map(\.source), try ops.spans(e).map(\.source), "rolling a head is the same cut")
    }

    func testSlipMovesTheSourceUnderAFixedLength() throws {
        let ops = operations()
        var e = cut()
        e.clips[1].trimStart = 10
        e.clips[1].trimEnd = 10
        let slipped = try ops.slipping(1, by: 5, in: e)
        let span = try ops.spans(slipped)[1]
        XCTAssertEqual(span.source, 55..<75)
        XCTAssertEqual(span.record, try ops.spans(e)[1].record)
        XCTAssertEqual(try ops.spans(try ops.slipping(1, by: 100, in: e))[1].source, 60..<80, "a shot clip slips within its shot")
        let range = try ops.slipping(2, by: 30, in: e)
        XCTAssertEqual(try ops.spans(range)[2].source, 50..<100, "a range clip slips through its sequence")
        XCTAssertEqual(try ops.spans(try ops.slipping(2, by: 300, in: e))[2].source, 70..<120)
    }

    func testReorderInsertRemoveAndTransitions() throws {
        let ops = operations()
        var e = try ops.setting(.dissolve, ticks: 12, on: 1, in: cut())
        XCTAssertEqual(e.clips[1].dissolve, 13)
        e = try ops.moving(1, to: 0, in: e)
        XCTAssertEqual(e.clips.map(\.label), ["b", "a", "t"])
        XCTAssertNil(e.clips[0].dissolve, "the first clip never dissolves")
        XCTAssertThrowsError(try ops.setting(.dissolve, ticks: 10, on: 0, in: e))
        e = try ops.setting(.fadeIn, ticks: 20, on: 0, in: e)
        XCTAssertEqual(e.clips[0].fadeIn, 20)
        e = try ops.setting(.fadeOut, ticks: 20, on: 2, in: e)
        XCTAssertEqual(e.clips[2].fadeOut, 20)
        e = try ops.setting(.cut, ticks: 0, on: 0, in: e)
        XCTAssertNil(e.clips[0].fadeIn)
        e = try ops.inserting(EditClip(sequence: "s", shot: "c"), into: e, at: 1)
        XCTAssertEqual(e.clips.map(\.label), ["b", "c", "a", "t"])
        XCTAssertThrowsError(try ops.inserting(EditClip(sequence: "s", shot: "zz"), into: e), "the core rejects a missing shot")
        XCTAssertNil(try ops.removing(0, from: Edit(clips: [EditClip(sequence: "s", shot: "a")])), "removing the last clip removes the edit")
    }

    func testLayoutHitTestsClipsEdgesAndHandles() throws {
        let ops = operations()
        var e = cut()
        e.clips[1].dissolve = 10
        let spans = try ops.spans(e)
        let layout = EditLayout(spans: spans, axis: TimeAxis(start: 0, ticksPerPoint: 0.5))
        let y = EditLayout.ruler + 20
        XCTAssertEqual(layout.hit(CGPoint(x: 20, y: y)), .clip(0))
        XCTAssertEqual(layout.hit(CGPoint(x: 1, y: y)), .head(0))
        XCTAssertEqual(layout.hit(CGPoint(x: layout.rect(0).maxX - 2, y: y)), .tail(0))
        XCTAssertEqual(layout.hit(CGPoint(x: layout.rect(1).minX + 2, y: y)), .head(1), "past the cut is the next clip's head")
        let handle = try XCTUnwrap(layout.handles(1).first)
        XCTAssertEqual(handle.0, .dissolve(1))
        XCTAssertEqual(layout.hit(handle.1), .dissolve(1), "handles win over bodies")
        XCTAssertNil(layout.hit(CGPoint(x: 20, y: 4)), "the ruler is not a clip")
        XCTAssertEqual(layout.slot(at: 0), 0)
        XCTAssertEqual(layout.slot(at: 1000), 3)

        // Audio crossfades: both clips sound through the dissolve.
        let timeline = try e.timeline(ops.sequences)
        let gains = timeline.gains(samples: 300)
        let overlap = (gains[0] ?? []).map(\.tick).filter { t in (gains[1] ?? []).contains { $0.tick == t } }
        XCTAssertFalse(overlap.isEmpty)
    }

    @MainActor func testEditPanelChangesAreSingleUndoSteps() throws {
        let editor = try ShotFixture.editor()
        let steps = editor.history.undo.count
        editor.newEdit()
        XCTAssertEqual(editor.shots.edit, "Edit 1")
        XCTAssertEqual(editor.openEdit?.clips.map(\.label), ["wide", "close"])
        XCTAssertEqual(editor.openEdit?.fps, 30)
        editor.shots.clip = 0
        editor.appendClip(ShotReference(sequence: "scene", shot: "close"))
        XCTAssertEqual(editor.openEdit?.clips.map(\.label), ["wide", "close", "close"])
        editor.setTransition(.dissolve, ticks: 10, on: 1)
        editor.moveClip(2, to: 0)
        XCTAssertEqual(editor.openEdit?.clips.map(\.label), ["close", "wide", "close"])
        XCTAssertEqual(editor.history.undo.count, steps + 4)

        let start = try XCTUnwrap(editor.openEdit)
        let ops = editor.editOperations
        editor.dragEdit(from: start) { try ops.trimming(0, tail: true, by: -10, mode: .ripple, in: $0) }
        editor.dragEdit(from: start) { try ops.trimming(0, tail: true, by: -20, mode: .ripple, in: $0) }
        editor.endEditDrag("Ripple clip")
        XCTAssertEqual(editor.openEdit?.clips[0].trimEnd, 20)
        XCTAssertEqual(editor.history.undo.count, steps + 5)
        editor.undo()
        XCTAssertNil(editor.openEdit?.clips[0].trimEnd)

        editor.renameEdit("Edit 1", to: "Final")
        XCTAssertEqual(editor.shots.edit, "Final")
        XCTAssertNotNil(editor.game.edits["Final"])
        editor.deleteEdit()
        XCTAssertTrue(editor.game.edits.isEmpty)
        editor.undo()
        XCTAssertNotNil(editor.game.edits["Final"])
    }

    @MainActor func testScrubbingAndPlayingTheEditLeaveTheDocumentAlone() throws {
        let editor = try ShotFixture.editor()
        try editor.game.setEdit(Edit(clips: [EditClip(sequence: "scene", shot: "close"), EditClip(sequence: "scene", shot: "wide")]), named: "cut")
        editor.openEditNamed("cut")
        let saved = try editor.game.save()
        editor.setEditTick(10)
        let scrub = try XCTUnwrap(editor.presented.camera)
        XCTAssertEqual(scrub.position, try XCTUnwrap(editor.game.cameraView("cam A")).position, "the close-up shows through cam A")
        XCTAssertTrue(editor.lookingThrough)
        editor.setEditTick(70)
        XCTAssertEqual(try XCTUnwrap(editor.presented.camera).position.z, 6, accuracy: 0.1, "the wide shot uses the sequence camera")

        editor.setEditTick(0)
        editor.toggleEditPlayback()
        XCTAssertTrue(editor.shots.playingEdit)
        editor.advanceEdit(by: 15)
        XCTAssertEqual(editor.shots.editTick, 15)
        XCTAssertNotNil(editor.presented.camera)
        editor.advanceEdit(by: 200)
        XCTAssertFalse(editor.shots.playingEdit, "play stops at the end")
        XCTAssertEqual(editor.shots.editTick, 119)
        editor.stopTransport()
        XCTAssertEqual(try editor.withFreeCamera { try editor.game.save() }, saved, "saves keep the free view")
        XCTAssertNil(editor.game.playback)

        editor.shots.previewEdit = false
        _ = editor.presented
        XCTAssertFalse(editor.lookingThrough)
        XCTAssertNil(editor.shotCache.freeCamera, "the free view comes back")
    }
}
#endif
