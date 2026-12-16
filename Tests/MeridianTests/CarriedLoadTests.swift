import XCTest
@testable import Meridian

/// Regression tests for `PhysicsChange.carried`: sustained contacts that were
/// already touching at the start of the slice (under each body's own inward
/// normal drive), close slower than `PhysicsConstraint.blowSpeed`, and still
/// leave closing speed past `slop / Game.timeStep` after the velocity solve
/// keep their solved warm-start load, breaking the cold-start trap on
/// `ragdolls` at `wedged` without perturbing converged or gap-crossing hits.
final class CarriedLoadTests: XCTestCase {
    private static let dt = Game.timeStep / Double(WorldPhysics().substeps)

    private func solvedRow(closing: Double, depth: Double = 0.00005, tangent: Double = 0.1,
                           warm: ContactLoad? = nil, dynamicOther: Bool = false) -> PhysicsConstraint {
        let g = RigidMotion(linear: D3(0, -WorldPhysics.standardGravity * Self.dt, 0))
        var other = dynamicOther
            ? RigidBody(Entity(id: "other", position: D3(0, -0.5, 0), body: Body(mass: 10, restitution: 0, friction: 0.5)))
            : RigidBody(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(10, 1, 10), solid: true))
        if dynamicOther { other.external = g }
        var box = RigidBody(Entity(id: "box", position: D3(0, 0.5, 0), body: Body(mass: 2, restitution: 0, friction: 0.5)))
        box.motion = RigidMotion(linear: D3(tangent, -closing, 0))
        box.external = g
        let hit = PhysicsHit(normal: D3(0, 1, 0), arm: D3(0, -0.5, 0), depth: depth, feature: 2001)
        let surface = ContactSurface(pair: nil, water: nil, wetness: 0, rollingRadius: 0, rollingLimit: 0)
        var row = PhysicsConstraint(1, dynamicOther ? 2 : 0, report: 0, a: box, b: other, hit: hit, point: .zero,
                                    surface: surface, localA: V3(0, -0.5, 0), localB: dynamicOther ? V3(0, 0.5, 0) : nil,
                                    duration: Self.dt, shapes: 1, warm: warm)
        var a = box.motion, b = other.motion
        _ = row.solve(&a, &b)
        return row
    }

    func testSustainedUnconvergedContactKeepsItsLoadWithCarried() throws {
        let residual = RigidMotion(linear: D3(0, -0.002, 0))
        let tinyResidual = RigidMotion(linear: D3(0, -0.0002, 0))

        // Already touching (0.05 mm overlap), closing slightly faster than one
        // substep of gravity (~0.0415 m/s), and still closing faster than
        // slop / Game.timeStep (0.0006 m/s) after the velocity solve — as when
        // an unconverged cold start leaves a residual closing speed under a joint.
        let slow = solvedRow(closing: 0.05)
        XCTAssertNil(slow.load(over: Self.dt, sustained: true, a: residual, carry: false))
        XCTAssertNil(slow.load(over: Self.dt, sustained: false, a: residual, carry: true), "short CCD slices never raise a load")
        XCTAssertNil(slow.load(over: Self.dt, sustained: true, a: RigidMotion(), carry: true), "converged contacts stay on the steady rule")
        XCTAssertNil(slow.load(over: Self.dt, sustained: true, a: tinyResidual, carry: true), "sub-noise residual does not trigger carry")
        let kept = try XCTUnwrap(slow.load(over: Self.dt, sustained: true, a: residual, carry: true))
        XCTAssertEqual(kept.feature, 2001)
        XCTAssertEqual(kept.normal, slow.impulse / Self.dt, accuracy: 1e-9)
        XCTAssertGreaterThan(kept.normal, 20)
        XCTAssertGreaterThan(kept.friction.norm, 0, "friction is carried with the normal load")

        // A smaller cached load is raised only when `carried` is on and residual remains.
        let small = ContactLoad(feature: 2001, normal: 1)
        let rising = solvedRow(closing: 0.05, warm: small)
        XCTAssertEqual(rising.load(over: Self.dt, sustained: true, a: residual, carry: false), small)
        XCTAssertEqual(rising.load(over: Self.dt, sustained: true, a: tinyResidual, carry: true), small)
        let raised = try XCTUnwrap(rising.load(over: Self.dt, sustained: true, a: residual, carry: true))
        XCTAssertEqual(raised.normal, rising.impulse / Self.dt, accuracy: 1e-9)

        // Two dynamic bodies in equal gravity have cancelled `bias = 0`, yet
        // keep the floor-like start-of-slice clearance from their own drive.
        let pair = solvedRow(closing: 0.03, depth: 0, dynamicOther: true)
        XCTAssertNil(pair.load(over: Self.dt, sustained: true, a: residual, carry: false))
        XCTAssertNotNil(pair.load(over: Self.dt, sustained: true, a: residual, carry: true))

        // A landing across a gap (e.g. a 1 cm drop at 0.443 m/s with zero overlap)
        // was not touching at the start of the slice and is not carried, even if
        // the velocity solve leaves a residual.
        let drop = solvedRow(closing: 0.443, depth: 0)
        XCTAssertNil(drop.load(over: Self.dt, sustained: true, a: residual, carry: true))

        // Real blows (at or above `blowSpeed`) still cannot create or raise a load,
        // even when deeply overlapping, though they may lower an oversized one.
        for speed in [PhysicsConstraint.blowSpeed, 0.6] {
            XCTAssertNil(solvedRow(closing: speed, depth: 0.01).load(over: Self.dt, sustained: true, a: residual, carry: true))
            let hit = solvedRow(closing: speed, depth: 0.01, warm: small)
            XCTAssertEqual(hit.load(over: Self.dt, sustained: true, a: residual, carry: true), small)
        }
        let oversized = ContactLoad(feature: 2001, normal: 1e6)
        let lowered = solvedRow(closing: 0.6, depth: 0.01, warm: oversized)
        let trimmed = try XCTUnwrap(lowered.load(over: Self.dt, sustained: true, a: residual, carry: true))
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
    /// both sleep quickly from tick 0, and enabling `carried` at tick 1,000
    /// puts both to sleep while the forks left without it remain awake.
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

        let crawl328 = try ragdolls(k: 328, without: wedged.union([.carried]))
        XCTAssertNil(restTick(of: crawl328, limit: 1000), "k=328 should still be awake at tick 1,000 without carried")
        let rec328 = try crawl328.fork()
        rec328.physicsWorld.changes = PhysicsChanges(without: wedged)
        XCTAssertNotNil(restTick(of: rec328, limit: 150), "enabling carried mid-crawl should settle k=328")
        XCTAssertNil(restTick(of: crawl328, limit: 150), "leaving carried off should keep k=328 awake")
    }
}
