#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class CellFracturePanelTests: XCTestCase {
    @MainActor private func makeEditor() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "block", mesh: "cube", position: D3(0, 1, -4), solid: true))
        editor.game.camera = Camera(position: D3(0, 1.5, 0), yaw: 0, pitch: 0)
        editor.choose(.entity("block"))
        return editor
    }

    @MainActor func testFractureEntityActionAndUndoRedo() throws {
        let editor = try makeEditor()
        let beforeUndo = editor.history.undo.count

        let opts = CellFractureOptions(count: 6, seed: 3, interiorMaterial: "gold")
        let (res, err) = editor.fractureSelected(options: opts, density: 800, bondStrength: 5000)
        XCTAssertNil(err)
        let outcome = try XCTUnwrap(res)
        XCTAssertEqual(outcome.shards.count, 6)
        XCTAssertNil(editor.game.entities["block"])
        XCTAssertGreaterThan(outcome.joints.count, 0)
        XCTAssertEqual(editor.history.undo.count, beforeUndo + 1)

        editor.undo()
        XCTAssertNotNil(editor.game.entities["block"])
        XCTAssertNil(editor.game.entities["block_shard_000"])
        XCTAssertEqual(editor.game.bodyJoints.count, 0)

        editor.redo()
        XCTAssertNil(editor.game.entities["block"])
        XCTAssertNotNil(editor.game.entities["block_shard_000"])
        XCTAssertEqual(editor.game.bodyJoints.count, outcome.joints.count)
    }

    @MainActor func testCellFractureTriggerAndForceFieldUndo() throws {
        let editor = try makeEditor()
        let trigger = CellFractureTrigger(options: CellFractureOptions(count: 8, seed: 2), threshold: 25)
        XCTAssertNil(editor.setCellFracture(trigger))
        XCTAssertEqual(editor.game.entities["block"]?.cellFracture?.threshold, 25)
        editor.undo()
        XCTAssertNil(editor.game.entities["block"]?.cellFracture)

        // Add force field and edit strength, then undo.
        editor.addForceField(.vortex)
        let ffID = try XCTUnwrap(editor.entity?.id)
        XCTAssertEqual(editor.game.entities[ffID]?.forceField?.kind, .vortex)

        let stepsBefore = editor.history.undo.count
        var bad = ForceField(kind: .drag, strength: -5)
        XCTAssertNotNil(editor.setForceField(bad))
        XCTAssertEqual(editor.history.undo.count, stepsBefore)
        XCTAssertEqual(editor.game.entities[ffID]?.forceField?.kind, .vortex)

        bad.strength = 3.5
        XCTAssertNil(editor.setForceField(bad))
        XCTAssertEqual(editor.game.entities[ffID]?.forceField?.kind, .drag)
        editor.undo()
        XCTAssertEqual(editor.game.entities[ffID]?.forceField?.kind, .vortex)
    }
}
#endif
