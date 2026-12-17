import XCTest
@testable import Meridian

/// Regression tests for `PhysicsChange.slack`: zero-`maxForce` springs such as
/// `Ragdoll.slack` cannot push and must not be treated as active springs by
/// `IslandSolver.hold` or `PhysicsRest.settle`.
final class SlackDriveTests: XCTestCase {
    private func restTick(of game: Game, limit: Int) -> Int? {
        for tick in 1...limit {
            game.step()
            if game.physicsSleeping { return tick }
        }
        return nil
    }

    private func limpCourier(k: Int = 0, without: Set<PhysicsChange> = []) throws -> Game {
        let game = try RagdollTests.stage()
        try game.updateRagdoll("hero") { $0.weight = 1; $0.mode = .limp }
        if k != 0 {
            var physics = WorldPhysics()
            physics.gravity = WorldPhysics.standardGravity * (1 + Double(k) * 1e-6)
            game.physics = physics
        }
        game.physicsWorld.changes = PhysicsChanges(without: without)
        return game
    }

    func testSpringActiveAndJointGivesIgnoreZeroMaxForce() throws {
        XCTAssertFalse(Ragdoll.slack.active)
        XCTAssertFalse(Joint.Spring(frequency: 10, dampingRatio: 1, maxForce: 0).active)
        XCTAssertTrue(Joint.Spring(frequency: 10, dampingRatio: 1, maxForce: 0.01).active)
        XCTAssertTrue(Joint.Spring(frequency: 10, dampingRatio: 1, maxForce: nil).active)

        let game = Game(terrain: false)
        try game.upsert(Entity(id: "a", position: .zero, body: Body()))
        try game.upsert(Entity(id: "b", position: D3(0, 1, 0), body: Body()))
        var joint = try game.joint(.hinge, a: "a", b: "b", anchor: D3(0, 0.5, 0), axis: D3(0, 0, 1), up: D3(0, 1, 0))
        joint.drive = Joint.OrientationDrive(spring: Ragdoll.slack)
        XCTAssertTrue(joint.gives(activeOnly: false))
        XCTAssertFalse(joint.gives(activeOnly: true))

        joint.angular[0].spring = Joint.Spring(frequency: 5, dampingRatio: 0.5, maxForce: 0)
        XCTAssertFalse(joint.gives(activeOnly: true))

        joint.angular[0].spring = Joint.Spring(frequency: 5, dampingRatio: 0.5, maxForce: 10)
        XCTAssertTrue(joint.gives(activeOnly: true))

        joint.angular[0].spring = nil
        joint.angular[0].limit = Joint.Limit(lower: -1, upper: 1, stiffness: 100, damping: 1)
        XCTAssertTrue(joint.gives(activeOnly: true))
    }

    /// A limp ragdoll carrying `Ragdoll.slack` simulates identically to one
    /// whose drives are removed altogether.
    func testLimpRagdollWithSlackDriveMatchesNoDrive() throws {
        let withSlack = try limpCourier()
        let withoutDrive = try limpCourier()
        for bone in try XCTUnwrap(withoutDrive.ragdolls["hero"]).bones {
            if let link = bone.link, var joint = withoutDrive.bodyJoints[link] {
                joint.drive = nil
                try withoutDrive.setBodyJoint(joint, named: link)
            }
        }
        let restSlack = try XCTUnwrap(restTick(of: withSlack, limit: 500))
        let restNone = try XCTUnwrap(restTick(of: withoutDrive, limit: 500))
        XCTAssertEqual(restSlack, restNone)
        for bone in try XCTUnwrap(withSlack.ragdolls["hero"]).bones {
            let a = try XCTUnwrap(withSlack.entities[bone.body])
            let b = try XCTUnwrap(withoutDrive.entities[bone.body])
            XCTAssertEqual(a.position, b.position, bone.body)
            XCTAssertEqual(a.rotation, b.rotation, bone.body)
            XCTAssertEqual(a.velocity, b.velocity, bone.body)
        }
    }

    /// Without `slack`, `Courier` `k = 0` creeps past tick 1,500 because `hold`
    /// is skipped and `mechanism.lead` seeds uncompensated angular shifts.
    /// Enabling `slack` on a fork at tick 1,500 settles it within one
    /// `PhysicsRest.interval` (24 ticks), and previously creeping gravities
    /// (`k = 0, 1, 2` with `carried`, `k = 4, 17` without `carried`) all sleep
    /// quickly from tick 0.
    func testCourierCreepRecoversMidRunAndSleepsAcrossGravities() throws {
        let creeping = try limpCourier(k: 0, without: [.slack, .paired])
        XCTAssertNil(restTick(of: creeping, limit: 1500), "k=0 should stay awake at 1,500 without slack")
        let recovered = try creeping.fork()
        recovered.physicsWorld.changes = PhysicsChanges(without: [.paired])
        let settledIn = try XCTUnwrap(restTick(of: recovered, limit: 40), "enabling slack mid-creep should settle within 40 ticks")
        // The figure moves a little while the count begins, so rounding decides the exact tick.
        XCTAssertEqual(Double(settledIn), Double(PhysicsRest.interval), accuracy: 2)
        XCTAssertNil(restTick(of: creeping, limit: 100), "leaving slack off should keep k=0 creeping")

        for k in [0, 1, 2] {
            let tick = try restTick(of: limpCourier(k: k), limit: 400)
            XCTAssertNotNil(tick, "k=\(k) with carried should sleep within 400 ticks")
        }
        for k in [4, 17] {
            let tick = try restTick(of: limpCourier(k: k, without: [.carried]), limit: 400)
            XCTAssertNotNil(tick, "k=\(k) without carried should sleep within 400 ticks")
        }
    }

    /// Live springs whose `patience` bound temporarily reaches zero at zero
    /// error and zero closing speed (as in `cart` and `sprung`) are not marked
    /// slack, so their checksums match `without: [.slack]` bit for bit.
    func testLiveSpringsAtZeroErrorAreUnchanged() throws {
        for scene in [PhysicsBenchmark.cart, .sprung] {
            let on = try scene.run(ticks: 120, timed: false).checksum
            let off = try scene.run(ticks: 120, timed: false, without: [.slack]).checksum
            XCTAssertEqual(on, off, scene.rawValue)
        }
    }
}
