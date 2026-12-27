import Foundation
import XCTest
@testable import Meridian

final class PoseConstraintSixNewTests: XCTestCase {
    private func makeChainGame() throws -> Game {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        try game.modelShape(RigFixture.tube(), as: "tube")
        let rig = Skeleton(joints: [
            SkeletonJoint(name: "b0", tail: V3(0, 1, 0)),
            SkeletonJoint(name: "b1", parent: "b0", position: V3(0, 1, 0), tail: V3(0, 1, 0)),
            SkeletonJoint(name: "b2", parent: "b1", position: V3(0, 1, 0), tail: V3(0, 1, 0)),
        ])
        try game.setSkeleton(rig, named: "rig")
        _ = try game.bind(shape: "tube", to: "rig", as: "arm", weights: AutoWeights(method: .distance))
        try game.upsert(Entity(id: "actor", mesh: "arm", position: .zero))
        return game
    }

    private func curveShape(_ spline: Spline) -> ShapeRecipe {
        var recipe = ShapeRecipe(kind: "curve")
        recipe.curve = CurveShape(splines: [spline], bevel: CurveBevel(radius: 0.02))
        return recipe
    }

    func testBackwardCompatibleEncodingAndOffsetShorthand() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let legacy = PoseConstraint(kind: .aim, joint: "b0", target: PoseTarget(entity: "goal"))
        let text = String(decoding: try encoder.encode(legacy), as: UTF8.self)
        XCTAssertFalse(text.contains("useX"))
        XCTAssertFalse(text.contains("trackAxis"))
        XCTAssertFalse(text.contains("chainLength"))

        let shorthand = try JSONDecoder().decode(
            PoseConstraint.self,
            from: Data(#"{"kind":"copyLocation","target":{"entity":"goal"},"useX":true,"useY":false,"offset":true}"#.utf8)
        )
        XCTAssertEqual(shorthand.useOffset, true)
        XCTAssertNil(shorthand.offset)

        // Both offset and useOffset rejected.
        XCTAssertThrowsError(try JSONDecoder().decode(
            PoseConstraint.self,
            from: Data(#"{"kind":"copyLocation","target":{"entity":"goal"},"offset":true,"useOffset":false}"#.utf8)
        ))
    }

    func testValidationRejectsInvalidFieldsAndRanges() throws {
        let game = try makeChainGame()
        try game.upsert(Entity(id: "goal", position: D3(1, 2, 3)))
        try game.modelShape(curveShape(Spline(.poly, points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(3, 0, 0))])), as: "line")

        let invalid: [PoseConstraint] = [
            PoseConstraint(kind: .copyLocation, joint: "b0", target: PoseTarget(entity: "goal"), useX: false, useY: false, useZ: false),
            PoseConstraint(kind: .copyRotation, joint: "b0", target: PoseTarget(entity: "goal"), useX: false, useY: false, useZ: false),
            PoseConstraint(kind: .limitDistance, joint: "b0", target: PoseTarget(entity: "goal")),
            PoseConstraint(kind: .limitDistance, joint: "b0", target: PoseTarget(entity: "goal"), distance: -0.1),
            PoseConstraint(kind: .dampedTrack, joint: "b0", target: PoseTarget(entity: "goal"), trackAxis: "+W"),
            PoseConstraint(kind: .stretchTo, joint: "b0", target: PoseTarget(entity: "goal"), restLength: 0),
            PoseConstraint(kind: .stretchTo, joint: "b0", target: PoseTarget(entity: "goal"), volumeVariation: -1),
            PoseConstraint(kind: .stretchTo, joint: "b0", target: PoseTarget(entity: "goal"), bulgeMin: 2, bulgeMax: 1),
            PoseConstraint(kind: .splineIK, joint: "b2", curve: "line", chainLength: 0),
            PoseConstraint(kind: .splineIK, joint: "b2", curve: "line", chainLength: 65),
            PoseConstraint(kind: .splineIK, joint: "b1", curve: "line", chainLength: 3), // only depth 2
            PoseConstraint(kind: .splineIK, joint: "b2", curve: "missing", chainLength: 2),
            PoseConstraint(kind: .aim, joint: "b0", target: PoseTarget(entity: "goal"), trackAxis: "+Y"),
            PoseConstraint(kind: .followPath, curve: "line", chainLength: 2),
        ]
        for c in invalid {
            XCTAssertThrowsError(try game.setPoseStack(PoseStack(constraints: [c]), on: "actor"), "\(c.kind)")
        }
    }

    func testCopyLocationWorldLocalInvertAndOffset() throws {
        let game = try makeChainGame()
        try game.upsert(Entity(id: "parent", position: D3(10, 0, 0)))
        try game.upsert(Entity(id: "child", position: D3(2, 3, -4), parent: "parent"))
        try game.upsert(Entity(id: "mover", position: D3(1, 5, 7)))

        // World target space, invert X, keep Y, offset Z.
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .copyLocation, target: PoseTarget(entity: "child"),
                           useX: true, useY: false, useZ: true,
                           invertX: true, invertY: false, invertZ: false,
                           useOffset: true, ownerSpace: .world, targetSpace: .world)
        ]), on: "mover")
        let pWorld = try XCTUnwrap(game.presentedEntity("mover")?.position)
        XCTAssertEqual(pWorld.x, 1 - 12, accuracy: 1e-6)
        XCTAssertEqual(pWorld.y, 5, accuracy: 1e-6)
        XCTAssertEqual(pWorld.z, 7 - 4, accuracy: 1e-6)

        // Local target space reads child's pre-parent position (2, 3, -4).
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .copyLocation, target: PoseTarget(entity: "child"),
                           useX: true, useY: true, useZ: false,
                           ownerSpace: .world, targetSpace: .local)
        ]), on: "mover")
        let pLocal = try XCTUnwrap(game.presentedEntity("mover")?.position)
        XCTAssertEqual(pLocal.x, 2, accuracy: 1e-6)
        XCTAssertEqual(pLocal.y, 3, accuracy: 1e-6)
        XCTAssertEqual(pLocal.z, 7, accuracy: 1e-6)

        // Joint copyLocation in local space.
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .copyLocation, joint: "b1", target: PoseTarget(entity: "child"),
                           useX: true, useY: false, useZ: false, ownerSpace: .local, targetSpace: .local)
        ]), on: "actor")
        let b1 = try XCTUnwrap(game.joints(of: "actor").first { $0.name == "b1" })
        XCTAssertEqual(b1.offset.translation[0], 2, accuracy: 1e-5)
        XCTAssertEqual(b1.offset.translation[1], 0, accuracy: 1e-5)
    }

    func testCopyRotationAxesInvertOffsetAndSpaces() throws {
        let game = try makeChainGame()
        var target = Entity(id: "t", position: .zero, yaw: 0.6)
        target.pitch = 0.4
        target.roll = -0.2
        try game.upsert(target)
        var owner = Entity(id: "o", position: D3(2, 0, 0), yaw: 0.1)
        owner.pitch = 0.2
        owner.roll = 0.3
        try game.upsert(owner)

        // Copy only X (pitch) inverted with offset.
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .copyRotation, target: PoseTarget(entity: "t"),
                           useX: true, useY: false, useZ: false,
                           invertX: true, useOffset: true)
        ]), on: "o")
        let euler = try XCTUnwrap(game.presentedEntity("o")?.rotation.euler)
        XCTAssertEqual(euler.pitch, 0.2 - 0.4, accuracy: 1e-6)
        XCTAssertEqual(euler.yaw, 0.1, accuracy: 1e-6)
        XCTAssertEqual(euler.roll, 0.3, accuracy: 1e-6)

        // Joint full quaternion copy.
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .copyRotation, joint: "b0", target: PoseTarget(entity: "t"),
                           ownerSpace: .local, targetSpace: .local)
        ]), on: "actor")
        let b0 = try XCTUnwrap(game.joints(of: "actor").first { $0.name == "b0" })
        XCTAssertEqual(b0.offset.rotation[0], 0.6, accuracy: 1e-5)
        XCTAssertEqual(b0.offset.rotation[1], 0.4, accuracy: 1e-5)
        XCTAssertEqual(b0.offset.rotation[2], -0.2, accuracy: 1e-5)
    }

    func testLimitDistanceModesAndCoincidentFallback() throws {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        try game.upsert(Entity(id: "center", position: D3(1, 0, 0)))
        try game.upsert(Entity(id: "orb", position: D3(6, 0, 0)))

        // inside: 5 -> 2
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .limitDistance, target: PoseTarget(entity: "center"), distance: 2, limitMode: .inside)
        ]), on: "orb")
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("orb")?.position).x, 3, accuracy: 1e-6)

        // outside: 5 stays 5; distance 8 pushes to 9
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .limitDistance, target: PoseTarget(entity: "center"), distance: 8, limitMode: .outside)
        ]), on: "orb")
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("orb")?.position).x, 9, accuracy: 1e-6)

        // onSurface with coincident target uses deterministic +Y fallback, zero NaN.
        try game.upsert(Entity(id: "orb", position: D3(1, 0, 0)))
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .limitDistance, target: PoseTarget(entity: "center"), distance: 1.5, limitMode: .onSurface)
        ]), on: "orb")
        let p = try XCTUnwrap(game.presentedEntity("orb")?.position)
        XCTAssertEqual(p.x, 1, accuracy: 1e-6)
        XCTAssertEqual(p.y, 1.5, accuracy: 1e-6)
        XCTAssertEqual(p.z, 0, accuracy: 1e-6)
    }

    func testDampedTrackAllAxesAnd180DegreeFallback() throws {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        try game.upsert(Entity(id: "ptr", position: .zero))
        try game.upsert(Entity(id: "goal", position: D3(0, 0, 5)))

        for label in PoseConstraint.cardinalAxisLabels {
            try game.setPoseStack(PoseStack(constraints: [
                PoseConstraint(kind: .dampedTrack, target: PoseTarget(entity: "goal"), trackAxis: label)
            ]), on: "ptr")
            let rot = try XCTUnwrap(game.presentedEntity("ptr")?.rotation)
            let axis = D3(PoseConstraint.cardinalAxis(label)!)
            let aimed = rot.rotate(axis)
            XCTAssertTrue(aimed.x.isFinite && aimed.y.isFinite && aimed.z.isFinite, label)
            XCTAssertEqual(aimed.z, 1.0, accuracy: 1e-6, "axis \(label) -> \(aimed)")
        }

        // Exact 180-degree opposite: +Y tracking (0, -5, 0) must be deterministic and NaN-free.
        try game.upsert(Entity(id: "goal", position: D3(0, -5, 0)))
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .dampedTrack, target: PoseTarget(entity: "goal"), trackAxis: "+Y")
        ]), on: "ptr")
        let r1 = try XCTUnwrap(game.presentedEntity("ptr")?.rotation)
        let r2 = try XCTUnwrap(game.presentedEntity("ptr")?.rotation)
        XCTAssertEqual(r1, r2)
        let down = r1.rotate(D3(0, 1, 0))
        XCTAssertEqual(down.y, -1.0, accuracy: 1e-6)
        XCTAssertTrue(r1.isValid)
    }

    func testStretchToVolumeModesBulgeClampAndAutoRestLength() throws {
        let game = try makeChainGame()
        try game.upsert(Entity(id: "goal", position: D3(0, 4, 0)))

        // b0 rest length to b1 is 1.0; stretching to (0, 4, 0) gives ratio = 4, xz bulge = 4^-0.5 = 0.5.
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .stretchTo, joint: "b0", target: PoseTarget(entity: "goal"), volumeMode: .xz)
        ]), on: "actor")
        let b0 = try XCTUnwrap(game.joints(of: "actor").first { $0.name == "b0" })
        XCTAssertEqual(b0.local.scale[0], 0.5, accuracy: 1e-4)
        XCTAssertEqual(b0.local.scale[1], 4.0, accuracy: 1e-4)
        XCTAssertEqual(b0.local.scale[2], 0.5, accuracy: 1e-4)

        // Bulge clamp with bulgeMin = 0.75.
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .stretchTo, joint: "b0", target: PoseTarget(entity: "goal"),
                           volumeMode: .x, volumeVariation: 1, bulgeMin: 0.75, bulgeMax: 1.5)
        ]), on: "actor")
        let b0Clamped = try XCTUnwrap(game.joints(of: "actor").first { $0.name == "b0" })
        XCTAssertEqual(b0Clamped.local.scale[0], 0.75, accuracy: 1e-4)
        XCTAssertEqual(b0Clamped.local.scale[2], 1.0, accuracy: 1e-4)

        // volumeMode StretchVolumeMode.none leaves X and Z at 1.
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .stretchTo, joint: "b0", target: PoseTarget(entity: "goal"),
                           restLength: 2.0, volumeMode: StretchVolumeMode.none)
        ]), on: "actor")
        let b0None = try XCTUnwrap(game.joints(of: "actor").first { $0.name == "b0" })
        XCTAssertEqual(b0None.local.scale[0], 1.0, accuracy: 1e-4)
        XCTAssertEqual(b0None.local.scale[1], 2.0, accuracy: 1e-4)
        XCTAssertEqual(b0None.local.scale[2], 1.0, accuracy: 1e-4)
    }

    func testSplineIKModesBakingAndCurveReferences() throws {
        let game = try makeChainGame()
        // Straight line of length 6 along +X.
        let spline = Spline(.poly, points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(6, 0, 0))])
        try game.modelShape(curveShape(spline), as: "rail")

        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .splineIK, joint: "b2", curve: "rail",
                           chainLength: 3, evenDivisions: true, yScaleMode: .fitCurve)
        ]), on: "actor")

        let before = try game.joints(of: "actor")
        let byName = Dictionary(uniqueKeysWithValues: before.map { ($0.name, $0) })
        XCTAssertEqual(byName["b0"]?.world.translation[0] ?? 0, 0.0, accuracy: 1e-4)
        XCTAssertEqual(byName["b1"]?.world.translation[0] ?? 0, 2.0, accuracy: 1e-4)
        XCTAssertEqual(byName["b2"]?.world.translation[0] ?? 0, 4.0, accuracy: 1e-4)
        // Parent scale must not compound along the chain (b0, b1 have rest length 1; leaf b2 defaults to 0.6 * parent).
        XCTAssertEqual(byName["b0"]?.local.scale[1] ?? 0, 2.0, accuracy: 1e-4)
        XCTAssertEqual(byName["b1"]?.local.scale[1] ?? 0, 1.0, accuracy: 1e-4)
        XCTAssertEqual(byName["b2"]?.local.scale[1] ?? 0, 2.0 / 1.2, accuracy: 1e-4)

        // Curve is protected against removal and non-curve replacement.
        XCTAssertThrowsError(try game.removeShape("rail"))
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "box"), as: "rail"))

        // A one-tick bake holds the solved pose and keeps the live spline.
        let baked = try game.bakePose(of: "actor", from: 0, through: 0)
        XCTAssertEqual(baked, ["b0", "b1", "b2"])
        XCTAssertEqual(game.entities["actor"]?.poseStack?.constraints?.first?.kind, .splineIK)
        XCTAssertEqual(game.entities["actor"]?.poseStack?.bake?.joints.map(\.joint), baked)
        let after = Dictionary(uniqueKeysWithValues: try game.joints(of: "actor").map { ($0.name, $0) })
        for name in ["b0", "b1", "b2"] {
            let p0 = byName[name]!.world.translation
            let p1 = after[name]!.world.translation
            let err = ((p0[0] - p1[0]) * (p0[0] - p1[0]) + (p0[1] - p1[1]) * (p0[1] - p1[1]) + (p0[2] - p1[2]) * (p0[2] - p1[2])).squareRoot()
            XCTAssertLessThan(err, 1e-4, name)
        }

        // Now curve can be removed, and test yScaleMode .none and .boneOriginal on a new curve.
        try game.setPoseStack(nil, on: "actor")
        try game.modelShape(curveShape(Spline(.poly, points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(10, 0, 0))])), as: "long")
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .splineIK, joint: "b2", curve: "long",
                           chainLength: 3, evenDivisions: false, yScaleMode: SplineYScaleMode.none)
        ]), on: "actor")
        let noneJoints = Dictionary(uniqueKeysWithValues: try game.joints(of: "actor").map { ($0.name, $0) })
        XCTAssertEqual(noneJoints["b0"]?.world.translation[0] ?? 0, 0.0, accuracy: 1e-4)
        XCTAssertEqual(noneJoints["b1"]?.world.translation[0] ?? 0, 1.0, accuracy: 1e-4)
        XCTAssertEqual(noneJoints["b2"]?.world.translation[0] ?? 0, 2.0, accuracy: 1e-4)

        // boneOriginal with pre-constraint scale 1.5 on b0.
        let scaleCurves = [0, 1, 2].map { c in Curve(constant: c == 1 ? 1.5 : 1.0) }
        try game.setPoseStack(PoseStack(
            joints: [JointTrack(joint: "b0", blend: .override, scale: scaleCurves)],
            constraints: [PoseConstraint(kind: .splineIK, joint: "b2", curve: "long",
                                         chainLength: 3, evenDivisions: false, yScaleMode: .boneOriginal)]
        ), on: "actor")
        let origJoints = Dictionary(uniqueKeysWithValues: try game.joints(of: "actor").map { ($0.name, $0) })
        XCTAssertEqual(origJoints["b1"]?.world.translation[0] ?? 0, 1.5, accuracy: 1e-2)
        XCTAssertEqual(origJoints["b2"]?.world.translation[0] ?? 0, 2.5, accuracy: 1e-2)
    }

    func testExtendedConstraintsReleaseSpeedBenchmark() throws {
        let game = try makeChainGame()
        try game.upsert(Entity(id: "goal", position: D3(2, 3, 1)))
        let spline = Spline(.bezier, points: [
            SplinePoint(V3(0, 0, 0)), SplinePoint(V3(1, 1.5, 0.5)), SplinePoint(V3(2.5, 2.2, 0))
        ])
        try game.modelShape(curveShape(spline), as: "arc")
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .splineIK, joint: "b2", curve: "arc", chainLength: 3, evenDivisions: true, yScaleMode: .fitCurve),
            PoseConstraint(kind: .dampedTrack, joint: "b2", target: PoseTarget(entity: "goal"), trackAxis: "+Y"),
            PoseConstraint(kind: .stretchTo, joint: "b1", target: PoseTarget(entity: "goal"), volumeMode: .xz),
            PoseConstraint(kind: .limitDistance, joint: "b2", target: PoseTarget(entity: "goal"), distance: 5, limitMode: .inside),
        ]), on: "actor")
        let iterations = 500
        let clock = ContinuousClock()
        let elapsed = try clock.measure {
            for t in 0..<iterations {
                _ = try game.joints(of: "actor", tick: t)
            }
        }
        let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) * 1e-15
        print(String(format: "CONSTRAINT_BENCH_MS: %.4f ms/eval (%d evals, total %.2f ms)", ms / Double(iterations), iterations, ms))
    }
}
