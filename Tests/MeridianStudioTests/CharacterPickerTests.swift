#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class CharacterPickerTests: XCTestCase {
    @MainActor func testControlKeysLocksUndoAndRedo() throws {
        let editor = try PoseModeTests.posingEditor()
        let id = try XCTUnwrap(editor.posed?.entity)
        let arm = try XCTUnwrap(editor.game.suggestCharacterRig(on: id).first { $0.part == .rightArm })
        editor.edit("Map arm") { game in try game.configureCharacterRig(on: id, groups: [arm]) }
        XCTAssertEqual(editor.activeControls?.group(.rightArm), arm)
        editor.selectBones(arm.joints, mode: .replace, active: arm.joints.last)
        XCTAssertEqual(editor.posed?.bones, Set(arm.joints))
        editor.changeControlGroup(.rightArm, \.selectable)
        editor.selectAllBones()
        XCTAssertTrue(try XCTUnwrap(editor.posed).bones.isDisjoint(with: arm.joints))
        editor.undo()
        XCTAssertEqual(editor.activeControls?.group(.rightArm)?.canPick, true)
        let steps = editor.history.undo.count
        editor.editCharacterControl(.rightArm, mode: .ik)
        let key = try XCTUnwrap(editor.activeControls?.group(.rightArm)?.keys.first)
        XCTAssertEqual(key.mode, .ik)
        XCTAssertEqual(editor.characterHandles.count, 2)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        editor.editCharacterControl(.rightArm, mode: .fk)
        XCTAssertTrue(editor.characterHandles.isEmpty)
        editor.undo()
        XCTAssertEqual(editor.activeControls?.group(.rightArm)?.keys.first, key)
        editor.undo()
        XCTAssertEqual(editor.activeControls?.group(.rightArm)?.keys.count, 0)
        editor.redo()
        XCTAssertEqual(editor.activeControls?.group(.rightArm)?.keys.first, key)
        editor.changeControlGroup(.rightArm, \.visible)
        XCTAssertTrue(editor.characterHandles.isEmpty)
        editor.undo()
        XCTAssertEqual(editor.characterHandles.count, 2)
    }
}
#endif
