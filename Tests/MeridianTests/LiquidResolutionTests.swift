import Foundation
import XCTest
@testable import Meridian
#if canImport(Darwin)
import Darwin
#endif

final class LiquidResolutionTests: XCTestCase {
    // Binary-exact dimensions make capacity boundaries independent of rounding.
    private func fill(_ x: Int, _ y: Int, _ z: Int, budget: LiquidBudget = .realTime) -> LiquidSettings {
        LiquidSettings(size: V3(Float(x), Float(y), Float(z)) / 8, spacing: 0.125,
                       fillMax: V3(repeating: 1), gravity: .zero, iterations: 1, substeps: 1, budget: budget)
    }

    func testLegacyDefaultAndAllocationBounds() throws {
        let old = try JSONDecoder().decode(LiquidSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old.budget, .realTime)
        XCTAssertEqual(old.particleCount, 800)
        let legacy = try JSONEncoder().encode(old)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        XCTAssertNil(keys["budget"])
        XCTAssertTrue(fill(32, 16, 16).isValid)
        XCTAssertFalse(fill(32, 16, 17).isValid)
        XCTAssertTrue(fill(64, 32, 48, budget: .offline).isValid)
        let overflow = fill(64, 32, 49, budget: .offline)
        XCTAssertFalse(overflow.isValid)
        XCTAssertTrue(LiquidState(settings: overflow).positions.isEmpty)
        for budget in LiquidBudget.allCases {
            var sparse = fill(budget.axis, budget.axis, budget.cells / (budget.axis * budget.axis), budget: budget)
            sparse.fillMax = V3(0.125, 0.125, 1)
            XCTAssertTrue(sparse.isValid)
            sparse.size.z += sparse.spacing
            XCTAssertFalse(sparse.isValid)
            sparse.size = V3(Float(budget.axis + 1), 1, 1) / 8
            sparse.fillMax = V3(repeating: 1)
            XCTAssertFalse(sparse.isValid)
        }
        // A 30³ authoring mistake is still refused unless explicitly opted in.
        XCTAssertFalse(fill(30, 30, 30).isValid)
        XCTAssertTrue(fill(30, 30, 30, budget: .offline).isValid)
    }

    func testOfflineNeighboursAboveThe16BitIndexBoundary() throws {
        let settings = fill(64, 32, 33, budget: .offline)
        var state = LiquidState(settings: settings)
        XCTAssertEqual(state.positions.count, 67_584)
        let last = try XCTUnwrap(state.positions.last)
        state.addVelocity(V3(-1, 0, 0), at: last, radius: 0.01)
        state.step(settings: settings)
        XCTAssertTrue(state.valid(for: settings))
        // A truncated pair index would exchange momentum with the bottom
        // of the tank or trap before this point.
        XCTAssertLessThan(state.velocities[state.positions.count - 2].x, -0.0001)
        XCTAssertLessThan(length(state.velocities[0]), 0.0001)
    }

    func testOfflineSceneSaveBakeAndContinuationAreDeterministic() throws {
        let game = Game(terrain: false)
        var tank = Entity(id: "pool", position: .zero)
        var settings = fill(32, 12, 24, budget: .offline)
        settings.size.y *= 2
        settings.fillMax.y = 0.5
        settings.gravity = V3(0, -1, 0)
        tank.liquid = settings
        try game.upsert(tank)
        try game.stirLiquid("pool", at: D3(0, -0.2, 0), velocity: V3(0, 1, 0), radius: 0.36)
        let report = try XCTUnwrap(game.liquidReport("pool"))
        XCTAssertEqual(report.particles, 9_216)
        XCTAssertEqual(report.budget, .offline)
        XCTAssertEqual(report.particleLimit, LiquidBudget.offline.particles)

        let loaded = Game(terrain: false)
        try loaded.load(game.save())
        XCTAssertEqual(loaded.entities["pool"]?.liquid, settings)
        let url = CacheStage.temporary()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let source = SimulationCacheSource()
        try SimulationCache.bake(game, source: source, frames: 2, to: url)
        let player = try SimulationCachePlayer(url: url, scene: game)
        let resumed = try player.seek(1).fork()
        game.step()
        XCTAssertEqual(resumed.liquidState("pool"), game.liquidState("pool"))
        XCTAssertEqual(try player.seek(0).liquidState("pool"), loaded.liquidState("pool"))
        loaded.step(ticks: 2)
        resumed.step()
        XCTAssertEqual(try resumed.save(), try loaded.save())
    }

    func testSparseOfflineExtentStillHasAVisibleSurface() {
        // Even live quality would exceed the normal 1M-sample grid.
        let drops = [V3(repeating: -30), V3(repeating: 30)]
        let mesh = LiquidSurface.mesh(positions: drops, spacing: 1)
        XCTAssertFalse(mesh.indices.isEmpty)
        XCTAssertTrue(mesh.vertices.contains { $0.position.x < -29 })
        XCTAssertTrue(mesh.vertices.contains { $0.position.x > 29 })
    }

    #if canImport(Darwin)
    /// One warm-up and three measured ticks per fixture. No scene queries,
    /// meshing, rendering, files or machine-dependent pass/fail thresholds.
    func testBoundedTickCosts() throws {
        for recipe in [LiquidSettings(), fill(32, 12, 16), fill(32, 16, 24, budget: .offline)] {
            var settings = recipe
            settings.fillMax.y *= 0.5
            settings.size.y *= 2
            settings.gravity = V3(0, -9.81, 0)
            settings.iterations = 3
            settings.substeps = 2
            var state = LiquidState(settings: settings)
            state.step(settings: settings)
            let before = ProcessInfo.processInfo.systemUptime, cpu = clock()
            for _ in 0..<3 { state.step(settings: settings) }
            let milliseconds = (ProcessInfo.processInfo.systemUptime - before) * 1000 / 3
            let cpuMS = Double(clock() - cpu) * 1000 / (3 * Double(CLOCKS_PER_SEC))
            var usage = rusage()
            XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
            let peak = Double(usage.ru_maxrss) / 1_048_576
            print("Liquid \(settings.budget.rawValue) \(settings.particleCount) particles, " +
                  "\(milliseconds) ms/tick wall, \(cpuMS) ms/tick CPU, \(peak) MiB process peak RSS")
            XCTAssertTrue(state.valid(for: settings))
        }
    }
    #endif
}
