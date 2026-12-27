#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class AgentEditingTests: XCTestCase {
    @MainActor func testBehaviorUndoRenameAndRestoreWhileWalking() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "deck", position: D3(0, -0.5, 0), scale: V3(4, 1, 16), solid: true))
        try editor.game.upsert(Entity(id: "guide", position: .zero))
        editor.choose(.entity("guide"))
        let plan = AgentPlan(patrol: [D3(0, 0, -5), .zero], waitTicks: 75, traveler: true)
        editor.edit("Set actor behavior") { try $0.setAgent(plan, on: "guide") }
        XCTAssertEqual(editor.game.routes["guide"]?.agent?.plan, plan)
        editor.undo()
        XCTAssertNil(editor.game.routes["guide"])
        editor.redo()
        XCTAssertEqual(editor.game.routes["guide"]?.agent?.plan, plan)
        editor.game.step(ticks: 13)
        let snapshot = try XCTUnwrap(editor.game.routes["guide"])
        XCTAssertEqual(snapshot.status, .moving)
        editor.rename("guide", to: "keeper")
        XCTAssertNil(editor.game.entities["guide"])
        XCTAssertEqual(editor.game.routes["keeper"], snapshot)
        editor.undo()
        XCTAssertNil(editor.game.entities["keeper"])
        XCTAssertEqual(editor.game.routes["guide"], snapshot)
        editor.redo()
        XCTAssertEqual(editor.game.routes["keeper"], snapshot)
    }
}
#endif
