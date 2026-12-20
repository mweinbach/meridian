import XCTest
@testable import Meridian

/// Regression tests for `PhysicsChange.paired`:
/// 1. Speculative rigid joint stops (`gap >= 0`) project in the position pass
///    without pushing when idle, preventing a contact shift from rolling a
///    resting limb across its stop on alternate substeps (`JointRow.limit`).
/// 2. Awake dynamic-dynamic box-box and non-mesh convex pairs that already hold
///    a kept contact load keep a persistence skin (`min(0.0001, 0.5 * margin)`)
///    in `BoxTest.overlaps` and `ContactPatch.general` so a transient
///    position-pass separation between pinched limbs does not drop the manifold
///    and its warm-start load.
final class PairedSettlingTests: XCTestCase {
    private static let dt = Game.timeStep / Double(WorldPhysics().substeps)

    /// A speculative rigid limit (`gap >= 0`) projects when `paired` is on:
    /// it leaves a non-crossing shift untouched, clamps a shift that would push
    /// past the stop, and stays velocity-only when `paired` is off.
    func testSpeculativeRigidLimitProjectsWithoutPushingWhenIdle() {
        let a = RigidBody(Entity(id: "a", position: .zero, body: Body(mass: 2)))
        let b = RigidBody(Entity(id: "b", position: .zero, solid: true))
        let limit = Joint.Limit(lower: -0.8, upper: 0.8)

        for (value, crossing, idle) in [(0.795, 0.02, 0.002), (-0.795, -0.02, -0.002)] {
            var off = JointRow(link: 0, slot: 0, i: 1, j: 0, a, b, about: D3(1, 0, 0))
            XCTAssertTrue(off.limit(limit, at: value, approach: 0, dt: Self.dt, speculativeProjection: false))
            XCTAssertFalse(off.projects)

            var on = JointRow(link: 0, slot: 0, i: 1, j: 0, a, b, about: D3(1, 0, 0))
            XCTAssertTrue(on.limit(limit, at: value, approach: 0, dt: Self.dt, speculativeProjection: true))
            XCTAssertTrue(on.projects)

            var shiftA = RigidMotion(angular: D3(idle, 0, 0))
            var shiftB = RigidMotion()
            XCTAssertEqual(on.project(&shiftA, &shiftB), 0, accuracy: 1e-12)
            XCTAssertEqual(shiftA.angular.x, idle, accuracy: 1e-12)

            shiftA = RigidMotion(angular: D3(crossing, 0, 0))
            _ = on.project(&shiftA, &shiftB)
            XCTAssertEqual(value + shiftA.angular.x, value > 0 ? limit.upper : limit.lower, accuracy: 1e-12)
        }
    }

    /// Two boxes separated by 0.05 mm produce no contact when `paired` is false,
    /// keep a negative-depth contact when `paired` is true, and separate again
    /// past `min(0.0001, 0.5 * margin)` (including the tighter cap on thin boxes).
    func testCachedBoxPairKeepsPersistenceSkin() {
        let low = RigidBody(Entity(id: "low", position: D3(0, 0.5, 0), body: Body(mass: 2)))
        let near = RigidBody(Entity(id: "near", position: D3(0, 1.50005, 0), body: Body(mass: 2)))
        let far = RigidBody(Entity(id: "far", position: D3(0, 1.5002, 0), body: Body(mass: 2)))
        var patch = ContactPatch()

        patch.intersect(low, near, paired: false)
        XCTAssertTrue(patch.hits.isEmpty)

        patch.intersect(low, near, paired: true)
        XCTAssertFalse(patch.hits.isEmpty)
        XCTAssertLessThan(patch.hits.map(\.depth).max() ?? 0, 0)

        patch.intersect(low, far, paired: true)
        XCTAssertTrue(patch.hits.isEmpty)

        // For a 0.01 m box (half = 0.005), margin = 0.000025 and half-margin = 0.0000125.
        let thinA = RigidBody(Entity(id: "thinA", position: .zero, scale: V3(1, 0.01, 1), body: Body(mass: 1)))
        let thinNear = RigidBody(Entity(id: "thinNear", position: D3(0, 0.01001, 0), scale: V3(1, 0.01, 1), body: Body(mass: 1)))
        let thinFar = RigidBody(Entity(id: "thinFar", position: D3(0, 0.01002, 0), scale: V3(1, 0.01, 1), body: Body(mass: 1)))
        patch.intersect(thinA, thinNear, paired: true)
        XCTAssertFalse(patch.hits.isEmpty)
        patch.intersect(thinA, thinFar, paired: true)
        XCTAssertTrue(patch.hits.isEmpty)
    }

    /// `PhysicsWorld.simulate` applies the persistence skin only to awake
    /// dynamic-dynamic box-box pairs that already hold a kept contact load
    /// when `paired` is on, leaving cold pairs, dynamic-static pairs and
    /// `without: [.paired]` separated across a 0.05 mm gap.
    func testPhysicsWorldAppliesPersistenceSkinOnlyToCachedDynamicBoxPairs() throws {
        func run(cached: Bool, staticLower: Bool, without: Set<PhysicsChange> = []) throws -> Bool {
            let game = Game(terrain: false)
            var physics = WorldPhysics()
            physics.gravity = 0
            physics.substeps = 1
            game.physics = physics
            game.physicsWorld.changes = PhysicsChanges(without: without)
            // Rotate both unit cubes identically so their AABBs overlap by ~24 cm
            // even at zero velocity while their faces remain 0.05 mm apart.
            let tilt = 0.25
            let up = D3(-sin(tilt), cos(tilt), 0)
            var low = staticLower
                ? Entity(id: "a", position: .zero, solid: true)
                : Entity(id: "a", position: .zero, body: Body(mass: 2, restitution: 0, gravity: 0))
            low.roll = Float(tilt)
            var high = Entity(id: "b", position: up * 1.00005, body: Body(mass: 2, restitution: 0, gravity: 0))
            high.roll = Float(tilt)
            try game.upsert(low)
            try game.upsert(high)
            if cached {
                game.physicsWorld.pending = PhysicsCache(manifolds: [
                    PhysicsCache.Manifold(a: "a", b: "b", points: [PhysicsCache.Point(feature: 1, normal: 10)])
                ])
            }
            game.step()
            return !game.contacts.isEmpty
        }
        XCTAssertFalse(try run(cached: false, staticLower: false), "cold pair stays separated")
        XCTAssertTrue(try run(cached: true, staticLower: false), "cached dynamic-dynamic pair stays paired")
        XCTAssertFalse(try run(cached: true, staticLower: false, without: [.paired]), "without paired stays separated")
        XCTAssertFalse(try run(cached: true, staticLower: true), "dynamic-static pair stays separated")
    }

    /// Two dynamic capsules separated by 0.05 mm produce no contact when `paired`
    /// is false, keep a negative-depth contact when `paired` is true, and separate
    /// again past `min(0.0001, 0.5 * margin)`.
    func testCachedCapsulePairKeepsPersistenceSkin() throws {
        func body(_ id: String, at y: Double) -> RigidBody {
            var e = Entity(id: id, position: D3(0, y, 0), scale: V3(0.4, 0.8, 0.4),
                           body: Body(mass: 2, restitution: 0, shape: .capsule))
            e.roll = .pi / 2
            let game = Game(terrain: false)
            return game.rigidBody(e)
        }
        let low = body("low", at: 0)
        let near = body("near", at: 0.40005)
        let far = body("far", at: 0.4002)
        var patch = ContactPatch()

        patch.intersect(low, near, paired: false)
        XCTAssertTrue(patch.hits.isEmpty)

        patch.intersect(low, near, paired: true)
        XCTAssertFalse(patch.hits.isEmpty)
        XCTAssertLessThan(patch.hits.map(\.depth).max() ?? 0, 0)

        patch.intersect(low, far, paired: true)
        XCTAssertTrue(patch.hits.isEmpty)
    }

    /// With the persistence skin extended to non-mesh convex pairs, the formerly
    /// slow capsule-limbed ragdoll runs (`k = 653`, previously 2,038 ticks from
    /// `doll0.shinR <-> doll4.thighL` parting past 0.5 µm every third substep,
    /// and `k = 0` at 2 substeps, previously 466 ticks) sleep cleanly.
    func testCapsuleRagdollTailRunsSleepWithPaired() throws {
        let (cap653, _) = try PhysicsBenchmark.ragdolls.build(capsuleLimbs: true)
        var p653 = WorldPhysics()
        p653.gravity = WorldPhysics.standardGravity * (1 + 653 * 1e-6)
        cap653.physics = p653
        let rest653 = try XCTUnwrap(restTick(of: cap653, limit: 400), "capsule k=653 should sleep within 400 ticks")
        XCTAssertLessThan(rest653, 400)

        var p2 = WorldPhysics()
        p2.substeps = 2
        let capS2 = try PhysicsBenchmark.ragdolls.run(physics: p2, ticks: 400, timed: false, capsuleLimbs: true)
        XCTAssertNotNil(capS2.restTick, "capsule k=0 at 2 substeps should sleep within 400 ticks")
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

    /// Pins the formerly awake held-out run (`k = 1478`, `without: [.shared, .meshCorners]`,
    /// where `doll4`'s legs and `doll6.forearmR` parted on alternate substeps past tick 3,000),
    /// the Class-1 joint-limit 2-cycle tail (`k = 1362`, `without: [.shared, .meshCorners]`,
    /// formerly 2,244 ticks, where `doll4.armR`'s shoulder crossed its stop on alternate
    /// substeps), and `k = 1093` (all-on, formerly 2,822 ticks). Also verifies mid-run
    /// recovery from a fork at tick 1,500 on both `k = 1478` and `k = 1362`.
    func testFormerlyAwakeAndSlowTailRagdollsSleepAndRecoverWithPaired() throws {
        try skipUnlessRecordedHere()
        let nosmc: Set<PhysicsChange> = [.shared, .meshCorners]
        let rest1478 = try XCTUnwrap(restTick(of: ragdolls(k: 1478, without: nosmc), limit: 600),
                                     "k=1478 should sleep within 600 ticks with paired")
        XCTAssertLessThan(rest1478, 600)

        let rest1362 = try XCTUnwrap(restTick(of: ragdolls(k: 1362, without: nosmc), limit: 600),
                                     "k=1362 should sleep within 600 ticks with paired")
        XCTAssertLessThan(rest1362, 600)

        let rest1093 = try XCTUnwrap(restTick(of: ragdolls(k: 1093, without: []), limit: 600),
                                     "k=1093 (all-on) should sleep within 600 ticks with paired")
        XCTAssertLessThan(rest1093, 600)

        // Leave `stacked` out as well to reach the pre-`stacked` k=1478 crawl
        // (with box-box reference-face hysteresis on, k=1478 already sleeps at
        // tick 1,139 without `paired`).
        let awake1478 = try ragdolls(k: 1478, without: nosmc.union([.stacked, .paired]))
        XCTAssertNil(restTick(of: awake1478, limit: 1500), "k=1478 stays awake past 1,500 without stacked and paired")
        let rec1478 = try awake1478.fork()
        rec1478.mechanisms.groups = awake1478.mechanisms.groups
        rec1478.physicsWorld.changes = PhysicsChanges(without: nosmc.union([.stacked]))
        XCTAssertNotNil(restTick(of: rec1478, limit: 60), "enabling paired mid-run should settle k=1478")
        XCTAssertNil(restTick(of: awake1478, limit: 80), "leaving paired off keeps k=1478 awake")

        let cycle1362 = try ragdolls(k: 1362, without: nosmc.union([.paired]))
        XCTAssertNil(restTick(of: cycle1362, limit: 1500), "k=1362 stays awake past 1,500 without paired")
        let rec1362 = try cycle1362.fork()
        rec1362.mechanisms.groups = cycle1362.mechanisms.groups
        rec1362.physicsWorld.changes = PhysicsChanges(without: nosmc)
        XCTAssertNotNil(restTick(of: rec1362, limit: 60), "enabling paired mid-run should settle k=1362")
        XCTAssertNil(restTick(of: cycle1362, limit: 80), "leaving paired off keeps k=1362 awake")
    }

    /// Leaving `stacked` and `paired` out reproduces `487199f` bit for bit, and
    /// leaving `paired` out alone reproduces `487199f` + `stacked` bit for bit.
    func testWithoutPairedReproducesPriorCorrections() throws {
        try skipUnlessRecordedHere()
        let pinnedBeforeStacked: [(PhysicsBenchmark, String)] = [
            (.stack, "9b7fe24d997c489b"),
            (.pyramid, "aa8392a7a400b024"),
            (.bridge, "8acd199983c68eac"),
            (.pile, "e94fc52cf7f549b2"),
            (.shapes, "9b5c483b0d7982db"),
            (.landscape, "2732cb9bec52949c"),
            (.scatter, "c75c75eb55985b54"),
            (.ragdolls, "ce3eec5b84835cd5"),
            (.mound, "93e9c518ff4bf36"),
            (.sprung, "c3d1fb85ba01feed")
        ]
        for (scene, expected) in pinnedBeforeStacked {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: [.stacked, .paired, .islandTOI]).checksum, expected, "\(scene.rawValue) before stacked")
        }
        let pinnedBeforePaired: [(PhysicsBenchmark, String)] = [
            (.stack, "9b7fe24d997c489b"),
            (.pyramid, "ff8e441cd960547a"),
            (.bridge, "8acd199983c68eac"),
            (.pile, "986e30aafc957488"),
            (.shapes, "956f2db5d541b7c"),
            (.landscape, "db5cdc2f941ccf99"),
            (.scatter, "f758870c037056e6"),
            (.ragdolls, "ce3eec5b84835cd5"),
            (.mound, "cd41e9a308f37aa3"),
            (.sprung, "c3d1fb85ba01feed")
        ]
        for (scene, expected) in pinnedBeforePaired {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: [.paired, .islandTOI]).checksum, expected, "\(scene.rawValue) before paired")
        }
        let pinnedCombined: [(PhysicsBenchmark, String)] = [
            (.shapes, "c6642328b7c001e2"),
            (.landscape, "851b34f7e15542bb"),
            (.scatter, "f758870c037056e6"),
            (.mound, "8294a659681f91a4")
        ]
        for (scene, expected) in pinnedCombined {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: [.islandTOI]).checksum, expected, "\(scene.rawValue) all 21")
        }
    }
}
