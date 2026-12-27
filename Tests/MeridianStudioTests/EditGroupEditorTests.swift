#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class EditGroupEditorTests: XCTestCase {
    @MainActor func testNewParentPreservesFractionalPictureRateAfterReload() throws {
        let editor = try ShotFixture.editor()
        for rate in PictureRate.choices where rate.denominator != 1 {
            let name = "Take \(rate.numerator)"
            var child = Edit(clips: [.init(sequence: "scene", shot: "wide")])
            child.pictureRate = rate
            try editor.game.setEdit(child, named: name)
            editor.openEditNamed(name)

            editor.insertNest(name, newParent: true)
            let parent = try XCTUnwrap(editor.shots.edit)
            XCTAssertEqual(editor.openEdit?.clips.first?.nestedEdit, name)
            XCTAssertEqual(editor.openEdit?.pictureRate, rate)

            let reopened = Game(terrain: false)
            try reopened.load(editor.game.save())
            XCTAssertEqual(reopened.edits[parent]?.pictureRate, rate)
            XCTAssertEqual(reopened.edits[parent]?.clips.first?.nestedEdit, name)
            XCTAssertEqual(try reopened.editTimeline(parent).duration, try reopened.editTimeline(name).duration)
        }
    }

    @MainActor func testRippleSplitAndFlattenOnlyChangeTheSelectedInstance() throws {
        let editor = try ShotFixture.editor()
        let source = Edit(clips: [.init(sequence: "scene", shot: "wide"), .init(sequence: "scene", shot: "close")], fps: 60)
        try editor.game.setEdit(source, named: "takes")
        let parent = Edit(clips: [EditClip(nestedEdit: "takes", start: 10, end: 100),
                                  EditClip(nestedEdit: "takes", start: 0, end: 20)], fps: 60)
        try editor.game.setEdit(parent, named: "film")
        editor.openEditNamed("film")
        editor.shots.clip = 0
        let ops = editor.editOperations
        let trimmed = try ops.trimming(0, tail: false, by: -5, mode: .ripple, in: parent)
        XCTAssertEqual(try ops.spans(trimmed).map(\.record), [0..<85, 85..<105])
        XCTAssertEqual(try ops.spans(trimmed)[0].source, 15..<100)
        editor.updateEdit("Ripple group") { _ in trimmed }
        editor.setEditTick(35)
        let count = editor.history.undo.count
        editor.splitGroup(0)
        let mix = try editor.game.editTimeline("film")
        XCTAssertEqual(mix.audio(at: 34).map(\.clip), mix.audio(at: 35).map(\.clip))
        XCTAssertEqual(mix.audio(at: 35).map(\.tick), [50])
        XCTAssertEqual(editor.history.undo.count, count + 1)
        XCTAssertEqual(editor.openEditTimeline?.spans.map(\.source), [15..<50, 50..<100, 0..<20])
        XCTAssertEqual(try editor.game.editTimeline("film").spans.map(\.source), [15..<50, 50..<60, 60..<100, 0..<20])
        editor.flattenGroup(1)
        XCTAssertEqual(editor.openEdit?.clips.compactMap(\.nestedEdit), ["takes", "takes"])
        XCTAssertEqual(editor.openEdit?.clips.compactMap(\.shot), ["wide", "close"])
        XCTAssertEqual(editor.game.edits["takes"], source)
        editor.undo()
        XCTAssertEqual(editor.openEdit?.clips.count, 3)
        editor.undo()
        XCTAssertEqual(editor.openEdit, trimmed)
        editor.undo()
        XCTAssertEqual(editor.openEdit, parent)
        editor.redo()
        XCTAssertEqual(editor.openEdit, trimmed)
        XCTAssertThrowsError(try ops.splitting(0, at: 0, in: parent))
        XCTAssertThrowsError(try ops.splitting(0, at: 90, in: parent))
    }

    @MainActor func testPlayheadSwitchScrubUndoAndRedoKeepTheMasterAndShotPins() throws {
        let editor = try ShotFixture.editor()
        let initial = Edit(clips: [EditClip(sequence: "scene", shot: "wide")], fps: 60)
        let group = try editor.editOperations.grouping(0, with: EditAngle(id: "B", sequence: "scene", shot: "close"), in: initial)
        try editor.game.setEdit(group, named: "sync")
        editor.openEditNamed("sync")
        editor.shots.clip = 0
        editor.setEditTick(12)
        let count = editor.history.undo.count
        editor.switchCamera("B", on: 0)
        let switched = try XCTUnwrap(editor.openEdit)
        XCTAssertEqual(editor.history.undo.count, count + 1)
        XCTAssertEqual(switched.clips[0].multicam?.master, "A")
        XCTAssertEqual(switched.clips[0].multicam?.switches.map(\.tick), [0, 12])
        XCTAssertEqual(editor.openEditTimeline?.spans.count, 1, "one block on the editable track")
        let preview = try XCTUnwrap(editor.editPreview())
        try preview.seek(to: 11)
        XCTAssertEqual(try preview.player.game(clip: 0).currentShot?.name, "wide")
        try preview.seek(to: 12)
        XCTAssertEqual(try preview.player.game(clip: 1).currentShot?.name, "close")
        XCTAssertEqual(try preview.player.game(clip: 1).playback?.tick, 72)
        editor.undo()
        XCTAssertEqual(editor.openEdit, group)
        editor.redo()
        XCTAssertEqual(editor.openEdit, switched)

        let split = try editor.editOperations.splitting(0, at: 19, in: switched)
        let trimmed = try editor.editOperations.trimming(1, tail: false, by: -3, mode: .ripple, in: split)
        let timeline = try trimmed.timeline(editor.game.cutscenes)
        XCTAssertEqual(timeline.spans.last?.source, 82..<120, "the second half starts on the previous decision, at its original sync time")
        let recut = try editor.editOperations.switching(1, to: "A", at: 20, in: trimmed)
        XCTAssertEqual(recut.clips[1].multicam?.switches.last?.tick, 23)
        XCTAssertEqual(recut.clips[0], trimmed.clips[0])
        XCTAssertThrowsError(try editor.editOperations.switching(1, to: "B", at: 18, in: trimmed))
    }

    @MainActor func testRenameFollowsChildAndAllPinnedTakesInOneStep() throws {
        let editor = try ShotFixture.editor()
        let take = Edit(clips: [.init(sequence: "scene", shot: "wide")])
        let group = try editor.editOperations.grouping(0, with: .init(id: "B", sequence: "scene", shot: "close"), in: take)
        try editor.game.setEdit(group, named: "sync")
        try editor.game.setEdit(Edit(clips: [.init(nestedEdit: "sync")]), named: "show")
        editor.openEditNamed("sync")
        editor.renameEdit("sync", to: "cameras")
        XCTAssertEqual(editor.game.edits["show"]?.clips[0].nestedEdit, "cameras")
        editor.renameShot("wide", to: "master")
        XCTAssertEqual(editor.game.edits["cameras"]?.clips[0].multicam?.angles.first?.shot, "master")
        XCTAssertEqual(try editor.game.editTimeline("show").spans.first?.clip.shot, "master")
        editor.undo()
        XCTAssertEqual(try editor.game.editTimeline("show").spans.first?.clip.shot, "wide")
        editor.undo()
        XCTAssertEqual(editor.game.edits["show"]?.clips[0].nestedEdit, "sync")
        XCTAssertEqual(editor.game.edits["sync"], group)
    }
}
#endif
