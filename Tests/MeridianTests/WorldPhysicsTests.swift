import Foundation
import XCTest
@testable import Meridian

final class WorldPhysicsTests: XCTestCase {
    func testIntegratorConvergesAtFixedClockAndRespectsBodyScale() throws {
        var lastError = Double.infinity
        for steps in [1, 4, 16] {
            let game = Game(terrain: false)
            game.physics = WorldPhysics(gravity: 3.72, substeps: steps)
            try game.upsert(Entity(id: "probe", position: D3(0, 10, 0), body: Body(mass: 4, gravity: 0.5)))
            game.step(ticks: 60)
            let report = try XCTUnwrap(game.bodyReport("probe"))
            XCTAssertEqual(report.tick, 60)
            XCTAssertEqual(report.velocity.y, -1.86, accuracy: 1e-12)
            XCTAssertEqual(report.momentum.y, -7.44, accuracy: 1e-12)
            XCTAssertEqual(report.kineticEnergy, 2 * 1.86 * 1.86, accuracy: 1e-12)
            let error = abs(report.position.y - (10 - 1.86 / 2))
            XCTAssertEqual(error, 1.86 / (120 * Double(steps)), accuracy: 1e-11)
            XCTAssertLessThan(error, lastError)
            lastError = error
        }
    }

    func testIndependentWorldsRestoreAcrossForkCheckpointAndOldScenes() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0.31)
        try game.storeEnvironment(as: "Shore")
        let earth = try game.save()
        XCTAssertNil((try JSONSerialization.jsonObject(with: earth) as? [String: Any])?["physics"])
        let moon = WorldPhysics(gravity: 1.62, waterDensity: 1027, characterGravityScale: 1, substeps: 6,
                                velocityIterations: 18, positionIterations: 9)
        game.physics = moon
        XCTAssertEqual(game.currentPreset, "Shore")
        try game.applyEnvironment(named: "Shore")
        let sea = try XCTUnwrap(game.currentEnvironment.ocean)
        XCTAssertEqual(sea.gravity, 1.62)
        XCTAssertEqual(sea.waterDensity, 1027)
        let saved = try game.save()
        try game.markLevelStart()
        let other = try game.fork()
        other.physics.gravity = 0
        XCTAssertEqual(other.environment.ocean?.gravity, 0)
        XCTAssertEqual(game.physics, moon)
        XCTAssertTrue(other.playAgain())
        XCTAssertEqual(other.physics, moon)
        try other.load(earth)
        XCTAssertEqual(other.physics, WorldPhysics())
        try other.load(saved)
        XCTAssertEqual(try other.save(), saved)
        XCTAssertEqual(other.environment.ocean, sea)
        XCTAssertEqual(other.currentPreset, "Shore")
    }

    func testInvalidConfigurationNeverInstallsOrPartiallyReplacesLiveWorld() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 1.62
        game.physics.substeps = 0
        game.physics.waterDensity = .nan
        XCTAssertEqual(game.physics, WorldPhysics(gravity: 1.62))
        game.step(ticks: 7)
        let before = try game.save()
        for patch in [["gravity": -1], ["waterDensity": 0], ["substeps": 17], ["positionIterations": 49],
                      ["velocityIterations": 65], ["characterGravityScale": 11]] {
            var doc = try XCTUnwrap(JSONSerialization.jsonObject(with: before) as? [String: Any])
            doc["physics"] = patch
            doc["tick"] = 500
            XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: doc)))
            XCTAssertEqual(try game.save(), before)
        }
    }

    func testGravityWakesSleepersAndZeroGravityDoesNotEraseSmallDrift() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(4, 1, 4), solid: true))
        try game.upsert(Entity(id: "block", position: D3(0, 0.5, 0), body: Body(restitution: 0)))
        game.step(ticks: 100)
        game.physics.gravity = 0
        XCTAssertEqual(game.sleepingBodyCount, 0)
        try game.applyImpulse(D3(0, 1e-6, 0), to: "block")
        game.step(ticks: 60)
        XCTAssertEqual(try XCTUnwrap(game.entities["block"]).velocity.y, 1e-6, accuracy: 1e-10)
        game.physics.gravity = 9.80665
        game.step(ticks: 15)
        XCTAssertTrue(game.contacts.contains { $0.impulse > 0 })
    }
}

final class BodyHydrostaticsTests: XCTestCase {
    func testHalfSubmergedBoxMassAndCenterFollowWaterDensity() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0)
        let size = V3(2, 1, 3), hull = Body(mass: 1500, displacement: 0.5)
        try game.upsert(Entity(id: "box", position: .zero, scale: size, yaw: 0.5, body: hull))
        XCTAssertEqual(hull.displacedMass(scale: size, in: game.physics), 3000)
        let wet = try XCTUnwrap(game.waterLoad("box"))
        XCTAssertEqual(wet.submergedFraction, 0.5, accuracy: 1e-12)
        XCTAssertEqual(wet.displacedMass, 1500, accuracy: 1e-10)
        XCTAssertEqual(wet.center.y, -0.25, accuracy: 1e-10)
        XCTAssertEqual(wet.buoyantForce, 1500 * WorldPhysics.standardGravity, accuracy: 1e-8)
        game.step(ticks: 60)
        XCTAssertEqual(try XCTUnwrap(game.entities["box"]).position.y, 0, accuracy: 1e-9)
        game.physics.waterDensity = 1025
        game.step(ticks: 10)
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["box"]).velocity.y, 0)
        XCTAssertFalse(Body(buoyancy: 1, displacement: 1).isValid)
        XCTAssertFalse(Body(kind: .kinematic, displacement: 1).isValid)
        XCTAssertFalse(Body(waterDrag: 0.5).isValid)
    }

    func testNeutralSphereAndSphericalCap() throws {
        let g = Game(terrain: false)
        g.environment.ocean = Ocean(height: 0)
        let volume = Double.pi / 6
        let ball = Body(mass: Float(1000 * volume), shape: .sphere, displacement: 1)
        try g.upsert(Entity(id: "sample", position: .zero, scale: V3(3, 1, 1.5), body: ball))
        let wet = try XCTUnwrap(g.waterLoad("sample"))
        XCTAssertEqual(wet.displacedMass, 500 * volume, accuracy: 1e-10)
        XCTAssertEqual(wet.center.y, -3.0 / 16, accuracy: 1e-10)
        var sample = try XCTUnwrap(g.entities["sample"])
        sample.position.y = -2
        try g.upsert(sample)
        g.step(ticks: 60)
        XCTAssertEqual(try XCTUnwrap(g.bodyReport("sample")).velocity.y, 0, accuracy: 1e-6)
    }

    func testSubmergedQuadraticDragIsDissipativeAcrossSubsteps() throws {
        for steps in [1, 16] {
            let game = Game(terrain: false)
            game.physics = WorldPhysics(gravity: 0, substeps: steps)
            game.environment.ocean = Ocean(height: 0)
            let hull = Body(mass: 1000, displacement: 1, waterDrag: 1)
            try game.upsert(Entity(id: "float", position: D3(0, -5, 0), velocity: D3(4, 0, 0), body: hull))
            game.step(ticks: 60)
            let report = try XCTUnwrap(game.bodyReport("float"))
            // v(t) = v0 / (1 + 0.5 rho C A v0 t / m)
            XCTAssertEqual(report.velocity.x, 4.0 / 3, accuracy: 1e-9)
            XCTAssertEqual(report.angularVelocity.norm, 0, accuracy: 1e-10)
            XCTAssertEqual(report.water?.buoyantForce, 0)
        }
    }
}
