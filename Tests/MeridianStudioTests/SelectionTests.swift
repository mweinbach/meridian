#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

@MainActor func stagedEditor() throws -> Editor {
    let editor = try Editor(url: nil)
    try editor.newScene(.blank)
    for (id, x) in [("a", -2.0), ("b", 0.0), ("c", 2.0)] {
        try editor.game.upsert(Entity(id: id, position: D3(x, 1, -5)))
    }
    try editor.game.upsert(Entity(id: "child", position: D3(0, 1, 0), parent: "a"))
    try editor.game.upsert(Entity(id: "grandchild", position: D3(0, 1, 0), parent: "child"))
    editor.game.environment.lights = [PointLight(position: D3(0, 3, -5)), PointLight(position: D3(4, 3, -5))]
    editor.choose(.world)
    return editor
}

final class SelectionTests: XCTestCase {
    @MainActor func testClickModesKeepAnActiveMemberOfTheSet() throws {
        let editor = try stagedEditor()
        editor.select(.entity("a"), mode: .replace)
        XCTAssertEqual(editor.picked, [.entity("a")])
        editor.select(.entity("b"), mode: .extend)
        XCTAssertEqual(editor.picked, [.entity("a"), .entity("b")])
        XCTAssertEqual(editor.selection, .entity("b"))
        // Shift on a selected but inactive element makes it active; again deselects it.
        editor.select(.entity("a"), mode: .extend)
        XCTAssertEqual(editor.selection, .entity("a"))
        XCTAssertEqual(editor.picked.count, 2)
        editor.select(.entity("a"), mode: .extend)
        XCTAssertEqual(editor.picked, [.entity("b")])
        XCTAssertEqual(editor.selection, .entity("b"))
        editor.select(.light(1), mode: .toggle)
        XCTAssertEqual(editor.picked, [.entity("b"), .light(1)])
        XCTAssertEqual(editor.selection, .entity("b"))
        editor.select(.entity("b"), mode: .toggle)
        XCTAssertEqual(editor.picked, [.light(1)])
        XCTAssertEqual(editor.selection, .light(1))
        editor.select(.world, mode: .extend)
        XCTAssertTrue(editor.picked.isEmpty)
        XCTAssertEqual(editor.selection, .world)
    }

    @MainActor func testAllNoneInvertSkipHiddenAndLockedObjects() throws {
        let editor = try stagedEditor()
        var hidden = try XCTUnwrap(editor.game.entities["c"])
        hidden.hidden = true
        try editor.game.upsert(hidden)
        editor.toggleLock("a")
        editor.selectAll()
        XCTAssertEqual(Set(editor.selectedIDs), ["b"], "Locked a hides its subtree from viewport picks")
        XCTAssertEqual(editor.selectedLights, [0, 1])
        editor.select(.entity("b"), mode: .toggle)
        editor.invertSelection()
        XCTAssertEqual(editor.picked, [.entity("b")])
        editor.selectNone()
        XCTAssertTrue(editor.picked.isEmpty)
        XCTAssertFalse(editor.pickable("grandchild"))
        XCTAssertTrue(editor.isLocked("grandchild"))
        editor.toggleLock("a")
        XCTAssertTrue(editor.pickable("grandchild"))
    }

    @MainActor func testChildrenHierarchyAndOutlinerRanges() throws {
        let editor = try stagedEditor()
        editor.choose(.entity("a"))
        editor.selectChildren()
        XCTAssertEqual(editor.picked, [.entity("child")])
        editor.choose(.entity("a"))
        editor.selectHierarchy()
        XCTAssertEqual(Set(editor.selectedIDs), ["a", "child", "grandchild"])
        XCTAssertEqual(editor.selection, .entity("a"))
        XCTAssertEqual(editor.topLevelIDs, ["a"])
        let rows: [Selection] = ["a", "child", "grandchild", "b", "c"].map(Selection.entity) + [.light(0), .light(1)]
        editor.choose(.entity("child"))
        editor.selectRange(to: .entity("c"), in: rows, extend: false)
        XCTAssertEqual(Set(editor.selectedIDs), ["child", "grandchild", "b", "c"])
        XCTAssertEqual(editor.selection, .entity("c"))
        editor.selectRange(to: .light(1), in: rows, extend: true)
        XCTAssertEqual(editor.selectedLights, [0, 1])
        XCTAssertEqual(editor.selectedIDs.count, 4)
    }

    @MainActor func testSelectionSurvivesUndoRedoAndRename() throws {
        let editor = try stagedEditor()
        editor.setSelection([.entity("a"), .entity("b"), .light(0)], active: .entity("b"))
        editor.modifyAll { $0.color = V3(1, 0, 0) }
        editor.choose(.entity("c"))
        editor.undo()
        XCTAssertEqual(editor.picked, [.entity("a"), .entity("b"), .light(0)])
        XCTAssertEqual(editor.selection, .entity("b"))
        editor.choose(.world)
        editor.redo()
        XCTAssertEqual(editor.picked, [.entity("a"), .entity("b"), .light(0)])
        editor.rename("b", to: "beam")
        XCTAssertEqual(editor.picked, [.entity("a"), .entity("beam"), .light(0)])
        XCTAssertEqual(editor.selection, .entity("beam"))
        editor.undo()
        XCTAssertEqual(editor.picked, [.entity("a"), .entity("b"), .light(0)])
        XCTAssertEqual(editor.selection, .entity("b"))
        editor.toggleLock("a")
        editor.rename("a", to: "anchor")
        XCTAssertTrue(editor.locked.contains("anchor"))
    }

    @MainActor func testDeletingSetsAndLightsLeavesNoDanglingMembers() throws {
        let editor = try stagedEditor()
        editor.setSelection([.entity("a"), .entity("child"), .light(0)])
        editor.deleteSelection()
        XCTAssertNil(editor.game.entities["a"])
        XCTAssertNil(editor.game.entities["grandchild"])
        XCTAssertEqual(editor.game.environment.lights.count, 1)
        XCTAssertTrue(editor.picked.isEmpty)
        editor.undo()
        XCTAssertNotNil(editor.game.entities["grandchild"])
        XCTAssertEqual(editor.game.environment.lights.count, 2)
        XCTAssertEqual(editor.picked, [.entity("a"), .entity("child"), .light(0)])
        editor.setSelection([.light(0), .light(1)], active: .light(1))
        editor.remapLights(removing: [0])
        XCTAssertEqual(editor.picked, [.light(0)])
        XCTAssertEqual(editor.selection, .light(0))
    }

    @MainActor func testHideRevealAndMultiEditAreSingleSteps() throws {
        let editor = try stagedEditor()
        editor.setSelection([.entity("a"), .entity("b"), .entity("c")])
        XCTAssertNil(editor.shared(\.position))
        XCTAssertEqual(editor.shared { $0.position.y }, 1)
        editor.modifyAll { $0.position.y = 4 }
        XCTAssertEqual(editor.shared { $0.position.y }, 4)
        XCTAssertEqual(editor.history.undo.count, 1)
        editor.undo()
        XCTAssertEqual(editor.shared { $0.position.y }, 1)
        editor.setHidden(true)
        XCTAssertEqual(editor.game.entities.values.filter { $0.hidden == true }.count, 3)
        XCTAssertTrue(editor.picked.isEmpty)
        editor.setHidden(false)
        XCTAssertFalse(editor.game.entities.values.contains { $0.hidden == true })
        editor.undo()
        editor.undo()
        XCTAssertFalse(editor.game.entities.values.contains { $0.hidden == true })
        XCTAssertEqual(editor.history.redo.count, 2)
    }
}
#endif
