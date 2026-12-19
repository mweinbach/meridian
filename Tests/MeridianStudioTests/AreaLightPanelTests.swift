#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class AreaLightPanelTests: XCTestCase {
    @MainActor private func makeEditor() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "prop", mesh: "cube", position: D3(0, 1, -4)))
        editor.game.camera = Camera(position: D3(0, 1.5, 0), yaw: 0, pitch: 0)
        editor.choose(.entity("prop"))
        return editor
    }

    @MainActor func testAddEditUndoAndRemoveAreaLight() throws {
        let editor = try makeEditor()
        let light = AreaLight(shape: .rectangle, color: V3(1, 0.9, 0.8), intensity: 22, width: 2.0, height: 1.0, castsShadow: true)
        XCTAssertNil(editor.setAreaLight(light))
        XCTAssertEqual(editor.game.entities["prop"]?.areaLight, light)

        editor.undo()
        XCTAssertNil(editor.game.entities["prop"]?.areaLight)
        editor.redo()
        XCTAssertEqual(editor.game.entities["prop"]?.areaLight, light)

        XCTAssertNil(editor.setAreaLight(nil))
        XCTAssertNil(editor.game.entities["prop"]?.areaLight)
        editor.undo()
        XCTAssertNotNil(editor.game.entities["prop"]?.areaLight)

        // addAreaLight creates a hidden entity and selects it.
        editor.addAreaLight(.disk)
        let id = try XCTUnwrap(editor.entity?.id)
        XCTAssertNotEqual(id, "prop")
        XCTAssertEqual(editor.game.entities[id]?.hidden, true)
        XCTAssertEqual(editor.game.entities[id]?.areaLight?.shape, .disk)

        let stepsBefore = editor.history.undo.count
        var bad = AreaLight(shape: .disk, intensity: -10)
        XCTAssertNotNil(editor.setAreaLight(bad))
        XCTAssertEqual(editor.history.undo.count, stepsBefore)
        XCTAssertEqual(editor.game.entities[id]?.areaLight?.intensity, 15)

        bad.intensity = 35
        bad.shape = .tube
        bad.width = 2.4
        XCTAssertNil(editor.setAreaLight(bad))
        XCTAssertEqual(editor.game.entities[id]?.areaLight?.shape, .tube)
        XCTAssertEqual(editor.game.entities[id]?.areaLight?.width, 2.4)
        editor.undo()
        XCTAssertEqual(editor.game.entities[id]?.areaLight?.shape, .disk)
    }
}
#endif
