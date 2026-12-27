import XCTest
@testable import Meridian

final class PropHandoffTests: XCTestCase {
    private let hand = "mixamorig:RightHand"
    private let left = D3(-0.04, 0, 0), right = D3(0.04, 0, 0)

    private var plan: PropHandoff {
        PropHandoff(giver: HandGrip(actor: "hero", joint: hand, offset: left),
                    receiver: HandGrip(actor: "guest", joint: hand, offset: right),
                    pickUp: ContactWindow(tick: 10), handOff: ContactWindow(tick: 30), letGo: ContactWindow(tick: 50))
    }

    private func twoCouriers(turn: Bool = false) throws -> Game {
        let game = try PoseClipTests.game()
        let origin = try XCTUnwrap(game.jointPosition(hand, on: "hero"))
        try game.upsert(Entity(id: "guest", mesh: "courier", position: D3(-0.1, 0, 0)))
        let rest = origin + D3(0.1, -0.08, 0) - left
        try game.upsert(Entity(id: "table", position: rest - D3(0, 0.09, 0),
                               scale: V3(0.4, 0.1, 0.4), solid: true))
        try game.upsert(Entity(id: "mug", position: rest, scale: V3(repeating: 0.08), body: Body(gravity: 0)))
        func walk(_ id: String, _ start: Double, _ end: Double) -> PropertyTrack {
            PropertyTrack(target: .entity(id), path: "position",
                          keys: [(0, [start, 0, 0]), (60, [end, 0, 0])], interpolation: .linear)
        }
        // A travels at 0.6 m/s. B travels at 1.2 m/s. Both are real, independent
        // instances of the same skin, with no world-clock pose dependencies.
        var list = [walk("hero", 0, 0.6), walk("guest", -0.1, 1.1)]
        if turn {
            list.append(PropertyTrack(target: .entity("guest"), path: "yaw",
                                      keys: [(0, [0]), (60, [0.6])], interpolation: .linear))
        }
        try game.setCutscene(Cutscene(duration: 80, cameras: [CameraKey(tick: 0, position: D3(0, 2, 5))],
                                      tracks: list), named: "pass")
        return game
    }

    private func handPosition(_ game: Game, _ actor: String, tick: Int) throws -> D3 {
        let info = try XCTUnwrap(game.joints(of: actor, sequence: "pass", tick: tick).first { $0.name == hand })
        return D3(channels: info.world.translation)
    }

    private func near(_ a: D3, _ b: D3, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan((a - b).norm, 0.0001, file: file, line: line)
    }

    func testTableTwoWristContactsFractionalOwnershipAndSeek() throws {
        let game = try twoCouriers()
        let table = try XCTUnwrap(game.entities["mug"]).position
        try game.setPropHandoff(plan, on: "mug", in: "pass")
        let shot = try XCTUnwrap(game.cutscenes["pass"])
        let generated = (shot.tracks ?? []).filter { $0.target == .entity("mug") }
        XCTAssertEqual(generated.map(\.path), ["position", "rotation", "physics.kinematic"])
        XCTAssertNil(game.entities["mug"]?.parent)
        XCTAssertNil(shot.poses?["mug"])
        let pos = try XCTUnwrap(generated.first)
        func position(_ t: Double) throws -> D3 { D3(channels: try XCTUnwrap(pos.sample(at: t))) }
        near(try position(0), table)
        near(try position(9.999), table)
        near(try handPosition(game, "hero", tick: 10), table + left)
        let meeting = try position(30)
        near(try handPosition(game, "hero", tick: 30), meeting + left)
        near(try handPosition(game, "guest", tick: 30), meeting + right)
        for t in [10.0, 30.0, 50.0] {
            let exact = try position(t)
            near(try position(t - 0.0001), exact)
            near(try position(t + 0.0001), exact)
            let before = try XCTUnwrap(generated[1].sample(at: t - 0.0001))
            let after = try XCTUnwrap(generated[1].sample(at: t + 0.0001))
            XCTAssertLessThan((D3(channels: before) - D3(channels: after)).norm, 0.0002)
        }

        // Independent fractional pose evaluation, away from the reach ramps.
        for (t, actor, grip) in [(20.125, "hero", left), (40.625, "guest", right)] {
            var clock = try game.evaluationClock(sequence: "pass", tick: Int(t))
            clock.fraction = t - Double(Int(t))
            let frame = try game.capturedWorldTransform(of: actor, joint: hand, clock: clock)
            near(try position(t) + grip, frame.translation)
        }
        try game.playCutscene("pass")
        for tick in [10, 30, 49, 0, 21, 30, 11] {
            try game.seekCutscene(to: tick)
            let actual = try XCTUnwrap(game.entities["mug"])
            near(try position(Double(tick)), actual.position)
            XCTAssertEqual(actual.velocity, .zero)
            XCTAssertTrue(game.isKeyframed("mug"))
        }
    }

    func testLinearAndAngularReleaseFreePhysicsAndReplay() throws {
        for rotating in [false, true] {
            let game = try twoCouriers(turn: rotating)
            try game.setPropHandoff(plan, on: "mug", in: "pass")
            try game.playCutscene("pass")
            try game.seekCutscene(to: 49)
            let copy = try game.fork()
            for instance in [game, copy] {
                instance.step()
                XCTAssertFalse(instance.isKeyframed("mug"))
                let released = try XCTUnwrap(instance.entities["mug"])
                let wrist = try handPosition(instance, "guest", tick: 50)
                near(released.position + released.rotation.rotate(right), wrist)
                if rotating {
                    XCTAssertEqual(abs(Double(released.body?.angularVelocity?.y ?? 0)), 0.6, accuracy: 0.001)
                } else {
                    XCTAssertEqual(released.velocity.x, 1.2, accuracy: 0.0001)
                    XCTAssertEqual(released.velocity.y, 0, accuracy: 0.0001)
                }
                instance.step(ticks: 2)
                let thrown = try XCTUnwrap(instance.entities["mug"])
                XCTAssertGreaterThan((thrown.position - released.position).norm, 0.001)
                XCTAssertEqual(instance.presentedEntity("mug")?.position, thrown.position)
                // A seek into free flight preserves simulated state. Recapturing
                // the held interval resets both motion channels without a sweep.
                try instance.seekCutscene(to: 61)
                XCTAssertEqual(instance.entities["mug"]?.position, thrown.position)
                try instance.seekCutscene(to: 18)
                XCTAssertTrue(instance.isKeyframed("mug"))
                XCTAssertEqual(instance.entities["mug"]?.velocity, .zero)
                XCTAssertNil(instance.entities["mug"]?.body?.angularVelocity)
            }
            XCTAssertEqual(copy.entities, game.entities)
        }
    }

    func testRetimeRestoresFourWristFramesAcrossSaveLoadAndRemove() throws {
        let game = try twoCouriers()
        let before = try XCTUnwrap(game.cutscenes["pass"])
        try game.setPropHandoff(plan, on: "mug", in: "pass")
        let a = try handPosition(game, "hero", tick: 10)
        let b = try handPosition(game, "hero", tick: 30)
        let c = try handPosition(game, "guest", tick: 30)
        let d = try handPosition(game, "guest", tick: 50)
        let loaded = Game(terrain: false)
        try loaded.load(game.save(), assetRoot: PoseClipTests.folder)
        var next = try XCTUnwrap(loaded.cutscenes["pass"]?.handoffs?["mug"])
        next.pickUp.tick = 14
        next.handOff.tick = 34
        next.letGo.tick = 56
        try loaded.setPropHandoff(next, on: "mug", in: "pass")
        near(try handPosition(loaded, "hero", tick: 14), a)
        near(try handPosition(loaded, "hero", tick: 34), b)
        near(try handPosition(loaded, "guest", tick: 34), c)
        near(try handPosition(loaded, "guest", tick: 56), d)
        let keys = try XCTUnwrap(loaded.cutscenes["pass"])
        try loaded.setPropHandoff(next, on: "mug", in: "pass")
        XCTAssertEqual(loaded.cutscenes["pass"], keys)
        XCTAssertEqual(keys.renamingActor("hero", to: "A").handoffs?["mug"]?.giver.actor, "A")
        XCTAssertNotNil(keys.renamingActor("mug", to: "cup").handoffs?["cup"])
        try loaded.removePropHandoff(on: "mug", in: "pass")
        XCTAssertEqual(loaded.cutscenes["pass"], before)
    }

    func testConflictingWritersBadWindowsAndIndirectCyclesAreAtomic() throws {
        let game = try twoCouriers()
        let original = try XCTUnwrap(game.cutscenes["pass"])
        var invalid = plan
        invalid.handOff.tick = 12
        XCTAssertThrowsError(try game.setPropHandoff(invalid, on: "mug", in: "pass"))
        invalid = plan
        invalid.receiver = invalid.giver
        XCTAssertThrowsError(try game.setPropHandoff(invalid, on: "mug", in: "pass"))
        invalid = plan
        invalid.receiver.joint = "unknown"
        XCTAssertThrowsError(try game.setPropHandoff(invalid, on: "mug", in: "pass"))
        XCTAssertEqual(game.cutscenes["pass"], original)
        try game.upsert(Entity(id: "helper", position: .zero, parent: "mug"))
        try game.setPoseStack(PoseStack(constraints: [
            PoseConstraint(kind: .copyTransform, joint: hand, target: PoseTarget(entity: "helper"))
        ]), on: "guest")
        XCTAssertThrowsError(try game.setPropHandoff(plan, on: "mug", in: "pass"))
        try game.setPoseStack(nil, on: "guest")
        var other = original
        other.tracks?.append(PropertyTrack(target: .entity("mug"), path: "physics.kinematic",
                                           keys: [(0, [1])], interpolation: .constant))
        try game.setCutscene(other, named: "pass")
        XCTAssertThrowsError(try game.setPropHandoff(plan, on: "mug", in: "pass"))
        XCTAssertEqual(game.cutscenes["pass"], other)
    }

    func testArmReachAndMissLeaveTheRigAndPlaybackIntact() throws {
        let game = try twoCouriers()
        let base = "mixamorig:RightArm"
        let shoulder = try XCTUnwrap(game.jointPosition(base, on: "hero")) + D3(0.1, 0, 0)
        let handAtRest = try XCTUnwrap(game.jointPosition(hand, on: "hero")) + D3(0.1, 0, 0)
        let goal = shoulder + (handAtRest - shoulder) * 0.8 + D3(0, -0.05, 0.04)
        var mug = try XCTUnwrap(game.entities["mug"])
        mug.position = goal - left
        try game.upsert(mug)
        var solved = plan
        solved.giver.root = base
        try game.setPropHandoff(solved, on: "mug", in: "pass")
        let pose = try XCTUnwrap(game.cutscenes["pass"]?.poses?["hero"]?.constraints)
        XCTAssertEqual(pose.first?.kind, .chain)
        let wrist = try handPosition(game, "hero", tick: 10)
        XCTAssertLessThan((wrist - goal).norm, 0.002)
        let saved = game.cutscenes["pass"]
        try game.playCutscene("pass", at: 20)
        let state = game.entities["mug"]
        solved.meeting = D3(15, 3, 0)
        XCTAssertThrowsError(try game.setPropHandoff(solved, on: "mug", in: "pass"))
        XCTAssertEqual(game.cutscenes["pass"], saved)
        XCTAssertEqual(game.playback?.tick, 20)
        XCTAssertEqual(game.entities["mug"], state)
    }

    func testNoDoubleBookingAndNoDestroyingAnEditedConstraint() throws {
        let game = try twoCouriers()
        try game.upsert(Entity(id: "spoon", position: D3(1, 1, 1), body: Body()))
        try game.setPropHandoff(plan, on: "mug", in: "pass")
        let saved = try XCTUnwrap(game.cutscenes["pass"])
        XCTAssertThrowsError(try game.setPropHandoff(plan, on: "spoon", in: "pass"))
        XCTAssertEqual(game.cutscenes["pass"], saved)
        var edited = saved
        edited.poses?["hero"]?.constraints?[0].target?.offset = D3(0.3, 1, 2)
        try game.setCutscene(edited, named: "pass")
        XCTAssertThrowsError(try game.setPropHandoff(plan, on: "mug", in: "pass"))
        try game.removePropHandoff(on: "mug", in: "pass", keepKeys: true)
        XCTAssertEqual(game.cutscenes["pass"]?.tracks, edited.tracks)
        XCTAssertEqual(game.cutscenes["pass"]?.poses, edited.poses)
        XCTAssertNil(game.cutscenes["pass"]?.handoffs)
    }
}
