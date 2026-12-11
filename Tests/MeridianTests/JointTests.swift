import XCTest
@testable import Meridian

final class JointTests: XCTestCase {
    private func bob(_ id: String, _ point: D3, velocity: D3 = .zero, gravity: Float = 0) -> Entity {
        Entity(id: id, position: point, scale: V3(repeating: 0.2), velocity: velocity,
               body: Body(mass: 1, restitution: 0, gravity: gravity, shape: .sphere))
    }

    func testRodPendulumLengthAndDeterministicSaveAtWorldScale() throws {
        let p = D3(1e12, 12, -1e12)
        let game = Game(terrain: false)
        try game.upsert(bob("bob", p + D3(1.2, -1.6, 0), gravity: 1))
        try game.setJoint(DistanceJoint(a: "bob", anchorB: p, length: 2), named: "pivot")
        for _ in 0..<100 {
            game.step()
            let b = try XCTUnwrap(game.entities["bob"])
            XCTAssertEqual((b.position - p).norm, 2, accuracy: 0.0005)
        }
        XCTAssertLessThan(game.entities["bob"]!.position.x, 1e12)
        let copy = Game()
        try copy.load(game.save())
        game.step(ticks: 80)
        copy.step(ticks: 80)
        XCTAssertEqual(try game.save(), try copy.save())
    }

    func testRopeSlacksAndCatchesWithoutPushing() throws {
        let game = Game(terrain: false)
        try game.upsert(bob("body", D3(0.5, 0, 0), velocity: D3(3, 0, 0)))
        try game.setJoint(DistanceJoint(a: "body", length: 2, mode: .rope), named: "line")
        game.step(ticks: 10)
        XCTAssertEqual(game.entities["body"]!.position.x, 1, accuracy: 0.0001)
        XCTAssertEqual(game.entities["body"]!.velocity.x, 3, accuracy: 0.0001)
        game.step(ticks: 50)
        XCTAssertEqual(game.entities["body"]!.position.x, 2, accuracy: 0.02)
        XCTAssertLessThanOrEqual(game.entities["body"]!.velocity.x, 0.0001)
        try game.applyImpulse(D3(-2, 0, 0), to: "body")
        game.step(ticks: 15)
        XCTAssertEqual(game.entities["body"]!.position.x, 1.5, accuracy: 0.02)
    }

    func testDampedSpringConservesPairMomentumAndSettlesAtRestLength() throws {
        let game = Game(terrain: false)
        try game.upsert(bob("A", D3(-2, 0, 0)))
        try game.upsert(bob("B", D3(2, 0, 0)))
        try game.setJoint(DistanceJoint(a: "A", b: "B", length: 2, mode: .spring, frequency: 2,
                                        dampingRatio: 0.55), named: "spring")
        game.step(ticks: 12)
        let a = game.entities["A"]!, b = game.entities["B"]!
        XCTAssertGreaterThan(a.position.x, -2)
        XCTAssertEqual(a.velocity + b.velocity, .zero)
        game.step(ticks: 150)
        XCTAssertEqual(game.entities["B"]!.position.x - game.entities["A"]!.position.x, 2, accuracy: 0.0001)
    }

    func testBreakForcePreservesMomentumAndReleasesReference() throws {
        let game = Game(terrain: false)
        try game.upsert(bob("box", D3(1, 0, 0), velocity: D3(7, 0, 0)))
        try game.setJoint(DistanceJoint(a: "box", length: 1, breakForce: 3), named: "string")
        XCTAssertFalse(game.remove("box"))
        game.step()
        XCTAssertEqual(game.brokenJoints, ["string"])
        XCTAssertTrue(game.joints.isEmpty)
        XCTAssertGreaterThan(game.entities["box"]!.velocity.x, 6.9)
        game.step()
        XCTAssertTrue(game.brokenJoints.isEmpty)
        XCTAssertTrue(game.remove("box"))
    }

    func testOffCenterRodProducesTorqueAndInvalidEditsRollback() throws {
        let game = Game(terrain: false)
        var box = Entity(id: "box", position: D3(2, 0, 0), velocity: D3(1, 0, 0), body: Body(gravity: 0))
        try game.upsert(box)
        let joint = DistanceJoint(a: "box", anchorA: D3(0, 0.4, 0), anchorB: D3(0, 0.4, 0), length: 2)
        try game.setJoint(joint, named: "strap")
        let saved = try game.save()
        box.body = Body(kind: .trigger)
        XCTAssertThrowsError(try game.upsert(box))
        XCTAssertThrowsError(try game.setJoint(DistanceJoint(a: "box", b: "box", length: 1), named: "bad"))
        XCTAssertEqual(saved, try game.save())
        game.step()
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["box"]?.body?.angularVelocity).z, 0.1)
    }

    func testConnectedCollisionOptOutAndParentedCarrierVelocity() throws {
        let game = Game(terrain: false)
        try game.upsert(bob("a", .zero))
        try game.upsert(bob("b", D3(0.15, 0, 0)))
        try game.setJoint(DistanceJoint(a: "a", b: "b", length: 0.15, collideConnected: false), named: "short")
        game.step()
        XCTAssertTrue(game.contacts.isEmpty)
        try game.setJoint(nil, named: "short")
        game.step()
        XCTAssertFalse(game.contacts.isEmpty)

        let lift = Game(terrain: false)
        try lift.upsert(Entity(id: "parent", position: D3(0, -0.5, 0), velocity: D3(0, 2, 0)))
        try lift.upsert(Entity(id: "platform", position: .zero, scale: V3(6, 1, 6), parent: "parent", solid: true))
        try lift.upsert(bob("cargo", D3(0, 0.1, 0), gravity: 1))
        lift.step(ticks: 5)
        XCTAssertEqual(lift.entities["cargo"]!.velocity.y, 2, accuracy: 0.01)
    }

    func testJointVisualFollowsAnchorsWithSlackCoilsAndRebasing() throws {
        let game = Game(terrain: false)
        let p = D3(1e12, 4, -1e12)
        game.camera.position = p + D3(0, 0, 5)
        try game.upsert(bob("weight", p))
        for mode in DistanceJoint.Mode.allCases {
            let joint = DistanceJoint(a: "weight", anchorB: p + D3(2, 0, 0), length: 2.6, mode: mode, wireRadius: 0.01)
            try game.setJoint(joint, named: "link")
            let draw = try XCTUnwrap(game.scene().allDraws.last)
            XCTAssertTrue(game.scene().allDraws.last!.mesh === draw.mesh)
            let vertices = draw.mesh.vertices
            XCTAssertTrue(vertices.allSatisfy { abs(length($0.normal) - 1) < 0.0001 })
            let start = vertices.prefix(8).reduce(V3.zero) { $0 + $1.position } / 8
            let end = vertices.suffix(9).prefix(8).reduce(V3.zero) { $0 + $1.position } / 8
            XCTAssertLessThan(length(start), 0.0001)
            XCTAssertLessThan(length(end - V3(2, 0, 0)), 0.0001)
            if mode == .rope { XCTAssertLessThan(vertices.map(\.position.y).min()!, -0.5) }
            if mode == .spring { XCTAssertGreaterThan(vertices.count, 500) }
        }
        try game.setJoint(nil, named: "link")
        XCTAssertEqual(game.scene().allDraws.count, 1)
    }
}
