import XCTest
@testable import Meridian

final class SpatialAudioTests: XCTestCase {
    func testTerrainMufflesSourcesWithoutMovingTheStreamingWindow() throws {
        let game = Game()
        try game.sculpt(TerrainEdit(center: .zero, radius: 30, mode: .flatten, value: 4))
        game.camera.position = D3(0, 5, 4)
        game.register(sound: try tone(), as: "tone")
        try game.upsert(Entity(id: "horn", position: D3(0, 5, -4), audio: SoundEmitter(clip: "tone")))
        let open = try XCTUnwrap(SoundScene(game).sources.first)
        try game.sculpt(TerrainEdit(center: .zero, radius: 2, mode: .raise, value: 5))
        let sheltered = try XCTUnwrap(SoundScene(game).sources.first)
        XCTAssertLessThan(sheltered.gain.x, open.gain.x * 0.4)
        XCTAssertLessThan(sheltered.filter, open.filter)
        XCTAssertEqual(game.terrain?.sectorLoads, 0)
    }

    func testMissionRevealControlsLightAndSoundAndPreservesInvisibleAmbience() throws {
        let game = Game(terrain: false)
        game.register(sound: try tone(), as: "hum")
        try game.upsert(Entity(id: "power", position: .zero, hidden: true))
        try game.upsert(Entity(id: "control", position: .zero))
        var lamp = Entity(id: "lamp", position: D3(0, 1, -1), parent: "power",
                          audio: SoundEmitter(clip: "hum", onlyWhenVisible: true))
        lamp.light = PointLight(position: .zero)
        try game.upsert(lamp)
        try game.upsert(Entity(id: "room", position: .zero, hidden: true, audio: SoundEmitter(clip: "hum")))
        try game.setMission(title: "Repair", steps: [MissionStep(target: "control", title: "Restore", reveal: "power")])
        game.setView(.firstPerson, at: .zero)
        game.step()
        XCTAssertEqual(SoundScene(game).sources.count, 1)
        XCTAssertTrue(game.scene().lights.isEmpty)
        XCTAssertTrue(game.interact())
        XCTAssertEqual(SoundScene(game).sources.count, 2)
        XCTAssertEqual(game.scene().lights.count, 1)
        XCTAssertTrue(game.restartMission())
        XCTAssertEqual(SoundScene(game).sources.count, 1)
        XCTAssertTrue(game.scene().lights.isEmpty)
    }

    private func tone(rate: Int = 24000, frequency: Float = 1000, count: Int = 2400) throws -> AudioClip {
        try AudioClip(sampleRate: rate, frames: (0..<count).map { i in
            V2(repeating: 0.5 * sinf(Float(i) * 2 * .pi * frequency / Float(rate)))
        })
    }

    private func energy(_ block: [Float]) -> V2 {
        var sum = V2.zero
        for i in stride(from: 0, to: block.count, by: 2) {
            let pair = V2(block[i], block[i + 1])
            sum += pair * pair
        }
        return sum
    }

    private func render(_ game: Game, frames: Int = 4800) -> [Float] {
        var mixer = GameSound()
        mixer.update(game)
        return mixer.render(frames: frames)
    }

    func testWaveRoundTripAndMalformedRiffChunks() throws {
        let bytes = GameSound.wave([0, 0.25, -1, 0.5, 0.75, -0.25])
        let clip = try AudioClip(wave: bytes)
        XCTAssertEqual(clip.sampleRate, 48000)
        XCTAssertEqual(clip.frames, [V2(0, 0.25), V2(-1, 0.5), V2(0.75, -0.25)])
        for size in 0..<bytes.count { XCTAssertThrowsError(try AudioClip(wave: bytes.prefix(size))) }
        var odd = bytes
        odd.insert(contentsOf: [74, 85, 78, 75, 1, 0, 0, 0, 42, 0], at: 12)
        odd[4] += 10
        XCTAssertEqual(try AudioClip(wave: odd).frames, clip.frames)
        var malformed = bytes
        malformed[40] = 255
        XCTAssertThrowsError(try AudioClip(wave: malformed))
        XCTAssertThrowsError(try AudioClip(sampleRate: 48000, frames: [.init(.infinity, 0)]))
    }

    func testDistanceStereoOcclusionAndVirtualizationAcrossLargeWorld() throws {
        let game = Game(terrain: false)
        let origin = D3(1e12, 8, -1e12)
        game.camera.position = origin
        game.register(sound: try tone(frequency: 4500), as: "tone")
        var speaker = Entity(id: "source", position: origin + D3(1, 0, 0), audio: SoundEmitter(clip: "tone", maxDistance: 20))
        try game.upsert(speaker)
        let near = energy(render(game))
        XCTAssertGreaterThan(near.y, near.x * 50)
        game.camera.yaw = .pi
        let turned = energy(render(game))
        XCTAssertGreaterThan(turned.x, turned.y * 50)
        game.camera.yaw = 0
        speaker.position = origin + D3(5, 0, 0)
        try game.upsert(speaker)
        let far = energy(render(game))
        XCTAssertGreaterThan(near.y, far.y * 15)
        var barrier = Entity(id: "wall", position: origin + D3(2, 0, 0), scale: V3(0.1, 3, 4),
                             yaw: 0.3, body: Body(kind: .trigger))
        try game.upsert(barrier)
        XCTAssertEqual(far, energy(render(game)))
        barrier.body = nil
        barrier.solid = true
        try game.upsert(barrier)
        XCTAssertLessThan(energy(render(game)).sum(), far.sum() * 0.02)
        speaker.audio?.occlusion = false
        try game.upsert(speaker)
        XCTAssertEqual(energy(render(game)), far)
        speaker.position = origin + D3(20, 0, 0)
        try game.upsert(speaker)
        XCTAssertEqual(energy(render(game)), .zero)
        game.step(ticks: 17)
        speaker.position = origin + D3(1, 0, 0)
        try game.upsert(speaker)
        XCTAssertEqual(try XCTUnwrap(SoundScene(game).sources.first).offset, 2000, accuracy: 0.001)
    }

    func testResamplingDopplerAndBlockIndependentPlayback() throws {
        let game = Game(terrain: false)
        game.register(sound: try tone(), as: "tone")
        try game.upsert(Entity(id: "bell", position: D3(0, 0, -20), velocity: D3(0, 0, 65),
                               audio: SoundEmitter(clip: "tone", referenceDistance: 4)))
        var mixer = GameSound()
        mixer.update(game)
        let full = render(game, frames: 7000)
        XCTAssertEqual(mixer.render(frames: 11) + mixer.render(frames: 6989), full)
        func crossings(_ block: [Float]) -> Int {
            stride(from: 2, to: block.count, by: 2).filter { block[$0] > 0 && block[$0 - 2] <= 0 }.count
        }
        XCTAssertEqual(crossings(full), 146, accuracy: 1)
        game.step()
        mixer.update(game)
        XCTAssertGreaterThan(crossings(mixer.render(frames: 4800)), 114)
        XCTAssertTrue(game.remove("bell"))
        mixer.update(game)
        _ = mixer.render(frames: 2000)
        XCTAssertEqual(energy(mixer.render(frames: 128)), .zero)
    }

    func testDialogueTimingPauseAndSkipAndWavBundle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let wave = GameSound.wave(Array(repeating: [Float(0.25), -0.5], count: 8000).flatMap { $0 })
        try wave.write(to: root.appendingPathComponent("dialogue.wav"))
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "audio", path: "dialogue.wav"), as: "line", assetRoot: root)
        try game.setCutscene(Cutscene(duration: 30, cameras: [CameraKey(tick: 0, position: .zero)],
                                      cues: [CutsceneCue(tick: 3, duration: 5, caption: "Go.", sound: "line")]), named: "dialogue")
        try game.playCutscene("dialogue")
        XCTAssertEqual(energy(render(game)), .zero)
        game.step(ticks: 4)
        var mixer = GameSound()
        mixer.update(game)
        let played = mixer.render(frames: 512)
        let ramp = 1 - powf(1 - 0.008, 256)
        func limited(_ x: Float) -> Float { x / (1 + x * x).squareRoot() }
        XCTAssertEqual(played[510], limited(0.25 * ramp), accuracy: 0.00001)
        XCTAssertEqual(played[511], limited(-0.5 * ramp), accuracy: 0.00001)
        game.pauseCutscene()
        mixer.update(game)
        XCTAssertEqual(energy(mixer.render(frames: 128)), .zero)
        game.pauseCutscene(false)
        let scene = root.appendingPathComponent("take.scene.json")
        try game.save().write(to: scene)
        let bundle = root.appendingPathComponent("bundle")
        try Game.bundle(scene: scene, to: bundle)
        let copy = Game()
        try copy.openScene(at: bundle.appendingPathComponent("main.scene.json"))
        XCTAssertEqual(render(copy, frames: 512), played)
        XCTAssertTrue(copy.skipCutscene())
        XCTAssertEqual(energy(render(copy)), .zero)
        game.step(ticks: 4)
        XCTAssertEqual(energy(render(game)), .zero)
    }

    func testTransientExpiryVoiceBudgetAndNoRepeatedTrigger() throws {
        let game = Game(terrain: false)
        game.register(sound: try tone(), as: "ping")
        for i in (1...100).reversed() {
            try game.playSound("ping", at: D3(0, 0, -Double(i)), maxDistance: 500)
        }
        let snapshot = SoundScene(game)
        XCTAssertEqual(snapshot.sources.count, SpatialSource.limit)
        XCTAssertEqual(snapshot.sources.first?.distance, 1)
        XCTAssertEqual(snapshot.sources.last?.distance, 24)
        var mixer = GameSound()
        mixer.update(game)
        let audio = mixer.render(frames: 4900)
        XCTAssertTrue(audio.allSatisfy { $0.isFinite && abs($0) <= 1 })
        mixer.update(game)
        XCTAssertEqual(energy(mixer.render(frames: 128)), .zero)
        game.step(ticks: 6)
        XCTAssertTrue(game.soundEvents.isEmpty)
        XCTAssertThrowsError(try game.playSound("missing", at: .zero))
        XCTAssertThrowsError(try game.upsert(Entity(id: "x", position: .zero, audio: SoundEmitter(clip: "ping", maxDistance: 1))))
    }

    func testContactMaterialDistinctFootVoicesAndLanding() throws {
        let game = Game(terrain: false)
        var deck = Entity(id: "deck", position: D3(0, -0.5, 0), scale: V3(50, 1, 50), solid: true)
        try game.upsert(Entity(id: "under", position: D3(0, -1, 0), scale: V3(100, 1, 100), solid: true, surface: .sand))
        let movement = Input(move: V3(0, 0, 4))
        var outputs = Set<[Float]>()
        for surface in FootstepSurface.allCases {
            deck.surface = surface
            try game.upsert(deck)
            game.setView(.firstPerson, at: .zero)
            var mixer = GameSound()
            mixer.update(game)
            game.step(movement)
            mixer.update(game)
            XCTAssertEqual(game.lastFootfall?.surface, surface)
            let block = mixer.render(frames: 1024)
            XCTAssertGreaterThan(energy(block).sum(), 0.01)
            outputs.insert(block)
        }
        XCTAssertEqual(outputs.count, FootstepSurface.allCases.count)
        deck.surface = .wood
        try game.upsert(deck)
        game.setView(.firstPerson, at: .zero)
        game.step(Input(move: V3(0, 1, 2)))
        game.step(movement, ticks: 18)
        XCTAssertNil(game.lastFootfall)
        for _ in 0..<60 where !game.player!.grounded { game.step(movement) }
        XCTAssertEqual(game.lastFootfall?.landing, true)
        XCTAssertEqual(game.lastFootfall?.surface, .wood)
        XCTAssertGreaterThan(game.lastFootfall!.force, 1)
    }

    func testStepBankSurvivesSaveAndAlternatesWithoutRetrigger() throws {
        let game = Game(terrain: false)
        game.register(sound: try tone(), as: "a")
        game.register(sound: try tone(frequency: 720), as: "b")
        try game.setFootstepSounds(["wood": ["a", "b"]])
        XCTAssertThrowsError(try game.setFootstepSounds(["wood": ["missing"]]))
        try game.upsert(Entity(id: "deck", position: D3(0, -0.5, 0), scale: V3(100, 1, 100), solid: true, surface: .wood))
        game.setView(.firstPerson, at: .zero)
        let start = try game.save()
        try game.load(start)
        var footsteps: [Footfall] = []
        for _ in 0..<90 {
            game.step(Input(move: V3(0, 0, 4)))
            if let event = game.lastFootfall, event.tick == game.tick { footsteps.append(event) }
        }
        XCTAssertGreaterThan(footsteps.count, 4)
        for (a, b) in zip(footsteps, footsteps.dropFirst()) {
            XCTAssertNotEqual(a.left, b.left)
            XCTAssertNotEqual(a.sound, b.sound)
        }
    }
}
