import XCTest
@testable import Meridian

func jointBox(_ id: String, _ p: D3, size: V3 = V3(0.4, 0.2, 0.2), mass: Float = 1, velocity: D3 = .zero,
              spin: V3? = nil, gravity: Float = 0, kind: Body.Kind = .dynamic) -> Entity {
    Entity(id: id, position: p, scale: size, velocity: velocity,
           body: Body(kind: kind, mass: mass, restitution: 0, gravity: gravity, angularVelocity: spin))
}

/// Each kind removes the freedoms it names and no others.
final class SixAxisJointTests: XCTestCase {
    private func state(_ game: Game, _ name: String) throws -> JointState { try XCTUnwrap(game.jointState(named: name)) }

    func testBallHoldsOnePointAndLeavesAllThreeTurns() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("arm", D3(0.5, 2, 0), spin: V3(4, 2, 3), gravity: 1))
        try game.setBodyJoint(game.joint(.ball, a: "arm", anchor: D3(0, 2, 0)), named: "pivot")
        var turned = D3.zero
        for _ in 0..<300 {
            game.step()
            let now = try state(game, "pivot")
            XCTAssertLessThan(now.error, 0.0002)
            XCTAssertEqual(now.angularError, 0)
            for k in 0..<3 { turned[k] = max(turned[k], abs(now.axes[3 + k].value)) }
        }
        XCTAssertGreaterThan(turned.min(), 0.1)
        XCTAssertEqual(((game.entities["arm"]!.position - D3(0, 2, 0)).norm), 0.5, accuracy: 0.0005)
    }

    func testHingeLeavesOnlyTheTurnAboutItsPin() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("arm", D3(0.5, 2, 0), spin: V3(4, 2, 3), gravity: 1))
        try game.setBodyJoint(game.joint(.hinge, a: "arm", anchor: D3(0, 2, 0), axis: D3(0, 0, 1)), named: "pivot")
        var swept = 0.0
        for _ in 0..<300 {
            game.step()
            let now = try state(game, "pivot")
            XCTAssertLessThan(now.error, 0.0002)
            XCTAssertLessThan(now.angularError, 0.0002)
            swept = max(swept, abs(now.axes[3].value))
        }
        XCTAssertGreaterThan(swept, 1)
        XCTAssertEqual(game.entities["arm"]!.position.z, 0, accuracy: 0.0002)
    }

    func testSliderLeavesOnlyTravelAlongItsRail() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("block", D3(0, 4, 0), velocity: D3(1, 1, 1), spin: V3(1, 1, 1)))
        try game.setBodyJoint(game.joint(.slider, a: "block", anchor: D3(0, 4, 0)), named: "rail")
        game.step(ticks: 120)
        let now = try state(game, "rail"), block = game.entities["block"]!
        XCTAssertLessThan(now.error, 0.0002)
        XCTAssertLessThan(now.angularError, 0.0002)
        XCTAssertEqual(block.position.x, 2, accuracy: 0.001)
        XCTAssertEqual(now.axes[0].rate, 1, accuracy: 0.0001)
        XCTAssertEqual(block.position.y, 4, accuracy: 0.0002)
        XCTAssertEqual(block.position.z, 0, accuracy: 0.0002)
    }

    func testFixedCarriesWeightAndMomentWithoutMoving() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("shelf", D3(0, 2, 0), mass: 2, gravity: 1))
        try game.setBodyJoint(game.joint(.fixed, a: "shelf", anchor: D3(-0.2, 2, 0)), named: "weld")
        game.step(ticks: 120)
        let now = try state(game, "weld"), weight = 2 * game.physics.gravity
        XCTAssertLessThan(now.error, 0.0001)
        XCTAssertLessThan(now.angularError, 0.0001)
        XCTAssertEqual(now.force, weight, accuracy: 0.001)
        XCTAssertEqual(now.torque, weight * 0.2, accuracy: 0.001)
        XCTAssertEqual(game.entities["shelf"]!.position.y, 2, accuracy: 0.0001)
    }

    func testFixedPairKeepsRelativePoseAndMomentum() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("a", D3(0, 2, 0), mass: 1))
        try game.upsert(jointBox("b", D3(0.6, 2, 0), mass: 3))
        try game.setBodyJoint(game.joint(.fixed, a: "a", b: "b", anchor: D3(0.3, 2, 0)), named: "weld")
        try game.applyImpulse(D3(0, 2, 1), to: "a")
        game.step(ticks: 200)
        let a = game.entities["a"]!, b = game.entities["b"]!
        XCTAssertEqual((b.position - a.position).norm, 0.6, accuracy: 0.0003)
        XCTAssertLessThan(try state(game, "weld").angularError, 0.0003)
        let momentum = a.velocity + b.velocity * 3
        XCTAssertEqual(momentum.x, 0, accuracy: 1e-9)
        XCTAssertEqual(momentum.y, 2, accuracy: 1e-9)
        XCTAssertEqual(momentum.z, 1, accuracy: 1e-9)
    }

    func testConeTwistStaysInsideItsConeAndItsTwistRange() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("limb", D3(0.5, 3, 0), spin: V3(5, 3, 4), gravity: 1))
        var joint = try game.joint(.coneTwist, a: "limb", anchor: D3(0, 3, 0))
        joint.angular[0].limit = Joint.Limit(lower: -0.3, upper: 0.3)
        joint.angular[1].limit = Joint.Limit(lower: -0.6, upper: 0.6)
        joint.angular[2].limit = Joint.Limit(lower: -0.4, upper: 0.4)
        try game.setBodyJoint(joint, named: "shoulder")
        var touched = false
        for _ in 0..<400 {
            game.step()
            let now = try state(game, "shoulder")
            XCTAssertLessThan(now.error, 0.0005)
            XCTAssertLessThan(now.swing, try XCTUnwrap(now.swingLimit) + 0.01)
            XCTAssertLessThan(abs(now.axes[3].value), 0.31)
            if now.axes[4].stop == .upper { touched = true }
        }
        XCTAssertTrue(touched)
        // The ellipse is wider about Y than about Z.
        let pose = game.jointPose(joint)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(pose.coneLimit(joint)), 0.4 - 1e-9)
        XCTAssertLessThanOrEqual(try XCTUnwrap(pose.coneLimit(joint)), 0.6 + 1e-9)
    }

    func testUniversalPassesTwistAndLeavesBothSwings() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("shaft", D3(0.5, 3, 0), spin: V3(6, 2, 2)))
        try game.setBodyJoint(game.joint(.universal, a: "shaft", anchor: D3(0, 3, 0)), named: "cross")
        var swung = 0.0
        for _ in 0..<200 {
            game.step()
            let now = try state(game, "cross")
            XCTAssertLessThan(now.error, 0.0003)
            XCTAssertLessThan(abs(now.axes[3].value), 0.0005)
            swung = max(swung, now.swing)
        }
        XCTAssertGreaterThan(swung, 0.3)
    }

    func testWheelSpinsOnItsAxleAndTravelsOnlyWithinItsSuspension() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("wheel", D3(0, 3, 0), size: V3(0.4, 0.4, 0.4), velocity: D3(0.3, 2, 0.3), spin: V3(9, 1, 1)))
        try game.setBodyJoint(game.joint(.wheel, a: "wheel", anchor: D3(0, 3, 0)), named: "hub")
        var spun = false
        for _ in 0..<120 {
            game.step()
            let now = try state(game, "hub")
            XCTAssertLessThan(now.error, 0.0005)
            XCTAssertLessThan(now.angularError, 0.0005)
            XCTAssertLessThan(abs(now.axes[1].value), 0.1005)
            if abs(now.axes[3].rate) > 8 { spun = true }
        }
        let now = try state(game, "hub")
        XCTAssertEqual(now.axes[1].value, 0.1, accuracy: 0.001)
        XCTAssertEqual(now.axes[1].stop, .upper)
        XCTAssertTrue(spun)
        XCTAssertEqual(game.entities["wheel"]!.position.x, 0, accuracy: 0.0005)
    }

    func testSixAxisJointTakesEachAxisFreeLimitedOrLocked() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("stage", D3(0, 3, 0), velocity: D3(1, 1, 1), spin: V3(2, 2, 2)))
        var joint = try game.joint(.sixDOF, a: "stage", anchor: D3(0, 3, 0))
        joint.linear[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: -0.25, upper: 0.25))
        joint.linear[2] = Joint.Axis(.locked)
        joint.angular[0] = Joint.Axis(.locked)
        joint.angular[2] = Joint.Axis(.locked)
        try game.setBodyJoint(joint, named: "stage")
        game.step(ticks: 150)
        let now = try state(game, "stage"), stage = game.entities["stage"]!
        XCTAssertEqual(now.axes[0].value, 0.25, accuracy: 0.001)
        XCTAssertEqual(stage.position.y, 3 + 2.5, accuracy: 0.01)
        XCTAssertEqual(stage.position.z, 0, accuracy: 0.0005)
        XCTAssertLessThan(now.angularError, 0.0005)
        XCTAssertGreaterThan(abs(now.axes[4].rate), 1.5)
    }

    func testJointBetweenTwoBodiesUsesAuthoredFramesOnEachSide() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "base", position: D3(0, 1, 0), scale: V3(2, 0.2, 2), solid: true))
        try game.upsert(jointBox("lid", D3(0.5, 1.2, 0), size: V3(1, 0.1, 1), gravity: 1))
        var hinge = Joint(.hinge, a: "lid", b: "base")
        hinge.frameA = Joint.Frame(position: D3(-0.5, 0, 0), rotation: Quaternion(axis: D3(0, 1, 0), angle: .pi / 2))
        hinge.frameB = Joint.Frame(position: D3(0, 0.2, 0), rotation: Quaternion(axis: D3(0, 1, 0), angle: .pi / 2))
        hinge.collideConnected = true
        try game.setBodyJoint(hinge, named: "lid")
        try game.applyImpulse(D3(0, 3, 0), to: "lid")
        var raised = 0.0
        for _ in 0..<240 {
            game.step()
            let now = try state(game, "lid")
            XCTAssertLessThan(now.error, 0.0005)
            raised = max(raised, abs(now.axes[3].value))
        }
        XCTAssertGreaterThan(raised, 0.5)
        // The lid falls back and rests on the base it is hinged to: one edge
        // on the pin at 1.2, the other on the base's top at 1.1.
        XCTAssertEqual(game.entities["lid"]!.position.y, 1.175, accuracy: 0.01)
        XCTAssertEqual(game.bodyJoints["lid"], hinge)
    }
}
