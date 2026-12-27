import Foundation
import XCTest
@testable import Meridian

/// A scene with every solver the cache stores: rigid bodies resting and
/// tumbling, a breakable wall, fabric and classic cloth, a hair groom, a
/// liquid tank, a basin, a volume ocean, weather and a sequence camera.
enum CacheStage {
    static func workshop(ocean: Bool = true) throws -> Game {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        for i in 0..<3 {
            try game.upsert(Entity(id: "crate\(i)", position: D3(-3, 0.52 + Double(i) * 1.02, 0),
                                   body: Body(mass: 1)))
        }
        var spinner = Entity(id: "spinner", position: D3(3, 2, 0), body: Body(mass: 2))
        spinner.body?.angularVelocity = V3(0, 14, 3)
        spinner.velocity = D3(0, 3, 0)
        try game.upsert(spinner)
        var wall = Entity(id: "wall", position: D3(0, 1, -4), scale: V3(3, 2, 0.4), solid: true)
        wall.fracture = Fracture(columns: 3, rows: 2)
        try game.upsert(wall)
        try game.upsert(Entity(id: "ram", position: D3(0, 1, -1.5), velocity: D3(0, 0, -18), body: Body(mass: 40)))
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.6, height: 1.2, segments: 8), as: "sheet")
        var banner = Entity(id: "banner", mesh: "sheet", position: D3(-1, 3, 2), pitch: .pi / 2)
        banner.cloth = ClothSettings(fabric: FabricSettings(preset: .canvas))
        try game.upsert(banner)
        var flag = Entity(id: "flag", mesh: "sheet", position: D3(1, 3, 2), pitch: .pi / 2)
        flag.cloth = ClothSettings()
        try game.upsert(flag)
        try game.modelShape(ShapeRecipe(kind: "hair", radius: 0.1, height: 0.4, thickness: 0.01, segments: 4), as: "groom")
        var lock = Entity(id: "lock", mesh: "groom", position: D3(2, 2, 2), roll: .pi / 2)
        lock.hair = HairSettings()
        try game.upsert(lock)
        var tank = Entity(id: "tank", position: D3(6, 1, 6))
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1, fillMin: V3(0.1, 0.1, 0.1), fillMax: V3(0.5, 0.6, 0.9))
        try game.upsert(tank)
        var lake = Entity(id: "lake", position: D3(-6, 0, 6))
        lake.basin = BasinSettings(columns: 16, rows: 10, cellSize: 0.25, level: 0.5)
        try game.upsert(lake)
        if ocean {
            let box = OceanVolume(center: SIMD2(0, 12), cells: SIMD3(12, 8, 12), cellSize: 0.3,
                                  waterLayers: 4, boundaryCells: 0, bed: nil, startAtRest: false)
            game.environment.ocean = Ocean(level: -3, height: 0.4, direction: V2(1, 0), windSpeed: 4, volume: box)
        }
        game.environment.weatherSystem = WeatherSystem(seed: 9, gustSpeed: 5)
        game.environment.weather = Weather(wind: V3(2, 0, 1), rain: 0.4, wetness: 0.2)
        try game.setCutscene(Cutscene(duration: 120, cameras: [
            CameraKey(tick: 0, position: D3(0, 3, 9), yaw: 0, pitch: -0.2),
            CameraKey(tick: 119, position: D3(4, 3, 7), yaw: 0.6, pitch: -0.1)]), named: "take")
        return game
    }

    static func temporary(_ name: String = "cache") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("meridian-\(UUID().uuidString)")
            .appendingPathComponent("\(name).\(SimulationCache.fileExtension)")
    }
}

final class SimulationCacheTests: XCTestCase {
    func testColumnsRoundTripTheWholeSave() throws {
        let game = try CacheStage.workshop()
        game.step(ticks: 7)
        let columns = try game.simulationColumns()
        let copy = try game.fork()
        try copy.restoreSimulation(columns)
        XCTAssertEqual(try copy.save(), try game.save())
        XCTAssertEqual(try copy.simulationColumns(), columns)
        // Encoding is independent of dictionary layout: a reloaded game encodes the same bytes.
        let loaded = Game(terrain: false)
        try loaded.load(game.save())
        XCTAssertEqual(try loaded.simulationColumns(), columns)
    }

    func testEveryCachedFrameEqualsTheSteppedStateAndContinuesIdentically() throws {
        let game = try CacheStage.workshop()
        let url = CacheStage.temporary()
        let source = SimulationCacheSource(sequence: "take")
        let report = try SimulationCache.bake(game, source: source, frames: 61, to: url,
                                              options: SimulationBakeOptions(keyInterval: 8))
        XCTAssertEqual(report.frames, 61)
        XCTAssertTrue(report.lossless)
        let stepped = try game.cacheStart(source)
        let player = try SimulationCachePlayer(url: url, scene: game)
        var saves = [Data]()
        for tick in 0...60 {
            if tick > 0 { stepped.step() }
            saves.append(try stepped.save())
        }
        // Random order: every frame decodes from its key frame on its own.
        for tick in [60, 3, 17, 16, 0, 59, 31, 8, 7] {
            XCTAssertEqual(try player.seek(tick).save(), saves[tick], "frame \(tick)")
        }
        XCTAssertGreaterThan(stepped.entities.count, 13, "the wall has broken into pieces")
        XCTAssertTrue(stepped.fractureEvents.isEmpty == false || stepped.entities.keys.contains { $0.hasPrefix("wall") && $0 != "wall" })
        // A restored frame continues exactly like the stepped game.
        let resumed = try player.seek(30).fork()
        resumed.step(ticks: 30)
        XCTAssertEqual(try resumed.save(), saves[60])
    }

    func testPartialAndInterruptedBakesResumeToTheSameFrames() throws {
        let game = try CacheStage.workshop(ocean: false)
        let source = SimulationCacheSource(sequence: "take")
        let whole = CacheStage.temporary("whole"), parts = CacheStage.temporary("parts")
        try SimulationCache.bake(game, source: source, frames: 41, to: whole, options: .init(keyInterval: 10))
        let first = try SimulationCache.bake(game, source: source, frames: 15, to: parts, options: .init(keyInterval: 10))
        XCTAssertEqual(first.baked, 15)
        // Close the writer before simulating interruption. Remove the index
        // and cut into the final frame, independent of the writer's lifetime.
        let bake = try SimulationBake(scene: game, source: source, url: parts, options: .init(keyInterval: 10))
        XCTAssertEqual(bake.frames, 15)
        try bake.bake(through: 27)
        try bake.finish()
        let frameEnd = try SimulationCacheReader(url: parts).validEnd
        let handle = try FileHandle(forUpdating: parts)
        try handle.truncate(atOffset: frameEnd - 40)
        try handle.close()
        let torn = try SimulationCacheReader(url: parts)
        XCTAssertFalse(torn.finalized)
        XCTAssertLessThan(torn.frameCount, 28)
        XCTAssertGreaterThanOrEqual(torn.frameCount, 26)
        let last = try SimulationCache.bake(game, source: source, frames: 41, to: parts, options: .init(keyInterval: 10))
        XCTAssertEqual(last.resumedAt, torn.frameCount)
        XCTAssertEqual(last.frames, 41)
        let a = try SimulationCacheReader(url: whole), b = try SimulationCacheReader(url: parts)
        for frame in 0..<41 { XCTAssertEqual(try a.columns(at: frame), try b.columns(at: frame), "frame \(frame)") }
        // Bake time lives in the index, so the torn session's time is lost; the final session counts.
        XCTAssertEqual(b.stats.sessions, 1)
        XCTAssertTrue(b.finalized)
    }

    func testStaleCachesNameWhatChanged() throws {
        let game = try CacheStage.workshop(ocean: false)
        let url = CacheStage.temporary()
        let source = SimulationCacheSource(sequence: "take")
        try SimulationCache.bake(game, source: source, frames: 5, to: url)
        XCTAssertEqual(SimulationCache.status(of: url, scene: game, source: source), .ready(frames: 5, finished: true))
        var crate = try XCTUnwrap(game.entities["crate1"])
        crate.position.x += 0.01
        try game.upsert(crate)
        game.physics.velocityIterations = 30
        guard case .stale(let reasons) = SimulationCache.status(of: url, scene: game, source: source) else {
            return XCTFail("an edited scene must make the cache stale")
        }
        XCTAssertEqual(reasons, ["entity crate1, physics changed"])
        XCTAssertThrowsError(try SimulationCachePlayer(url: url, scene: game)) { error in
            guard case SimulationCacheError.stale(_, let why) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(why, reasons)
        }
        XCTAssertThrowsError(try SimulationBake(scene: game, source: source, url: url))
        let replaced = try SimulationCache.bake(game, source: source, frames: 3, to: url, options: .init(replace: true))
        XCTAssertEqual(replaced.replaced, reasons)
        XCTAssertEqual(SimulationCache.status(of: url, scene: game, source: source), .ready(frames: 3, finished: true))
        XCTAssertEqual(SimulationCache.status(of: url, scene: game, source: .init(sequence: "take", shot: nil)),
                       .ready(frames: 3, finished: true))
        if case .stale(let why) = SimulationCache.status(of: url, scene: game, source: .init()) {
            XCTAssertEqual(why.first, "it plays take, not the scene")
        } else { XCTFail("a different source is stale") }
    }

    func testDamagedAndTruncatedFilesFailSafely() throws {
        let game = try CacheStage.workshop(ocean: false)
        let url = CacheStage.temporary()
        let source = SimulationCacheSource(sequence: "take")
        try SimulationCache.bake(game, source: source, frames: 12, to: url, options: .init(keyInterval: 4))
        let original = try Data(contentsOf: url)
        let reader = try SimulationCacheReader(url: url)
        let fourth = Int(reader.entries[5].offset)
        // A flipped payload byte fails that frame and every delta that needs it.
        var damaged = original
        damaged[fourth + SimulationCacheFile.chunkHeaderSize + 3] ^= 0x40
        try damaged.write(to: url)
        let broken = try SimulationCacheReader(url: url)
        XCTAssertEqual(broken.frameCount, 12, "the index still lists every frame")
        XCTAssertNoThrow(try broken.columns(at: 4))
        XCTAssertThrowsError(try broken.columns(at: 6)) { XCTAssertTrue("\($0)".contains("checksum"), "\($0)") }
        XCTAssertNoThrow(try broken.columns(at: 8))
        // Every truncation either opens with fewer whole frames or fails with an error.
        for cut in stride(from: 0, to: original.count, by: max(1, original.count / 97)) {
            try original.prefix(cut).write(to: url)
            if let r = try? SimulationCacheReader(url: url) {
                XCTAssertFalse(r.finalized)
                for f in 0..<r.frameCount { XCTAssertNoThrow(try r.columns(at: f)) }
            }
        }
        // Absurd sizes are refused before anything is allocated.
        var head = Array("FRAM".utf8)
        head.appendLE(UInt32(0))
        head += [0, 2, 0, 0]
        head.appendLE(UInt32(0x7fff_ffff))
        head.appendLE(UInt32(0x7fff_ffff))
        head.appendLE(UInt32(0))
        head.appendLE(CacheCRC.of(head))
        try (original.prefix(Int(reader.entries[0].offset)) + Data(head) + Data(count: 64)).write(to: url)
        let refused = try SimulationCacheReader(url: url)
        XCTAssertEqual(refused.frameCount, 0)
        XCTAssertThrowsError(try refused.columns(at: 0))
        var tiny = SimulationCacheLimits()
        tiny.maximumManifest = 16
        try original.write(to: url)
        XCTAssertThrowsError(try SimulationCacheReader(url: url, limits: tiny)) { XCTAssertTrue("\($0)".contains("manifest")) }
        try Data("not a cache at all".utf8).write(to: url)
        XCTAssertThrowsError(try SimulationCacheReader(url: url))
        // Garbage that passes the checksums still has to decode as this scene's state.
        var columns = SimulationColumns()
        columns.shape = [1, 16, 2, 0x41, 0x42, 9, 2]
        columns.floats = [0]
        XCTAssertThrowsError(try game.fork().restoreSimulation(columns))
        columns.shape = [3, 3, 3, 4]
        XCTAssertThrowsError(try ColumnReader(columns))
    }

    func testQuantizedFramesAreSmallerCloseAndExactAtKeyFrames() throws {
        let game = try CacheStage.workshop(ocean: false)
        let source = SimulationCacheSource(sequence: "take")
        let exact = CacheStage.temporary("exact"), lossy = CacheStage.temporary("lossy")
        let a = try SimulationCache.bake(game, source: source, frames: 40, to: exact, options: .init(keyInterval: 20))
        let b = try SimulationCache.bake(game, source: source, frames: 40, to: lossy, options: .init(floatBits: 10, keyInterval: 20))
        XCTAssertFalse(b.lossless)
        XCTAssertLessThan(b.bytes, a.bytes)
        let x = try SimulationCacheReader(url: exact), y = try SimulationCacheReader(url: lossy)
        XCTAssertEqual(try x.columns(at: 20), try y.columns(at: 20))
        let p = try x.columns(at: 33), q = try y.columns(at: 33)
        XCTAssertEqual(p.shape, q.shape)
        XCTAssertEqual(p.doubles, q.doubles)
        for (u, v) in zip(p.floats, q.floats) {
            let f = Float(bitPattern: u), g = Float(bitPattern: v)
            XCTAssertLessThanOrEqual(abs(f - g), abs(f) / 1024 + 1e-30)
        }
        let player = try SimulationCachePlayer(url: lossy, scene: game)
        XCTAssertNoThrow(try player.seek(33))
    }
}


final class BakedPlaybackTests: XCTestCase {
    func testSequencesPlayFromTheirCacheAndContinueLiveWhereItEnds() throws {
        let scene = try CacheStage.workshop()
        let folder = CacheStage.temporary().deletingLastPathComponent()
        try SimulationCache.bake(scene, source: SimulationCacheSource(sequence: "take"), frames: 40, to: folder.appendingPathComponent("take.mcache"))
        let live = try scene.fork(), baked = try scene.fork()
        baked.playBakedSequences(from: folder)
        try live.playCutscene("take")
        try baked.playCutscene("take")
        let clock = ContinuousClock()
        var stepping = Duration.zero, presenting = Duration.zero
        for tick in 1...60 {
            stepping += clock.measure { live.step() }
            presenting += clock.measure { baked.step() }
            if tick == 39 { XCTAssertEqual(baked.bakedPlayback?.playing, "take") }
            if tick % 13 == 0 || tick == 39 || tick == 40 { XCTAssertEqual(try baked.save(), try live.save(), "tick \(tick)") }
        }
        XCTAssertEqual(try baked.save(), try live.save())
        XCTAssertEqual(baked.bakedPlayback?.presented, 39)
        XCTAssertNil(baked.bakedPlayback?.playing)
        XCTAssertNil(baked.bakedPlayback?.fallback)
        print("baked playback: stepping \(stepping / 60) per tick, cached \(presenting / 60) per tick (first 39 cached)")
    }

    func testMissingOrStaleCachesFallBackToLiveSimulation() throws {
        let scene = try CacheStage.workshop(ocean: false)
        let folder = CacheStage.temporary().deletingLastPathComponent()
        let game = try scene.fork()
        game.playBakedSequences(from: folder)
        try game.playCutscene("take")
        game.step(ticks: 2)
        XCTAssertEqual(game.bakedPlayback?.presented, 0)
        XCTAssertTrue(game.bakedPlayback?.fallback?.hasPrefix("no cache at") == true)

        try SimulationCache.bake(scene, source: SimulationCacheSource(sequence: "take"), frames: 10, to: folder.appendingPathComponent("take.mcache"))
        let edited = try scene.fork(), reference = try scene.fork()
        for game in [edited, reference] {
            var crate = try XCTUnwrap(game.entities["crate2"])
            crate.position.y += 0.3
            try game.upsert(crate)
        }
        edited.playBakedSequences(from: folder)
        try edited.playCutscene("take")
        try reference.playCutscene("take")
        edited.step(ticks: 12)
        reference.step(ticks: 12)
        XCTAssertEqual(edited.bakedPlayback?.presented, 0)
        XCTAssertEqual(edited.bakedPlayback?.fallback, "take.mcache was baked from a different start")
        XCTAssertEqual(try edited.save(), try reference.save())
        // Started mid-sequence: no cache frame matches, so it runs live.
        let late = try scene.fork()
        late.playBakedSequences(from: folder)
        try late.playCutscene("take", at: 5)
        late.step(ticks: 3)
        XCTAssertEqual(late.bakedPlayback?.presented, 0)
    }
}
