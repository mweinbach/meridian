#if os(macOS)
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class EmissionOverrideTests: XCTestCase {
    @MainActor private func stage() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.game.register(texture: try Texture2D(width: 1, height: 1, pixels: [V4(repeating: 1)]), as: "Glow")
        editor.game.register(texture: try Texture2D(width: 1, height: 1, pixels: [V4(repeating: 0.5)]), as: "Other")
        try editor.game.setVisualMaterial(VisualMaterial(emission: V3(repeating: 1), emissionMap: "Glow", emissionStrength: 2), named: "Lamp")
        var bow = Entity(id: "Bow", position: D3(0, 1, 0))
        bow.visualMaterial = "Lamp"
        try editor.game.upsert(bow)
        editor.choose(.entity("Bow"))
        return editor
    }

    @MainActor func testEmissionOverridesReportWhenSet() throws {
        let editor = try stage()
        let bow = try XCTUnwrap(editor.game.entities["Bow"])
        XCTAssertFalse(MaterialField.emissionMap.isSet(on: bow))
        XCTAssertFalse(MaterialField.emissionStrength.isSet(on: bow))
        editor.modify { $0.emissionMap = "Other"; $0.emissionStrength = 3 }
        let changed = try XCTUnwrap(editor.game.entities["Bow"])
        XCTAssertTrue(MaterialField.emissionMap.isSet(on: changed))
        XCTAssertTrue(MaterialField.emissionStrength.isSet(on: changed))
    }

    @MainActor func testClearingEmissionOverridesRestoresTheMaterialLook() throws {
        let editor = try stage()
        editor.modify { $0.emissionMap = "Other"; $0.emissionStrength = 3 }
        let material = try XCTUnwrap(editor.game.visualMaterials["Lamp"])
        var resolved = VisualMaterial.resolve(try XCTUnwrap(editor.game.entities["Bow"]), library: editor.game.visualMaterials)
        XCTAssertEqual(resolved.emissionMap, "Other")
        XCTAssertEqual(resolved.emissionStrength, 3)
        editor.clearOverride(.emissionMap, on: ["Bow"])
        XCTAssertNil(editor.game.entities["Bow"]?.emissionMap)
        resolved = VisualMaterial.resolve(try XCTUnwrap(editor.game.entities["Bow"]), library: editor.game.visualMaterials)
        XCTAssertEqual(resolved.emissionMap, material.emissionMap)
        editor.clearOverride(.emissionStrength, on: ["Bow"])
        XCTAssertNil(editor.game.entities["Bow"]?.emissionStrength)
        resolved = VisualMaterial.resolve(try XCTUnwrap(editor.game.entities["Bow"]), library: editor.game.visualMaterials)
        XCTAssertEqual(resolved.emissionStrength, material.emissionStrength)
    }

    @MainActor func testClearAllOverridesClearsBothEmissionOverrides() throws {
        let editor = try stage()
        editor.modify { $0.emissionMap = "Other"; $0.emissionStrength = 3 }
        editor.clearAllOverrides(on: ["Bow"])
        let bow = try XCTUnwrap(editor.game.entities["Bow"])
        XCTAssertNil(bow.emissionMap)
        XCTAssertNil(bow.emissionStrength)
        XCTAssertFalse(MaterialField.emissionMap.isSet(on: bow))
        XCTAssertFalse(MaterialField.emissionStrength.isSet(on: bow))
    }

    @MainActor func testUndoRestoresClearedEmissionOverrides() throws {
        let editor = try stage()
        editor.modify { $0.emissionMap = "Other"; $0.emissionStrength = 3 }
        editor.clearOverride(.emissionMap, on: ["Bow"])
        editor.clearOverride(.emissionStrength, on: ["Bow"])
        XCTAssertNil(editor.game.entities["Bow"]?.emissionMap)
        XCTAssertNil(editor.game.entities["Bow"]?.emissionStrength)
        editor.undo()
        XCTAssertNil(editor.game.entities["Bow"]?.emissionMap)
        XCTAssertEqual(editor.game.entities["Bow"]?.emissionStrength, 3)
        editor.undo()
        XCTAssertEqual(editor.game.entities["Bow"]?.emissionMap, "Other")
        XCTAssertEqual(editor.game.entities["Bow"]?.emissionStrength, 3)
    }

    @MainActor func testMaterialFieldsIncludeEmissionMapAndStrength() {
        let fields = MaterialField.allCases
        XCTAssertTrue(fields.contains(.emissionMap))
        XCTAssertTrue(fields.contains(.emissionStrength))
        XCTAssertEqual(MaterialField.emissionMap.title, "Emission map")
        XCTAssertEqual(MaterialField.emissionStrength.title, "Emission strength")
        XCTAssertTrue(fields.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }
}
#endif
