import XCTest
@testable import Meridian

final class WaterlineAudioTests: XCTestCase {
    private func stage() throws -> Game {
        let game = Game(terrain: false)
        game.camera = Camera(position: D3(0, 0.7, 3))
        game.environment.ocean = Ocean(height: 0.45, direction: V2(1,0), windSpeed: 7)
        let tone = try AudioClip(sampleRate: 48000, frames: (0..<256).map {
            V2(repeating: 0.35 * sinf(Float($0) * .pi / 8))
        })
        game.register(sound: tone, as: "lap")
        let audio = SoundEmitter(clip: "lap", referenceDistance: 4, maxDistance: 12,
                                 occlusion: false, doppler: false, waterline: true)
        try game.upsert(Entity(id: "pier", position: .zero, scale: V3(0.5, 3, 0.5),
                               surface: .stone, audio: audio))
        return game
    }

    func testOnlyIntersectingVisibleGeometryCanSound() throws {
        let game = try stage()
        XCTAssertEqual(SoundScene(game).sources.count, 1)
        var pier = try XCTUnwrap(game.entities["pier"])
        for height in [-3.0, 3.0] {
            pier.position.y = height
            try game.upsert(pier)
            XCTAssertTrue(SoundScene(game).sources.isEmpty)
        }
        pier.position.y = 0
        pier.hidden = true
        try game.upsert(pier)
        XCTAssertTrue(SoundScene(game).sources.isEmpty)
        pier.hidden = false
        try game.upsert(pier)
        game.environment.ocean?.windSpeed = nil
        XCTAssertTrue(SoundScene(game).sources.isEmpty)
        pier.audio?.waterline = nil
        try game.upsert(pier)
        XCTAssertEqual(SoundScene(game).sources.count, 1)
    }

    func testContactMaterialChangesEnergyAndBandwidthAtTheSamePose() throws {
        let game = try stage()
        let hard = try XCTUnwrap(SoundScene(game).sources.first)
        var pier = try XCTUnwrap(game.entities["pier"])
        pier.surface = .rubber
        try game.upsert(pier)
        let rubber = try XCTUnwrap(SoundScene(game).sources.first)
        XCTAssertLessThan(rubber.gain.sum(), hard.gain.sum())
        XCTAssertLessThan(rubber.filter, hard.filter)
        XCTAssertEqual(rubber.offset, hard.offset)
    }

    func testMovingCarrierAndRangeWithoutAnyRenderedFrame() throws {
        let game = try stage()
        game.environment.ocean?.height = 0
        var carrier = Entity(id: "boat", position: .zero)
        try game.upsert(carrier)
        var pier = try XCTUnwrap(game.entities["pier"])
        pier.parent = carrier.id
        try game.upsert(pier)
        XCTAssertTrue(SoundScene(game).sources.isEmpty)
        carrier.velocity = D3(1,0,0)
        try game.upsert(carrier)
        let right = try XCTUnwrap(SoundScene(game).sources.first)
        XCTAssertGreaterThan(right.gain.y, right.gain.x)
        carrier.velocity.x = -1
        try game.upsert(carrier)
        let left = try XCTUnwrap(SoundScene(game).sources.first)
        XCTAssertGreaterThan(left.gain.x, left.gain.y)
        game.camera.position.z = 9
        let distant = try XCTUnwrap(SoundScene(game).sources.first)
        XCTAssertLessThan(distant.gain.sum(), left.gain.sum() * 0.5)
        game.camera.position.z = 13
        XCTAssertTrue(SoundScene(game).sources.isEmpty)
    }

    func testSnapshotPreviewAndBlockSizesStayDeterministic() throws {
        let game = try stage()
        let clip = try XCTUnwrap(game.entities["pier"]?.audio)
        XCTAssertEqual(try JSONDecoder().decode(SoundEmitter.self, from: JSONEncoder().encode(clip)), clip)
        let legacy = try JSONDecoder().decode(SoundEmitter.self, from: Data(#"{"clip":"lap"}"#.utf8))
        XCTAssertNil(legacy.waterline)
        XCTAssertFalse(SoundEmitter(clip: "lap", spatial: false, waterline: true).isValid)
        let pcm = try GameSound.preview(game, frames: 3200, simulating: Input())
        XCTAssertEqual(game.tick, 0)
        var one = GameSound(), split = GameSound()
        var samples = [Float]()
        for _ in 0..<4 {
            one.update(game)
            _ = game.scene()
            split.update(game)
            let audio = one.render(frames: 800)
            XCTAssertEqual(audio, split.render(frames: 63) + split.render(frames: 737))
            samples += audio
            game.step()
        }
        XCTAssertEqual(pcm, GameSound.wave(samples))
    }
}
