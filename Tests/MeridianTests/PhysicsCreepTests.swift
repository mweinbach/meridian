import XCTest
@testable import Meridian

/// A body that friction holds must stay where it is, a heap must come to
/// rest, and neither may be bought by freezing something that is falling.
final class PhysicsCreepTests: XCTestCase {
    /// Two boxes, one on the other, on a ramp too shallow for them to slide.
    private func stackOnRamp(tilt: Double) throws -> Game {
        let game = Game(terrain: false)
        var ramp = Entity(id: "ramp", position: .zero, scale: V3(60, 1, 12), solid: true)
        ramp.roll = Float(-tilt)
        try game.upsert(ramp)
        let up = D3(sin(tilt), cos(tilt), 0)
        for (id, height) in [("lower", 1.001), ("upper", 2.002)] {
            var box = Entity(id: id, position: up * height, body: Body(restitution: 0))
            box.roll = Float(-tilt)
            try game.upsert(box)
        }
        return game
    }

    /// Distance each box moves in five seconds during which nothing may sleep.
    private func travel(_ game: Game) -> [String: Double] {
        game.step(ticks: 60)
        let start = game.entities
        for _ in 0..<300 {
            game.wakePhysics()
            game.step()
        }
        return ["lower", "upper"].reduce(into: [:]) { $0[$1] = (game.entities[$1]!.position - start[$1]!.position).norm }
    }

    func testBoxesHeldOnASlopeByFrictionStayPutWhileAwake() throws {
        for tilt in [0.1, 0.2, 0.35] {
            for (id, moved) in travel(try stackOnRamp(tilt: tilt)) {
                XCTAssertLessThan(moved, 0.0002, "\(id) at tilt \(tilt)")
            }
        }
    }

    func testWithoutTheHoldTheyCreepByTheFallOfEverySubstep() throws {
        // Each substep carries the box down by g dt², friction stops its
        // velocity, and only the part into the ramp is pushed back out.
        let tilt = 0.2, game = try stackOnRamp(tilt: tilt)
        game.physicsWorld.holds = false
        let dt = Game.timeStep / Double(game.physics.substeps)
        let expected = game.physics.gravity * dt * dt * sin(tilt) * Double(300 * game.physics.substeps)
        XCTAssertGreaterThan(expected, 0.03)
        for (id, moved) in travel(game) { XCTAssertEqual(moved, expected, accuracy: expected * 0.05, id) }
    }

    /// Mixed shapes dropped in a pen so that they heap against one another
    /// and the walls: most rest on slanted contacts that only friction holds.
    private func heap(_ count: Int) throws -> Game {
        let game = Game(seed: 3, terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        for (n, wall) in [D3(1.6, 1, 0), D3(-1.6, 1, 0), D3(0, 1, 1.6), D3(0, 1, -1.6)].enumerated() {
            try game.upsert(Entity(id: "wall\(n)", position: wall, scale: n < 2 ? V3(0.4, 2, 3.6) : V3(3.6, 2, 0.4), solid: true))
        }
        let shapes: [Body.Shape?] = [nil, .sphere, .capsule, .cylinder]
        for n in 0..<count {
            let x = PhysicsBenchmark.unit(n, 1) - 0.5, z = PhysicsBenchmark.unit(n, 2) - 0.5
            let size = Float(0.45 + 0.25 * PhysicsBenchmark.unit(n, 3))
            let shape = shapes[n % shapes.count]
            let scale = shape == .capsule || shape == .cylinder ? V3(size * 0.6, size * 0.6, size * 1.3) : V3(repeating: size)
            var body = Entity(id: n < 10 ? "b0\(n)" : "b\(n)", mesh: shape == .sphere ? "sphere" : "cube",
                              position: D3(x * 1.6, 0.8 + 0.7 * Double(n), z * 1.6), scale: scale,
                              body: Body(restitution: 0, shape: shape))
            body.yaw = Float(PhysicsBenchmark.unit(n, 4) * 3)
            body.pitch = Float(PhysicsBenchmark.unit(n, 5) * 3)
            try game.upsert(body)
        }
        return game
    }

    func testHeapOfMixedShapesComesToRestAndSleeps() throws {
        let game = try heap(28)
        var rested: Int?
        for tick in 0..<900 {
            game.step()
            if game.sleepingBodyCount == 28 {
                rested = tick
                break
            }
        }
        XCTAssertNotNil(rested, "\(game.sleepingBodyCount) of 28 asleep after fifteen seconds")
        // Asleep where they lay: nothing was caught in the air.
        for (id, entity) in game.entities where entity.body != nil {
            XCTAssertFalse(game.contacts.filter { $0.a == id || $0.b == id }.isEmpty, id)
        }
    }

    func testSlowlyTopplingBoxIsNotPutToSleep() throws {
        // A post two metres tall leaning just past the point of balance. For
        // its first half second it turns slower than the speed that counts
        // as quiet and moves less than the drift that counts as still.
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        let lean = atan(0.2) + 0.6 * Double.pi / 180
        var post = Entity(id: "post", position: D3(0, cos(lean) + 0.2 * sin(lean) + 0.0005, 0), scale: V3(0.4, 2, 0.4),
                          body: Body(restitution: 0))
        post.roll = Float(lean)
        try game.upsert(post)
        var slowTicks = 0, fell: Int?
        for tick in 0..<600 {
            game.step()
            let now = try XCTUnwrap(game.entities["post"])
            let turning = Double(length(now.body?.angularVelocity ?? .zero))
            if fell == nil, turning < 0.045 { slowTicks += 1 }
            if fell == nil, now.position.y < 0.25 { fell = tick }
            if fell == nil { XCTAssertEqual(game.sleepingBodyCount, 0, "asleep at tick \(tick), still \(now.position.y) m up") }
        }
        // It did spend the whole settling interval below the quiet speed.
        XCTAssertGreaterThan(slowTicks, PhysicsRest.interval)
        XCTAssertNotNil(fell)
        XCTAssertEqual(game.sleepingBodyCount, 1)
        XCTAssertEqual(try XCTUnwrap(game.entities["post"]).position.y, 0.2, accuracy: 0.01)
    }
}
