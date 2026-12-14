import XCTest
@testable import Meridian

/// Joints on bodies whose centre of mass and principal axes are not the entity's.
final class JointColliderTests: XCTestCase {
    /// A wedge: its mass sits towards the square corner, and its principal axes are tilted.
    let wedge = prismMesh([(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5)])

    private func stage() throws -> Game {
        let game = Game(terrain: false)
        game.register(mesh: wedge, as: "wedge")
        try game.upsert(Entity(id: "arm", mesh: "wedge", position: D3(0.5, 2, 0), scale: V3(0.8, 0.4, 0.4),
                               body: Body(mass: 1, restitution: 0, gravity: 1, angularVelocity: V3(4, 2, 3), shape: .hull)))
        return game
    }

    /// Where a point fixed to the entity is now.
    private func point(_ game: Game, _ local: D3) -> D3 {
        let arm = game.entities["arm"]!
        return arm.position + arm.rotation.rotate(local)
    }

    func testBallOnAHullHoldsThePointItWasAuthoredAt() throws {
        let game = try stage()
        try game.setBodyJoint(game.joint(.ball, a: "arm", anchor: D3(0, 2, 0)), named: "pivot")
        for _ in 0..<300 {
            game.step()
            XCTAssertLessThan(try XCTUnwrap(game.jointState(named: "pivot")).error, 0.0005)
            XCTAssertLessThan((point(game, D3(-0.5, 0, 0)) - D3(0, 2, 0)).norm, 0.001)
        }
    }

    func testHingeOnAHullTurnsAboutThePinItWasAuthoredWith() throws {
        let game = try stage()
        try game.setBodyJoint(game.joint(.hinge, a: "arm", anchor: D3(0, 2, 0), axis: D3(0, 0, 1)), named: "pivot")
        var swept = 0.0
        for _ in 0..<300 {
            game.step()
            let now = try XCTUnwrap(game.jointState(named: "pivot"))
            XCTAssertLessThan(now.error, 0.0005)
            XCTAssertLessThan(now.angularError, 0.0005)
            swept = max(swept, abs(now.axes[3].value))
            XCTAssertLessThan((point(game, D3(-0.5, 0, 0)) - D3(0, 2, 0)).norm, 0.001)
            XCTAssertEqual(game.entities["arm"]!.rotation.rotate(D3(0, 0, 1)).z, 1, accuracy: 0.0005)
        }
        XCTAssertGreaterThan(swept, 0.5)
    }

    func testFixedJointHoldsAHullWhereItWasPlaced() throws {
        let game = try stage()
        let start = game.entities["arm"]!
        try game.setBodyJoint(game.joint(.fixed, a: "arm", anchor: D3(0, 2, 0)), named: "weld")
        game.step(ticks: 240)
        let arm = game.entities["arm"]!
        XCTAssertLessThan((arm.position - start.position).norm, 0.002)
        XCTAssertLessThan((point(game, D3(0, 0, 0.2)) - (start.position + start.rotation.rotate(D3(0, 0, 0.2)))).norm, 0.002)
    }
}
