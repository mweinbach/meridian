#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class LocomotionPanelTests: XCTestCase {
    @MainActor func testEditorCanUndoGraphAndIndependentPreview() throws {
        let editor = try PoseModeTests.posingEditor(enter: false)
        editor.bindPlayer()
        let binding = try XCTUnwrap(editor.game.avatar)
        let actor = try XCTUnwrap(editor.game.entities[binding.entity])
        let model = try XCTUnwrap(editor.game.model(actor.mesh))
        let graph = try binding.locomotionPreset(on: model)
        editor.edit("Set gameplay animation") { try $0.setLocomotion(graph) }
        XCTAssertEqual(editor.game.avatar?.locomotion, graph)
        var preview = try XCTUnwrap(editor.game.locomotionPlayer)
        let before = try editor.game.save()
        try preview.play(.init(forward: 1.5), ticks: 22)
        XCTAssertFalse(try preview.previewBones(on: model).isEmpty)
        XCTAssertEqual(try editor.game.save(), before)
        editor.undo()
        XCTAssertNil(editor.game.avatar?.locomotion)
        editor.redo()
        XCTAssertEqual(editor.game.avatar?.locomotion, graph)
        XCTAssertEqual(editor.game.locomotionReport?.ticks, 0)
    }
}
#endif
