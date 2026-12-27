import XCTest
@testable import Meridian

final class PoseToolTests: XCTestCase {
    let chest = "mixamorig:Spine1", elbow = "mixamorig:RightForeArm", hand = "mixamorig:RightHand"
    let leftElbow = "mixamorig:LeftForeArm", leftHand = "mixamorig:LeftHand"

    private func scene(_ game: Game) throws -> GLTFScene { try XCTUnwrap(game.model("courier")?.scene) }

    private func clipPose(_ game: Game, _ clip: String, tick: Double) throws -> [GLTFPose] {
        try scene(game).sampled(PoseSample(current: ClipSample(clip: clip, time: Float(tick / 60), loop: false)))
    }

    func testConvertedClipStaysWithinToleranceWithFewerKeys() throws {
        let game = try PoseClipTests.game()
        let tolerance = PoseTolerance(rotation: 0.004, translation: 0.001)
        let clip = try game.convertClip("Wave", model: "courier", as: "WaveEdit", tolerance: tolerance)
        let scene = try scene(game), rig = try XCTUnwrap(scene.rig)
        let samples = Int(clip.duration) + 1
        let keys = clip.joints.compactMap { $0.rotation?[0].keys.count }
        XCTAssertFalse(keys.isEmpty)
        XCTAssertLessThan(keys.reduce(0, +), keys.count * samples / 2, "reduction drops most samples")
        XCTAssertTrue(game.model("courier")?.animations.contains("WaveEdit") == true)
        for tick in stride(from: 0.0, through: clip.duration, by: 7) {
            let a = try clipPose(game, "Wave", tick: tick), b = try clipPose(game, "WaveEdit", tick: tick)
            for link in rig.links where link.name != nil {
                XCTAssertLessThan(TrackRotation(a[link.node].rotation).angle(to: TrackRotation(b[link.node].rotation)), 0.004 + 1e-4)
                XCTAssertLessThan(length(a[link.node].translation - b[link.node].translation), 0.001 + 1e-5)
            }
        }
        XCTAssertThrowsError(try game.convertClip("Wave", model: "courier", as: "Stride"), "imported names are taken")
    }

    func testCaptureKeysAnIKPoseIntoAClipAndQueriesJoints() throws {
        let game = try PoseClipTests.game()
        let names = try game.jointNames(model: "courier")
        XCTAssertEqual(try game.joints(of: "hero").map(\.name), names)
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.poseStack = PoseStack(constraints: [PoseConstraint(kind: .chain, joint: hand, root: chest,
                                                                target: PoseTarget(offset: D3(0.3, 1.3, 0.4)))])
        try game.upsert(hero)
        let world = try XCTUnwrap(game.joints(of: "hero").first { $0.name == hand }).world
        XCTAssertLessThan(zip(world.translation, [0.3, 1.3, 0.4]).map { abs($0 - $1) }.max()!, 1e-3)

        let pose = try game.capturePose(of: "hero")
        XCTAssertNotNil(pose[elbow])
        XCTAssertNil(pose["mixamorig:LeftFoot"], "joints at rest are left out")
        try game.setPoseClip(PoseClip(model: "courier", duration: 30), named: "Held")
        try game.keyPose(pose, into: .clip("Held"), at: 0)
        try game.upsert(Entity(id: "twin", mesh: "courier", position: D3(3, 0, 0), animation: "Held"))
        let twin = try XCTUnwrap(game.joints(of: "twin").first { $0.name == hand }).world
        XCTAssertEqual(twin.translation[0] - 3, world.translation[0], accuracy: 1e-4)
        XCTAssertEqual(twin.translation[1], world.translation[1], accuracy: 1e-4)

        // Keys into a sequence's joint tracks.
        try game.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 1.5, 4))]), named: "shot")
        try game.keyPose(pose, into: .stack(entity: "twin", sequence: "shot"), at: 30)
        XCTAssertEqual(game.cutscenes["shot"]?.poses?["twin"]?.joints?.count, pose.count)
        XCTAssertThrowsError(try game.keyPose(pose, into: .clip("Held"), at: 31))
    }

    func testJointKeysAndConstraintsPoseARetargetedActor() throws {
        let game = try PoseClipTests.game()
        try game.register(SceneAsset(kind: "model", path: "Atlas.gltf"), as: "atlas", assetRoot: PoseClipTests.folder)
        var atlas = Entity(id: "atlas", mesh: "atlas", position: D3(2, 0, 0))
        atlas.retarget = Retarget(source: "courier", clip: "Wave")
        try game.upsert(atlas)
        let names = try game.jointNames(model: "atlas")
        let before = try game.capturePose(of: "atlas", tick: 30)
        XCTAssertFalse(before.isEmpty, "the retargeted pose is reported, not rest")
        // Key a joint the retarget drives and check the key lands on top of it.
        let joint = try XCTUnwrap(names.first { before[$0] != nil })
        let was = try XCTUnwrap(game.joints(of: "atlas", tick: 30).first { $0.name == joint })
        try game.keyPose([joint: JointOffset(rotation: [0, 1.1, 0])], into: .stack(entity: "atlas", sequence: nil), at: 0)
        let now = try XCTUnwrap(game.joints(of: "atlas", tick: 30).first { $0.name == joint })
        XCTAssertEqual(now.offset.turn.angle(to: TrackRotation(yaw: 0, pitch: 1.1, roll: 0)), 0, accuracy: 1e-4)
        XCTAssertGreaterThan(was.offset.turn.angle(to: now.offset.turn), 0.05)
        // The posed mesh moves with it, and unkeyed joints keep the retargeted motion.
        let other = try XCTUnwrap(names.first { $0 != joint && before[$0] != nil })
        let kept = try XCTUnwrap(game.capturePose(of: "atlas", tick: 30)[other])
        XCTAssertEqual(kept.turn.angle(to: try XCTUnwrap(before[other]).turn), 0, accuracy: 1e-4)
        let model = try XCTUnwrap(game.model("atlas")), source = try XCTUnwrap(game.model("courier"))
        let entity = try XCTUnwrap(game.entities["atlas"])
        let sample = try XCTUnwrap(try game.evaluationClock(sequence: nil, tick: 30).sample(entity))
        var plain = sample
        plain.keys = []
        let a = model.parts(sample: plain, binding: entity.retarget, source: source)
        let b = model.parts(sample: sample, binding: entity.retarget, source: source)
        let moved = zip(a, b).map { zip($0.mesh.vertices, $1.mesh.vertices).map { length($0.position - $1.position) }.max() ?? 0 }.max()
        XCTAssertGreaterThan(try XCTUnwrap(moved), 0.02)
    }

    func testWorldBakeIsEditableOnlyOnClosedRangeAndRestoresSourceAfterReload() throws {
        let game = try PoseClipTests.game()
        let control = PoseConstraint(kind: .copyTransform, joint: hand, target: PoseTarget(offset: D3(1, 1, 0)),
                                     rotation: false, influence: Curve(constant: 0.5))
        let follow = PoseConstraint(kind: .copyTransform, target: PoseTarget(offset: D3(0, 0, 1)))
        let rest = JointTrack(joint: hand, translation: PoseClipTests.linear([(0, [0, 0, 0]), (90, [0.2, 0, 0])]))
        let source = PoseStack(joints: [rest], constraints: [follow, control])
        try game.setPoseStack(source, on: "hero")
        let times = [0, 9, 10, 30, 50, 51, 90]
        let original = try times.map { try game.joints(of: "hero", tick: $0).first { $0.name == hand }!.world.translation }
        let destination = PoseKeyDestination.stack(entity: "hero", sequence: nil)
        try game.bakePose(of: "hero", from: 10, through: 50)
        let stack = try XCTUnwrap(game.entities["hero"]?.poseStack)
        XCTAssertEqual(stack.joints, source.joints)
        XCTAssertEqual(stack.constraints, source.constraints)
        XCTAssertEqual(stack.bake?.joints.count, 1, "whole-entity constraints stay live")
        var invalid = stack
        invalid.bake?.to = 9
        XCTAssertThrowsError(try game.setPoseStack(invalid, on: "hero"))
        invalid = stack
        invalid.bake?.joints[0].weight = Curve(constant: 0.6)
        XCTAssertThrowsError(try game.setPoseStack(invalid, on: "hero"))
        XCTAssertEqual(game.entities["hero"]?.poseStack, stack)
        for (i, tick) in times.enumerated() {
            let solved = try XCTUnwrap(game.joints(of: "hero", tick: tick).first { $0.name == hand })
            for axis in 0..<3 { XCTAssertEqual(solved.world.translation[axis], original[i][axis], accuracy: 1e-4) }
        }
        // An edited boundary key must not leak even slightly beyond the bake.
        for tick in [10.0, 30, 50] {
            try game.keyPose([hand: JointOffset(translation: [0.2, 0.1, 0.3])], into: destination, at: tick, channels: [.translation])
        }
        let saved = try game.save()
        let copy = try PoseClipTests.game()
        try copy.load(saved, assetRoot: PoseClipTests.folder)
        XCTAssertEqual(copy.entities["hero"]?.poseStack, game.entities["hero"]?.poseStack)
        XCTAssertEqual(copy.entities["hero"]?.poseStack?.joints, [rest])
        for tick in [10, 30, 50] {
            let offset = try XCTUnwrap(copy.capturePose(of: "hero", tick: tick, joints: [hand])[hand])
            for (actual, desired) in zip(offset.translation, [0.2, 0.1, 0.3]) {
                XCTAssertEqual(actual, desired, accuracy: 1e-5)
            }
        }
        for (tick, fraction) in [(10, -0.01), (50, 0.01), (51, -0.9), (90, 0)] {
            var clock = try copy.evaluationClock(sequence: nil, tick: tick)
            clock.fraction = fraction
            let actor = try XCTUnwrap(copy.entities["hero"])
            let sample = try XCTUnwrap(clock.sample(actor))
            XCTAssertTrue(sample.worldBake.isEmpty)
            XCTAssertEqual(sample.constraints.count, 1)
        }
        XCTAssertThrowsError(try copy.bakePose(of: "hero", from: 20, through: 25))
        // A later live sequence solver must still see and act on the world bake.
        var shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 1.5, 4))])
        let reach = PoseConstraint(kind: .copyTransform, joint: hand, target: PoseTarget(offset: D3(0, 1, 1)))
        shot.poses = ["hero": PoseStack(constraints: [reach])]
        try copy.setCutscene(shot, named: "over")
        // The sequence has its own clock. The world bake uses the current tick.
        let advanced = try copy.evaluationClock(sequence: "over", tick: 20)
        let both = PoseClock(worldTick: 30, playback: advanced.playback, shot: advanced.shot, game: copy)
        let (_, scene, local) = try copy.evaluatedPose("hero", clock: both)
        let rig = try XCTUnwrap(scene.rig)
        let i = try XCTUnwrap(rig.byName[hand])
        let actual = PoseFrames(rig, local: local).frames[i].t
        XCTAssertLessThan(length(actual - V3(0, 1, 0)), 1e-4)
        try copy.removePoseBake(of: "hero")
        XCTAssertEqual(copy.entities["hero"]?.poseStack, source)
        XCTAssertEqual(try copy.joints(of: "hero", tick: 30).first { $0.name == hand }?.world.translation, original[3])
    }

    func testRangeBakePreservesLiveConstraintsAndAuthoredTracks() throws {
        let game = try PoseClipTests.game()
        var shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 1.5, 4))])
        let goal = Curve(keys: [CurveKey(tick: 0, value: 0.2, interpolation: .linear), CurveKey(tick: 60, value: 0.5)])
        shot.poses = ["hero": PoseStack(constraints: [
            PoseConstraint(kind: .chain, joint: hand, root: chest, target: PoseTarget(offset: D3(0.3, 1.3, 0.4))),
            PoseConstraint(kind: .limitRotation, limits: [JointLimit(joint: "mixamorig:Head", min: [-0.1, -0.1, -0.1], max: [0.1, 0.1, 0.1])]),
        ])]
        shot.poses!["hero"]!.constraints![0].influence = goal
        let track = JointTrack(joint: elbow, blend: .additive,
                               rotation: PoseClipTests.linear([(0, [0, 0.1, 0]), (30, [0, 0.5, 0]), (60, [0, -0.2, 0])]),
                               weight: Curve(keys: [CurveKey(tick: 0, value: 0.3), CurveKey(tick: 60, value: 0.8)]))
        shot.poses!["hero"]!.joints = [track]
        try game.setCutscene(shot, named: "reach")
        let ticks = [0, 9, 10, 11, 20, 30, 40, 49, 50, 51, 60]
        let before = try ticks.map { try game.capturePose(of: "hero", sequence: "reach", tick: $0, joints: [elbow, hand]) }
        let baked = try game.bakePose(of: "hero", sequence: "reach", from: 10, through: 50)
        XCTAssertEqual(Array(baked.prefix(1)), [chest])
        XCTAssertTrue(baked.contains(hand) && baked.contains("mixamorig:Head"))
        let stack = try XCTUnwrap(game.cutscenes["reach"]?.poses?["hero"])
        XCTAssertEqual(stack.constraints, shot.poses?["hero"]?.constraints)
        XCTAssertEqual(stack.joints, [track])
        XCTAssertEqual(stack.bake?.joints.map(\.joint), baked)
        for (n, tick) in ticks.enumerated() {
            let after = try game.capturePose(of: "hero", sequence: "reach", tick: tick, joints: [elbow, hand])
            let inside = (10...50).contains(tick)
            let angle = after[elbow]!.turn.angle(to: before[n][elbow]!.turn)
            XCTAssertLessThan(angle, inside ? 0.003 : 1e-6, "tick \(tick)")
            if !inside { XCTAssertEqual(after, before[n]) }
        }
        XCTAssertThrowsError(try game.bakePose(of: "hero", sequence: "reach", from: 5, through: 55))
        try game.removePoseBake(of: "hero", sequence: "reach")
        XCTAssertEqual(game.cutscenes["reach"]?.poses?["hero"], shot.poses?["hero"])
    }

    func testMirrorSwapsSidesExactlyInWorldDeltas() throws {
        let game = try PoseClipTests.game()
        let clip = PoseClip(model: "courier", duration: 60, joints: [
            JointCurves(joint: elbow, rotation: PoseClipTests.linear([(0, [0, 0, 0]), (60, [0.4, 1.1, -0.3])])),
            JointCurves(joint: "mixamorig:Hips", translation: PoseClipTests.linear([(0, [0, 0, 0]), (60, [0.1, 0, 0.2])])),
        ])
        try game.setPoseClip(clip, named: "Reach")
        let mirrored = try game.mirrorClip("Reach", as: "ReachMirror")
        XCTAssertEqual(Set(mirrored.joints.map(\.joint)), [leftElbow, "mixamorig:Hips"])
        let scene = try scene(game), rig = try XCTUnwrap(scene.rig)
        let a = try clipPose(game, "Reach", tick: 45), b = try clipPose(game, "ReachMirror", tick: 45)
        let fa = PoseFrames(rig, local: a), fb = PoseFrames(rig, local: b)
        let r = try XCTUnwrap(rig.byName[elbow]), l = try XCTUnwrap(rig.byName[leftElbow])
        func delta(_ f: PoseFrames, _ i: Int) -> TrackRotation {
            f.orientation(i) * TrackRotation(rig.links[i].world.decomposed.rotation).conjugate
        }
        XCTAssertLessThan(RigMirror.reflect(delta(fa, r)).angle(to: delta(fb, l)), 1e-4)
        let hips = try XCTUnwrap(rig.byName["mixamorig:Hips"])
        XCTAssertEqual(fb.frames[hips].t.x, -fa.frames[hips].t.x, accuracy: 1e-4)
        XCTAssertEqual(fb.frames[hips].t.z, fa.frames[hips].t.z, accuracy: 1e-4)
        let back = try XCTUnwrap(game.mirrorClip("ReachMirror", as: "ReachBack"))
        let c = try clipPose(game, "ReachBack", tick: 45)
        XCTAssertLessThan(TrackRotation(a[rig.links[r].node].rotation).angle(to: TrackRotation(c[rig.links[r].node].rotation)), 1e-5)
        XCTAssertEqual(back.joints.map(\.joint).sorted(), clip.joints.map(\.joint).sorted())

        let pose = try game.mirroredPose([elbow: JointOffset(rotation: [0.2, 0.5, 0])], model: "courier")
        XCTAssertEqual(Set(pose.keys), [elbow, leftElbow])
        XCTAssertLessThan(pose[elbow]!.turn.angle, 1e-9)
    }

    func testRetimeTrimAndLoopMatch() throws {
        let game = try PoseClipTests.game()
        let clip = PoseClip(model: "courier", duration: 60, joints: [
            JointCurves(joint: elbow, rotation: PoseClipTests.linear([(0, [0, 0, 0]), (30, [0, 1, 0]), (60, [0, 0.4, 0])]),
                        translation: PoseClipTests.linear([(0, [0, 0, 0]), (60, [0, 0.1, 0])])),
        ])
        func turn(_ c: PoseClip, _ t: Double) -> TrackRotation { TrackRotation.sample(c.joints[0].rotation!, at: t) }
        let slow = try clip.retimed(by: 2)
        XCTAssertEqual(slow.duration, 120)
        XCTAssertLessThan(turn(slow, 50).angle(to: turn(clip, 25)), 1e-9)
        let cut = try clip.trimmed(from: 15, through: 45)
        XCTAssertEqual(cut.duration, 30)
        for t in [0.0, 7, 15, 30] { XCTAssertLessThan(turn(cut, t).angle(to: turn(clip, t + 15)), 1e-6) }
        XCTAssertEqual(cut.joints[0].translation![1].value(at: 10), clip.joints[0].translation![1].value(at: 25), accuracy: 1e-12)
        let looped = try clip.loopMatched(blend: 20)
        XCTAssertLessThan(turn(looped, 60).angle(to: turn(looped, 0)), 1e-9)
        XCTAssertLessThan(turn(looped, 35).angle(to: turn(clip, 35)), 1e-6, "before the blend nothing moves")
        XCTAssertEqual(looped.joints[0].translation![1].value(at: 60), 0, accuracy: 1e-12)
        try game.setPoseClip(looped, named: "Loop")
        XCTAssertThrowsError(try clip.trimmed(from: 40, through: 30))
        XCTAssertThrowsError(try clip.retimed(by: 0))
    }
}

extension PoseToolTests {
    func testAnimatedGLBRoundTripsThroughTheLoader() throws {
        let game = try PoseClipTests.game()
        let clip = PoseClip(model: "courier", duration: 45, joints: [
            JointCurves(joint: elbow, rotation: PoseClipTests.linear([(0, [0, 0, 0]), (45, [0.3, 1.2, 0])])),
            JointCurves(joint: "mixamorig:Hips", translation: PoseClipTests.linear([(0, [0, 0, 0]), (45, [0, 0.05, 0.1])])),
        ])
        try game.setPoseClip(clip, named: "Bend")
        let glb = try game.exportAnimatedModel("courier", assetRoot: PoseClipTests.folder)
        XCTAssertEqual(glb.prefix(4), Data("glTF".utf8))
        let imported = try Model(data: glb, baseURL: FileManager.default.temporaryDirectory)
        XCTAssertEqual(imported.animations, ["Wave", "Stride", "Bend"])
        XCTAssertEqual(try XCTUnwrap(imported.animationDurations["Bend"]), 0.75, accuracy: 1e-6)
        let a = try XCTUnwrap(game.model("courier")?.scene), b = try XCTUnwrap(imported.scene)
        XCTAssertEqual(a.poses.count, b.poses.count)
        for seconds: Float in [0, 0.2, 0.5, 0.75] {
            let x = try a.sampled(PoseSample(current: ClipSample(clip: "Bend", time: seconds, loop: false)))
            let y = try b.sampled(PoseSample(current: ClipSample(clip: "Bend", time: seconds, loop: false)))
            for n in x.indices {
                XCTAssertLessThan(TrackRotation(x[n].rotation).angle(to: TrackRotation(y[n].rotation)), 1e-4)
                XCTAssertLessThan(length(x[n].translation - y[n].translation), 1e-5)
            }
            let w = try a.sampled(PoseSample(current: ClipSample(clip: "Wave", time: seconds, loop: false)))
            let v = try b.sampled(PoseSample(current: ClipSample(clip: "Wave", time: seconds, loop: false)))
            for n in w.indices { XCTAssertLessThan(TrackRotation(w[n].rotation).angle(to: TrackRotation(v[n].rotation)), 1e-6) }
        }
        XCTAssertEqual(imported.parts.count, try XCTUnwrap(game.model("courier")).parts.count)
        XCTAssertThrowsError(try game.exportAnimatedModel("courier", assetRoot: PoseClipTests.folder, clips: ["Wave"]))
    }
}
