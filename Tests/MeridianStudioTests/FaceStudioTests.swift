#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class FaceStudioTests: XCTestCase {
    @MainActor func testUndoMapAndTakeAsIndividualEditsAndPreviewGuideOffset() throws {
        let editor = try PoseModeTests.posingEditor()
        editor.newPoseClip()
        let name = try XCTUnwrap(editor.editedClip)
        let id = try XCTUnwrap(editor.posed?.entity)
        let initial = try XCTUnwrap(editor.game.poseClips[name])
        let map = [FaceBinding(control: "look", joint: PoseModeTests.fore, axis: .yaw, gain: 0.3)]
        editor.changeFaceMap(map, actor: id)
        let take = FaceTake(samples: [
            FaceSample(time: 0, weights: ["look": 0]), FaceSample(time: 0.2, weights: ["look": 1]),
            FaceSample(time: 0.4, weights: ["look": 0])
        ], offset: 9)
        let count = editor.history.undo.count
        let result = try XCTUnwrap(editor.bakeFace(take, actor: id, clip: name))
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.history.undo.count, count + 1)
        XCTAssertEqual(editor.posed?.clipTick, 9)
        editor.setClipTick(21)
        let preview = try XCTUnwrap(editor.posePreviewGame())
        let joint = try XCTUnwrap(preview.joints(of: id).first { $0.name == PoseModeTests.fore })
        XCTAssertEqual(joint.offset.rotation[0], 0.3, accuracy: 1e-5)
        XCTAssertEqual(editor.game.entities[id]?.poseStack, nil)
        editor.undo()
        XCTAssertEqual(editor.game.poseClips[name], initial)
        XCTAssertEqual(editor.game.entities[id]?.faceMap, map)
        editor.undo()
        XCTAssertNil(editor.game.entities[id]?.faceMap)
        editor.redo()
        editor.redo()
        XCTAssertEqual(editor.game.poseClips[name], result.clip)
        XCTAssertEqual(editor.game.entities[id]?.faceMap, map)

        let stem = try AudioClip(sampleRate: 48000, frames: Array(repeating: V2(0.25, -0.25), count: 1600))
        editor.game.register(sound: stem, as: "Guide")
        let track = EditAudioClip(audio: "Guide", start: 9)
        XCTAssertTrue(editor.faceDialogue(track, at: 8, length: 60).allSatisfy { $0 == 0 })
        let audio = editor.faceDialogue(track, at: 9, length: 60)
        XCTAssertEqual(audio.count, 1600)
        XCTAssertEqual(audio[0], 0.25, accuracy: 1e-5)
        XCTAssertEqual(audio[1], -0.25, accuracy: 1e-5)
        XCTAssertTrue(editor.faceDialogue(track, at: 11, length: 60).allSatisfy { $0 == 0 })
    }
}
#endif
