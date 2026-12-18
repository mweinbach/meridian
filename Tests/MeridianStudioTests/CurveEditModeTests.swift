#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

/// Curve edit mode: starter shapes from the New menu, edits as single undo steps, keys and drags in the viewport.
final class CurveEditModeTests: XCTestCase {
    @MainActor private func curveEditor() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.game.camera = Camera(position: D3(0, 0, 3), yaw: 0, pitch: 0)
        editor.create("curve")
        return editor
    }

    @MainActor private func spline(_ editor: Editor, file: StaticString = #filePath, line: UInt = #line) throws -> Spline {
        try XCTUnwrap(editor.editedSplines.first, file: file, line: line)
    }

    @MainActor func testNewMenuShapesBuildAndEnterTheMode() throws {
        let editor = try curveEditor()
        XCTAssertTrue(editor.canEditCurves)
        XCTAssertEqual(editor.history.undo.count, 1)
        editor.enterCurveEdit()
        let mode = try XCTUnwrap(editor.curveEditing)
        XCTAssertEqual(mode.target, .splines)
        XCTAssertEqual(try spline(editor).points.count, 4)
        XCTAssertEqual(editor.history.undo.count, 1, "entering changes nothing")
        editor.create("loft")
        XCTAssertNil(editor.curveEditing, "the new object is selected, so the mode no longer applies")
        let loft = try editor.game.shapePolygons(try XCTUnwrap(editor.entity).mesh)
        XCTAssertTrue(loft.isClosed)
        editor.create("text")
        let text = try XCTUnwrap(editor.entity.flatMap { editor.game.shapes[$0.mesh]?.text })
        XCTAssertEqual(text.glyphs?.name, "Georgia", "the installed font's outlines are copied in")
        XCTAssertTrue(editor.canEditCurves)
    }

    @MainActor func testEditsAreSingleUndoStepsAndFailuresChangeNothing() throws {
        let editor = try curveEditor()
        editor.enterCurveEdit()
        let key = try XCTUnwrap(editor.curveEditing?.key), original = editor.game.shapes[key]
        editor.applyCurveEdit(SplineEdit(.move, spline: 0, point: 1, position: V3(0, 1, 0)), label: "Move curve point")
        XCTAssertEqual(try spline(editor).points[1].position, V3(0, 1, 0))
        XCTAssertEqual(editor.history.undo.count, 2)
        editor.undo()
        XCTAssertEqual(editor.game.shapes[key], original)
        XCTAssertNotNil(editor.curveEditing, "undo keeps the mode")
        // Keys: select the last point, delete it, close the spline, step the handle kind.
        editor.curveEdit?.point = 3
        XCTAssertTrue(editor.curveKey(code: 51, text: "\u{7f}"))
        XCTAssertEqual(try spline(editor).points.count, 3)
        XCTAssertEqual(editor.curveEditing?.point, 2, "the selection stays on a real point")
        XCTAssertTrue(editor.curveKey(code: 8, text: "c"))
        XCTAssertTrue(try spline(editor).isClosed)
        let kind = try spline(editor).points[2].kind, kinds = SplineHandle.allCases
        XCTAssertTrue(editor.curveKey(code: 9, text: "v"))
        XCTAssertEqual(try spline(editor).points[2].kind, kinds[(kinds.firstIndex(of: kind)! + 1) % kinds.count])
        XCTAssertEqual(editor.history.undo.count, 4)
        XCTAssertFalse(editor.curveKey(code: 0, text: "a"), "other keys pass through")
        // Two points cannot lose another: the edit is refused, with no undo step and no change.
        editor.applyCurveEdit(SplineEdit(.open, spline: 0), label: "Open spline")
        editor.curveEdit?.point = 0
        _ = editor.curveKey(code: 51, text: "")
        let two = editor.game.shapes[key], steps = editor.history.undo.count
        XCTAssertEqual(try spline(editor).points.count, 2)
        editor.curveEdit?.point = 0
        _ = editor.curveKey(code: 51, text: "")
        XCTAssertEqual(editor.game.shapes[key], two)
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertTrue(editor.curveKey(code: 53, text: "\u{1b}"))
        XCTAssertNil(editor.curveEdit)
    }

    @MainActor func testDraggingAPointAndItsRadiusInTheViewport() throws {
        let editor = try curveEditor()
        editor.enterCurveEdit()
        let view = ViewRays(camera: editor.game.camera, size: V2(1200, 800))
        let entity = try XCTUnwrap(editor.entity)
        let start = try spline(editor).points[2].position
        let world = entity.position + D3(start)
        let pixel = try XCTUnwrap(view.project(world))
        XCTAssertTrue(editor.curvePointerDown(pixel, view: view, shift: false, option: false))
        XCTAssertEqual(editor.curveEditing?.point, 2)
        XCTAssertTrue(editor.curvePointerDragged(pixel + V2(40, 0), view: view))
        XCTAssertTrue(editor.curvePointerDragged(pixel + V2(80, -40), view: view))
        XCTAssertTrue(editor.curvePointerUp())
        let moved = try spline(editor).points[2].position
        XCTAssertGreaterThan(moved.x, start.x + 0.05)
        XCTAssertGreaterThan(moved.y, start.y + 0.02)
        XCTAssertEqual(moved.z, start.z, accuracy: 1e-4, "drags stay on the plane facing the camera")
        XCTAssertEqual(editor.history.undo.count, 2, "the whole drag is one step")
        // Radius: dragging right grows the selected point's radius.
        editor.curveEdit?.tool = .radius
        let at = try XCTUnwrap(view.project(entity.position + D3(moved)))
        XCTAssertTrue(editor.curvePointerDown(at, view: view, shift: false, option: false))
        XCTAssertTrue(editor.curvePointerDragged(at + V2(120, 0), view: view))
        XCTAssertTrue(editor.curvePointerUp())
        XCTAssertEqual(Double(try spline(editor).points[2].radius ?? 0), M_E, accuracy: 1e-3)
        XCTAssertEqual(editor.history.undo.count, 3)
        // Add: a click away from the curve extends the spline from its end.
        editor.curveEdit?.tool = .add
        editor.curveEdit?.point = 3
        let far = try XCTUnwrap(view.project(entity.position + D3(1.2, -0.6, 0)))
        XCTAssertTrue(editor.curvePointerDown(far, view: view, shift: false, option: false))
        XCTAssertTrue(editor.curvePointerUp())
        XCTAssertEqual(try spline(editor).points.count, 5)
        XCTAssertEqual(try spline(editor).points[4].position.x, 1.2, accuracy: 1e-3)
        XCTAssertEqual(editor.curveEditing?.point, 4)
    }
}
#endif
