import Foundation
import XCTest
@testable import Meridian
#if canImport(Metal)
import Metal
#endif

final class LiquidBackendTests: XCTestCase {
    private func requireMetal() throws {
        #if canImport(Metal)
        if MTLCreateSystemDefaultDevice() == nil { throw XCTSkip("No Metal device") }
        #else
        throw XCTSkip("Portable host")
        #endif
    }

    private func checkMetal(_ state: LiquidState, settings: LiquidSettings,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let work = try XCTUnwrap(state.performance, file: file, line: line)
        XCTAssertNil(work.fallback, work.diagnostic ?? "Pressure fell back to CPU", file: file, line: line)
        XCTAssertEqual(work.cpuPasses, 0, file: file, line: line)
        XCTAssertEqual(work.metalPasses, settings.iterations * settings.substeps, file: file, line: line)
        XCTAssertTrue((1...settings.particleCount).contains(work.peakActiveCells), file: file, line: line)
        XCTAssertGreaterThan(work.metalBufferBytes, 0, file: file, line: line)
        XCTAssertTrue(state.valid(for: settings), file: file, line: line)
    }

    func testDefaultsAndFallbackAreExplicit() throws {
        var recipe = try JSONDecoder().decode(LiquidSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(recipe.backend, .cpu)
        let old = try JSONEncoder().encode(recipe)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        for key in ["backend", "spray", "refineSurface"] { XCTAssertNil(fields[key]) }
        var reference = LiquidState(settings: recipe), requested = reference
        reference.step(settings: recipe)
        let passes = recipe.iterations * recipe.substeps
        XCTAssertEqual(reference.performance?.cpuPasses, passes)
        XCTAssertEqual(reference.performance?.metalPasses, 0)
        recipe.backend = .metal
        requested.step(settings: recipe)
        let work = try XCTUnwrap(requested.performance)
        XCTAssertEqual(work.cpuPasses + work.metalPasses, passes)
        #if canImport(Metal)
        let available = MTLCreateSystemDefaultDevice() != nil
        #else
        let available = false
        #endif
        if available {
            try checkMetal(requested, settings: recipe)
        } else {
            XCTAssertEqual(work.fallback, .unavailable)
            XCTAssertEqual(work.cpuPasses, passes)
            XCTAssertEqual(reference, requested)
        }
        recipe.backend = .cpu
        XCTAssertEqual(recipe, LiquidSettings())
    }

    func testSmallCompressionMatchesCPUAndConservesMomentum() throws {
        try requireMetal()
        var s = LiquidSettings(size: V3(repeating: 1), spacing: 0.125,
                               fillMin: V3(repeating: 0.25), fillMax: V3(repeating: 0.75),
                               gravity: .zero, viscosity: 0.14, iterations: 4, substeps: 2)
        var cpu = LiquidState(settings: s)
        cpu.addVelocity(V3(1.4, 0.6, -0.2), at: cpu.positions[20], radius: 0.23)
        var gpu = cpu
        let initial = cpu.velocities.reduce(V3.zero, +)
        for _ in 0..<2 {
            s.backend = .cpu
            cpu.step(settings: s)
            s.backend = .metal
            gpu.step(settings: s)
            try checkMetal(gpu, settings: s)
            XCTAssertEqual(gpu.performance?.metalBatches, s.substeps)
            XCTAssertEqual(gpu.performance?.cpuGrids, 0)
            XCTAssertEqual(gpu.positions.count, s.particleCount)
            for i in cpu.positions.indices {
                XCTAssertLessThan(length(gpu.positions[i] - cpu.positions[i]), 0.002 * s.spacing)
                XCTAssertLessThan(length(gpu.velocities[i] - cpu.velocities[i]), 0.015)
            }
            XCTAssertLessThan(length(gpu.velocities.reduce(V3.zero, +) - initial), 0.002)
        }
    }

    func testSweptContactsAndPaddleConserveMassAndImpulse() throws {
        try requireMetal()
        let fill = LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                                  fillMin: V3(0.39, 0.45, 0.45), fillMax: V3(0.49, 0.55, 0.55),
                                  initialVelocity: V3(2,0,0), gravity: .zero, viscosity: 0, backend: .metal)
        let sweep = LiquidObstacle(center: V3(0.3,0,0), size: V3(0.005,0.4,0.4), velocity: V3(36,0,0))
        var water = LiquidState(settings: fill)
        water.step(settings: fill, obstacles: [sweep])
        try checkMetal(water, settings: fill)
        XCTAssertGreaterThan(water.positions[0].x, 0.35)
        XCTAssertEqual(water.performance?.metalBatches, fill.iterations * fill.substeps)

        let game = Game(terrain: false)
        game.physics.gravity = 0
        var tank = Entity(id: "tank", position: .zero)
        tank.liquid = fill
        try game.upsert(tank)
        try game.upsert(Entity(id: "paddle", position: D3(0.1,0,0), scale: V3(0.2,0.4,0.4), body: Body()))
        let start = try XCTUnwrap(game.liquidReport("tank"))
        game.step()
        let end = try XCTUnwrap(game.liquidReport("tank"))
        let paddle = try XCTUnwrap(game.entities["paddle"])
        try checkMetal(XCTUnwrap(game.liquidState("tank")), settings: fill)
        XCTAssertEqual(start.mass, end.mass)
        XCTAssertEqual(end.momentum.x + paddle.velocity.x, start.momentum.x, accuracy: 1e-5)
        XCTAssertEqual(paddle.velocity.x, 2 * start.mass / (start.mass + 1), accuracy: 1e-5)
    }

    func testMeteredDischargeAcrossBackendChangeAndCheckpoint() throws {
        try requireMetal()
        let jet = LiquidJet(center: V3(-0.4,0,0), radius: 0.65, velocity: V3(2,0,0), nozzleRadius: 0.05)
        var s = LiquidSettings(size: V3(2.4,0.6,0.4), spacing: 0.1, fillMax: V3(0.25,1,1),
                               gravity: .zero, viscosity: 0, jet: jet, backend: .metal)
        var state = LiquidState(settings: s), volume = 0.0
        for tick in 0..<30 {
            if tick == 11 {
                let data = try JSONEncoder().encode(state)
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("performance"))
                let copy = try JSONDecoder().decode(LiquidState.self, from: data)
                XCTAssertEqual(copy, state)
                XCTAssertNil(copy.performance)
                state = copy
                s.backend = .cpu
            }
            state.step(settings: s)
            if tick < 11 { try checkMetal(state, settings: s) }
            volume += state.dissipation?.dischargedVolume ?? 0
        }
        XCTAssertEqual(volume, 7 * 0.001, accuracy: 1e-8)
        XCTAssertEqual(state.positions.count, s.particleCount)
        XCTAssertTrue(state.valid(for: s))
    }

    func testCrushedCellRetriesUntouchedInputOnCPU() throws {
        try requireMetal()
        var s = LiquidSettings(size: V3(repeating: 1), spacing: 0.125,
                               fillMax: V3(repeating: 0.5), gravity: .zero, iterations: 2, substeps: 1)
        let encoded = try JSONEncoder().encode(LiquidState(settings: s))
        var scene = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        scene["positions"] = Array(repeating: [0,0,0], count: s.particleCount)
        let data = try JSONSerialization.data(withJSONObject: scene)
        var cpu = try JSONDecoder().decode(LiquidState.self, from: data)
        var trial = cpu
        cpu.step(settings: s)
        s.backend = .metal
        trial.step(settings: s)
        XCTAssertEqual(trial.performance?.fallback, .cellCapacity)
        XCTAssertEqual(trial.performance?.metalPasses, 0)
        XCTAssertEqual(trial.performance?.cpuPasses, s.iterations)
        XCTAssertEqual(cpu, trial)
    }

    func testBackendIsPartOfTheCacheKeyAndReplayNeedsNoScratch() throws {
        let game = Game(terrain: false)
        var tank = Entity(id: "pool", position: .zero)
        tank.liquid = LiquidSettings(spacing: 0.24, backend: .metal)
        try game.upsert(tank)
        let url = CacheStage.temporary()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let source = SimulationCacheSource()
        try SimulationCache.bake(game, source: source, frames: 2, to: url)
        let player = try SimulationCachePlayer(url: url, scene: game)
        let restored = try XCTUnwrap(player.seek(1).liquidState("pool"))
        XCTAssertNil(restored.performance)
        let baseline = Game(terrain: false)
        var portable = tank
        portable.liquid?.backend = .cpu
        try baseline.upsert(portable)
        XCTAssertThrowsError(try SimulationCachePlayer(url: url, scene: baseline))
        game.step()
        XCTAssertEqual(restored, game.liquidState("pool"))
        let live = game.liquidState("pool")
        tank.liquid?.backend = .cpu
        try game.upsert(tank)
        XCTAssertEqual(game.liquidState("pool"), live)
    }

    /// Run explicitly in release. Same seed and physical units on both
    /// paths, one warmup and three timed ticks. No machine speed assertion.
    func testIncreasingScale() throws {
        guard ProcessInfo.processInfo.environment["MERIDIAN_LIQUID_SCALE"] == "1" else {
            throw XCTSkip("Set MERIDIAN_LIQUID_SCALE=1 for the increasing-scale scene")
        }
        try requireMetal()
        for (x, y, z) in [(16,4,16), (32,8,32), (32,14,32), (48,16,48), (64,24,64)] {
            for backend in LiquidBackend.allCases {
                let size = V3(Float(x), Float(y * 2), Float(z)) / 16
                let s = LiquidSettings(size: size, spacing: 0.0625,
                                       fillMin: V3(0,0.5,0), fillMax: V3(repeating: 1),
                                       initialVelocity: V3(0.2,-1,0), iterations: 3, substeps: 2,
                                       budget: .offline, backend: backend)
                XCTAssertEqual(s.particleCount, x*y*z)
                var state = LiquidState(settings: s)
                state.step(settings: s)
                let start = ProcessInfo.processInfo.systemUptime
                var device = 0.0, timed = 0
                for _ in 0..<3 {
                    state.step(settings: s)
                    if let ms = state.performance?.metalMilliseconds { device += ms; timed += 1 }
                }
                let wall = 1000 * (ProcessInfo.processInfo.systemUptime - start) / 3
                let work = try XCTUnwrap(state.performance)
                if backend == .metal {
                    try checkMetal(state, settings: s)
                    XCTAssertEqual(work.bufferAllocations, 0)
                }
                let deviceTime = timed > 0 ? String(device / Double(timed)) : "n/a"
                print("Liquid \(backend.rawValue) particles=\(s.particleCount) wallMS=\(wall) deviceMS=\(deviceTime) " +
                      "peakCells=\(work.peakActiveCells) arenaBytes=\(work.metalBufferBytes) batches=\(work.metalBatches)")
                XCTAssertTrue(state.valid(for: s))
            }
        }
    }
}
