import XCTest
@testable import Meridian

/// Regression tests for `PhysicsChange.stacked`: on flat face patches from
/// `ContactPatch.general` (`face == true` and `a.shape != nil || b.shape != nil`),
/// hovering rows (`depth < 0`, kept inside the clipping `margin`) that were
/// already touching at the start of the slice and close below `blowSpeed` get
/// the speculative velocity target `depth / duration` instead of `0`, so they
/// cannot catch a tilting face in mid-air and pry the touching corner off.
final class StackedContactsTests: XCTestCase {
    private static let dt = Game.timeStep

    private func hullAndFloor(restitution: Float = 0, box: Bool = false) throws -> (RigidBody, RigidBody) {
        let game = Game(terrain: false)
        let floor = Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(10, 1, 10), solid: true)
        let body = Entity(id: "body", position: D3(0, 0.5, 0),
                          body: Body(mass: 2, restitution: restitution, friction: 0.5, shape: box ? .box : .hull))
        try game.upsert(floor)
        try game.upsert(body)
        var a = game.rigidBody(try XCTUnwrap(game.entities["body"]))
        let b = game.rigidBody(try XCTUnwrap(game.entities["floor"]))
        XCTAssertEqual(a.shape != nil, !box)
        XCTAssertNil(b.shape)
        a.external = RigidMotion(linear: D3(0, -WorldPhysics.standardGravity * Self.dt, 0))
        return (a, b)
    }

    private func solveRow(closing: Double, depth: Double, duration: Double = dt, restitution: Float = 0,
                          box: Bool = false, face: Bool = true, stacked: Bool = true) throws -> (impulse: Double, after: Double) {
        let (body, b) = try hullAndFloor(restitution: restitution, box: box)
        var a = body
        a.motion = RigidMotion(linear: D3(0, -closing, 0))
        let hit = PhysicsHit(normal: D3(0, 1, 0), arm: D3(0, -0.5, 0), depth: depth, feature: 3001)
        let surface = ContactSurface(pair: nil, water: nil, wetness: 0, rollingRadius: 0, rollingLimit: 0)
        var row = PhysicsConstraint(1, 0, report: 0, a: a, b: b, hit: hit, point: .zero, surface: surface,
                                    localA: V3(0, -0.5, 0), localB: nil, duration: duration, shapes: 1,
                                    face: face, stacked: stacked)
        var ma = a.motion, mb = b.motion
        _ = row.solve(&ma, &mb)
        return (row.impulse, ma.velocity(at: hit.arm).y)
    }

    func testSpeculativeTargetAllowsHoveringGeneralFaceRowToClose() throws {
        // 0.2 mm gap at 1 substep (dt = 1/60 s): gap / dt = -0.012 m/s.
        // At 1 substep, carryClear is ~0.51 mm, so a slow-closing row at
        // 0.005 m/s was already touching at the start of the slice (`mayCarry`).
        let gap = -0.0002
        let slow = try solveRow(closing: 0.005, depth: gap, face: true, stacked: true)
        XCTAssertEqual(slow.impulse, 0, accuracy: 1e-12, "row inside its gap does not push in mid-air")
        XCTAssertEqual(slow.after, -0.005, accuracy: 1e-12)

        // Closing faster than gap / dt (-0.012 m/s) while still inside
        // slop + carryClear (~0.52 mm) is clamped to exactly close the gap.
        let faster = try solveRow(closing: 0.015, depth: gap, face: true, stacked: true)
        XCTAssertGreaterThan(faster.impulse, 0)
        XCTAssertEqual(faster.after, gap / Self.dt, accuracy: 1e-9)

        // Leaving `stacked` out blocks slow closing at 0 m/s.
        let off = try solveRow(closing: 0.005, depth: gap, face: true, stacked: false)
        XCTAssertGreaterThan(off.impulse, 0)
        XCTAssertEqual(off.after, 0, accuracy: 1e-9)

        // Touching or overlapping rows (`depth >= 0`), non-face patches, primitive
        // box-box pairs, and zero-length CCD slices keep the zero-gap target.
        XCTAssertEqual(try solveRow(closing: 0.005, depth: 0, face: true, stacked: true).after, 0, accuracy: 1e-9)
        XCTAssertEqual(try solveRow(closing: 0.005, depth: gap, face: false, stacked: true).after, 0, accuracy: 1e-9)
        XCTAssertEqual(try solveRow(closing: 0.005, depth: gap, box: true, face: true, stacked: true).after, 0, accuracy: 1e-9)
        let instant = try solveRow(closing: 0.005, depth: gap, duration: 0, face: true, stacked: true)
        XCTAssertEqual(instant.after, 0, accuracy: 1e-9)

        // Gap-crossing approaches (`!mayCarry`) and fast blows (`>= blowSpeed`)
        // stay untouched and preserve restitution.
        let crossGap = try solveRow(closing: 0.1, depth: gap, face: true, stacked: true)
        XCTAssertEqual(crossGap.after, 0, accuracy: 1e-9)
        let blow = try solveRow(closing: 2.0, depth: gap, restitution: 0.5, face: true, stacked: true)
        XCTAssertEqual(blow.after, 1.0, accuracy: 1e-9)
    }

    private func makeScene(full: Bool) throws -> Game {
        let wedge = prismMesh([(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5)])
        let game = Game(terrain: false)
        game.register(mesh: wedge, as: "wedge")
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        for i in 0..<4 {
            if full {
                try game.upsert(Entity(id: "can\(i)", position: D3(0, 0.4 + 0.8 * Double(i), 0), scale: V3(0.7, 0.8, 0.7),
                                       body: Body(restitution: 0, shape: .cylinder)))
            }
            try game.upsert(Entity(id: "crate\(i)", position: D3(3, 0.3 + 0.6 * Double(i), 0),
                                   scale: V3(0.9, 0.6, 0.9), yaw: Float(i) * 0.4,
                                   body: Body(restitution: 0, shape: .hull)))
        }
        try game.upsert(Entity(id: "wedge", mesh: "wedge", position: D3(3, 2.8, 0),
                               scale: V3(0.8, 0.8, 0.8), body: Body(restitution: 0, shape: .hull)))
        if full {
            for (i, z) in [-0.45, 0.45].enumerated() {
                try game.upsert(Entity(id: "log\(i)", position: D3(-3, 0.25, z), scale: V3(1.6, 0.5, 0.5),
                                       body: Body(restitution: 0, shape: .capsule, collider: ColliderSettings(axis: .x))))
            }
            try game.upsert(Entity(id: "plank", position: D3(-3, 0.6, 0), scale: V3(1.2, 0.2, 1.4), body: Body(restitution: 0)))
        }
        return game
    }

    private func restTick(of game: Game, limit: Int) -> Int? {
        for tick in 1...limit {
            game.step()
            if game.physicsSleeping { return tick }
        }
        return nil
    }

    /// Both the solo five-hull yawed tower and the full `ColliderDynamicsTests`
    /// scene stay up (drift < 0.02 m, speed < 0.002 m/s, tilt < 0.01) and sleep
    /// within 600 ticks at substeps 1, 2, 4 and 8 across 40 gravity perturbations.
    /// Leaving `stacked` out reproduces the prior 1- and 2-substep failures.
    func testYawedHullTowerStandsAndSleepsAcrossSubstepsAndGravities() throws {
        let soloBase = try makeScene(full: false)
        let fullBase = try makeScene(full: true)
        for (label, base) in [("solo", soloBase), ("full", fullBase)] {
            let start = base.entities
            let dynamic = start.keys.filter { start[$0]?.body != nil }
            for substeps in [1, 2, 4, 8] {
                for k in 0..<40 {
                    let game = try base.fork()
                    var physics = WorldPhysics()
                    physics.substeps = substeps
                    physics.gravity = WorldPhysics.standardGravity * (1 + Double(k) * 1e-6)
                    game.physics = physics
                    let rest = restTick(of: game, limit: 600)
                    XCTAssertNotNil(rest, "\(label) substeps=\(substeps) k=\(k) should sleep within 600 ticks")
                    for id in dynamic {
                        let now = try XCTUnwrap(game.entities[id])
                        let before = try XCTUnwrap(start[id])
                        let tag = "\(label) \(id) substeps=\(substeps) k=\(k)"
                        XCTAssertLessThan((now.position - before.position).norm, 0.02, tag)
                        XCTAssertLessThan(now.velocity.norm, 0.002, tag)
                        let tilt = abs((now.pitch ?? 0) - (before.pitch ?? 0)) + abs((now.roll ?? 0) - (before.roll ?? 0))
                        XCTAssertLessThan(tilt, 0.01, tag)
                    }
                }
            }
        }

        // Without `stacked` (and `paired`, whose non-mesh convex persistence skin
        // otherwise keeps `crate0–crate1` across its 0.0185 mm parting gap), the
        // full scene at 1 substep and solo tower at 2 substeps remain awake past
        // tick 600, and solo at 1 substep drifts ~0.096 m (rest 513).
        let beforeStacked: Set<PhysicsChange> = [.stacked, .paired]
        let wedgeStart = try XCTUnwrap(soloBase.entities["wedge"]).position
        let soloOff1 = try soloBase.fork()
        soloOff1.physics = WorldPhysics(substeps: 1)
        soloOff1.physicsWorld.changes = PhysicsChanges(without: beforeStacked)
        XCTAssertEqual(restTick(of: soloOff1, limit: 600), 513)
        let soloDrift1 = (try XCTUnwrap(soloOff1.entities["wedge"]).position - wedgeStart).norm
        XCTAssertGreaterThan(soloDrift1, 0.09)

        let fullOff1 = try fullBase.fork()
        fullOff1.physics = WorldPhysics(substeps: 1)
        fullOff1.physicsWorld.changes = PhysicsChanges(without: beforeStacked)
        XCTAssertNil(restTick(of: fullOff1, limit: 600))
        let fullDrift = (try XCTUnwrap(fullOff1.entities["wedge"]).position - wedgeStart).norm
        XCTAssertGreaterThan(fullDrift, 0.4)

        let soloOff2 = try soloBase.fork()
        soloOff2.physics = WorldPhysics(substeps: 2)
        soloOff2.physicsWorld.changes = PhysicsChanges(without: beforeStacked)
        XCTAssertNil(restTick(of: soloOff2, limit: 600))
        let soloDrift2 = (try XCTUnwrap(soloOff2.entities["wedge"]).position - wedgeStart).norm
        XCTAssertGreaterThan(soloDrift2, 0.15)
    }
}
