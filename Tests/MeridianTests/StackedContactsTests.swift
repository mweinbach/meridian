import XCTest
@testable import Meridian

/// Regression tests for `PhysicsChange.stacked`:
/// 1. On flat face patches (`face == true`) from `ContactPatch.general`
///    (`a.shape != nil || b.shape != nil`), and on coarse-slice primitive
///    box-box flat face patches (`drive * drive > 0.005`), hovering rows
///    (`depth < 0`, kept inside the clipping `margin`) that were already
///    touching at the start of the slice and close below `blowSpeed` get the
///    speculative velocity target `depth / duration` instead of `0`.
/// 2. In `ContactPatch.faceContacts`, a primitive box-box pair retains its
///    prior cached `meanSupport` reference face (`0...5`) while that face's
///    axis stays within `0.01` cosine of the SAT normal and the clipped patch
///    still has at least three corners plus its centroid row (`>= 4` hits).
final class StackedContactsTests: XCTestCase {
    private static let dt = Game.timeStep

    private func hullAndFloor(restitution: Float = 0, box: Bool = false, duration: Double = dt) throws -> (RigidBody, RigidBody) {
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
        let dt = duration > 0 ? duration : Self.dt
        a.external = RigidMotion(linear: D3(0, -WorldPhysics.standardGravity * dt, 0))
        return (a, b)
    }

    private func solveRow(closing: Double, depth: Double, duration: Double = dt, restitution: Float = 0,
                          box: Bool = false, face: Bool = true, stacked: Bool = true) throws -> (impulse: Double, after: Double) {
        let (body, b) = try hullAndFloor(restitution: restitution, box: box, duration: duration)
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

        // Touching or overlapping rows (`depth >= 0`), non-face patches, and
        // zero-length CCD slices keep the zero-gap target.
        XCTAssertEqual(try solveRow(closing: 0.005, depth: 0, face: true, stacked: true).after, 0, accuracy: 1e-9)
        XCTAssertEqual(try solveRow(closing: 0.005, depth: gap, face: false, stacked: true).after, 0, accuracy: 1e-9)
        let instant = try solveRow(closing: 0.005, depth: gap, duration: 0, face: true, stacked: true)
        XCTAssertEqual(instant.after, 0, accuracy: 1e-9)

        // Primitive box-box flat face patches get the speculative target on
        // coarse slices (`drive * drive > 0.005`, e.g. 1 substep), and stay on
        // `0` at default 4 substeps (`drive * drive <= 0.005`), while general
        // shapes keep it at 4 substeps too.
        let boxCoarse = try solveRow(closing: 0.005, depth: gap, duration: Self.dt, box: true, face: true, stacked: true)
        XCTAssertEqual(boxCoarse.impulse, 0, accuracy: 1e-12)
        XCTAssertEqual(boxCoarse.after, -0.005, accuracy: 1e-12)
        let boxCoarseOff = try solveRow(closing: 0.005, depth: gap, duration: Self.dt, box: true, face: true, stacked: false)
        XCTAssertEqual(boxCoarseOff.after, 0, accuracy: 1e-9)
        let quarter = Self.dt / 4
        let boxFine = try solveRow(closing: 0.005, depth: -0.0001, duration: quarter, box: true, face: true, stacked: true)
        XCTAssertEqual(boxFine.after, 0, accuracy: 1e-9)
        let hullFine = try solveRow(closing: 0.005, depth: -0.0001, duration: quarter, box: false, face: true, stacked: true)
        XCTAssertEqual(hullFine.after, -0.005, accuracy: 1e-12)

        // Gap-crossing approaches (`!mayCarry`) and fast blows (`>= blowSpeed`)
        // stay untouched and preserve restitution.
        let crossGap = try solveRow(closing: 0.1, depth: gap, face: true, stacked: true)
        XCTAssertEqual(crossGap.after, 0, accuracy: 1e-9)
        let blow = try solveRow(closing: 2.0, depth: gap, restitution: 0.5, face: true, stacked: true)
        XCTAssertEqual(blow.after, 1.0, accuracy: 1e-9)
    }

    func testBoxReferenceFaceHysteresisKeepsFlatPatchAndRevertsWhenTilted() throws {
        let game = Game(terrain: false)
        func box(_ id: String, y: Double, yaw: Float = 0, pitch: Float = 0) -> RigidBody {
            game.rigidBody(Entity(id: id, position: D3(0, y, 0), scale: V3(0.9, 0.6, 0.9),
                                  yaw: yaw, pitch: pitch, body: Body(restitution: 0, shape: .box)))
        }
        let a = box("lower", y: 0.3)
        var patch = ContactPatch()

        // A tiny pitch makes one box's Y face slightly shallower than the other.
        // Passing the opposite Y face as `previousFace` retains it without
        // inflating depth above SAT's overlap (and ignores non-centroid / edge rows).
        let flat = box("upper", y: 0.8998, yaw: 0.4, pitch: 0.0005)
        patch.intersect(a, flat)
        let satDepth = try XCTUnwrap(patch.hits.map(\.depth).max())
        let satFace = ContactPatch.boxReferenceFace(of: try XCTUnwrap(patch.hits.first).feature)
        XCTAssertNotNil(satFace)
        let otherFace = satFace == 1 ? 4 : 1
        XCTAssertNil(ContactPatch.boxReferenceFace(of: patch.hits[1].feature), "corner rows are not centroid rows")
        XCTAssertNil(ContactPatch.boxReferenceFace(of: (1 << 20) | 0x7f), "edge-edge contacts are ignored")

        patch.intersect(a, flat, previousFace: otherFace)
        XCTAssertGreaterThanOrEqual(patch.hits.count, 4)
        XCTAssertEqual(ContactPatch.boxReferenceFace(of: try XCTUnwrap(patch.hits.first).feature), otherFace)
        XCTAssertLessThanOrEqual(try XCTUnwrap(patch.hits.map(\.depth).max()), satDepth + 1e-12)

        // When tilted onto fewer than three corners (even still within the 0.01
        // cosine window), revert to SAT's face instead of keeping a stale frame.
        let tilted = box("upper", y: 0.6 + 0.3 * cos(0.05) + 0.45 * sin(0.05) - 0.0001, pitch: 0.05)
        patch.intersect(a, tilted)
        let tiltedHits = patch.hits
        XCTAssertLessThan(tiltedHits.count, 4)
        let tiltedOther = (try XCTUnwrap(tiltedHits.first).feature >> 11) & 7 == 1 ? 4 : 1
        patch.intersect(a, tilted, previousFace: Int(tiltedOther))
        XCTAssertEqual(patch.hits.map(\.feature), tiltedHits.map(\.feature))

        // Beyond the 0.01 cosine hysteresis (`cos(0.20) < 0.99`), also revert
        // even when all four corners are embedded (`hits.count >= 4`).
        let steep = box("upper", y: 0.8, pitch: 0.20)
        patch.intersect(a, steep)
        let steepHits = patch.hits
        XCTAssertGreaterThanOrEqual(steepHits.count, 4)
        let steepOther = ContactPatch.boxReferenceFace(of: try XCTUnwrap(steepHits.first).feature) == 1 ? 4 : 1
        patch.intersect(a, steep, previousFace: steepOther)
        XCTAssertEqual(patch.hits.map(\.feature), steepHits.map(\.feature))
    }

    private func makeScene(full: Bool, yaw: Float = 0.4, box: Bool = false) throws -> Game {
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
                                   scale: V3(0.9, 0.6, 0.9), yaw: Float(i) * yaw,
                                   body: Body(restitution: 0, shape: box ? .box : .hull)))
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

    /// Four yawed primitive `.box` crates under the off-centre `.hull` wedge
    /// stand and sleep within 600 ticks (drift < 0.02 m, speed < 0.002 m/s,
    /// tilt < 0.01) across substeps 1, 2, 4 and 8, all 5 yaw steps, and 40
    /// gravity perturbations for both the solo tower and the full scene.
    /// Leaving `stacked` out reproduces the 1-substep failures even with `paired`.
    func testYawedPrimitiveBoxTowerStandsAndSleepsAcrossSubstepsAndYaws() throws {
        let yaws: [Float] = [0.0, 0.2, 0.4, 0.6, 0.785]
        for yaw in yaws {
            for (label, full) in [("solo", false), ("full", true)] {
                let base = try makeScene(full: full, yaw: yaw, box: true)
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
                        let tag = "box \(label) yaw=\(yaw) substeps=\(substeps) k=\(k)"
                        XCTAssertNotNil(rest, "\(tag) should sleep within 600 ticks")
                        for id in dynamic {
                            let now = try XCTUnwrap(game.entities[id])
                            let before = try XCTUnwrap(start[id])
                            XCTAssertLessThan((now.position - before.position).norm, 0.02, "\(tag) \(id)")
                            XCTAssertLessThan(now.velocity.norm, 0.002, "\(tag) \(id)")
                            let tilt = abs((now.pitch ?? 0) - (before.pitch ?? 0)) + abs((now.roll ?? 0) - (before.roll ?? 0))
                            XCTAssertLessThan(tilt, 0.01, "\(tag) \(id)")
                        }
                    }
                }
            }
        }

        let soloOff = try makeScene(full: false, yaw: 0.2, box: true)
        let soloWedge = try XCTUnwrap(soloOff.entities["wedge"]).position
        soloOff.physics = WorldPhysics(substeps: 1)
        soloOff.physicsWorld.changes = PhysicsChanges(without: [.stacked])
        _ = restTick(of: soloOff, limit: 600)
        XCTAssertGreaterThan((try XCTUnwrap(soloOff.entities["wedge"]).position - soloWedge).norm, 0.04)

        let fullOff = try makeScene(full: true, yaw: 0.785, box: true)
        let fullWedge = try XCTUnwrap(fullOff.entities["wedge"]).position
        fullOff.physics = WorldPhysics(substeps: 1)
        fullOff.physicsWorld.changes = PhysicsChanges(without: [.stacked])
        _ = restTick(of: fullOff, limit: 600)
        XCTAssertGreaterThan((try XCTUnwrap(fullOff.entities["wedge"]).position - fullWedge).norm, 3.0)
    }
}
