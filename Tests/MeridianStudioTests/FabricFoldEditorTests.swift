#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class FabricFoldEditorTests: XCTestCase {
    @MainActor func testFoldTurnsUseDegreesAndUndoPreservesTheClosedHem() throws {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        editor.create("cloth")
        editor.setFabric(.wool)
        editor.setClosedHem(true)
        editor.setFoldCount(3)
        XCTAssertEqual(editor.entity?.cloth?.fabric?.foldProfile, [-1, 1, -1])
        editor.setFoldTurn(1, degrees: 90)
        XCTAssertEqual(try XCTUnwrap(editor.entity?.cloth?.fabric?.foldProfile?[1]), .pi / 2, accuracy: 1e-6)
        editor.setFoldTurn(1, degrees: 200)
        XCTAssertNotNil(editor.message)
        editor.setFoldCount(1)
        editor.setFoldTurn(2, degrees: -30)
        XCTAssertEqual(editor.entity?.cloth?.fabric?.foldProfile, [-1])
        editor.undo()
        XCTAssertEqual(editor.entity?.cloth?.fabric?.foldProfile?.count, 3)
        editor.redo()
        editor.setFoldCount(2, for: \.dropProfile)
        editor.setFoldTurn(0, degrees: -45, for: \.dropProfile)
        editor.setFoldCount(0)
        XCTAssertNil(editor.entity?.cloth?.fabric?.foldProfile)
        XCTAssertEqual(try XCTUnwrap(editor.entity?.cloth?.fabric?.dropProfile?[0]), -.pi / 4, accuracy: 1e-6)
        XCTAssertEqual(editor.entity?.cloth?.closedHem, true)
    }
}
#endif
