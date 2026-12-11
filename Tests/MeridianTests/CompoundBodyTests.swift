import Foundation
import XCTest
@testable import Meridian

final class CompoundBodyTests: XCTestCase {
    private func host(_ game: Game, position: D3 = .zero, speed: D3 = .zero, spin: V3? = nil,
                      gravity: Float = 0, mass: Float = 3) throws {
        try game.upsert(Entity(id: "Root", position: position, velocity: speed,
                               body: Body(mass: mass, restitution: 0, friction: 0.6, gravity: gravity,
                                          angularVelocity: spin)))
    }

    private func momentum(_ game: Game, _ ids: [String]) throws -> (linear: D3, angular: D3, energy: Double) {
        var p = D3.zero, l = D3.zero, e = 0.0
        for key in ids {
            let report = try XCTUnwrap(game.bodyReport(key))
            p += report.momentum
            l += report.angularMomentum + report.position.crossed(with: report.momentum)
            e += report.kineticEnergy
        }
        return (p, l, e)
    }

    func testNestedFixtureTransfersImpulseAndTorqueWithoutAddingMass() throws {
        let game = Game(terrain: false)
        try host(game)
        try game.setPhysicalMaterial(PhysicalMaterial(density: 700, youngModulus: 9e9, friction: 0,
                                                       restitution: 0.5), named: "Liner")
        try game.upsert(Entity(id: "Bracket", position: D3(0, 0.75, 0), parent: "Root"))
        var pad = Entity(id: "Pad", position: D3(0, 0.2, 0), scale: V3(0.08, 0.74, 0.75),
                         parent: "Bracket", hidden: true, solid: true, surface: .wood)
        pad.physicalMaterial = "Liner"
        try game.upsert(pad)
        let shot = Entity(id: "Shot", position: D3(-0.22, 0.95, 0), scale: V3(repeating: 0.2),
                          velocity: D3(16, 0, 0), body: Body(mass: 1, restitution: 0.5, friction: 0,
                                                           gravity: 0, shape: .sphere), surface: .metal)
        try game.upsert(shot)
        let before = try momentum(game, ["Root", "Shot"])
        XCTAssertEqual(game.dynamicOwner(of: "Pad"), "Root")
        game.step()
        let after = try momentum(game, ["Root", "Shot"])
        XCTAssertLessThan((after.linear - before.linear).norm, 1e-8)
        XCTAssertLessThan((after.angular - before.angular).norm, 2e-5)
        let event = try XCTUnwrap(game.contacts.first { $0.a == "Pad" && $0.b == "Shot" })
        XCTAssertEqual(event.ownerA, "Root")
        XCTAssertNil(event.ownerB)
        // The unit cube's Izz is 3/6 kg m², and the lever is 0.95 m.
        let reduced = 1 / (1.0 + 1.0 / 3 + 0.95 * 0.95 / 0.5)
        XCTAssertEqual(Double(event.effectiveMass), reduced, accuracy: 1e-5)
        XCTAssertEqual(Double(event.impactImpulse), 1.5 * 16 * reduced, accuracy: 1e-4)
        XCTAssertEqual(before.energy - after.energy, Double(event.impactEnergy), accuracy: 0.0005)
        XCTAssertLessThan(try XCTUnwrap(game.entities["Root"]?.body?.angularVelocity).z, -1)
        XCTAssertEqual(game.entities["Pad"], pad)
        let emitted = try XCTUnwrap(game.contactSoundEvents.first { $0.a == "Pad" })
        XCTAssertEqual(emitted.excitation.a.material, game.physicalMaterial(named: "Liner"))
        XCTAssertEqual(emitted.excitation.a.size, pad.scale)
        XCTAssertEqual(emitted.excitation.a.localPoint.x, -0.04, accuracy: 0.00001)
        XCTAssertEqual(emitted.excitation.b.localPoint.x, 0.1, accuracy: 0.00001)
        XCTAssertEqual(emitted.excitation.normalImpulse, Double(event.impactImpulse))
    }

    func testAttachedImpulseUsesRotatedScaledCenterAndAvoidsSelfCollisions() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Root", position: .zero, scale: V3(repeating: 2), yaw: .pi / 2,
                               body: Body(mass: 2, gravity: 0)))
        try game.upsert(Entity(id: "Tab", position: D3(1, 0, 0), scale: V3(repeating: 0.1),
                               parent: "Root", hidden: true, solid: true))
        try game.upsert(Entity(id: "Inside", position: .zero, scale: V3(repeating: 0.2),
                               parent: "Root", solid: true))
        try game.upsert(Entity(id: "Twin", position: .zero, parent: "Inside", solid: true))
        try game.upsert(Entity(id: "Gauge", position: .zero, parent: "Root", body: Body(kind: .trigger)))
        XCTAssertNil(game.dynamicOwner(of: "Gauge"))
        XCTAssertThrowsError(try game.applyImpulse(D3(1, 0, 0), to: "Gauge"))
        try game.applyImpulse(D3(0, 4, 0), to: "Tab")
        let report = try XCTUnwrap(game.bodyReport("Root"))
        XCTAssertEqual(report.velocity.y, 2, accuracy: 1e-12)
        XCTAssertEqual(report.angularVelocity.x, -6, accuracy: 1e-5)
        game.step(ticks: 8)
        XCTAssertTrue(game.contacts.isEmpty)
        XCTAssertEqual(game.entities["Tab"]?.position, D3(1, 0, 0))
        XCTAssertEqual(try XCTUnwrap(game.worldEntity("Tab")).position.norm, sqrt(4 + pow(2.0 * 8 / 60, 2)
            + 8.0 * 8 / 60 * sin(6.0 * 8 / 60)), accuracy: 1e-5)
    }

    func testMovingCarrierStartsSweepAtTheCurrentPose() throws {
        let game = Game(terrain: false)
        try host(game, speed: D3(12, 0, 0), mass: 4)
        try game.upsert(Entity(id: "Face", position: D3(1, 0, 0), scale: V3(0.04, 0.4, 0.4),
                               parent: "Root", solid: true))
        try game.upsert(Entity(id: "Probe", position: D3(1.22, 0, 0), scale: V3(repeating: 0.16),
                               body: Body(mass: 2, restitution: 0, gravity: 0, shape: .sphere)))
        game.step()
        XCTAssertTrue(game.contacts.contains { $0.a == "Face" && $0.b == "Probe" })
        let root = try XCTUnwrap(game.entities["Root"]), probe = try XCTUnwrap(game.entities["Probe"])
        XCTAssertGreaterThan(probe.velocity.x, 0)
        XCTAssertLessThan(root.velocity.x, 12)
        XCTAssertEqual(4 * root.velocity.x + 2 * probe.velocity.x, 48, accuracy: 1e-6)
    }

    func testRotatingChildAndOrdinaryHitEachOtherIndependentlyOfNameOrder() throws {
        let game = Game(terrain: false)
        try host(game, spin: V3(0, 0, 12))
        try game.upsert(Entity(id: "Z end", position: D3(1, 0, 0), scale: V3(repeating: 0.16), parent: "Root",
                               body: Body(kind: .kinematic, shape: .sphere)))
        try game.upsert(Entity(id: "A", position: D3(0.99, 0.235, 0), scale: V3(repeating: 0.16),
                               body: Body(mass: 0.8, restitution: 0, gravity: 0, shape: .sphere)))
        let before = try momentum(game, ["Root", "A"])
        game.step()
        let event = try XCTUnwrap(game.contacts.first { $0.b == "Z end" })
        XCTAssertEqual(event.ownerB, "Root")
        XCTAssertGreaterThan(event.closingSpeed, 9)
        let after = try momentum(game, ["Root", "A"])
        XCTAssertLessThan((after.linear - before.linear).norm, 1e-7)
        XCTAssertLessThan((after.angular - before.angular).norm, 0.003)
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["A"]).velocity.y, 0)
        XCTAssertLessThan(after.energy, before.energy)
    }

    func testLinkedRootPairStillHitsASeparateChildAndJointAnchorsResolveToOwner() throws {
        let game = Game(terrain: false)
        try host(game)
        try game.upsert(Entity(id: "Stop", position: D3(0.8, 0, 0), scale: V3(0.1, 0.6, 0.6),
                               parent: "Root", hidden: true, solid: true))
        try game.upsert(Entity(id: "Pin", position: D3(1.03, 0, 0), scale: V3(repeating: 0.2),
                               velocity: D3(-9, 0, 0), body: Body(mass: 1, gravity: 0, shape: .sphere)))
        try game.setJoint(DistanceJoint(a: "Root", b: "Pin", length: 1.5, mode: .rope,
                                        collideConnected: false), named: "Tether")
        game.step()
        XCTAssertTrue(game.contacts.contains { $0.a == "Pin" && $0.b == "Stop" && $0.ownerB == "Root" })
        XCTAssertFalse(game.contacts.contains { $0.a == "Pin" && $0.b == "Root" })
        XCTAssertThrowsError(try game.setJoint(DistanceJoint(a: "Root", b: "Stop", length: 0.3), named: "Self"))
        try game.setJoint(nil, named: "Tether")
        XCTAssertTrue(game.remove("Pin"))
        let fixture = try XCTUnwrap(game.worldEntity("Stop"))
        let anchor = fixture.position + D3(0, 1, 0)
        try game.setJoint(DistanceJoint(a: "Stop", anchorB: anchor, length: 1), named: "Pivot")
        try game.applyImpulse(D3(0, -0.6, 0), to: "Root")
        game.step(ticks: 24)
        let point = try XCTUnwrap(game.worldEntity("Stop")).position
        XCTAssertEqual((point - anchor).norm, 1, accuracy: 0.003)
        XCTAssertThrowsError(try game.reparent("Stop", to: nil))
        XCTAssertEqual(game.entities["Stop"]?.parent, "Root")
    }

    func testSleepingCompoundRestoresAndAnImpulseToItsFootWakesTheCarrier() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Floor", position: D3(0, -0.5, 0), scale: V3(30, 1, 30), solid: true))
        try host(game, position: D3(0, 1.5, 0), gravity: 1)
        try game.upsert(Entity(id: "Shoe", position: D3(0, -1.25, 0), scale: V3(0.6, 0.5, 0.6),
                               parent: "Root", solid: true))
        try game.upsert(Entity(id: "Elsewhere", position: D3(15, 2, 0), velocity: D3(0.5, 0, 0), body: Body(gravity: 0)))
        game.step(ticks: 65)
        XCTAssertEqual(game.sleepingBodyCount, 1)
        XCTAssertEqual(game.contacts.first { $0.b == "Shoe" }?.ownerB, "Root")
        let copy = Game()
        try copy.load(game.save())
        XCTAssertEqual(try copy.save(), try game.save())
        try copy.applyImpulse(D3(0, 0.6, 0), to: "Shoe")
        XCTAssertEqual(copy.sleepingBodyCount, 0)
        copy.step()
        XCTAssertGreaterThan(try XCTUnwrap(copy.entities["Root"]).position.y, 1.5)
    }

    func testRollingWorkIsDebitedAndDoesNotChangeAContactlessSpin() throws {
        let game = Game(terrain: false)
        let rough = PhysicalMaterial(density: 900, youngModulus: 8e9, lossFactor: 0.18, friction: 0.72,
                                     restitution: 0, roughness: 0.001)
        try game.setPhysicalMaterial(rough, named: "Road finish")
        var deck = Entity(id: "Road", position: D3(0, -0.0625, 0), scale: V3(30, 0.125, 5), solid: true)
        deck.physicalMaterial = "Road finish"
        try game.upsert(deck)
        let sphere = Entity(id: "Wheel", position: D3(0, 0.1, 0), scale: V3(repeating: 0.2),
                            velocity: D3(2.2, 0, 0), body: Body(mass: 1.2, restitution: 0, friction: 1,
                                                              angularVelocity: V3(0, 0, -22), shape: .sphere), surface: .wood)
        try game.upsert(sphere)
        let before = try XCTUnwrap(game.bodyReport("Wheel")).kineticEnergy
        var rolling = 0.0, friction = 0.0
        for _ in 0..<60 {
            game.step()
            for c in game.contacts {
                rolling += Double(c.rollingWork)
                friction += Double(c.frictionWork)
                XCTAssertEqual(c.impactEnergy, 0, accuracy: 1e-5)
            }
        }
        let after = try XCTUnwrap(game.bodyReport("Wheel"))
        XCTAssertGreaterThan(rolling, 0.1)
        XCTAssertLessThan(after.velocity.x, 2.2)
        XCTAssertEqual(before - after.kineticEnergy, rolling + friction, accuracy: 0.0002)
        XCTAssertTrue(game.remove("Road"))
        let spin = after.angularVelocity
        game.step(ticks: 4)
        XCTAssertEqual(try XCTUnwrap(game.bodyReport("Wheel")).angularVelocity, spin)
    }

    func testWetContactSnapshotAndForceUseTheSameTank() throws {
        let game = Game(terrain: false)
        var tank = Entity(id: "Tank", position: D3(0, 0.5, 0))
        tank.liquid = LiquidSettings(size: V3(1, 1, 1), spacing: 0.1, fillMax: V3(1, 0.4, 1),
                                     gravity: V3(0, -3.72, 0), density: 1033)
        try game.upsert(tank)
        try game.upsert(Entity(id: "Bottom", position: D3(0, -0.0625, 0), scale: V3(2, 0.125, 2),
                               solid: true, surface: .metal))
        try game.upsert(Entity(id: "Ball", position: D3(0, 0.107, 0), scale: V3(repeating: 0.2),
                               velocity: D3(0, -2, 0), body: Body(mass: 1.4, restitution: 0.5, gravity: 0, shape: .sphere),
                               surface: .metal))
        game.step()
        let hit = try XCTUnwrap(game.contacts.first { !$0.trigger })
        XCTAssertEqual(hit.water?.entity, "Tank")
        XCTAssertEqual(hit.water?.density, 1033)
        XCTAssertEqual(hit.wetness, 1)
        XCTAssertEqual(hit.incidentVelocity?.y, -2)
        let input = try XCTUnwrap(game.contactSoundEvents.first?.excitation)
        XCTAssertEqual(input.waterDensity, 1033)
        XCTAssertEqual(input.gravity, 3.72, accuracy: 1e-5)
        XCTAssertEqual(input.pair.restitution, 0, accuracy: 1e-7)
        XCTAssertEqual(input.waterDepth, Double(try XCTUnwrap(hit.water).depth), accuracy: 1e-6)
    }

    func testFootstepUsesFixtureMaterialAndEffectiveMassAtTheOwnerArm() throws {
        let game = Game(terrain: false)
        try host(game, position: D3(0, -1, 0), mass: 8)
        try game.upsert(Entity(id: "Tread", position: D3(0, 0.9375, 0), scale: V3(2, 0.125, 3),
                               parent: "Root", solid: true, surface: .wood))
        game.setView(.firstPerson, at: .zero)
        game.step(Input(move: V3(0, 0, 2)))
        let event = try XCTUnwrap(game.lastFootfall)
        XCTAssertEqual(event.support, "Tread")
        let hit = try XCTUnwrap(event.excitation)
        XCTAssertEqual(hit.b.material, .preset(.wood))
        let armSquared = event.point.x * event.point.x + event.point.z * event.point.z
        let expected = 1 / (1 / 4.875 + 1 / 8.0 + armSquared * 6 / 8)
        XCTAssertEqual(hit.effectiveMass, expected, accuracy: 1e-7)
    }

    func testTerrainSupportsWeldedFootWithoutRepeatedImpactsOrLateralDrift() throws {
        let game = Game(terrain: true)
        try game.sculpt(TerrainEdit(center: .zero, radius: 15, mode: .flatten, value: 3))
        try host(game, position: D3(0, 4.5, 0), gravity: 1, mass: 2)
        try game.upsert(Entity(id: "Foot", position: D3(0, -1.25, 0), scale: V3(repeating: 0.5),
                               parent: "Root", solid: true))
        for _ in 0..<30 {
            game.step()
            let support = try XCTUnwrap(game.contacts.first { $0.a == "Foot" && $0.b.isEmpty })
            XCTAssertEqual(support.ownerA, "Root")
            XCTAssertEqual(Double(support.impulse), 2 * game.physics.gravity / 60, accuracy: 0.0001)
            XCTAssertEqual(support.impactEnergy, 0, accuracy: 1e-9)
            XCTAssertTrue(game.contactSoundEvents.isEmpty)
        }
        let center = try XCTUnwrap(game.entities["Root"]).position
        XCTAssertEqual(center.x, 0, accuracy: 1e-8)
        XCTAssertEqual(center.z, 0, accuracy: 1e-8)
    }
}
