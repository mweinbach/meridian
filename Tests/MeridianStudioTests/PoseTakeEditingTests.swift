#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class PoseTakeEditingTests: XCTestCase {
    @MainActor private func makeEditor() throws -> Editor {
        let editor = try PoseModeTests.posingEditor(enter: false)
        editor.newSequence("Shot")
        editor.toggleTimeline()
        editor.choose(.entity("Courier"))
        editor.enterPoseMode()
        editor.clickBone(PoseModeTests.fore, mode: .replace)
        editor.setPlayhead(5)
        editor.keyBones()
        return editor
    }

    @MainActor func testSequenceLanesSeparateTwoTakesOfTheSameLimbAndUndoEdits() throws {
        let editor = try makeEditor()
        let fore = PoseModeTests.fore
        editor.bakePoseConstraints(from: 5, through: 15, name: "Offer · A", joints: [fore])
        editor.bakePoseConstraints(from: 23, through: 35, name: "Recover", joints: [fore])
        let solved = editor.editedStack
        XCTAssertEqual(solved.bakes.count, 2)
        let first = try XCTUnwrap(solved.bakes.first), last = try XCTUnwrap(solved.bakes.last)
        let earlier = PoseLane.solved(first, fore, .rotation)
        let later = PoseLane.solved(last, fore, .rotation)
        XCTAssertNotEqual(earlier.path, later.path)
        XCTAssertEqual(PoseLane(path: earlier.path), earlier)
        let shown = try XCTUnwrap(editor.sequence).presentingPoses()
        XCTAssertEqual(try shown.storingPoses().poses?["Courier"], solved)
        editor.selectPoseBake(last)
        XCTAssertEqual(editor.stackTick, 23)
        XCTAssertTrue(editor.editedBones.contains(fore))
        XCTAssertFalse(editor.timeline.selection.isEmpty)
        XCTAssertTrue(editor.timeline.selection.allSatisfy { $0.tick >= 23 && $0.tick <= 35 })
        editor.setPlayhead(26)
        editor.setBoneOffset(fore, .rotation, [0.5, 0, 0])
        let keyed = editor.editedStack
        XCTAssertEqual(keyed.bakes.first, first)
        XCTAssertNotEqual(keyed.bakes.last, last)
        XCTAssertEqual(keyed.joints, solved.joints)
        editor.mutePoseBake("Recover", muted: true)
        let muted = editor.editedStack
        XCTAssertEqual(muted.bakes.last?.muted, true)
        editor.removePoseBake(named: "Offer · A")
        XCTAssertEqual(editor.editedStack.bakes, [try XCTUnwrap(muted.bakes.last)])
        editor.undo()
        XCTAssertEqual(editor.editedStack, muted)
        editor.undo()
        XCTAssertEqual(editor.editedStack, keyed)
        editor.undo()
        XCTAssertEqual(editor.editedStack, solved)
        editor.redo()
        XCTAssertEqual(editor.editedStack, keyed)
        editor.redo()
        XCTAssertEqual(editor.editedStack, muted)
        editor.redo()
        XCTAssertEqual(editor.editedStack.bakes.map(\.title), ["Recover"])
    }

    @MainActor func testActionEditsEachUseOneHistoryStepAndLeaveSavedClipsIntact() throws {
        let editor = try makeEditor()
        editor.convertImportedClip("Wave")
        let name = try XCTUnwrap(editor.editedClip)
        let library = editor.game.poseClips
        editor.setPoseTarget(.sequence)
        editor.addPoseLayer(name)
        editor.updatePoseLayer(0, "Window") { $0.inTick = 5; $0.outTick = 65 }
        editor.setPlayhead(25)
        editor.setLayerWeight(0, 0.75, key: true)
        let original = editor.editedStack
        let steps = editor.history.undo.count
        editor.splitPoseStrip(0)
        let split = editor.editedStack
        XCTAssertEqual(split.layers?.count, 2)
        editor.blendPoseStrips(0, into: 1, ticks: 8)
        let blended = editor.editedStack
        XCTAssertEqual(blended.layers?[0].outTick, 33)
        XCTAssertEqual(blended.layers?[1].blendIn, 8)
        editor.setPlayhead(90)
        editor.reusePoseStrip(1, lane: 0)
        let reused = editor.editedStack
        XCTAssertEqual(reused.layers?.first?.inTick, 90)
        XCTAssertEqual(reused.layers?.first?.weight?.keys.first?.tick, 90)
        XCTAssertEqual(editor.history.undo.count, steps + 3)
        for state in [blended, split, original] {
            editor.undo()
            XCTAssertEqual(editor.editedStack, state)
            XCTAssertEqual(editor.game.poseClips, library)
        }
        for state in [split, blended, reused] {
            editor.redo()
            XCTAssertEqual(editor.editedStack, state)
            XCTAssertEqual(editor.game.poseClips, library)
        }
    }
}
#endif
