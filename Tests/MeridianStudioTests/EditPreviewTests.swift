#if os(macOS)
import XCTest
import Meridian
@testable import MeridianStudio

/// Collects what the edit preview hands to the speaker.
@MainActor private final class SoundRecorder: EditSoundOutput {
    var played = [Float]()
    var pauses = 0
    func play(_ samples: [Float]) { played += samples }
    func pause() { pauses += 1 }
}

final class EditPreviewTests: XCTestCase {
    @MainActor func testShortLoopsCarrySamplePhase() throws {
        let game = Game(terrain: false)
        try game.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: .zero)]), named: "take")
        let cut = Edit(clips: [EditClip(sequence: "take", start: 0, end: 2)], fps: 30_000, fpsDenominator: 1001)
        let preview = try EditPreview(game, name: "cut", edit: cut, token: UUID(), at: 0)
        var samples = 0
        for tick in 1...2_002 {
            samples += try preview.advance(looping: true).count / 2
            XCTAssertGreaterThanOrEqual(samples, tick * 800)
            XCTAssertLessThan(samples - tick * 800, 1_603)
        }
        // 1,000 loops at 30000/1001 are exactly 2,002 wall-clock ticks.
        XCTAssertEqual(samples, 1_601_600)
        XCTAssertEqual(preview.tick, 0)
    }

    /// The shot fixture with a humming prop, cut wide into close with a 12-tick dissolve at 60.
    @MainActor private func editor() throws -> (Editor, SoundRecorder) {
        let editor = try ShotFixture.editor()
        let tone = try AudioClip(sampleRate: 24000, frames: (0..<240).map { V2(repeating: 0.2 * sinf(Float($0) * .pi / 12)) })
        editor.game.register(sound: tone, as: "tone")
        try editor.game.upsert(Entity(id: "horn", position: D3(-1, 1, -4), velocity: D3(1, 0, 0), audio: SoundEmitter(clip: "tone")))
        var close = EditClip(sequence: "scene", shot: "close")
        close.dissolve = 12
        try editor.game.setEdit(Edit(clips: [EditClip(sequence: "scene", shot: "wide"), close]), named: "cut")
        editor.openEditNamed("cut")
        let recorder = SoundRecorder()
        editor.shotCache.makeSoundOutput = { recorder }
        return (editor, recorder)
    }

    private let renderer = try! FrameRenderer.portable(.software, samples: 1, bounces: 1)
    private let settings = try! RenderSettings(width: 16, height: 10)

    @MainActor private func frame(_ editor: Editor) throws -> [V3] {
        _ = editor.presented
        return try XCTUnwrap(editor.shotCache.preview).picture(renderer, settings: settings).pixels
    }

    @MainActor func testPlayHandsTheEditsSoundToTheOutputAndMuteHandsSilence() throws {
        let (editor, recorder) = try editor()
        let reference = try EditPlayer(editor.game, edit: "cut")
        var expected = [Float]()
        editor.toggleEditPlayback()
        for _ in 0..<60 {
            editor.advanceEdit(by: 1)
            expected += try reference.sound()
            try reference.step()
        }
        XCTAssertEqual(recorder.played.prefix(3_200), ArraySlice(repeating: 0, count: 3_200), "two ticks of silence lead the sound")
        XCTAssertEqual(Array(recorder.played.dropFirst(3_200)), expected, "the preview hands over the edit's own mix")
        XCTAssertGreaterThan(expected.map(abs).max() ?? 0, 0.01, "the fixture is audible")

        editor.shots.muteEdit = true
        let before = recorder.played.count
        editor.advanceEdit(by: 6)
        for _ in 0..<6 {
            _ = try reference.sound()
            try reference.step()
        }
        XCTAssertEqual(recorder.played.count - before, 6 * 1_600, "mute keeps the stream in step")
        XCTAssertTrue(recorder.played.dropFirst(before).allSatisfy { $0 == 0 })
        XCTAssertEqual(editor.shots.editTick, 66)
        XCTAssertEqual(try frame(editor), try reference.picture(renderer, settings: settings, display: true).pixels,
                       "mute leaves the picture alone")

        editor.toggleEditPlayback()
        XCTAssertEqual(recorder.pauses, 1, "pausing ramps the output out")
        let paused = recorder.played.count
        editor.setEditTick(20)
        _ = editor.presented
        XCTAssertEqual(recorder.played.count, paused, "scrubbing while paused is silent")
    }

    @MainActor func testAScrubbedFrameInsideADissolveIsThePlayedAndRenderedFrame() throws {
        let (editor, _) = try editor()
        editor.setEditTick(65)
        let scrubbed = try frame(editor)
        XCTAssertNil(editor.shotCache.preview?.single, "the dissolve is mixed, not one side")
        XCTAssertEqual(editor.editExposure, 0)

        let render = try EditPlayer(editor.game, edit: "cut")
        for _ in 0..<65 { try render.step() }
        XCTAssertEqual(scrubbed, try render.picture(renderer, settings: settings, display: true).pixels, "as a render mixes it")
        let sides = try [0, 1].map { clip -> [V3] in
            let game = try render.game(clip: clip)
            return try renderer.render(game.scene(indirect: true, aspect: settings.renderAspect), settings, 0).pixels
        }
        XCTAssertNotEqual(scrubbed, sides[0])
        XCTAssertNotEqual(scrubbed, sides[1])

        editor.setEditTick(0)
        editor.toggleEditPlayback()
        editor.advanceEdit(by: 65)
        editor.toggleEditPlayback()
        XCTAssertEqual(try frame(editor), scrubbed, "playing to the tick shows the same frame")
        editor.setEditTick(63)
        _ = try frame(editor)
        editor.setEditTick(65)
        XCTAssertEqual(try frame(editor), scrubbed, "scrubbing back and forth lands on it again")
    }

    @MainActor func testPrewarmedPlaybackMatchesColdPlaybackAndLoopsWithoutStalling() throws {
        let (editor, _) = try editor()
        let preview = try XCTUnwrap(editor.editPreview())
        let cold = try EditPlayer(editor.game, edit: "cut")
        while !cold.finished {
            if cold.tick == 60 - EditPreview.lead { XCTAssertNil(preview.player.upcoming, "the close-up is ready before its dissolve") }
            if cold.tick.isMultiple(of: 5) {
                XCTAssertEqual(try preview.picture(renderer, settings: settings).pixels,
                               try cold.picture(renderer, settings: settings, display: true).pixels, "tick \(cold.tick)")
            }
            XCTAssertEqual(try preview.advance(looping: true), try cold.sound(), "tick \(cold.tick)")
            try cold.step()
        }
        XCTAssertEqual(preview.tick, 0, "a loop wraps to the start")
        XCTAssertNil(preview.player.upcoming, "with the first clip already prepared")
        let again = try EditPlayer(editor.game, edit: "cut")
        XCTAssertEqual(try preview.picture(renderer, settings: settings).pixels,
                       try again.picture(renderer, settings: settings, display: true).pixels)
        XCTAssertEqual(try preview.advance(looping: true), try again.sound())
        XCTAssertEqual(EditPreview.slice(120, within: 66), 2)
        XCTAssertEqual(EditPreview.slice(120, within: 3), 120, "inside the lead the rest is done at once")
    }
}
#endif
