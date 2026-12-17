import XCTest
@testable import Meridian

final class PoseConstraintTests: XCTestCase {
    let chest = "mixamorig:Spine1", shoulder = "mixamorig:RightArm", elbow = "mixamorig:RightForeArm"
    let hand = "mixamorig:RightHand", head = "mixamorig:Head"
    let camera = CameraKey(tick: 0, position: D3(0, 1.5, 4))

    private func frames(_ game: Game, _ id: String = "hero") throws -> (PoseFrames, [GLTFPose]) {
        let entity = try XCTUnwrap(game.presentedEntity(id))
        let model = try XCTUnwrap(game.model(entity.mesh))
        let sample = game.poseClock.sample(entity) ?? PoseSample(current: ClipSample(clip: nil, time: 0, loop: false))
        let local = try model.pose(sample, binding: nil, source: nil)
        return (PoseFrames(try XCTUnwrap(model.scene?.rig), local: local), local)
    }

    private func link(_ game: Game, _ joint: String) throws -> Int {
        try XCTUnwrap(game.model("courier")?.scene?.rig?.byName[joint])
    }

    func testSequenceJointKeysPresentThroughScrubAttachmentsAndRename() throws {
        let game = try PoseClipTests.game()
        var marker = Entity(id: "marker", position: D3(try XCTUnwrap(game.model("courier")?.restJointPosition(hand))), parent: "hero")
        marker.joint = hand
        try game.upsert(marker)
        let track = JointTrack(joint: elbow, rotation: PoseClipTests.linear([(0, [0, 0, 0]), (60, [0, 1, 0])]))
        var shot = Cutscene(duration: 120, cameras: [camera])
        shot.poses = ["hero": PoseStack(joints: [track])]
        try game.setCutscene(shot, named: "wave")
        let rest = try XCTUnwrap(game.presentedEntity("marker")).position
        try game.playCutscene("wave")
        try game.seekCutscene(to: 30)
        let (pose, local) = try frames(game)
        let scene = try XCTUnwrap(game.model("courier")?.scene)
        let node = pose.rig.links[try link(game, elbow)].node
        let turn = TrackRotation(scene.poses[node].rotation).conjugate * TrackRotation(local[node].rotation)
        XCTAssertLessThan(turn.angle(to: TrackRotation(yaw: 0, pitch: 0.5, roll: 0)), 1e-5)
        let moved = try XCTUnwrap(game.presentedEntity("marker")).position
        XCTAssertGreaterThan((moved - rest).norm, 0.05)
        XCTAssertLessThan((try XCTUnwrap(game.jointPosition(hand, on: "hero")) - moved).norm, 1e-4)
        try game.seekCutscene(to: 0)
        XCTAssertLessThan((try XCTUnwrap(game.presentedEntity("marker")).position - rest).norm, 1e-5)
        game.stopCutscene()
        XCTAssertEqual(game.presentedEntity("marker")?.position, rest)

        // Rename moves the actor's stack, and bad joint names are rejected.
        let renamed = try XCTUnwrap(game.cutscenes["wave"]).renamingActor("hero", to: "star")
        XCTAssertNotNil(renamed.poses?["star"])
        XCTAssertNil(renamed.poses?["hero"])
        shot.poses?["hero"]?.joints?[0].joint = "mixamorig:Tail"
        XCTAssertThrowsError(try game.setCutscene(shot, named: "wave"))
        shot.poses = ["ghost": PoseStack(joints: [track])]
        XCTAssertThrowsError(try game.setCutscene(shot, named: "wave"))
    }

    func testChainIKReachesKeepsLengthsBendsToPoleAndRespectsLimits() throws {
        let game = try PoseClipTests.game()
        let (rest, _) = try frames(game)
        let ids = try [chest, shoulder, elbow, hand].map { try link(game, $0) }
        let lengths = zip(ids, ids.dropFirst()).map { length(rest.frames[$1].t - rest.frames[$0].t) }
        let goal = rest.frames[ids[1]].t + V3(-0.25, -0.2, 0.3)
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.yaw = 0.7
        hero.position = D3(10, 0, -3)
        // A world point, and a pole in the chest's own frame that moves with the actor.
        let world = hero.position + Basis(hero).rotate(D3(goal))
        hero.poseStack = PoseStack(constraints: [PoseConstraint(kind: .chain, joint: hand, root: chest,
                                                                target: PoseTarget(offset: world), pole: PoseTarget(joint: chest, offset: D3(0, -1, -1)))])
        try game.upsert(hero)
        let (posed, _) = try frames(game)
        XCTAssertLessThan(length(posed.frames[ids[3]].t - goal), 1e-3)
        for (k, (a, b)) in zip(ids, ids.dropFirst()).enumerated() {
            XCTAssertEqual(length(posed.frames[b].t - posed.frames[a].t), lengths[k], accuracy: 1e-4)
        }
        XCTAssertLessThan(length(posed.frames[ids[0]].t - rest.frames[ids[0]].t), 1e-5)
        XCTAssertLessThan(posed.orientation(ids[3]).angle(to: rest.orientation(ids[3])), 1e-3, "the hand keeps its orientation")

        // A tight elbow limit holds even when the target pulls past it.
        let limit = JointLimit(joint: elbow, min: [-0.1, -0.1, -0.1], max: [0.1, 0.1, 0.1])
        hero.poseStack?.constraints?[0].limits = [limit]
        try game.upsert(hero)
        let (limited, local) = try frames(game)
        let scene = try XCTUnwrap(game.model("courier")?.scene)
        let node = limited.rig.links[ids[2]].node
        let angles = (TrackRotation(scene.poses[node].rotation).conjugate * TrackRotation(local[node].rotation)).angles
        for a in angles { XCTAssertLessThanOrEqual(abs(a), 0.1 + 1e-6) }

        hero.poseStack?.constraints?[0].root = hand
        XCTAssertThrowsError(try game.upsert(hero))
    }

    func testAimTracksEntityAndCameraWithInfluence() throws {
        let game = try PoseClipTests.game()
        try game.upsert(Entity(id: "ball", position: D3(1.5, 2.2, 1)))
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.poseStack = PoseStack(constraints: [PoseConstraint(kind: .aim, joint: head, target: PoseTarget(entity: "ball"),
                                                                up: V3(0, 1, 0))])
        try game.upsert(hero)
        let scene = try XCTUnwrap(game.model("courier")?.scene), rig = try XCTUnwrap(scene.rig)
        let i = try link(game, head)
        let axis = normalized(try rig.links[i].world.linearInverse().direction(V3(0, 0, 1)))
        func error(_ point: D3) throws -> Float {
            let (posed, _) = try frames(game)
            let look = normalized(posed.frames[i].direction(axis)), want = normalized(V3(point) - posed.frames[i].t)
            return acosf(min(1, dot(look, want)))
        }
        XCTAssertLessThan(try error(D3(1.5, 2.2, 1)), 1e-3)
        game.camera.position = D3(-3, 1.6, 2)
        hero.poseStack?.constraints?[0].target = PoseTarget(camera: true)
        try game.upsert(hero)
        XCTAssertLessThan(try error(D3(-3, 1.6, 2)), 1e-3)
        hero.poseStack?.constraints?[0].influence = Curve(constant: 0.5)
        try game.upsert(hero)
        XCTAssertGreaterThan(try error(D3(-3, 1.6, 2)), 0.1)
        // A target removed from the scene would dangle, so removal is refused.
        hero.poseStack?.constraints?[0].target = PoseTarget(entity: "ball")
        try game.upsert(hero)
        XCTAssertFalse(game.remove("ball"))
        hero.poseStack?.constraints?[0].target = PoseTarget(entity: "nobody")
        XCTAssertThrowsError(try game.upsert(hero))
    }

    func testPropFollowsHandOnSequenceInfluenceAndHandCopiesProp() throws {
        let game = try PoseClipTests.game()
        try game.upsert(Entity(id: "cup", position: D3(1, 0.9, 0.5), yaw: 0.3))
        let grab = PoseConstraint(kind: .copyTransform, target: PoseTarget(entity: "hero", joint: hand, offset: D3(0, 0.05, 0)),
                                  influence: Curve(keys: [CurveKey(tick: 0, value: 0, interpolation: .constant),
                                                          CurveKey(tick: 30, value: 1, interpolation: .constant)]))
        var shot = Cutscene(duration: 120, cameras: [camera])
        shot.poses = ["cup": PoseStack(constraints: [grab]),
                      "hero": PoseStack(joints: [JointTrack(joint: elbow, rotation: PoseClipTests.linear([(0, [0, 0, 0]), (60, [0, 1, 0])]))])]
        try game.setCutscene(shot, named: "pick")
        try game.playCutscene("pick")
        XCTAssertEqual(game.presentedEntity("cup")?.position, D3(1, 0.9, 0.5))
        try game.seekCutscene(to: 45)
        let palm = try XCTUnwrap(game.jointPosition(hand, on: "hero"))
        let cup = try XCTUnwrap(game.presentedEntity("cup"))
        XCTAssertEqual((cup.position - palm).norm, 0.05, accuracy: 1e-4)
        XCTAssertEqual(game.worldEntity("cup")?.position, D3(1, 0.9, 0.5), "gameplay never sees the follow")

        // A hand copying the cup's position lands on it.
        var hero = try XCTUnwrap(game.entities["hero"])
        game.stopCutscene()
        hero.poseStack = PoseStack(constraints: [PoseConstraint(kind: .copyTransform, joint: hand, target: PoseTarget(entity: "cup"),
                                                                rotation: false)])
        try game.upsert(hero)
        XCTAssertLessThan((try XCTUnwrap(game.jointPosition(hand, on: "hero")) - D3(1, 0.9, 0.5)).norm, 1e-4)
        // Whole-entity copies can't move a collider.
        var solid = Entity(id: "crate", position: .zero, solid: true)
        solid.poseStack = PoseStack(constraints: [PoseConstraint(kind: .copyTransform, target: PoseTarget(entity: "hero"))])
        XCTAssertThrowsError(try game.upsert(solid))
    }

    func testLimitRotationClampsTheClip() throws {
        let game = try PoseClipTests.game()
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Wave"
        hero.poseStack = PoseStack(constraints: [PoseConstraint(kind: .limitRotation,
                                                                limits: [JointLimit(joint: elbow, min: [0, 0, 0], max: [0, 0, 0])])])
        try game.upsert(hero)
        game.step(Input(), ticks: 25)
        let (_, local) = try frames(game)
        let scene = try XCTUnwrap(game.model("courier")?.scene)
        let node = scene.rig!.links[try link(game, elbow)].node
        XCTAssertLessThan(TrackRotation(scene.poses[node].rotation).angle(to: TrackRotation(local[node].rotation)), 1e-5)
    }
}
