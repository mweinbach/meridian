import XCTest
@testable import Meridian

/// Regression tests for `PhysicsChange.carried`: sustained contacts closing
/// slower than `PhysicsConstraint.blowSpeed` keep their solved warm-start load
/// even when the closing speed exceeds the pair's own driven `supportSpeed`,
/// breaking the cold-start trap on `ragdolls` at `wedged`.
final class CarriedLoadTests: XCTestCase {
    private static let dt = Game.timeStep / Double(WorldPhysics().substeps)

    private func solvedRow(closing: Double, tangent: Double = 0.1, warm: ContactLoad? = nil) -> PhysicsConstraint {
        let floor = RigidBody(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(10, 1, 10), solid: true))
        var box = RigidBody(Entity(id: "box", position: D3(0, 0.5, 0), body: Body(mass: 2, restitution: 0, friction: 0.5)))
        box.motion = RigidMotion(linear: D3(tangent, -closing, 0))
        box.external = RigidMotion(linear: D3(0, -WorldPhysics.standardGravity * Self.dt, 0))
        let hit = PhysicsHit(normal: D3(0, 1, 0), arm: D3(0, -0.5, 0), depth: 0, feature: 2001)
        let surface = ContactSurface(pair: nil, water: nil, wetness: 0, rollingRadius: 0, rollingLimit: 0)
        var row = PhysicsConstraint(1, 0, report: 0, a: box, b: floor, hit: hit, point: .zero, surface: surface,
                                    localA: V3(0, -0.5, 0), localB: nil, duration: Self.dt, shapes: 1, warm: warm)
        var a = box.motion, b = floor.motion
        _ = row.solve(&a, &b)
        return row
    }

    func testSustainedNonBlowContactKeepsItsLoadWithCarried() throws {
        // Closing slightly faster than one substep of gravity (~0.0415 m/s) yet
        // far slower than a blow (0.5 m/s), as when an unconverged cold start
        // leaves a small residual closing velocity under a joint load.
        let slow = solvedRow(closing: 0.05)
        XCTAssertNil(slow.load(over: Self.dt, sustained: true, carry: false))
        XCTAssertNil(slow.load(over: Self.dt, sustained: false, carry: true), "short CCD slices never raise a load")
        let kept = try XCTUnwrap(slow.load(over: Self.dt, sustained: true, carry: true))
        XCTAssertEqual(kept.feature, 2001)
        XCTAssertEqual(kept.normal, slow.impulse / Self.dt, accuracy: 1e-9)
        XCTAssertGreaterThan(kept.normal, 20)
        XCTAssertGreaterThan(kept.friction.norm, 0, "friction is carried with the normal load")

        // A smaller cached load is raised only when `carried` is on.
        let small = ContactLoad(feature: 2001, normal: 1)
        let rising = solvedRow(closing: 0.05, warm: small)
        XCTAssertEqual(rising.load(over: Self.dt, sustained: true, carry: false), small)
        let raised = try XCTUnwrap(rising.load(over: Self.dt, sustained: true, carry: true))
        XCTAssertEqual(raised.normal, rising.impulse / Self.dt, accuracy: 1e-9)

        // Real blows (at or above `blowSpeed`) still cannot create or raise a load,
        // though they may lower an oversized one.
        for speed in [PhysicsConstraint.blowSpeed, 0.6] {
            XCTAssertNil(solvedRow(closing: speed).load(over: Self.dt, sustained: true, carry: true))
            let hit = solvedRow(closing: speed, warm: small)
            XCTAssertEqual(hit.load(over: Self.dt, sustained: true, carry: true), small)
        }
        let oversized = ContactLoad(feature: 2001, normal: 1e6)
        let lowered = solvedRow(closing: 0.6, warm: oversized)
        let trimmed = try XCTUnwrap(lowered.load(over: Self.dt, sustained: true, carry: true))
        XCTAssertEqual(trimmed.normal, lowered.impulse / Self.dt, accuracy: 1e-9)
    }

    private func ragdolls(k: Int, without: Set<PhysicsChange>) throws -> Game {
        let (game, _) = try PhysicsBenchmark.ragdolls.build()
        var physics = WorldPhysics()
        physics.gravity = WorldPhysics.standardGravity * (1 + Double(k) * 1e-6)
        game.physics = physics
        game.physicsWorld.changes = PhysicsChanges(without: without)
        return game
    }

    private func restTick(of game: Game, limit: Int) -> Int? {
        for tick in 1...limit {
            game.step()
            if game.physicsSleeping { return tick }
        }
        return nil
    }

    /// At `wedged` (`without: [.shared, .meshCorners, .carried]`), `ragdolls` at
    /// `k = 298` and `k = 328` stay awake past tick 3,000; on `k = 298`, `doll4`
    /// creeps on its corners because `doll4.armR` keeps dropping its warm-start
    /// floor load while its shoulder joint stays warm-started. With `carried` on,
    /// both sleep quickly from tick 0, and enabling `carried` mid-crawl on `k = 298`
    /// puts the figure to sleep within one settling window.
    func testCrawlingRagdollsOnTheWedgedTrajectorySleepWithCarried() throws {
        let wedged: Set<PhysicsChange> = [.shared, .meshCorners]
        let fromZero298 = try restTick(of: ragdolls(k: 298, without: wedged), limit: 600)
        XCTAssertNotNil(fromZero298, "k=298 should sleep within 600 ticks with carried on")
        let fromZero328 = try restTick(of: ragdolls(k: 328, without: wedged), limit: 600)
        XCTAssertNotNil(fromZero328, "k=328 should sleep within 600 ticks with carried on")

        let crawling = try ragdolls(k: 298, without: wedged.union([.carried]))
        XCTAssertNil(restTick(of: crawling, limit: 1000), "k=298 should still be crawling at tick 1,000 without carried")
        let recovered = try crawling.fork()
        recovered.physicsWorld.changes = PhysicsChanges(without: wedged)
        XCTAssertNotNil(restTick(of: recovered, limit: 100), "enabling carried mid-crawl should settle k=298")
        XCTAssertNil(restTick(of: crawling, limit: 100), "leaving carried off should keep k=298 crawling")
    }
}
