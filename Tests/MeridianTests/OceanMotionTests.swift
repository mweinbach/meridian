import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class OceanMotionTests: XCTestCase {
    private let sea = Ocean(height: 0, spray: 1, windSpeed: 8)
    private let move = Slide(target: "Wall", to: D3(0, 0, 1), duration: 60)
    private let camera = CameraKey(tick: 0, position: D3(0, 1, 3))

    private func stage(_ kinematic: Bool = true) throws -> Game {
        let game = Game(terrain: false)
        game.environment.ocean = sea
        game.camera = Camera(position: camera.position)
        try game.upsert(Entity(id: "Wall", position: D3(0, 0, -1), scale: V3(3, 2.5, 0.12),
                               body: kinematic ? Body(kind: .kinematic) : nil, surface: .stone))
        return game
    }

    private func obstacle(_ game: Game, _ id: String = "Wall") throws -> OceanObstacle {
        try XCTUnwrap(game.oceanObstacles(sea, eye: .zero, clock: game.poseClock).first { $0.id == id })
    }

    private func probe(_ game: Game) throws -> OceanSample {
        let z = try XCTUnwrap(game.presentedEntity("Wall")).position.z
        return try XCTUnwrap(game.oceanSample(x: 0.1875, z: z + 0.06, includeContact: true))
    }

    func testSweepMatchesDirectMotionWithoutLeakingIntoAuthoredVelocity() throws {
        let game = try stage()
        try game.slide(move)
        XCTAssertEqual(try obstacle(game).velocity, .zero)
        game.step(ticks: 29)
        let previous = try XCTUnwrap(game.entities["Wall"]).position
        game.step()
        var wall = try XCTUnwrap(game.entities["Wall"])
        XCTAssertEqual(wall.velocity, .zero)
        wall.velocity = (wall.position - previous) / Game.timeStep
        let control = try stage()
        try control.upsert(wall)
        let sample = try probe(game)
        XCTAssertEqual(try obstacle(game).velocity, V3(wall.velocity))
        XCTAssertEqual(sample, try probe(control))
        XCTAssertEqual(try XCTUnwrap(sample.contact).closingSpeed, 2.998889, accuracy: 0.00001)
        XCTAssertGreaterThan(sample.elevation, 0.13)
        let field = WaveField(sea, anchor: .zero, seconds: 0.5)
        let acoustic = try XCTUnwrap(OceanContact.sound([try obstacle(game)], field: field))
        XCTAssertEqual(acoustic.pressure, try XCTUnwrap(OceanContact.sound([try obstacle(control)], field: field)).pressure)
        XCTAssertEqual(game.tick, 30)
    }

    func testPausedStopReversalAndDeletionRefreshTheLiveChart() throws {
        let game = try stage()
        try game.slide(move)
        game.step(ticks: 30)
        let moving = try XCTUnwrap(game.scene().oceanContact)
        game.stopSlide("Wall")
        let stopped = try XCTUnwrap(game.scene().oceanContact)
        XCTAssertFalse(moving === stopped)
        XCTAssertNotEqual(moving.levels[0].pixels, stopped.levels[0].pixels)
        XCTAssertEqual(try probe(game).contact?.closingSpeed, 0)
        XCTAssertEqual(game.tick, 30)
        try game.slide(move)
        game.step(ticks: 4)
        let forward = try XCTUnwrap(game.scene().oceanContact)
        try game.slide(Slide(target: "Wall", to: D3(0, 0, -1), duration: 12))
        XCTAssertEqual(try obstacle(game).velocity, .zero)
        XCTAssertFalse(game.scene().oceanContact === forward)
        game.step()
        XCTAssertLessThan(try obstacle(game).velocity.z, 0)
        let wall = try XCTUnwrap(game.entities["Wall"])
        XCTAssertTrue(game.remove("Wall"))
        XCTAssertTrue(game.slides.isEmpty)
        XCTAssertNil(game.scene().oceanContact)
        try game.upsert(wall)
        XCTAssertEqual(try obstacle(game).velocity, .zero)
    }

    func testPauseSeekSaveAndCompletionKeepTheSlideOnWorldTime() throws {
        let game = try stage()
        try game.slide(move)
        game.step(ticks: 30)
        try game.setCutscene(Cutscene(duration: 120, cameras: [camera]), named: "Hold")
        try game.playCutscene("Hold")
        game.pauseCutscene()
        let sample = try probe(game)
        game.step(ticks: 90)
        try game.seekCutscene(to: 44)
        XCTAssertEqual(try probe(game), sample)
        let copy = Game(terrain: false)
        try copy.load(game.save())
        for state in [game, copy, try game.fork()] {
            XCTAssertEqual(try probe(state), sample)
            XCTAssertEqual(state.slides["Wall"]?.tick, 30)
            XCTAssertEqual(state.entities["Wall"]?.velocity, .zero)
            state.pauseCutscene(false)
            state.step(ticks: 30)
            XCTAssertNil(state.slides["Wall"])
            XCTAssertEqual(state.entities["Wall"]?.position, move.to)
            XCTAssertEqual(try obstacle(state).velocity, .zero)
            XCTAssertEqual(try probe(state).contact?.runUp, 0)
        }
    }

    func testAttachedMotionUsesRootTranslationOnceAndKeepsTheLeverArm() throws {
        let game = try stage()
        var wall = try XCTUnwrap(game.entities["Wall"])
        wall.spin = 0.8
        wall.yaw = 0.41
        try game.upsert(wall)
        try game.upsert(Entity(id: "Brace", position: D3(0.25, 0, 0), parent: "Wall"))
        try game.upsert(Entity(id: "Cap", position: D3(0, 0, 0.25), velocity: D3(0, 0, 0.4), parent: "Brace"))
        try game.slide(move)
        game.step(ticks: 29)
        let previous = try XCTUnwrap(game.entities["Wall"]).position
        game.step()
        let velocity = (try XCTUnwrap(game.entities["Wall"]).position - previous) / Game.timeStep
        let placed = try XCTUnwrap(game.worldEntity("Cap"))
        let motion = Physics.inheritedMotion(placed, in: game.entities)
        let cap = try obstacle(game, "Cap")
        XCTAssertEqual(cap.velocity, V3(motion.linear + velocity))
        XCTAssertEqual(cap.spin, V3(motion.angular))
        XCTAssertEqual(game.entities["Cap"]?.velocity, D3(0, 0, 0.4))
    }

    func testActorScrubUsesAdjacentSamplesAndNeverTurnsACutIntoASweep() throws {
        let game = try stage(false)
        var wall = try XCTUnwrap(game.entities["Wall"])
        wall.velocity = D3(0, 0, -0.48)
        try game.upsert(wall)
        let keys = [ActorKey(tick: 0, position: D3(0, 0, -3), interpolation: .cut),
                    ActorKey(tick: 10, position: D3(0, 0, -1)),
                    ActorKey(tick: 70, position: D3(0, 0, 1))]
        try game.setCutscene(Cutscene(duration: 90, cameras: [camera], actors: ["Wall": keys]), named: "Pass")
        try game.playCutscene("Pass")
        game.pauseCutscene()
        XCTAssertEqual(try obstacle(game).velocity, .zero)
        try game.seekCutscene(to: 40)
        let sample = try probe(game)
        XCTAssertEqual(try XCTUnwrap(sample.contact).closingSpeed, 2, accuracy: 0.00001)
        try game.seekCutscene(to: 10)
        XCTAssertEqual(try obstacle(game).velocity, .zero)
        try game.seekCutscene(to: 40)
        XCTAssertEqual(try probe(game), sample)
        let copy = Game()
        try copy.load(game.save())
        XCTAssertEqual(try probe(copy), sample)
        try game.setCutscene(Cutscene(duration: 30, cameras: [camera]), named: "Pass")
        XCTAssertEqual(try obstacle(game).velocity, V3(wall.velocity))
        XCTAssertEqual(game.entities["Wall"], wall)
        XCTAssertEqual(game.tick, 0)
    }

    func testHoldRetainsFreeSpinAndWrappedYawTakesTheShortArc() throws {
        let game = try stage(false)
        var wall = try XCTUnwrap(game.entities["Wall"])
        wall.spin = 0.7
        try game.upsert(wall)
        let keys = [ActorKey(tick: 0, position: .zero, interpolation: .cut),
                    ActorKey(tick: 12, position: D3(0, 0, 1), yaw: .pi - 0.05),
                    ActorKey(tick: 42, position: D3(0, 0, 1), yaw: -.pi + 0.05)]
        try game.setCutscene(Cutscene(duration: 60, cameras: [camera], actors: ["Wall": keys]), named: "Turn")
        try game.playCutscene("Turn", at: 7)
        XCTAssertEqual(try obstacle(game).spin.y, -0.7, accuracy: 0.00001)
        try game.seekCutscene(to: 12)
        XCTAssertEqual(try obstacle(game).velocity, .zero)
        XCTAssertEqual(try obstacle(game).spin, .zero)
        try game.seekCutscene(to: 27)
        XCTAssertEqual(try obstacle(game).spin.y, -0.2, accuracy: 0.00005)
    }

    func testStagedChildAndGrandchildComposeWithASlidingRoot() throws {
        let game = try stage()
        try game.upsert(Entity(id: "Rail", position: .zero, velocity: D3(0, 0, -4), parent: "Wall"))
        try game.upsert(Entity(id: "Cap", position: D3(0.2, 0, 0), parent: "Rail"))
        let keys = [ActorKey(tick: 0, position: D3(-0.5, 0, 0), yaw: -0.25),
                    ActorKey(tick: 60, position: D3(0.5, 0, 0), yaw: 0.25)]
        try game.setCutscene(Cutscene(duration: 90, cameras: [camera], actors: ["Rail": keys]), named: "Move")
        try game.slide(move)
        try game.playCutscene("Move")
        game.step(ticks: 30)
        let rail = try obstacle(game, "Rail")
        let cap = try obstacle(game, "Cap")
        XCTAssertEqual(rail.velocity.x, 3, accuracy: 0.00002)
        XCTAssertEqual(rail.velocity.z, 2.998889, accuracy: 0.00001)
        XCTAssertEqual(rail.spin.y, -0.5, accuracy: 0.00001)
        XCTAssertEqual(cap.velocity.z, rail.velocity.z + 0.30, accuracy: 0.00002)
        XCTAssertEqual(try obstacle(game).velocity.x, 0)
    }
}
