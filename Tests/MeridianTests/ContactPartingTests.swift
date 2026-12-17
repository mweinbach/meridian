import XCTest
@testable import Meridian

/// The position pass must not part a pair that touches. It takes out 0.85
/// of the depth of each point of a contact patch, so a point reported much
/// deeper than its pair moves the two further apart than they overlap. The
/// next slice then finds no contact, the upper body falls for that slice
/// and strikes in the one after, and is parted again: a body that lies
/// still is in the air every other substep, and its heap never sleeps.
final class ContactPartingTests: XCTestCase {
    /// A capsule ten centimetres thick lying over the upper edge of a unit
    /// block and drooping past it by `lean` radians, `depth` into the edge.
    static func stick(lean: Double, depth: Double) -> Entity {
        let out = D3(sin(lean), cos(lean), 0)
        var stick = Entity(id: "stick", position: D3(0.5, 1, 0) + out * (0.05 - depth), scale: V3(0.1, 0.8, 0.1),
                           body: Body(mass: 4, restitution: 0, friction: 0.8, shape: .capsule))
        stick.rotation = Quaternion(axis: D3(0, 0, 1), angle: -(Double.pi / 2 + lean))
        return stick
    }

    static let block = Entity(id: "block", position: D3(0, 0.5, 0), body: Body(mass: 25, restitution: 0, friction: 0.8))

    /// The block on a floor and the stick over its edge, hinged to the
    /// world at its upper end with the friction a ragdoll's joints have,
    /// let go `drop` metres above the edge.
    static func scene(lean: Double, drop: Double, without: Set<PhysicsChange> = []) throws -> Game {
        let game = Game(terrain: false)
        game.physicsWorld.changes = PhysicsChanges(without: without)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(block)
        let stick = stick(lean: lean, depth: -drop)
        try game.upsert(stick)
        var hinge = try game.joint(.hinge, a: "stick", anchor: stick.position - D3(cos(lean), -sin(lean), 0) * 0.35,
                                   axis: D3(0, 0, 1))
        hinge.angular[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: -2, upper: 2), friction: 0.7)
        try game.setBodyJoint(hinge, named: "knee")
        return game
    }

    /// The stick meets the edge and not the face, so the contact axis leans
    /// with the stick. Its one point is where its side line crosses the
    /// side of the block, and measured along the axis to the plane of the
    /// block's upper face that point is 1/cos² of the lean as deep as the
    /// pair, which is the distance that separates the two.
    func testNoPointOfAPatchIsDeeperThanItsPair() {
        let game = Game(terrain: false)
        let lean = 0.5, depth = 0.0003
        let block = game.rigidBody(Self.block), stick = game.rigidBody(Self.stick(lean: lean, depth: depth))
        var patch = ContactPatch()
        patch.intersect(block, stick)
        XCTAssertEqual(patch.hits.count, 1)
        XCTAssertEqual(patch.hits.map(\.depth).max() ?? 0, depth, accuracy: 1e-9)
        XCTAssertLessThan((patch.hits[0].normal - D3(-sin(lean), -cos(lean), 0)).norm, 1e-6)

        // As it was: a quarter deeper, so that 0.85 of it is more than the whole overlap.
        patch.convex.exact = false
        patch.intersect(block, stick)
        let reported = patch.hits.map(\.depth).max() ?? 0
        XCTAssertEqual(reported, depth / (cos(lean) * cos(lean)), accuracy: 1e-7)
        XCTAssertGreaterThan(0.85 * (reported - 0.00001), depth)

        // Lying flat on the face the point is as deep as the pair either way.
        let flat = game.rigidBody(Entity(id: "flat", position: D3(0, 1.0498, 0), scale: V3(0.1, 0.8, 0.1), roll: .pi / 2,
                                         body: Body(mass: 4, shape: .capsule)))
        for exact in [true, false] {
            patch.convex.exact = exact
            patch.intersect(block, flat)
            XCTAssertEqual(patch.hits.count, 2)
            for hit in patch.hits { XCTAssertEqual(hit.depth, 0.0002, accuracy: 1e-6) }
        }
    }

    func testAStickLyingOverTheEdgeOfABlockSleeps() throws {
        for drop in [0.002, 0.01] {
            let game = try Self.scene(lean: 0.7, drop: drop)
            var asleep: Int?
            for tick in 1...120 where asleep == nil {
                game.step()
                if game.physicsSleeping { asleep = tick }
            }
            XCTAssertNotNil(asleep, "dropped \(drop) m: the stick was still awake after two seconds")
        }
    }

    /// With the millimetre the bound first left, the same stick is parted
    /// from the block every other substep. It never sleeps, and each fall
    /// carries it a little further down the edge.
    func testLeavingTheChangeOutKeepsTheStickAwakeAndCreeping() throws {
        let game = try Self.scene(lean: 0.7, drop: 0.002, without: [.parted])
        game.step(ticks: 120)
        let before = game.entities["stick"]!.position
        game.step(ticks: 120)
        XCTAssertFalse(game.physicsSleeping)
        XCTAssertGreaterThan((game.entities["stick"]!.position - before).norm, 0.001)

        let held = try Self.scene(lean: 0.7, drop: 0.002)
        held.step(ticks: 120)
        let lying = held.entities["stick"]!.position
        held.step(ticks: 120)
        XCTAssertEqual(held.entities["stick"]!.position, lying)
    }

    /// The heap of the `ragdolls` benchmark with the capsule limbs the
    /// ragdoll preset fits, at the default four substeps. A shin lying over
    /// the edge of another figure's torso was parted from it every other
    /// substep, and the heap was not asleep after 3,000 ticks. It now sleeps
    /// at tick 255.
    func testAHeapOfCapsuleLimbedFiguresFallsAsleepAtFourSubsteps() throws {
        let heap = try PhysicsBenchmark.ragdolls.run(ticks: 400, timed: false, capsuleLimbs: true)
        XCTAssertNotNil(heap.restTick, "the heap was still awake after 400 ticks, \(heap.sleeping) of 88 asleep")
        XCTAssertEqual(heap.sleeping, 88)
    }

    /// The same at every substep count the heap was measured with, and the
    /// heap as it was. Some minutes in a debug build.
    func testAHeapOfCapsuleLimbedFiguresFallsAsleepAtEverySubstepCount() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_SETTLING"] == "1",
                          "Set MERIDIAN_MEASURE_SETTLING=1")
        for substeps in [2, 3, 4, 6, 8] {
            var physics = WorldPhysics()
            physics.substeps = substeps
            for capsules in [true, false] {
                let heap = try PhysicsBenchmark.ragdolls.run(physics: physics, ticks: 400, timed: false, capsuleLimbs: capsules)
                XCTAssertNotNil(heap.restTick, "\(substeps) substeps, \(capsules ? "capsule" : "box") limbs")
                print("ragdolls, \(capsules ? "capsule" : "box") limbs, \(substeps) substeps: asleep at \(heap.restTick ?? -1)")
            }
        }
        // Leave out `parted` and every correction that landed after it so the
        // control reproduces the original 6-correction state (before `parted`:
        // 33 of 88 asleep past tick 1,500) rather than later settling fixes
        // masking it.
        let beforeParted: Set<PhysicsChange> = [
            .parted, .springs, .rollingLoad, .held, .claimed, .corners, .wedged,
            .shared, .meshCorners, .carried, .slack, .rolled, .downslope, .stacked, .paired
        ]
        let before = try PhysicsBenchmark.ragdolls.run(ticks: 1500, timed: false, capsuleLimbs: true, without: beforeParted)
        XCTAssertNil(before.restTick)
        XCTAssertEqual(before.sleeping, 33)
    }
}
