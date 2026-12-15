import XCTest
@testable import Meridian

/// Two bodies that neither roll, touching at one point: a corner. With
/// `corners` the corner is taken as rounded on the thinner body, as the
/// relief of the pair flattens it, and resists spin as a ball of that size
/// would, within what sliding friction allows.
final class CornerSpinTests: XCTestCase {
    /// The turn that carries `from` onto `to`, both of unit length.
    static func turn(_ from: D3, onto to: D3) -> Quaternion {
        let axis = D3(from.y * to.z - from.z * to.y, from.z * to.x - from.x * to.z, from.x * to.y - from.y * to.x)
        return Quaternion(axis: axis / axis.norm, angle: acos(max(-1, min(1, (from * to).sum()))))
    }

    /// A stone cube balanced on one corner on a stone floor, its long
    /// diagonal upright, spinning about it. Its weight bears on the corner
    /// alone, so the spin falls at the same rate every tick, by the arm the
    /// corner gives times the weight over the cube's moment, m s² / 6.
    /// Without `corners` nothing resists it.
    func testACubeSpinningOnItsCornerSlowsByTheFrictionOfThatCorner() throws {
        let side = 0.5, spin = 3.0, ticks = 60
        let pair = ContactMaterial(.preset(.stone), .preset(.stone))
        let size = side / 2, slope = pair.roughness > 0 ? min(0.25, (pair.roughness / size).squareRoot()) : 0
        let arm = size * min(pair.friction, pair.spin ?? slope * pair.friction * 2 / 3)
        XCTAssertGreaterThan(arm, 0)
        XCTAssertLessThanOrEqual(arm, size * pair.friction)
        let fall = arm * RollingLoadTests.gravity * 6 / (side * side) * Game.timeStep
        for left in [Set<PhysicsChange>(), [.corners]] {
            let game = try RollingLoadTests.stage(without: left)
            var cube = Entity(id: "cube", position: D3(0, side * 3.0.squareRoot() / 2 + 0.001, 0),
                              scale: V3(repeating: Float(side)),
                              body: Body(mass: Float(400 * side * side * side), restitution: 0,
                                         angularVelocity: V3(0, Float(spin), 0), shape: .box))
            cube.rotation = Self.turn(D3(1, 1, 1) / 3.0.squareRoot(), onto: D3(0, -1, 0))
            cube.physicalMaterial = "stone"
            try game.upsert(cube)
            for _ in 0..<ticks { game.step() }
            let now = try XCTUnwrap(game.entities["cube"])
            let turning = D3(try XCTUnwrap(now.body?.angularVelocity))
            XCTAssertEqual(now.position.x, 0, accuracy: 0.001)
            XCTAssertEqual(now.position.z, 0, accuracy: 0.001)
            XCTAssertEqual(turning.x, 0, accuracy: 0.001)
            XCTAssertEqual(turning.z, 0, accuracy: 0.001)
            if left.isEmpty {
                XCTAssertEqual(spin - turning.y, Double(ticks) * fall, accuracy: 0.02 * Double(ticks) * fall)
            } else {
                XCTAssertEqual(turning.y, spin, accuracy: 0.001)
            }
        }
    }
}
