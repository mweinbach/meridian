import XCTest
@testable import Meridian

/// Limits, motors, springs, friction and breaking against their closed forms.
final class JointDriveTests: XCTestCase {
    private func state(_ game: Game, _ name: String) throws -> JointState { try XCTUnwrap(game.jointState(named: name)) }

    /// A rotor on a world hinge about Z through its own centre.
    private func rotor(_ game: Game, _ change: (inout Joint) -> Void = { _ in }, spin: Float = 0) throws {
        try game.upsert(jointBox("rotor", D3(0, 5, 0), size: V3(0.4, 0.4, 0.4), mass: 3, spin: V3(0, 0, spin)))
        var hinge = try game.joint(.hinge, a: "rotor", anchor: D3(0, 5, 0), axis: D3(0, 0, 1))
        change(&hinge)
        try game.setBodyJoint(hinge, named: "axle")
    }
    /// 3 kg cube of side 0.4 about a centroidal axis: m (a² + a²) / 12.
    private let inertia = 0.08

    func testRigidLimitStopsExactlyAtItsEdgeWithoutBounce() throws {
        let game = Game(terrain: false)
        try rotor(game, { $0.angular[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: -0.5, upper: 0.5)) }, spin: 6)
        var most = 0.0
        for _ in 0..<60 {
            game.step()
            most = max(most, try state(game, "axle").axes[3].value)
        }
        let now = try state(game, "axle")
        XCTAssertLessThan(most, 0.5005)
        XCTAssertEqual(now.axes[3].value, 0.5, accuracy: 0.0005)
        XCTAssertEqual(now.axes[3].rate, 0, accuracy: 1e-6)
        XCTAssertEqual(now.axes[3].stop, .upper)
    }

    func testLimitRestitutionReturnsThatShareOfTheSpeed() throws {
        let game = Game(terrain: false)
        try rotor(game, { $0.angular[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: -0.5, upper: 0.5, restitution: 0.6)) },
                  spin: 6)
        game.step(ticks: 8)
        XCTAssertEqual(try state(game, "axle").axes[3].rate, -3.6, accuracy: 0.001)
        game.step(ticks: 30)
        // Back across the range and off the other stop: 3.6 · 0.6.
        XCTAssertEqual(try state(game, "axle").axes[3].rate, 2.16, accuracy: 0.001)
    }

    func testSoftLimitPushesBackInProportionPastTheRange() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("block", D3(0, 4, 0), mass: 2, gravity: 1))
        var rail = try game.joint(.slider, a: "block", anchor: D3(0, 4, 0), axis: D3(0, -1, 0))
        rail.linear[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: -1, upper: 0.2, stiffness: 400, damping: 12))
        try game.setBodyJoint(rail, named: "rail")
        game.step(ticks: 600)
        // The buffer carries the weight where its spring force equals it.
        let sag = 2 * game.physics.gravity / 400
        XCTAssertEqual(try state(game, "rail").axes[0].value, 0.2 + sag, accuracy: 0.02 * sag)
        XCTAssertEqual(try state(game, "rail").axes[0].load, -2 * game.physics.gravity, accuracy: 0.01)
        XCTAssertEqual(try state(game, "rail").axes[0].stop, .upper)
    }

    func testMotorReachesItsSpeedAtTheRateItsTorqueAllows() throws {
        let game = Game(terrain: false)
        try rotor(game) { $0.angular[0].motor = Joint.Motor(velocity: 3, maxForce: 0.2) }
        for tick in 1...100 {
            game.step()
            let now = try state(game, "axle"), time = Double(tick) / 60
            XCTAssertEqual(now.axes[3].rate, min(3, 0.2 / inertia * time), accuracy: 0.0001)
            XCTAssertLessThanOrEqual(abs(now.axes[3].load), 0.2 + 1e-9)
        }
        XCTAssertEqual(try state(game, "axle").axes[3].load, 0, accuracy: 1e-6)
    }

    func testMotorStallsAgainstALoadBeyondItsTorque() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("arm", D3(0.5, 5, 0), size: V3(1, 0.1, 0.1), mass: 2, gravity: 1))
        var hinge = try game.joint(.hinge, a: "arm", anchor: D3(0, 5, 0), axis: D3(0, 0, 1))
        // Holding the arm level takes m g L / 2 = 9.8 N·m.
        hinge.angular[0].motor = Joint.Motor(velocity: 0, maxForce: 12)
        try game.setBodyJoint(hinge, named: "elbow")
        game.step(ticks: 60)
        XCTAssertEqual(try state(game, "elbow").axes[3].value, 0, accuracy: 0.001)
        XCTAssertEqual(abs(try state(game, "elbow").axes[3].load), 2 * game.physics.gravity * 0.5, accuracy: 0.01)
        try game.updateBodyJoint("elbow") { $0.angular[0].motor = Joint.Motor(velocity: 0, maxForce: 5) }
        game.step(ticks: 30)
        XCTAssertLessThan(try state(game, "elbow").axes[3].value, -0.2)
    }

    /// Released 0.1 m from its target at rest. The step is exact in frequency and decay
    /// and half a substep late, because a body moves before it is solved.
    func testSpringFollowsTheDampedOscillatorItNames() throws {
        for (frequency, ratio) in [(1.5, 0.1), (4.0, 0.3), (2.0, 1.0), (8.0, 0.5), (1.0, 2.0), (3.0, 0.0)] {
            let game = Game(terrain: false)
            try game.upsert(jointBox("mass", D3(0, 2, 0), mass: 2))
            var rail = try game.joint(.slider, a: "mass", anchor: D3(0, 2, 0))
            rail.linear[0].spring = Joint.Spring(target: 0.1, frequency: frequency, dampingRatio: ratio)
            try game.setBodyJoint(rail, named: "rail")
            let w = 2 * Double.pi * frequency
            var worst = 0.0
            for tick in 1...150 {
                game.step()
                let t = Double(tick) / 60 - 0.5 / 240
                let exact: Double
                if ratio < 1 {
                    let wd = w * (1 - ratio * ratio).squareRoot()
                    exact = exp(-ratio * w * t) * (cos(wd * t) + ratio * w / wd * sin(wd * t))
                } else if ratio == 1 {
                    exact = (1 + w * t) * exp(-w * t)
                } else {
                    let s = w * (ratio * ratio - 1).squareRoot()
                    exact = exp(-ratio * w * t) * (cosh(s * t) + ratio * w / s * sinh(s * t))
                }
                worst = max(worst, abs(try state(game, "rail").axes[0].value - 0.1 + 0.1 * exact))
            }
            XCTAssertLessThan(worst, 0.1 * 0.006, "\(frequency) Hz at ratio \(ratio)")
        }
    }

    func testPhysicalSpringSettlesWhereStiffnessBalancesWeight() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("mass", D3(0, 2, 0), mass: 2, gravity: 1))
        var rail = try game.joint(.slider, a: "mass", anchor: D3(0, 2, 0), axis: D3(0, 1, 0))
        rail.linear[0].spring = Joint.Spring(target: 0.1, stiffness: 500, damping: 8)
        try game.setBodyJoint(rail, named: "rail")
        game.step(ticks: 600)
        // A damper softens the static deflection by about half the share of
        // speed it removes per substep: 8 / (2 · 240 · 2 kg), under one percent.
        let sag = 2 * game.physics.gravity / 500
        XCTAssertEqual(try state(game, "rail").axes[0].value, 0.1 - sag, accuracy: 0.01 * sag)
    }

    func testServoIsStableAtAnyStiffness() throws {
        for stiffness in [1e2, 1e5, 1e8, 1e12] {
            let game = Game(terrain: false)
            try game.upsert(jointBox("arm", D3(0.5, 5, 0), size: V3(1, 0.1, 0.1), mass: 2, gravity: 1))
            var hinge = try game.joint(.hinge, a: "arm", anchor: D3(0, 5, 0), axis: D3(0, 0, 1))
            hinge.angular[0].spring = Joint.Spring(target: 0.8, stiffness: stiffness, damping: stiffness / 50)
            try game.setBodyJoint(hinge, named: "servo")
            var most = 0.0
            for _ in 0..<600 {
                game.step()
                most = max(most, abs(try state(game, "servo").axes[3].rate))
            }
            XCTAssertLessThan(most, 60, "stiffness \(stiffness)")
            let droop = 2 * game.physics.gravity * 0.5 * cos(0.8) / stiffness
            XCTAssertEqual(try state(game, "servo").axes[3].value, 0.8 - droop, accuracy: 0.02 + 0.1 * droop, "stiffness \(stiffness)")
            // A spring at rest under load keeps the speed gravity is about to take away.
            XCTAssertLessThan(abs(try state(game, "servo").axes[3].rate), 0.05, "stiffness \(stiffness)")
        }
    }

    func testOrientationDriveTurnsABallJointToItsTarget() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("limb", D3(0.5, 3, 0)))
        var ball = try game.joint(.ball, a: "limb", anchor: D3(0, 3, 0))
        let target = Quaternion(axis: D3(1, 2, 3) / D3(1, 2, 3).norm, angle: 0.9)
        ball.drive = Joint.OrientationDrive(target: target, spring: Joint.Spring(target: 0, frequency: 3, dampingRatio: 1))
        try game.setBodyJoint(ball, named: "shoulder")
        game.step(ticks: 180)
        let pose = game.jointPose(ball)
        XCTAssertLessThan(pose.error(from: target).norm, 0.002)
    }

    func testFrictionBringsAFreeAxisToRestAtItsTorque() throws {
        let game = Game(terrain: false)
        try rotor(game, { $0.angular[0].friction = 0.4 }, spin: 6)
        // Deceleration 0.4 / 0.08 = 5 rad/s²: at rest after 1.2 s.
        game.step(ticks: 36)
        XCTAssertEqual(try state(game, "axle").axes[3].rate, 3, accuracy: 0.001)
        game.step(ticks: 60)
        XCTAssertEqual(try state(game, "axle").axes[3].rate, 0, accuracy: 1e-9)
    }

    func testJointBreaksAtItsStatedForceAndReportsIt() throws {
        let game = Game(terrain: false)
        let weight = 2 * game.physics.gravity
        for (n, limit) in [weight * 0.97, weight * 1.03].enumerated() {
            try game.upsert(jointBox("w\(n)", D3(Double(n) * 2, 2, 0), mass: 2, gravity: 1))
            var joint = try game.joint(.fixed, a: "w\(n)", anchor: D3(Double(n) * 2, 2.1, 0))
            joint.breakForce = limit
            try game.setBodyJoint(joint, named: "j\(n)")
        }
        game.step()
        XCTAssertEqual(game.brokenJoints, ["j0"])
        XCTAssertEqual(game.bodyJoints.keys.sorted(), ["j1"])
        game.step(ticks: 60)
        XCTAssertTrue(game.brokenJoints.isEmpty)
        XCTAssertEqual(game.bodyJoints.keys.sorted(), ["j1"])
        XCTAssertLessThan(game.entities["w0"]!.position.y, 0)
        XCTAssertEqual(game.entities["w1"]!.position.y, 2, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(try state(game, "j1").strain), 1 / 1.03, accuracy: 0.001)
        XCTAssertTrue(game.remove("w0"))
        XCTAssertFalse(game.remove("w1"))
    }

    func testJointBreaksAtItsStatedTorqueAndKeepsTheRestOfTheMomentum() throws {
        let game = Game(terrain: false)
        try game.upsert(jointBox("bar", D3(0.5, 2, 0), size: V3(1, 0.1, 0.1), mass: 2))
        var weld = try game.joint(.fixed, a: "bar", anchor: D3(0, 2, 0))
        weld.breakTorque = 3
        try game.setBodyJoint(weld, named: "weld")
        // A load is what a solver substep carries: 2 N·m for 1/240 s about
        // the weld holds, 4 N·m does not.
        try game.applyImpulse(D3(0, 2.0 / 240, 0), to: "bar", at: D3(1, 2, 0))
        game.step()
        XCTAssertTrue(game.brokenJoints.isEmpty)
        try game.applyImpulse(D3(0, 4.0 / 240, 0), to: "bar", at: D3(1, 2, 0))
        game.step()
        XCTAssertEqual(game.brokenJoints, ["weld"])
        XCTAssertGreaterThan(game.entities["bar"]!.velocity.y, 0)
    }
}
