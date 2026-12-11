import XCTest
@testable import Meridian

final class RoomAcousticsTests: XCTestCase {
    private func transient(_ game: Game, bus: SoundBus = .effects) throws {
        let samples = (0..<1200).map { i -> V2 in
            let t = Float(i) / 1200
            let envelope = sinf(t * .pi)
            return V2(0.8, 0.3) * (envelope * sinf(70 * t))
        }
        game.register(sound: try AudioClip(sampleRate: 48000, frames: samples), as: "tap")
        try game.upsert(Entity(id: "source", position: D3(0, 0, -1),
                               audio: SoundEmitter(clip: "tap", loop: false, bus: bus)))
    }

    private func volume(_ game: Game, wet: Float = 0.65) throws {
        var room = Entity(id: "room", position: .zero, scale: V3(12, 8, 6), hidden: true)
        room.reverb = ReverbZone(wet: wet, decay: 0.6, damping: 0.36, blend: 1.5)
        try game.upsert(room)
    }

    func testDelayNetworkIsStableAndIndependentOfHostBlocks() throws {
        let game = Game(terrain: false)
        try transient(game)
        try volume(game)
        var full = GameSound(), stream = GameSound()
        full.update(game)
        stream.update(game)
        let expected = full.render(frames: 48000)
        var result = [Float](repeating: .zero, count: expected.count)
        result.withUnsafeMutableBufferPointer { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = min(542, buffer.count - offset)
                stream.render(into: UnsafeMutableBufferPointer(rebasing: buffer[offset..<(offset + n)]))
                offset += n
            }
        }
        XCTAssertEqual(expected, result)
        func peak(_ range: Range<Int>) -> Float { expected[(range.lowerBound * 2)..<(range.upperBound * 2)].map(abs).max()! }
        XCTAssertGreaterThan(peak(1400..<6000), 0.015)
        XCTAssertLessThan(peak(40000..<48000), peak(1400..<6000) * 0.01)
        XCTAssertTrue(expected.allSatisfy { abs($0) <= 1 && $0.isFinite })
        let open = Game(terrain: false)
        try transient(open)
        var dry = GameSound()
        dry.update(open)
        XCTAssertTrue(dry.render(frames: 6000).dropFirst(2400).allSatisfy { $0 == 0 })
    }

    func testRotatedRoomFeatherPriorityAndSceneReload() throws {
        let game = Game(terrain: false)
        try volume(game, wet: 0.2)
        var booth = Entity(id: "booth", position: .zero, scale: V3(2, 4, 6), yaw: .pi / 2, hidden: true)
        booth.reverb = ReverbZone(wet: 0.8, decay: 0.4, blend: 2, priority: 1)
        try game.upsert(booth)
        XCTAssertEqual(game.room(at: D3(2, 0, 0))!.wet, 0.8, accuracy: 0.0001)
        XCTAssertEqual(game.room(at: D3(0, 0, 2))!.wet, 0.5, accuracy: 0.0001)
        XCTAssertNil(game.room(at: D3(30, 0, 0)))
        try transient(game)
        var sound = GameSound()
        sound.update(game)
        _ = sound.render(frames: 600)
        try game.load(Game(terrain: false).save())
        sound.update(game)
        XCTAssertEqual(sound.render(frames: 4096), [Float](repeating: 0, count: 8192))
        XCTAssertNil(game.room(at: .zero))
    }

    func testBusMixAndCenteredMusic() throws {
        let game = Game(terrain: false)
        try transient(game, bus: .music)
        try volume(game)
        var item = try XCTUnwrap(game.entities["source"])
        item.audio?.spatial = false
        item.position = D3(1e12, 0, 0)
        try game.upsert(item)
        game.environment.soundMix = SoundMix(effects: 0)
        var music = GameSound()
        music.update(game)
        let audio = music.render(frames: 4000)
        XCTAssertGreaterThan(audio.prefix(2400).map(abs).max()!, 0.1)
        XCTAssertTrue(audio.dropFirst(2400).allSatisfy { $0 == 0 })
        game.environment.soundMix?.music = 0
        var muted = GameSound()
        muted.update(game)
        XCTAssertTrue(muted.render(frames: 4000).allSatisfy { $0 == 0 })
        game.environment.soundMix?.master = -1
        XCTAssertThrowsError(try game.save())
    }
}
