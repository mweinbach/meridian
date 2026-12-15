import XCTest
@testable import Meridian

/// A body jammed in a taper, held up by friction against walls that lean a
/// few degrees off upright: nothing bears it from below, and the walls push
/// it out of the taper rather than squeezing it from opposite sides.
final class WedgedSleepTests: XCTestCase {
    /// A rubber box between two rubber walls that lean 5° and face 140°
    /// apart. With `wedged` the box, held still by friction, counts its way
    /// to sleep while a ball rolls on elsewhere. Without it the box is
    /// borne by nothing and stays awake while anything in the world moves.
    func testABoxHeldUpByFrictionInATaperFallsAsleep() throws {
        let tilt = 5 * Double.pi / 180, reach = 0.25
        for left in [Set<PhysicsChange>(), [.wedged]] {
            let game = try RollingLoadTests.stage(without: left)
            for (n, heading) in [0.0, Double.pi * 140 / 180].enumerated() {
                // The face of each wall passes `reach` from the box's centre.
                let normal = D3(-cos(heading) * cos(tilt), sin(tilt), -sin(heading) * cos(tilt))
                var wall = Entity(id: "wall\(n)", position: D3(0, 2, 0) + normal * -(reach + 0.1), scale: V3(0.2, 3, 3), solid: true)
                wall.rotation = CornerSpinTests.turn(D3(1, 0, 0), onto: normal)
                wall.physicalMaterial = "rubber"
                try game.upsert(wall)
            }
            let half = reach / (cos(tilt) + sin(tilt)) - 0.002
            var box = Entity(id: "box", position: D3(0, 2, 0), scale: V3(repeating: Float(2 * half)),
                             body: Body(mass: 30, restitution: 0, shape: .box))
            box.physicalMaterial = "rubber"
            try game.upsert(box)
            try RollingLoadTests.roll(game, mass: 60, x: 20, speed: 1)
            for _ in 0..<60 { game.step() }
            let ball = try XCTUnwrap(game.entities["ball"])
            XCTAssertGreaterThan(ball.velocity.norm, 0.1, "the ball still rolls")
            let held = try XCTUnwrap(game.entities["box"])
            XCTAssertEqual(held.position.y, 2, accuracy: 0.05, "the taper holds the box")
            XCTAssertEqual(game.physicsRest.sleeping("box"), left.isEmpty)
        }
    }
}
