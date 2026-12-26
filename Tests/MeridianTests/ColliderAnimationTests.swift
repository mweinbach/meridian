import XCTest
@testable import Meridian

final class ColliderAnimationTests: XCTestCase {
    private func gate(_ id: String, _ keys: [(Double, [Double])] = [(0, [1])]) -> PropertyTrack {
        PropertyTrack(target: .entity(id), path: "physics.kinematic", keys: keys, interpolation: .constant)
    }

    private func position(_ id: String, _ start: D3, _ end: D3, ticks: Double) -> PropertyTrack {
        PropertyTrack(target: .entity(id), path: "position", keys: [(0, start.channels), (ticks, end.channels)],
                      interpolation: .linear)
    }

    private func install(_ tracks: [PropertyTrack], in game: Game, duration: Int = 60) throws {
        let shot = Cutscene(duration: duration, cameras: [CameraKey(tick: 0, position: D3(0, 2, 6))], tracks: tracks)
        try game.setCutscene(shot, named: "take")
        try game.playCutscene("take")
    }

    func testDriveReleaseAndRecaptureWithLinearAndAngularMomentum() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "box", position: D3(-30, 0, 0), body: Body(mass: 2, gravity: 0)))
        let track = position("box", .zero, D3(1, 0, 0), ticks: 5)
        let yaw = PropertyTrack(target: .entity("box"), path: "yaw", keys: [(0, [0]), (5, [0.5])], interpolation: .linear)
        try install([track, gate("box", [(0, [1]), (5, [0]), (9, [1])]), yaw], in: game)
        XCTAssertEqual(game.worldEntity("box")?.position, .zero)
        XCTAssertEqual(game.worldEntity("box")?.velocity, .zero)
        XCTAssertThrowsError(try game.applyImpulse(D3(1, 0, 0), to: "box"))
        game.step(ticks: 5)
        let last = try XCTUnwrap(game.entities["box"])
        XCTAssertEqual(last.position.x, 1, accuracy: 1e-10)
        XCTAssertEqual(last.velocity.x, 12, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(last.body?.angularVelocity).y, -6, accuracy: 0.001)
        XCTAssertEqual(last.body?.kind, .dynamic)
        XCTAssertFalse(game.isKeyframed("box"))
        try game.applyImpulse(D3(2, 0, 0), to: "box")
        game.step(ticks: 2)
        let free = try XCTUnwrap(game.worldEntity("box"))
        XCTAssertEqual(free.position.x, 1 + 26.0 / 60, accuracy: 1e-6)
        XCTAssertEqual(free.yaw, 0.7, accuracy: 1e-4)
        XCTAssertEqual(game.presentedEntity("box")?.position, free.position)
        game.step(ticks: 2)
        XCTAssertTrue(game.isKeyframed("box"))
        XCTAssertEqual(game.entities["box"]?.position, D3(1, 0, 0))
        XCTAssertEqual(game.entities["box"]?.velocity, .zero)
        game.stopCutscene()
        game.step()
        XCTAssertEqual(game.entities["box"]?.position, D3(1, 0, 0))
    }

    func testDoorPushesThroughTheSolverAndSweepsATrigger() throws {
        for slices in [1, 8] {
            let game = Game(terrain: false)
            game.physics = WorldPhysics(gravity: 0, substeps: slices)
            try game.upsert(Entity(id: "door", position: D3(-2, 0, 0), scale: V3(0.1, 2, 2),
                                   body: Body(kind: .kinematic, restitution: 0)))
            try game.upsert(Entity(id: "bell", position: D3(-1, 0, 0), scale: V3(0.02, 1, 1), body: Body(kind: .trigger)))
            try game.upsert(Entity(id: "crate", position: .zero, body: Body(restitution: 0)))
            try install([gate("door"), position("door", D3(-2, 0, 0), D3(1, 0, 0), ticks: 1)], in: game)
            game.step()
            let touch = try XCTUnwrap(game.contacts.first { !$0.trigger })
            XCTAssertGreaterThan(touch.impulse, 0)
            XCTAssertGreaterThan(try XCTUnwrap(game.entities["crate"]).velocity.x, 0)
            XCTAssertGreaterThan(try XCTUnwrap(game.entities["crate"]).position.x, 1)
            let trigger = try XCTUnwrap(game.contacts.first { $0.trigger && [$0.a, $0.b].contains("door") })
            XCTAssertEqual(trigger.impulse, 0)
            XCTAssertEqual(game.worldEntity("door")?.position, D3(1, 0, 0))
            XCTAssertEqual(game.presentedEntity("door")?.position, game.worldEntity("door")?.position)
            game.step()
            XCTAssertFalse(game.contacts.contains { $0.trigger })
        }
    }

    func testElevatorCarriesPlayerAndPassiveFixtureInLoop() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "lift", position: .zero, scale: V3(4, 1, 4), body: Body(kind: .kinematic)))
        try game.upsert(Entity(id: "rail", position: D3(0.4, 1, 0), scale: V3(0.04, 1, 0.8), parent: "lift", solid: true))
        game.setView(.thirdPerson, at: D3(0, 0.5, 0))
        _ = game.collisionIndex
        try game.setLoop(SceneLoop(duration: 120, tracks: [
            gate("lift"), position("lift", .zero, D3(3, 5, 0), ticks: 90)
        ]), named: "elevator")
        game.step(ticks: 90)
        XCTAssertEqual(game.player?.supportID, "lift")
        XCTAssertLessThan((try XCTUnwrap(game.player).feet - D3(3, 5.5, 0)).norm, 0.002)
        XCTAssertEqual(game.castSegment(from: D3(4.6, 7, 0), to: D3(4.6, 5.6, 0))?.id, "rail")
        XCTAssertEqual(game.worldEntity("rail")?.position, game.presentedEntity("rail")?.position)
    }

    func testHingedParentWorldSweepSamplesTheArcAtSubsteps() throws {
        let game = Game(terrain: false)
        game.physics = WorldPhysics(gravity: 0, substeps: 8)
        try game.upsert(Entity(id: "hinge", position: D3(5, 0, 0), scale: V3(2, 1, 2)))
        try game.upsert(Entity(id: "arm", position: .zero, parent: "hinge"))
        try game.upsert(Entity(id: "tip", position: D3(1, 0, 0), scale: V3(repeating: 0.12), parent: "arm",
                               body: Body(kind: .trigger)))
        let angle = Double.pi / 2
        let yaw = PropertyTrack(target: .entity("arm"), path: "yaw", keys: [(0, [0]), (1, [angle])], interpolation: .linear)
        let diagonal = sqrt(2.0)
        try game.upsert(Entity(id: "eye", position: D3(5 + diagonal, 0, diagonal), scale: V3(repeating: 0.2), solid: true))
        try install([gate("arm"), yaw], in: game)
        game.step()
        let end = try XCTUnwrap(game.worldEntity("tip"))
        XCTAssertEqual(end.position.x, 5, accuracy: 1e-5)
        XCTAssertEqual(end.position.z, 2, accuracy: 1e-5)
        XCTAssertEqual(end.position, game.presentedEntity("tip")?.position)
        XCTAssertTrue(game.contacts.contains { $0.trigger && Set([$0.a, $0.b]) == ["tip", "eye"] })
        let sweep = try XCTUnwrap(game.physicsWorld.keyedSweeps["tip"])
        XCTAssertEqual(sweep.count, 9)
        XCTAssertEqual(sweep[4].position.x, 5 + diagonal, accuracy: 1e-5)
        XCTAssertEqual(sweep[4].position.z, diagonal, accuracy: 1e-5)
        XCTAssertEqual(game.mechanisms.prescribed["tip"]?.angular.y ?? 0, -angle * 60, accuracy: 0.001)
    }

    func testReplaySaveAndForkAcrossTheReleaseBoundary() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "ball", position: .zero, body: Body(gravity: 0)))
        try game.setLoop(SceneLoop(duration: 30, tracks: [
            gate("ball", [(0, [1]), (4, [0])]), position("ball", .zero, D3(1, 0, 0), ticks: 4)
        ]), named: "serve")
        try game.playReplay(GameReplay(duration: 10, keys: [.init(tick: 0, move: V3(1, 0, 0))]))
        game.step(ticks: 3)
        let saved = Game(terrain: false)
        try saved.load(game.save())
        let fork = try game.fork()
        game.step()
        fork.step()
        saved.step()
        let released = Game(terrain: false)
        try released.load(game.save())
        game.step(ticks: 6)
        for copy in [fork, saved, released] {
            for _ in 0..<6 { copy.step() }
            XCTAssertEqual(copy.entities, game.entities)
            XCTAssertEqual(copy.tick, game.tick)
            XCTAssertEqual(copy.replay, game.replay)
        }
        XCTAssertEqual(try XCTUnwrap(game.entities["ball"]).position.x, 2.5, accuracy: 1e-6)
    }

    func testSeekDoesNotLaunchAndPauseHoldsTheSolver() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "ball", position: .zero, body: Body(gravity: 0)))
        try install([gate("ball"), position("ball", .zero, D3(60, 0, 0), ticks: 60)], in: game)
        try game.seekCutscene(to: 45)
        game.pauseCutscene()
        game.step(ticks: 8)
        XCTAssertEqual(game.tick, 0)
        XCTAssertEqual(game.worldEntity("ball")?.position.x, 45)
        XCTAssertEqual(game.worldEntity("ball")?.velocity, .zero)
        game.pauseCutscene(false)
        game.step()
        game.stopCutscene()
        game.step()
        XCTAssertEqual(try XCTUnwrap(game.entities["ball"]).position.x, 47, accuracy: 1e-6)
    }

    func testOptInDoesNotBypassTransformOrHierarchyValidation() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "handle", position: .zero))
        try game.upsert(Entity(id: "fixture", position: .zero, parent: "handle", solid: true))
        let move = position("handle", .zero, D3(1, 0, 0), ticks: 1)
        XCTAssertThrowsError(try game.setLoop(SceneLoop(duration: 3, tracks: [move]), named: "door"))
        XCTAssertThrowsError(try game.setLoop(SceneLoop(duration: 3, tracks: [move, gate("fixture")]), named: "door"))
        var scale = move
        scale.path = "scale"
        scale.channels = [Curve](repeating: Curve(constant: 1), count: 3)
        XCTAssertThrowsError(try game.setLoop(SceneLoop(duration: 3, tracks: [scale, gate("handle")]), named: "door"))
        XCTAssertThrowsError(try game.setLoop(SceneLoop(duration: 3, tracks: [move, gate("handle", [(0.5, [1])])]), named: "door"))
        try game.setLoop(SceneLoop(duration: 3, tracks: [move, gate("handle")]), named: "door")
        XCTAssertThrowsError(try game.setLoop(SceneLoop(duration: 3, tracks: [move]), named: "door"))
        try game.upsert(Entity(id: "second", position: .zero, parent: "handle", body: Body(kind: .trigger)))
        game.step()
        XCTAssertEqual(game.worldEntity("second")?.position, D3(1, 0, 0))
        XCTAssertTrue(game.isKeyframed("handle"))
    }
}
