import Foundation
import XCTest
@testable import Meridian

final class PoseConstraintExtendedTests: XCTestCase {
    private let shoulder = "mixamorig:RightArm"
    private let elbow = "mixamorig:RightForeArm"
    private let hand = "mixamorig:RightHand"
    private let head = "mixamorig:Head"
    private let camera = CameraKey(tick: 0, position: D3(0, 1.5, 4))

    private func angleError(_ a: Quaternion, _ b: Quaternion) -> Double {
        let qa = a.normalized ?? .identity
        let qb = b.normalized ?? .identity
        let dot = abs(qa.x * qb.x + qa.y * qb.y + qa.z * qb.z + qa.w * qb.w)
        return 2 * acos(min(1.0, dot))
    }

    private func curveShape(_ spline: Spline, radius: Float = 0.02) -> ShapeRecipe {
        var recipe = ShapeRecipe(kind: "curve")
        recipe.curve = CurveShape(splines: [spline], bevel: CurveBevel(radius: radius))
        return recipe
    }

    func testChildOfSpaceSwitchPickupAndPutdownZeroPop() throws {
        let game = try PoseClipTests.game()
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.position = D3(0.2, 0, -0.3)
        hero.yaw = 0.4
        try game.upsert(hero)

        try game.upsert(Entity(id: "table", position: D3(1.5, 0.75, 0.6), yaw: -0.25))
        var cup = Entity(id: "cup", position: D3(0.85, 0.92, 0.45), scale: V3(0.12, 0.18, 0.12), yaw: 0.65)
        cup.pitch = 0.15
        cup.roll = -0.2
        try game.upsert(cup)

        // Animate the arm continuously from tick 0 to tick 120.
        var shot = Cutscene(duration: 120, cameras: [camera])
        shot.poses = [
            "hero": PoseStack(joints: [
                JointTrack(joint: shoulder, rotation: PoseClipTests.linear([
                    (0, [0, 0, 0]), (30, [0.3, 0.6, 0.1]), (60, [-0.5, 0.9, -0.2]), (120, [0.8, 0.1, 0.4])
                ])),
                JointTrack(joint: elbow, rotation: PoseClipTests.linear([
                    (0, [0, 0.1, 0]), (30, [0.2, 0.8, 0]), (60, [-0.1, 1.1, 0.15]), (120, [0, 0.2, -0.1])
                ])),
            ]),
            "cup": PoseStack(constraints: [
                PoseConstraint(kind: .childOf, target: PoseTarget(entity: "hero", joint: hand),
                               influence: Curve(constant: 0)),
                PoseConstraint(kind: .childOf, target: PoseTarget(entity: "table"),
                               influence: Curve(constant: 0)),
            ]),
        ]
        try game.setCutscene(shot, named: "pickup")
        try game.playCutscene("pickup")

        // Before pickup, cup sits at its authored pose.
        try game.seekCutscene(to: 30)
        let beforePickup = try XCTUnwrap(game.presentedEntity("cup"))

        // Switch to hand at tick 30.
        let pickupResult = try game.switchSpace(on: "cup", sequence: "pickup", to: 0, tick: 30)
        let pickupPosErr = (pickupResult.worldAfter.translation - pickupResult.worldBefore.translation).norm
        let pickupRotErr = angleError(pickupResult.worldAfter.quaternion, pickupResult.worldBefore.quaternion)
        XCTAssertLessThan(pickupPosErr, 1e-5)
        XCTAssertLessThan(pickupRotErr, 1e-5)

        try game.playCutscene("pickup", at: 30)
        let atPickup = try XCTUnwrap(game.presentedEntity("cup"))
        XCTAssertLessThan((atPickup.position - beforePickup.position).norm, 1e-5)
        XCTAssertLessThan(angleError(atPickup.rotation, beforePickup.rotation), 1e-5)

        // Between tick 30 and 60, cup rides with the hand.
        try game.seekCutscene(to: 45)
        let midCup = try XCTUnwrap(game.presentedEntity("cup"))
        XCTAssertGreaterThan((midCup.position - beforePickup.position).norm, 0.05)
        try game.seekCutscene(to: 60)
        let beforePutdown = try XCTUnwrap(game.presentedEntity("cup"))
        XCTAssertGreaterThan((beforePutdown.position - midCup.position).norm, 0.05)

        // Switch to table at tick 60.
        let putdownResult = try game.switchSpace(on: "cup", sequence: "pickup", to: 1, tick: 60)
        let putdownPosErr = (putdownResult.worldAfter.translation - putdownResult.worldBefore.translation).norm
        let putdownRotErr = angleError(putdownResult.worldAfter.quaternion, putdownResult.worldBefore.quaternion)
        XCTAssertLessThan(putdownPosErr, 1e-5)
        XCTAssertLessThan(putdownRotErr, 1e-5)
        print(String(format: "SPACE_SWITCH_ERRORS: pickup=(%.3e m, %.3e rad) putdown=(%.3e m, %.3e rad)",
                     pickupPosErr, pickupRotErr, putdownPosErr, putdownRotErr))

        // At tick 60 and after (while hand moves away), cup stays put on the table.
        try game.playCutscene("pickup", at: 60)
        let atPutdown = try XCTUnwrap(game.presentedEntity("cup"))
        XCTAssertLessThan((atPutdown.position - beforePutdown.position).norm, 1e-5)
        XCTAssertLessThan(angleError(atPutdown.rotation, beforePutdown.rotation), 1e-5)

        let handAt60 = try XCTUnwrap(game.jointPosition(hand, on: "hero"))
        try game.seekCutscene(to: 100)
        let handAt100 = try XCTUnwrap(game.jointPosition(hand, on: "hero"))
        XCTAssertGreaterThan((handAt100 - handAt60).norm, 0.1)
        let afterPutdown = try XCTUnwrap(game.presentedEntity("cup"))
        XCTAssertLessThan((afterPutdown.position - beforePutdown.position).norm, 1e-5)
        XCTAssertLessThan(angleError(afterPutdown.rotation, beforePutdown.rotation), 1e-5)

        // Tick 29 is still before pickup.
        try game.seekCutscene(to: 29)
        let before29 = try XCTUnwrap(game.presentedEntity("cup"))
        XCTAssertLessThan((before29.position - cup.position).norm, 1e-6)
    }

    func testChildOfInversePureAndSetConstraintInverse() throws {
        let parent = ConstraintTransform(
            translation: D3(3, -1, 2),
            quaternion: Quaternion(pitch: 0.4, yaw: -0.7, roll: 0.2),
            scale: D3(2, 0.5, 1.5)
        )
        let child = ConstraintTransform(
            translation: D3(1, 2.5, -0.5),
            quaternion: Quaternion(pitch: -0.3, yaw: 1.1, roll: -0.5),
            scale: D3(0.5, 1.25, 3)
        )
        let inv = PoseConstraint.childOfInverse(childWorld: child, parentWorld: parent)
        let reconstructed = parent.applied(to: inv)
        XCTAssertLessThan((reconstructed.translation - child.translation).norm, 1e-12)
        XCTAssertLessThan(angleError(reconstructed.quaternion, child.quaternion), 1e-12)
        XCTAssertLessThan((reconstructed.factors - child.factors).norm, 1e-12)

        // Joint-level childOf with setConstraintInverse on world clock.
        let game = try PoseClipTests.game()
        try game.upsert(Entity(id: "anchor", position: D3(1, 2, 0), yaw: 0.5))
        var hero = try XCTUnwrap(game.entities["hero"])
        let handBefore = try XCTUnwrap(game.joints(of: "hero").first { $0.name == hand })
        hero.poseStack = PoseStack(constraints: [
            PoseConstraint(kind: .childOf, joint: hand, target: PoseTarget(entity: "anchor"))
        ])
        try game.upsert(hero)
        _ = try game.setConstraintInverse(on: "hero", index: 0)
        let handAfter = try XCTUnwrap(game.joints(of: "hero").first { $0.name == hand })
        for k in 0..<3 {
            XCTAssertEqual(handAfter.world.translation[k], handBefore.world.translation[k], accuracy: 1e-4)
        }
    }

    func testCopyScaleLimitLocationAndLimitScale() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "ref", position: .zero, scale: V3(2, 4, 6)))
        var follower = Entity(id: "f", position: D3(5, -3, 2), scale: V3(1, 1, 1))
        follower.poseStack = PoseStack(constraints: [
            PoseConstraint(kind: .copyScale, target: PoseTarget(entity: "ref"), influence: Curve(constant: 0.5),
                           axes: [true, false, true]),
            PoseConstraint(kind: .limitLocation, influence: Curve(constant: 1), min: [-2, -1, 0], max: [2, 1, 1]),
            PoseConstraint(kind: .limitScale, influence: Curve(constant: 1), min: [0.5, 0.5, 0.5], max: [3, 3, 2]),
        ])
        try game.upsert(follower)
        let presented = try XCTUnwrap(game.presentedEntity("f"))
        // copyScale half-way: [1.5, 1.0, 3.5] -> limitScale max [3, 3, 2] -> [1.5, 1.0, 2.0].
        XCTAssertEqual(presented.scale.x, 1.5, accuracy: 1e-5)
        XCTAssertEqual(presented.scale.y, 1.0, accuracy: 1e-5)
        XCTAssertEqual(presented.scale.z, 2.0, accuracy: 1e-5)
        XCTAssertEqual(presented.position.x, 2, accuracy: 1e-6)
        XCTAssertEqual(presented.position.y, -1, accuracy: 1e-6)
        XCTAssertEqual(presented.position.z, 1, accuracy: 1e-6)

        // Validation rejects invalid copyScale axes, non-positive limitScale, and reversed bounds.
        var bad = Entity(id: "bad", position: .zero)
        bad.poseStack = PoseStack(constraints: [PoseConstraint(kind: .copyScale, target: PoseTarget(entity: "ref"), axes: [false, false, false])])
        XCTAssertThrowsError(try game.upsert(bad))
        bad.poseStack = PoseStack(constraints: [PoseConstraint(kind: .limitScale, min: [0, 1, 1])])
        XCTAssertThrowsError(try game.upsert(bad))
        bad.poseStack = PoseStack(constraints: [PoseConstraint(kind: .limitLocation, min: [2, 0, 0], max: [1, 0, 0])])
        XCTAssertThrowsError(try game.upsert(bad))

        // Joint-level limitLocation and limitScale on a rig.
        let rigGame = try PoseClipTests.game()
        var hero = try XCTUnwrap(rigGame.entities["hero"])
        hero.poseStack = PoseStack(
            joints: [JointTrack(joint: head,
                                translation: PoseClipTests.linear([(0, [0.5, -0.5, 0.2])]),
                                scale: PoseClipTests.linear([(0, [3, 0.2, 1])]))],
            constraints: [
                PoseConstraint(kind: .limitLocation, joint: head, min: [-0.1, -0.1, -0.1], max: [0.1, 0.1, 0.1]),
                PoseConstraint(kind: .limitScale, joint: head, min: [0.5, 0.5, 0.5], max: [1.5, 1.5, 1.5]),
            ]
        )
        try rigGame.upsert(hero)
        let info = try XCTUnwrap(rigGame.joints(of: "hero").first { $0.name == head })
        XCTAssertEqual(info.offset.translation[0], 0.1, accuracy: 1e-5)
        XCTAssertEqual(info.offset.translation[1], -0.1, accuracy: 1e-5)
        XCTAssertEqual(info.offset.scale[0], 1.5, accuracy: 1e-5)
        XCTAssertEqual(info.offset.scale[1], 0.5, accuracy: 1e-5)
    }

    func testFloorAllSixAxesOffsetInfluenceAndCardinalDecode() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "plane", position: D3(1, 2, 3)))
        let cases: [(String, V3, D3, Double, D3)] = [
            ("+Y", V3(0, 1, 0), D3(1, 0, 3), 0.5, D3(1, 2.5, 3)),
            ("-Y", V3(0, -1, 0), D3(1, 5, 3), 0.5, D3(1, 1.5, 3)),
            ("+X", V3(1, 0, 0), D3(-2, 2, 3), 0.25, D3(1.25, 2, 3)),
            ("-X", V3(-1, 0, 0), D3(4, 2, 3), 0.25, D3(0.75, 2, 3)),
            ("+Z", V3(0, 0, 1), D3(1, 2, -1), 0.5, D3(1, 2, 3.5)),
            ("-Z", V3(0, 0, -1), D3(1, 2, 9), 0.5, D3(1, 2, 2.5)),
        ]
        for (label, axis, start, off, expected) in cases {
            var ball = Entity(id: "b_\(label)", position: start)
            ball.poseStack = PoseStack(constraints: [
                PoseConstraint(kind: .floor, target: PoseTarget(entity: "plane"), axis: axis, floorOffset: off)
            ])
            try game.upsert(ball)
            let p = try XCTUnwrap(game.presentedEntity("b_\(label)")).position
            XCTAssertLessThan((p - expected).norm, 1e-6, "Failed axis \(label): got \(p), expected \(expected)")
        }

        // World plane (target == nil) with 0.5 influence.
        var half = Entity(id: "half", position: D3(0, -4, 0))
        half.poseStack = PoseStack(constraints: [
            PoseConstraint(kind: .floor, axis: V3(0, 1, 0), influence: Curve(constant: 0.5), floorOffset: 0)
        ])
        try game.upsert(half)
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("half")).position.y, -2, accuracy: 1e-6)

        // Cardinal string JSON shorthand decodes to unit vector.
        let decoded = try JSONDecoder().decode(PoseConstraint.self, from: Data(#"{"kind":"floor","axis":"-Z","floorOffset":0.2}"#.utf8))
        XCTAssertEqual(decoded.axis, V3(0, 0, -1))
        XCTAssertEqual(decoded.floorOffset, 0.2)

        // Joint-level floor prevents a joint from dipping below y = 2.0.
        let rigGame = try PoseClipTests.game()
        var hero = try XCTUnwrap(rigGame.entities["hero"])
        hero.poseStack = PoseStack(constraints: [
            PoseConstraint(kind: .floor, joint: head, axis: V3(0, 1, 0), floorOffset: 2.0)
        ])
        try rigGame.upsert(hero)
        let headInfo = try XCTUnwrap(rigGame.joints(of: "hero").first { $0.name == head })
        XCTAssertGreaterThanOrEqual(headInfo.world.translation[1], 2.0 - 1e-4)
    }

    func testFollowPathOpenClosedLoopTangentAndShapeProtection() throws {
        let game = Game(terrain: false)
        // Open straight line from (0,0,0) to (4,0,0).
        let line = Spline(.poly, points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(4, 0, 0))])
        try game.modelShape(curveShape(line), as: "rail")

        // Closed square loop of perimeter 8.
        let square = Spline(.poly, points: [
            SplinePoint(V3(0, 0, 0)), SplinePoint(V3(2, 0, 0)),
            SplinePoint(V3(2, 0, 2)), SplinePoint(V3(0, 0, 2)),
        ], closed: true)
        try game.modelShape(curveShape(square), as: "track")

        var orb = Entity(id: "orb", position: .zero)
        orb.poseStack = PoseStack(constraints: [
            PoseConstraint(kind: .followPath, curve: "rail",
                           offset: Curve(constant: 0.25), followCurve: true)
        ])
        try game.upsert(orb)
        let pOrb = try XCTUnwrap(game.presentedEntity("orb"))
        XCTAssertLessThan((pOrb.position - D3(1, 0, 0)).norm, 1e-5)
        // Default local +Z should align with tangent +X.
        let fwd = pOrb.rotation.rotate(D3(0, 0, 1))
        XCTAssertLessThan((fwd - D3(1, 0, 0)).norm, 1e-5)

        // Anchored to a translated & rotated entity.
        try game.upsert(Entity(id: "anchor", position: D3(10, 1, 0), yaw: 0))
        orb.poseStack?.constraints?[0].target = PoseTarget(entity: "anchor")
        try game.upsert(orb)
        XCTAssertLessThan((try XCTUnwrap(game.presentedEntity("orb")).position - D3(11, 1, 0)).norm, 1e-5)

        // Closed curve with loop wrapping past 1.0 (offset = 1.25 -> 0.25 = corner (2,0,0)).
        var runner = Entity(id: "runner", position: .zero)
        runner.poseStack = PoseStack(constraints: [
            PoseConstraint(kind: .followPath, curve: "track",
                           offset: Curve(constant: 1.25), followCurve: false, loop: true)
        ])
        try game.upsert(runner)
        XCTAssertLessThan((try XCTUnwrap(game.presentedEntity("runner")).position - D3(2, 0, 0)).norm, 1e-3)

        // Removing or converting a referenced curve shape is refused; renaming updates references.
        XCTAssertThrowsError(try game.removeShape("rail"))
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "box"), as: "rail"))
        try game.renameShape("rail", to: "beam")
        XCTAssertEqual(game.entities["orb"]?.poseStack?.constraints?[0].curve, "beam")

        // Out-of-range offset without loop is rejected.
        var bad = Entity(id: "bad", position: .zero)
        bad.poseStack = PoseStack(constraints: [
            PoseConstraint(kind: .followPath, curve: "beam", offset: Curve(constant: 1.5), loop: false)
        ])
        XCTAssertThrowsError(try game.upsert(bad))
    }

    func testLegacyConstraintEncodingOmitsNewFields() throws {
        let legacy = PoseConstraint(kind: .aim, joint: head, target: PoseTarget(offset: D3(0, 1, 2)))
        let data = try JSONEncoder().encode(legacy)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for field in ["inverse", "axes", "min", "max", "floorOffset", "curve", "offset", "followCurve", "loop", "scale"] {
            XCTAssertNil(obj[field], "Unexpected top-level field \(field) in \(obj)")
        }
    }

    func testRenderVisualContactSheets() throws {
        guard let dir = ProcessInfo.processInfo.environment["MERIDIAN_DRIVER_VISUAL_DIR"], !dir.isEmpty else { return }
        let outDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let tileW = 360, tileH = 300
        let settings = try RenderSettings(width: tileW, height: tileH)
        let renderer = SoftwareRenderer()

        func renderTile(_ game: Game) -> [UInt8] {
            let scene = game.frameScene(indirect: false, aspect: Float(tileW) / Float(tileH))
            let hdr = renderer.render(scene, settings: settings)
            return [UInt8](unsafeUninitializedCapacity: tileW * tileH * 3) { buf, initCount in
                hdr.encode(settings, into: buf, components: 3)
                initCount = buf.count
            }
        }

        func writeSheet(_ tiles: [[UInt8]], to url: URL) throws {
            let totalW = tileW * tiles.count
            var rgb = [UInt8](repeating: 0, count: totalW * tileH * 3)
            for (t, tile) in tiles.enumerated() {
                for y in 0..<tileH {
                    let srcRow = y * tileW * 3
                    let dstRow = (y * totalW + t * tileW) * 3
                    rgb.replaceSubrange(dstRow..<(dstRow + tileW * 3), with: tile[srcRow..<(srcRow + tileW * 3)])
                }
            }
            // Thin vertical separator lines between panels.
            for t in 1..<tiles.count {
                let x = t * tileW
                for y in 0..<tileH {
                    let idx = (y * totalW + x) * 3
                    rgb[idx] = 220; rgb[idx + 1] = 220; rgb[idx + 2] = 220
                }
            }
            try HDRFrame.png(width: totalW, height: tileH, rgb: rgb).write(to: url)
        }

        // Sheet 1: Rigged arm at 0° / 45° / 90° with corrective bulge driver vs un-driven arm + distance-driven glowing lamp.
        do {
            let game = try RigFixture.game()
            game.environment.sunDirection = normalized(V3(0.5, 0.8, 0.4))
            game.environment.sunColor = V3(2.8, 2.7, 2.5)
            game.environment.indirect = 0.6
            var cam = Camera(position: D3(2.8, 1.5, 3.4))
            cam.aim(at: D3(0.0, 0.9, 0.2), autofocus: false)
            game.camera = cam

            let bulge = ShapeKeySource.edits([PolyEdit(kind: "transform", select: PolySelector(
                kind: "box", element: .vertex, low: V3(-1, 1.15, -1), high: V3(1, 2.5, 1)),
                scale: V3(1.9, 1, 1.9), pivot: .zero)])
            try game.setShapeKey("bulge", on: "arm", from: bulge)

            var ground = Entity(id: "ground", mesh: "cube", position: D3(0, -0.05, 0), scale: V3(10, 0.1, 10),
                                color: V3(0.28, 0.30, 0.34), roughness: 0.9)
            ground.metallic = 0
            try game.upsert(ground)

            var driven = try XCTUnwrap(game.entities["hero"])
            driven.position = D3(-0.6, 0, 0)
            driven.color = V3(0.95, 0.42, 0.25)
            driven.roughness = 0.45
            try game.upsert(driven)

            let reference = Entity(id: "ref", mesh: "arm", position: D3(0.6, 0, 0),
                                   color: V3(0.35, 0.52, 0.72), roughness: 0.45)
            try game.upsert(reference)

            try game.upsert(Entity(id: "slider", mesh: "cube", position: D3(-1.8, 0.2, 1.1),
                                   scale: V3(0.25, 0.25, 0.25), color: V3(0.95, 0.85, 0.2)))
            try game.upsert(Entity(id: "lamp", mesh: "sphere", position: D3(0.0, 0.35, 1.1),
                                   scale: V3(0.22, 0.22, 0.22), color: V3(0.2, 0.15, 0.1),
                                   emission: V3(1.0, 0.75, 0.25)))

            try game.setDriver(PropertyDriver(
                name: "bulgeDrive",
                target: .shapeKey(entity: "hero", shapeKey: "bulge"),
                variables: [.jointAngle("a", entity: "hero", joint: "lower", axis: .pitch)],
                expression: "clamp(abs(a) / (pi / 2), 0, 1)"
            ))
            try game.setDriver(PropertyDriver(
                name: "lampGlow",
                target: .property(target: .entity("lamp"), path: "emissionStrength"),
                variables: [.distance("d", a: PoseTarget(entity: "slider"), b: PoseTarget(entity: "lamp"))],
                expression: "clamp(12 * (1 - d / 2.0), 0.1, 12)"
            ))
            try game.setDriver(PropertyDriver(
                name: "lampSize",
                target: .property(target: .entity("lamp"), path: "scale", channel: 1),
                variables: [.distance("d", a: PoseTarget(entity: "slider"), b: PoseTarget(entity: "lamp"))],
                expression: "clamp(0.22 + (1 - d / 2.0) * 0.28, 0.22, 0.5)"
            ))

            var tiles: [[UInt8]] = []
            for (angleDeg, sliderX) in [(0.0, -1.8), (45.0, -0.95), (90.0, -0.25)] {
                let rad = angleDeg * .pi / 180
                for id in ["hero", "ref"] {
                    var e = try XCTUnwrap(game.entities[id])
                    e.poseStack = PoseStack(joints: [
                        JointTrack(joint: "lower", rotation: PoseClipTests.linear([(0, [0, rad, 0])]))
                    ])
                    try game.upsert(e)
                }
                var s = try XCTUnwrap(game.entities["slider"])
                s.position.x = sliderX
                try game.upsert(s)
                tiles.append(renderTile(game))
            }
            let url = outDir.appendingPathComponent("drivers_contact_sheet.png")
            try writeSheet(tiles, to: url)
            print("VISUAL_PNG_1: \(url.path)")
        }

        // Sheet 2: childOf space switch + followPath orb along visible curve + floor-clamped sphere.
        do {
            let game = try PoseClipTests.game()
            game.environment.sunDirection = normalized(V3(0.4, 0.9, 0.5))
            game.environment.sunColor = V3(2.8, 2.7, 2.5)
            game.environment.indirect = 0.6
            var cam = Camera(position: D3(0.6, 1.9, 4.4))
            cam.aim(at: D3(0.4, 0.95, 0.0), autofocus: false)
            game.camera = cam

            try game.upsert(Entity(id: "ground", mesh: "cube", position: D3(0, -0.05, 0), scale: V3(12, 0.1, 12),
                                   color: V3(0.26, 0.29, 0.33), roughness: 0.9))
            var hero = try XCTUnwrap(game.entities["hero"])
            hero.position = D3(-0.3, 0, 0)
            try game.upsert(hero)

            try game.upsert(Entity(id: "table", mesh: "cube", position: D3(1.1, 0.5, 0.45),
                                   scale: V3(0.7, 1.0, 0.7), color: V3(0.25, 0.45, 0.78), roughness: 0.5))
            try game.upsert(Entity(id: "cup", mesh: "cube", position: D3(0.25, 1.15, 0.45),
                                   scale: V3(0.18, 0.22, 0.18), color: V3(1.0, 0.78, 0.15), roughness: 0.25))

            // Visible curved rail in the background-right.
            let arc = Spline(.bezier, points: [
                SplinePoint(V3(-1.4, 1.9, -0.6)),
                SplinePoint(V3(0.2, 2.45, -0.6)),
                SplinePoint(V3(1.8, 1.7, -0.6)),
            ])
            try game.modelShape(curveShape(arc, radius: 0.04), as: "rail")
            try game.upsert(Entity(id: "railMesh", mesh: "rail", position: .zero, color: V3(0.2, 0.85, 0.4)))
            var orb = Entity(id: "orb", mesh: "cube", position: .zero, scale: V3(0.14, 0.14, 0.32),
                             color: V3(0.1, 0.9, 1.0), emission: V3(0.1, 0.8, 1.0))
            orb.emissionStrength = 2.0
            try game.upsert(orb)

            // Floor slab and plunging magenta ball.
            try game.upsert(Entity(id: "pad", mesh: "cube", position: D3(-1.4, 0.02, 0.6),
                                   scale: V3(0.9, 0.04, 0.9), color: V3(0.55, 0.55, 0.6)))
            try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(-1.4, 1.5, 0.6),
                                   scale: V3(0.22, 0.22, 0.22), color: V3(0.95, 0.2, 0.65)))

            var shot = Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: cam.position, yaw: cam.yaw, pitch: cam.pitch)])
            shot.tracks = [
                PropertyTrack(target: .entity("ball"), path: "position", keys: [
                    (0, [-1.4, 1.5, 0.6]), (90, [-1.4, -1.2, 0.6])
                ], interpolation: .linear)
            ]
            shot.poses = [
                "hero": PoseStack(joints: [
                    JointTrack(joint: shoulder, rotation: PoseClipTests.linear([
                        (0, [0, 0, 0]), (30, [-0.3, 0.8, 0.1]), (60, [0.9, 0.9, -0.2]), (100, [-0.8, 0.1, 0.3])
                    ])),
                    JointTrack(joint: elbow, rotation: PoseClipTests.linear([
                        (0, [0, 0.1, 0]), (30, [0, 0.6, 0]), (60, [0, 0.4, 0]), (100, [0, 0.1, 0])
                    ])),
                ]),
                "cup": PoseStack(constraints: [
                    PoseConstraint(kind: .childOf, target: PoseTarget(entity: "hero", joint: hand),
                                   influence: Curve(constant: 0)),
                    PoseConstraint(kind: .childOf, target: PoseTarget(entity: "table"),
                                   influence: Curve(constant: 0)),
                ]),
                "orb": PoseStack(constraints: [
                    PoseConstraint(kind: .followPath, curve: "rail",
                                   offset: Curve(keys: [
                                       CurveKey(tick: 0, value: 0.05, interpolation: .linear),
                                       CurveKey(tick: 100, value: 0.95, interpolation: .linear),
                                   ]), followCurve: true)
                ]),
                "ball": PoseStack(constraints: [
                    PoseConstraint(kind: .floor, axis: V3(0, 1, 0), floorOffset: 0.26)
                ]),
            ]
            try game.setCutscene(shot, named: "demo")
            _ = try game.switchSpace(on: "cup", sequence: "demo", to: 0, tick: 30)
            _ = try game.switchSpace(on: "cup", sequence: "demo", to: 1, tick: 60)
            try game.playCutscene("demo")

            var tiles: [[UInt8]] = []
            for t in [10, 45, 90] {
                try game.seekCutscene(to: t)
                tiles.append(renderTile(game))
            }
            let url = outDir.appendingPathComponent("constraints_contact_sheet.png")
            try writeSheet(tiles, to: url)
            print("VISUAL_PNG_2: \(url.path)")
        }
    }
}
