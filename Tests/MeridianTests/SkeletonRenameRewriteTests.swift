import Foundation
import XCTest
@testable import Meridian

final class SkeletonRenameRewriteTests: XCTestCase {
    private func buildScene() throws -> Game {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        try game.modelShape(RigFixture.tube(), as: "tube")
        let rig = Skeleton(joints: [
            SkeletonJoint(name: "upper", tail: V3(0, 1, 0)),
            SkeletonJoint(name: "lower", parent: "upper", position: V3(0, 1, 0), tail: V3(0, 0.8, 0)),
            SkeletonJoint(name: "hand", parent: "lower", position: V3(0, 0.8, 0), tail: V3(0, 0.2, 0))
        ])
        try game.setSkeleton(rig, named: "rig")
        _ = try game.bind(shape: "tube", to: "rig", as: "arm", weights: AutoWeights(method: .distance))

        // Second unrelated skeleton that happens to share the joint name "lower".
        let otherRig = Skeleton(joints: [
            SkeletonJoint(name: "upper"),
            SkeletonJoint(name: "lower", parent: "upper", position: V3(0, 1, 0))
        ])
        try game.setSkeleton(otherRig, named: "otherRig")
        _ = try game.bind(shape: "tube", to: "otherRig", as: "otherArm", weights: AutoWeights(method: .distance))

        try game.setPoseClip(RigFixture.bend("arm", joint: "lower"), named: "Bend")
        try game.setPoseClip(PoseClip(
            model: "arm", duration: 60,
            joints: [JointCurves(
                joint: "lower",
                translation: [0, 1, 2].map { c in
                    Curve(keys: [CurveKey(tick: 0, value: 0, interpolation: .linear),
                                 CurveKey(tick: 60, value: c == 2 ? 0.5 : 0, interpolation: .linear)])
                }
            )],
            rootMotion: PoseRootMotion(joint: "lower", mode: .inPlace)
        ), named: "Shift")
        try game.setPoseClip(RigFixture.bend("otherArm", joint: "lower"), named: "OtherBend")

        let rotCurves = (0..<3).map { c in
            Curve(keys: [CurveKey(tick: 0, value: 0, interpolation: .linear),
                         CurveKey(tick: 30, value: c == 1 ? 0.4 : 0, interpolation: .linear)])
        }
        let stack = PoseStack(
            layers: [
                PoseLayer(
                    clip: "Bend",
                    blend: .override,
                    mask: PoseMask(include: ["lower"], exclude: ["hand"], weights: ["lower": 0.75, "upper": 0.25])
                )
            ],
            joints: [
                JointTrack(joint: "lower", blend: .additive, rotation: rotCurves)
            ],
            constraints: [
                PoseConstraint(
                    kind: .chain,
                    joint: "hand",
                    root: "lower",
                    target: PoseTarget(offset: D3(0.5, 1.5, 0)),
                    pole: PoseTarget(entity: nil, joint: "lower", offset: D3(0, 0, 0.3)),
                    limits: [JointLimit(joint: "lower", min: [-1, -1, -1], max: [1, 1, 1])]
                ),
                PoseConstraint(
                    kind: .aim,
                    joint: "lower",
                    target: PoseTarget(offset: D3(0, 2, 1))
                )
            ]
        )

        var hero = Entity(id: "hero", mesh: "arm", position: .zero)
        hero.poseStack = stack
        try game.upsert(hero)

        // Entity attached to hero's joint.
        var bracelet = Entity(id: "bracelet", mesh: "cube", position: .zero, scale: V3(repeating: 0.1), parent: "hero")
        bracelet.joint = "lower"
        try game.upsert(bracelet)

        // Unrelated entity whose constraint targets hero's "lower" joint.
        var follower = Entity(id: "follower", mesh: "cube", position: D3(2, 0, 0))
        follower.poseStack = PoseStack(constraints: [
            PoseConstraint(kind: .copyTransform, target: PoseTarget(entity: "hero", joint: "lower"))
        ])
        try game.upsert(follower)

        // Unrelated rigged actor sharing the name "lower" — must stay untouched!
        var stranger = Entity(id: "stranger", mesh: "otherArm", position: D3(-3, 0, 0))
        stranger.poseStack = PoseStack(
            layers: [PoseLayer(clip: "OtherBend", mask: PoseMask(include: ["lower"], weights: ["lower": 1]))],
            joints: [JointTrack(joint: "lower", rotation: rotCurves)]
        )
        try game.upsert(stranger)

        // Sequence posing hero & follower and carrying a reach track on hero.
        var shot = Cutscene(duration: 61, cameras: [CameraKey(tick: 0, position: D3(0, 1, 5))])
        shot.poses = [
            "hero": stack,
            "follower": PoseStack(constraints: [
                PoseConstraint(kind: .copyTransform, target: PoseTarget(entity: "hero", joint: "lower"))
            ]),
            "stranger": PoseStack(joints: [JointTrack(joint: "lower", rotation: rotCurves)])
        ]
        shot.reaches = [
            "hero": [ReachTrack(root: "upper", joint: "lower", end: "hand", target: D3(0.4, 1.5, 0.2),
                                keys: [ReachKey(tick: 0, weight: 0), ReachKey(tick: 30, weight: 1)])]
        ]
        try game.setCutscene(shot, named: "Scene")
        return game
    }

    func testRenameRewritesPoseStacksAttachmentsClipsReachesDeterministically() throws {
        let game = try buildScene()
        try game.renameJoint("lower", to: "forearm", in: "rig")

        // Skeleton & weights.
        XCTAssertEqual(game.skeletons["rig"]?.joints.map(\.name), ["upper", "forearm", "hand"])
        XCTAssertEqual(game.skeletons["rig"]?.joints[2].parent, "forearm")
        XCTAssertTrue(game.bindings["arm"]!.weights.contains { $0.joint == "forearm" })
        XCTAssertFalse(game.bindings["arm"]!.weights.contains { $0.joint == "lower" })

        // Pose clips & root motion.
        XCTAssertEqual(game.poseClips["Bend"]?.joints.map(\.joint), ["forearm"])
        XCTAssertEqual(game.poseClips["Shift"]?.rootMotion?.joint, "forearm")

        // Entity pose stack.
        let heroStack = try XCTUnwrap(game.entities["hero"]?.poseStack)
        XCTAssertEqual(heroStack.layers?[0].mask?.include, ["forearm"])
        XCTAssertEqual(heroStack.layers?[0].mask?.weights?["forearm"], 0.75)
        XCTAssertNil(heroStack.layers?[0].mask?.weights?["lower"])
        XCTAssertEqual(heroStack.joints?[0].joint, "forearm")
        XCTAssertEqual(heroStack.constraints?[0].root, "forearm")
        XCTAssertEqual(heroStack.constraints?[0].pole?.joint, "forearm")
        XCTAssertEqual(heroStack.constraints?[0].limits?[0].joint, "forearm")
        XCTAssertEqual(heroStack.constraints?[1].joint, "forearm")

        // Joint attachment.
        XCTAssertEqual(game.entities["bracelet"]?.joint, "forearm")

        // Cross-entity PoseTarget on follower.
        XCTAssertEqual(game.entities["follower"]?.poseStack?.constraints?[0].target?.joint, "forearm")

        // Cutscene pose stacks & reaches.
        let shot = try XCTUnwrap(game.cutscenes["Scene"])
        XCTAssertEqual(shot.poses?["hero"]?.joints?[0].joint, "forearm")
        XCTAssertEqual(shot.poses?["hero"]?.layers?[0].mask?.include, ["forearm"])
        XCTAssertEqual(shot.poses?["hero"]?.constraints?[0].root, "forearm")
        XCTAssertEqual(shot.poses?["follower"]?.constraints?[0].target?.joint, "forearm")
        XCTAssertEqual(shot.reaches?["hero"]?[0].joint, "forearm")

        // Unrelated skeleton/actor kept "lower".
        XCTAssertEqual(game.skeletons["otherRig"]?.joints.map(\.name), ["upper", "lower"])
        XCTAssertEqual(game.poseClips["OtherBend"]?.joints.map(\.joint), ["lower"])
        XCTAssertEqual(game.entities["stranger"]?.poseStack?.joints?[0].joint, "lower")
        XCTAssertEqual(shot.poses?["stranger"]?.joints?[0].joint, "lower")

        // Determinism and save/load round-trip.
        let savedA = try game.save()
        let copy = Game(terrain: false)
        try copy.load(savedA)
        XCTAssertEqual(try copy.save(), savedA)

        let gameB = try buildScene()
        try gameB.renameJoint("lower", to: "forearm", in: "rig")
        XCTAssertEqual(try gameB.save(), savedA)
    }

    func testRewriteReferencesFalseRefusesAndLeavesSceneUntouched() throws {
        let game = try buildScene()
        let before = try game.save()
        XCTAssertThrowsError(try game.renameJoint("lower", to: "forearm", in: "rig", rewriteReferences: false)) { error in
            let text = "\(error)"
            XCTAssertTrue(text.contains("bracelet") || text.contains("hero"), text)
        }
        XCTAssertEqual(try game.save(), before)

        // Remove attachment; pose stack on hero still blocks.
        try game.remove("bracelet")
        let beforeStack = try game.save()
        XCTAssertThrowsError(try game.renameJoint("lower", to: "forearm", in: "rig", rewriteReferences: false)) { error in
            XCTAssertTrue("\(error)".contains("follower") || "\(error)".contains("hero"), "\(error)")
        }
        XCTAssertEqual(try game.save(), beforeStack)
    }

    func testCollisionAbortsAtomically() throws {
        let game = try buildScene()
        let before = try game.save()
        // Renaming to an existing joint in the skeleton fails without changing anything.
        XCTAssertThrowsError(try game.renameJoint("lower", to: "upper", in: "rig"))
        XCTAssertEqual(try game.save(), before)

        // Direct collision tests on PoseStack.rewritingJoint.
        let rot = (0..<3).map { _ in Curve(keys: [CurveKey(tick: 0, value: 0)]) }
        let maskIncludeCollision = PoseStack(layers: [PoseLayer(clip: "Bend", mask: PoseMask(include: ["lower", "forearm"]))])
        XCTAssertThrowsError(try maskIncludeCollision.rewritingJoint("lower", to: "forearm", ownerUsesSkeleton: true, boundEntities: ["hero"], context: "test"))

        let maskExcludeCollision = PoseStack(layers: [PoseLayer(clip: "Bend", mask: PoseMask(exclude: ["lower", "forearm"]))])
        XCTAssertThrowsError(try maskExcludeCollision.rewritingJoint("lower", to: "forearm", ownerUsesSkeleton: true, boundEntities: ["hero"], context: "test"))

        let maskWeightCollision = PoseStack(layers: [PoseLayer(clip: "Bend", mask: PoseMask(weights: ["lower": 0.5, "forearm": 0.5]))])
        XCTAssertThrowsError(try maskWeightCollision.rewritingJoint("lower", to: "forearm", ownerUsesSkeleton: true, boundEntities: ["hero"], context: "test"))

        let trackCollision = PoseStack(joints: [JointTrack(joint: "lower", rotation: rot), JointTrack(joint: "forearm", rotation: rot)])
        XCTAssertThrowsError(try trackCollision.rewritingJoint("lower", to: "forearm", ownerUsesSkeleton: true, boundEntities: ["hero"], context: "test"))

        let limitCollision = PoseStack(constraints: [
            PoseConstraint(kind: .limitRotation, limits: [
                JointLimit(joint: "lower", min: [-1, -1, -1], max: [1, 1, 1]),
                JointLimit(joint: "forearm", min: [-1, -1, -1], max: [1, 1, 1])
            ])
        ])
        XCTAssertThrowsError(try limitCollision.rewritingJoint("lower", to: "forearm", ownerUsesSkeleton: true, boundEntities: ["hero"], context: "test"))
    }

    func testRollSubdivideAndSymmetrizeHelpers() throws {
        var rig = Skeleton(joints: [
            SkeletonJoint(name: "spine"),
            SkeletonJoint(name: "arm.L", parent: "spine", position: V3(0.3, 1, 0)),
            SkeletonJoint(name: "hand.L", parent: "arm.L", position: V3(0.5, 0, 0), tail: V3(0.2, 0, 0))
        ])

        // Roll keeps child world positions when childrenFollow is false.
        let handBefore = rig.restPositions[try XCTUnwrap(rig.index(of: "hand.L"))]
        try rig.roll("arm.L", by: .pi / 2)
        let handAfter = rig.restPositions[try XCTUnwrap(rig.index(of: "hand.L"))]
        XCTAssertLessThan(length(handAfter - handBefore), 1e-5)
        let armFrame = rig.restFrames[try XCTUnwrap(rig.index(of: "arm.L"))]
        XCTAssertLessThan(abs(armFrame.x.x), 1e-5, "X axis turned 90° about local +Y")
        XCTAssertGreaterThan(abs(armFrame.x.z), 0.99)

        // Subdivide interior bone and leaf bone.
        let mid = try rig.subdivide("arm.L", named: "elbow.L")
        XCTAssertEqual(mid, "elbow.L")
        let elbowPos = rig.restPositions[try XCTUnwrap(rig.index(of: "elbow.L"))]
        XCTAssertLessThan(length(elbowPos - V3(0.55, 1, 0)), 1e-5)
        XCTAssertEqual(rig.joints[try XCTUnwrap(rig.index(of: "hand.L"))].parent, "elbow.L")

        let finger = try rig.subdivide("hand.L", named: "finger.L")
        XCTAssertEqual(finger, "finger.L")
        let fingerPos = rig.restPositions[try XCTUnwrap(rig.index(of: "finger.L"))]
        XCTAssertLessThan(length(fingerPos - V3(0.9, 1, 0)), 1e-5)

        // Symmetrize mirrors the entire +X sided chain.
        let created = try rig.symmetrize(axis: 0, side: 1)
        XCTAssertEqual(created, ["arm.R", "elbow.R", "hand.R", "finger.R"])
        let elbowR = rig.restPositions[try XCTUnwrap(rig.index(of: "elbow.R"))]
        XCTAssertLessThan(length(elbowR - V3(-0.55, 1, 0)), 1e-5)
    }

    func testRenameRewritesPropertyDriverJointReferences() throws {
        let game = try buildScene()
        try game.upsert(Entity(id: "gauge", position: D3(0, 1, 0)))
        try game.upsert(Entity(id: "anchor", position: D3(1, 0, 0)))
        try game.setDriver(PropertyDriver(
            name: "elbowScale",
            target: .property(target: .entity("gauge"), path: "scale", channel: 0),
            variables: [
                .jointAngle("a", entity: "hero", joint: "lower", axis: .angle),
                .distance("d", a: PoseTarget(entity: "hero", joint: "lower"), b: PoseTarget(entity: "anchor"))
            ],
            expression: "1 + a * 0.1 + d * 0.01"
        ))

        try game.renameJoint("lower", to: "forearm", in: "rig")
        let updated = try XCTUnwrap(game.drivers?.first { $0.name == "elbowScale" })
        XCTAssertEqual(updated.variables[0].joint, "forearm")
        XCTAssertEqual(updated.variables[1].a?.joint, "forearm")
        let evals = try game.evaluateDrivers(names: ["elbowScale"])
        XCTAssertEqual(evals.count, 1)
        XCTAssertTrue(evals[0].value.isFinite)

        // Clean driver-only scene: rewriteReferences: false refuses and leaves scene untouched.
        let clean = Game(terrain: false)
        clean.usesRecordedAudio = false
        try clean.modelShape(RigFixture.tube(), as: "tube")
        try clean.setSkeleton(Skeleton(joints: [
            SkeletonJoint(name: "upper", tail: V3(0, 1, 0)),
            SkeletonJoint(name: "forearm", parent: "upper", position: V3(0, 1, 0), tail: V3(0, 0.8, 0))
        ]), named: "rig")
        _ = try clean.bind(shape: "tube", to: "rig", as: "arm", weights: AutoWeights(method: .distance))
        var hero = Entity(id: "hero", position: .zero)
        hero.mesh = "arm"
        try clean.upsert(hero)
        try clean.upsert(Entity(id: "gauge", position: D3(0, 1, 0)))
        try clean.setDriver(PropertyDriver(
            name: "elbowScale",
            target: .property(target: .entity("gauge"), path: "scale", channel: 0),
            variables: [.jointAngle("a", entity: "hero", joint: "forearm", axis: .angle)],
            expression: "1 + a"
        ))
        let before = try clean.save()
        XCTAssertThrowsError(try clean.renameJoint("forearm", to: "arm", in: "rig", rewriteReferences: false)) { error in
            XCTAssertTrue("\(error)".contains("elbowScale"), "\(error)")
        }
        XCTAssertEqual(try clean.save(), before)

        // Removing a forceField referenced by a driver is rejected by upsert.
        var blower = Entity(id: "blower", position: .zero)
        blower.forceField = ForceField(kind: .wind, strength: 10)
        try clean.upsert(blower)
        try clean.setDriver(PropertyDriver(
            name: "windRead",
            target: .property(target: .entity("gauge"), path: "position", channel: 0),
            variables: [.property("s", target: .entity("blower"), path: "forceField.strength")],
            expression: "s * 0.5"
        ))
        blower.forceField = nil
        XCTAssertThrowsError(try clean.upsert(blower))
        XCTAssertNotNil(clean.entities["blower"]?.forceField)
    }
}
