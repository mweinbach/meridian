#if os(macOS)
import AppKit
import Meridian
import XCTest
@testable import MeridianStudio

/// Edit mode driven the way the viewport drives it, with made-up events and no window.
/// The crate's front face fills (523…677, 323…477) of the 1200 × 800 view.
@MainActor private struct Stage {
    let editor: Editor
    let input: MeshEditInput
    let view: ViewRays

    init(_ recipe: ShapeRecipe = ShapeRecipe(kind: "box", radius: 0.5, height: 1)) throws {
        editor = try meshEditor(recipe)
        input = MeshEditInput(editor: editor)
        view = meshRays(editor)
    }

    @discardableResult func key(_ code: UInt16, _ text: String = "", flags: NSEvent.ModifierFlags = [], flying: Bool = false) throws -> Bool {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                                   context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        return flags.contains(.command) ? input.keyEquivalent(event, view: view) : input.keyDown(event, view: view, flying: flying)
    }

    private func mouse(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, clicks: Int = 1) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                         eventNumber: 0, clickCount: clicks, pressure: 1))
    }

    func move(to p: V2) throws { input.mouseMoved(try mouse(.mouseMoved, []), at: p, view: view) }

    /// Press, drag through `path` and release. Says whether edit mode took the press.
    @discardableResult func drag(_ path: [V2], flags: NSEvent.ModifierFlags = [], clicks: Int = 1) throws -> Bool {
        let took = input.mouseDown(try mouse(.leftMouseDown, flags, clicks: clicks), at: path[0], view: view)
        for p in path.dropFirst() { _ = input.mouseDragged(try mouse(.leftMouseDragged, flags), at: p, view: view) }
        _ = input.mouseUp(try mouse(.leftMouseUp, flags, clicks: clicks), at: path[path.count - 1], view: view)
        return took
    }

    @discardableResult func click(_ p: V2, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) throws -> Bool {
        try drag([p], flags: flags, clicks: clicks)
    }
}

final class MeshEditInputTests: XCTestCase {
    @MainActor func testTabElementKeysAndClicksSelectWhatIsUnderThePointer() throws {
        let stage = try Stage(), editor = stage.editor
        XCTAssertTrue(try stage.key(48, "\t"))
        let mode = try session(editor)
        XCTAssertTrue(try stage.key(20, "3"))
        XCTAssertEqual(mode.element, .face)
        XCTAssertTrue(try stage.click(V2(600, 400)))
        XCTAssertEqual(mode.selection.indices.map { mode.mesh.faceNormal($0).z }, [1], "the face toward the camera, not the one behind it")
        XCTAssertTrue(try stage.key(18, "1"))
        XCTAssertEqual(mode.selection.count, 4, "the face's corners stay selected as vertices")
        try stage.click(V2(524, 324))
        XCTAssertEqual(mode.selection.count, 1)
        try stage.click(V2(676, 476), flags: .shift)
        XCTAssertEqual(mode.selection.count, 2)
        try stage.click(V2(676, 476), flags: .command)
        XCTAssertEqual(mode.selection.count, 1, "Command-click takes one away")
        try stage.click(V2(100, 100))
        XCTAssertTrue(mode.selection.isEmpty, "a click on nothing clears")
        XCTAssertEqual(editor.selection, .entity("crate"), "clicks in edit mode never pick other objects")
        XCTAssertTrue(editor.history.undo.isEmpty, "selecting is not an undo step")
        XCTAssertTrue(try stage.key(53, "\u{1b}"))
        XCTAssertNil(editor.meshEdit)
        XCTAssertFalse(try stage.click(V2(600, 400)), "outside edit mode the viewport keeps the click")
    }

    @MainActor func testBoxAndLassoDragsRespectOcclusionUnlessXRay() throws {
        let stage = try Stage(), editor = stage.editor
        try stage.key(48, "\t")
        let mode = try session(editor)
        try stage.drag([V2(480, 280), V2(600, 400), V2(720, 520)])
        XCTAssertEqual(mode.selection.count, 4, "the four far corners sit behind the front face")
        XCTAssertNil(stage.input.region)
        try stage.key(6, "z")
        XCTAssertTrue(mode.xray)
        try stage.drag([V2(480, 280), V2(720, 520)])
        XCTAssertEqual(mode.selection.count, 8)
        try stage.key(6, "z")
        // A lasso round the left half only.
        try stage.drag([V2(480, 280), V2(600, 280), V2(600, 520), V2(480, 520)], flags: .control)
        XCTAssertEqual(mode.selection.indices.map { mode.mesh.positions[$0].x }, [-0.5, -0.5])
        try stage.drag([V2(600, 280), V2(720, 520)], flags: .shift)
        XCTAssertEqual(mode.selection.count, 4, "Shift adds the region")
        XCTAssertFalse(try stage.drag([V2(600, 400), V2(700, 400)], flags: .option), "Option-drag stays with the camera")
        XCTAssertEqual(mode.selection.count, 4)
    }

    @MainActor func testDoubleClickAndOptionClickSelectLoops() throws {
        let stage = try Stage(), editor = stage.editor
        try stage.key(48, "\t")
        let mode = try session(editor)
        // One cut round the middle gives a loop of four edges through four-way corners.
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "loopCut", select: PolySelector(kind: "nearest", element: .edge, point: V3(0.5, 0, 0.5)))))
        try stage.key(19, "2")
        try stage.click(V2(600, 400), clicks: 2)
        XCTAssertEqual(mode.selection.count, 4)
        XCTAssertTrue(mode.selection.indices.allSatisfy { abs(mode.mesh.edgeMidpoint($0).y) < 1e-5 })
        editor.meshSelectNone()
        XCTAssertFalse(try stage.click(V2(600, 400), flags: .option), "the press is offered to the camera first")
        XCTAssertEqual(mode.selection.count, 4, "a still Option-click picks the loop on release")
        try stage.click(V2(600, 400), flags: [.control, .option])
        XCTAssertEqual(mode.selection.count, 6, "Control-Option-click takes the ring: the edges that run alongside, round the box")
        XCTAssertTrue(mode.selection.indices.allSatisfy { abs(mode.mesh.edgeMidpoint($0).x) < 1e-5 })
    }

    @MainActor func testGrabFollowsThePointerAndClicksConfirmAsOneUndoStep() throws {
        let stage = try Stage(), editor = stage.editor
        try stage.key(48, "\t")
        let mode = try session(editor)
        XCTAssertFalse(try stage.key(1, "s"), "S with nothing selected still flies the camera")
        try stage.key(20, "3")
        try stage.click(V2(600, 400))
        try stage.move(to: V2(600, 400))
        XCTAssertTrue(try stage.key(5, "g"))
        XCTAssertEqual(mode.operation?.tool, .move)
        XCTAssertTrue(try stage.key(0, "a"), "keys belong to the tool while it runs")
        try stage.move(to: V2(700, 400))
        let live = try XCTUnwrap(editor.game.shapes["crate"]?.edits?.first?.offset)
        XCTAssertGreaterThan(live.x, 0.3, "the scene shows the move while it is dragged")
        try stage.click(V2(700, 400))
        XCTAssertNil(mode.operation)
        XCTAssertEqual(editor.history.undo.count, 1)
        XCTAssertEqual(mode.edits.first?.kind, "transform")
        XCTAssertEqual(mode.mesh.bounds.high.x, 0.5 + live.x, accuracy: 1e-4)

        try stage.key(5, "g")
        try stage.move(to: V2(760, 300))
        try stage.key(53, "\u{1b}")
        XCTAssertNotNil(editor.meshEdit, "Escape cancels the tool before it leaves the mode")
        XCTAssertEqual(mode.edits.count, 1)
        XCTAssertEqual(editor.history.undo.count, 1)

        try stage.key(5, "g")
        try stage.key(16, "y")
        for (code, text) in [(UInt16(29), "0"), (47, "."), (21, "4")] { try stage.key(code, text) }
        try stage.key(36, "\r")
        XCTAssertEqual(mode.edits.count, 2)
        XCTAssertEqual(try XCTUnwrap(mode.edits.last?.offset).y, 0.4, accuracy: 1e-5)
        XCTAssertEqual(editor.history.undo.count, 2)
        editor.undo()
        XCTAssertEqual(try session(editor).edits.count, 1, "undo steps back one edit and stays in the mode")
    }

    @MainActor func testCommandKeysSelectAndStartToolsBeforeTheMenus() throws {
        let stage = try Stage(), editor = stage.editor
        XCTAssertFalse(try stage.key(0, "a", flags: .command), "outside edit mode ⌘A is the menu's")
        try stage.key(48, "\t")
        let mode = try session(editor)
        XCTAssertTrue(try stage.key(0, "a", flags: .command))
        XCTAssertEqual(mode.selection.count, 8)
        XCTAssertTrue(try stage.key(0, "a", flags: [.command, .shift]))
        XCTAssertTrue(mode.selection.isEmpty)
        XCTAssertFalse(try stage.key(1, "s", flags: .command), "⌘S still saves")
        XCTAssertFalse(try stage.key(6, "z", flags: .command), "⌘Z still undoes")
        try stage.key(19, "2")
        try stage.click(V2(600, 323))
        XCTAssertEqual(mode.selection.count, 1)
        XCTAssertTrue(try stage.key(11, "b", flags: .command))
        XCTAssertEqual(mode.operation?.tool, .bevel)
        XCTAssertTrue(try stage.key(0, "a", flags: .command), "a running tool swallows command keys")
        try stage.key(53, "\u{1b}")
        XCTAssertNil(mode.operation)
        XCTAssertTrue(mode.edits.isEmpty)
        XCTAssertTrue(try stage.key(15, "r", flags: .command))
        XCTAssertEqual(mode.operation?.tool, .loopCut)
        stage.input.cancel()
        XCTAssertNil(mode.operation, "losing the keyboard cancels the tool")
    }

    @MainActor func testDraggingAGizmoAxisMovesAlongItAndAStillClickDoesNothing() throws {
        let stage = try Stage(), editor = stage.editor
        try stage.key(48, "\t")
        let mode = try session(editor)
        editor.tool = .move
        try stage.key(20, "3")
        try stage.click(V2(600, 400))
        let gizmo = try XCTUnwrap(editor.meshGizmo(view: stage.view))
        let tip = try XCTUnwrap(gizmo.tips[0])
        XCTAssertEqual(gizmo.hit(tip), .axis(0))
        try stage.click(tip)
        XCTAssertTrue(mode.edits.isEmpty, "a click on the handle that never moves makes no edit")
        XCTAssertEqual(mode.selection.count, 1)
        try stage.drag([tip, tip + V2(30, 25), tip + V2(60, 50)])
        let offset = try XCTUnwrap(mode.edits.first?.offset)
        XCTAssertGreaterThan(offset.x, 0.2)
        XCTAssertEqual(offset.y, 0, accuracy: 1e-5, "the pointer's vertical travel is off the axis")
        XCTAssertEqual(offset.z, 0, accuracy: 1e-5)
        XCTAssertEqual(editor.history.undo.count, 1)
        editor.tool = .select
        XCTAssertNil(editor.meshGizmo(view: stage.view), "the select tool shows no handle")
    }

    @MainActor func testTheOverlayPictureFollowsTheSessionAndIsCached() throws {
        let stage = try Stage(), editor = stage.editor
        try stage.key(48, "\t")
        let mode = try session(editor)
        let (first, projection) = try XCTUnwrap(stage.input.picture(mode, view: stage.view))
        XCTAssertEqual(first.width, 2400)
        XCTAssertEqual(projection.scale, 2)
        XCTAssertTrue(first === (try XCTUnwrap(stage.input.picture(mode, view: stage.view))).0, "nothing changed, nothing redrawn")
        editor.meshSelectAll()
        XCTAssertFalse(first === (try XCTUnwrap(stage.input.picture(mode, view: stage.view))).0)
    }
}
#endif
