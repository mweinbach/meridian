#if os(macOS)
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class WorldPhysicsEditorTests: XCTestCase {
    @MainActor private func stage() throws -> Editor {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        return editor
    }

    @MainActor func testGravityPresetsUndoAndPreviewUseTheSavedWorld() throws {
        let editor = try stage()
        XCTAssertFalse(editor.dirty)
        editor.updatePhysics { $0.gravity = GravityPreset.earth.magnitude }
        XCTAssertFalse(editor.canUndo)
        editor.updatePhysics { $0.gravity = -1 }
        XCTAssertNotNil(editor.message)
        XCTAssertFalse(editor.dirty)
        editor.message = nil

        editor.updatePhysics {
            $0.waterDensity = 1025
            $0.characterGravityScale = 1
            $0.substeps = 6
            $0.velocityIterations = 18
            $0.positionIterations = 12
        }
        let earth = editor.game.physics
        editor.updatePhysics { $0.gravity = GravityPreset.moon.magnitude }
        var moon = earth
        moon.gravity = 1.62
        XCTAssertEqual(editor.game.physics, moon)
        editor.undo()
        XCTAssertEqual(editor.game.physics, earth)
        editor.redo()
        XCTAssertEqual(editor.game.physics, moon)

        try editor.game.upsert(Entity(id: "Ball", position: D3(0, 10, 0), body: Meridian.Body()))
        let before = try editor.game.save()
        editor.mode = .fly
        editor.togglePlay()
        XCTAssertTrue(editor.playing)
        editor.updatePhysics { $0.gravity = GravityPreset.zero.magnitude }
        editor.game.step(ticks: 60)
        let ball = try XCTUnwrap(editor.game.entities["Ball"])
        XCTAssertEqual(ball.velocity.y, -moon.gravity, accuracy: 0.00001)
        editor.togglePlay()
        XCTAssertNil(editor.message)
        XCTAssertEqual(try editor.game.save(), before)
        editor.updatePhysics { $0 = WorldPhysics() }
        XCTAssertEqual(editor.game.physics, WorldPhysics())
        editor.undo()
        XCTAssertEqual(editor.game.physics, moon)
    }

    @MainActor func testLiquidOverridesStartAtCurrentWorldAndCanReturnToInheritance() throws {
        let editor = try stage()
        editor.updatePhysics { $0.gravity = GravityPreset.mars.magnitude; $0.waterDensity = 1025 }
        editor.addLiquid()
        let tank = try XCTUnwrap(editor.entity)
        XCTAssertNil(tank.liquid?.gravityOverride)
        XCTAssertNil(tank.liquid?.density)
        let initial = try XCTUnwrap(editor.game.liquidReport(tank.id))
        XCTAssertEqual(initial.gravity.y, -3.71, accuracy: 0.00001)
        XCTAssertEqual(initial.density, 1025)
        editor.game.step(ticks: 2)
        let water = try XCTUnwrap(editor.game.liquidState(tank.id))
        editor.setLocalGravity(true)
        editor.setLocalDensity(true)
        XCTAssertEqual(editor.entity?.liquid?.gravityOverride, V3(0, -3.71, 0))
        XCTAssertEqual(editor.entity?.liquid?.density, 1025)
        editor.updateLiquid { $0.twoWay = false; $0.surfaceTension = 0.073 }
        editor.updatePhysics { $0 = WorldPhysics() }
        XCTAssertEqual(editor.game.liquidState(tank.id), water)
        let local = try XCTUnwrap(editor.game.liquidReport(tank.id))
        XCTAssertEqual(local.gravity, initial.gravity)
        XCTAssertEqual(local.mass, initial.mass)
        XCTAssertEqual(editor.entity?.liquid?.twoWay, false)
        XCTAssertEqual(editor.entity?.liquid?.surfaceTension, 0.073)
        editor.updateLiquid { $0.surfaceTension = 1.1 }
        XCTAssertTrue(editor.message?.contains("tension") == true)
        editor.updateLiquid { $0.density = 0 }
        XCTAssertTrue(editor.message?.contains("density") == true)
        editor.updateLiquid { $0.gravityOverride = V3(90, -90, 0) }
        XCTAssertTrue(editor.message?.contains("gravity") == true)
        editor.message = nil
        editor.setLocalGravity(false)
        editor.setLocalDensity(false)
        let inherited = try XCTUnwrap(editor.game.liquidReport(tank.id))
        XCTAssertEqual(inherited.gravity.y, -WorldPhysics.standardGravity, accuracy: 0.00001)
        XCTAssertEqual(inherited.density, 1000)
        XCTAssertEqual(editor.game.liquidState(tank.id), water)
        editor.undo()
        XCTAssertEqual(editor.entity?.liquid?.density, 1025)
        editor.undo()
        XCTAssertEqual(editor.entity?.liquid?.gravityOverride, V3(0, -3.71, 0))
        XCTAssertNil(editor.message)
    }

    @MainActor func testPhysicsPreviewSkipsOpeningAndDiscardsEverySimulatedChange() throws {
        let editor = try stage()
        editor.addLiquid()
        let id = try XCTUnwrap(editor.entity?.id)
        editor.newSequence("Opening")
        editor.setOpening(true)
        let authored = editor.game
        try authored.setMission(title: "Pump", steps: [MissionStep(target: id, title: "Test tank")])
        try authored.playReplay(GameReplay(duration: 60, keys: []))
        let saved = try authored.save()
        let mode = editor.mode
        editor.testPhysics()
        XCTAssertTrue(editor.testingPhysics)
        XCTAssertTrue(editor.playing)
        let preview = editor.game
        XCTAssertFalse(preview === authored)
        XCTAssertNil(preview.playback)
        XCTAssertNil(preview.replay)
        XCTAssertNil(preview.mission)
        XCTAssertEqual(editor.mode, .fly)
        editor.testPhysics()
        XCTAssertTrue(editor.game === preview)
        editor.updatePhysics { $0.gravity = 0; $0.waterDensity = 820 }
        preview.step(ticks: 3)
        XCTAssertEqual(preview.liquidReport(id)?.density, 820)
        XCTAssertEqual(authored.physics, WorldPhysics())
        XCTAssertFalse(editor.save())
        editor.togglePlay()
        XCTAssertFalse(editor.testingPhysics)
        XCTAssertFalse(editor.playing)
        XCTAssertEqual(editor.mode, mode)
        XCTAssertTrue(editor.game === authored)
        XCTAssertEqual(try editor.game.save(), saved)
        XCTAssertEqual(editor.opening?.name, "Opening")
        XCTAssertNil(editor.message)
        editor.togglePlay()
        XCTAssertEqual(editor.game.playback?.name, "Opening")
        editor.togglePlay()
    }

    @MainActor func testApplyingPreviewTransfersOnlySettingsInOneUndoStep() throws {
        let editor = try stage()
        let initial = editor.game
        try initial.upsert(Entity(id: "Crate", position: D3(0, 10, 0), body: Meridian.Body()))
        editor.choose(.entity("Crate"))
        let source = try initial.save()
        editor.testPhysics()
        editor.updatePhysics { $0.gravity = 1.62 }
        editor.updatePhysics { $0.substeps = 7; $0.waterDensity = 1120 }
        editor.game.step(ticks: 30)
        XCTAssertFalse(editor.dirty)
        XCTAssertFalse(editor.canUndo)
        XCTAssertLessThan(try XCTUnwrap(editor.entity).position.y, 10)
        let expected = editor.game.physics
        editor.restartPhysicsPreview()
        XCTAssertTrue(editor.testingPhysics)
        XCTAssertEqual(editor.game.tick, 0)
        XCTAssertEqual(editor.entity?.position.y, 10)
        XCTAssertEqual(editor.game.physics, expected)
        editor.game.step(ticks: 10)
        editor.stopPhysicsPreview(apply: true)
        XCTAssertTrue(editor.game === initial)
        XCTAssertFalse(editor.playing)
        XCTAssertEqual(editor.game.physics, expected)
        XCTAssertEqual(editor.game.tick, 0)
        XCTAssertEqual(editor.entity?.position.y, 10)
        XCTAssertTrue(editor.dirty)
        editor.undo()
        XCTAssertEqual(try editor.game.save(), source)
        XCTAssertFalse(editor.dirty)
        XCTAssertFalse(editor.canUndo)
        editor.redo()
        XCTAssertEqual(editor.game.physics, expected)
        XCTAssertEqual(editor.entity?.velocity, .zero)
        editor.testPhysics()
        editor.stopPhysicsPreview(apply: true)
        editor.undo()
        XCTAssertFalse(editor.dirty)
        XCTAssertNil(editor.message)
    }

    @MainActor func testPreviewPreservesTheVisibilityOfAnInProgressMission() throws {
        let editor = try stage()
        let game = editor.game
        try game.upsert(Entity(id: "Before", position: .zero))
        try game.upsert(Entity(id: "After", position: .zero, hidden: true))
        game.setView(.firstPerson, at: .zero)
        try game.setMission(title: "Water", steps: [
            MissionStep(target: "Before", title: "Open the gate", hide: true, reveal: "After"),
            MissionStep(target: "After", title: "Close the gate")
        ])
        XCTAssertTrue(game.interact())
        let before = try game.save()
        editor.testPhysics()
        XCTAssertNil(editor.game.mission)
        XCTAssertTrue(editor.game.entities["Before"]?.hidden == true)
        XCTAssertFalse(editor.game.entities["After"]?.hidden == true)
        editor.togglePlay()
        XCTAssertEqual(try editor.game.save(), before)
    }

    @MainActor func testLiquidMapsAndPhysicsRoundTripThroughStudioSceneFile() throws {
        let editor = try stage()
        defer { try? FileManager.default.removeItem(at: editor.staging) }
        try FileManager.default.createDirectory(at: editor.root, withIntermediateDirectories: true)
        editor.addLiquid()
        let id = try XCTUnwrap(editor.entity?.id)
        editor.updatePhysics { $0.gravity = 2.5; $0.waterDensity = 1025 }
        editor.updateLiquid { $0.density = 1160; $0.twoWay = false }
        for kind in ["texture", "normal", "orm"] {
            let file = editor.root.appendingPathComponent(kind + ".ppm")
            try Data("P3\n1 1\n255\n128 128 255\n".utf8).write(to: file)
            editor.importAsset(file, kind: kind)
        }
        editor.modify { $0.uv = UVMapping(projection: .box, scale: V2(2, 3)) }
        XCTAssertNil(editor.message)
        let scene = editor.root.appendingPathComponent("Water.scene.json")
        try editor.writeScene(to: scene)
        XCTAssertFalse(editor.dirty)
        let restored = try Editor(url: scene, audioEnabled: false)
        XCTAssertEqual(restored.game.physics, editor.game.physics)
        XCTAssertEqual(restored.game.entities[id], editor.entity)
        let draw = try XCTUnwrap(restored.game.scene(indirect: false).draws.first { $0.material.kind == .liquid })
        XCTAssertNotNil(draw.material.albedo)
        XCTAssertNotNil(draw.material.normalMap)
        XCTAssertNotNil(draw.material.orm)
    }

    func testChangingHullModeKeepsOnlyCompatibleFields() {
        var hull = Meridian.Body(mass: 65, buoyancy: 2, ballast: 0.2)
        XCTAssertEqual(HullMode(hull), .ratio)
        HullMode.volume.apply(to: &hull)
        XCTAssertEqual(hull.displacement, 1)
        XCTAssertNil(hull.buoyancy)
        hull.displacement = 0.65
        hull.waterDrag = 1.2
        hull.waveDamping = 0.82
        HullMode.volume.apply(to: &hull)
        XCTAssertEqual(hull.waterDrag, 1.2)
        XCTAssertEqual(hull.waveDamping, 0.82)
        XCTAssertEqual(hull.displacement, 0.65)
        XCTAssertTrue(hull.isValid)
        HullMode.ratio.apply(to: &hull)
        XCTAssertNil(hull.displacement)
        XCTAssertNil(hull.waterDrag)
        XCTAssertNil(hull.waveDamping)
        XCTAssertEqual(hull.buoyancy, 2)
        XCTAssertEqual(hull.ballast, 0.2)
        HullMode.off.apply(to: &hull)
        hull.kind = .kinematic
        XCTAssertTrue(hull.isValid)
        XCTAssertNil(hull.ballast)
        XCTAssertNil(hull.buoyancy)
    }

    func testInspectorCountsFullAndReducedModelParts() throws {
        let plane = try ShapeRecipe(kind: "plane", segments: 256).build().preparingDetail()
        let coarsest = try XCTUnwrap(plane.detailLevels.last?.mesh)
        let cube = Meridian.Mesh.cube()
        let model = Model(parts: [.init(mesh: plane, material: Meridian.Material()),
                                  .init(mesh: cube, material: Meridian.Material())])
        let summary = ModelGeometrySummary(model)
        XCTAssertEqual(summary.reducedParts, 1)
        XCTAssertEqual(summary.vertices, plane.vertices.count + cube.vertices.count)
        XCTAssertEqual(summary.triangles, (plane.indices.count + cube.indices.count) / 3)
        XCTAssertEqual(summary.coarsestTriangles, (coarsest.indices.count + cube.indices.count) / 3)
        XCTAssertLessThan(summary.coarsestTriangles, summary.triangles)
    }

    @MainActor func testMeshErrorRetainsFullDetailAtZeroAndUndoesToTheDefault() throws {
        let editor = try stage()
        editor.setGeometryError(0)
        XCTAssertEqual(editor.game.environment.geometryError, 0)
        editor.setGeometryError(16.1)
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.game.environment.geometryError, 0)
        editor.undo()
        XCTAssertNil(editor.game.environment.geometryError)
        editor.redo()
        XCTAssertEqual(editor.game.environment.geometryError, 0)
        editor.setGeometryError(1)
        XCTAssertNil(editor.game.environment.geometryError)
    }

    @MainActor func testMaterialMipsAreUncappedUntilExplicitlyLimited() throws {
        let editor = try stage()
        XCTAssertNil(editor.game.environment.textureBudgetMiB)
        editor.setTextureBudget(512)
        XCTAssertEqual(editor.game.environment.textureBudgetMiB, 512)
        for invalid in [24.5, 0, 16_385] {
            editor.setTextureBudget(invalid)
            XCTAssertNotNil(editor.message)
            XCTAssertEqual(editor.game.environment.textureBudgetMiB, 512)
            editor.message = nil
        }
        editor.setTextureBudget(nil)
        XCTAssertNil(editor.game.environment.textureBudgetMiB)
        editor.undo()
        XCTAssertEqual(editor.game.environment.textureBudgetMiB, 512)
        editor.undo()
        XCTAssertFalse(editor.dirty)
    }

    @MainActor func testOffscreenInspectorCommitsWorldAndLocalFieldsAtStudioWidth() throws {
        func commit(_ panel: some View, _ label: String, _ value: String) throws {
            let host = NSHostingView(rootView: panel.font(.system(size: 12)).frame(width: 295)
                .fixedSize(horizontal: false, vertical: true))
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            var stack: [NSView] = [host]
            while let view = stack.popLast() {
                stack.append(contentsOf: view.subviews)
                guard let field = view as? NSTextField, field.accessibilityLabel() == label else { continue }
                let rect = field.convert(field.bounds, to: host)
                XCTAssertGreaterThanOrEqual(rect.minX, 0)
                XCTAssertLessThanOrEqual(rect.maxX, 295)
                let delegate = try XCTUnwrap(field.delegate as? Entry.Coordinator)
                field.stringValue = value
                delegate.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
                return
            }
            XCTFail("Missing inspector field \(label)")
        }

        let editor = try stage()
        try commit(WorldPhysicsPanel(editor: editor), "Gravity · m/s²", "3.2")
        XCTAssertEqual(editor.game.physics.gravity, 3.2)
        editor.addLiquid()
        editor.setLocalGravity(true)
        editor.setLocalDensity(true)
        let inspector = Inspector(editor: editor)
        try commit(inspector.liquidPhysics(XCTUnwrap(editor.entity?.liquid)), "Tank gravity · m/s² X", "0.5")
        try commit(inspector.liquidPhysics(XCTUnwrap(editor.entity?.liquid)), "Tank density · kg/m³", "905")
        XCTAssertEqual(editor.entity?.liquid?.gravityOverride, V3(0.5, -3.2, 0))
        XCTAssertEqual(editor.entity?.liquid?.density, 905)
        editor.updateLiquid { $0.jet?.nozzleRadius = 0.05 }
        let metered = try XCTUnwrap(editor.entity?.liquid)
        try commit(inspector.jetSettings(XCTUnwrap(metered.jet), spacing: metered.spacing), "Turbulence · %", "12.5")
        XCTAssertEqual(editor.entity?.liquid?.jet?.turbulence, 0.125)
        XCTAssertEqual(editor.entity?.liquid?.submergedJet.turbulence, 0.125)
        XCTAssertNil(editor.message)
    }
}
#endif
