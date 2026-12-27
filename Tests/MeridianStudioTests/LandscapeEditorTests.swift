#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

final class LandscapeEditorTests: XCTestCase {
    @MainActor func testMixedEditUndoRedoAndDraftDoesNotOverwriteAfterUndo() throws {
        let editor = try Editor(url: nil)
        editor.activate(.sculpt)
        editor.brush.action = .paint
        editor.brush.biome = TerrainBiome(.marsh, seed: 42)
        editor.beginStroke()
        editor.paint(at: D3(120, 5, 36), shift: false)
        editor.paint(at: D3(140, 5, 36), shift: false)
        editor.finishGesture()
        let painted = editor.game.terrainEdits
        XCTAssertGreaterThan(painted.count, 1)
        XCTAssertTrue(painted.allSatisfy { $0.biome == editor.brush.biome })
        editor.undo()
        XCTAssertTrue(editor.game.terrainEdits.isEmpty)
        editor.redo()
        XCTAssertEqual(editor.game.terrainEdits, painted)

        editor.brush.action = .path
        editor.gradeDraft.add(D3(120, 5, 36), moving: false)
        editor.gradeDraft.add(D3(144, 5, 36), moving: false)
        editor.gradeDraft.add(D3(168, 5, 36), moving: false)
        XCTAssertFalse(editor.gradeDraft.preview.isEmpty)
        editor.commitGrade()
        let paved = editor.game.terrainEdits
        XCTAssertEqual(paved.count, painted.count + 1)
        let i = try XCTUnwrap(editor.gradeDraft.index)
        editor.gradeDraft.selected = 1
        editor.gradeDraft.add(D3(144, 1, 24), moving: true)
        editor.commitGrade()
        XCTAssertEqual(try XCTUnwrap(editor.game.groundHeight(x: 144, z: 24)), 1, accuracy: 1e-12)
        editor.undo()
        XCTAssertEqual(editor.game.terrainEdits, paved)
        editor.commitGrade()
        XCTAssertEqual(editor.game.terrainEdits, paved, "The draft is stale after undo")
        editor.redo()
        XCTAssertEqual(editor.game.terrainEdits[i].controls[1], D3(144, 1, 24))
        editor.removeGrade()
        XCTAssertEqual(editor.game.terrainEdits, painted)
        editor.undo()
        XCTAssertEqual(editor.game.terrainEdits[i].controls[1], D3(144, 1, 24))
    }

    @MainActor func testBakedDistrictIsOneUndoableChange() throws {
        let editor = try Editor(url: nil)
        editor.edit { try $0.sculpt(TerrainEdit(center: SIMD2(140, 36), radius: 50, mode: .flatten, value: 4, falloff: 0)) }
        let before = editor.game.entities
        editor.gradeDraft.add(D3(119, 4, 36), moving: false)
        editor.gradeDraft.add(D3(161, 4, 36), moving: false)
        editor.commitGrade()
        let road = editor.game.terrainEdits
        editor.buildStreet()
        let district = editor.game.entities
        XCTAssertGreaterThan(district.count, before.count)
        XCTAssertGreaterThan(editor.game.terrainEdits.count, road.count)
        editor.undo()
        XCTAssertEqual(editor.game.entities, before)
        XCTAssertEqual(editor.game.terrainEdits, road)
        editor.redo()
        XCTAssertEqual(editor.game.entities, district)
    }
}
#endif
