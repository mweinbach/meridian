import XCTest
@testable import Meridian

final class BasinCouplingTests: XCTestCase {
    private func tank(yaw: Float = 0, velocity: V2 = .zero, level: Float = 1.5) throws -> Game {
        let game = Game(terrain: false)
        var tank = Entity(id: "Basin", position: D3(0, -1, 0), yaw: yaw)
        tank.basin = BasinSettings(columns: 40, rows: 40, cellSize: 0.125, level: level,
                                   initialVelocity: velocity, friction: 0)
        try game.upsert(tank)
        return game
    }

    func testFloatingSlabDisplacesOnlyTheActualDepthOfWater() throws {
        let game = try tank(level: 0.25)
        try game.upsert(Entity(id: "box", position: D3(0, -0.75, 0), scale: V3(1, 2, 1),
                               body: Body(mass: 250, displacement: 1)))
        let wet = try XCTUnwrap(game.waterLoad("box"))
        XCTAssertEqual(wet.basin, "Basin")
        XCTAssertEqual(wet.displacedMass, 250, accuracy: 1e-8)
        XCTAssertEqual(wet.submergedFraction, 0.125, accuracy: 1e-8)
        XCTAssertEqual(wet.center.y, -0.875, accuracy: 1e-8)
        game.step(ticks: 8)
        XCTAssertEqual(try XCTUnwrap(game.entities["box"]).position.y, -0.75, accuracy: 1e-8)
        try game.upsert(Entity(id: "below", position: D3(0, -4, 0), body: Body(displacement: 1)))
        XCTAssertNil(game.waterLoad("below"))
    }

    func testMovingHullExchangesHorizontalMomentumInRotatedBasin() throws {
        let game = try tank(yaw: .pi / 2)
        game.physics.gravity = 0
        try game.upsert(Entity(id: "drum", mesh: "sphere", position: .zero, scale: V3(repeating: 0.6),
                               velocity: D3(0, 0, 2), body: Body(mass: 80, shape: .sphere, displacement: 1)))
        let volume = try XCTUnwrap(game.basinReport("Basin")).volume
        game.step()
        let lake = try XCTUnwrap(game.basinReport("Basin"))
        let drum = try XCTUnwrap(game.bodyReport("drum"))
        XCTAssertGreaterThan(lake.momentum.x, 0.01)
        XCTAssertEqual(lake.momentum.x + drum.momentum.z, 160, accuracy: 0.0001)
        XCTAssertEqual(lake.momentum.y, 0, accuracy: 1e-5)
        XCTAssertEqual(lake.volume, volume, accuracy: 1e-5)
        XCTAssertGreaterThan(lake.energy, 0)
        XCTAssertLessThan(lake.energy + drum.kineticEnergy, 160)
        let resumed = Game()
        try resumed.load(game.save())
        resumed.step(ticks: 14)
        game.step(ticks: 14)
        XCTAssertEqual(try resumed.save(), try game.save())
    }

    func testPlungeDrivesARadialWaveWithoutNetHorizontalImpulse() throws {
        let game = try tank()
        let initial = try XCTUnwrap(game.basinReport("Basin"))
        try game.upsert(Entity(id: "weight", position: D3(0, 0.36, 0), scale: V3(repeating: 0.4),
                               velocity: D3(0, -3, 0), body: Body(mass: 85, shape: .sphere, displacement: 1)))
        let before = try XCTUnwrap(game.bodyReport("weight"))
        game.step()
        let water = try XCTUnwrap(game.basinReport("Basin"))
        let weight = try XCTUnwrap(game.bodyReport("weight"))
        XCTAssertGreaterThan(water.peakSpeed, 0.001)
        XCTAssertEqual(water.momentum.x, 0, accuracy: 1e-5)
        XCTAssertEqual(water.momentum.y, 0, accuracy: 1e-5)
        XCTAssertEqual(water.volume, initial.volume, accuracy: 1e-6)
        XCTAssertLessThan(water.energy - initial.energy + weight.kineticEnergy + weight.potentialEnergy,
                          before.kineticEnergy + before.potentialEnergy)
        let left = try XCTUnwrap(game.basinSample("Basin", at: SIMD2(-0.12, 0)))
        let right = try XCTUnwrap(game.basinSample("Basin", at: SIMD2(0.12, 0)))
        XCTAssertLessThan(left.velocity.x, 0)
        XCTAssertGreaterThan(right.velocity.x, 0)
    }

    func testFlowMovesHullButNeverDoublesOceanBuoyancy() throws {
        let game = try tank(velocity: V2(0.8, 0))
        game.environment.ocean = Ocean(level: 0.5, height: 0)
        try game.upsert(Entity(id: "crate", position: D3(0, 0.5, 0),
                               body: Body(mass: 500, displacement: 1)))
        let load = try XCTUnwrap(game.waterLoad("crate"))
        XCTAssertEqual(load.current.x, 0.8, accuracy: 1e-6)
        XCTAssertEqual(load.submergedFraction, 0.5, accuracy: 1e-8)
        game.step()
        let motion = try XCTUnwrap(game.bodyReport("crate")).velocity
        XCTAssertGreaterThan(motion.x, 0)
        XCTAssertEqual(motion.y, 0, accuracy: 0.001)
    }
}
