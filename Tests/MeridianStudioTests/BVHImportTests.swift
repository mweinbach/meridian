#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class BVHImportTests: XCTestCase {
    @MainActor func testPreviewThenOneUndoableLibraryEdit() throws {
        let editor = try PoseModeTests.posingEditor()
        let key = try XCTUnwrap(editor.posedModel)
        let model = try XCTUnwrap(editor.game.model(key))
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Interchange/Landing.bvh")
        let motion = try BVHMotion(data: Data(contentsOf: file))
        let take = try motion.bake(on: model, model: key, name: "Landing")
        XCTAssertFalse(try take.skeleton(on: model, at: 4).isEmpty)
        XCTAssertNil(editor.game.poseClips["Landing"])
        XCTAssertTrue(editor.acceptBVHTake(take))
        XCTAssertEqual(editor.editedClip, "Landing")
        XCTAssertEqual(editor.game.poseClips["Landing"], take.clip)
        XCTAssertFalse(editor.acceptBVHTake(take))
        editor.undo()
        XCTAssertNil(editor.game.poseClips["Landing"])
        editor.redo()
        XCTAssertEqual(editor.game.poseClips["Landing"], take.clip)
    }
}
#endif
