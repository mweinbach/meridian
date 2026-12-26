import Foundation
import XCTest
@testable import Meridian

final class SmokeResolutionTests: XCTestCase {
    private func plume(_ resolution: [Int]) throws -> Game {
        let game = Game(seed: 27, terrain: false)
        var domain = Entity(id: "plume", mesh: "cube", position: .zero, scale: V3(4, 4, 4))
        domain.smokeVolume = SmokeVolume(resolution: resolution, kind: .fireAndSmoke, pressureIterations: 8)
        try game.upsert(domain)
        var source = Entity(id: "source", mesh: "sphere", position: D3(1.5, 0, 0),
                            scale: V3(0.5, 0.5, 0.5), hidden: true)
        source.smokeEmitter = SmokeEmitter(density: 2, temperature: 3, fuel: 2, noise: 0, rate: 24)
        try game.upsert(source)
        return game
    }

    func testBudgetsAreCheckedBeforeAllocationAndPreserveLegacyScenes() throws {
        let defaults = try JSONDecoder().decode(SmokeVolume.self, from: Data("{}".utf8))
        XCTAssertEqual(defaults.resolution, [32, 32, 32])
        XCTAssertEqual(defaults.pressureIterations, 32)
        XCTAssertFalse(defaults.isHighResolution)
        XCTAssertEqual(defaults.solverBytes, 53 * 32 * 32 * 32 + 8 * 3 * 32 * 32)
        let old = SmokeVolume(resolution: [128, 128, 64], pressureIterations: 120)
        XCTAssertNil(old.fault)
        let full = SmokeVolume(resolution: [256, 128, 128])
        XCTAssertNil(full.fault)
        XCTAssertEqual(full.cellCount, 4_194_304)
        XCTAssertEqual(full.maximumPressureIterations, 32)
        XCTAssertLessThan(full.solverBytes, 224 << 20)
        XCTAssertNotNil(SmokeVolume(resolution: full.resolution, pressureIterations: 33).fault)
        XCTAssertNotNil(SmokeVolume(resolution: [256, 256, 65]).fault)
        let huge = SmokeVolume(resolution: [Int.max, Int.max, Int.max])
        XCTAssertNotNil(huge.fault)
        XCTAssertEqual(huge.cellCount, 0)

        let game = Game(seed: 1, terrain: false)
        var a = Entity(id: "a", mesh: "cube", position: .zero)
        a.smokeVolume = full
        try game.upsert(a)
        var b = Entity(id: "b", mesh: "cube", position: .zero)
        b.smokeVolume = full
        try game.upsert(b)
        var extra = Entity(id: "c", mesh: "cube", position: .zero)
        extra.smokeVolume = defaults
        XCTAssertThrowsError(try game.upsert(extra))
        XCTAssertNil(game.entities["c"])
        // A saved scene can also arrive without going through upsert.
        var raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: game.save()) as? [String: Any])
        var entities = try XCTUnwrap(raw["entities"] as? [[String: Any]])
        entities.append(try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(extra)) as? [String: Any]))
        raw["entities"] = entities
        let overBudget = try JSONSerialization.data(withJSONObject: raw)
        XCTAssertThrowsError(try game.load(overBudget))
        XCTAssertNil(game.entities["c"])
        XCTAssertEqual(game.entities["a"]?.smokeVolume, full)
        game.step(ticks: 1)
        XCTAssertTrue(game.smokeStates.isEmpty, "Domains without sources must stay allocation-free")
        let restored = Game(seed: 2, terrain: false)
        try restored.load(game.save())
        XCTAssertEqual(restored.entities["a"]?.smokeVolume, full)
        XCTAssertTrue(restored.smokeStates.isEmpty)

        // Legacy scenes may already contain more than eight configured domains.
        let legacy = Game(seed: 3, terrain: false)
        for i in 0..<9 {
            var domain = Entity(id: "old\(i)", mesh: "cube", position: .zero)
            domain.smokeVolume = old
            try legacy.upsert(domain)
        }
        try restored.load(legacy.save())
        XCTAssertEqual(restored.entities["old8"]?.smokeVolume, old)
    }

    func testModestAndMillionCellFireStepSampleRenderAndRestore() throws {
        // Time the ordinary path independently. No timing threshold depends on host load.
        for size in [[32, 32, 32], [192, 80, 69]] {
            let game = try plume(size)
            let settings = try XCTUnwrap(game.entities["plume"]?.smokeVolume)
            let ticks = settings.isHighResolution ? 1 : 3
            let start = Date()
            game.step(ticks: ticks)
            let ms = Date().timeIntervalSince(start) * 1000 / Double(ticks)
            print("[SmokeResolution] \(size) \(settings.cellCount) cells, \(settings.solverBytes) solver bytes, \(ms) ms/tick (\(ticks) ticks including first allocation)")
            let report = try game.smokeReport("plume")
            XCTAssertEqual(report.resolution, size)
            XCTAssertEqual(report.stepTick, ticks)
            XCTAssertGreaterThan(report.totalDensity, 0)
            XCTAssertGreaterThan(report.totalFuel, 0)
            let point = D3(1.5, 0, 0)
            let sample = try game.smokeSample(at: point, entity: "plume")
            XCTAssertGreaterThan(sample.density, 0)
            XCTAssertGreaterThan(sample.temperature, 0)
            XCTAssertGreaterThan(sample.fuel, 0)
            XCTAssertEqual(try game.smokeSample(at: D3(2.01, 0, 0)).density, 0)

            game.camera.position = D3(1.5, 0, 3)
            let scene = game.scene(indirect: false)
            let volume = try XCTUnwrap(scene.volumes.first)
            XCTAssertEqual([volume.textureNX, volume.textureNY, volume.textureNZ], size)
            XCTAssertEqual(volume.packedRG16F.count, 2 * settings.cellCount)
            XCTAssertEqual(volume.marchStepLimit, settings.isHighResolution ? 512 : 256)
            let index = (size[2] / 2 * size[1] + size[1] / 2) * size[0] + size[0] * 7 / 8
            XCTAssertGreaterThan(volume.packedRG16F[index * 2], 0)
            XCTAssertGreaterThan(volume.packedRG16F[index * 2 + 1], 0)
            let trans = SoftwareVolumes.transmittance(scene.volumes, origin: .zero,
                                                       direction: V3(0, 0, -1), tMin: 0, tMax: 6)
            XCTAssertLessThan(trans, 1)
            XCTAssertGreaterThan(trans, 0)
            if settings.isHighResolution {
                XCTAssertGreaterThan(settings.cellCount, 1_048_576)
                XCTAssertGreaterThan(index % size[0], 128)
                let state = try XCTUnwrap(game.smokeStates["plume"])
                var frame = state.cachedSnapshot(includeFuel: true)
                XCTAssertEqual(frame.smokeDensity.count, settings.cellCount * 2)
                let decoded = try XCTUnwrap(SmokeGridState(cached: frame))
                XCTAssertEqual(decoded.density[index], state.density[index], accuracy: 0.001)
                XCTAssertEqual(decoded.fuel[index], state.fuel[index], accuracy: 0.001)
                frame.smokeW.removeLast()
                XCTAssertNil(SmokeGridState(cached: frame))
                frame.nx = Int.max
                XCTAssertNil(SmokeGridState(cached: frame))
                let exact = try XCTUnwrap(ExactSmokeCheckpoint.encode(["plume": state]))
                XCTAssertEqual(ExactSmokeCheckpoint.decode(exact, matching: game)?["plume"]?.fuel[index], state.fuel[index])
                XCTAssertNil(ExactSmokeCheckpoint.decode(Array(exact.dropLast()), matching: game))
            }
        }
    }
}
