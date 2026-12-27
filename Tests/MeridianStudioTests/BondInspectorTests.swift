#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class BondInspectorTests: XCTestCase {
    @MainActor func testSupportCutAndResetAreSeparateUndoableEdits() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        var span = Entity(id: "span", position: D3(0, 4, 0))
        span.body = Body(mass: 50)
        try editor.game.upsert(span)
        var joint = try editor.game.joint(.fixed, a: "span", anchor: span.position)
        joint.breakForce = 5000
        try editor.game.setBodyJoint(joint, named: "post")
        editor.changeBodyJoint("post") { $0.bond = BondMaterial() }
        editor.edit("Cut support") { try $0.cutBond(named: "post") }
        XCTAssertEqual(editor.game.bodyJoints["post"]?.bondDamage?.cause, .cut)
        XCTAssertEqual(editor.game.unsupportedFragments, ["span"])
        editor.undo()
        XCTAssertNotNil(editor.game.bodyJoints["post"]?.bond)
        XCTAssertNil(editor.game.bodyJoints["post"]?.bondDamage)
        editor.redo()
        XCTAssertTrue(editor.game.bodyJoints["post"]?.bondDamage?.failed == true)
        editor.edit("Reset support") { try $0.resetBond(named: "post") }
        XCTAssertFalse(editor.game.bodyJoints["post"]?.bondDamage?.failed == true)
        editor.undo()
        XCTAssertEqual(editor.game.bodyJoints["post"]?.bondDamage?.cause, .cut)
    }
}
#endif
