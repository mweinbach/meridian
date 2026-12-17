import XCTest
@testable import Meridian

final class PoseClipTests: XCTestCase {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models")
    let elbow = "mixamorig:RightForeArm", hand = "mixamorig:RightHand", shoulder = "mixamorig:RightArm"

    static func game() throws -> Game {
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "model", path: "Courier.gltf"), as: "courier", assetRoot: folder)
        try game.upsert(Entity(id: "hero", mesh: "courier", position: .zero))
        return game
    }

    static func linear(_ keys: [(Double, [Double])]) -> [Curve] {
        (0..<3).map { c in Curve(keys: keys.map { CurveKey(tick: $0.0, value: $0.1[c], interpolation: .linear) }) }
    }

    func bend(_ pitch: Double = 1.2) -> PoseClip {
        PoseClip(model: "courier", duration: 60, joints: [
            JointCurves(joint: elbow, rotation: Self.linear([(0, [0, 0, 0]), (60, [0, pitch, 0])]))
        ])
    }

    func local(_ game: Game, _ id: String = "hero") throws -> [GLTFPose] {
        let entity = try XCTUnwrap(game.presentedEntity(id))
        let model = try XCTUnwrap(game.model(entity.mesh))
        let sample = game.poseClock.sample(entity) ?? PoseSample(current: ClipSample(clip: nil, time: 0, loop: false))
        return try model.pose(sample, binding: nil, source: nil)
    }

    func offset(_ game: Game, _ joint: String, _ pose: [GLTFPose]? = nil) throws -> TrackRotation {
        let model = try XCTUnwrap(game.model("courier")), scene = try XCTUnwrap(model.scene), rig = try XCTUnwrap(scene.rig)
        let node = rig.links[try XCTUnwrap(rig.byName[joint])].node
        let posed = try pose ?? local(game)
        return TrackRotation(scene.poses[node].rotation).conjugate * TrackRotation(posed[node].rotation)
    }

    func testAuthoredClipPlaysByNameEverywhereAndRoundTrips() throws {
        let game = try Self.game()
        try game.setPoseClip(bend(), named: "Bend")
        XCTAssertEqual(game.model("courier")?.animations, ["Wave", "Stride", "Bend"])
        XCTAssertEqual(try XCTUnwrap(game.model("courier")?.animationDurations["Bend"]), 1, accuracy: 1e-6)
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Bend"
        try game.upsert(hero)
        game.step(Input(), ticks: 30)
        XCTAssertLessThan(try offset(game, elbow).angle(to: TrackRotation(yaw: 0, pitch: 0.6, roll: 0)), 1e-5)

        // Draws share the bake and follow edits made under the same name.
        let before = game.draws(for: try XCTUnwrap(game.presentedEntity("hero")))[1].mesh
        XCTAssertTrue(before === game.draws(for: try XCTUnwrap(game.presentedEntity("hero")))[1].mesh)
        try game.setPoseClip(bend(-1.2), named: "Bend")
        XCTAssertFalse(before === game.draws(for: try XCTUnwrap(game.presentedEntity("hero")))[1].mesh)
        XCTAssertLessThan(try offset(game, elbow).angle(to: TrackRotation(yaw: 0, pitch: -0.6, roll: 0)), 1e-5)

        // Removing a clip in use fails; a name clash with an imported clip fails.
        XCTAssertThrowsError(try game.setPoseClip(nil, named: "Bend"))
        XCTAssertThrowsError(try game.setPoseClip(bend(), named: "Wave"))
        var outside = bend()
        outside.joints[0].rotation![1].keys[1].tick = 61
        XCTAssertThrowsError(try game.setPoseClip(outside, named: "Late"))
        var missing = bend()
        missing.joints[0].joint = "nope"
        XCTAssertThrowsError(try game.setPoseClip(missing, named: "Missing"))

        let saved = try game.save()
        let copy = try Self.game()
        try copy.load(saved, assetRoot: Self.folder)
        XCTAssertEqual(copy.poseClips, game.poseClips)
        XCTAssertEqual(copy.entities["hero"]?.animation, "Bend")
        XCTAssertLessThan(try offset(copy, elbow).angle(to: TrackRotation(yaw: 0, pitch: -0.6, roll: 0)), 1e-5)
        // Scenes without pose data keep their exact saved form.
        XCTAssertFalse(String(decoding: try Self.game().save(), as: UTF8.self).contains("poseClips"))
    }

    func testAuthoredClipsDriveKeysCrossFadesAndRetargetSources() throws {
        let game = try Self.game()
        try game.setPoseClip(bend(), named: "Bend")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.clips = [AnimationKey(tick: 0, clip: "Bend", loop: false)]
        try game.upsert(hero)
        game.step(Input(), ticks: 90)
        XCTAssertLessThan(try offset(game, elbow).angle(to: TrackRotation(yaw: 0, pitch: 1.2, roll: 0)), 1e-5)

        try game.register(SceneAsset(kind: "model", path: "Atlas.gltf"), as: "atlas", assetRoot: Self.folder)
        var atlas = Entity(id: "atlas", mesh: "atlas", position: D3(2, 0, 0))
        atlas.retarget = Retarget(source: "courier", clip: "Bend")
        try game.upsert(atlas)
        let rest = try XCTUnwrap(game.model("atlas")).parts
        let posed = try XCTUnwrap(game.model("atlas")).parts(retarget: atlas.retarget!, from: try XCTUnwrap(game.model("courier")), time: 0.75)
        let moved = zip(rest, posed).map { zip($0.mesh.vertices, $1.mesh.vertices).map { length($0.position - $1.position) }.max() ?? 0 }.max()
        XCTAssertGreaterThan(try XCTUnwrap(moved), 0.05)
        XCTAssertThrowsError(try game.setPoseClip(nil, named: "Bend"))
    }

    func testMorphCurvesAndRootMotionModes() throws {
        let game = try Self.game()
        let hips = "mixamorig:Hips"
        let travel = Self.linear([(0, [0, 0, 0]), (60, [0, 0, 1])])
        var walk = PoseClip(model: "courier", duration: 60, joints: [JointCurves(joint: hips, translation: travel)],
                            rootMotion: PoseRootMotion(joint: hips, mode: .accumulate))
        try game.setPoseClip(walk, named: "Glide")
        let model = try XCTUnwrap(game.model("courier")), scene = try XCTUnwrap(model.scene), rig = try XCTUnwrap(scene.rig)
        let node = rig.links[try XCTUnwrap(rig.byName[hips])].node
        func hipsAt(_ seconds: Float, _ model: Model) throws -> V3 {
            let frames = PoseFrames(rig, local: try model.pose(PoseSample(current: ClipSample(clip: "Glide", time: seconds, loop: true)),
                                                               binding: nil, source: nil))
            return frames.frames[try XCTUnwrap(rig.byName[hips])].t
        }
        let start = try hipsAt(0, model)
        XCTAssertGreaterThan(try hipsAt(2.5, model).z - start.z, 2.4)
        walk.rootMotion?.mode = .inPlace
        try game.setPoseClip(walk, named: "Glide")
        XCTAssertLessThan(abs(try hipsAt(2.5, try XCTUnwrap(game.model("courier"))).z - start.z), 1e-5)
        _ = node
        XCTAssertThrowsError(try game.setPoseClip(PoseClip(model: "courier", duration: 10, morphs: [
            MorphCurve(node: "Courier", target: 0, curve: Curve(constant: 1))
        ]), named: "Face"), "Courier has no morph targets")
    }

    func testLayersMaskAdditiveAndOverrideOverAWalk() throws {
        let game = try Self.game()
        try game.setPoseClip(bend(), named: "Bend")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Stride"
        try game.upsert(hero)
        game.step(Input(), ticks: 20)
        let walk = try local(game)
        hero.poseStack = PoseStack(layers: [PoseLayer(clip: "Bend", blend: .additive, mask: PoseMask(include: [shoulder]),
                                                      loop: false)])
        hero.poseStack?.layers?[0].offset = 1
        try game.upsert(hero)
        let added = try local(game)
        let delta = try offset(game, elbow, walk).conjugate * offset(game, elbow, added)
        XCTAssertLessThan(delta.angle(to: TrackRotation(yaw: 0, pitch: 1.2, roll: 0)), 1e-4)
        // The left side is outside the mask and keeps the walk exactly.
        XCTAssertEqual(try offset(game, "mixamorig:LeftForeArm", walk), try offset(game, "mixamorig:LeftForeArm", added))

        hero.poseStack = PoseStack(layers: [PoseLayer(clip: "Bend", blend: .override, mask: PoseMask(include: [shoulder], exclude: [hand]),
                                                      weight: Curve(constant: 0.5), offset: 1, loop: false)])
        try game.upsert(hero)
        let half = try local(game)
        let expected = try offset(game, elbow, walk).slerp(TrackRotation(yaw: 0, pitch: 1.2, roll: 0), 0.5)
        XCTAssertLessThan(try offset(game, elbow, half).angle(to: expected), 1e-4)
        XCTAssertEqual(try offset(game, hand, walk), try offset(game, hand, half))

        hero.poseStack?.layers?[0].clip = "Missing"
        XCTAssertThrowsError(try game.upsert(hero))
        hero.poseStack?.layers?[0].clip = "Bend"
        hero.poseStack?.layers?[0].weight = Curve(constant: 2)
        XCTAssertThrowsError(try game.upsert(hero))
    }
}
