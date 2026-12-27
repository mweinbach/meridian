import Foundation
import XCTest
@testable import Meridian

final class EditAudioMixTests: XCTestCase {
    private let frameCount = EditAudioMixer.framesPerTick

    /// A constant signal makes gains, cross-talk and sample positions directly
    /// measurable. Silence from the linked picture is deliberate.
    private func stage() throws -> Game {
        let game = Game(seed: 7, terrain: false)
        let key = CameraKey(tick: 0, position: D3(0, 1, 4))
        try game.setCutscene(Cutscene(duration: 180, cameras: [key]), named: "scene")
        let line = try AudioClip(sampleRate: 48_000, frames: [V2](repeating: V2(0.5, 0.25), count: frameCount))
        let bed = try AudioClip(sampleRate: 24_000, frames: [V2](repeating: V2(0.125, -0.125), count: frameCount / 2))
        game.register(sound: line, as: "line")
        game.register(sound: bed, as: "bed")
        return game
    }

    private func cut(_ tracks: [EditAudioClip], length: Int = 12, mix: EditAudioMix? = .init()) -> Edit {
        var clip = EditClip(sequence: "scene", start: 0, end: length)
        clip.gain = 0
        return Edit(clips: [clip], fps: 24, audioTracks: tracks, audioMix: mix)
    }

    private func ramp(_ t: Double, _ u: Double, _ a: Double, _ b: Double) -> Curve {
        Curve(keys: [.init(tick: t, value: a, interpolation: .linear), .init(tick: u, value: b)])
    }

    func testLegacyMixAndEncodingStayUnchangedWithoutRouting() throws {
        let game = try stage()
        let legacy = Data(#"{"clips":[{"sequence":"scene","gain":0}],"audioTracks":[{"audio":"line","start":0,"gain":3}]}"#.utf8)
        let edit = try JSONDecoder().decode(Edit.self, from: legacy)
        let encoded = String(decoding: try JSONEncoder().encode(edit), as: UTF8.self)
        for field in ["audioMix", "pan", "panCurve", "bus", "send"] {
            XCTAssertFalse(encoded.contains("\"\(field)\""))
        }
        let player = try EditPlayer(game, edit: edit)
        var reference = [Float](repeating: 0, count: frameCount * 2)
        EditAudioMixer.mix(edit.audioTracks, at: 0, editDuration: player.duration, into: &reference, sound: game.sound)
        XCTAssertEqual(try player.sound(), reference)
        XCTAssertEqual(reference[1], 0.75)
        XCTAssertGreaterThan(reference[0], 0.85)
        XCTAssertLessThan(reference[0], 1)
        XCTAssertNil(player.masterMeter)
    }

    func testRoutingOverlapSendSoloMuteAndIsolatedMeters() throws {
        let game = try stage()
        var mix = EditAudioMix(buses: [.init("Voice"), .init("Score", gain: 0.5), .init("Room", pan: -0.5)],
                               defaultBus: "Room")
        let tracks = [
            EditAudioClip(audio: "bed", start: 0, loop: true, bus: "Score"),
            EditAudioClip(audio: "line", start: 1, pan: -0.5, bus: "Voice", send: .init(bus: "Room", gain: 0.5))
        ]
        let player = try EditPlayer(game, edit: cut(tracks, mix: mix))
        XCTAssertNil(player.stem("Voice"))
        XCTAssertEqual(Array(try player.sound().prefix(2)), [0.0625, -0.0625])
        try player.step()
        let block = try player.sound()
        XCTAssertEqual(Array(try XCTUnwrap(player.stem("Voice")).prefix(2)), [0.5, 0.125])
        XCTAssertEqual(Array(try XCTUnwrap(player.stem("Room")).prefix(2)), [0.25, 0.03125])
        XCTAssertEqual(Array(block.prefix(2)), [0.8125, 0.09375])
        XCTAssertEqual(player.busMeter("Voice")?.peak, V2(0.5, 0.125))
        XCTAssertEqual(player.masterMeter?.level, 0.8125)
        XCTAssertNil(player.stem("Unknown"))
        try player.step()
        XCTAssertNil(player.stem("Voice"), "stem access cannot leak the preceding tick")
        XCTAssertEqual(Array(try player.sound().prefix(2)), [0.0625, -0.0625])

        mix.buses[0].solo = true
        let solo = try EditPlayer(game, edit: cut(tracks, mix: mix))
        try solo.seek(to: 1)
        XCTAssertEqual(Array(try solo.sound().prefix(2)), [0.5, 0.125])
        XCTAssertEqual(solo.busMeter("Score")?.level, 0)
        XCTAssertTrue(try XCTUnwrap(solo.stem("Room")).allSatisfy { $0 == 0 })
        mix.buses[0].mute = true
        let muted = try EditPlayer(game, edit: cut(tracks, mix: mix))
        try muted.seek(to: 1)
        XCTAssertTrue(try muted.sound().allSatisfy { $0 == 0 }, "mute wins over solo")
    }

    func testLinkedSequenceFeedsSceneBusAndMuteDoesNotAffectExtraTracks() throws {
        let game = try stage()
        game.environment.soundMix = SoundMix(master: 1, ambience: 0, effects: 1, interface: 0)
        var speaker = Entity(id: "radio", position: D3(0, 1, 2))
        var emitter = SoundEmitter(clip: "line", spatial: false)
        emitter.loop = true
        speaker.audio = emitter
        try game.upsert(speaker)
        var mix = EditAudioMix(buses: [.init("Linked"), .init("Music")], defaultBus: "Linked")
        var edit = cut([.init(audio: "bed", start: 0, loop: true, bus: "Music")], mix: mix)
        edit.clips[0].gain = 0.5
        let player = try EditPlayer(game, edit: edit)
        _ = try player.sound()
        XCTAssertGreaterThan(try XCTUnwrap(player.busMeter("Linked")).level, 0.001)
        mix.buses[0].mute = true
        edit.audioMix = mix
        let muted = try EditPlayer(game, edit: edit)
        let result = try muted.sound()
        XCTAssertEqual(muted.busMeter("Linked")?.level, 0)
        XCTAssertEqual(result, player.stem("Music"))
    }

    func testAutomationUsesSampleCentresWithLocalClipAndRecordBusTime() throws {
        let game = try stage()
        var mix = EditAudioMix()
        mix.master.gainCurve = ramp(1, 3, 1, 0)
        mix.master.panCurve = ramp(1, 3, 0, 0.5)
        let clip = EditAudioClip(audio: "line", start: 1, duration: 2, gainCurve: ramp(0, 2, 0, 1),
                                 loop: true, panCurve: ramp(0, 2, -1, 1))
        let player = try EditPlayer(game, edit: cut([clip], mix: mix))
        XCTAssertTrue(try player.sound().allSatisfy { $0 == 0 })
        var joined = [Float]()
        for _ in 1...2 {
            try player.step()
            joined += try player.sound()
        }
        for i in [0, 1, 398, 799, 800, 801, 1598, 1599] {
            let f = (Float(i) + 0.5) / 1600
            let gain = f * (1 - f)
            let left = 0.5 * gain * min(1, 2 - 2 * f) * (1 - 0.5 * f)
            let right = 0.25 * gain * min(1, 2 * f)
            XCTAssertEqual(joined[2 * i], left, accuracy: 1e-6)
            XCTAssertEqual(joined[2 * i + 1], right, accuracy: 1e-6)
        }
        XCTAssertLessThan(abs(joined[1598] - joined[1600]), 0.001)
        try player.step()
        XCTAssertTrue(try player.sound().allSatisfy { $0 == 0 })
    }

    func testWetReturnCrossesHardCutExactlyOnceAndLoopStartsCold() throws {
        let game = try stage()
        let track = EditAudioClip(audio: "line", start: 119, duration: 1, bus: "Dry",
                                  send: .init(bus: "Return", gain: 0.25))
        let mix = EditAudioMix(buses: [.init("Dry"), .init("Return", delayTicks: 3)], defaultBus: "Dry")
        var edit = cut([track], length: 120, mix: mix)
        edit.clips.append(edit.clips[0])
        let player = try EditPlayer(game, edit: edit)
        try player.seek(to: 119)
        let dry = try player.sound()
        XCTAssertEqual(dry[0], 0.5)
        for tick in 120...124 {
            try player.step()
            let block = try player.sound()
            if tick == 122 { XCTAssertEqual(block, dry.map { $0 * 0.25 }) }
            else { XCTAssertTrue(block.allSatisfy { $0 == 0 }) }
        }
        for target in [122, 0, 122] {
            try player.seek(to: target)
            let block = try player.sound()
            if target == 0 { XCTAssertTrue(block.allSatisfy { $0 == 0 }) }
            else { XCTAssertEqual(block, dry.map { $0 * 0.25 }) }
        }
    }

    func testFilterTailCompressorReleaseAndSeekAcrossCut() throws {
        let game = try stage()
        let tracks = [
            EditAudioClip(audio: "line", start: 118, duration: 2, loop: true),
            EditAudioClip(audio: "line", start: 121, duration: 8, gain: 0.08, loop: true)
        ]
        let fx = EditAudioBus("Voice", lowDB: 6, compressor: .init(thresholdDB: -12, ratio: 4))
        let mix = EditAudioMix(buses: [fx], defaultBus: "Voice")
        var edit = cut(tracks, length: 120, mix: mix)
        edit.clips.append(edit.clips[0])
        let linear = try EditPlayer(game, edit: edit)
        var blocks = [Int: [Float]]()
        while linear.tick <= 128 {
            let samples = try linear.sound()
            if linear.tick >= 118 { blocks[linear.tick] = samples }
            try linear.step()
        }
        let loud = try XCTUnwrap(blocks[119])
        XCTAssertLessThan(loud[1598], 0.6, "sustained signal is compressed")
        XCTAssertGreaterThan(loud[1598], loud[1599])
        let tail = try XCTUnwrap(blocks[120])
        XCTAssertGreaterThan(tail[0], 0.01, "shelf rings into silence at the next shot")
        XCTAssertLessThan(abs(tail[1598]), 1e-6)
        let early = try XCTUnwrap(blocks[121]), late = try XCTUnwrap(blocks[128])
        XCTAssertLessThan(early[1598], late[1598], "the quiet follow-up recovers through the release")

        let scrub = try EditPlayer(game, edit: edit)
        for t in [128, 120, 119, 123, 0, 121, 128] {
            try scrub.seek(to: t)
            let first = try scrub.sound()
            XCTAssertEqual(first, try scrub.sound(), "second read at \(t)")
            if t == 0 { XCTAssertTrue(first.allSatisfy { $0 == 0 }) }
            else { XCTAssertEqual(first, blocks[t], "seek to \(t)") }
            try scrub.step()
        }
        let skipped = try EditPlayer(game, edit: edit)
        for _ in 0..<121 { skipped.skip() }
        XCTAssertEqual(try skipped.sound(), blocks[121])
    }

    func testMasterLimiterIsStereoLinkedAndDoesNotClipFloatStems() throws {
        let game = try stage()
        var mix = EditAudioMix()
        mix.master.ceiling = 0.75
        let clip = EditAudioClip(audio: "line", start: 0, gain: 4, bus: mix.defaultBus)
        let player = try EditPlayer(game, edit: cut([clip, clip], mix: mix))
        let samples = try player.sound()
        XCTAssertTrue(samples.allSatisfy { $0.isFinite && abs($0) <= 0.75 })
        XCTAssertEqual(samples[0], 0.75)
        XCTAssertEqual(samples[1], 0.375)
        XCTAssertEqual(player.masterMeter?.beforeLimit, 4)
        XCTAssertEqual(player.busMeter(mix.defaultBus)?.level, 4)
        XCTAssertEqual(try XCTUnwrap(player.stem(mix.defaultBus)).first, 4)
    }

    func testOneFrameWAVMatchesPictureOutAtEveryRate() throws {
        let game = try stage()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for rate in PictureRate.choices {
            let ticks = EditFrameGrid(rate).tick(1)
            var edit = cut([EditAudioClip(audio: "line", start: 0, loop: true)], length: ticks, mix: nil)
            edit.pictureRate = rate
            let url = directory.appendingPathComponent("\(rate.numerator).wav")
            let count = rate.sample(1)
            XCTAssertEqual(try EditAudioExport.write(edit, game: game, to: url), count, "\(rate)")
            let wave = try AudioClip(wave: Data(contentsOf: url))
            XCTAssertEqual(wave.frames.count, count, "\(rate)")
            XCTAssertEqual(wave.frames.last, V2(0.5, 0.25), "\(rate)")
            XCTAssertThrowsError(try EditAudioExport.write(edit, game: game, to: url, frames: 0..<(count + 1)))
        }
    }

    func testWAVTailRetainsDelayedStemAndMasterGain() throws {
        let game = try stage()
        let mix = EditAudioMix(buses: [.init("Voice", delayTicks: 2)], defaultBus: "Voice",
                               master: .init("Master", gain: 0.5))
        var edit = cut([EditAudioClip(audio: "line", start: 0)], length: 2, mix: mix)
        edit.pictureRate = PictureRate(25)
        // The entire audible signal is in the 320 samples after the last simulation tick.
        for stem: String? in [nil, "Voice"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: url) }
            let range = stem == nil ? 0..<1920 : 1600..<1920
            XCTAssertEqual(try EditAudioExport.write(edit, game: game, to: url, stem: stem, frames: range), range.count)
            let wave = try AudioClip(wave: Data(contentsOf: url))
            XCTAssertEqual(wave.frames.count, range.count)
            XCTAssertTrue(wave.frames.dropLast(320).allSatisfy { $0 == .zero })
            let expected = stem == nil ? V2(0.25, 0.125) : V2(0.5, 0.25)
            XCTAssertTrue(wave.frames.suffix(320).allSatisfy { $0 == expected })
        }
    }

    func testSampleAccurateMasterAndStemWAVWithPrerollAndCancellation() throws {
        let game = try stage()
        let tracks = [
            EditAudioClip(audio: "line", start: 0, duration: 2, loop: true, bus: "A"),
            EditAudioClip(audio: "bed", start: 2, loop: true, bus: "B")
        ]
        let mix = EditAudioMix(buses: [.init("A", lowDB: 3), .init("B")], defaultBus: "B",
                               master: .init("Master", gain: 0.5))
        let edit = cut(tracks, length: 7, mix: mix)
        let player = try EditPlayer(game, edit: edit)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var master = [Float](), stem = [Float]()
        while !player.finished {
            master += try player.sound()
            stem += try XCTUnwrap(player.stem("A"))
            try player.step()
        }
        let full = directory.appendingPathComponent("mix.wav")
        let bus = directory.appendingPathComponent("A.wav")
        XCTAssertEqual(try EditAudioExport.write(edit, game: game, to: full), 7 * frameCount)
        let trim = 1597..<3213
        XCTAssertEqual(try EditAudioExport.write(edit, game: game, to: bus, stem: "A", frames: trim), trim.count)
        for (url, samples) in [(full, master[...]), (bus, stem[trim.lowerBound * 2..<trim.upperBound * 2])] {
            let data = try Data(contentsOf: url)
            let wave = try AudioClip(wave: data)
            XCTAssertEqual(wave.sampleRate, 48_000)
            XCTAssertEqual(wave.frames.count * 2, samples.count)
            let read = wave.frames.flatMap { [$0.x, $0.y] }
            XCTAssertEqual(read, Array(samples))
        }
        let saved = try Data(contentsOf: full)
        XCTAssertThrowsError(try EditAudioExport.write(edit, game: game, to: full, stem: "missing"))
        XCTAssertThrowsError(try EditAudioExport.write(edit, game: game, to: full, frames: 0..<5601))
        XCTAssertThrowsError(try EditAudioExport.write(edit, game: game, to: full, cancelled: { true }))
        XCTAssertEqual(try Data(contentsOf: full), saved)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), ["A.wav", "mix.wav"])
    }

    func testRejectsBadRoutesAndInvalidProcessorsBeforePlayback() throws {
        let game = try stage()
        let track = EditAudioClip(audio: "line", start: 0, bus: "A")
        let mix = EditAudioMix(buses: [.init("A"), .init("B")], defaultBus: "B")
        let valid = cut([track], mix: mix)
        func rejects(_ change: (inout Edit) -> Void, line: UInt = #line) {
            var edit = valid
            change(&edit)
            XCTAssertThrowsError(try EditPlayer(game, edit: edit), line: line)
        }
        rejects { $0.audioMix = nil }
        rejects { $0.audioTracks?[0].audio = "missing" }
        rejects { $0.audioMix?.buses[1].name = "A" }
        rejects { $0.audioMix?.defaultBus = "Master" }
        rejects { $0.audioTracks?[0].send = .init(bus: "A") }
        rejects { $0.audioTracks?[0].send = .init(bus: "B", gain: 1.1) }
        rejects { $0.audioTracks?[0].pan = .nan }
        rejects { $0.audioTracks?[0].panCurve = Curve(keys: []) }
        rejects { $0.audioMix?.master.ceiling = 0 }
        rejects { $0.audioMix?.master.delayTicks = 5 }
        rejects { $0.audioMix?.buses[0].delayTicks = 31 }
        rejects { $0.audioMix?.buses[0].compressor = .init(ratio: 50) }
        rejects { $0.audioMix?.buses[0].highDB = .infinity }
        rejects { $0.audioMix?.buses[0].panCurve = Curve(keys: [.init(tick: 0, value: .nan)]) }
    }

    func testChannelCheckReopensWithRealAssetsAndNamedStems() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Audio/ChannelCheck.scene.json")
        let game = Game(terrain: false)
        let root = try game.openScene(at: url)
        let reopened = Game(terrain: false)
        try reopened.load(game.save(), assetRoot: root)
        XCTAssertEqual(reopened.edits["Channel Check"], game.edits["Channel Check"])
        let player = try EditPlayer(reopened, edit: "Channel Check")
        XCTAssertEqual(player.duration, 240)
        var peaks = [String: Float]()
        while !player.finished {
            let block = try player.sound()
            XCTAssertEqual(block.count, 1600)
            XCTAssertTrue(block.allSatisfy { $0.isFinite && abs($0) <= 0.961 })
            for name in ["Dialogue", "Room", "Bed", "Foley"] {
                peaks[name] = max(peaks[name] ?? 0, try XCTUnwrap(player.busMeter(name)).level)
            }
            try player.step()
        }
        XCTAssertEqual(peaks.count, 4)
        for (name, peak) in peaks { XCTAssertGreaterThan(peak, 0.00001, name) }
    }
}
