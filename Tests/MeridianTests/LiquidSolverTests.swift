import XCTest
@testable import Meridian

final class LiquidSolverTests: XCTestCase {
    private var drop: LiquidSettings {
        LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                       fillMin: V3(repeating: 0.45), fillMax: V3(repeating: 0.55), gravity: .zero)
    }

    func testAuthoringDefaultsAndBounds() throws {
        let defaults = try JSONDecoder().decode(LiquidSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(defaults, LiquidSettings())
        let state = LiquidState(settings: defaults)
        XCTAssertEqual(defaults.particleCount, 800)
        XCTAssertEqual(Set(state.positions).count, defaults.particleCount)
        XCTAssertTrue(state.valid(for: defaults))
        for bad in [LiquidSettings(spacing: .nan), LiquidSettings(size: V3(.infinity, 1, 1)),
                    LiquidSettings(size: V3(repeating: 3), spacing: 0.1, fillMax: V3(repeating: 1)),
                    LiquidSettings(size: V3(1000, 1, 1)), LiquidSettings(fillMax: .zero),
                    LiquidSettings(fillMin: V3(0, -1, 0)), LiquidSettings(gravity: V3(0, .nan, 0)),
                    LiquidSettings(viscosity: 1.1), LiquidSettings(iterations: 0), LiquidSettings(substeps: 7),
                    LiquidSettings(jet: LiquidJet(center: V3(2, 0, 0), radius: 0.2, velocity: .zero))] {
            XCTAssertFalse(bad.isValid)
            XCTAssertTrue(LiquidState(settings: bad).positions.isEmpty)
        }
    }

    func testGravityFreeFlightAndContainerFloor() throws {
        var settings = drop
        settings.gravity = V3(0, -9.80665, 0)
        var state = LiquidState(settings: settings)
        let start = try XCTUnwrap(state.positions.first)
        XCTAssertEqual(state.positions.count, 1)
        state.step(settings: settings)
        // Two semi-implicit Euler substeps. No neighbours can add pressure.
        XCTAssertEqual(state.velocities[0].y, settings.gravity.y / 60, accuracy: 0.00001)
        XCTAssertEqual(state.positions[0].y - start.y, 3 * settings.gravity.y / (120 * 120), accuracy: 0.000001)
        for _ in 0..<35 { state.step(settings: settings) }
        XCTAssertEqual(state.positions[0].y, -0.45, accuracy: 0.000001)
        XCTAssertEqual(state.velocities[0], .zero)
    }

    func testDamBreakSpreadsInBothHorizontalAxesWithoutCollapsing() {
        let settings = LiquidSettings(size: V3(1.2, 0.8, 0.8), spacing: 0.1, fillMax: V3(0.5, 0.75, 0.625))
        var state = LiquidState(settings: settings)
        let n = settings.particleCount
        let start = state.positions.reduce(.zero, +) / Float(n)
        for _ in 0..<36 { state.step(settings: settings) }
        let mean = state.positions.reduce(.zero, +) / Float(n)
        XCTAssertTrue(state.valid(for: settings))
        XCTAssertGreaterThan(mean.x - start.x, 0.15)
        XCTAssertGreaterThan(mean.z - start.z, 0.08)
        XCTAssertLessThan(mean.y - start.y, -0.08)
        XCTAssertGreaterThan(state.positions.filter { $0.x > 0 }.count, n / 4)
        // Independent all-pairs measurement including the particle itself.
        // A ballistic pile on the floor would exceed this density manyfold.
        let density = state.positions.map { p in
            state.positions.reduce(Float.zero) { total, q in
                let r = length(p - q) / settings.spacing, t = max(0, 1 - 0.5 * r)
                return total + t * t * t * t * (1 + 2 * r)
            }
        }
        let rest: Float = 2.474601
        XCTAssertLessThan(density.max()! / rest, 1.10)
        XCTAssertGreaterThan(density.sorted()[n / 2] / rest, 0.70)
    }

    func testViscosityExchangesMomentumAndDissipatesShear() {
        var settings = drop
        settings.fillMin.x = 0.4
        settings.fillMax.x = 0.6
        settings.viscosity = 0
        var water = LiquidState(settings: settings)
        XCTAssertEqual(water.positions.count, 2)
        water.addVelocity(V3(0, 1, 0), at: water.positions[0], radius: 0.05)
        var syrup = water
        water.step(settings: settings)
        settings.viscosity = 1
        syrup.step(settings: settings)
        XCTAssertGreaterThan(syrup.velocities[1].y, 0.05)
        XCTAssertEqual(syrup.velocities[0].y + syrup.velocities[1].y, 1, accuracy: 0.00001)
        func energy(_ state: LiquidState) -> Float { state.velocities.reduce(0) { $0 + dot($1, $1) } }
        XCTAssertLessThan(energy(syrup), 0.92 * energy(water))
    }

    func testSurgeHitsThinDividerAndSettlesWithoutLeaking() {
        let settings = LiquidSettings(size: V3(1.2, 0.8, 0.6), spacing: 0.1,
                                      fillMax: V3(0.35, 0.75, 1), initialVelocity: V3(3.5, 0, 0))
        let divider = LiquidObstacle(center: .zero, size: V3(0.01, 1, 1))
        var state = LiquidState(settings: settings)
        var leadingEdge: Float = -1
        for _ in 0..<75 {
            state.step(settings: settings, obstacles: [divider])
            leadingEdge = max(leadingEdge, state.positions.map(\.x).max()!)
        }
        XCTAssertEqual(leadingEdge, -0.055, accuracy: 0.00001)
        XCTAssertTrue(state.valid(for: settings))
        let meanSquareSpeed = state.velocities.reduce(Float.zero) { $0 + dot($1, $1) } / Float(state.positions.count)
        XCTAssertLessThan(meanSquareSpeed.squareRoot(), 0.5)
    }

    func testMovingObstaclesSweepThroughWaterAndCanBeDisabled() {
        for substeps in 1...6 {
            var settings = drop
            settings.substeps = substeps
            let center = V3(0.3, 0, 0), velocity = V3(36, 0, 0)
            for solid in [LiquidObstacle(center: center, size: V3(0.005, 0.4, 0.4), velocity: velocity),
                          LiquidObstacle(center: center, radius: 0.025, velocity: velocity)] {
                var state = LiquidState(settings: settings)
                var free = state
                state.step(settings: settings, obstacles: [solid])
                XCTAssertGreaterThan(state.positions[0].x, 0.35, "substeps = \(substeps)")
                XCTAssertGreaterThan(state.velocities[0].x, 0)
                settings.collisions = false
                free.step(settings: settings, obstacles: [solid])
                XCTAssertEqual(free.positions[0].x, 0, accuracy: 0.000001)
                settings.collisions = true
            }
        }
    }

    func testNewSolidCannotPinParticleInsideTheTankFloor() {
        var settings = drop
        settings.fillMin.y = 0
        settings.fillMax.y = 0.1
        let center = V3(0, -0.4, 0)
        for solid in [LiquidObstacle(center: center, radius: 0.1),
                      LiquidObstacle(center: center, size: V3(repeating: 0.2))] {
            var state = LiquidState(settings: settings)
            state.step(settings: settings, obstacles: [solid])
            XCTAssertTrue(state.valid(for: settings))
            XCTAssertNil(solid.contact(state.positions[0], padding: 0.04999))
        }
    }

    func testLocalColliderFrameAtLargeWorldCoordinates() throws {
        let tank = Entity(id: "basin", position: D3(1e12, 5, -1e12), yaw: .pi / 2)
        let center = tank.position + Basis(tank).rotate(D3(0.15, 0, 0))
        let body = Entity(id: "paddle", position: center, scale: V3(0.3, 1, 1),
                          yaw: tank.yaw + 0.5, body: Body(kind: .kinematic))
        let obstacle = LiquidObstacle(body, relativeTo: tank)
        XCTAssertEqual(obstacle.center.x, 0.15, accuracy: 0.0002)
        var state = LiquidState(settings: drop)
        let before = try XCTUnwrap(obstacle.contact(state.positions[0], padding: 0.05))
        XCTAssertEqual(before.normal.x, -cosf(0.5), accuracy: 0.00001)
        XCTAssertEqual(before.normal.z, -sinf(0.5), accuracy: 0.00001)
        state.step(settings: drop, obstacles: [obstacle])
        XCTAssertNil(obstacle.contact(state.positions[0], padding: 0.04999))
    }

    func testPumpRecirculatesAndRestartsExactlyFromPhysicalState() throws {
        let jet = LiquidJet(center: V3(-0.3, -0.43, 0), radius: 0.21, velocity: V3(1, 3.5, 0))
        let settings = LiquidSettings(size: V3(1.2, 1.2, 0.6), spacing: 0.1, fillMax: V3(1, 0.25, 1), jet: jet)
        var state = LiquidState(settings: settings)
        let obstacles = [LiquidObstacle(center: V3(0.33, -0.51, 0), radius: 0.085)]
        for _ in 0..<15 { state.step(settings: settings, obstacles: obstacles) }
        let saved = try JSONEncoder().encode(state)
        var restored = try JSONDecoder().decode(LiquidState.self, from: saved)
        XCTAssertTrue(restored.valid(for: settings))
        for _ in 0..<15 {
            state.step(settings: settings, obstacles: obstacles)
            restored.step(settings: settings, obstacles: obstacles)
        }
        XCTAssertEqual(state, restored)
        XCTAssertTrue(state.valid(for: settings))
        XCTAssertEqual(state.positions.count, 216)
        XCTAssertGreaterThan(state.positions.map(\.y).max()!, 0.1)
        XCTAssertTrue(state.positions.allSatisfy { length($0 - obstacles[0].center) >= 0.13499 })
    }

    private var nozzle: LiquidSettings {
        let outlet = LiquidJet(center: V3(-0.4, 0, 0), radius: 0.65, velocity: V3(2, 0, 0), nozzleRadius: 0.05)
        return LiquidSettings(size: V3(2.4, 0.6, 0.4), spacing: 0.1, fillMax: V3(0.25, 1, 1),
                              gravity: V3(0, -1, 0), viscosity: 0, jet: outlet)
    }

    func testNozzleFluxAndLaunchSpacingAreIndependentOfSubstepCount() {
        for substeps in [1, 2, 4] {
            var settings = nozzle
            settings.substeps = substeps
            var state = LiquidState(settings: settings)
            for _ in 0..<30 { state.step(settings: settings) }
            // Half a second of flow with a 5 cm radius, 2 m/s outlet.
            // Seven whole litre particles have passed the plane. The
            // remainder must carry to the next tick, not round to eight.
            let stream = state.positions.indices.filter { state.positions[$0].x >= -0.4 && state.velocities[$0].x > 1.8 }
                .map { state.positions[$0] }.sorted { $0.x > $1.x }
            XCTAssertEqual(state.positions.count, settings.particleCount)
            XCTAssertEqual(stream.count, 7)
            let travelPerParticle: Float = 0.001 / (.pi * 0.05 * 0.05)
            let dt = 1 / Float(60 * substeps)
            for (i, p) in stream.enumerated() {
                let distance = 1 - Float(i + 1) * travelPerParticle
                let t = distance / 2
                XCTAssertEqual(p.x, -0.4 + distance, accuracy: 0.0001)
                XCTAssertEqual(p.y, -0.5 * t * (t + dt), accuracy: 0.0001)
            }
        }
    }

    func testNozzleFractionSurvivesSaveAndDryIntakeDoesNotCreateWater() throws {
        var settings = nozzle
        var state = LiquidState(settings: settings)
        for _ in 0..<11 { state.step(settings: settings) }
        let saved = try JSONEncoder().encode(state)
        var copy = try JSONDecoder().decode(LiquidState.self, from: saved)
        for _ in 0..<10 {
            state.step(settings: settings)
            copy.step(settings: settings)
        }
        XCTAssertEqual(state, copy)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        json["nozzlePhase"] = 1
        let bad = try JSONDecoder().decode(LiquidState.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(bad.valid(for: settings))
        json["nozzlePhase"] = 0.5
        json["inNozzle"] = settings.particleCount
        let badIndex = try JSONDecoder().decode(LiquidState.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(badIndex.valid(for: settings))

        settings.jet?.center = V3(0.95, 0, 0)
        var dry = LiquidState(settings: settings), unpowered = dry
        let inactive = LiquidSettings(size: settings.size, spacing: settings.spacing, fillMax: settings.fillMax,
                                      gravity: settings.gravity, viscosity: settings.viscosity)
        for _ in 0..<10 {
            dry.step(settings: settings)
            unpowered.step(settings: inactive)
        }
        XCTAssertEqual(dry.positions, unpowered.positions)
        XCTAssertEqual(dry.velocities, unpowered.velocities)
        dry.step(settings: inactive)
        unpowered.step(settings: inactive)
        XCTAssertEqual(dry, unpowered)
        for radius: Float in [0, -0.01, .nan, 0.07] {
            settings.jet?.nozzleRadius = radius
            XCTAssertFalse(settings.isValid)
        }
    }

    func testGameReplaysMeteredFlowAcrossPresentationRates() throws {
        let game = Game(terrain: false)
        var basin = Entity(id: "Rinse", position: .zero)
        let jet = LiquidJet(center: V3(-0.21, -0.08, 0), radius: 0.22, velocity: V3(1.1, 1.9, 0),
                            nozzleRadius: 0.05)
        basin.liquid = LiquidSettings(size: V3(0.8, 0.6, 0.3), spacing: 0.1, fillMax: V3(1, 0.34, 1), jet: jet)
        try game.upsert(basin)
        game.step(ticks: 11)
        let saved = try game.save()
        game.step(ticks: 30)
        let expected = try XCTUnwrap(game.liquidState(basin.id))
        for rate in [24, 30, 60, 120] {
            let copy = Game(terrain: false)
            try copy.load(saved)
            for _ in 0..<(rate / 2) { copy.advance(Input(), seconds: 1 / Double(rate)) }
            XCTAssertEqual(copy.tick, game.tick)
            XCTAssertEqual(copy.liquidState(basin.id), expected)
        }
    }

    func testIncompatibleRestoredStateIsRejected() throws {
        for contents in [#"{"positions":[[0,0,0]],"velocities":[]}"#,
                         #"{"positions":[[0,100,0]],"velocities":[[0,0,0]]}"#,
                         #"{"positions":[[0,0,0]],"velocities":[[1000,0,0]]}"#] {
            var bad = try JSONDecoder().decode(LiquidState.self, from: Data(contents.utf8))
            XCTAssertFalse(bad.valid(for: drop))
            let original = bad
            bad.step(settings: drop)
            XCTAssertEqual(bad, original)
        }
    }
}
