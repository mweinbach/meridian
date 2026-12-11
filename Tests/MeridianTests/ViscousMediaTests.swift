import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class ViscousMediaTests: XCTestCase {
    func testRotationInAViscousBathConvertsSpinToHeatWithoutASecondSound() throws {
        for substeps in [1, 8] {
            let g = Game(terrain: false)
            g.physics = WorldPhysics(gravity: 0, substeps: substeps, dynamicViscosity: 25)
            g.environment.ocean = Ocean(level: 1, height: 0, windSpeed: 0)
            let mass = 2.0, radius = 0.125
            let body = Body(mass: Float(mass), angularVelocity: V3(0,2,0), shape: .sphere, displacement: 1)
            try g.upsert(Entity(id: "Ball", position: .zero, scale: V3(repeating: 0.25), body: body))
            let before = try XCTUnwrap(g.bodyReport("Ball"))
            g.step()
            let after = try XCTUnwrap(g.bodyReport("Ball"))
            let inertia = 0.4 * mass * radius * radius
            let drag = 8 * Double.pi * 25 * pow(radius,3)
            XCTAssertEqual(after.angularVelocity.y, 2 * exp(-Game.timeStep * drag / inertia), accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(after.viscousHeat), before.kineticEnergy - after.kineticEnergy, accuracy: 1e-8)
            XCTAssertEqual(after.hydraulicWork, 0)
            XCTAssertNil(g.fluidRadiation("Ball"))
            XCTAssertTrue(SoundScene(g).fluids.isEmpty)
        }
    }

    func testLinearDragApproachesStokesAndAccountsForAllWork() throws {
        let g = Game(terrain: false)
        g.physics = WorldPhysics(gravity: 0, substeps: 4, dynamicViscosity: 90)
        g.environment.ocean = Ocean(level: 1, height: 0)
        let body = Body(mass: 5, shape: .sphere, displacement: 1)
        try g.upsert(Entity(id: "Sphere", position: .zero, scale: V3(repeating: 0.25),
                            velocity: D3(0.001,0,0), body: body))
        let initial = try XCTUnwrap(g.bodyReport("Sphere"))
        g.step()
        let final = try XCTUnwrap(g.bodyReport("Sphere"))
        let linear = 6 * Double.pi * 90 * 0.125
        XCTAssertEqual(final.velocity.x, 0.001 * exp(-Game.timeStep * linear / 5), accuracy: 1e-7)
        let heat = try XCTUnwrap(final.viscousHeat)
        let hydraulic = try XCTUnwrap(final.hydraulicWork)
        XCTAssertGreaterThan(heat, 1000 * hydraulic)
        XCTAssertEqual(initial.kineticEnergy, final.kineticEnergy + heat + hydraulic, accuracy: 1e-12)
    }

    func testHigherViscosityDampsTheSameBubbleWithoutAddingPressure() throws {
        func pulse(_ mu: Float) -> Double {
            var cloud = BubbleCloud(seed: 147)
            cloud.excite(radius: 0.001, pressure: 101_325, density: 1000, gain: 0.1,
                         surfaceTension: 0.073, dynamicViscosity: mu)
            var energy = 0.0
            for _ in 0..<9600 { let p = Double(cloud.sample()); energy += p * p }
            return energy
        }
        XCTAssertGreaterThan(pulse(0.001), pulse(0.5) * 2)
        XCTAssertEqual(pulse(100), 0)
        func release(_ mu: Double) throws -> FluidRadiation {
            try XCTUnwrap(FluidRadiation(point: .zero, power: 10, volumeRate: 0.01, head: 0.002, density: 1000,
                                         gravity: 9.80665, surfaceTension: 0.073, lengthScale: 0.01,
                                         exposure: 1, dynamicViscosity: mu))
        }
        let water = try release(0.001), thick = try release(100)
        XCTAssertEqual(water.power, thick.power)
        XCTAssertEqual(water.pressure, thick.pressure)
        XCTAssertGreaterThan(water.airFraction, thick.airFraction)
    }

    func testDampingPrefersShortWavelengthsAndFollowsTheLocalTank() throws {
        let game = Game(terrain: false)
        var tank = Entity(id: "vessel", position: .zero)
        tank.liquid = LiquidSettings(size: V3(1,1,1), spacing: 0.1, fillMax: V3(1,0.6,1),
                                     initialVelocity: V3(0.5,0,0))
        try game.upsert(tank)
        func bands() throws -> V4 {
            try XCTUnwrap(game.scene().draws.first { $0.material.kind == .liquid }).material.liquidStrength
        }
        let initial = try game.save()
        XCTAssertEqual(try bands(), V4(repeating: 1))
        game.physics.dynamicViscosity = 0.5
        let a = try bands()
        XCTAssertGreaterThan(a.x, a.y)
        XCTAssertGreaterThan(a.y, a.z)
        XCTAssertGreaterThan(a.z, a.w)
        XCTAssertLessThan(a.w, 0.01)
        XCTAssertEqual(game.fluidContact(at: D3(0,-0.22,0))?.dynamicViscosity, 0.5)
        tank.liquid?.dynamicViscosity = 0
        try game.upsert(tank)
        XCTAssertEqual(try bands(), V4(repeating: 1))
        XCTAssertEqual(game.fluidContact(at: D3(0,-0.22,0))?.dynamicViscosity, 0)
        try game.load(initial)
        XCTAssertNil(game.physics.dynamicViscosity)
        XCTAssertEqual(try bands(), V4(repeating: 1))
        game.physics.dynamicViscosity = -0.01
        XCTAssertNil(game.physics.dynamicViscosity)
        game.physics.dynamicViscosity = .infinity
        XCTAssertNil(game.physics.dynamicViscosity)
    }

    func testOceanSpectrumUsesWorldRateWithoutAgingWithUptime() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(windSpeed: 6)
        game.physics.dynamicViscosity = 40
        let sea = try XCTUnwrap(game.environment.ocean)
        XCTAssertEqual(sea.kinematicViscosity, 0.04, accuracy: 1e-7)
        func variance(_ nu: Float, _ time: Double) -> Float {
            let texture = WindSea.slopes(seconds: time, kinematicViscosity: nu)
            var total: Float = 0
            let level = texture.levels[0]
            for i in 0..<(level.width * level.height) {
                let sample = level[i] - 0.5
                total += (sample * sample).sum()
            }
            return total
        }
        let thick = variance(sea.kinematicViscosity, 1)
        XCTAssertLessThan(thick, variance(0, 1) * 0.5)
        XCTAssertGreaterThan(thick, 0)
        XCTAssertEqual(variance(sea.kinematicViscosity, 1234), thick, accuracy: 0.02 * thick)
    }
}
