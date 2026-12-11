import Foundation
import Dispatch
import XCTest
@testable import Meridian

final class BasinSolverTests: XCTestCase {
    func testGridCoordinatesPatchesAndAuthoringLimits() throws {
        XCTAssertEqual(try JSONDecoder().decode(BasinSettings.self, from: Data("{}".utf8)), BasinSettings())
        var s = BasinSettings(columns: 4, rows: 2, cellSize: 0.25, level: 1,
                              patches: [BasinPatch(center: .zero, size: V2(0.5, 0.5), height: 0.25),
                                        BasinPatch(center: V2(0.125, 0.125), size: V2(repeating: 0.25), height: 1.5)])
        let state = BasinState(settings: s)
        XCTAssertEqual(s.size, V2(1, 0.5))
        XCTAssertEqual(s.center(column: 0, row: 0), V2(-0.375, -0.125))
        XCTAssertEqual(state.bed, [0, 0.25, 0.25, 0, 0, 0.25, 1.5, 0])
        XCTAssertEqual(state.sample(at: V2(0.125, 0.125), settings: s)?.depth, 0)
        XCTAssertEqual(state.sample(at: V2(0.125, -0.125), settings: s)?.depth, 0.75)
        XCTAssertEqual(state.sample(at: s.size * 0.5, settings: s)?.elevation, 1)
        XCTAssertNil(state.sample(at: V2(0.50001, 0), settings: s))
        XCTAssertNil(state.sample(at: V2(.nan, 0), settings: s))
        let before = s
        s.friction = 0.1
        s.highResolution = true
        XCTAssertTrue(s.matchesSeed(of: before))
        s.patches.removeLast()
        XCTAssertFalse(s.matchesSeed(of: before))
        XCTAssertFalse(state.valid(for: s))
        XCTAssertTrue(BasinSettings(columns: 512, rows: 128).isValid)
        for bad in [BasinSettings(columns: 512, rows: 129), BasinSettings(columns: Int.max),
                    BasinSettings(rows: 1), BasinSettings(cellSize: .nan), BasinSettings(level: 101),
                    BasinSettings(fillMin: V2(0.1, 1)), BasinSettings(fillMax: V2(.nan, 1)),
                    BasinSettings(initialVelocity: V2(80, 80)), BasinSettings(bed: [0, 0]),
                    BasinSettings(patches: [BasinPatch(center: .zero, size: .zero, height: 0)]),
                    BasinSettings(friction: -1)] {
            XCTAssertFalse(bad.isValid)
            XCTAssertTrue(BasinState(settings: bad).cells.isEmpty)
        }
    }

    func testLakeAtRestOverUnevenBottomAndDryShelves() {
        let bed: [Float] = (0..<280).map { i in
            Float(i % 20) * 0.0625 + 0.03 * sinf(Float(i))
        }
        var s = BasinSettings(columns: 20, rows: 14, cellSize: 0.2, level: 0.75, bed: bed,
                              patches: [BasinPatch(center: V2(-0.7, 0.1), size: V2(0.8, 0.6), height: 2)])
        var state = BasinState(settings: s)
        let initial = state.cells
        XCTAssertTrue(initial.contains(.zero))
        XCTAssertTrue(initial.contains { $0.x > 0.5 })
        for i in 0..<40 {
            s.highResolution = i >= 20
            state.step(settings: s, physics: WorldPhysics(gravity: i < 10 ? 0 : 12.4))
        }
        XCTAssertEqual(state.cells, initial)
        XCTAssertEqual(state.report(settings: s).peakSpeed, 0)
    }

    func testLevelLakeReusesGeometryAfterLoadAndWakesOnForcing() throws {
        let s = BasinSettings(columns: 10, rows: 8)
        var lake = BasinState(settings: s)
        XCTAssertFalse(lake.step(settings: s))
        XCTAssertEqual(lake.substeps, 0)
        let data = try JSONEncoder().encode(lake)
        var copy = try JSONDecoder().decode(BasinState.self, from: data)
        XCTAssertEqual(copy, lake)
        XCTAssertFalse(copy.step(settings: s, physics: WorldPhysics(gravity: 1.62)))
        copy.addVelocity(V2(0.9, 0), at: .zero, radius: 0.2, settings: s)
        XCTAssertTrue(copy.step(settings: s))
        lake.addWater(-0.002, at: .zero, radius: 0.2, settings: s)
        let lowered = lake.cells
        XCTAssertFalse(lake.step(settings: s, physics: WorldPhysics(gravity: 0)))
        XCTAssertEqual(lake.cells, lowered)
        XCTAssertTrue(lake.step(settings: s))
        XCTAssertNotEqual(lake.cells, lowered)
    }

    func testSeparatedLakeStaysBalancedWhileAnotherReachMoves() {
        let bed = (0..<320).map { 0.13 * sinf(Float($0) * 0.2) }
        let ridge = BasinPatch(center: .zero, size: V2(0.25, 20), height: 2)
        for enhanced in [false, true] {
            let s = BasinSettings(columns: 32, rows: 10, bed: bed, patches: [ridge], highResolution: enhanced)
            var state = BasinState(settings: s)
            let initial = state.cells
            state.addVelocity(V2(1.8, -0.15), at: V2(-1, 0), radius: 0.45, settings: s)
            for _ in 0..<28 { XCTAssertTrue(state.step(settings: s)) }
            XCTAssertNotEqual(state.cells, initial)
            for i in state.cells.indices where i % s.columns >= 17 {
                XCTAssertEqual(state.cells[i], initial[i])
            }
        }
    }

    func testDamBreakFollowsGravityAndTheDryBedRarefaction() throws {
        let s = BasinSettings(columns: 160, rows: 3, cellSize: 0.075, level: 1,
                              fillMax: V2(0.5, 1), friction: 0)
        let start = BasinState(settings: s)
        let g = WorldPhysics.standardGravity
        var earth = start, light = start, zero = start
        for _ in 0..<36 {
            earth.step(settings: s)
            light.step(settings: s, physics: WorldPhysics(gravity: g * 0.25))
            light.step(settings: s, physics: WorldPhysics(gravity: g * 0.25))
            zero.step(settings: s, physics: WorldPhysics(gravity: 0))
        }
        XCTAssertEqual(zero.cells, start.cells)
        XCTAssertGreaterThan(earth.substeps, 1)
        XCTAssertTrue(earth.valid(for: s))
        let initial = start.report(settings: s), final = earth.report(settings: s)
        XCTAssertEqual(final.volume, initial.volume, accuracy: initial.volume * 0.000003)
        XCTAssertLessThan(final.energy, initial.energy)
        // Ritter's dry-bed solution inside the expansion fan, away from
        // the numerically spread leading tip and the reflecting end walls.
        let c = Float(g.squareRoot())
        for x in [72, 80, 90, 100] {
            let p = s.center(column: x, row: 1), xi = p.x / 0.6
            let sample = try XCTUnwrap(earth.sample(at: p, settings: s))
            let expectedDepth = (2 * c - xi) * (2 * c - xi) / (9 * Float(g))
            XCTAssertEqual(sample.depth, expectedDepth, accuracy: 0.055)
            XCTAssertEqual(sample.velocity.x, 2 * (c + xi) / 3, accuracy: 0.27)
            XCTAssertEqual(sample.velocity.y, 0, accuracy: 0.0001)
            let slow = try XCTUnwrap(light.sample(at: p, settings: s))
            XCTAssertEqual(slow.depth, sample.depth, accuracy: 0.012)
            XCTAssertEqual(slow.velocity.x * 2, sample.velocity.x, accuracy: 0.045)
        }
        XCTAssertGreaterThan(try XCTUnwrap(earth.sample(at: V2(2, 0), settings: s)).depth, 0.03)
        XCTAssertEqual(earth.sample(at: V2(4.5, 0), settings: s)?.depth, 0)
    }

    func testLimitedSecondOrderPreservesStandingWaveAmplitude() {
        let s = BasinSettings(columns: 48, rows: 3, cellSize: 0.25, level: 1, friction: 0)
        let wavelength = s.size.x / 2
        let weights = (0..<s.columns).map { i in
            cosf(2 * Float.pi * s.center(column: i, row: 0).x / wavelength)
        }
        var initial = BasinState(settings: s)
        for z in 0..<s.rows {
            for x in 0..<s.columns {
                let amount = 0.01 * weights[x] * s.cellSize * s.cellSize
                initial.addWater(Double(amount), at: s.center(column: x, row: z), radius: 0.05, settings: s)
            }
        }
        // After one period of the linearized wave the original cosine
        // amplitude should reappear, at the same phase, with no net flow.
        let period = Double(wavelength) / WorldPhysics.standardGravity.squareRoot()
        let ticks = Int((period / Game.timeStep).rounded())
        func amplitude(_ enhanced: Bool) -> Float {
            var state = initial, settings = s
            settings.highResolution = enhanced
            for _ in 0..<ticks { state.step(settings: settings) }
            let final = state.report(settings: settings)
            XCTAssertTrue(state.valid(for: settings))
            XCTAssertEqual(final.volume, initial.report(settings: s).volume, accuracy: 0.00004)
            XCTAssertEqual(final.momentum.x, 0, accuracy: 0.01)
            var sum: Float = 0
            for x in 0..<s.columns { sum += (state.cells[x].x - s.level) * weights[x] }
            return 2 * sum / Float(s.columns)
        }
        let first = amplitude(false), second = amplitude(true)
        if ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_BASINS"] == "1" {
            print("Standing wave after one period, retained amplitude \(first * 100) first order, \(second * 100) second order")
        }
        XCTAssertGreaterThan(second, first * 1.4)
        XCTAssertGreaterThan(second, 0.0085)
        XCTAssertLessThan(second, 0.0101)
    }

    func testFloodStopsAtClosedWallWrapsEndsAndOvertopsLowWeir() {
        func downstream(width: Float, height: Float) -> Double {
            let patch = BasinPatch(center: .zero, size: V2(0.5, width), height: height)
            let s = BasinSettings(columns: 48, rows: 20, cellSize: 0.125, level: 0.75,
                                  fillMax: V2(0.375, 1), patches: [patch])
            var state = BasinState(settings: s)
            let volume = state.report(settings: s).volume
            for _ in 0..<46 { state.step(settings: s) }
            XCTAssertTrue(state.valid(for: s))
            XCTAssertEqual(state.report(settings: s).volume, volume, accuracy: volume * 0.000005)
            var result = 0.0
            for i in state.cells.indices {
                if state.bed[i] > 2 { XCTAssertEqual(state.cells[i], .zero) }
                if i % s.columns >= 28 { result += Double(state.cells[i].x) }
            }
            return result * Double(s.cellSize * s.cellSize)
        }
        XCTAssertEqual(downstream(width: 4, height: 3), 0)
        XCTAssertGreaterThan(downstream(width: 1.25, height: 3), 0.055)
        XCTAssertGreaterThan(downstream(width: 4, height: 0.1), 0.055)
    }

    func testManningDragMatchesUniformReachAndDoesNotReverse() throws {
        let s = BasinSettings(columns: 32, rows: 6, cellSize: 0.2, level: 0.5,
                              initialVelocity: V2(2, 0), friction: 0.2)
        var state = BasinState(settings: s)
        state.step(settings: s)
        let sample = try XCTUnwrap(state.sample(at: .zero, settings: s))
        let k = WorldPhysics.standardGravity * 0.04 / pow(0.5, 4.0 / 3)
        XCTAssertEqual(Double(sample.velocity.x), 2 / (1 + 2 * k * Game.timeStep), accuracy: 0.00002)
        XCTAssertEqual(sample.depth, 0.5, accuracy: 0.00001)
        XCTAssertEqual(sample.velocity.y, 0, accuracy: 0.00001)
    }

    func testBodyReactionAddsImpulseWithoutChangingWaterVolume() throws {
        let s = BasinSettings(columns: 16, rows: 16, cellSize: 0.25, level: 0.5, friction: 0,
                              highResolution: true)
        let physics = WorldPhysics(waterDensity: 800)
        var state = BasinState(settings: s)
        XCTAssertFalse(state.step(settings: s, physics: physics))
        let before = state.report(settings: s, physics: physics)
        let i = 8 * s.columns + 8
        let impulse = SIMD2<Double>(12.5, -6.25)
        let rate = physics.waterDensity * Double(s.cellSize * s.cellSize)
        state.applyReaction([i: impulse], massPerDepth: rate)
        let probe = try XCTUnwrap(state.sample(at: s.center(column: 8, row: 8), settings: s))
        XCTAssertEqual(probe.velocity, V2(0.5, -0.25))
        XCTAssertEqual(state.report(settings: s, physics: physics).momentum, impulse)
        XCTAssertTrue(state.step(settings: s, physics: physics))
        let after = state.report(settings: s, physics: physics)
        XCTAssertEqual(after.volume, before.volume, accuracy: 0.000001)
        XCTAssertEqual(after.momentum.x, impulse.x, accuracy: 0.00005)
        XCTAssertEqual(after.momentum.y, impulse.y, accuracy: 0.00005)
        state.applyReaction([i: SIMD2(1e25, -1e25)], massPerDepth: rate)
        XCTAssertTrue(state.valid(for: s))
    }

    func testHullFootprintCannotReachAcrossDryOrPerchedWater() {
        let ridge = BasinPatch(center: .zero, size: V2(0.25, 2), height: 1)
        let s = BasinSettings(columns: 9, rows: 7, cellSize: 0.25, patches: [ridge])
        var state = BasinState(settings: s)
        func footprint() -> [Int] {
            state.wetFootprint(V2(-0.25, 0), radius: 0.85, settings: s).map { $0.0 }
        }
        let dry = footprint()
        XCTAssertFalse(dry.isEmpty)
        XCTAssertEqual(dry, dry.sorted())
        XCTAssertTrue(dry.allSatisfy { $0 % s.columns < 4 })
        // Water sits on top of the ridge, above both free surfaces.
        for row in 0..<s.rows {
            state.addWater(0.0125, at: s.center(column: 4, row: row), radius: 0.05, settings: s)
        }
        XCTAssertTrue(state.cells.allSatisfy { $0.x > 0 })
        XCTAssertEqual(footprint(), dry)
        // Flood just one pair of neighboring cells over the crest. The
        // two sides now communicate through the narrow shared passage.
        for x in [3, 5] {
            state.addWater(0.05, at: s.center(column: x, row: 3), radius: 0.05, settings: s)
        }
        XCTAssertTrue(footprint().contains(3 * s.columns + 5))
    }

    func testWetFootprintsRequireFaceConnectivityAndDoNotWrapRows() {
        let s = BasinSettings(columns: 4, rows: 3, cellSize: 0.25, level: 0)
        var state = BasinState(settings: s)
        let source = s.center(column: 3, row: 0)
        XCTAssertTrue(state.wetFootprint(source, radius: 1, settings: s).isEmpty)
        for i in [3, 4, 6] {
            let p = s.center(column: i % s.columns, row: i / s.columns)
            state.addWater(0.01, at: p, radius: 0.05, settings: s)
        }
        XCTAssertEqual(state.wetFootprint(source, radius: 1, settings: s).map { $0.0 }, [3])
        state.addWater(0.01, at: s.center(column: 3, row: 1), radius: 0.05, settings: s)
        XCTAssertEqual(state.wetFootprint(source, radius: 1, settings: s).map { $0.0 }, [3, 6, 7])
    }

    func testPourDrainAndImpulseRespectMassAndMomentum() throws {
        let s = BasinSettings(columns: 16, rows: 16, cellSize: 0.25, level: 0.5, friction: 0)
        let p = s.center(column: 8, row: 8)
        var state = BasinState(settings: s)
        let before = state.report(settings: s)
        XCTAssertEqual(before.volume, 8)
        XCTAssertEqual(before.mass, 8_000)
        state.addVelocity(V2(1.5, -0.5), at: p, radius: 0.05, settings: s)
        let impulse = state.report(settings: s)
        XCTAssertEqual(impulse.momentum, SIMD2(46.875, -15.625))
        XCTAssertEqual(state.addWater(0.03125, at: p, radius: 0.02, settings: s), 0.03125)
        XCTAssertEqual(state.report(settings: s).momentum, impulse.momentum)
        XCTAssertEqual(state.sample(at: p, settings: s)?.velocity, V2(0.75, -0.25))
        XCTAssertEqual(state.addWater(-0.03125, at: p, radius: 0.02, settings: s), -0.03125)
        XCTAssertEqual(state.report(settings: s).momentum, impulse.momentum * 0.5)
        state.step(settings: s)
        let after = state.report(settings: s)
        XCTAssertEqual(after.volume, before.volume, accuracy: 0.000001)
        XCTAssertEqual(after.momentum.x, impulse.momentum.x * 0.5, accuracy: 0.00005)
        XCTAssertEqual(after.momentum.y, impulse.momentum.y * 0.5, accuracy: 0.00005)
        XCTAssertEqual(state.addWater(-1e6, at: .zero, radius: 4, settings: s), -after.volume, accuracy: 1e-9)
        XCTAssertTrue(state.cells.allSatisfy { $0 == .zero })
        XCTAssertEqual(state.addWater(-1, at: .zero, radius: 0.2, settings: s), 0)
        XCTAssertEqual(state.addWater(0.5, at: .zero, radius: 1, settings: s), 0.5, accuracy: 0.000001)
        XCTAssertEqual(state.report(settings: s, physics: WorldPhysics(waterDensity: 800)).mass, 400, accuracy: 0.001)
    }

    func testSteepWetDryFrontIsFiniteAndResumesIdentically() throws {
        var s = BasinSettings(columns: 24, rows: 8, cellSize: 0.05, level: 2, fillMax: V2(0.5, 1),
                              initialVelocity: V2(12, 0),
                              patches: [BasinPatch(center: V2(0.3, 0), size: V2(0.15, 0.2), height: 1)])
        let physics = WorldPhysics(gravity: 100)
        var state = BasinState(settings: s)
        let volume = state.report(settings: s).volume
        for _ in 0..<5 { state.step(settings: s, physics: physics) }
        let data = try JSONEncoder().encode(state)
        var loaded = try JSONDecoder().decode(BasinState.self, from: data)
        XCTAssertTrue(loaded.valid(for: s))
        s.highResolution = true
        for _ in 0..<6 {
            state.step(settings: s, physics: physics)
            loaded.step(settings: s, physics: physics)
            XCTAssertTrue(state.valid(for: s))
            XCTAssertLessThan(state.substeps, BasinStepper.maximumSteps)
        }
        XCTAssertEqual(loaded, state)
        XCTAssertEqual(state.report(settings: s).volume, volume, accuracy: volume * 0.00001)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var cells = try XCTUnwrap(object["cells"] as? [[Double]])
        cells[0] = [-1, 0, 0]
        object["cells"] = cells
        let broken = try JSONDecoder().decode(BasinState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(broken.valid(for: s))
    }

    /// Optional, solver-only timing. Every wet cell starts moving and the
    /// bottom varies in both directions. Rendering and reports are excluded.
    func testBasinSolverTiming() {
        let profile = ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_BASINS"] == "1"
        func measure(_ columns: Int, _ rows: Int, enhanced: Bool) {
            let bed = (0..<(columns * rows)).map { i in
                0.07 * sinf(Float(i / columns) * 0.12) * cosf(Float(i % columns) * 0.19)
            }
            let s = BasinSettings(columns: columns, rows: rows, initialVelocity: V2(1.25, 0.15),
                                  bed: bed, highResolution: enhanced)
            var state = BasinState(settings: s)
            let volume = state.report(settings: s).volume
            if profile { for _ in 0..<12 { state.step(settings: s) } }
            var times = [Double](), steps = 0
            for _ in 0..<(profile ? 120 : 3) {
                let start = DispatchTime.now().uptimeNanoseconds
                state.step(settings: s)
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                times.append(Double(elapsed) / 1_000_000)
                steps += state.substeps
            }
            times.sort()
            let drift = abs(state.report(settings: s).volume - volume) / volume
            XCTAssertLessThan(drift, 0.00001)
            XCTAssertTrue(state.valid(for: s))
            XCTAssertGreaterThan(steps, 0)
            guard profile else { return }
            let mode = enhanced ? "second order" : "first order"
            print("Basin solver \(columns)x\(rows), \(mode), median \((times[59] + times[60]) / 2) ms," +
                  " p95 \(times[113]) ms, \(steps) substeps in 120 ticks, relative volume drift \(drift)")
        }
        let sizes = profile ? [(64, 32), (128, 64), (256, 128), (256, 256)] : [(64, 32)]
        for (columns, rows) in sizes {
            measure(columns, rows, enhanced: false)
            measure(columns, rows, enhanced: true)
        }
    }
}
