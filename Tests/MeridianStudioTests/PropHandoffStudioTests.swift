#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class PropHandoffStudioTests: XCTestCase {
    @MainActor func testCaptureApplyRetimeClearUndoAndRedo() throws {
        let editor = try PoseModeTests.posingEditor(enter: false)
        let hero = try XCTUnwrap(editor.game.entities["Courier"])
        try editor.game.upsert(Entity(id: "Guest", mesh: hero.mesh, position: hero.position + D3(0.25, 0, 0)))
        try editor.game.upsert(Entity(id: "Cup", position: D3(0, 1, -2), body: Body()))
        editor.newSequence("Pass")
        let before = try XCTUnwrap(editor.sequence)
        let plan = PropHandoff(giver: HandGrip(actor: hero.id, joint: PoseModeTests.hand),
                               receiver: HandGrip(actor: "Guest", joint: PoseModeTests.hand),
                               pickUp: ContactWindow(tick: 12), handOff: ContactWindow(tick: 36), letGo: ContactWindow(tick: 60))
        let steps = editor.history.undo.count
        editor.applyHandoff(plan, prop: "Cup")
        XCTAssertEqual(editor.history.undo.count, steps + 1, editor.message ?? "")
        let saved = try XCTUnwrap(editor.sequence)
        XCTAssertNotNil(saved.handoffs?["Cup"])
        XCTAssertEqual(saved.tracks?.count, 3)
        editor.undo()
        XCTAssertEqual(editor.sequence, before)
        editor.redo()
        XCTAssertEqual(editor.sequence, saved)
        var later = plan
        later.handOff.tick = 42
        editor.applyHandoff(later, prop: "Cup")
        XCTAssertEqual(editor.sequence?.handoffs?["Cup"]?.handOff.tick, 42)
        editor.undo()
        XCTAssertEqual(editor.sequence, saved)
        editor.clearHandoff("Cup", keepKeys: false)
        XCTAssertEqual(editor.sequence, before)
        editor.undo()
        XCTAssertEqual(editor.sequence, saved)
    }
}
#endif
