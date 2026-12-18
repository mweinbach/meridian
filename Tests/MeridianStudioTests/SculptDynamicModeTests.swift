#if os(macOS)
import Foundation
import Meridian
@testable import MeridianStudio
import XCTest

final class SculptDynamicModeTests: XCTestCase {
    @MainActor func testDynamicTopologyControlsAndUndoSteps() throws {
        let (editor, view) = try SculptModeTests.sculptEditor(levels: 1)
        let name = try XCTUnwrap(editor.sculptMode?.name)
        let initialKey = try XCTUnwrap(editor.game.sculpt(name)?.key)
        let initialFaces = try XCTUnwrap(editor.game.sculpt(name)?.faceCount)
        let baseUndo = editor.history.undo.count

        // 1. Enable dynamic topology: one undo step, converts any quads.
        editor.setSculptDynamicTopology(true)
        XCTAssertTrue(editor.sculptMode?.detail.enabled == true)
        let enabledSculpt = try XCTUnwrap(editor.game.sculpt(name))
        XCTAssertTrue(enabledSculpt.isDynamicTopology)
        XCTAssertGreaterThanOrEqual(enabledSculpt.faceCount, initialFaces)
        XCTAssertEqual(editor.history.undo.count, baseUndo + 1)

        // 2. Stroke with pixel-sized detail (converts to perDab for exact replay).
        editor.changeSculptMode {
            $0.radius = 0.18
            $0.detail.sizing = .pixels
            $0.detail.pixels = 10
            $0.detail.mode = .both
            $0.symmetry = BrushSymmetry(mirror: ["x"])
            $0.tool = .brush(.draw)
        }
        let from = try XCTUnwrap(view.project(D3(-0.1, 0.1, 0.45)))
        let to = try XCTUnwrap(view.project(D3(0.1, 0.05, 0.45)))
        SculptModeTests.draw(.init(tool: .brush(.draw), samples: SculptModeTests.arc(from: from, to: to, bend: 6)), in: editor, view: view)
        let afterStroke = try XCTUnwrap(editor.game.sculpt(name))
        XCTAssertGreaterThan(afterStroke.faceCount, enabledSculpt.faceCount)
        XCTAssertEqual(editor.history.undo.count, baseUndo + 2)
        // LiveMesh must match dynamic slot counts.
        let bench = try XCTUnwrap(editor.sculptBench)
        XCTAssertEqual(bench.live.vertexCount, afterStroke.vertexSlotCount)
        XCTAssertEqual(bench.live.triangleCount, afterStroke.faceSlotCount)
        // Replaying the stored SculptStroke gives the exact same sculpt key.
        if case .stroke(let recorded) = SculptModeTests.storedActions(editor).last {
            var replayed = enabledSculpt
            _ = try replayed.apply(recorded)
            XCTAssertEqual(replayed.key, afterStroke.key, "Studio pixel-detail stroke must replay byte for byte")
        } else {
            XCTFail("Expected stored .stroke action")
        }

        // 3. Simplify brush.
        editor.changeSculptMode {
            $0.detail.sizing = .constant
            $0.detail.constant = 0.03
            $0.detail.mode = .refine
            $0.tool = .brush(.simplify)
        }
        SculptModeTests.draw(.init(tool: .brush(.simplify), samples: [.init(x: from.x, y: from.y, pressure: nil)]), in: editor, view: view)
        XCTAssertEqual(editor.history.undo.count, baseUndo + 3)

        // 4. Detail flood as one undo step.
        editor.changeSculptMode {
            $0.detail.constant = 0.06
            $0.detail.mode = .both
        }
        editor.floodSculptDetail()
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.history.undo.count, baseUndo + 4)
        let afterFlood = try XCTUnwrap(editor.game.sculpt(name))

        // 5. Box trim tool drag across the bottom of the sphere as one undo step.
        let botLeft = try XCTUnwrap(view.project(D3(-0.6, -0.2, 0)))
        let botRight = try XCTUnwrap(view.project(D3(0.6, -0.6, 0)))
        editor.changeSculptMode {
            $0.tool = .boxTrim
            $0.trim.orthographic = true
        }
        XCTAssertTrue(editor.sculptPointerDown(botLeft, view: view, keys: []))
        XCTAssertTrue(editor.sculptPointerDragged(botRight, view: view))
        XCTAssertTrue(editor.sculptPointerUp(botRight, view: view))
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.history.undo.count, baseUndo + 5)
        let afterTrim = try XCTUnwrap(editor.game.sculpt(name))
        let afterTrimKey = afterTrim.key
        XCTAssertLessThan(afterTrim.volume, afterFlood.volume)
        XCTAssertTrue(afterTrim.sharesDynamicLineage(with: afterFlood))

        // 5b. Undo and redo the trim directly yield exact keys.
        editor.undo()
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.game.sculpt(name)?.key, afterFlood.key)
        editor.redo()
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.game.sculpt(name)?.key, afterTrimKey)

        // 6. Undo all 5 steps back to the original quad sculpt.
        for _ in 0..<5 {
            editor.undo()
            XCTAssertNil(editor.message)
        }
        let restored = try XCTUnwrap(editor.game.sculpt(name))
        XCTAssertFalse(restored.isDynamicTopology)
        XCTAssertEqual(restored.key, initialKey)
    }
}
#endif
