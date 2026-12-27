#if os(macOS)
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class StudioPhysicsTests: XCTestCase {
    @MainActor private func stage() throws -> Editor {
        let editor = try Editor(url: nil)
        try editor.newScene(.blank)
        return editor
    }

    @MainActor private func courier(in editor: Editor) throws -> Model {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models")
        let model = try Model(data: Data(contentsOf: root.appendingPathComponent("Courier.gltf")), baseURL: root)
        editor.game.register(model: model, as: "courier")
        try editor.game.upsert(Entity(id: "actor", mesh: "courier", position: .zero, animation: "Wave"))
        editor.choose(.entity("actor"))
        return model
    }

    @MainActor func testLiquidTankProducesAJetAndPlayRestoresTheAuthoredState() throws {
        let editor = try stage()
        editor.addLiquid()
        let item = try XCTUnwrap(editor.entity)
        XCTAssertNil(editor.liquidRestriction(item))
        let tank = try XCTUnwrap(item.liquid)
        let jet = try XCTUnwrap(tank.jet)
        XCTAssertTrue(tank.isValid)
        XCTAssertEqual(tank.particleCount, 800)
        let state = try XCTUnwrap(editor.game.liquidState(item.id))
        XCTAssertTrue(state.positions.contains { length($0 - jet.center) < jet.radius })
        let draw = try XCTUnwrap(editor.game.scene(indirect: false).draws.first)
        XCTAssertEqual(draw.material.kind, .liquid)
        XCTAssertFalse(draw.mesh.indices.isEmpty)
        let authored = try editor.game.save()
        let before = try XCTUnwrap(editor.game.liquidReport(item.id))
        editor.mode = .fly
        editor.togglePlay()
        editor.game.step(ticks: 12)
        let after = try XCTUnwrap(editor.game.liquidReport(item.id))
        XCTAssertGreaterThan(after.upper.y, before.upper.y + tank.spacing)
        XCTAssertEqual(after.particles, before.particles)
        editor.togglePlay()
        XCTAssertEqual(try editor.game.save(), authored)
        editor.undo()
        XCTAssertTrue(editor.game.entities.isEmpty)
        editor.redo()
        XCTAssertEqual(editor.entity, item)
    }

    @MainActor func testLiquidBudgetGuardsInspectorEditsAndUndo() throws {
        let editor = try stage()
        editor.addLiquid()
        let original = try XCTUnwrap(editor.entity?.liquid)
        XCTAssertEqual(original.budget, .realTime)
        func widen(_ tank: inout LiquidSettings) {
            tank.jet = nil
            tank.size = V3(4, 2, 3)
            tank.spacing = 0.125
            tank.fillMax = V3(repeating: 1)
        }
        editor.updateLiquid(widen)
        XCTAssertEqual(editor.entity?.liquid, original)
        editor.updateLiquid { $0.budget = .offline }
        editor.updateLiquid(widen)
        let large = try XCTUnwrap(editor.entity?.liquid)
        XCTAssertEqual(large.particleCount, 12_288)
        editor.updateLiquid { $0.budget = .realTime }
        XCTAssertEqual(editor.entity?.liquid, large)
        editor.undo()
        XCTAssertEqual(editor.entity?.liquid?.budget, .offline)
        XCTAssertEqual(editor.entity?.liquid?.particleCount, original.particleCount)
        editor.undo()
        XCTAssertEqual(editor.entity?.liquid, original)
    }

    @MainActor func testLiquidChangesRejectInvalidDomainsAndClearOnMeshChange() throws {
        let editor = try stage()
        editor.addLiquid()
        editor.updateLiquid {
            $0.fillMax.y = 0.5
            $0.viscosity = 0.17
            $0.aeration = 0.85
            $0.substeps = 3
            $0.iterations = 6
            $0.jet = $0.submergedJet
        }
        let edited = try XCTUnwrap(editor.entity?.liquid)
        XCTAssertEqual(edited.particleCount, 1200)
        XCTAssertEqual(edited.viscosity, 0.17)
        XCTAssertEqual(edited.aeration, 0.85)
        XCTAssertEqual(edited.substeps, 3)
        XCTAssertEqual(edited.iterations, 6)
        editor.updateLiquid { $0.spacing = 0.001 }
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.entity?.liquid, edited)
        editor.undo()
        XCTAssertEqual(editor.entity?.liquid, .fountain)
        editor.redo()
        editor.replaceMesh(with: "sphere")
        XCTAssertNil(editor.entity?.liquid)
        XCTAssertEqual(editor.entity?.mesh, "sphere")
        editor.undo()
        XCTAssertEqual(editor.entity?.liquid, edited)
        var cube = Entity(id: "other", position: .zero, yaw: 0.25)
        XCTAssertNil(editor.liquidRestriction(cube))
        cube.solid = true
        XCTAssertNotNil(editor.liquidRestriction(cube))
        cube.solid = nil
        cube.spin = 1
        XCTAssertNotNil(editor.liquidRestriction(cube))
        cube.spin = 0
        cube.scale.x = 2
        XCTAssertNotNil(editor.liquidRestriction(cube))
    }

    @MainActor func testFabricOverridesUndoAsOneGestureAndPresetsKeepSolverSettings() throws {
        let editor = try stage()
        editor.create("cloth")
        editor.setFabric(.silk)
        let initial = try XCTUnwrap(editor.entity?.cloth)
        XCTAssertEqual(initial.fabric, FabricSettings(preset: .silk))
        editor.beginGesture()
        editor.updateFabric { $0.drag = 1.42 }
        editor.updateFabric {
            $0.drag = 1.5
            $0.thickness = 0.001
            $0.absorbency = 1.2
            $0.bendCompliance = 47
            $0.substeps = 3
            $0.selfCollision = true
        }
        editor.finishGesture()
        let overridden = try XCTUnwrap(editor.entity?.cloth?.fabric)
        XCTAssertEqual(overridden.drag, 1.5)
        XCTAssertEqual(overridden.bendCompliance, 47)
        editor.undo()
        XCTAssertEqual(editor.entity?.cloth, initial)
        editor.redo()
        XCTAssertEqual(editor.entity?.cloth?.fabric, overridden)
        editor.setFabric(.canvas)
        XCTAssertEqual(editor.entity?.cloth?.fabric, FabricSettings(preset: .canvas, substeps: 3, selfCollision: true))
        editor.setFabric(nil)
        XCTAssertEqual(editor.entity?.cloth, ClothSettings())
        editor.undo()
        editor.replaceMesh(with: "cube")
        XCTAssertNil(editor.entity?.cloth)
        editor.undo()
        XCTAssertEqual(editor.entity?.cloth?.fabric?.preset, .canvas)
    }

    @MainActor func testGarmentFitsSkinnedDriverAndKeepsLayersAndJointCapsules() throws {
        let editor = try stage()
        let model = try courier(in: editor)
        let driver = try XCTUnwrap(model.skinnedPartIndices.first)
        let trim = try XCTUnwrap(model.skinnedPartIndices.dropFirst().first)
        editor.bindGarment(to: driver)
        let fit = try XCTUnwrap(editor.entity?.garment)
        XCTAssertTrue(fit.valid(for: model))
        XCTAssertEqual(fit.hemY, model.parts[driver].mesh.vertices.map(\.position.y).min())
        editor.updateGarment { $0.parts.append(trim); $0.fabric = .wool }
        let ankle = try XCTUnwrap(model.footJoints?.left)
        editor.addGarmentCapsule(at: ankle)
        let layered = try XCTUnwrap(editor.entity?.garment)
        XCTAssertEqual(layered.capsules.first?.start, model.restJointPosition(ankle))
        XCTAssertEqual(layered.parts, [driver, trim])
        XCTAssertTrue(layered.valid(for: model))
        editor.updateGarment { $0.pinY = $0.hemY }
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.entity?.garment, layered)
        editor.bindGarment(to: trim)
        XCTAssertEqual(editor.entity?.garment?.parts, [trim])
        XCTAssertEqual(editor.entity?.garment?.fabric, .wool)
        XCTAssertEqual(editor.entity?.garment?.capsules, layered.capsules)
        editor.undo()
        XCTAssertEqual(editor.entity?.garment, layered)
        editor.game.step(ticks: 2)
        XCTAssertFalse(editor.game.scene(indirect: false).draws.isEmpty)
    }

    @MainActor func testPlayerFeetAndGarmentDetachAtomicallyWhenReplacingMesh() throws {
        let editor = try stage()
        let model = try courier(in: editor)
        editor.bindGarment(to: try XCTUnwrap(model.skinnedPartIndices.first))
        editor.bindPlayer()
        let avatar = try XCTUnwrap(editor.game.avatar)
        XCTAssertEqual(avatar.leftFoot, "mixamorig:LeftFoot")
        XCTAssertEqual(avatar.rightFoot, "mixamorig:RightFoot")
        XCTAssertNil(avatar.groundFeet)
        editor.updatePlayer { $0.groundFeet = true }
        let planted = try XCTUnwrap(editor.game.avatar)
        XCTAssertEqual(planted.groundFeet, true)
        editor.updatePlayer { $0.leftFoot = nil }
        XCTAssertNil(editor.game.avatar?.groundFeet)
        editor.undo()
        XCTAssertEqual(editor.game.avatar, planted)
        let actor = try XCTUnwrap(editor.entity)
        editor.replaceMesh(with: "missing")
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.game.avatar, planted)
        XCTAssertEqual(editor.entity, actor)
        editor.replaceMesh(with: "cube")
        XCTAssertNil(editor.entity?.garment)
        XCTAssertNil(editor.entity?.animation)
        XCTAssertNil(editor.game.avatar)
        editor.undo()
        XCTAssertEqual(editor.entity, actor)
        XCTAssertEqual(editor.game.avatar, planted)
    }

    @MainActor func testMappedSkinOilFollowsTheSceneClockAndCanBeCleared() throws {
        let editor = try stage()
        let skin = SkinSettings(initialOil: 0.2, oil: 0.8, halfTime: 1, oilMap: true)
        editor.environment { $0.skin = skin }
        var sample = editor.game.scene(indirect: false).skinUniform
        XCTAssertEqual(sample.x, 0)
        XCTAssertEqual(sample.y, 0.2, accuracy: 0.0001)
        editor.game.step(ticks: 60)
        sample = editor.game.scene(indirect: false).skinUniform
        XCTAssertEqual(sample.y, 0.5, accuracy: 0.0001)
        editor.environment { $0.skin = nil }
        XCTAssertEqual(editor.game.scene(indirect: false).skinUniform, .zero)
        editor.undo()
        XCTAssertEqual(editor.game.environment.skin, skin)
        editor.redo()
        XCTAssertNil(editor.game.environment.skin)
    }

    @MainActor func testShelterAndMeteredNozzleAreOptInAndUndoable() throws {
        let editor = try stage()
        editor.addLiquid()
        let tank = try XCTUnwrap(editor.entity)
        let settings = try XCTUnwrap(tank.liquid)
        XCTAssertNil(settings.jet?.nozzleRadius)
        editor.updateLiquid { $0.jet?.nozzleRadius = settings.spacing * 0.5 }
        let metered = try XCTUnwrap(editor.entity?.liquid)
        XCTAssertEqual(metered.jet?.nozzleRadius, 0.06)
        XCTAssertEqual(metered.submergedJet.nozzleRadius, metered.jet?.nozzleRadius)
        editor.updateLiquid { $0.jet?.nozzleRadius = 0.09 }
        XCTAssertTrue(editor.message?.contains("outlet radius") == true)
        XCTAssertEqual(editor.entity?.liquid, metered)
        editor.undo()
        XCTAssertEqual(editor.entity?.liquid, settings)
        editor.redo()
        XCTAssertEqual(editor.entity?.liquid, metered)

        var room = Entity(id: "cabin", position: .zero, scale: V3(repeating: 3))
        room.reverb = ReverbZone()
        try editor.game.upsert(room)
        editor.choose(.entity(room.id))
        let wet = Weather(wind: V3(3, 0, 0), rain: 0.7, wetness: 0.8)
        editor.environment { $0.weather = wet }
        XCTAssertEqual(editor.game.weather(at: .zero), wet)
        editor.modify { $0.reverb?.shelter = true }
        XCTAssertEqual(editor.game.weather(at: .zero), Weather())
        XCTAssertEqual(editor.game.weather(at: D3(1.6, 0, 0)), wet)
        editor.undo()
        XCTAssertEqual(editor.game.weather(at: .zero), wet)
        editor.redo()
        XCTAssertTrue(editor.game.isWeatherSheltered(at: .zero))
    }

    @MainActor func testBoundAvatarRenameMigratesChildrenShotReferencesAndSelectionTogether() throws {
        let editor = try stage()
        _ = try courier(in: editor)
        editor.bindPlayer()
        editor.updatePlayer { $0.groundFeet = true }
        var marker = Entity(id: "bracelet", position: .zero, parent: "actor")
        marker.joint = "mixamorig:RightHand"
        try editor.game.upsert(marker)
        editor.newSequence("Grab")
        editor.captureActor()
        XCTAssertTrue(editor.bindReach(on: "actor", index: nil, root: "mixamorig:RightArm",
                                       joint: "mixamorig:RightForeArm", end: "mixamorig:RightHand"))
        editor.updateReach(0, on: "actor") { $0.anchor = "actor" }
        let before = try editor.game.save()
        var expected = try XCTUnwrap(editor.game.avatar)
        expected.entity = "courier"
        editor.rename("actor", to: "courier")
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.selection, .entity("courier"))
        XCTAssertEqual(editor.game.avatar, expected)
        XCTAssertEqual(editor.game.entities["bracelet"]?.parent, "courier")
        XCTAssertNil(editor.game.entities["actor"])
        XCTAssertNil(editor.sequence?.reaches?["actor"])
        XCTAssertEqual(editor.sequence?.reaches?["courier"]?.first?.anchor, "courier")
        XCTAssertEqual(editor.sequence?.actors?["courier"]?.count, 1)
        let after = try editor.game.save()
        editor.undo()
        XCTAssertEqual(try editor.game.save(), before)
        XCTAssertEqual(editor.selection, .entity("actor"))
        editor.redo()
        XCTAssertEqual(try editor.game.save(), after)
        XCTAssertEqual(editor.selection, .entity("courier"))
        editor.rename("courier", to: "bracelet")
        XCTAssertEqual(try editor.game.save(), after)
        XCTAssertEqual(editor.selection, .entity("courier"))
    }

    @MainActor func testDirectorReachKeysRetainTheFirstKeyAndPreviewTheSelectedGrip() throws {
        let editor = try stage()
        _ = try courier(in: editor)
        editor.modify { $0.animation = nil }
        let grip = D3(-0.42, 1.24, 0.22)
        try editor.game.upsert(Entity(id: "handle", position: grip))
        editor.toggleDirector()
        editor.newSequence("Lift")
        editor.sequenceTick = 30
        let wrist = "mixamorig:RightHand"
        XCTAssertTrue(editor.bindReach(on: "actor", index: nil, root: "mixamorig:RightArm",
                                       joint: "mixamorig:RightForeArm", end: wrist))
        let track = try XCTUnwrap(editor.sequence?.reaches?["actor"]?.first)
        XCTAssertEqual(track.keys, [ReachKey(tick: 0, weight: 0), ReachKey(tick: 30, weight: 1)])
        XCTAssertEqual(track.target, editor.game.jointPosition(wrist, on: "actor"))
        editor.sequenceTick = 15
        editor.keyReach(0, on: "actor", weight: 0.4)
        XCTAssertEqual(editor.sequence?.reaches?["actor"]?.first?.keys.map(\.tick), [0, 15, 30])
        editor.keyReach(0, on: "actor", weight: nil)
        editor.sequenceTick = 0
        editor.keyReach(0, on: "actor", weight: nil)
        XCTAssertEqual(editor.sequence?.reaches?["actor"]?.first, track)
        XCTAssertFalse(editor.bindReach(on: "actor", index: 0, root: "mixamorig:LeftArm",
                                        joint: "mixamorig:RightForeArm", end: wrist))
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(editor.sequence?.reaches?["actor"]?.first, track)
        editor.message = nil
        editor.updateReach(0, on: "actor") {
            $0.anchor = "handle"
            $0.target = nil
            $0.pole = D3(-0.3, -0.25, -0.25)
            $0.keys[0].interpolation = .linear
        }
        editor.mode = .fly
        editor.previewSequence(at: 30, paused: true)
        let hand = try XCTUnwrap(editor.game.jointPosition(wrist, on: "actor"))
        XCTAssertLessThan(length(V3(hand - grip)), 0.0001)
        editor.togglePlay()
        editor.removeReach(0, on: "actor")
        XCTAssertNil(editor.sequence?.reaches)
        editor.undo()
        XCTAssertEqual(editor.sequence?.reaches?["actor"]?.first?.anchor, "handle")
    }

    @MainActor func testInspectorPanelsFitStudioWidthAndCommitNativeFieldsOffscreen() throws {
        func check(_ panel: some View, edit: (label: String, value: String)? = nil,
                   file: StaticString = #filePath, line: UInt = #line) throws {
            let view = NSHostingView(rootView: panel.font(.system(size: 12)).frame(width: 295).fixedSize(horizontal: false, vertical: true))
            let size = view.fittingSize
            XCTAssertGreaterThan(size.height, 60, file: file, line: line)
            view.frame.size = size
            view.layoutSubtreeIfNeeded()
            var fields: [NSTextField] = []
            func checkFields(_ parent: NSView) {
                for child in parent.subviews {
                    if let field = child as? NSTextField, field.isEditable {
                        fields.append(field)
                        let bounds = field.convert(field.bounds, to: view)
                        XCTAssertGreaterThanOrEqual(bounds.minX, 0, file: file, line: line)
                        XCTAssertLessThanOrEqual(bounds.maxX, size.width, file: file, line: line)
                        XCTAssertGreaterThan(bounds.width, 20, file: file, line: line)
                    }
                    checkFields(child)
                }
            }
            checkFields(view)
            if let edit {
                let field = try XCTUnwrap(fields.first { $0.accessibilityLabel() == edit.label },
                                          "Missing \(edit.label)", file: file, line: line)
                let delegate = try XCTUnwrap(field.delegate as? Entry.Coordinator, file: file, line: line)
                field.stringValue = edit.value
                delegate.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
            }
        }
        let editor = try stage()
        let inspector = Inspector(editor: editor)
        editor.addLiquid()
        try check(inspector.liquidPanel(XCTUnwrap(editor.entity)), edit: ("Fill height · %", "50"))
        XCTAssertEqual(editor.entity?.liquid?.fillMax.y, 0.5)
        editor.updateLiquid { $0.jet?.nozzleRadius = 0.05 }
        let tank = try XCTUnwrap(editor.entity?.liquid)
        try check(inspector.jetSettings(XCTUnwrap(tank.jet), spacing: tank.spacing), edit: ("Outlet radius · m", "0.04"))
        XCTAssertEqual(editor.entity?.liquid?.jet?.nozzleRadius, 0.04)
        editor.modify { $0.reverb = ReverbZone(shelter: true) }
        try check(inspector.roomPanel(XCTUnwrap(editor.entity)), edit: ("Decay · s", "2"))
        XCTAssertEqual(editor.entity?.reverb?.shelter, true)
        editor.create("cloth")
        editor.setFabric(.cotton)
        try check(inspector.clothPanel(XCTUnwrap(editor.entity), segments: 14))
        let model = try courier(in: editor)
        editor.bindGarment(to: try XCTUnwrap(model.skinnedPartIndices.first))
        editor.bindPlayer()
        let actor = try XCTUnwrap(editor.entity)
        try check(inspector.garmentPanel(actor, model: model))
        try check(PlayerModelPanel(editor: editor, actor: actor, model: model), edit: ("Walk stride · m", "1.7"))
        XCTAssertEqual(editor.game.avatar?.walkStride, 1.7)
        editor.newSequence("Reach")
        XCTAssertTrue(editor.bindReach(on: actor.id, index: nil, root: "mixamorig:RightArm",
                                       joint: "mixamorig:RightForeArm", end: "mixamorig:RightHand"))
        try check(ReachTrackPanel(editor: editor, actor: actor.id, joints: model.jointNames), edit: ("Weight · %", "65"))
        XCTAssertEqual(editor.sequence?.reaches?[actor.id]?.first?.keys.first?.weight, 0.65)
        editor.environment { $0.skin = SkinSettings(oilMap: true) }
        try check(VStack { WeatherPanel(editor: editor) }, edit: ("Half-time · s", "120"))
        XCTAssertEqual(editor.game.environment.skin?.halfTime, 120)
    }
}
#endif
