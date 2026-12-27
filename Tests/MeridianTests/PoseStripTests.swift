import XCTest
@testable import Meridian

final class PoseStripTests: XCTestCase {
    private let joint = "mixamorig:RightForeArm"

    /// One centimeter of local travel per source tick makes the sampled frame observable.
    private func scene() throws -> Game {
        let game = try PoseClipTests.game()
        let travel = PoseClipTests.linear([(0, [0, 0, 0]), (60, [0.6, 0, 0])])
        try game.setPoseClip(PoseClip(model: "courier", duration: 60, joints: [
            JointCurves(joint: joint, translation: travel)
        ]), named: "Slide")
        return game
    }

    private func centimeters(_ game: Game, _ layers: [PoseLayer], at tick: Double) throws -> Double {
        let scene = try XCTUnwrap(game.model("courier")?.scene)
        let rig = try XCTUnwrap(scene.rig), index = try XCTUnwrap(rig.byName[joint])
        let node = rig.links[index].node
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.poseStack = PoseStack(layers: layers)
        let nearest = Int(tick.rounded())
        let clock = PoseClock(worldTick: nearest, fraction: tick - Double(nearest))
        guard let sample = clock.sample(hero) else { return 0 }
        var local = scene.poses
        try scene.layer(sample, onto: &local)
        return Double(local[node].translation.x - scene.poses[node].translation.x) * 100
    }

    func testOverrideHandoffSamplesBothLanesWithoutExposingRest() throws {
        let game = try scene()
        var stack = PoseStack(layers: [
            PoseLayer(clip: "Slide", speed: 0, offset: 0.25, inTick: 0, outTick: 20),
            PoseLayer(clip: "Slide", speed: 0, offset: 0.75, inTick: 20, outTick: 50)
        ])
        try stack.editStrip(0, action: .blend, lane: 1, ticks: 10)
        let lanes = try XCTUnwrap(stack.layers)
        for tick in [19.99, 20, 20.125, 24.5, 25, 29.9, 30, 30.01] {
            let expected = 15 + 30 * min(1, max(0, (tick - 20) / 10))
            XCTAssertEqual(try centimeters(game, lanes, at: tick), expected, accuracy: 1e-4, "tick \(tick)")
        }
    }

    func testLegacyStartIsUnboundedAndExplicitFalseDisablesEachLoop() throws {
        let game = try scene()
        let old = try JSONDecoder().decode(PoseLayer.self, from: Data(#"{"clip":"Slide","start":20}"#.utf8))
        XCTAssertTrue(old.loops)
        XCTAssertTrue(try XCTUnwrap(game.poseClips["Slide"]).loops)
        XCTAssertEqual(try centimeters(game, [old], at: 0), 40, accuracy: 1e-4)
        XCTAssertEqual(try centimeters(game, [old], at: 80), 0, accuracy: 1e-4)
        var once = old
        once.loops = false
        XCTAssertEqual(try centimeters(game, [once], at: 0), 0, accuracy: 1e-4)
        XCTAssertEqual(try centimeters(game, [once], at: 80), 60, accuracy: 1e-4)
        var clip = try XCTUnwrap(game.poseClips["Slide"])
        clip.loops = false
        try game.setPoseClip(clip, named: "Slide")
        XCTAssertEqual(try centimeters(game, [old], at: 0), 0, accuracy: 1e-4)
        XCTAssertEqual(try centimeters(game, [old], at: 80), 60, accuracy: 1e-4)
        XCTAssertEqual(try centimeters(game, [PoseLayer(clip: "Slide", loop: true)], at: 90), 60, accuracy: 1e-4)
    }

    func testWindowAndTrimAreIndependentOfStartAndSourceLoop() throws {
        let game = try scene()
        let lower = PoseLayer(clip: "Slide", speed: 0, offset: 0.5)
        var strip = PoseLayer(clip: "Slide", speed: 2, loop: false, inTick: 20, outTick: 80, trimFrom: 10, trimTo: 50)
        func at(_ tick: Double) throws -> Double { try centimeters(game, [lower, strip], at: tick) }
        XCTAssertEqual(try at(19.75), 30, accuracy: 1e-4)
        XCTAssertEqual(try at(20), 10, accuracy: 1e-4)
        XCTAssertEqual(try at(25.5), 21, accuracy: 1e-4)
        XCTAssertEqual(try at(80), 50, accuracy: 1e-4)
        XCTAssertEqual(try at(80.25), 30, accuracy: 1e-4)
        strip.loops = true
        XCTAssertEqual(try at(40), 10, accuracy: 1e-4)
        strip.start = 24
        XCTAssertEqual(try at(23.75), 49.5, accuracy: 1e-4)
        strip.speed = -1
        XCTAssertEqual(try at(25), 49, accuracy: 1e-4)
        strip.muted = true
        XCTAssertEqual(try at(25), 30, accuracy: 1e-4)
        XCTAssertEqual(game.poseClips["Slide"]?.duration, 60)
    }

    func testImportedTrimWrapsAndAuthoredAccumulationUsesOnlyRetainedTravel() throws {
        let game = try scene()
        let hips = "mixamorig:Hips"
        let travel = PoseClipTests.linear([(0, [0, 0, 0]), (60, [0, 0, 0.6])])
        let walk = PoseClip(model: "courier", duration: 60, joints: [JointCurves(joint: hips, translation: travel)],
                            rootMotion: PoseRootMotion(joint: hips, mode: .accumulate))
        try game.setPoseClip(walk, named: "Walk")
        let scene = try XCTUnwrap(game.model("courier")?.scene)
        let rig = try XCTUnwrap(scene.rig), root = try XCTUnwrap(rig.byName[hips])
        let node = rig.links[root].node
        func pose(_ name: String, _ tick: Double) throws -> [GLTFPose] {
            let strip = PoseLayer(clip: name, trimFrom: 10, trimTo: 30)
            var sample = PoseSample(current: ClipSample(clip: nil, time: 0, loop: false))
            sample.layers = [try XCTUnwrap(strip.sample(at: tick))]
            var local = scene.poses
            try scene.layer(sample, onto: &local)
            return local
        }
        let before = try pose("Walk", 5), after = try pose("Walk", 45)
        XCTAssertEqual(after[node].translation.z - before[node].translation.z, 0.4, accuracy: 1e-5)
        let source = try XCTUnwrap(scene.clips.first { $0.name == "Wave" })
        var expected = scene.poses
        try source.apply(time: 15.5 / 60, to: &expected, loop: false)
        let imported = try pose("Wave", 25.5)
        XCTAssertEqual(imported.map(\.rotation), expected.map(\.rotation))
        XCTAssertEqual(imported.map(\.translation), expected.map(\.translation))
    }

    func testFadesScaleWeightBeforeMaskAndOrderedBlending() throws {
        let game = try scene()
        let lower = PoseLayer(clip: "Slide", speed: 0, offset: 0.5)
        var upper = PoseLayer(clip: "Slide", weight: Curve(constant: 0.5), speed: 0, offset: 1, loop: false,
                              inTick: 20, outTick: 80, blendIn: 4, blendOut: 8)
        func at(_ tick: Double) throws -> Double { try centimeters(game, [lower, upper], at: tick) }
        XCTAssertEqual(try at(20), 30, accuracy: 1e-4)
        XCTAssertEqual(try at(20.5), 31.875, accuracy: 1e-4)
        XCTAssertEqual(try at(24), 45, accuracy: 1e-4)
        XCTAssertEqual(try at(76), 37.5, accuracy: 1e-4)
        XCTAssertEqual(try at(80), 30, accuracy: 1e-4)
        upper.blend = .additive
        XCTAssertEqual(try at(22), 45, accuracy: 1e-4)
        upper.mask = PoseMask(weights: [joint: 0.5])
        XCTAssertEqual(try at(22), 37.5, accuracy: 1e-4)
    }

    func testFractionalWorldAndSequenceStackAndConstraintClocks() throws {
        let game = try scene()
        let rise = Curve(keys: [CurveKey(tick: 10, value: 0, interpolation: .linear), CurveKey(tick: 11, value: 1)])
        let xyz = PoseClipTests.linear([(10, [0, 0, 0]), (11, [1, 0, 0])])
        var rail = ShapeRecipe(kind: "curve")
        rail.curve = CurveShape(splines: [Spline(.poly, points: [SplinePoint(.zero), SplinePoint(V3(4, 0, 0))])],
                                bevel: CurveBevel(radius: 0.02))
        try game.modelShape(rail, as: "rail")
        try game.setPoseStack(PoseStack(layers: [PoseLayer(clip: "Slide", start: 2)]), on: "hero")
        var shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 1.5, 4))])
        shot.reaches = ["hero": [
            ReachTrack(root: "mixamorig:RightArm", joint: joint, end: "mixamorig:RightHand", target: D3(1, 1, 0),
                       keys: [ReachKey(tick: 0, weight: 0, interpolation: .linear), ReachKey(tick: 20, weight: 1)])
        ]]
        shot.poses = ["hero": PoseStack(
            layers: [PoseLayer(clip: "Slide", weight: rise, inTick: 10, outTick: 20)],
            joints: [JointTrack(joint: joint, rotation: xyz, translation: xyz, weight: rise)],
            constraints: [PoseConstraint(kind: .followPath, joint: joint, influence: rise, curve: "rail", offset: rise)]
        )]
        try game.setCutscene(shot, named: "fraction")
        try game.playCutscene("fraction", at: 11)
        let hero = try XCTUnwrap(game.entities["hero"])
        var clock = game.poseClock
        clock.fraction = -0.25
        let sample = try XCTUnwrap(clock.sample(hero))
        XCTAssertEqual(sample.layers.count, 2)
        XCTAssertEqual(sample.layers.first?.sourceTick, Double(clock.worldTick) - 2.25)
        XCTAssertEqual(sample.layers.last?.sourceTick, 0.75)
        XCTAssertEqual(sample.layers.last?.weight, 0.75)
        XCTAssertEqual(try XCTUnwrap(sample.reaches.first).weight, 10.75 / 20, accuracy: 1e-6)
        let key = try XCTUnwrap(sample.keys.first)
        XCTAssertEqual(key.weight, 0.75)
        XCTAssertEqual(try XCTUnwrap(key.translation).x, 0.75, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(key.rotation), RotationSpline(xyz).value(at: 10.75).gltf)
        let c = try XCTUnwrap(sample.constraints.first)
        XCTAssertEqual(c.influence, 0.75)
        XCTAssertEqual(try XCTUnwrap(c.pathPoint).x, 3, accuracy: 1e-5)
        var prop = Entity(id: "prop", position: .zero)
        prop.poseStack = PoseStack(constraints: [
            PoseConstraint(kind: .followPath, influence: rise, curve: "rail", offset: rise, followCurve: false)
        ])
        PoseClock(worldTick: 10, game: game, fraction: 0.25).follow(&prop)
        XCTAssertEqual(prop.position.x, 0.25, accuracy: 1e-6, "Both the path offset and its influence use exactly one fraction")
    }

    func testValidationAndSceneRoundTrip() throws {
        let game = try scene()
        let strip = PoseLayer(clip: "Slide", loop: false, inTick: 20, outTick: 80, trimFrom: 10, trimTo: 40,
                              blendIn: 5, blendOut: 15, muted: true)
        let stack = PoseStack(layers: [strip, PoseLayer(clip: "Slide", start: 20)])
        try game.setPoseStack(stack, on: "hero")
        let copy = try PoseClipTests.game()
        try copy.load(game.save(), assetRoot: PoseClipTests.folder)
        XCTAssertEqual(copy.entities["hero"]?.poseStack, stack)
        for layer in [PoseLayer(clip: "Slide", inTick: 4), PoseLayer(clip: "Slide", inTick: 4, outTick: 4),
                      PoseLayer(clip: "Slide", inTick: 0, outTick: 4, blendIn: 3, blendOut: 2),
                      PoseLayer(clip: "Slide", blendOut: 1), PoseLayer(clip: "Slide", trimFrom: -1),
                      PoseLayer(clip: "Slide", trimFrom: 20, trimTo: 20), PoseLayer(clip: "Slide", trimTo: 61),
                      PoseLayer(clip: "Slide", inTick: 0, outTick: 1, blendIn: Int.max),
                      PoseLayer(clip: "Slide", trimTo: Double.leastNonzeroMagnitude)] {
            XCTAssertThrowsError(try game.setPoseStack(PoseStack(layers: [layer]), on: "hero"))
        }
        let shorter = PoseClip(model: "courier", duration: 30, joints: [
            JointCurves(joint: joint, translation: PoseClipTests.linear([(0, [0, 0, 0]), (30, [0.3, 0, 0])]))
        ])
        XCTAssertThrowsError(try game.setPoseClip(shorter, named: "Slide"))
        XCTAssertEqual(game.entities["hero"]?.poseStack, stack)
    }
}
