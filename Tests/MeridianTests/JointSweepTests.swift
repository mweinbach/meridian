import XCTest
@testable import Meridian

/// The time-of-impact sweep follows centres only. A thin jointed body that
/// turns against something lying on it approaches it by that measure for as
/// long as it turns, and must not stop time for the whole scene.
final class JointSweepTests: XCTestCase {
    func testALeverSweepingUpUnderALoadKeepsTurning() throws {
        let game = Game(terrain: false)
        // A two-metre lever pinned at one end and driven upwards, with a
        // small box lying on it near the pin. The lever's centre closes on
        // the box at 4 m/s although the surfaces in contact move together.
        try game.upsert(Entity(id: "lever", position: D3(1, 1, 0), scale: V3(2, 0.04, 0.4),
                               body: Body(mass: 4, restitution: 0, friction: 0.8, gravity: 1)))
        var pin = try game.joint(.hinge, a: "lever", anchor: D3(0, 1, 0), axis: D3(0, 0, 1))
        pin.angular[0].motor = Joint.Motor(velocity: 5, maxForce: 2_000)
        try game.setBodyJoint(pin, named: "pin")
        try game.upsert(Entity(id: "load", position: D3(0.2, 1.07, 0), scale: V3(repeating: 0.1),
                               body: Body(mass: 0.5, restitution: 0, friction: 0.8, gravity: 1)))
        try game.upsert(Entity(id: "bystander", position: D3(5, 3, 0), body: Body(mass: 1, gravity: 1)))
        var slices = 0
        for _ in 0..<12 {
            game.step()
            slices = max(slices, game.physicsWorld.work.slices)
        }
        // Stalled, every substep spends all sixteen of its slices, the lever
        // stays where it was and the bystander hangs in the air gaining speed.
        XCTAssertLessThan(slices, 40)
        XCTAssertEqual(try XCTUnwrap(game.jointState(named: "pin")).axes[3].value, 1, accuracy: 0.1)
        let bystander = try XCTUnwrap(game.entities["bystander"])
        XCTAssertEqual(bystander.position.y, 3 - 0.5 * 9.81 * 0.04, accuracy: 0.02)
        XCTAssertLessThan(game.jointError.linear, 0.001)
    }
}
