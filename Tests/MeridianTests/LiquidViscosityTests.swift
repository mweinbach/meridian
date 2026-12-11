import XCTest
@testable import Meridian

final class LiquidViscosityTests: XCTestCase {
    private func pair(_ spacing: Float, density: Float = 1_000, viscosity: Double? = nil,
                      substeps: Int = 1) -> LiquidSettings {
        LiquidSettings(size: V3(repeating: spacing * 8), spacing: spacing,
                       fillMin: V3(0.375, 0.4375, 0.4375), fillMax: V3(0.625, 0.5625, 0.5625),
                       gravity: .zero, viscosity: 0, substeps: substeps,
                       density: density, dynamicViscosity: viscosity)
    }

    private func shear(_ settings: LiquidSettings, speed: Float) -> LiquidState {
        var state = LiquidState(settings: settings)
        state.addVelocity(V3(0, speed, 0), at: state.positions[0], radius: 0.5 * settings.spacing)
        return state
    }

    private func weight(_ q: Double) -> Double {
        pow(max(0, 1 - q / 2), 4) * (1 + 2 * q)
    }

    // Integrate the second moment directly over a three-dimensional stencil.
    private var moment: Double {
        var sum = 0.0
        for x in -1...1 {
            for y in -1...1 {
                for z in -1...1 {
                    let square = x * x + y * y + z * z
                    sum += Double(x * x) * weight(sqrt(Double(square)))
                }
            }
        }
        return 0.5 * sum
    }

    func testShearUsesDensitySpacingAndElapsedTime() throws {
        for substeps in [1, 2, 6] {
            for (h, rho, mu) in [(0.002, 1000.0, 0.0010016), (0.04, 1000, 10), (0.08, 1000, 10), (0.04, 500, 10)] {
                let settings = pair(Float(h), density: Float(rho), viscosity: mu, substeps: substeps)
                let speed = Float(h * 3)
                var state = shear(settings, speed: speed)
                let dt = Game.timeStep / Double(substeps)
                var gap = Double(speed), distance = 0.0
                for _ in 0..<substeps {
                    let q = hypot(h, distance) / h
                    gap *= exp(-2 * (mu / rho) * dt * weight(q) / (h * h * moment))
                    distance += gap * dt
                }
                state.step(settings: settings)
                let a = state.velocities[0].y, b = state.velocities[1].y
                XCTAssertEqual(a + b, speed, accuracy: speed * 0.00001)
                XCTAssertEqual(Double(a - b), gap, accuracy: Double(speed) * 0.00001)
                XCTAssertGreaterThan(a, b)
                XCTAssertGreaterThan(b, 0)
                let energy = 0.5 * settings.particleMass * Double(speed * speed)
                let expected = settings.particleMass * 0.25 * (Double(speed * speed) - gap * gap)
                XCTAssertEqual(try XCTUnwrap(state.viscousHeat), expected, accuracy: energy * 0.00001)
                XCTAssertLessThan(state.dissipation?.energy ?? 0, energy * 0.00001)
            }
        }
    }

    func testQuadraticProfileDiffusesAtTheContinuumRateOnTheRestLattice() {
        let settings = LiquidSettings(size: V3(repeating: 0.8), spacing: 0.1,
                                      fillMin: V3(repeating: 0.3125), fillMax: V3(repeating: 0.6875),
                                      gravity: .zero, viscosity: 0, substeps: 1, dynamicViscosity: 2)
        var state = LiquidState(settings: settings)
        let coefficient: Float = 0.2
        XCTAssertEqual(state.positions.count, 27)
        for point in state.positions {
            state.addVelocity(V3(0, coefficient * point.x * point.x, 0), at: point, radius: 0.04)
        }
        state.step(settings: settings)
        // d²(ax²)/dx² = 2a. Only the centre has the full lattice stencil.
        let predicted = 2 * Double(coefficient) * (2.0 / 1000.0) * Game.timeStep
        XCTAssertEqual(Double(state.velocities[13].y), predicted, accuracy: predicted * 0.04)
    }

    func testStiffShearDoesNotOvershootOrProduceMechanicalEnergy() throws {
        var settings = pair(0.002, density: 1, viscosity: 1000)
        settings.fillMin.x = 0.25
        settings.fillMax.x = 0.75
        var state = LiquidState(settings: settings)
        let speeds: [Float] = [-0.025, 0.015, 0.035, -0.015]
        for i in state.positions.indices {
            state.addVelocity(V3(0, speeds[i], 0), at: state.positions[i], radius: 0.0008)
        }
        var initial = speeds
        for _ in 0..<12 {
            state.step(settings: settings)
            XCTAssertTrue(state.valid(for: settings))
            let current = state.velocities.map(\.y)
            XCTAssertLessThanOrEqual(current.max()!, initial.max()! + 1e-7)
            XCTAssertGreaterThanOrEqual(current.min()!, initial.min()! - 1e-7)
            XCTAssertEqual(current.reduce(0, +), speeds.reduce(0, +), accuracy: 1e-6)
            let oldEnergy = initial.reduce(0.0) { $0 + Double($1) * Double($1) }
            let newEnergy = current.reduce(0.0) { $0 + Double($1) * Double($1) }
            XCTAssertLessThanOrEqual(newEnergy, oldEnergy + 1e-8)
            let heat = (oldEnergy - newEnergy) * settings.particleMass * 0.5
            XCTAssertEqual(state.viscousHeat ?? 0, heat, accuracy: 1e-16)
            initial = current
        }
        XCTAssertLessThan(initial.max()! - initial.min()!, 1e-6)
    }

    func testShearDoesNotCrossAThinSolidOrItsRotatedFace() throws {
        let settings = pair(0.1, viscosity: 1000)
        let data = try JSONEncoder().encode([
            "positions": [V3(-0.065, 0, 0), V3(0.065, 0, 0)],
            "velocities": [V3(0, 0.2, 0), V3.zero]
        ])
        let start = try JSONDecoder().decode(LiquidState.self, from: data)
        let plate = V3(0.02, 0.8, 0.8)
        for barrier in [LiquidObstacle(center: .zero, size: plate),
                        LiquidObstacle(center: .zero, size: plate, yaw: 0.25),
                        LiquidObstacle(center: .zero, radius: 0.01)] {
            var state = start
            state.step(settings: settings, obstacles: [barrier])
            XCTAssertNil(state.viscousHeat)
            XCTAssertEqual(state.velocities[1], .zero)
        }
        // A nearby fin does not obstruct the line joining the parcels.
        var open = start
        open.step(settings: settings, obstacles: [LiquidObstacle(center: V3(0, 0, 0.08), radius: 0.01)])
        XCTAssertGreaterThan(try XCTUnwrap(open.viscousHeat), 0.005)
        XCTAssertGreaterThan(open.velocities[1].y, 0.03)
    }

    func testNumericalSmoothingRemainsIndependentAndZeroPreservesOldSnapshots() throws {
        var legacy = pair(0.05)
        legacy.viscosity = 0.5
        var zero = legacy
        zero.dynamicViscosity = 0
        var physical = zero
        physical.dynamicViscosity = 10
        physical.viscosity = 0
        var both = physical
        both.viscosity = legacy.viscosity
        let start = shear(legacy, speed: 0.3)
        var a = start, b = start, c = start, d = start
        a.step(settings: legacy)
        b.step(settings: zero)
        c.step(settings: physical)
        d.step(settings: both)
        XCTAssertEqual(a, b)
        XCTAssertNil(a.viscousHeat)
        XCTAssertEqual(c.viscousHeat, d.viscousHeat)
        XCTAssertLessThan(d.velocities[0].y, min(a.velocities[0].y, c.velocities[0].y))
        var plugged = physical
        plugged.initialVelocity = V3(0, 0.2, 0)
        var uniform = LiquidState(settings: plugged)
        uniform.step(settings: plugged)
        XCTAssertNil(uniform.viscousHeat)
        for invalid: Double in [-0.01, 1000.001, .nan, .infinity] {
            zero.dynamicViscosity = invalid
            XCTAssertFalse(zero.isValid)
        }
    }

    func testInheritedCoefficientAndHeatRoundTripWithoutReseeding() throws {
        let game = Game(terrain: false)
        game.physics.dynamicViscosity = 12
        game.physics.waterDensity = 1600
        var tank = Entity(id: "a", position: .zero)
        tank.liquid = pair(0.05, density: 800)
        try game.upsert(tank)
        let initial = try XCTUnwrap(game.liquidState("a"))
        try game.stirLiquid("a", at: D3(initial.positions[0]), velocity: V3(0, 0.5, 0), radius: 0.02)
        game.step()
        let report = try XCTUnwrap(game.liquidReport("a"))
        XCTAssertEqual(report.dynamicViscosity, 12)
        XCTAssertEqual(report.kinematicViscosity, 12.0 / 800.0)
        XCTAssertGreaterThan(try XCTUnwrap(report.viscousHeat), 0)
        XCTAssertEqual(report.viscosity, 0)
        let copy = Game(terrain: false)
        try copy.load(game.save())
        XCTAssertEqual(copy.liquidReport("a")?.viscousHeat, report.viscousHeat)
        XCTAssertNil(copy.entities["a"]?.liquid?.dynamicViscosity)
        let saved = copy.liquidState("a")
        tank.liquid?.dynamicViscosity = 0
        try copy.upsert(tank)
        copy.physics.dynamicViscosity = 16
        XCTAssertEqual(copy.liquidState("a"), saved)
        XCTAssertEqual(copy.liquidReport("a")?.kinematicViscosity, 0)
        copy.step()
        XCTAssertNil(copy.liquidReport("a")?.viscousHeat)
        tank.liquid?.dynamicViscosity = nil
        tank.liquid?.density = nil
        try copy.upsert(tank)
        XCTAssertEqual(copy.liquidReport("a")?.kinematicViscosity, 16.0 / 1600.0)
    }

    func testHeatAndRigidWorkDoNotDoubleCountTheSameImpact() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        var tank = Entity(id: "tank", position: .zero)
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                                     fillMin: V3(0.39, 0.4, 0.45), fillMax: V3(0.49, 0.6, 0.55),
                                     initialVelocity: V3(1, 0, 0), viscosity: 0, substeps: 1, dynamicViscosity: 120)
        try game.upsert(tank)
        try game.upsert(Entity(id: "plate", position: D3(0.1, 0, 0), scale: V3(0.2, 0.4, 0.4), body: Body()))
        let start = try XCTUnwrap(game.liquidState("tank"))
        try game.stirLiquid("tank", at: D3(start.positions[0]), velocity: V3(0.4, 0, 0), radius: 0.04)
        let initial = try XCTUnwrap(game.liquidReport("tank")).kineticEnergy
        game.step()
        let after = try XCTUnwrap(game.liquidReport("tank"))
        let body = try XCTUnwrap(game.bodyReport("plate"))
        let heat = try XCTUnwrap(after.viscousHeat)
        let loss = try XCTUnwrap(game.liquidState("tank")?.dissipation)
        XCTAssertGreaterThan(heat, 0.01)
        XCTAssertGreaterThan(body.kineticEnergy, 0.1)
        XCTAssertEqual(loss.energy, loss.boundaryEnergy, accuracy: 1e-5)
        XCTAssertEqual(initial, after.kineticEnergy + body.kineticEnergy + heat + loss.energy, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(game.fluidRadiation("tank")).power, loss.energy / Game.timeStep, accuracy: 1e-5)
    }
}
