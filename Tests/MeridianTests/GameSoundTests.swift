import XCTest
@testable import Meridian

final class GameSoundTests: XCTestCase {
    func testPausingGameplayFreezesTheSampleClock() {
        let game = Game()
        var sound = GameSound()
        sound.update(game)
        _ = sound.render(frames: 1000)
        var uninterrupted = sound
        sound.update(SoundScene(game, paused: true))
        XCTAssertTrue(sound.render(frames: 1600).allSatisfy { $0 == 0 })
        sound.update(game)
        XCTAssertEqual(sound.render(frames: 800), uninterrupted.render(frames: 800))
    }

    func testAmbientStreamIsIndependentOfBufferBoundaries() {
        let game = Game(seed: .max)
        var stream = GameSound(), capture = GameSound()
        stream.update(game)
        capture.update(game)
        let blocks = stream.render(frames: 127) + stream.render(frames: 0) + stream.render(frames: 997)
        let samples = capture.render(frames: 1124)
        XCTAssertEqual(samples, blocks)
        XCTAssertTrue(samples.allSatisfy { abs($0) < 1 })
        XCTAssertTrue(samples.contains { abs($0) > 0.001 })
        XCTAssertEqual(game.tick, 0)
    }

    func testObjectiveTracksListenerTurnAtLargeCoordinates() throws {
        let game = Game(terrain: false)
        game.camera.position = D3(1e12, 0, -1e12)
        try game.upsert(Entity(id: "mark", position: game.camera.position + D3(4, 0, 0)))
        try game.setMission(title: "Find", steps: [MissionStep(target: "mark", title: "Turn")])
        var sound = GameSound()
        sound.update(game)
        func energy(_ samples: [Float]) -> V2 {
            var result = V2.zero
            for i in stride(from: 0, to: samples.count, by: 2) {
                let frame = V2(samples[i], samples[i + 1])
                result += frame * frame
            }
            return result
        }
        let right = energy(sound.render(frames: 3200))
        XCTAssertGreaterThan(right.y, 3 * right.x)
        game.camera.yaw = .pi
        sound.update(game)
        let turning = energy(sound.render(frames: 128))
        XCTAssertGreaterThan(turning.y, turning.x)
        let left = energy(sound.render(frames: 4800))
        XCTAssertGreaterThan(left.x, 2 * left.y)
    }

    func testInteractionBetweenAudioBlocksPlaysOnce() throws {
        let game = Game(terrain: false)
        game.setView(.firstPerson, at: .zero)
        try game.upsert(Entity(id: "mark", position: D3(0, 1, -1)))
        try game.setMission(title: "Find", steps: [MissionStep(target: "mark", title: "Collect")])
        var sound = GameSound()
        sound.update(game)
        XCTAssertTrue(game.interact())
        sound.update(game)
        XCTAssertTrue(sound.render(frames: 1024).contains { abs($0) > 0.02 })
        var uninterrupted = sound
        sound.update(game)
        XCTAssertEqual(sound.render(frames: 1024), uninterrupted.render(frames: 1024))
    }

    func testFootfallRequiresSupportNotJustHorizontalMotion() throws {
        let game = Game(terrain: false)
        var sound = GameSound()
        sound.update(game)
        XCTAssertEqual(sound.render(frames: 64), Array(repeating: 0, count: 128))
        game.setView(.firstPerson, at: .zero)
        sound.update(game)
        let movement = Input(move: V3(0, 0, 4))
        game.step(movement)
        sound.update(game)
        XCTAssertEqual(sound.render(frames: 128), Array(repeating: 0, count: 256))
        try game.upsert(Entity(id: "deck", position: D3(0, -0.5, 0), scale: V3(8, 1, 8), solid: true))
        game.setView(.firstPerson, at: .zero)
        sound.update(game)
        game.step(movement)
        sound.update(game)
        XCTAssertTrue(sound.render(frames: 512).contains { abs($0) > 0.01 })
    }

    func testWaveQuantizationSaturatesAndPreservesStereoOrder() {
        let bytes = GameSound.wave([-1, 1, 0.5, -0.5, .nan, 2])
        XCTAssertEqual(bytes.count, 56)
        XCTAssertEqual(Array(bytes[24..<32]), [0x80, 0xbb, 0, 0, 0, 0xee, 2, 0])
        XCTAssertEqual(Array(bytes[40...]), [12, 0, 0, 0, 0, 128, 255, 127, 0, 64, 0, 192, 0, 0, 255, 127])
    }
}
