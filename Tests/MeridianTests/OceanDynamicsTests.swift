import XCTest
@testable import Meridian

final class OceanDynamicsTests: XCTestCase {
    func testSphereAndTiltedBoxSettleAtTheirDisplacedVolumesAndFollowTheTide() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(level: 2, height: 0)
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(-3, 3.25, 0),
                               body: Body(mass: 0.5, shape: .sphere, buoyancy: 4)))
        try game.upsert(Entity(id: "crate", position: D3(3, 3.25, 0), scale: V3(2, 0.65, 1.6), roll: 0.22,
                               body: Body(mass: 80, buoyancy: 2)))
        // At one-quarter immersion the ball also gets half the drag of a
        // half-submerged body. Allow its final oscillations to decay.
        game.step(ticks: 960)
        let ball = try XCTUnwrap(game.entities["ball"])
        let box = try XCTUnwrap(game.entities["crate"])
        // Integrate the submerged spherical cap independently of the solver.
        let h = 2.5 - ball.position.y
        let volume = Double.pi * h * h * (0.5 - h / 3)
        XCTAssertEqual(volume / (.pi / 6), 0.25, accuracy: 0.002)
        XCTAssertEqual(box.position.y, 2, accuracy: 0.002)
        XCTAssertEqual(box.roll ?? 0, 0, accuracy: 0.002)
        XCTAssertLessThan(ball.velocity.norm + box.velocity.norm, 0.002)
        XCTAssertTrue(game.contacts.isEmpty)
        game.environment.ocean?.level = 2.7
        game.step(ticks: 12)
        XCTAssertGreaterThan(game.entities["ball"]!.position.y, ball.position.y + 0.05)
        XCTAssertGreaterThan(game.entities["crate"]!.position.y, box.position.y + 0.05)
        game.environment.ocean = nil
        game.step(ticks: 60)
        XCTAssertLessThan(game.entities["crate"]!.position.y, box.position.y)
    }

    func testBallastOnlyAppliesRightingTorqueWhileDisplacingWater() {
        let sea = Ocean(height: 0)
        func simulate(_ ballast: Float?, _ height: Double, _ angle: Float) -> RigidMotion {
            let entity = Entity(id: "float", position: D3(0, height, 0), roll: angle,
                                body: Body(shape: .sphere, buoyancy: 2, ballast: ballast))
            var rigid = RigidBody(entity)
            rigid.displaceWater(sea, seconds: 0, dt: Game.timeStep)
            return rigid.motion
        }
        let free = simulate(nil, 0, 0.5)
        let ballasted = simulate(0.62, 0, 0.5)
        XCTAssertEqual(ballasted.linear, free.linear)
        XCTAssertGreaterThan(free.linear.y, 0)
        XCTAssertEqual(free.angular, .zero)
        XCTAssertEqual(simulate(0, 0, 0.5).angular, free.angular)
        XCTAssertLessThan(ballasted.angular.z, 0)
        XCTAssertEqual(ballasted.angular.z, -simulate(0.62, 0, -0.5).angular.z, accuracy: 1e-8)
        XCTAssertEqual(simulate(0.62, 0, 0).angular, .zero)
        XCTAssertEqual(simulate(0.62, 1, 0.5).angular, .zero)
        XCTAssertEqual(simulate(0.62, 1, 0.5).linear, .zero)
    }

    func testUnballastedBodyCanRollInverted() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0)
        let drum = Body(angularVelocity: V3(0, 0, 20), shape: .sphere, buoyancy: 2)
        try game.upsert(Entity(id: "drum", position: .zero, body: drum))
        game.step(ticks: 12)
        XCTAssertLessThan(Basis(try XCTUnwrap(game.entities["drum"])).y.y, -0.95)
    }

    private func moorings(ballast: Float?) throws -> Game {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(level: -1.64, height: 0.758, wavelength: 11.9,
                                       chop: 0.814, direction: V2(-0.801, 0.61))
        for (name, x, z) in [("port", -12.0, -20.0), ("starboard", 6.5, -5.8)] {
            let hull = Body(mass: 265.7, restitution: 0.16, friction: 0.43, shape: .box, buoyancy: 2.12, ballast: ballast)
            try game.upsert(Entity(id: name, position: D3(x, -1.531, z), scale: V3(1.21, 0.852, 1.21), body: hull))
            let spring = DistanceJoint(a: name, anchorA: D3(0, -0.39, 0), anchorB: D3(x, -5.68, z),
                                       length: 3.57, mode: .spring, frequency: 0.568, dampingRatio: 0.697)
            try game.setJoint(spring, named: name)
        }
        return game
    }

    func testMooredBuoysRetainHeaveAndReplayExactlyThroughWavePeaks() throws {
        let free = try moorings(ballast: nil)
        let weighted = try moorings(ballast: 0.62)
        let copy = Game(terrain: false)
        let ticks = 1200, split = 103
        struct Motion {
            var tilt2 = 0.0, peak = 0.0, speed2 = 0.0
            mutating func add(_ body: Entity) {
                let tilt = acos(min(1, max(-1, Basis(body).y.y))) * 180 / Double.pi
                tilt2 += tilt * tilt
                peak = max(peak, tilt)
                speed2 += body.velocity.y * body.velocity.y
            }
        }
        var ordinary = [Motion(), Motion()], stable = ordinary
        for tick in 1...ticks {
            free.step()
            weighted.step()
            for (i, id) in ["port", "starboard"].enumerated() {
                ordinary[i].add(free.entities[id]!)
                stable[i].add(weighted.entities[id]!)
            }
            if tick == split { try copy.load(weighted.save()) }
        }
        for i in stable.indices {
            let tilt = sqrt(stable[i].tilt2 / Double(ticks))
            XCTAssertTrue((10...16).contains(tilt))
            XCTAssertLessThan(stable[i].peak, 35)
            XCTAssertGreaterThan(ordinary[i].peak, 45)
            XCTAssertGreaterThan(sqrt(stable[i].speed2 / ordinary[i].speed2), 0.85)
        }
        copy.step(ticks: ticks - split)
        XCTAssertEqual(try weighted.save(), try copy.save())
        XCTAssertEqual(weighted.oceanSample(x: -12, z: -20), copy.oceanSample(x: -12, z: -20))
    }
}
