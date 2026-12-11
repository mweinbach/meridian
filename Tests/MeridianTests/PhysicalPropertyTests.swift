import Foundation
import XCTest
@testable import Meridian

final class PhysicalPropertyTests: XCTestCase {
    func testIndependentMaterialPairReciprocityAndLayerResponse() {
        let steel = PhysicalMaterial.preset(.metal), oak = PhysicalMaterial.preset(.wood)
        let ab = ContactMaterial(steel, oak)
        XCTAssertEqual(ab, ContactMaterial(oak, steel))
        XCTAssertEqual(ContactMaterial(steel, steel).transmission, 1, accuracy: 1e-10)
        XCTAssertLessThan(ab.transmission, 1)
        XCTAssertGreaterThan(ab.transmission, 0)
        XCTAssertGreaterThan(ab.effectiveModulus, 0)
        let wet = ContactMaterial(steel, oak, wetness: 0.75)
        XCTAssertLessThan(wet.restitution, ab.restitution)
        XCTAssertLessThan(wet.friction, ab.friction)
        XCTAssertGreaterThan(wet.lossFactor, ab.lossFactor)
        XCTAssertEqual(wet.effectiveModulus, ab.effectiveModulus)
    }

    func testWideImpactAcrossAPuddleHasMirroredTorqueAndPartialAcousticLoading() throws {
        func drop(_ x: Double) throws -> (ContactExcitation, Double) {
            let game = Game(terrain: false)
            game.physics.gravity = 0
            game.physics.velocityIterations = 48
            var pool = Entity(id: "pool", position: D3(x, 0, 0))
            pool.basin = BasinSettings(columns: 16, rows: 20, cellSize: 0.0625, level: 0.035)
            try game.upsert(pool)
            var floor = Entity(id: "floor", position: D3(0,-0.05,0), scale: V3(3,0.1,3), solid: true)
            floor.physicalMaterial = "metal"
            try game.upsert(floor)
            var bar = Entity(id: "bar", position: D3(0,0.078,0), scale: V3(1,0.12,0.44),
                             velocity: D3(0,-2,0), body: Body(mass: 5))
            bar.physicalMaterial = "metal"
            try game.upsert(bar)
            game.step()
            let contact = try XCTUnwrap(game.contacts.first)
            let hit = try XCTUnwrap(game.contactSoundEvents.first?.excitation)
            let fraction = try XCTUnwrap(contact.submergedFraction)
            XCTAssertGreaterThan(fraction, 0.08)
            XCTAssertLessThan(fraction, 0.92)
            XCTAssertEqual(hit.wetness, Double(fraction), accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(hit.submergedFraction), Double(fraction), accuracy: 1e-6)
            XCTAssertEqual(hit.waterDepth, 0.035, accuracy: 0.003)
            XCTAssertEqual(contact.point.y, 0, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(contact.localPointA).y, -0.06, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(contact.localPointB).y, 0.05, accuracy: 1e-6)
            let izz = 5 * (1.0 + 0.12 * 0.12) / 12
            let expectedMass = 1 / (0.2 + contact.point.x * contact.point.x / izz)
            XCTAssertEqual(hit.effectiveMass, expectedMass, accuracy: 0.00001)
            XCTAssertGreaterThan(hit.waterWork, 0)
            XCTAssertGreaterThan(hit.solidWork, 0)
            XCTAssertLessThanOrEqual(hit.dissipatedWork, 10.0001)
            let wetMass = hit.waterDensity * .pi * pow(hit.effectiveRadius, 2) * min(2 * hit.effectiveRadius, hit.waterDepth)
            XCTAssertEqual(hit.displacedWaterMass, wetMass * Double(fraction), accuracy: 1e-8)
            let spin = try XCTUnwrap(game.bodyReport("bar")).angularVelocity.z
            return (hit, Double(spin))
        }
        // The manifold's numerical center falls inside, on and outside
        // the puddle boundary. A corner is submerged in every case.
        for x in [0.32, 0.50, 0.68] {
            let left = try drop(-x), right = try drop(x)
            XCTAssertGreaterThan(abs(left.1), 0.1)
            XCTAssertEqual(left.1, -right.1, accuracy: 0.002)
            XCTAssertEqual(left.0.waterWork, right.0.waterWork, accuracy: 0.00001)
            XCTAssertEqual(left.0.wetness, right.0.wetness, accuracy: 0.001)
        }
    }

    func testFilmAndImmersionShareTheirActualLoadIndependentlyOfRowOrder() throws {
        let a = FluidContact(kind: .basin, entity: "B", depth: 0.03, velocity: V3(0.5,0,0), density: 1000, gravity: 10)
        let b = FluidContact(kind: .basin, entity: "B", depth: 0.09, velocity: V3(-1,0,0), density: 1000, gravity: 10)
        let rows: [(Float, Float, FluidContact?)] = [(1,1,a), (3,1,b), (2,0.5,nil), (2,0,nil)]
        for sequence in [rows, Array(rows.reversed())] {
            var c = Contact(a: "A", b: "B", normal: V3(0,1,0), trigger: false, impulse: 0, point: .zero)
            for (force, wet, sample) in sequence {
                c.impulse += force
                c.addSurface(wetness: wet, water: sample, weight: force / c.impulse)
            }
            XCTAssertEqual(try XCTUnwrap(c.wetness), 0.625, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(c.submergedFraction), 0.5, accuracy: 1e-6)
            let liquid = try XCTUnwrap(c.water)
            XCTAssertEqual(liquid.depth, 0.075, accuracy: 1e-6)
            XCTAssertEqual(liquid.velocity.x, -0.625, accuracy: 1e-6)
            XCTAssertEqual(liquid.pressure, 750, accuracy: 0.001)
            let restored = try JSONDecoder().decode(Contact.self, from: JSONEncoder().encode(c))
            XCTAssertEqual(restored, c)
        }
    }

    func testPatchMassIncludesTheLeverageOfBothMovingParts() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        game.physics.velocityIterations = 48
        var pool = Entity(id: "bath", position: D3(0.68,-0.15,0))
        pool.basin = BasinSettings(columns: 16, rows: 20, cellSize: 0.0625, level: 0.185)
        try game.upsert(pool)
        let parts = [
            Entity(id: "base", position: D3(0,-0.05,0), scale: V3(3,0.1,3), body: Body(mass: 8)),
            Entity(id: "bar", position: D3(0,0.088,0), scale: V3(1,0.12,0.44),
                   velocity: D3(0,-2,0), body: Body(mass: 5))
        ]
        for var part in parts {
            part.physicalMaterial = "metal"
            try game.upsert(part)
        }
        game.step()
        let contact = try XCTUnwrap(game.contacts.first)
        XCTAssertGreaterThan(abs(contact.point.x), 0.01)
        var mobility = 0.0, momentum = D3.zero, kinetic = 0.0
        for part in parts {
            let mass = Double(try XCTUnwrap(part.body).mass)
            let span = D3(part.scale)
            let ix = mass * (span.y * span.y + span.z * span.z) / 12
            let iz = mass * (span.x * span.x + span.y * span.y) / 12
            mobility += 1 / mass + contact.point.z * contact.point.z / ix + contact.point.x * contact.point.x / iz
            let report = try XCTUnwrap(game.bodyReport(part.id))
            momentum += report.momentum
            kinetic += report.kineticEnergy
        }
        let hit = try XCTUnwrap(game.contactSoundEvents.first?.excitation)
        XCTAssertEqual(hit.effectiveMass, 1 / mobility, accuracy: 1e-5)
        XCTAssertEqual(kinetic + hit.dissipatedWork, 10, accuracy: 1e-5)
        XCTAssertLessThan((momentum - D3(0,-10,0)).norm, 1e-5)
    }

    func testCustomSharedDensityChangesBothMassAndResponseWithoutChangingExternalDisplacement() throws {
        let g = Game(terrain: false)
        g.environment.ocean = Ocean(height: 0)
        var metal = PhysicalMaterial.preset(.metal)
        try g.setPhysicalMaterial(metal, named: "Alloy")
        var hull = Entity(id: "shell", position: D3(0, -1, 0), scale: V3(1.5,1,1),
                          body: Body(shape: .sphere, displacement: 1, solidFraction: 1))
        hull.physicalMaterial = "Alloy"
        hull.wallThickness = 0.008
        try g.upsert(hull)
        let before = try XCTUnwrap(g.entities["shell"])
        let externalMass = try XCTUnwrap(g.waterLoad("shell")).displacedMass
        let volume = (pow(0.5, 3.0) - pow(0.492, 3.0)) * 4 * Double.pi / 3
        XCTAssertEqual(Double(try XCTUnwrap(before.body).mass), 7850 * volume, accuracy: 0.00005)
        XCTAssertEqual(externalMass, 1000 * Double.pi / 6, accuracy: 1e-9)
        metal.density *= 0.5
        try g.setPhysicalMaterial(metal, named: "Alloy")
        let lighter = try XCTUnwrap(g.entities["shell"])
        XCTAssertEqual(try XCTUnwrap(lighter.body).mass, try XCTUnwrap(before.body).mass / 2)
        XCTAssertEqual(g.waterLoad("shell")?.displacedMass, externalMass)
        let box = Body()
        let boxVolume = box.materialVolume(scale: V3(1, 2, 3), wallThickness: 0.015)
        XCTAssertEqual(boxVolume, 6 - 0.97 * 1.97 * 2.97, accuracy: 1e-7)
        XCTAssertThrowsError(try g.setPhysicalMaterial(nil, named: "Alloy"))
        let saved = try g.save()
        var invalid = lighter
        invalid.wallThickness = 0.51
        XCTAssertThrowsError(try g.upsert(invalid))
        XCTAssertEqual(try g.save(), saved)
    }

    func testShellMomentOfInertiaMatchesOuterMinusCavity() throws {
        let g = Game(terrain: false)
        g.physics.gravity = 0
        for (name, kind) in [("ball", Body.Shape.sphere), ("box", .box)] {
            var entity = Entity(id: name, position: D3(name == "ball" ? 1.5 : -1.5, 0, 0), body: Body(mass: 2, shape: kind))
            entity.wallThickness = 0.1
            try g.upsert(entity)
            try g.applyImpulse(D3(0,1,0), to: name, at: entity.position + D3(0.5,0,0))
            let r = try XCTUnwrap(g.bodyReport(name))
            let solidMoment = kind == .sphere ? 0.2 : 1.0 / 3
            let expected = solidMoment * (1 - pow(0.8,5.0)) / (1 - pow(0.8,3.0))
            XCTAssertEqual(r.angularVelocity.z, 0.5 / expected, accuracy: 1e-6)
            XCTAssertEqual(r.angularMomentum.z, 0.5, accuracy: 1e-7)
        }
    }

    func testClosedBodyAndContactWorkIgnoreSupportAndConserveCollisionEnergy() throws {
        let g = Game(terrain: false)
        g.physics.gravity = 0
        var material = PhysicalMaterial.preset(.wood)
        material.restitution = 0.5
        try g.setPhysicalMaterial(material, named: "Board")
        var wall = Entity(id: "wall", position: D3(0,-0.05,0), scale: V3(2,0.1,2), solid: true)
        wall.physicalMaterial = "Board"
        try g.upsert(wall)
        var falling = Entity(id: "sphere", position: D3(0,0.51,0), velocity: D3(0,-2,0), body: Body(mass: 3, shape: .sphere))
        falling.physicalMaterial = "Board"
        try g.upsert(falling)
        g.step()
        let hit = try XCTUnwrap(g.contacts.first)
        XCTAssertEqual(hit.closingSpeed, 2, accuracy: 0.001)
        XCTAssertEqual(hit.effectiveMass, 3, accuracy: 0.001)
        XCTAssertEqual(hit.impulse, 9, accuracy: 0.001)
        XCTAssertEqual(hit.impactEnergy, 4.5, accuracy: 0.001)
        XCTAssertEqual(hit.frictionWork, 0, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(g.bodyReport("sphere")).kineticEnergy + Double(hit.impactEnergy), 6, accuracy: 0.0001)
        XCTAssertEqual(g.contactSoundEvents.count, 1)
        let copy = try g.fork()
        XCTAssertEqual(copy.contactSoundEvents.first?.excitation, g.contactSoundEvents.first?.excitation)
        g.step(ticks: 5)
        XCTAssertTrue(g.contactSoundEvents.isEmpty)
    }

    func testRingModesComeFromWallMaterialAndRadiusAcrossColliderPieces() throws {
        let g = Game(terrain: false)
        try g.setPhysicalMaterial(.preset(.metal), named: "Steel")
        var drum = Entity(id: "sleeve", mesh: "pipe", position: .zero)
        try g.modelShape(ShapeRecipe(kind: "cylinder", radius: 0.16, height: 0.32), as: "pipe")
        drum.wallThickness = 0.003
        drum.physicalMaterial = "Steel"
        try g.upsert(drum)
        var segment = Entity(id: "piece", position: D3(0,0,0.16), scale: V3(0.12,0.032,0.006), parent: "sleeve", hidden: true, solid: true)
        segment.physicalMaterial = "Steel"
        try g.upsert(segment)
        let source = g.radiator("piece", at: D3(0,0.08,0.157))
        let radius = try XCTUnwrap(source.ringRadius)
        XCTAssertEqual(radius, 0.1585, accuracy: 1e-6)
        let frequency = try XCTUnwrap(source.circumferentialFrequency(mode: 2))
        let halfRadius = ContactRadiator(source.material, size: source.size, wallThickness: source.wallThickness, ringRadius: radius * 0.5)
        XCTAssertEqual(try XCTUnwrap(halfRadius.circumferentialFrequency(mode: 2)), 4 * frequency, accuracy: 1e-8)
        XCTAssertGreaterThan(try XCTUnwrap(source.circumferentialFrequency(mode: 3)), frequency)
        XCTAssertNil(source.circumferentialFrequency(mode: 1))
    }

    func testSwimmerDriftsWithCurrentAndNeverSnapsToARaisedTankAboveTheirHead() throws {
        let g = Game(terrain: false)
        var tank = Entity(id: "channel", position: D3(0,1,0), yaw: .pi / 2)
        tank.basin = BasinSettings(level: 2, initialVelocity: V2(0.6, 0))
        try g.upsert(tank)
        g.setView(.firstPerson, at: D3(0, 1.6, 0))
        XCTAssertTrue(try XCTUnwrap(g.player).swimming)
        g.step(ticks: 5)
        let p = try XCTUnwrap(g.player)
        XCTAssertGreaterThan(p.feet.z, 0.04)
        XCTAssertEqual(p.feet.y, 1.75, accuracy: 1e-6)
        g.setView(.firstPerson, at: D3(0, -4, 0))
        XCTAssertFalse(try XCTUnwrap(g.player).swimming)
        XCTAssertNil(g.fluidContact(at: D3(0,-4,0)))
    }
}
