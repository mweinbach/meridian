import XCTest
@testable import Meridian

/// Courier includes imported animation, a named pelvis and two working
/// ankle chains. Keep the rest in the editable library, with no new assets.
final class LocomotionTests: XCTestCase {
    private let hips = "mixamorig:Hips"
    private typealias Motion = LocomotionGraph.Motion
    private typealias State = LocomotionGraph.State
    private typealias Rule = LocomotionGraph.Transition

    private func stage() throws -> Game {
        let game = try PoseClipTests.game()
        var actor = try XCTUnwrap(game.entities["hero"])
        actor.yaw = .pi
        try game.upsert(actor)
        game.camera.yaw = 0
        try game.generateClip(model: "courier", name: "Still", recipe: ClipRecipe(kind: .idle))
        try game.generateClip(model: "courier", name: "Walk", recipe: ClipRecipe(kind: .walk))
        try game.generateClip(model: "courier", name: "Run", recipe: ClipRecipe(kind: .run))
        let rotation = PoseClipTests.linear([(0, [0, 0, 0]), (18, [0.8, 0, 0]), (36, [0, 0, 0])])
        try game.setPoseClip(PoseClip(model: "courier", duration: 36,
                                      joints: [JointCurves(joint: hips, rotation: rotation)]), named: "Pivot")
        let stop = PoseClipTests.linear([(0, [0, 0, 0]), (8, [0, -0.08, 0.12]), (24, [0, 0, 0.15])])
        try game.setPoseClip(PoseClip(model: "courier", duration: 24, loop: false,
                                      joints: [JointCurves(joint: hips, translation: stop)]), named: "Brake")
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(80, 1, 80), solid: true))
        try game.setAvatar(.init(entity: "hero", idle: "Still", walk: "Walk", run: "Run",
                                 leftFoot: "mixamorig:LeftFoot", rightFoot: "mixamorig:RightFoot"))
        game.setView(.thirdPerson, at: .zero)
        return game
    }

    private var graph: LocomotionGraph {
        let states = [
            State("idle", motions: [.init("Still")]),
            State("walk", motions: [.init("Walk", forward: 1.5, stride: 1.5)]),
            State("run", motions: [.init("Run", forward: 4, stride: 3, rightPlant: 0.25, leftPlant: 0.75)]),
            State("turn", motions: [.init("Pivot", turn: -4), .init("Pivot", turn: 4)], mode: .match),
            State("stop", motions: [.init("Brake", loop: false)], mode: .match)
        ]
        let rules = [
            Rule(from: "idle", to: "walk", conditions: [.init(.speed, minimum: 0.1)], fadeTicks: 4),
            Rule(from: "walk", to: "run", conditions: [.init(.speed, minimum: 3)], fadeTicks: 6),
            Rule(from: "run", to: "turn", conditions: [.init(.turnMagnitude, minimum: 2)], fadeTicks: 4),
            Rule(from: "turn", to: "stop", conditions: [.init(.speed, maximum: 0.05)], fadeTicks: 2),
            Rule(from: "stop", to: "idle", conditions: [.init(.finished, minimum: 1)], fadeTicks: 2)
        ]
        return .init(root: hips, initial: "idle", states: states, transitions: rules)
    }

    private func gait(_ motions: [Motion]) -> LocomotionGraph {
        .init(root: hips, initial: "stride", states: [.init("stride", motions: motions)], transitions: [])
    }

    func testPresetUsesTravelCalibrationAndStudioSamplesRealRig() throws {
        let game = try stage(), avatar = try XCTUnwrap(game.avatar), model = try XCTUnwrap(game.model("courier"))
        let graph = try avatar.locomotionPreset(on: model, turn: "Pivot", stop: "Brake")
        var preview = try LocomotionPlayer(graph, on: model)
        let rest = try preview.previewBones(on: model)
        XCTAssertFalse(rest.isEmpty)
        XCTAssertEqual(try preview.parts(on: model).count, model.parts.count)
        try preview.play(.init(forward: 1.4), ticks: 17)
        XCTAssertEqual(preview.report.state, "Move")
        let step = try preview.previewBones(on: model)
        XCTAssertEqual(rest.count, step.count)
        XCTAssertTrue(zip(rest, step).contains { $0.0.1 != $0.1.1 })
        XCTAssertNil(game.locomotionReport)
    }

    func testIdleWalkRunTurnStopAndDeterministicMatch() throws {
        let game = try stage(), model = try XCTUnwrap(game.model("courier"))
        var a = try LocomotionPlayer(graph, on: model)
        XCTAssertEqual(a.report.state, "idle")
        try a.play(.init(forward: 1.5), ticks: 2)
        XCTAssertEqual(a.report.fadingFrom, "idle")
        XCTAssertEqual(a.report.state, "walk")
        XCTAssertEqual(a.report.fadeWeight, 0.5, accuracy: 1e-6)
        XCTAssertEqual(a.report.samples.map(\.weight), [0.5, 0.5])
        try a.play(.init(forward: 4), ticks: 2)
        XCTAssertNil(a.report.fadingFrom)
        XCTAssertEqual(a.report.state, "walk", "Hold the edge until the fade finishes")
        try a.play(.init(forward: 4), ticks: 6)
        XCTAssertEqual(a.report.state, "run")
        let runPhase = a.report.phase
        let time = try XCTUnwrap(a.report.samples.first?.seconds)
        let duration = try XCTUnwrap(model.animationDurations["Run"])
        XCTAssertEqual(time / duration, (runPhase + 0.25).truncatingRemainder(dividingBy: 1), accuracy: 1e-5)
        var b = a
        try a.play(.init(forward: 2, turn: 4), ticks: 4)
        try b.play(.init(forward: 2, turn: 4), ticks: 4)
        XCTAssertEqual(a.report, b.report)
        XCTAssertEqual(a.report.state, "turn")
        XCTAssertEqual(a.report.rule, 2)
        XCTAssertEqual(a.cursor.active.choice, 1, "The desired angular trajectory selects the positive take")
        let hit = try XCTUnwrap(a.report.match)
        XCTAssertGreaterThan(hit.evaluated, 2)
        XCTAssertLessThanOrEqual(hit.evaluated, a.report.indexedSamples * 2)
        try a.play(.init(forward: 0), ticks: 2)
        XCTAssertEqual(a.report.state, "stop")
        XCTAssertEqual(a.report.match?.clip, "Brake")
        try a.play(.init(forward: 0), ticks: 30)
        XCTAssertEqual(a.report.state, "idle")
    }

    func testMatchedTiesFollowAuthoredOrderAndNearestSpeedBlend() throws {
        let game = try stage(), model = try XCTUnwrap(game.model("courier"))
        let options: [Motion] = [.init("Stride", forward: 1), .init("Stride", forward: 1)]
        var tied = gait(options)
        tied.states[0].mode = .match
        let a = try LocomotionPlayer(tied, on: model), b = try LocomotionPlayer(tied, on: model)
        XCTAssertEqual(a.cursor.active.choice, 0)
        XCTAssertEqual(a.report.match?.seconds, 0)
        XCTAssertEqual(a.report, b.report)
        var directional = try LocomotionPlayer(gait([.init("Walk", forward: 1), .init("Run", forward: 3),
                                                     .init("Stride", lateral: -2)]), on: model)
        let blend = try directional.step(.init(forward: 2))
        XCTAssertEqual(blend.samples.map(\.weight), [0.5, 0.5])
        let left = try directional.step(.init(forward: 0, lateral: -2))
        XCTAssertEqual(left.samples.map(\.clip), ["Stride"])
        XCTAssertThrowsError(try directional.step(.init(forward: .infinity)))
        XCTAssertEqual(directional.report, left)
    }

    func testSearchChoosesAnInteriorFrameByAnklePoseAndVelocity() throws {
        let game = try PoseClipTests.game()
        func take(_ offset: [Curve]) -> PoseClip {
            .init(model: "courier", duration: 60, joints: [
                .init(joint: "mixamorig:LeftFoot", translation: offset)
            ])
        }
        try game.setPoseClip(take(PoseClipTests.linear([(0, [0, 0, 0]), (60, [0, 0, 0])])), named: "Ready")
        let approach = PoseClipTests.linear([(0, [0, 0, -0.5]), (30, [0, 0, 0]), (60, [0, 0, -0.5])])
        try game.setPoseClip(take(approach), named: "Push")
        let start = LocomotionGraph(root: hips, initial: "waiting", states: [
            .init("waiting", motions: [.init("Ready")]),
            .init("start", motions: [.init("Push", forward: 1, loop: false)], mode: .match)
        ], transitions: [.init(from: "waiting", to: "start", conditions: [.init(.speed, minimum: 0.5)], fadeTicks: 0)])
        var player = try LocomotionPlayer(start, on: XCTUnwrap(game.model("courier")))
        let first = try player.step(.init(forward: 1))
        let best = try XCTUnwrap(first.match)
        XCTAssertEqual(best.seconds, 0.5, accuracy: 1e-5)
        XCTAssertLessThan(best.poseCost, 0.00001)
        XCTAssertEqual(try XCTUnwrap(first.samples.first).seconds, 0.5 + 1.0 / 60, accuracy: 0.00001)
        let saved = player.cursor
        var damaged = saved
        damaged.active.choice = 99
        XCTAssertThrowsError(try player.restore(damaged))
        XCTAssertEqual(player.cursor, saved)
        player.restart()
        XCTAssertEqual(try player.step(.init(forward: 1)), first)
    }

    func testLoopTravelIsRemovedOnlyInGraphAndAuthoredTakeStillAccumulates() throws {
        let game = try stage()
        let travel = PoseClipTests.linear([(0, [0, 0, 1]), (60, [0, 0, 4])])
        let clip = PoseClip(model: "courier", duration: 60, joints: [JointCurves(joint: hips, translation: travel)],
                            rootMotion: .init(joint: hips, mode: .accumulate))
        try game.setPoseClip(clip, named: "Travel")
        let model = try XCTUnwrap(game.model("courier")), scene = try XCTUnwrap(model.scene)
        let rig = try XCTUnwrap(scene.rig), index = try XCTUnwrap(rig.byName[hips])
        func root(_ sample: PoseSample) throws -> V3 {
            let local = try scene.sampled(sample)
            return LimbPose(rig, local: local).frames[index].t
        }
        for policy: LocomotionGraph.RootPolicy in [.inPlace, .removeTravel] {
            var config = gait([.init("Travel")])
            config.rootPolicy = policy
            var player = try LocomotionPlayer(config, on: model)
            for _ in 0..<125 {
                try player.play(.init(forward: 0), ticks: 1)
                let p = try root(player.sample)
                XCTAssertEqual(p.x, rig.links[index].world.t.x, accuracy: 0.0001)
                XCTAssertEqual(p.z, rig.links[index].world.t.z, accuracy: 0.0001)
            }
        }
        let film = PoseSample(current: .init(clip: "Travel", time: 2.5, loop: true))
        XCTAssertEqual(try root(film).z - rig.links[index].world.t.z, 8.5, accuracy: 0.0001)
    }

    func testSynchronizedContactMarkersAndNoPhaseDrift() throws {
        let game = try stage(), model = try XCTUnwrap(game.model("courier"))
        let a = Motion("Walk", forward: 1, stride: 1, rightPlant: 0.8, leftPlant: 0.3)
        let b = Motion("Run", forward: 3, stride: 3, rightPlant: 0.12, leftPlant: 0.61)
        var player = try LocomotionPlayer(gait([a, b]), on: model)
        try player.play(.init(forward: 2), ticks: 30)
        XCTAssertEqual(player.report.phase, 0.5, accuracy: 0.00001)
        let durations = model.animationDurations
        for sample in player.report.samples {
            let at = sample.seconds / (try XCTUnwrap(durations[sample.clip]))
            XCTAssertEqual(at, sample.clip == "Walk" ? 0.3 : 0.61, accuracy: 0.00001)
        }
        try player.play(.init(forward: 0), ticks: 120)
        XCTAssertEqual(player.report.phase, 0.5, accuracy: 0.00001, "A blocked request cannot move a stance")
        try player.play(.init(forward: 2), ticks: 3600)
        XCTAssertEqual(player.report.phase, 0.5, accuracy: 0.0001, "No accumulated per-clip clock drift after sixty cycles")
    }

    func testWorldPlantStaysPutAcrossWalkRunFadeAndSurvivesSave() throws {
        let game = try stage(), right = "mixamorig:RightFoot"
        var binding = try XCTUnwrap(game.avatar)
        binding.groundFeet = true
        try game.setAvatar(binding)
        // Generated biped takes put the left plant first. The controller's
        // phase zero is a right plant. Make the source convention explicit.
        let walk = Motion("Walk", forward: 1, stride: 1.5, rightPlant: 0.5, leftPlant: 0)
        let run = Motion("Run", forward: 3, stride: 2.6, rightPlant: 0.5, leftPlant: 0)
        let machine = LocomotionGraph(root: hips, initial: "walk", states: [
            .init("walk", motions: [walk]), .init("run", motions: [run])
        ], transitions: [.init(from: "walk", to: "run", conditions: [.init(.speed, minimum: 2)], fadeTicks: 9)])
        try game.setLocomotion(machine)
        game.step(Input(move: V3(0, 0, 1)), ticks: 3)
        let start = try XCTUnwrap(game.locomotionPlayer?.cursor.plant)
        XCTAssertFalse(start.left)
        let before = try XCTUnwrap(game.jointPosition(right, on: "hero"))
        let fork = Game(terrain: false)
        try fork.load(game.save(), assetRoot: PoseClipTests.folder)
        for _ in 0..<5 {
            let input = Input(move: V3(0, 0, 2.4))
            game.step(input)
            fork.step(input)
            XCTAssertEqual(game.locomotionPlayer?.cursor.plant, start)
            XCTAssertEqual(game.locomotionPlayer?.cursor.plant, fork.locomotionPlayer?.cursor.plant)
            let point = try XCTUnwrap(game.jointPosition(right, on: "hero"))
            XCTAssertEqual(point, try fork.jointPosition(right, on: "hero"))
            XCTAssertLessThan(hypot(point.x - before.x, point.z - before.z), 0.045, "Support drift during a fade")
        }
        XCTAssertEqual(game.locomotionReport?.state, "run")
    }

    func testExplicitSequenceTakesOverTheBoundActor() throws {
        let game = try stage()
        try game.setLocomotion(graph)
        let shot = Cutscene(duration: 60, cameras: [.init(tick: 0, position: D3(0, 1, 4))],
                            clips: ["hero": [.init(tick: 0, clip: "Wave")]])
        try game.setCutscene(shot, named: "Dialogue")
        try game.playCutscene("Dialogue")
        let actor = try XCTUnwrap(game.entities["hero"])
        XCTAssertNil(game.poseClock.motion(actor)?.locomotion)
        XCTAssertEqual(game.poseClock.motion(actor)?.current.clip, "Wave")
        game.stopCutscene()
        XCTAssertNotNil(game.poseClock.motion(actor)?.locomotion)
    }

    func testGameSnapshotResumesMidFadeAndRejectsBrokenBindingsAtomically() throws {
        let game = try stage()
        let move = Input(move: V3(0, 0, 1.5))
        game.step()
        let actor = try XCTUnwrap(game.entities["hero"])
        XCTAssertNil(game.poseClock.motion(actor)?.locomotion)
        try game.setLocomotion(graph)
        game.step(move, ticks: 2)
        XCTAssertEqual(game.locomotionReport?.fadingFrom, "idle")
        XCTAssertNotNil(game.poseClock.motion(actor)?.locomotion)
        let saved = try game.save()
        let copy = Game(terrain: false)
        try copy.load(saved, assetRoot: PoseClipTests.folder)
        let fork = try game.fork()
        for input in [move, Input(move: V3(0, 0, 4)), Input(move: V3(2, 0, 0)), Input()] {
            for _ in 0..<10 {
                game.step(input)
                copy.step(input)
                fork.step(input)
                XCTAssertEqual(copy.locomotionReport, game.locomotionReport)
                XCTAssertEqual(fork.locomotionReport, game.locomotionReport)
                XCTAssertEqual(copy.jointPosition(hips, on: "hero"), game.jointPosition(hips, on: "hero"))
            }
        }
        let before = game.locomotionReport
        var invalid = graph
        invalid.states[4].motions[0].clip = "Deleted"
        XCTAssertThrowsError(try game.setLocomotion(invalid)) { XCTAssertTrue(String(describing: $0).contains("Deleted")) }
        XCTAssertThrowsError(try game.setPoseClip(nil, named: "Brake"))
        invalid = graph
        invalid.transitions[0].to = "Missing"
        XCTAssertThrowsError(try game.setLocomotion(invalid))
        XCTAssertEqual(game.locomotionReport, before)
        try game.setLocomotion(nil)
        XCTAssertNil(game.poseClock.motion(actor)?.locomotion)
    }
}
