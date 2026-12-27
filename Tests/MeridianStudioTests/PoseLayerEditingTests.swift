#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class PoseLayerEditingTests: XCTestCase {
    @MainActor private func editorAtTick(_ tick: Int) throws -> Editor {
        let editor = try PoseModeTests.posingEditor(enter: false)
        editor.newSequence("Shot")
        editor.toggleTimeline()
        editor.choose(.entity("Courier"))
        editor.enterPoseMode()
        editor.clickBone(PoseModeTests.fore, mode: .replace)
        editor.setPlayhead(tick)
        editor.addPoseLayer("Wave")
        XCTAssertEqual(editor.poseStackTarget, .sequence)
        return editor
    }

    @MainActor func testFirstManualAndAutoKeysLandAtThePlayhead() throws {
        let editor = try editorAtTick(37)
        editor.addPoseConstraint(.followPath)
        XCTAssertNil(editor.editedStack.layers?.first?.weight)
        XCTAssertNil(editor.editedStack.constraints?.first?.influence)
        XCTAssertNil(editor.editedStack.constraints?.first?.offset)
        editor.setLayerWeight(0, 0.4, key: true)
        editor.setConstraintInfluence(0, 0.3, key: true)
        editor.setConstraintOffset(0, 0.25, key: true)
        let stack = editor.editedStack
        XCTAssertEqual(stack.layers?.first?.weight?.keys.map(\.tick), [37])
        XCTAssertEqual(stack.constraints?.first?.influence?.keys.map(\.tick), [37])
        XCTAssertEqual(stack.constraints?.first?.offset?.keys.map(\.tick), [37])
        XCTAssertTrue(editor.hasStackKey(stack.layers?.first?.weight))
        editor.setPlayhead(47)
        XCTAssertFalse(editor.hasStackKey(stack.layers?.first?.weight))
        editor.setLayerWeight(0, 0.8, key: true)
        XCTAssertEqual(editor.editedStack.layers?.first?.weight?.keys.map(\.tick), [37, 47])
        XCTAssertEqual(editor.editedStack.layers?.first?.weight?.keys.map(\.value), [0.4, 0.8])
        editor.timeline.autoKey = true
        editor.addPoseLayer("Wave")
        editor.setLayerWeight(1, 0.75)
        XCTAssertEqual(editor.editedStack.layers?[1].weight?.keys.map(\.tick), [47])
        editor.setConstraintOffset(0, 0.8)
        XCTAssertEqual(editor.editedStack.constraints?.first?.offset?.keys.map(\.tick), [37, 47])
        editor.undo()
        XCTAssertEqual(editor.editedStack.constraints?.first?.offset?.keys.map(\.tick), [37])
    }

    @MainActor func testStripTrimmingMovingDuplicatingAndUndo() throws {
        let editor = try editorAtTick(20)
        editor.updatePoseLayer(0, "Settings") {
            $0.outTick = 80
            $0.blendIn = 4
            $0.blendOut = 6
            $0.trimFrom = 5
            $0.trimTo = 15
            $0.loops = false
        }
        editor.setLayerWeight(0, 0.7, key: true)
        let original = try XCTUnwrap(editor.editedStack.layers?.first)
        XCTAssertEqual(original.inTick, 20)
        XCTAssertEqual(original.loop, false)
        editor.adjustPoseStrip(0, from: original, handle: .left, by: 5)
        let trimmed = try XCTUnwrap(editor.editedStack.layers?.first)
        XCTAssertEqual(trimmed.inTick, 25)
        XCTAssertEqual(trimmed.start, 20, "Trimming preserves the remaining source frames")
        XCTAssertEqual(trimmed.weight, original.weight)
        let steps = editor.history.undo.count
        editor.beginGesture()
        editor.adjustPoseStrip(0, from: trimmed, handle: .body, by: 3)
        editor.adjustPoseStrip(0, from: trimmed, handle: .body, by: 12)
        editor.finishGesture(label: "Move strip")
        let moved = try XCTUnwrap(editor.editedStack.layers?.first)
        XCTAssertEqual(moved.inTick, 37)
        XCTAssertEqual(moved.outTick, 92)
        XCTAssertEqual(moved.start, 32)
        XCTAssertEqual(moved.weight?.keys.first?.tick, 32)
        XCTAssertEqual(moved.trimFrom, 5)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        editor.undo()
        XCTAssertEqual(editor.editedStack.layers?.first, trimmed)
        editor.adjustPoseStrip(0, from: trimmed, handle: .right, by: -500)
        XCTAssertEqual(editor.editedStack.layers?.first?.outTick, 35, "Both fades fit after a trim")
        editor.duplicatePoseLayer(0)
        editor.updatePoseLayer(1, "Mute") { $0.muted = true }
        XCTAssertNil(editor.editedStack.layers?.first?.muted)
        XCTAssertEqual(editor.editedStack.layers?.last?.muted, true)
        editor.boundPoseLayer(0, enabled: false)
        XCTAssertNil(editor.editedStack.layers?.first?.inTick)
        XCTAssertNil(editor.editedStack.layers?.first?.blendOut)
        XCTAssertEqual(editor.editedStack.layers?.first?.start, 20)
        editor.boundPoseLayer(0, enabled: true)
        XCTAssertEqual(editor.editedStack.layers?.first?.inTick, 20)
    }

    @MainActor func testLoopOffPersistsForClipsAndLayers() throws {
        let editor = try PoseModeTests.posingEditor()
        editor.newPoseClip()
        let name = try XCTUnwrap(editor.editedClip)
        editor.updatePoseClip(name, "Loop") { $0.loops = false }
        XCTAssertEqual(editor.game.poseClips[name]?.loop, false)
        editor.setPoseTarget(.entity)
        editor.addPoseLayer("Wave")
        XCTAssertTrue(try XCTUnwrap(editor.editedStack.layers?.first).loops)
        editor.updatePoseLayer(0, "Layer loop") { $0.loops = false }
        XCTAssertEqual(editor.editedStack.layers?.first?.loop, false)
        editor.undo()
        XCTAssertTrue(try XCTUnwrap(editor.editedStack.layers?.first).loops)
    }
}
#endif
