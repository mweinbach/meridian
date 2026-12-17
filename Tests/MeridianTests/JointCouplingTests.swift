import XCTest
@testable import Meridian

final class JointCouplingTests: XCTestCase {
    private func state(_ game: Game, _ name: String) throws -> JointState { try XCTUnwrap(game.jointState(named: name)) }

    /// Two wheels on parallel axles through the world, far enough apart
    /// that the corners of the two boxes never meet as they turn.
    private func wheels(_ game: Game, massB: Float = 1, apart: Double = 0.9) throws {
        try game.upsert(jointBox("small", D3(0, 2, 0), size: V3(0.2, 0.4, 0.4)))
        try game.upsert(jointBox("large", D3(0, 2, apart), size: V3(0.2, 0.8, 0.8), mass: massB))
        try game.setBodyJoint(game.joint(.hinge, a: "small", anchor: D3(0, 2, 0)), named: "axleA")
        try game.setBodyJoint(game.joint(.hinge, a: "large", anchor: D3(0, 2, apart)), named: "axleB")
    }

    func testGearTurnsTheSecondWheelTheOtherWayAtTheToothRatio() throws {
        let game = Game(terrain: false)
        try wheels(game)
        try game.updateBodyJoint("axleA") { $0.angular[0].motor = Joint.Motor(velocity: 3, maxForce: 50) }
        // 10 teeth drive 20.
        try game.setCoupling(JointCoupling(a: "axleA", b: "axleB", ratio: 2), named: "mesh")
        game.step(ticks: 120)
        let a = try state(game, "axleA").axes[3], b = try state(game, "axleB").axes[3]
        XCTAssertEqual(a.rate, 3, accuracy: 1e-6)
        XCTAssertEqual(b.rate, -1.5, accuracy: 1e-6)
        // The teeth stay in mesh: the angles keep the ratio, not just the speeds.
        let phase = remainder(a.value + 2 * b.value, 2 * .pi)
        XCTAssertEqual(phase, 0, accuracy: 1e-4)
    }

    func testBeltTurnsBothTheSameWay() throws {
        let game = Game(terrain: false)
        try wheels(game)
        try game.updateBodyJoint("axleA") { $0.angular[0].motor = Joint.Motor(velocity: 2, maxForce: 50) }
        try game.setCoupling(JointCoupling(a: "axleA", b: "axleB", ratio: -2), named: "belt")
        game.step(ticks: 90)
        XCTAssertEqual(try state(game, "axleB").axes[3].rate, 1, accuracy: 1e-6)
    }

    /// Set closer than their corners reach, the two boxes meet a little past
    /// a radian. The motor used to carry them through each other; with
    /// `springs` they jam there, as two square wheels would.
    func testWheelsWhoseCornersMeetJamInsteadOfPassingThroughEachOther() throws {
        func turned(without: Set<PhysicsChange>) throws -> Double {
            let game = Game(terrain: false)
            game.physicsWorld.changes = PhysicsChanges(without: without)
            try wheels(game, apart: 0.8)
            try game.updateBodyJoint("axleA") { $0.angular[0].motor = Joint.Motor(velocity: 2, maxForce: 50) }
            try game.setCoupling(JointCoupling(a: "axleA", b: "axleB", ratio: -2), named: "belt")
            var most = 0.0
            for _ in 1...240 {
                game.step()
                most = max(most, abs(try state(game, "axleA").axes[3].value))
            }
            return most
        }
        XCTAssertLessThan(try turned(without: []), 1.2)
        XCTAssertGreaterThan(try turned(without: [.springs]), 1.5, "one corner is carried through the other")
    }

    func testGearMultipliesTorqueByItsRatio() throws {
        // A stalled motor of 4 N·m on the small wheel holds 8 N·m on the
        // large one, which carries its own weight on a horizontal arm.
        for torque in [7.6, 8.4] {
            let game = Game(terrain: false)
            let arm = torque / game.physics.gravity
            try game.upsert(jointBox("small", D3(0, 2, 0), size: V3(0.2, 0.4, 0.4)))
            try game.upsert(jointBox("large", D3(0, 2, 0.8 + arm), size: V3(0.2, 0.2, 0.2), gravity: 1))
            var axle = try game.joint(.hinge, a: "small", anchor: D3(0, 2, 0))
            axle.angular[0].motor = Joint.Motor(velocity: 0, maxForce: 4)
            try game.setBodyJoint(axle, named: "axleA")
            try game.setBodyJoint(game.joint(.hinge, a: "large", anchor: D3(0, 2, 0.8)), named: "axleB")
            try game.setCoupling(JointCoupling(a: "axleA", b: "axleB", ratio: 2), named: "mesh")
            game.step(ticks: 60)
            let early = try state(game, "axleB").axes[3].value
            game.step(ticks: 120)
            let turned = abs(try state(game, "axleB").axes[3].value)
            if torque < 8 {
                // The teeth take up a little before the motor's hold is known; then nothing moves.
                XCTAssertLessThan(turned, 0.01)
                XCTAssertEqual(turned, abs(early), accuracy: 1e-5)
                XCTAssertEqual(abs(try XCTUnwrap(game.couplingState(named: "mesh")).load), torque / 2, accuracy: 0.01)
            } else { XCTAssertGreaterThan(turned, 0.3) }
        }
    }

    func testRackAndPinion() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("rack", D3(0, 2, 0), size: V3(1, 0.1, 0.1)))
        try game.upsert(jointBox("pinion", D3(0, 2.5, 0), size: V3(0.4, 0.4, 0.2)))
        try game.setBodyJoint(game.joint(.slider, a: "rack", anchor: D3(0, 2, 0)), named: "rail")
        var pin = try game.joint(.hinge, a: "pinion", anchor: D3(0, 2.5, 0), axis: D3(0, 0, 1))
        pin.angular[0].motor = Joint.Motor(velocity: 2, maxForce: 20)
        try game.setBodyJoint(pin, named: "pin")
        // Linear speed plus radius times turning speed is zero.
        try game.setCoupling(JointCoupling(a: "rail", axisA: "x", b: "pin", ratio: 0.2), named: "teeth")
        game.step(ticks: 60)
        XCTAssertEqual(try state(game, "rail").axes[0].rate, -0.4, accuracy: 1e-6)
        XCTAssertEqual(game.entities["rack"]!.velocity.x, -0.4, accuracy: 1e-6)
    }

    /// Two weights on vertical rails, measured downwards, joined by a cord over a pulley.
    private func atwood(_ game: Game, length: Double) throws {
        try game.upsert(jointBox("heavy", D3(-1, 5, 0), size: V3(repeating: 0.3), mass: 3, gravity: 1))
        try game.upsert(jointBox("light", D3(1, 5, 0), size: V3(repeating: 0.3), mass: 1, gravity: 1))
        try game.setBodyJoint(game.joint(.slider, a: "heavy", anchor: D3(-1, 5, 0), axis: D3(0, -1, 0)), named: "left")
        try game.setBodyJoint(game.joint(.slider, a: "light", anchor: D3(1, 5, 0), axis: D3(0, -1, 0)), named: "right")
        try game.setCoupling(JointCoupling(.pulley, a: "left", axisA: "x", b: "right", axisB: "x", length: length), named: "cord")
    }

    func testPulleyIsAnAtwoodMachine() throws {
        let game = Game(terrain: false)
        try atwood(game, length: 0)
        game.step(ticks: 60)
        let g = game.physics.gravity
        let left = try state(game, "left").axes[0], right = try state(game, "right").axes[0]
        // (3 − 1) / (3 + 1) of g, for one second.
        XCTAssertEqual(left.rate, g / 2, accuracy: 1e-6)
        XCTAssertEqual(left.value, g / 4, accuracy: 0.01 * g / 4)
        XCTAssertEqual(left.value + right.value, 0, accuracy: 1e-4)
        // The cord carries 2 · 3 · 1 / (3 + 1) of g.
        XCTAssertEqual(try XCTUnwrap(game.couplingLoad(named: "cord")), -1.5 * g, accuracy: 1e-3)
    }

    func testPulleyCordGoesSlackAndCatches() throws {
        let game = Game(terrain: false)
        try atwood(game, length: 1)
        game.step(ticks: 12)
        let g = game.physics.gravity
        XCTAssertEqual(try state(game, "right").axes[0].rate, g * 0.2, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(game.couplingLoad(named: "cord")), 0)
        game.step(ticks: 60)
        let left = try state(game, "left").axes[0], right = try state(game, "right").axes[0]
        XCTAssertEqual(left.value + right.value, 1, accuracy: 1e-3)
        XCTAssertEqual(left.rate + right.rate, 0, accuracy: 1e-6)
        XCTAssertGreaterThan(left.rate, 0)
    }

    func testCouplingsAreValidatedAndFollowTheirJoints() throws {
        let game = Game(terrain: false)
        try wheels(game)
        func message(_ body: () throws -> Void) -> String {
            do { try body() } catch { return "\(error)" }
            return ""
        }
        XCTAssertEqual(message { try game.setCoupling(JointCoupling(a: "axleA", b: "none"), named: "c") },
                       "Coupling c: no joint named none")
        XCTAssertEqual(message { try game.setCoupling(JointCoupling(a: "axleA", axisA: "swingY", b: "axleB"), named: "c") },
                       "Coupling c: swingY of axleA is locked and cannot turn or slide")
        XCTAssertEqual(message { try game.setCoupling(JointCoupling(a: "axleA", axisA: "roll", b: "axleB"), named: "c") },
                       "Coupling c: roll is not an axis; use x, y, z, twist, swingY, swingZ")
        XCTAssertEqual(message { try game.setCoupling(JointCoupling(a: "axleA", b: "axleB", ratio: 0), named: "c") },
                       "Coupling c: ratio is 1e-6...1e6 in size, either sign")
        XCTAssertEqual(message { try game.setCoupling(JointCoupling(.pulley, a: "axleA", b: "axleB"), named: "c") },
                       "Coupling c: a pulley needs a length within ±1e9")
        XCTAssertEqual(message { try game.setCoupling(JointCoupling(a: "axleA", b: "axleB"), named: "axleA") },
                       "Coupling axleA: a joint already has this name")
        try game.setCoupling(JointCoupling(a: "axleA", b: "axleB"), named: "mesh")
        XCTAssertEqual(message { try game.setBodyJoint(nil, named: "axleA") },
                       "Joint axleA is used by coupling mesh. Remove the coupling first")
        XCTAssertEqual(message { try game.setJoint(DistanceJoint(a: "small", length: 1), named: "mesh") },
                       "Joint mesh: a six-axis joint or coupling already has this name")
        XCTAssertEqual(message { try game.setBodyJoint(Joint(.ball, a: "small"), named: "mesh") },
                       "Joint mesh: a coupling already has this name")
        // Locking the coupled axis would leave the coupling nothing to turn.
        XCTAssertEqual(message { try game.updateBodyJoint("axleA") { $0.angular[0].motion = .locked } },
                       "Coupling mesh: twist of axleA is locked and cannot turn or slide")
        XCTAssertEqual(game.jointNames, ["axleA", "axleB", "mesh"])
        try game.setCoupling(nil, named: "mesh")
        try game.setBodyJoint(nil, named: "axleA")
        XCTAssertEqual(game.jointNames, ["axleB"])
    }

    func testBreakingAJointRemovesItsCoupling() throws {
        let game = Game(terrain: false)
        try wheels(game)
        try game.updateBodyJoint("axleB") { $0.breakForce = 50 }
        try game.setCoupling(JointCoupling(a: "axleA", b: "axleB"), named: "mesh")
        game.step()
        try game.applyImpulse(D3(0, 5, 0), to: "large")
        game.step()
        XCTAssertEqual(game.brokenJoints, ["axleB"])
        XCTAssertEqual(game.jointNames, ["axleA"])
        game.step(ticks: 5)
        XCTAssertTrue(game.brokenJoints.isEmpty)
        XCTAssertGreaterThan(game.entities["large"]!.velocity.y, 4)
    }
}
