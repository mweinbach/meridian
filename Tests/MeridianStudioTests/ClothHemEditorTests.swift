#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class ClothHemEditorTests: XCTestCase {
    @MainActor func testClosedHemCanBePreviewedUndoneAndRestored() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        editor.create("cloth")
        editor.setFabric(.wool)
        editor.updateFabric { $0.thickness = 0.004 }
        let original = try XCTUnwrap(editor.entity?.cloth)
        let planar = try XCTUnwrap(editor.game.scene(indirect: false).allDraws.first?.mesh)
        editor.setClosedHem(true)
        XCTAssertEqual(editor.entity?.cloth?.closedHem, true)
        XCTAssertEqual(editor.entity?.cloth?.fabric, original.fabric)
        let folded = try XCTUnwrap(editor.game.scene(indirect: false).allDraws.first?.mesh)
        XCTAssertGreaterThan(folded.vertices.count, 2 * planar.vertices.count)
        editor.undo()
        XCTAssertEqual(editor.entity?.cloth, original)
        editor.redo()
        XCTAssertEqual(editor.entity?.cloth?.closedHem, true)
        editor.setClosedHem(false)
        XCTAssertEqual(editor.entity?.cloth, original)
    }
}
#endif
