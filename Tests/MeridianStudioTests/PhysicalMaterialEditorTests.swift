#if os(macOS)
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class PhysicalMaterialEditorTests: XCTestCase {
    @MainActor private func stage() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try editor.game.upsert(Entity(id: "Deck", position: .zero, body: Meridian.Body(mass: 18), surface: .wood))
        editor.choose(.entity("Deck"))
        return editor
    }

    @MainActor func testAutomaticDefaultsAndReadOnlyInspectionLeaveOldSceneUnchanged() throws {
        let editor = try stage()
        let bytes = try editor.game.save()
        let page = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        for key in ["physicalMaterials", "footwear", "usesRecordedAudio"] { XCTAssertNil(page[key]) }
        XCTAssertEqual(editor.game.footwearMaterial, .preset(.rubber))
        XCTAssertTrue(editor.game.usesRecordedAudio)
        let panel = PhysicalMaterialPanel(editor: editor, item: editor.entity)
        XCTAssertGreaterThan(NSHostingView(rootView: panel.frame(width: 295)).fittingSize.height, 0)
        editor.setFootwear(nil)
        editor.setRecordedAudio(true)
        editor.bindPhysicalMaterial(nil)
        editor.setSolidPercent(100)
        editor.updatePhysicalMaterial("wood") { $0.density = 1 }
        XCTAssertEqual(try editor.game.save(), bytes)
        XCTAssertFalse(editor.canUndo)
        XCTAssertFalse(editor.dirty)
    }

    @MainActor func testSharedMaterialRecomputesMassAndContactValuesAtomically() throws {
        let editor = try stage()
        editor.bindPhysicalMaterial("wood")
        editor.setSolidPercent(25)
        XCTAssertEqual(editor.entity?.body?.mass, 170)
        XCTAssertEqual(editor.entity?.body?.friction, Float(PhysicalMaterial.preset(.wood).friction))
        let original = try editor.game.save()
        let key = try XCTUnwrap(editor.copyPhysicalMaterial(named: "  Weathered oak  "))
        XCTAssertEqual(key, "Weathered oak")
        XCTAssertEqual(editor.entity?.physicalMaterial, key)
        editor.undo()
        XCTAssertEqual(try editor.game.save(), original)
        editor.redo()
        var second = Entity(id: "Bollard", position: D3(3, 0, 0), scale: V3(1, 2, 1),
                            body: Meridian.Body(solidFraction: 0.5))
        second.physicalMaterial = key
        try editor.game.upsert(second)
        editor.updatePhysicalMaterial(key) {
            $0.density = 780
            $0.friction = 0.68
            $0.restitution = 0.21
        }
        XCTAssertEqual(editor.entity?.body?.mass, 195)
        XCTAssertEqual(editor.game.entities["Bollard"]?.body?.mass, 780)
        XCTAssertEqual(editor.game.entities["Bollard"]?.body?.friction, 0.68)
        XCTAssertEqual(editor.entity?.body?.restitution, 0.21)
        editor.undo()
        XCTAssertEqual(editor.entity?.body?.mass, 170)
        XCTAssertEqual(editor.game.entities["Bollard"]?.body?.mass, 680)
        editor.redo()
        editor.modify { $0.scale.x = 2 }
        XCTAssertEqual(editor.entity?.body?.mass, 390)
        editor.bindPhysicalMaterial(nil)
        XCTAssertNil(editor.entity?.body?.solidFraction)
        XCTAssertEqual(editor.entity?.body?.mass, 390)
        editor.undo()
        editor.setBodyKind(.kinematic)
        XCTAssertNil(editor.entity?.body?.solidFraction)
        XCTAssertEqual(editor.entity?.physicalMaterial, key)
        XCTAssertEqual(editor.entity?.body?.kind, .kinematic)
        editor.undo()
        XCTAssertEqual(editor.entity?.body?.solidFraction, 0.25)
        XCTAssertNil(editor.message)
    }

    @MainActor func testRejectedMaterialEditsDoNotPolluteHistory() throws {
        let editor = try stage()
        XCTAssertNil(editor.copyPhysicalMaterial(named: "stone"))
        XCTAssertFalse(editor.canUndo)
        editor.message = nil
        editor.bindPhysicalMaterial("wood")
        let name = try XCTUnwrap(editor.copyPhysicalMaterial(named: "Dock"))
        editor.modify { $0.scale = V3(repeating: 10) }
        editor.setSolidPercent(100)
        let before = try editor.game.save()
        editor.updatePhysicalMaterial(name) { $0.density = 1140 }
        XCTAssertTrue(editor.message?.contains("Deck") == true)
        XCTAssertEqual(try editor.game.save(), before)
        editor.setSolidPercent(110)
        XCTAssertEqual(try editor.game.save(), before)
        editor.undo()
        XCTAssertNil(editor.entity?.body?.solidFraction)
        XCTAssertEqual(editor.entity?.body?.mass, 18)
    }

    @MainActor func testFootwearAndRecordingPreferencePersistWithoutRemovingBanksOrChangingThePreviewSource() throws {
        let editor = try stage()
        let clip = try AudioClip(sampleRate: 48_000, frames: [V2](repeating: .zero, count: 64))
        editor.game.register(sound: clip, as: "Step")
        try editor.game.setFootstepSounds(["wood": ["Step"]])
        let sole = try XCTUnwrap(editor.copyPhysicalMaterial(named: "Boot", from: "rubber"))
        XCTAssertNil(editor.entity?.physicalMaterial)
        editor.setFootwear(sole)
        editor.updatePhysicalMaterial(sole) { $0.friction = 0.87 }
        editor.setRecordedAudio(false)
        let bytes = try editor.game.save()
        let second = Game(terrain: false)
        second.register(sound: clip, as: "Step")
        try second.load(bytes)
        XCTAssertEqual(second.footwearMaterial.friction, 0.87)
        XCTAssertFalse(second.usesRecordedAudio)
        XCTAssertEqual(second.footstepSounds["wood"], ["Step"])
        editor.testPhysics()
        editor.setRecordedAudio(true)
        editor.restartPhysicsPreview()
        XCTAssertTrue(editor.game.usesRecordedAudio)
        editor.stopPhysicsPreview(apply: true)
        XCTAssertEqual(try editor.game.save(), bytes)
        editor.undo()
        XCTAssertTrue(editor.game.usesRecordedAudio)
        XCTAssertEqual(editor.game.footstepSounds["wood"], ["Step"])
        XCTAssertNil(editor.message)
    }

    @MainActor func testPreviewRetainsTheSelectedImpactPastItsAudioWindowAndClearsItOnRestart() throws {
        let editor = try stage()
        editor.bindPhysicalMaterial("wood")
        editor.modify { $0.position.y = 1.25 }
        try editor.game.upsert(Entity(id: "Pier", position: D3(0, -0.5, 0), scale: V3(5, 1, 5), solid: true))
        let authored = try editor.game.save()
        editor.testPhysics()
        XCTAssertNil(editor.previewImpact)
        editor.soloSelected = true
        editor.physicsMonitor = .water
        XCTAssertEqual(editor.monitoredSource, "Deck")
        for _ in 0..<60 where editor.previewImpact == nil { editor.game.step() }
        let first = try XCTUnwrap(editor.previewImpact)
        XCTAssertEqual(first.tick, editor.game.tick)
        XCTAssertEqual(Set([first.a, first.b]), ["Deck", "Pier"])
        XCTAssertGreaterThan(first.excitation.impactEnergy, 0)
        XCTAssertGreaterThan(first.excitation.peakForce, 0)
        editor.game.step(ticks: 180)
        let last = try XCTUnwrap(editor.previewImpact)
        XCTAssertGreaterThanOrEqual(last.tick, first.tick)
        XCTAssertLessThan(last.tick, editor.game.tick - 4)
        editor.restartPhysicsPreview()
        XCTAssertNil(editor.previewImpact)
        XCTAssertEqual(editor.monitoredSource, "Deck")
        XCTAssertEqual(editor.physicsMonitor, .water)
        editor.togglePlay()
        XCTAssertNil(editor.monitoredSource)
        XCTAssertFalse(editor.soloSelected)
        XCTAssertEqual(editor.physicsMonitor, .mix)
        XCTAssertEqual(try editor.game.save(), authored)
    }

    @MainActor func testLiquidMonitorPersistsAcrossRestartsButNeverChangesTheAsset() throws {
        let editor = try stage()
        try editor.game.upsert(Entity(id: "Deck", position: D3(0,-0.3,0), scale: V3(0.75,0.1,0.75),
                                      solid: true, surface: .metal))
        var drop = Entity(id: "Rain", position: .zero)
        drop.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1, fillMin: V3(0.45,0.65,0.45),
                                     fillMax: V3(0.55,0.75,0.55), viscosity: 0)
        try editor.game.upsert(drop)
        let before = try editor.game.save()
        editor.testPhysics()
        editor.soloSelected = true
        editor.physicsMonitor = .receiver
        editor.game.step(ticks: 30)
        let event = try XCTUnwrap(editor.previewLoad)
        XCTAssertEqual(event.load.input.collider, "Deck")
        XCTAssertEqual(event.tick, 17)
        XCTAssertGreaterThan(event.load.structuralWork, 0)
        XCTAssertEqual(editor.monitoredSource, "Deck")
        editor.restartPhysicsPreview()
        XCTAssertNil(editor.previewLoad)
        XCTAssertEqual(editor.physicsMonitor, .receiver)
        editor.stopPhysicsPreview(apply: true)
        XCTAssertEqual(editor.physicsMonitor, .mix)
        XCTAssertNil(editor.previewLoad)
        XCTAssertEqual(try editor.game.save(), before)
    }

    @MainActor func testShoreMonitorFollowsSelectionAndResetsWithoutEditingTheScene() throws {
        let editor = try stage()
        editor.game.environment.ocean = Ocean(height:0.85, direction:V2(1,0),windSpeed:6)
        editor.setBodyKind(nil)
        editor.bindPhysicalMaterial("wood")
        var rock = Entity(id:"Shelf",position:D3(2,0,0))
        rock.physicalMaterial = "stone"
        try editor.game.upsert(rock)
        let before = try editor.game.save()
        editor.testPhysics()
        editor.physicsMonitor = .shore
        XCTAssertEqual(editor.monitoredShore,Set(["Deck","Shelf"]))
        editor.soloSelected = true
        editor.game.step()
        XCTAssertEqual(editor.monitoredShore,["Deck"])
        XCTAssertEqual(editor.previewLoad?.load.input.collider,"Deck")
        XCTAssertGreaterThan(try XCTUnwrap(editor.previewLoad?.load.input.energy),0)
        editor.restartPhysicsPreview()
        XCTAssertNil(editor.previewLoad)
        XCTAssertEqual(editor.monitoredShore,["Deck"])
        editor.togglePlay()
        XCTAssertNil(editor.monitoredShore)
        XCTAssertEqual(editor.physicsMonitor,.mix)
        XCTAssertEqual(try editor.game.save(),before)
    }

    @MainActor func testSwitchingFromASealedHullClearsDynamicOnlyPropertiesAndSupportsUndo() throws {
        let editor = try stage()
        editor.modify {
            $0.body = Meridian.Body(mass:15, displacement:0.65, waterDrag:0.5,
                                    radiusOfGyration:V3(0.5,0.5,0.6),waveDamping:0.82)
        }
        let original = try XCTUnwrap(editor.entity?.body)
        editor.setBodyKind(.kinematic)
        XCTAssertEqual(editor.entity?.body?.kind,.kinematic)
        XCTAssertNil(editor.entity?.body?.waveDamping)
        XCTAssertNil(editor.entity?.body?.radiusOfGyration)
        editor.undo()
        XCTAssertEqual(editor.entity?.body,original)
    }

    @MainActor func testMaterialFieldsCommitMetricUnitsAtNativeWidth() throws {
        let editor = try stage()
        let name = try XCTUnwrap(editor.copyPhysicalMaterial(named: "Lining"))
        let material = try XCTUnwrap(editor.game.physicalMaterials[name])
        let fields = PhysicalMaterialFields(editor: editor, key: name, material: material)
        let host = NSHostingView(rootView: fields.font(.system(size: 12)).frame(width: 265)
            .fixedSize(horizontal: false, vertical: true))
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        var stack: [NSView] = [host]
        var entries = [String: NSTextField]()
        while let view = stack.popLast() {
            stack.append(contentsOf: view.subviews)
            guard let field = view as? NSTextField, field.isEditable, let label = field.accessibilityLabel() else { continue }
            let frame = field.convert(field.bounds, to: host)
            XCTAssertGreaterThanOrEqual(frame.minX, 0)
            XCTAssertLessThanOrEqual(frame.maxX, 265)
            entries[label] = field
        }
        XCTAssertEqual(entries.count, 8)
        for (label, text) in [("Young’s modulus · MPa", "14"), ("Porosity · %", "8"), ("RMS relief · µm", "83")] {
            let field = try XCTUnwrap(entries[label])
            let delegate = try XCTUnwrap(field.delegate as? Entry.Coordinator)
            field.stringValue = text
            delegate.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        }
        let result = try XCTUnwrap(editor.game.physicalMaterials[name])
        XCTAssertEqual(result.youngModulus, 14_000_000, accuracy: 1e-6)
        XCTAssertEqual(result.porosity, 0.08, accuracy: 1e-9)
        XCTAssertEqual(result.roughness, 0.000083, accuracy: 1e-12)
        XCTAssertNil(editor.message)
    }
}
#endif
