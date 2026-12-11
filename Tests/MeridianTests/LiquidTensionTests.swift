import XCTest
@testable import Meridian

final class LiquidTensionTests: XCTestCase {
    private func pair(_ q: Float, spacing: Float = 0.02, density: Float = 1_000,
                      tension: Float? = 0.073) throws -> (LiquidSettings, LiquidState) {
        let recipe = LiquidSettings(size: V3(repeating: 10 * spacing), spacing: spacing,
                                    fillMin: V3(0.4, 0.45, 0.45), fillMax: V3(0.6, 0.55, 0.55),
                                    gravity: .zero, viscosity: 0, substeps: 1,
                                    density: density, surfaceTension: tension)
        let offset = V3(0.3, 0.4, 0) * (spacing * q)
        let data = try JSONEncoder().encode(["positions": [-offset, offset], "velocities": [V3.zero, V3.zero]])
        let state = try JSONDecoder().decode(LiquidState.self, from: data)
        XCTAssertTrue(state.valid(for: recipe))
        return (recipe, state)
    }

    func testBondWorkMatchesTheRestLatticeSurfaceEnergy() throws {
        // A flat cut creates two surfaces and severs one axial, four edge
        // and four corner bonds per cell. Differentiate the potential
        // independently of the solver's force kernel.
        func weight(_ q: Double) -> Double { pow(2 - q, 2) * (2 * q - 1) }
        let bonds = weight(1) + 4 * weight(sqrt(2)) + 4 * weight(sqrt(3))
        let h = 0.02, surfaceEnergy = 2 * 0.073 * h * h
        func potential(_ r: Double) -> Double { -surfaceEnergy * weight(r / h) / bonds }
        let r = 1.5 * h, epsilon = 1e-7
        let force = (potential(r + epsilon) - potential(r - epsilon)) / (2 * epsilon)
        for density: Float in [500, 1000, 1500] {
            let (recipe, start) = try pair(1.5, density: density)
            var state = start
            state.step(settings: recipe)
            let a = state.velocities[0], b = state.velocities[1]
            let measured = Double(length(a)) * recipe.particleMass / Game.timeStep
            XCTAssertEqual(measured, force, accuracy: 1e-7)
            XCTAssertGreaterThan(dot(a, start.positions[1]), 0)
            XCTAssertLessThan(length(a + b), 1e-7)
            XCTAssertLessThan(length(cross(start.positions[0], a)), 1e-8)
        }
    }

    func testShortRangeRepulsionAndFiniteSupport() throws {
        for q: Float in [0.95, 1.0, 2.1] {
            let (settings, start) = try pair(q)
            var state = start
            state.step(settings: settings)
            if q < 1 {
                XCTAssertLessThan(state.velocities[0].x, 0)
                XCTAssertGreaterThan(state.velocities[1].x, 0)
            } else {
                XCTAssertLessThan(length(state.velocities[0]), 1e-6)
                XCTAssertLessThan(length(state.velocities[1]), 1e-6)
            }
        }
    }

    func testSmallestSpacingAndStiffestSettingStayBoundedAndSymmetric() throws {
        let (settings, start) = try pair(1.5, spacing: 0.002, density: 1, tension: 1)
        var state = start
        for _ in 0..<120 {
            state.step(settings: settings)
            XCTAssertTrue(state.valid(for: settings))
            XCTAssertLessThanOrEqual(length(state.velocities[0]), 0.48 * settings.spacing * 60 + 1e-6)
            XCTAssertLessThan(length(state.velocities[0] + state.velocities[1]), 1e-6)
        }
        XCTAssertNotEqual(start, state)
    }

    func testZeroAndOmittedTensionPreserveTheSameFlow() {
        var settings = LiquidSettings(size: V3(0.8, 0.6, 0.4), spacing: 0.1)
        let legacy = settings
        var dry = LiquidState(settings: legacy), zero = dry
        settings.surfaceTension = 0
        for _ in 0..<8 {
            dry.step(settings: legacy)
            zero.step(settings: settings)
        }
        XCTAssertEqual(dry, zero)
        for invalid: Float in [-0.01, 1.001, .nan, .infinity] {
            settings.surfaceTension = invalid
            XCTAssertFalse(settings.isValid)
        }
    }
}
