import XCTest
@testable import Meridian

/// The jointed benchmark scenes do what their descriptions say.
final class JointBenchmarkTests: XCTestCase {
    func testBridgeHoldsItsCratesAndTheBlockSolveKeepsItTogether() throws {
        let block = try PhysicsBenchmark.bridge.run(ticks: 240, timed: false)
        let rows = try PhysicsBenchmark.bridge.run(ticks: 240, timed: false, direct: false)
        XCTAssertLessThan(block.drift, 0.0005)
        XCTAssertLessThan(block.drift, 0.1 * rows.drift)
        XCTAssertNil(block.restTick)

        let game = try PhysicsBenchmark.bridge.build().game
        game.step(ticks: 240)
        for n in 0..<6 {
            let crate = try XCTUnwrap(game.entities["crate\(n)"])
            XCTAssertGreaterThan(crate.position.y, 4, crate.id)
            XCTAssertLessThan(crate.velocity.norm, 0.5, crate.id)
        }
    }

    func testCartDrivesUprightOnItsSuspensionAndSteers() throws {
        let game = try PhysicsBenchmark.cart.build().game
        let start = try XCTUnwrap(game.entities["chassis"]).position
        var worst = 0.0, lean = 1.0
        for _ in 0..<300 {
            game.step()
            worst = max(worst, game.jointError.linear)
            lean = min(lean, game.entities["chassis"]!.rotation.rotate(D3(0, 1, 0)).y)
        }
        let chassis = try XCTUnwrap(game.entities["chassis"])
        XCTAssertGreaterThan((chassis.position - start).norm, 12)
        XCTAssertEqual(chassis.velocity.norm, 4, accuracy: 1)
        XCTAssertGreaterThan(lean, 0.9)
        XCTAssertLessThan(worst, 0.0005)
        // The rear wheels run near their motor's speed, the inner one slower
        // in the curve, and the front wheels hold their steering angle.
        let rear = try XCTUnwrap(game.jointState(named: "rearLAxle")), front = try XCTUnwrap(game.jointState(named: "frontLAxle"))
        XCTAssertEqual(rear.axes[3].rate, 4 / 0.35, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(game.jointState(named: "rearRAxle")).axes[3].rate, 4 / 0.35, accuracy: 1.5)
        XCTAssertEqual(front.axes[4].value, 0.12, accuracy: 0.02)
        XCTAssertLessThan(abs(front.axes[1].value), 0.2)
        // Steering turns it: the heading has left +Z towards +X.
        XCTAssertGreaterThan(chassis.rotation.rotate(D3(0, 0, 1)).x, 0.2)
    }

    func testTwoLimpFiguresComeToRestOnTheFloor() throws {
        let game = Game(seed: 7, terrain: false)
        try PhysicsBenchmark.figures(game, count: 2)
        let ids = game.entities.keys.filter { game.entities[$0]?.body?.kind == .dynamic }.sorted()
        XCTAssertEqual(ids.count, 22)
        var worst = 0.0, slices = 0
        for _ in 0..<300 {
            game.step()
            worst = max(worst, game.jointError.linear)
            slices = max(slices, game.physicsWorld.work.slices)
        }
        XCTAssertLessThan(worst, 0.002)
        XCTAssertLessThan(slices, 40)
        var energy = 0.0
        for id in ids {
            let body = game.entities[id]!
            energy += 0.5 * Double(body.body!.mass) * body.velocity.projected(on: body.velocity)
            XCTAssertGreaterThan(body.position.y, 0, id)
            XCTAssertLessThan(body.position.y, 1, id)
        }
        XCTAssertLessThan(energy, 0.05)
    }
}
