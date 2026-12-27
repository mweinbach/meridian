#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class SketchFieldsTests: XCTestCase {
    @MainActor func testStarterDimensionUndoRedoAndInvalidDraft() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.create("sketch")
        let key = try XCTUnwrap(editor.entity?.mesh)
        let before = try XCTUnwrap(editor.game.shapes[key]?.sketch)
        XCTAssertEqual(before, .bracket)
        let count = editor.history.undo.count
        var next = before
        next.size = "1 cm"
        XCTAssertTrue(editor.setSketch(next, for: key))
        XCTAssertEqual(editor.history.undo.count, count + 1)
        XCTAssertEqual(try editor.game.shapePolygons(key).bounds.high.z, 0.005, accuracy: 1e-7)
        var conflict = next
        conflict.constraints.append(.init(.length, [0, 1], "50 mm"))
        XCTAssertFalse(editor.setSketch(conflict, for: key))
        XCTAssertEqual(editor.history.undo.count, count + 1)
        XCTAssertEqual(editor.game.shapes[key]?.sketch, next)
        XCTAssertNotNil(editor.message)
        editor.undo()
        XCTAssertEqual(editor.game.shapes[key]?.sketch, before)
        XCTAssertEqual(try editor.game.shapePolygons(key).bounds.high.z, 0.003, accuracy: 1e-7)
        editor.redo()
        XCTAssertEqual(editor.game.shapes[key]?.sketch, next)
        XCTAssertEqual(editor.entity?.mesh, key)
    }
}
#endif
