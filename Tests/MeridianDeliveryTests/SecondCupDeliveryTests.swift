import AVFoundation
import Meridian
import XCTest
@testable import MeridianDelivery

final class SecondCupDeliveryTests: XCTestCase {
    private var examples: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples")
    }

    func testCutChecksCoverEveryBoundaryAndMasterIsUnchanged() throws {
        let url = examples.appendingPathComponent("SecondCup/Master.job.json")
        let job = try RenderJob.decode(Data(contentsOf: url))
        XCTAssertEqual(try SecondCup.jobs(job, mode: .master), job)
        let cuts = try SecondCup.jobs(job, mode: .cuts).plans()
        XCTAssertEqual(Set(cuts.map(\.output)).count, 5)
        let ranges = try cuts.map { try $0.editFrameRange(totalFrames: 1_920) }
        XCTAssertEqual(ranges.map(\.count).reduce(0, +), 105)
        XCTAssertEqual(ranges.first, 357..<438)
        XCTAssertEqual(ranges.map { $0.lowerBound + 3 }, SecondCup.cuts)
        for (plan, range) in zip(cuts, ranges) {
            XCTAssertEqual([plan.settings.width, plan.settings.height, plan.fps], [960, 540, 30])
            XCTAssertEqual(plan.item.frameRange, [range.lowerBound + 1, range.upperBound])
            XCTAssertTrue(plan.hud && plan.audio && !plan.overwrite)
            XCTAssertEqual(plan.codec, .prores422HQ)
            XCTAssertEqual(plan.renderer, .metal)
        }
        var unsafe = job
        unsafe.items[0].overwrite = true
        XCTAssertThrowsError(try SecondCup.jobs(unsafe, mode: .master))
        unsafe = job
        unsafe.items[0].output = "../SecondCup.mov"
        XCTAssertThrowsError(try SecondCup.jobs(unsafe, mode: .cuts))
    }

    func testSavedEditGivesTheIndependentRecordClock() throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: work) }
        let project = try SecondCup.create(in: work, examples: examples)
        let master = project.appendingPathComponent(SecondCup.master)
        let job = try RenderJob.decode(Data(contentsOf: master))
        let game = Game(terrain: false)
        try game.openScene(at: GameProject(opening: project).sceneURL)
        let plan = try XCTUnwrap(try job.plans().first)
        let whole = try SecondCup.contract(for: plan, game: game)
        XCTAssertEqual(whole.frames, 0..<1_920)
        XCTAssertEqual(whole.sampleCount, 3_072_000)
        XCTAssertEqual(whole.cuts, [360, 660, 900, 1200, 1500])
        XCTAssertEqual(whole.captions.count, 10)
        XCTAssertEqual(whole.sounds.count, 13)
        XCTAssertEqual(whole.captions.last?.frames, 1718..<1785, "An odd cue end must round up on the frame clock")
        let trims = try SecondCup.jobs(job, mode: .cuts).plans().map { try SecondCup.contract(for: $0, game: game) }
        XCTAssertEqual(trims.flatMap(\.cuts), whole.cuts)
        XCTAssertEqual(trims.flatMap(\.sounds).map(\.tick), [732])
        XCTAssertEqual(trims.first?.captions.first(where: { $0.frames.contains(366) })?.frames, 366..<435)
        XCTAssertFalse(files.fileExists(atPath: project.appendingPathComponent("Renders/SecondCup.mov").path))
    }

    func testStereoClockRejectsGapsOverlapsSilenceAndShiftedCue() throws {
        let click = try fixtureSound()
        let contract = MovieContract(width: 32, height: 18, frames: 5..<7, cuts: [], captions: [],
            sounds: [.init(name: "click", tick: 11, duration: 3, clip: click)])
        var pcm = [Float](repeating: 0, count: contract.sampleCount * 2)
        for (i, value) in contract.sounds[0].reference.enumerated() {
            pcm[(800 + i) * 2] = value
            pcm[(800 + i) * 2 + 1] = value
        }
        var check = SoundCheck(contract)
        try check.consume(Array(pcm.prefix(2048)), pts: .zero)
        XCTAssertThrowsError(try check.consume(Array(pcm.dropFirst(2048)), pts: CMTime(value: 1025, timescale: 48_000)))
        XCTAssertThrowsError(try check.consume(Array(pcm.dropFirst(2048)), pts: CMTime(value: 1023, timescale: 48_000)))
        XCTAssertThrowsError(try check.finish())
        try check.consume(Array(pcm.dropFirst(2048)), pts: CMTime(value: 1024, timescale: 48_000))
        try check.finish()
        var silent = SoundCheck(contract)
        try silent.consume(.init(repeating: 0, count: pcm.count), pts: .zero)
        XCTAssertThrowsError(try silent.finish())
        var left = SoundCheck(contract)
        for i in stride(from: 1, to: pcm.count, by: 2) { pcm[i] = 0 }
        try left.consume(pcm, pts: .zero)
        XCTAssertThrowsError(try left.finish())
        var wrong = contract
        wrong.sounds[0].tick -= 1
        var shifted = SoundCheck(wrong)
        try shifted.consume(pcm, pts: .zero)
        XCTAssertThrowsError(try shifted.finish())
    }

    /// Deterministic, aperiodic test click. Neither silence nor a one-tick
    /// displacement should correlate with it.
    private func fixtureSound() throws -> AudioClip {
        var seed: UInt32 = 1234
        var frames = [V2]()
        for i in 0..<4_800 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Float(seed >> 8) / 16_777_216 - 0.5
            frames.append(V2(repeating: noise * (1 - Float(i) / 4_800)))
        }
        return try AudioClip(sampleRate: 48_000, frames: frames)
    }

    /// A tiny real MOV with one hard cut, one two-sided caption window and one
    /// audible cue at a half-frame boundary. Exercises the reader without Metal.
    @MainActor func testDecodedEditAndIndependentMismatches() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("ProRes movie writer requires macOS 26") }
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let game = Game(terrain: false)
        let click = try fixtureSound()
        game.register(sound: click, as: "click")
        let line = "Test   /   Check the lamp."
        let camera = CameraKey(tick: 0, position: .zero)
        try game.setCutscene(Cutscene(duration: 12, cameras: [camera]), named: "A")
        try game.setCutscene(Cutscene(duration: 20, cameras: [camera],
            cues: [CutsceneCue(tick: 3, duration: 10, caption: line, sound: "click")]), named: "B")
        let edit = Edit(clips: [.init(sequence: "A"), .init(sequence: "B")], fps: 30)
        let settings = try RenderSettings(width: 640, height: 360)
        var frame = 0
        let flat = FrameRenderer(name: "solid", indirect: false) { _, settings, _ in
            let colour = V3(repeating: frame < 6 ? 0.02 : 0.6)
            frame += 1
            var pixels = [V3](repeating: colour, count: settings.width * settings.height)
            for y in 0..<(settings.height / 4) {
                for x in 0..<(settings.width / 4) { pixels[y * settings.width + x] = V3(repeating: 0.16) }
            }
            return HDRFrame(width: settings.width, height: settings.height, pixels: pixels)
        }
        let url = root.appendingPathComponent("Fixture.mov")
        try await AppleEditMovie.export(try EditPlayer(game, edit: edit), base: game, to: url,
            frames: flat, settings: settings, fps: 30, hud: true, audio: true, codec: .prores422HQ, transform: .filmicRec709)
        let contract = MovieContract(width: 640, height: 360, frames: 0..<16, cuts: [6],
            captions: [.init(text: line, frames: 8..<13)],
            sounds: [.init(name: "click", tick: 15, duration: 10, clip: click)])
        try await MovieReader.verify(url, against: contract)

        func reject(_ message: String, _ change: (inout MovieContract) -> Void) async throws {
            var wrong = contract
            change(&wrong)
            do {
                try await MovieReader.verify(url, against: wrong)
                XCTFail("Accepted \(message)")
            } catch let error as DeliveryFailure {
                XCTAssertTrue(error.description.localizedCaseInsensitiveContains(message), error.description)
            }
        }
        try await reject("15 frames") { $0.frames = 0..<15 }
        try await reject("638") { $0.width = 638 }
        try await reject("cut") { $0.cuts = [7] }
        try await reject("caption") { $0.captions[0].frames = 9..<13 }
        try await reject("caption") { $0.captions[0].frames = 8..<14 }
        try await reject("click") { $0.sounds[0].tick += 2 }
    }
}
