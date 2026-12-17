import XCTest
@testable import Meridian

/// Friction against rolling and against spinning in place: a ball stops in
/// the distance its coefficient gives, a spinning one slows at the rate its
/// coefficient gives, and a slope holds a ball below the rolling angle.
final class TurningFrictionTests: XCTestCase {
    static let radius = 0.25, gravity = 9.81

    /// A 20 kg ball on a floor tilted by `slope` radians about Z. The floor
    /// wears a stone with the given coefficients, or plain stone with none.
    static func scene(rolling: Double? = nil, spin: Double? = nil, slope: Double = 0, velocity: D3 = .zero,
                      spinning: V3 = .zero, without: Set<PhysicsChange> = []) throws -> Game {
        let game = Game(terrain: false)
        game.physicsWorld.changes = PhysicsChanges(without: without)
        let up = D3(sin(slope), cos(slope), 0)
        var floor = Entity(id: "floor", position: up * -0.5, scale: V3(400, 1, 400), solid: true)
        floor.rotation = Quaternion(axis: D3(0, 0, 1), angle: -slope)
        if rolling != nil || spin != nil {
            var felt = PhysicalMaterial.preset(.stone)
            felt.rolling = rolling
            felt.spin = spin
            try game.setPhysicalMaterial(felt, named: "felt")
            floor.physicalMaterial = "felt"
        }
        try game.upsert(floor)
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: up * radius, scale: V3(repeating: Float(2 * radius)),
                               velocity: velocity, body: Body(mass: 20, restitution: 0, angularVelocity: spinning,
                                                              shape: .sphere)))
        return game
    }

    /// Ticks until the whole scene sleeps, at most `limit`.
    static func settle(_ game: Game, limit: Int) -> Int {
        var tick = 0
        while tick < limit, !game.physicsSleeping {
            game.step()
            tick += 1
        }
        return tick
    }

    func testARollingBallStopsInTheDistanceItsCoefficientGives() throws {
        for coefficient in [0.02, 0.05] {
            // Rolling without slipping at 2 m/s. The drag is the coefficient
            // times the weight, and a solid ball carries 7/5 of its mass in
            // rolling, so it stops in 7 v² / (10 c g).
            let game = try Self.scene(rolling: coefficient, velocity: D3(2, 0, 0), spinning: V3(0, 0, -8))
            let ticks = Self.settle(game, limit: 1200)
            let travelled = game.entities["ball"]!.position.x, expected = 7 * 4 / (10 * coefficient * Self.gravity)
            XCTAssertLessThan(ticks, 1200, "rolling \(coefficient): the ball never came to rest")
            XCTAssertEqual(travelled, expected, accuracy: expected * 0.02, "rolling \(coefficient)")
        }
    }

    func testASpinningBallSlowsAtTheRateItsSpinCoefficientGives() throws {
        for coefficient in [0.01, 0.05] {
            // The moment is the coefficient times the load times the radius,
            // against 2/5 m r² of inertia: 2.5 c g / r each second.
            let game = try Self.scene(spin: coefficient, spinning: V3(0, 10, 0))
            let expected = 10 / (2.5 * coefficient * Self.gravity / Self.radius) * 60
            var still = -1
            for tick in 1...900 where still < 0 {
                game.step()
                if abs(game.entities["ball"]!.body!.angularVelocity!.y) < 1e-3 { still = tick }
            }
            XCTAssertEqual(Double(still), expected, accuracy: expected * 0.03 + 1, "spin \(coefficient)")
            XCTAssertLessThan(game.entities["ball"]!.position.norm - Self.radius, 1e-3, "spin \(coefficient): the ball wandered")
        }
    }

    func testABallOnPlainStoneStopsSpinning() throws {
        let game = try Self.scene(spinning: V3(0, 10, 0))
        let ticks = Self.settle(game, limit: 900)
        XCTAssertLessThan(ticks, 900, "a ball spinning in place on stone never stopped")
        XCTAssertEqual(game.entities["ball"]!.body!.angularVelocity!.y, 0, accuracy: 1e-6)
    }

    func testASlopeHoldsABallBelowItsRollingAngleAndNotAbove() throws {
        // Just above the angle a ball gathers speed at (tangent - c) g 5/7,
        // and the rest rule puts to sleep what gathers less than a twentieth
        // of a metre per second squared: 0.007 of tangent. Before the
        // resistance was taken from the travel it gave way while the ball
        // started, and 0.055 was enough to get away.
        for (tangent, holds, without) in [(0.03, true, []), (0.045, true, []), (0.06, false, []), (0.08, false, []),
                                          (0.045, true, [.rollingLoad]), (0.055, false, [.rollingLoad])]
                as [(Double, Bool, Set<PhysicsChange>)] {
            let slope = atan(tangent)
            let game = try Self.scene(rolling: 0.05, slope: slope, without: without)
            game.step(ticks: 480)
            let moved = (game.entities["ball"]!.position - D3(sin(slope), cos(slope), 0) * Self.radius).norm
            if holds {
                XCTAssertLessThan(moved, 0.002, "tangent \(tangent): the ball crept \(moved) m")
                XCTAssertTrue(game.physicsSleeping, "tangent \(tangent): the ball never slept")
            } else {
                XCTAssertGreaterThan(moved, 0.5, "tangent \(tangent): the ball stayed put")
            }
        }
    }

    func testLeavingTheChangeOutRollsAndSpinsAsBefore() throws {
        // The coefficients are ignored, and only the derived rolling loss acts.
        let rolling = try Self.scene(rolling: 0.05, velocity: D3(2, 0, 0), spinning: V3(0, 0, -8), without: [.spin])
        rolling.step(ticks: 600)
        XCTAssertGreaterThan(rolling.entities["ball"]!.velocity.x, 1.85)
        let spinning = try Self.scene(spin: 0.05, spinning: V3(0, 10, 0), without: [.spin])
        spinning.step(ticks: 600)
        XCTAssertEqual(spinning.entities["ball"]!.body!.angularVelocity!.y, 10, accuracy: 1e-4)
    }

    func testTheCoefficientsAreSavedOnlyWhenSet() throws {
        let plain = Game(terrain: false)
        try plain.setPhysicalMaterial(PhysicalMaterial.preset(.stone), named: "slab")
        XCTAssertFalse(String(decoding: try plain.save(), as: UTF8.self).contains("\"rolling\""))
        XCTAssertFalse(String(decoding: try plain.save(), as: UTF8.self).contains("\"spin\""))

        let game = try Self.scene(rolling: 0.05, spin: 0.02)
        let saved = try game.save()
        XCTAssertTrue(String(decoding: saved, as: UTF8.self).contains("\"rolling\""))
        let loaded = Game(terrain: false)
        try loaded.load(saved)
        XCTAssertEqual(loaded.physicalMaterials["felt"]?.rolling, 0.05)
        XCTAssertEqual(loaded.physicalMaterials["felt"]?.spin, 0.02)

        var steep = PhysicalMaterial.preset(.stone)
        steep.rolling = 1.5
        XCTAssertThrowsError(try game.setPhysicalMaterial(steep, named: "steep"))
        steep.rolling = nil
        steep.spin = -0.1
        XCTAssertThrowsError(try game.setPhysicalMaterial(steep, named: "steep"))
    }

    func testTheLargerOfTwoMaterialsCoefficientsDecides() {
        var felt = PhysicalMaterial.preset(.stone), baize = PhysicalMaterial.preset(.wood)
        XCTAssertNil(ContactMaterial(felt, baize).rolling)
        felt.rolling = 0.02
        XCTAssertEqual(ContactMaterial(felt, baize).rolling, 0.02)
        baize.rolling = 0.06
        baize.spin = 0.01
        XCTAssertEqual(ContactMaterial(felt, baize).rolling, 0.06)
        XCTAssertEqual(ContactMaterial(baize, felt).spin, 0.01)
    }

    func testRollingAndSpinningReplayExactlyAcrossThreadsAForkAndAReload() throws {
        func scene(threads: Int) throws -> Game {
            let game = try Self.scene(rolling: 0.05, spin: 0.03, slope: atan(0.08), velocity: D3(0.5, 0, 0.3),
                                      spinning: V3(0, 6, 0))
            for n in 0..<6 {
                try game.upsert(Entity(id: "roller\(n)", mesh: n % 2 == 0 ? "sphere" : "cube",
                                       position: D3(1 + Double(n) * 0.7, 0.4 + Double(n) * 0.05, Double(n % 3) - 1),
                                       scale: V3(repeating: 0.4), velocity: D3(0, 0, 0.4),
                                       body: Body(mass: 4, angularVelocity: V3(0, 4, Float(n)),
                                                  shape: n % 2 == 0 ? .sphere : .cylinder)))
            }
            game.physicsThreads = threads
            return game
        }
        let first = try scene(threads: 1), again = try scene(threads: 1), threaded = try scene(threads: 4)
        for game in [first, again, threaded] { game.step(ticks: 30) }
        let fork = try first.fork()
        let reloaded = Game(terrain: false)
        try reloaded.load(try first.save())
        for game in [first, again, threaded, fork, reloaded] { game.step(ticks: 90) }
        let saved = try first.save()
        XCTAssertEqual(try again.save(), saved, "a second run differs")
        XCTAssertEqual(try fork.save(), saved, "a fork differs")
        XCTAssertEqual(try reloaded.save(), saved, "a reloaded game differs")
        XCTAssertEqual(try threaded.save(), saved, "four threads differ from one")
    }

    /// The `rollers` benchmark: forty balls, capsules and cylinders sent
    /// rolling and spinning on cloths that resist both, and on two ramps.
    func testEveryRollerOfTheBenchmarkComesToRest() throws {
        try skipUnlessRecordedHere()
        let rollers = try PhysicsBenchmark.rollers.run(ticks: 1500, timed: false)
        XCTAssertEqual(rollers.restTick, 1346)
        XCTAssertEqual(rollers.sleeping, 40)
        XCTAssertEqual(rollers.checksum, "ef739ea9619a518")
        // Without `rolled` and `downslope` it rests one tick later at the same final bytes.
        let beforeRolled = try PhysicsBenchmark.rollers.run(ticks: 1500, timed: false, without: [.rolled, .downslope])
        XCTAssertEqual(beforeRolled.restTick, 1347)
        XCTAssertEqual(beforeRolled.checksum, "ef739ea9619a518")
        // Without the load in the patch they roll as they did.
        let unloaded = try PhysicsBenchmark.rollers.run(ticks: 1500, timed: false, without: [.rollingLoad, .rolled, .downslope])
        XCTAssertEqual(unloaded.restTick, 1347)
        XCTAssertEqual(unloaded.checksum, "db2d45f8e6e969f0")
        // Left out, most of them are still going when the run ends.
        let before = try PhysicsBenchmark.rollers.run(ticks: 1500, timed: false, without: [.spin])
        XCTAssertNil(before.restTick)
        XCTAssertGreaterThan(before.moving, 20)
    }
}
