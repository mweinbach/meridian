#if os(macOS)
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import Meridian
@testable import MeridianStudio

final class MotionPathOverlayTests: XCTestCase {
    private static let courierURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Examples/Models/Courier.gltf")

    private func loadCourier(into game: Game) throws {
        try game.register(SceneAsset(kind: "model", path: "Courier.gltf"),
                          as: "courier", assetRoot: Self.courierURL.deletingLastPathComponent())
        try game.upsert(Entity(id: "hero", mesh: "courier", position: .zero))
    }

    func testSettingsOnionOffsetsCapAndOrder() {
        var settings = MotionPathSettings()
        settings.onionBefore = 2
        settings.onionAfter = 3
        settings.onionStep = 5
        XCTAssertEqual(settings.onionOffsets, [-10, -5, 5, 10, 15])

        settings.onionBefore = 12
        settings.onionAfter = 12
        settings.onionStep = 1
        XCTAssertEqual(settings.onionOffsets.count, OnionSkinFrame.maximumOffsets)
        XCTAssertEqual(settings.onionOffsets, settings.onionOffsets.sorted())
    }

    @MainActor func testOverlayCacheAndStudioControlsUndo() throws {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        try loadCourier(into: editor.game)
        try editor.game.upsert(Entity(id: "slider", mesh: "cube", position: D3(0.5, 0, 0)))

        // Save, undo, and redo a joint driver via Editor.edit.
        let drv = PropertyDriver(
            name: "armLift",
            target: .joint(entity: "hero", joint: "mixamorig:RightArm", channel: .rotX),
            variables: [.property("x", target: .entity("slider"), path: "position", channel: 0)],
            expression: "x"
        )
        editor.saveDriver(drv)
        XCTAssertEqual(editor.driverEvaluations()["armLift"]?.value ?? 0, 0.5, accuracy: 1e-6)
        editor.undo()
        XCTAssertTrue(editor.sortedDrivers.isEmpty)
        editor.redo()
        XCTAssertEqual(editor.sortedDrivers.count, 1)

        // Add all six new constraints via PoseStackEditing + undo.
        editor.choose(.entity("hero"))
        editor.enterPoseMode()
        editor.selectBones(["mixamorig:RightArm", "mixamorig:RightForeArm", "mixamorig:RightHand"],
                           mode: .replace, active: "mixamorig:RightHand")
        let six: [PoseConstraintKind] = [.copyLocation, .copyRotation, .limitDistance, .dampedTrack, .stretchTo, .splineIK]
        editor.message = nil
        for kind in six { editor.addPoseConstraint(kind) }
        XCTAssertNil(editor.message)
        XCTAssertEqual(editor.editedStack.constraints?.map(\.kind), six)
        editor.undo()
        XCTAssertEqual(editor.editedStack.constraints?.count, 5)
        editor.redo()
        XCTAssertEqual(editor.editedStack.constraints?.count, 6)

        // Cache populates and invalidates on tick change and scene revision change.
        var shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 1.2, 3.5))])
        let rot = [0, 1, 2].map { c in
            Curve(keys: [
                CurveKey(tick: 0, value: 0, interpolation: .linear),
                CurveKey(tick: 30, value: c == 1 ? 0.9 : 0.3, interpolation: .linear),
                CurveKey(tick: 60, value: 0, interpolation: .linear),
            ])
        }
        shot.poses = ["hero": PoseStack(joints: [JointTrack(joint: "mixamorig:RightArm", rotation: rot)])]
        try editor.game.setCutscene(shot, named: "wave")
        editor.showingTimeline = true
        editor.chooseSequenceTimeline("wave")
        editor.setPoseTarget(.sequence)
        editor.sequenceTick = 30
        editor.motionPath.showMotionPath = true
        editor.motionPath.showOnionSkin = true

        let cam = Camera(position: D3(0, 1.2, 3.2), yaw: 0, pitch: 0)
        let rays = ViewRays(camera: cam, size: V2(640, 480))
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 480,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let ctx = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        editor.drawMotionPathAndOnionSkin(view: rays)
        let key1 = try XCTUnwrap(editor.motionPathCache?.key)
        XCTAssertEqual(key1.tick, 30)
        editor.sequenceTick = 36
        editor.drawMotionPathAndOnionSkin(view: rays)
        let key2 = try XCTUnwrap(editor.motionPathCache?.key)
        XCTAssertNotEqual(key1, key2)
        XCTAssertEqual(key2.tick, 36)
        NSGraphicsContext.restoreGraphicsState()

        // Snapshot PNG contains non-background pixels for cyan, amber, and green overlays.
        let path = try XCTUnwrap(editor.motionPathCache?.path)
        let onion = try XCTUnwrap(editor.motionPathCache?.onionFrames)
        XCTAssertFalse(path.samples.isEmpty)
        XCTAssertFalse(onion.isEmpty)
        let png = try XCTUnwrap(MotionPathOverlay.renderSnapshot(
            size: CGSize(width: 640, height: 480),
            path: path, onionFrames: onion, currentTick: 36, camera: cam
        ))
        XCTAssertGreaterThan(png.count, 500)
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: png))
        var litPixels = 0
        for y in stride(from: 0, to: 480, by: 2) {
            for x in stride(from: 0, to: 640, by: 2) {
                if let c = decoded.colorAt(x: x, y: y), c.redComponent > 0.25 || c.greenComponent > 0.35 || c.blueComponent > 0.45 {
                    litPixels += 1
                }
            }
        }
        XCTAssertGreaterThan(litPixels, 50, "Expected visible overlay strokes in snapshot PNG")
    }

    @MainActor func testRenderVisualVerificationPNGs() throws {
        guard let dir = ProcessInfo.processInfo.environment["MERIDIAN_LANE3_VISUAL_DIR"], !dir.isEmpty else {
            throw XCTSkip("Set MERIDIAN_LANE3_VISUAL_DIR to render visual verification PNGs")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let width = 800, height = 600
        let settings = try RenderSettings(width: width, height: height)
        let renderer = SoftwareRenderer()
        let cam = Camera(position: D3(0, 1.15, 2.8), yaw: 0, pitch: 0.02)

        func makeGame() throws -> Game {
            let game = Game(terrain: false)
            game.usesRecordedAudio = false
            try loadCourier(into: game)
            var floor = Entity(id: "floor", mesh: "cube", position: D3(0, -0.05, 0), scale: V3(8, 0.1, 8))
            floor.color = V3(0.22, 0.24, 0.28)
            try game.upsert(floor)
            var stretchTarget = Entity(id: "stretchTarget", mesh: "sphere", position: D3(0.95, 1.95, 0.35), scale: V3(repeating: 0.10))
            stretchTarget.color = V3(1.0, 0.35, 0.25)
            stretchTarget.emission = V3(0.9, 0.25, 0.15)
            stretchTarget.emissionStrength = 1.5
            try game.upsert(stretchTarget)
            var headTarget = Entity(id: "headTarget", mesh: "sphere", position: D3(-0.75, 1.9, 0.6), scale: V3(repeating: 0.09))
            headTarget.color = V3(0.3, 0.85, 1.0)
            headTarget.emission = V3(0.2, 0.7, 1.0)
            headTarget.emissionStrength = 1.5
            try game.upsert(headTarget)
            var curveRecipe = ShapeRecipe(kind: "curve")
            curveRecipe.curve = CurveShape(
                splines: [Spline(.bezier, points: [
                    SplinePoint(V3(-0.22, 1.38, 0.0)),
                    SplinePoint(V3(-0.55, 1.68, 0.22)),
                    SplinePoint(V3(-0.88, 1.35, 0.48)),
                ])],
                bevel: CurveBevel(radius: 0.018)
            )
            try game.modelShape(curveRecipe, as: "armArc")
            var arcEnt = Entity(id: "armArcVis", mesh: "armArc", position: .zero)
            arcEnt.color = V3(1.0, 0.78, 0.2)
            arcEnt.emission = V3(0.9, 0.65, 0.1)
            arcEnt.emissionStrength = 1.2
            try game.upsert(arcEnt)
            return game
        }

        let beforeGame = try makeGame()
        let beforeData = try renderer.render(beforeGame.scene(from: cam, aspect: Float(width) / Float(height)), settings: settings).png(settings: settings)
        let beforeURL = folder.appendingPathComponent("01_rig_before.png")
        try beforeData.write(to: beforeURL)

        let afterGame = try makeGame()
        try afterGame.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .splineIK, joint: "mixamorig:RightHand", curve: "armArc",
                           chainLength: 3, evenDivisions: true, yScaleMode: .fitCurve),
            PoseConstraint(kind: .stretchTo, joint: "mixamorig:LeftArm", target: PoseTarget(entity: "stretchTarget"),
                           volumeMode: .xz, volumeVariation: 0.8),
            PoseConstraint(kind: .dampedTrack, joint: "mixamorig:Head", target: PoseTarget(entity: "headTarget"),
                           trackAxis: "+Z"),
        ]), on: "hero")
        let afterData = try renderer.render(afterGame.scene(from: cam, aspect: Float(width) / Float(height)), settings: settings).png(settings: settings)
        let afterURL = folder.appendingPathComponent("02_rig_after_constraints.png")
        try afterData.write(to: afterURL)

        // Overlay snapshot: sweeping animated right-arm arc + onion-skin ghost frames.
        let animGame = try makeGame()
        var shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: cam.position)])
        let shoulderRot = [0, 1, 2].map { c in
            Curve(keys: [
                CurveKey(tick: 0, value: c == 2 ? -0.9 : 0.0, interpolation: .linear),
                CurveKey(tick: 20, value: c == 0 ? 0.5 : (c == 1 ? 0.8 : -0.2), interpolation: .linear),
                CurveKey(tick: 40, value: c == 0 ? -0.4 : (c == 1 ? 1.2 : 0.6), interpolation: .linear),
                CurveKey(tick: 60, value: c == 2 ? 0.9 : 0.2, interpolation: .linear),
            ])
        }
        let leftRot = [0, 1, 2].map { c in
            Curve(keys: [
                CurveKey(tick: 0, value: 0, interpolation: .linear),
                CurveKey(tick: 30, value: c == 2 ? 0.7 : 0.4, interpolation: .linear),
                CurveKey(tick: 60, value: 0, interpolation: .linear),
            ])
        }
        let handRot = [0, 1, 2].map { c in
            Curve(keys: [
                CurveKey(tick: 0, value: 0, interpolation: .linear),
                CurveKey(tick: 20, value: c == 0 ? 0.15 : 0, interpolation: .linear),
                CurveKey(tick: 40, value: c == 0 ? -0.15 : 0, interpolation: .linear),
                CurveKey(tick: 60, value: 0, interpolation: .linear),
            ])
        }
        shot.poses = [
            "hero": PoseStack(joints: [
                JointTrack(joint: "mixamorig:RightArm", rotation: shoulderRot),
                JointTrack(joint: "mixamorig:RightHand", rotation: handRot),
                JointTrack(joint: "mixamorig:LeftArm", rotation: leftRot),
            ])
        ]
        try animGame.setCutscene(shot, named: "sweep")
        let path = try animGame.sampleMotionPath(entity: "hero", joint: "mixamorig:RightHand",
                                                 startTick: 0, endTick: 60, step: 2, sequence: "sweep")
        let onion = try animGame.sampleOnionSkin(entity: "hero", offsets: [-16, -8, 8, 16], tick: 30, sequence: "sweep")
        let overlayData = try XCTUnwrap(MotionPathOverlay.renderSnapshot(
            size: CGSize(width: 900, height: 700),
            path: path, onionFrames: onion, currentTick: 30,
            camera: Camera(position: D3(0, 1.0, 2.2), yaw: 0, pitch: 0.02)
        ))
        let overlayURL = folder.appendingPathComponent("03_motion_path_onion_overlay.png")
        try overlayData.write(to: overlayURL)

        print("VISUAL_PNGS: \(beforeURL.path) | \(afterURL.path) | \(overlayURL.path)")
    }
}
#endif
