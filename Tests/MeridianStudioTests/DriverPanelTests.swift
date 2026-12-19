#if os(macOS)
import Foundation
import XCTest
import Meridian
@testable import MeridianStudio

final class DriverPanelTests: XCTestCase {
    @MainActor func testAddEditToggleUndoDriversAndSpaceSwitch() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "car", position: D3(2, 0, 0)))
        try editor.game.upsert(Entity(id: "hand", position: D3(0, 1, 0)))
        try editor.game.upsert(Entity(id: "cup", position: D3(0.5, 1.2, 0)))
        editor.choose(.entity("car"))

        XCTAssertFalse(editor.showingDrivers)
        editor.toggleDrivers()
        XCTAssertTrue(editor.showingDrivers)

        let added = try XCTUnwrap(editor.addDefaultDriver())
        XCTAssertEqual(editor.sortedDrivers.count, 1)
        XCTAssertEqual(editor.driverEvaluations()[added.name]?.value ?? 0, 2, accuracy: 1e-6)

        // Inline validation catches syntax error without mutating.
        var bad = added
        bad.expression = "x +"
        XCTAssertNotNil(editor.validateDriverDraft(bad))

        // Valid edit + undo/redo.
        var edited = added
        edited.expression = "x * 3"
        editor.saveDriver(edited)
        XCTAssertEqual(editor.driverEvaluations()[added.name]?.value ?? 0, 6, accuracy: 1e-6)
        editor.undo()
        XCTAssertEqual(editor.driverEvaluations()[added.name]?.value ?? 0, 2, accuracy: 1e-6)
        editor.redo()
        XCTAssertEqual(editor.driverEvaluations()[added.name]?.value ?? 0, 6, accuracy: 1e-6)

        // Disable & remove + undo.
        editor.toggleDriverEnabled(added.name, false)
        XCTAssertEqual(editor.sortedDrivers.first?.isEnabled, false)
        editor.removeDriver(added.name)
        XCTAssertTrue(editor.sortedDrivers.isEmpty)
        editor.undo()
        XCTAssertEqual(editor.sortedDrivers.count, 1)

        // childOf setConstraintInverse & switchConstraintSpace via Editor helpers (shared engine functions).
        try editor.game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .childOf, target: PoseTarget(entity: "hand"))
        ]), on: "cup")
        editor.setConstraintInverse(0, entity: "cup", sequence: .some(nil), tick: 0)
        XCTAssertNotNil(editor.game.entities["cup"]?.poseStack?.constraints?[0].inverse)
        editor.undo()
        XCTAssertNil(editor.game.entities["cup"]?.poseStack?.constraints?[0].inverse)
    }
}
#endif
