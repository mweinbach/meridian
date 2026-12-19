#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class PrincipledMaterialEditorTests: XCTestCase {
    @MainActor func testUpdateMaterialUndoRedoAndSwatchRendersPresets() async throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        let name = try XCTUnwrap(editor.createMaterial(from: "carPaint"))
        XCTAssertEqual(editor.game.visualMaterials[name]?.clearcoat, 1)
        editor.updateMaterial(name, field: "sheen") { $0.sheen = 0.45; $0.sheenTint = V3(0.9, 0.7, 1.0) }
        XCTAssertEqual(editor.game.visualMaterials[name]?.sheen, 0.45)
        editor.updateMaterial(name, field: "ior") { $0.ior = 0.2 }
        XCTAssertNotNil(editor.message, "Invalid IOR must set an error message")
        XCTAssertNil(editor.game.visualMaterials[name]?.ior)
        editor.undo()
        XCTAssertNil(editor.game.visualMaterials[name]?.sheen)
        editor.redo()
        XCTAssertEqual(editor.game.visualMaterials[name]?.sheen, 0.45)

        for preset in ["carPaint", "ceramic", "clearGlass", "frostedGlass", "velvet", "wax", "jade"] {
            let look = try XCTUnwrap(VisualMaterial.presets[preset])
            let image = await MaterialStudio.render(look, albedo: nil, size: 32)
            XCTAssertNotNil(image, "Swatch failed for \(preset)")
        }
    }
}
#endif
