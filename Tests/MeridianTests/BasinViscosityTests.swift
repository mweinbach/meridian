import Foundation
import XCTest
@testable import Meridian

final class BasinViscosityTests: XCTestCase {
    private func energy(_ cells: [V3]) -> Double {
        cells.reduce(0.0) { sum, q in
            guard q.x > 0 else { return sum }
            let x = Double(q.y), z = Double(q.z)
            return sum + (x * x + z * z) / (2 * Double(q.x))
        }
    }

    private func momentum(_ cells: [V3]) -> SIMD2<Double> {
        cells.reduce(SIMD2<Double>.zero) { $0 + SIMD2(Double($1.y), Double($1.z)) }
    }

    func testSmoothShearFollowsNoFluxDiffusionInBothDirections() {
        // A cosine at cell centers has zero derivative at the two walls.
        // Sample just the viscous operator, excluding advective wall impacts.
        let n = 32, dx = 0.0625, duration = 2.0, nu = 0.12
        let length = Double(n) * dx, k = Double.pi / length
        let analytic = exp(-nu * k * k * duration)
        let discreteRate = 4 * nu / (dx * dx) * pow(sin(k * dx * 0.5), 2)
        let steps = Int((duration / Game.timeStep).rounded())
        let discrete = pow(1 + Game.timeStep * discreteRate, -Double(steps))
        let basis = (0..<n).map { cos(k * (Double($0) + 0.5) * dx) }
        for alongRows in [false, true] {
            let columns = alongRows ? n : 3, rows = alongRows ? 3 : n
            var flow = [V3]()
            for i in 0..<(rows * columns) {
                let value = Float(basis[alongRows ? i % columns : i / columns])
                flow.append(alongRows ? V3(1, 0, value) : V3(1, value, 0))
            }
            let bed = Array(repeating: Float.zero, count: flow.count)
            var viscosity = BasinViscosity(columns: columns, rows: rows, spacing: Float(dx), viscosity: nu)
            let before = energy(flow)
            var heat = 0.0
            for _ in 0..<steps { heat += viscosity.diffuse(&flow, bed: bed, dt: Game.timeStep) }
            var amplitude = 0.0
            for i in 0..<n {
                let q = flow[alongRows ? i : i * columns]
                amplitude += basis[i] * Double(alongRows ? q.z : q.y)
            }
            amplitude *= 2 / Double(n)
            XCTAssertEqual(amplitude, discrete, accuracy: 0.000005)
            XCTAssertEqual(amplitude, analytic, accuracy: 0.002)
            XCTAssertEqual(energy(flow) + heat, before, accuracy: 1e-10)
            XCTAssertEqual(momentum(flow).x, 0, accuracy: 0.00001)
            XCTAssertEqual(momentum(flow).y, 0, accuracy: 0.00001)
            XCTAssertTrue(flow.allSatisfy { $0.x == 1 })
        }
    }

    func testPartlyOverlappingColumnsUseSharedDepthAndDifferentInertias() {
        // From y = 0.5 to 0.75 the two columns share only 0.25 m.
        // One face exchanges the same momentum in both directions.
        let a = V3(0.75, 2.25, -0.75), b = V3(0.5, -0.5, 0.5)
        let bed: [Float] = [0, 0.5, 0, 0.5]
        for nu in [WorldPhysics.standardDynamicViscosity / 1000, 0.2, 1000] {
            var flow = [a, b, a, b]
            let initial = energy(flow)
            let spacing: Float = 0.05
            var shear = BasinViscosity(columns: 2, rows: 2, spacing: spacing, viscosity: nu)
            let heat = shear.diffuse(&flow, bed: bed, dt: Game.timeStep)
            let scale = nu * Game.timeStep * 0.25 / pow(Double(spacing), 2)
            let attenuation = 1 / (1 + scale * (1 / 0.75 + 1 / 0.5))
            let du = Double(flow[0].y) / 0.75 - Double(flow[1].y) / 0.5
            let dv = Double(flow[0].z) / 0.75 - Double(flow[1].z) / 0.5
            XCTAssertEqual(du, 4 * attenuation, accuracy: 0.000001)
            XCTAssertEqual(dv, -2 * attenuation, accuracy: 0.000001)
            XCTAssertEqual(momentum(flow).x, 3.5, accuracy: 0.000001)
            XCTAssertEqual(momentum(flow).y, -0.5, accuracy: 0.000001)
            XCTAssertEqual(flow[0], flow[2])
            XCTAssertEqual(flow[1], flow[3])
            XCTAssertGreaterThan(heat, 0)
            XCTAssertEqual(energy(flow) + heat, initial, accuracy: 1e-12)
        }
    }

    func testNoShearTransmissionThroughDryCellsPerchedWaterOrCorners() {
        let left = V3(0.5, 1, 0), right = V3(0.5, -1, 0)
        var shear = BasinViscosity(columns: 2, rows: 2, spacing: 0.05, viscosity: 1000)
        let flat = [Float](repeating: 0, count: 4)
        for (initial, bed) in [
            ([left, .zero, .zero, right], flat),
            ([.zero, left, right, .zero], flat),
            ([left, right, left, right], [0, 0.5, 0, 0.5]),
            ([left, left, right, right], [2, 2, 0, 0]),
            ([left, V3(BasinState.dryDepth, 0, 0), .zero, right], flat)
        ] {
            var flow = initial
            let heat = shear.diffuse(&flow, bed: bed, dt: Game.timeStep)
            XCTAssertEqual(heat, 0)
            XCTAssertEqual(flow, initial)
        }
    }

    func testStiffDiffusionContractsEnergyOverVariableDepthWithoutExtraSubsteps() {
        let depth: [Float] = [0.00003, 0.0025, 0.125, 1, 24]
        var flow = [V3]()
        for i in 0..<144 {
            let h = depth[i % depth.count]
            let u = Float((i * 13) % 17 - 8), v = Float((i * 7) % 13 - 6)
            flow.append(V3(h, h * u, h * v))
        }
        let before = flow, bed = [Float](repeating: 0, count: flow.count)
        var shear = BasinViscosity(columns: 24, rows: 6, spacing: 0.05, viscosity: 1000)
        for _ in 0..<40 {
            let start = energy(flow)
            let heat = shear.diffuse(&flow, bed: bed, dt: Game.timeStep)
            let final = energy(flow)
            XCTAssertLessThanOrEqual(final, start + 1e-9)
            XCTAssertEqual(final + heat, start, accuracy: 1e-8)
            XCTAssertGreaterThanOrEqual(heat, 0)
        }
        XCTAssertLessThan(energy(flow), 0.25 * energy(before))
        XCTAssertEqual(momentum(flow).x, momentum(before).x, accuracy: 0.0005)
        XCTAssertEqual(momentum(flow).y, momentum(before).y, accuracy: 0.0005)
        XCTAssertEqual(flow.map(\.x), before.map(\.x))
        XCTAssertTrue(flow.allSatisfy { abs($0.y) <= 8.001 * $0.x && abs($0.z) <= 6.001 * $0.x })
    }

    func testAcceptedThermalLossIsIndependentOfHydraulicWorkAndResumes() throws {
        let s = BasinSettings(columns: 18, rows: 10, cellSize: 0.1, level: 0.5,
                              friction: 0, highResolution: true, aeration: 0)
        var state = BasinState(settings: s)
        state.addVelocity(V2(1.5, -0.5), at: .zero, radius: 0.4, settings: s)
        let world = WorldPhysics(gravity: 0, waterDensity: 1000, dynamicViscosity: 120)
        var lighter = state
        lighter.step(settings: s, physics: WorldPhysics(gravity: 0, waterDensity: 500, dynamicViscosity: 60))
        let original = state.report(settings: s, physics: world)
        state.step(settings: s, physics: world)
        let end = state.report(settings: s, physics: world)
        let heat = try XCTUnwrap(end.viscousHeat), hydraulic = try XCTUnwrap(state.dissipatedEnergy)
        XCTAssertGreaterThan(heat, 0)
        XCTAssertGreaterThan(hydraulic, 0)
        XCTAssertEqual(end.energy + heat + hydraulic, original.energy, accuracy: 1e-9)
        XCTAssertEqual(end.volume, original.volume, accuracy: 1e-7)
        XCTAssertEqual(end.substeps, 1)
        XCTAssertEqual(state.cells, lighter.cells)
        XCTAssertEqual(try XCTUnwrap(lighter.viscousHeat), heat * 0.5, accuracy: 1e-10)
        let data = try JSONEncoder().encode(state)
        var resumed = try JSONDecoder().decode(BasinState.self, from: data)
        XCTAssertTrue(resumed.valid(for: s))
        XCTAssertEqual(resumed.viscousHeat, heat)
        var corrupt = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        corrupt["viscousHeat"] = -1
        let damaged = try JSONDecoder().decode(BasinState.self, from: JSONSerialization.data(withJSONObject: corrupt))
        XCTAssertFalse(damaged.valid(for: s))
        for _ in 0..<12 {
            resumed.step(settings: s, physics: world)
            state.step(settings: s, physics: world)
        }
        XCTAssertEqual(state, resumed)
        state.addVelocity(V2(1, 0), at: .zero, radius: 0.3, settings: s)
        XCTAssertNil(state.viscousHeat)
    }

    func testHeatCannotAlsoPayForSprayOrSound() throws {
        let s = BasinSettings(columns: 56, rows: 30, cellSize: 0.055, level: 0.37,
                              friction: 0.02, highResolution: true, spray: 0.004)
        let physics = WorldPhysics(dynamicViscosity: 2)
        var mist = BasinState(settings: s)
        mist.addVelocity(V2(3.7, 0.1), at: V2(-0.69, 0), radius: 0.81, settings: s)
        mist.addWater(0.25, at: V2(-0.72, 0), radius: 0.91, settings: s)
        let before = mist.report(settings: s, physics: physics)
        var noMist = mist, dry = s
        dry.spray = 0
        noMist.step(settings: dry, physics: physics)
        mist.step(settings: s, physics: physics)
        let a = mist.report(settings: s, physics: physics), b = noMist.report(settings: dry, physics: physics)
        let heat = try XCTUnwrap(a.viscousHeat)
        let hydraulic = try XCTUnwrap(mist.dissipatedEnergy)
        XCTAssertGreaterThan(heat, 0)
        XCTAssertEqual(a.viscousHeat, b.viscousHeat)
        XCTAssertGreaterThan(a.droplets, 0)
        XCTAssertEqual(a.energy + hydraulic + heat, before.energy, accuracy: 0.0001)
        let available = try XCTUnwrap(noMist.dissipatedEnergy)
        XCTAssertLessThanOrEqual(a.energy - b.energy, available * Double(s.spray) + 0.0001)
        let basis = Basis(Entity(id: "test", position: .zero))
        let source = try XCTUnwrap(mist.radiation(grid: s, physics: physics, origin: .zero, frame: basis))
        XCTAssertGreaterThan(source.power, 0)
        XCTAssertLessThanOrEqual(source.power * Game.timeStep, hydraulic + 1e-8)
    }

    func testZeroAndOmittedOverridesKeepIdenticalStorageAndMotionAndStillLakeSleeps() throws {
        let s = BasinSettings(columns: 20, rows: 10, fillMax: V2(0.5, 1), highResolution: true, spray: 0.01)
        var plain = BasinState(settings: s), disabled = plain
        for _ in 0..<24 {
            plain.step(settings: s)
            disabled.step(settings: s, physics: WorldPhysics(dynamicViscosity: 0))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(plain, disabled)
        let data = try encoder.encode(disabled)
        XCTAssertEqual(try encoder.encode(plain), data)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("viscousHeat"))
        let reef = BasinPatch(center: .zero, size: V2(0.5, 1), height: 0.31)
        let setting = BasinSettings(columns: 20, rows: 10, patches: [reef])
        var lake = BasinState(settings: setting)
        let still = lake
        XCTAssertFalse(lake.step(settings: setting, physics: WorldPhysics(dynamicViscosity: 1000)))
        XCTAssertEqual(still, lake)
        XCTAssertNil(lake.viscousHeat)
    }
}
