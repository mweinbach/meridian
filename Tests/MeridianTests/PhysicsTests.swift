import Foundation
import XCTest
@testable import Meridian

final class PhysicsTests: XCTestCase {
    func testImpulseUsesRotatedPrincipalMomentsAndPersists() throws {
        let game = Game(terrain: false)
        let center = D3(1e12, 0, -1e12)
        let box = Entity(id: "box", position: center, scale: V3(2, 1, 3), yaw: .pi / 2,
                         body: Body(mass: 2, gravity: 0))
        try game.upsert(box)
        try game.applyImpulse(D3(0, 4, 0), to: box.id, at: center + D3(0, 0, 1))
        let state = try XCTUnwrap(game.entities[box.id])
        XCTAssertEqual(state.velocity, D3(0, 2, 0))
        let omega = try XCTUnwrap(state.body?.angularVelocity)
        // The local Z axis points west. Izz = mass * (width² + height²) / 12.
        XCTAssertEqual(omega.x, -4.8, accuracy: 0.00001)
        XCTAssertEqual(omega.z, 0, accuracy: 0.00001)
        XCTAssertThrowsError(try game.applyImpulse(D3(0, 1, 0), to: box.id, at: D3(.nan, 0, 0)))
        XCTAssertEqual(game.entities[box.id], state)
        game.step()
        XCTAssertEqual(try XCTUnwrap(game.entities[box.id]?.roll), 0.08, accuracy: 0.00001)
        let restored = Game(terrain: false)
        try restored.load(game.save())
        restored.step(ticks: 8)
        game.step(ticks: 8)
        XCTAssertEqual(restored.entities, game.entities)
    }

    func testTumblingBoxConservesWorldAngularMomentum() throws {
        let game = Game(terrain: false)
        let initial = V3(1, 2, 3)
        let box = Entity(id: "box", position: .zero, scale: V3(1, 2, 3),
                         body: Body(gravity: 0, angularVelocity: initial))
        try game.upsert(box)
        game.step(ticks: 30)
        let result = try XCTUnwrap(game.entities[box.id])
        let spin = try XCTUnwrap(result.body?.angularVelocity)
        XCTAssertGreaterThan(length(spin - initial), 0.1)
        let basis = Basis(result)
        let moments = D3(13, 10, 5) / 12
        let momentum = basis.rotate(basis.inverse(D3(spin)) * moments)
        XCTAssertLessThan((momentum - D3(initial) * moments).norm, 0.0001)
    }

    func testContinuousCollisionThroughSensorBeforeThinBarrier() throws {
        // A triangle mesh is never dynamic; every other shape is cast.
        for shape in Body.Shape.allCases where shape != .mesh {
            let game = Game(terrain: false)
            try game.upsert(Entity(id: "barrier", position: .zero, scale: V3(8, 8, 0.005), solid: true))
            try game.upsert(Entity(id: "sensor", position: D3(0, 0, 0.7), scale: V3(4, 4, 0.002),
                                   body: Body(kind: .trigger)))
            let body = Body(mass: 2, restitution: 0, friction: 0, gravity: 0, shape: shape)
            try game.upsert(Entity(id: "fast", position: D3(0, 0, 1.5), scale: V3(repeating: 0.12),
                                   velocity: D3(0, 0, -900), body: body))
            game.step()
            let hit = try XCTUnwrap(game.contacts.first { !$0.trigger })
            XCTAssertEqual(hit.impulse, 1800, accuracy: 0.1)
            XCTAssertEqual(hit.point.z, 0.0025, accuracy: 0.0001)
            XCTAssertEqual(try XCTUnwrap(game.contacts.first { $0.trigger }).impulse, 0)
            let result = try XCTUnwrap(game.entities["fast"])
            XCTAssertEqual(result.position.z, 0.0625, accuracy: 0.0001)
            XCTAssertEqual(result.velocity.z, 0, accuracy: 0.001)
        }
    }

    func testSphereClearsRoundedCornerAndUsesMinimumDiameter() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "target", position: .zero, solid: true))
        try game.upsert(Entity(id: "ball", position: D3(0.8, 0.9, 2), scale: V3(2, 0.8, 1),
                               velocity: D3(0, 0, -300), body: Body(gravity: 0, shape: .sphere)))
        game.step()
        XCTAssertTrue(game.contacts.isEmpty)
        XCTAssertEqual(game.entities["ball"]?.position, D3(0.8, 0.9, -3))
    }

    func testOffCenterCollisionSpinsTargetAndConservesMomentum() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "target", position: .zero, scale: V3(1, 2, 1),
                               body: Body(mass: 2, restitution: 1, friction: 0, gravity: 0)))
        try game.upsert(Entity(id: "ball", position: D3(-1, 0.7, 0), scale: V3(repeating: 0.2),
                               velocity: D3(30, 0, 0), body: Body(restitution: 1, friction: 0, gravity: 0, shape: .sphere)))
        game.step()
        let target = try XCTUnwrap(game.entities["target"])
        let ball = try XCTUnwrap(game.entities["ball"])
        let spin = try XCTUnwrap(target.body?.angularVelocity)
        XCTAssertLessThan(spin.z, -1)
        XCTAssertEqual(ball.velocity.x + 2 * target.velocity.x, 30, accuracy: 0.00001)
        let hit = try XCTUnwrap(game.contacts.first)
        XCTAssertEqual(Double(hit.impulse), 2 * target.velocity.x, accuracy: 0.001)
        XCTAssertEqual(hit.point.y, 0.7, accuracy: 0.0001)
    }

    func testFrictionTurnsSlidingIntoRolling() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "road", position: D3(0, -0.5, 0), scale: V3(20, 1, 8), solid: true))
        try game.upsert(Entity(id: "ball", position: D3(0, 0.5, 0), velocity: D3(4, 0, 0),
                               body: Body(restitution: 0, friction: 1, shape: .sphere)))
        game.step(ticks: 25)
        let ball = try XCTUnwrap(game.entities["ball"])
        let spin = try XCTUnwrap(ball.body?.angularVelocity)
        XCTAssertEqual(ball.velocity.x, 4 * 5.0 / 7, accuracy: 0.003)
        XCTAssertEqual(ball.velocity.x + 0.5 * Double(spin.z), 0, accuracy: 0.003)
    }

    func testSettledFrictionRetainsFiniteOrientationWhenAngularCorrectionsUnderflow() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "deck", position: D3(0, -0.5, 0), scale: V3(10, 1, 10), solid: true))
        // Residual tangent motion much smaller than machine precision for a
        // metre-sized crate must not corrupt its transform or a saved world.
        let crate = Entity(id: "cargo", position: D3(0, 0.45, 0), scale: V3(0.98, 0.9, 0.95),
                           yaw: -0.18, velocity: D3(1e-180, 0, -1e-180), body: Body(mass: 10))
        try game.upsert(crate)
        game.step(ticks: 180)
        let settled = try XCTUnwrap(game.entities[crate.id])
        XCTAssertEqual(settled.yaw, crate.yaw, accuracy: 0.001)
        XCTAssertEqual(settled.position.y, 0.45, accuracy: 0.001)
        let copy = Game()
        try copy.load(game.save())
        XCTAssertEqual(copy.entities[crate.id], settled)
    }

    func testStationaryContactsWakeOnImpulseAndParentEdits() throws {
        let game = Game(terrain: false)
        var parent = Entity(id: "lift", position: D3(0, -0.5, 0))
        try game.upsert(parent)
        try game.upsert(Entity(id: "deck", position: .zero, scale: V3(4, 1, 4), parent: "lift", solid: true))
        try game.upsert(Entity(id: "box", position: D3(0, 0.5, 0), body: Body(restitution: 0)))
        game.step(ticks: 60)
        let rest = try XCTUnwrap(game.entities["box"])
        game.step(ticks: 60)
        XCTAssertEqual(rest, game.entities["box"])
        XCTAssertEqual(Double(try XCTUnwrap(game.contacts.first).impulse), 9.80665 / 60, accuracy: 0.001)
        try game.applyImpulse(D3(0, 1, 0), to: "box")
        game.step(ticks: 3)
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["box"]).position.y, 0.53)
        game.step(ticks: 60)
        parent.velocity = D3(0, -2, 0)
        try game.upsert(parent)
        game.step(ticks: 30)
        XCTAssertLessThan(try XCTUnwrap(game.entities["box"]).position.y, 0)
    }

    func testStackRemainsSupportedAfterSettling() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "base", position: D3(0, -0.5, 0), scale: V3(6, 1, 6), solid: true))
        for i in 0..<3 {
            try game.upsert(Entity(id: "crate\(i)", position: D3(0, Double(i) + 0.5, 0),
                                   yaw: Float(i) * 0.19, body: Body(restitution: 0)))
        }
        game.step(ticks: 60)
        for i in 0..<3 {
            let body = try XCTUnwrap(game.entities["crate\(i)"])
            XCTAssertEqual(body.position.y, Double(i) + 0.5, accuracy: 0.005)
            XCTAssertEqual(body.velocity.y, 0, accuracy: 0.01)
        }
        let support = try XCTUnwrap(game.contacts.first { $0.a == "base" || $0.b == "base" })
        XCTAssertEqual(Double(support.impulse), 3 * 9.80665 * Game.timeStep, accuracy: 0.02)
    }

    func testTiltedColliderMatchesCharacterSupportAndSphereTrigger() throws {
        let beam = Entity(id: "beam", position: .zero, scale: V3(6, 0.2, 2), solid: true, roll: .pi / 2)
        let top = CharacterController.spawnHeight(under: D3(0, 5, 0), obstacles: [beam])
        XCTAssertEqual(try XCTUnwrap(top), 3, accuracy: 0.001)
        XCTAssertNil(CharacterController.spawnHeight(under: D3(1, 5, 0), obstacles: [beam]))
        let player = CharacterController(mode: .firstPerson, feet: .zero)
        var sensor = Entity(id: "sensor", position: D3(0.7, 2.25, 0), body: Body(kind: .trigger, shape: .sphere))
        XCTAssertFalse(player.overlapsTrigger(sensor))
        sensor.position.y = 2.1
        XCTAssertTrue(player.overlapsTrigger(sensor))
        let game = Game(terrain: false)
        try game.upsert(beam)
        try game.upsert(Entity(id: "tip", position: D3(0, 2, 0), body: Body(kind: .trigger)))
        game.step()
        XCTAssertTrue(game.contacts.contains { $0.trigger })
    }

    func testSculptedSupportRaisesBodyWithoutLaunchingIt() throws {
        let game = Game(terrain: true)
        try game.sculpt(TerrainEdit(center: .zero, radius: 4, mode: .flatten, value: 1))
        try game.upsert(Entity(id: "ball", position: D3(0, 1.5, 0), body: Body(shape: .sphere)))
        game.step()
        try game.sculpt(TerrainEdit(center: .zero, radius: 4, mode: .flatten, value: 2))
        game.step(ticks: 2)
        let ball = try XCTUnwrap(game.entities["ball"])
        XCTAssertEqual(ball.position.y, 2.5, accuracy: 0.001)
        XCTAssertEqual(ball.velocity.y, 0, accuracy: 0.001)
        XCTAssertTrue(game.contacts.contains { $0.b.isEmpty && $0.impulse > 0 })
    }
}
