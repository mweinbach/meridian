import XCTest
@testable import Meridian

/// Regression tests for `PhysicsChange.carried`: sustained contacts that were
/// already touching at the start of the slice (under each body's own inward
/// normal drive), close slower than `PhysicsConstraint.blowSpeed`, and still
/// leave closing speed past `slop / Game.timeStep` (or `slop / duration` on a
/// flat face patch with a centroid `meanSupport` row) after the velocity solve
/// keep their solved warm-start load, breaking the cold-start trap on
/// `ragdolls` at `wedged` without perturbing converged/gap-crossing hits or
/// ratcheting rocking face-face stacks.
final class CarriedLoadTests: XCTestCase {
    private static let dt = Game.timeStep / Double(WorldPhysics().substeps)

    private func solvedRow(closing: Double, depth: Double = 0.00005, tangent: Double = 0.1,
                           warm: ContactLoad? = nil, dynamicOther: Bool = false,
                           face: Bool = false) -> PhysicsConstraint {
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
                                    duration: Self.dt, shapes: 1, warm: warm, face: face)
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

        // On a flat face patch (with a centroid `meanSupport` row across 3+ corners),
        // require closing speed past `slop / duration` (0.0024 m/s at 4 substeps)
        // rather than `slop / Game.timeStep` (0.0006 m/s), so sub-slop-per-slice
        // residuals neither raise a rocking corner nor lock in a cold re-impact spike.
        let faceCold = solvedRow(closing: 0.05, face: true)
        let faceWarm = solvedRow(closing: 0.05, warm: small, face: true)
        let strongResidual = RigidMotion(linear: D3(0, -0.003, 0))
        XCTAssertNil(faceCold.load(over: Self.dt, sustained: true, a: residual, carry: true), "0.002 < slop / dt on a face patch")
        XCTAssertEqual(faceWarm.load(over: Self.dt, sustained: true, a: residual, carry: true), small)
        XCTAssertNotNil(faceCold.load(over: Self.dt, sustained: true, a: strongResidual, carry: true), "0.003 > slop / dt still carries")
        XCTAssertEqual(try XCTUnwrap(faceWarm.load(over: Self.dt, sustained: true, a: strongResidual, carry: true)).normal,
                       faceWarm.impulse / Self.dt, accuracy: 1e-9)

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

        try skipUnlessRecordedHere()
        // Leave `stacked` and `paired` out too: box-box reference-face hysteresis
        // now settles k=298 at tick 158 on its own, and `paired` likewise clears
        // the legacy crawl before tick 1,000.
        let wedgedBeforeStacked: Set<PhysicsChange> = [.shared, .meshCorners, .stacked, .paired]
        let crawling = try ragdolls(k: 298, without: wedgedBeforeStacked.union([.carried]))
        XCTAssertNil(restTick(of: crawling, limit: 1000), "k=298 should still be crawling at tick 1,000 without carried")
        let recovered = try crawling.fork()
        recovered.physicsWorld.changes = PhysicsChanges(without: wedgedBeforeStacked)
        XCTAssertNotNil(restTick(of: recovered, limit: 100), "enabling carried mid-crawl should settle k=298")
        XCTAssertNil(restTick(of: crawling, limit: 100), "leaving carried off should keep k=298 crawling")

        let crawl328 = try ragdolls(k: 328, without: wedgedBeforeStacked.union([.carried]))
        XCTAssertNil(restTick(of: crawl328, limit: 1000), "k=328 should still be awake at tick 1,000 without carried")
        let rec328 = try crawl328.fork()
        rec328.physicsWorld.changes = PhysicsChanges(without: wedgedBeforeStacked)
        XCTAssertNotNil(restTick(of: rec328, limit: 150), "enabling carried mid-crawl should settle k=328")
        XCTAssertNil(restTick(of: crawl328, limit: 150), "leaving carried off should keep k=328 awake")
    }

    /// A yawed stack of four hull crates topped by an off-centre hull wedge
    /// (from `ColliderDynamicsTests.testStacksOfRoundAndHullShapesStayUp`) has
    /// flat 5–9 row face patches. Before raising the face-patch residual gate
    /// to `slop / duration`, `carried` ratcheted `crate0-floor` corner loads
    /// and carried the cold re-impact spike on `crate0-crate1`, keeping the
    /// tower creeping past tick 600 on 100/100 gravity perturbations at 4 substeps.
    func testYawedHullStackSleepsWithoutRatcheting() throws {
        let wedge = prismMesh([(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5)])
        let base = Game(terrain: false)
        base.register(mesh: wedge, as: "wedge")
        try base.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        for i in 0..<4 {
            try base.upsert(Entity(id: "crate\(i)", position: D3(3, 0.3 + 0.6 * Double(i), 0),
                                   scale: V3(0.9, 0.6, 0.9), yaw: Float(i) * 0.4,
                                   body: Body(restitution: 0, shape: .hull)))
        }
        try base.upsert(Entity(id: "wedge", mesh: "wedge", position: D3(3, 2.8, 0),
                               scale: V3(0.8, 0.8, 0.8), body: Body(restitution: 0, shape: .hull)))
        let start = base.entities
        let cases: [(substeps: Int, k: Int)] = (0..<20).map { (4, $0) } + [(8, 0)]
        for (substeps, k) in cases {
            let game = try base.fork()
            var physics = WorldPhysics()
            physics.substeps = substeps
            physics.gravity = WorldPhysics.standardGravity * (1 + Double(k) * 1e-6)
            game.physics = physics
            let rest = restTick(of: game, limit: 600)
            XCTAssertNotNil(rest, "hull stack should sleep at substeps=\(substeps) k=\(k)")
            for id in ["crate0", "crate1", "crate2", "crate3", "wedge"] {
                let now = try XCTUnwrap(game.entities[id])
                let before = try XCTUnwrap(start[id])
                XCTAssertLessThan((now.position - before.position).norm, 0.02, "\(id) substeps=\(substeps) k=\(k)")
                XCTAssertLessThan(now.velocity.norm, 0.002, "\(id) substeps=\(substeps) k=\(k)")
            }
        }
        // Matches `without: [.carried]` exactly on the solo stack at default substeps.
        let withCarried = try base.fork(), withoutCarried = try base.fork()
        withoutCarried.physicsWorld.changes = PhysicsChanges(without: [.carried])
        XCTAssertEqual(restTick(of: withCarried, limit: 600), restTick(of: withoutCarried, limit: 600))
    }
}
