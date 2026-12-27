import Foundation
import XCTest
@testable import Meridian

final class BakedContinuityTests: XCTestCase {
    private func location() throws -> URL {
        let url = CacheStage.temporary("take")
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return url
    }

    private func stage() throws -> Game {
        let game = Game(terrain: false)
        game.usesRecordedAudio = false
        try game.setCutscene(Cutscene(duration: 12, cameras: [
            CameraKey(tick: 0, position: D3(0, 1, 3))
        ]), named: "take")
        return game
    }

    private func addImpacts(_ game: Game) throws {
        try game.upsert(Entity(id: "deck", position: D3(0, -0.125, 0),
                               scale: V3(10, 0.25, 8), solid: true, surface: .metal))
        // The two balls hit on successive ticks, on opposite sides of the listener.
        for (i, height) in [0.106, 0.147].enumerated() {
            try game.upsert(Entity(id: "ball\(i)", mesh: "sphere", position: D3(i == 0 ? -1 : 1, height, 0),
                                   scale: V3(repeating: 0.2), velocity: D3(0, -2, 0),
                                   body: Body(mass: 2, restitution: 0.5, shape: .sphere), surface: .wood))
        }
        try game.upsert(Entity(id: "bob", position: D3(1, 4, 0), velocity: D3(7, 0, 0),
                               body: Body(mass: 1, gravity: 0)))
        try game.setJoint(DistanceJoint(a: "bob", anchorB: D3(0, 4, 0), length: 1, breakForce: 3), named: "string")
    }

    private func bake(_ game: Game, frames: Int, at url: URL) throws {
        try SimulationCache.bake(game, source: .init(sequence: "take"), frames: frames, to: url,
                                 options: .init(keyInterval: 2))
        game.playBakedSequences(from: url.deletingLastPathComponent())
    }

    func testHooksContactsAndSoundCrossKeyFramesAndRepeatWithoutRetriggering() throws {
        let cached = try stage(), url = try location()
        try addImpacts(cached)
        try cached.upsert(Entity(id: "walker", position: D3(-3, 0, -2)))
        try cached.navigate("walker", to: D3(3, 0, -2), speed: 12)
        let live = try cached.fork()
        try bake(cached, frames: 13, at: url)
        for game in [live, cached] {
            try game.playCutscene("take")
            try game.markLevelStart()
        }
        var hooks = [Int](), previous = [[Contact]](), recent = [[UInt64]]()
        cached.onTick = { game, input in
            XCTAssertEqual(input, Input())
            hooks.append(game.tick)
            previous.append(game.contacts)
            recent.append(game.contactSoundEvents.map(\.seed))
        }
        var a = GameSound(), b = GameSound()
        for pass in 0..<2 {
            if pass > 0 {
                XCTAssertTrue(live.playAgain())
                XCTAssertTrue(cached.playAgain())
            }
            let generation = cached.soundGeneration, revision = cached.soundRevision
            a.update(live)
            b.update(cached)
            var hitTicks = Set<Int>(), footsteps = Set<Int>()
            for tick in 1...12 {
                let contacts = live.contacts, seeds = live.contactSoundEvents.map(\.seed)
                live.step()
                cached.step(Input(move: V3(2, 0, 1), look: V2(0.5, 1)))
                XCTAssertEqual(previous.last, contacts)
                XCTAssertEqual(recent.last, seeds)
                XCTAssertEqual(cached.contacts, live.contacts)
                XCTAssertEqual(cached.brokenJoints, live.brokenJoints)
                if tick == 1 { XCTAssertEqual(cached.brokenJoints, ["string"]) }
                XCTAssertEqual(cached.contactSoundEvents.map(\.seed), live.contactSoundEvents.map(\.seed))
                XCTAssertEqual(cached.recentFootfalls, live.recentFootfalls)
                XCTAssertEqual(cached.soundGeneration, generation)
                XCTAssertEqual(cached.soundRevision, revision)
                hitTicks.formUnion(live.contactSoundEvents.map(\.tick))
                footsteps.formUnion(live.recentFootfalls.map(\.tick))
                // Miss one publication, then publish the same tick twice.
                if tick == 1 { continue }
                a.update(live)
                b.update(cached)
                let count = tick == 2 ? 1600 : 800
                XCTAssertTrue(a.render(frames: 317).elementsEqual(b.render(frames: 317)))
                a.update(live)
                b.update(cached)
                XCTAssertTrue(a.render(frames: count - 317).elementsEqual(b.render(frames: count - 317)), "tick \(tick)")
            }
            XCTAssertTrue(hitTicks.isSuperset(of: [1, 2]))
            XCTAssertFalse(footsteps.isEmpty)
            XCTAssertNil(cached.playback)
            XCTAssertNil(cached.bakedPlayback?.playing)
            XCTAssertNil(cached.bakedPlayback?.fallback)
            XCTAssertEqual(cached.bakedPlayback?.presented, (pass + 1) * 12)
        }
        XCTAssertEqual(hooks, Array(0..<12) + Array(0..<12))
    }

    func testSkippedAudioPublicationCarriesSplashAcrossPartialEnd() throws {
        let cached = try stage(), url = try location()
        // One fluid particle hits a metal barrier on the first tick.
        cached.physics.gravity = 0
        var tank = Entity(id: "tank", position: .zero)
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
            fillMin: V3(0.39, 0.45, 0.45), fillMax: V3(0.49, 0.55, 0.55),
            initialVelocity: V3(2, 0, 0), viscosity: 0)
        try cached.upsert(tank)
        try cached.upsert(Entity(id: "stop", position: D3(0.1, 0, 0), scale: V3(0.2, 0.4, 0.4),
                                 solid: true, surface: .metal))
        let live = try cached.fork()
        try bake(cached, frames: 3, at: url)
        try live.playCutscene("take")
        try cached.playCutscene("take")
        var a = GameSound(), b = GameSound()
        for count in [0, 2, 1, 2] {
            live.step(ticks: count)
            cached.step(ticks: count)
            let x = SoundScene(live), y = SoundScene(cached)
            if live.tick == 2 { XCTAssertTrue(x.fluids.contains { $0.emittedTick == 1 }) }
            XCTAssertEqual(x.fluids.map(\.emittedTick), y.fluids.map(\.emittedTick))
            a.update(x)
            b.update(y)
            XCTAssertTrue(a.render(frames: 800).elementsEqual(b.render(frames: 800)), "tick \(live.tick)")
        }
        XCTAssertEqual(cached.bakedPlayback?.presented, 2)
    }

    func testFullPrecisionSmokeOnEveryTickAndAtBothEarlyAndScheduledHandoffs() throws {
        let base = try stage(), url = try location()
        var box = Entity(id: "smoke", position: D3(0, 1, 0), scale: V3(repeating: 2))
        box.smokeVolume = SmokeVolume(resolution: [8, 8, 8], pressureIterations: 8)
        try base.upsert(box)
        var source = Entity(id: "source", mesh: "sphere", position: D3(0, 0.6, 0), hidden: true)
        source.smokeEmitter = SmokeEmitter(velocity: V3(0.8, 1, 0))
        try base.upsert(source)
        base.step(ticks: 2)
        try bake(base, frames: 6, at: url)
        let reader = try SimulationCacheReader(url: url)
        XCTAssertEqual(reader.smokeCheckpoint?.frame, 5)
        let player = try SimulationCachePlayer(url: url, scene: base)
        let continued = try XCTUnwrap(player.continuation())
        let stepped = try base.cacheStart(.init(sequence: "take"))
        stepped.step(ticks: 5)
        for _ in 0..<4 {
            XCTAssertEqual(continued.gameplayStart(), stepped.gameplayStart())
            continued.step()
            stepped.step()
        }
        for limit in [3, 5] {
            let live = try base.fork(), cached = try base.fork()
            cached.playBakedSequences(from: url.deletingLastPathComponent())
            let session = try XCTUnwrap(cached.bakedPlayback)
            try live.playCutscene("take")
            try cached.playCutscene("take")
            for i in 1...15 {
                if i == limit + 1 && limit < 5 { cached.playBakedSequences(from: nil) }
                live.step()
                cached.step()
                let expected = try XCTUnwrap(live.exactSmokeSnapshot())
                let actual = try XCTUnwrap(cached.exactSmokeSnapshot())
                XCTAssertEqual(ExactSmokeCheckpoint.encode(actual), ExactSmokeCheckpoint.encode(expected), "tick \(i)")
                XCTAssertEqual(try live.save(), try cached.save(), "tick \(i)")
            }
            XCTAssertEqual(session.presented, limit)
        }
        // A one-bit edit to the initial grid disappears in the half-float columns.
        let changed = try base.fork()
        var state = try XCTUnwrap(changed.smokeStates["smoke"])
        state.density[0] = Float(bitPattern: state.density[0].bitPattern ^ 1)
        changed.smokeStates["smoke"] = state
        XCTAssertEqual(try base.simulationColumns(), try changed.simulationColumns())
        changed.playBakedSequences(from: url.deletingLastPathComponent())
        try changed.playCutscene("take")
        changed.step()
        XCTAssertEqual(changed.bakedPlayback?.presented, 0)
        XCTAssertNotNil(changed.bakedPlayback?.fallback)

        // A torn bake still plays sequentially with the original precise
        // buffers. A random seek no longer has a safe continuation point.
        let tail = try XCTUnwrap(reader.smokeCheckpoint)
        let file = try FileHandle(forUpdating: url)
        try file.truncate(atOffset: tail.offset)
        try file.close()
        let torn = try SimulationCachePlayer(url: url, scene: base)
        XCTAssertNil(try torn.continuation())
        XCTAssertEqual(try torn.seek(5).tick, base.tick + 5)
        let partial = try base.fork()
        partial.playBakedSequences(from: url.deletingLastPathComponent())
        try partial.playCutscene("take")
        partial.step(ticks: 9)
        XCTAssertEqual(partial.bakedPlayback?.presented, 5)
        XCTAssertEqual(partial.gameplayStart(), stepped.gameplayStart())
    }

    func testPauseAndScriptEditRunEachHookOnce() throws {
        let cached = try stage(), url = try location()
        let live = try cached.fork()
        try bake(cached, frames: 6, at: url)
        var ticks = [Int]()
        cached.onTick = { game, _ in
            ticks.append(game.tick)
            if game.tick == 2 { game.camera.position.x += 7 }
        }
        for game in [cached, live] {
            try game.playCutscene("take")
            game.step()
            game.pauseCutscene()
            game.step(ticks: 3)
            game.pauseCutscene(false)
            game.step()
        }
        live.camera.position.x += 7
        live.step(ticks: 3)
        cached.step(ticks: 3)
        XCTAssertEqual(try cached.save(), try live.save())
        XCTAssertEqual(ticks, Array(0..<5))
        XCTAssertEqual(cached.bakedPlayback?.presented, 2)
        XCTAssertTrue(cached.bakedPlayback?.fallback?.contains("hook") == true)
    }

    func testReplaySkipAndHostClockCrossTheBoundaryOnce() throws {
        let cached = try stage(), url = try location()
        let track = GameReplay(duration: 6, keys: [
            .init(tick: 0, move: V3(0, 0, 1)), .init(tick: 2, action: .interact)
        ])
        try cached.playReplay(track)
        let live = try cached.fork()
        try bake(cached, frames: 7, at: url)
        var inputs = [Input]()
        cached.onTick = { _, input in inputs.append(input) }
        for game in [live, cached] {
            try game.playCutscene("take")
            // A host frame leaves half a fixed tick in the clock.
            game.advance(Input(), seconds: 1.5 * Game.timeStep)
            game.advance(Input(), seconds: 2.5 * Game.timeStep)
            game.step(ticks: 2)
        }
        XCTAssertEqual(inputs.count, 6)
        XCTAssertEqual(Array(inputs.prefix(2)), [Input(), Input()])
        XCTAssertEqual(cached.bakedPlayback?.presented, 2)
        XCTAssertNil(cached.replay)
        XCTAssertNil(cached.playback)
        XCTAssertEqual(try cached.save(), try live.save())
    }

    func testDamagedDeltaFallsBackOnceFromTheLastGoodFrame() throws {
        let cached = try stage(), url = try location()
        try addImpacts(cached)
        let live = try cached.fork()
        try bake(cached, frames: 6, at: url)
        let reader = try SimulationCacheReader(url: url)
        var bytes = try Data(contentsOf: url)
        bytes[Int(reader.entries[3].offset) + SimulationCacheFile.chunkHeaderSize] ^= 1
        try bytes.write(to: url)
        var ticks = [Int]()
        cached.onTick = { game, _ in ticks.append(game.tick) }
        for game in [live, cached] {
            try game.playCutscene("take")
            game.step(ticks: 5)
        }
        XCTAssertEqual(ticks, Array(0..<5))
        XCTAssertEqual(cached.bakedPlayback?.presented, 2)
        XCTAssertTrue(cached.bakedPlayback?.fallback?.contains("frame 3") == true)
        XCTAssertEqual(try cached.save(), try live.save())
        XCTAssertEqual(cached.contactSoundEvents.map(\.seed), live.contactSoundEvents.map(\.seed))
    }

    func testOfflineSeeksLeaveGameplayEventsToTheSeparateSoundtrack() throws {
        let game = try stage(), url = try location()
        try addImpacts(game)
        let clip = EditClip(sequence: "take")
        let edit = Edit(clips: [clip, clip])
        try game.setEdit(edit, named: "repeat")
        try bake(game, frames: 13, at: url)
        var item = RenderJobItem(output: "test.####.png")
        item.edit = "repeat"
        item.cache = "{sequence}.mcache"
        item.shutterSamples = 2
        item.shutter = 90
        let timeline = try TimedEdit(item.plan(), game: game, base: url.deletingLastPathComponent())
        let soundtrack = try timeline.soundPlayer(), reference = try EditPlayer(game, edit: edit)
        let picture = try SimulationCachePlayer(url: url, scene: game)
        for n in 0..<reference.duration {
            let shown = try picture.seek(n % 12)
            XCTAssertTrue(shown.contactSoundEvents.isEmpty)
            XCTAssertEqual(try soundtrack.sound(), try reference.sound(), "edit tick \(n)")
            try soundtrack.step()
            try reference.step()
        }
        XCTAssertNil(try game.fork().bakedPlayback)
        XCTAssertEqual(game.bakedPlayback?.presented, 0)
        XCTAssertEqual(game.tick, 0)
    }

    func testLegacyFramesScrubButGameplayFallsBackToLive() throws {
        let game = try stage(), url = try location()
        try addImpacts(game)
        let source = SimulationCacheSource(sequence: "take")
        var manifest = try SimulationCache.expected(scene: game, source: source, quality: nil, floatBits: nil)
        manifest.keyInterval = 1
        manifest.gameplayStart = nil
        let json = Array(try JSONEncoder().encode(manifest))
        var bytes = SimulationCacheFile.header(json) + json
        let reference = try game.cacheStart(source)
        // Version 1 without the new manifest field or event records. Write
        // just key frames; readers also accept a bake interrupted before indexing.
        for n in 0...2 {
            let payload = SimulationFrameCodec.encode(try reference.simulationColumns(), previous: nil, floatBits: nil).payload
            bytes += SimulationCacheFile.chunk(frame: n, key: true, codec: .raw, stored: payload, raw: payload.count)
            if n < 2 { reference.step() }
        }
        try Data(bytes).write(to: url)
        let player = try SimulationCachePlayer(url: url, scene: game)
        XCTAssertEqual(try player.seek(2).tick, reference.tick)
        game.playBakedSequences(from: url.deletingLastPathComponent())
        try game.playCutscene("take")
        var hooks = [Int]()
        game.onTick = { game, _ in hooks.append(game.tick) }
        game.step(ticks: 2)
        XCTAssertEqual(hooks, [0, 1])
        XCTAssertEqual(game.bakedPlayback?.presented, 0)
        XCTAssertTrue(game.bakedPlayback?.fallback?.contains("gameplay events") == true)
        XCTAssertEqual(game.contacts, reference.contacts)
        XCTAssertEqual(game.contactSoundEvents.map(\.seed), reference.contactSoundEvents.map(\.seed))
        XCTAssertEqual(try game.save(), try reference.save())
    }
}
