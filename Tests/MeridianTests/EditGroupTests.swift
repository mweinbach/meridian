import Foundation
import XCTest
@testable import Meridian

final class EditGroupTests: XCTestCase {
    private func cameras() -> EditMulticam {
        EditMulticam(angles: [
            EditAngle(id: "wide", sequence: "scene", shot: "wide", offset: 2),
            EditAngle(id: "iso", sequence: "scene", shot: "close", offset: 4)
        ], master: "wide", switches: [
            .init(tick: 0, angle: "wide"), .init(tick: 6, angle: "iso"), .init(tick: 10, angle: "wide")
        ])
    }

    func testLibraryRoundTripReuseRenameAndAtomicInvalidation() throws {
        let game = try ShotTests.staged()
        let child = Edit(clips: [EditClip(sequence: "scene", shot: "wide"), EditClip(sequence: "scene", shot: "close")], fps: 60)
        try game.setEdit(child, named: "takes")
        try game.setEdit(Edit(clips: [EditClip(nestedEdit: "takes", start: 5, end: 100)], fps: 60), named: "selects")
        var instance = EditClip(nestedEdit: "selects", start: 11, end: 67)
        instance.trimStart = 2
        instance.trimEnd = 1
        let parent = Edit(clips: [instance, instance], fps: 60)
        try game.setEdit(parent, named: "film")
        let flat = try parent.flattening(0, sequences: game.cutscenes, edits: game.edits)
        XCTAssertEqual(flat.clips.count, 3)
        XCTAssertEqual(flat.clips.last, instance)
        XCTAssertEqual(game.edits["takes"], child)
        XCTAssertEqual(game.edits["film"], parent)
        let played = try game.editTimeline("film")
        XCTAssertEqual(played.spans.map(\.source), [18..<60, 60..<71, 18..<60, 60..<71])
        XCTAssertEqual(try flat.timeline(game.cutscenes, edits: game.edits).spans, played.spans)
        XCTAssertEqual(played.spans.map { $0.clip.shot }, ["wide", "close", "wide", "close"])

        try game.renameEdit("takes", to: "originals")
        XCTAssertEqual(game.edits["selects"]?.clips.first?.nestedEdit, "originals")
        let before = game.edits
        XCTAssertThrowsError(try game.setEdit(nil, named: "originals"))
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [.init(sequence: "scene", end: 30)], fps: 60), named: "originals"))
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [.init(nestedEdit: "film")], fps: 60), named: "originals"))
        XCTAssertThrowsError(try game.setEdit(Edit(clips: [.init(nestedEdit: "missing")]), named: "offline"))
        XCTAssertEqual(game.edits, before)

        try game.setEdit(Edit(clips: [.init(multicam: cameras(), end: 15)]), named: "angles")
        let restored = Game(terrain: false)
        try restored.load(game.save())
        XCTAssertEqual(restored.edits, game.edits)
        XCTAssertEqual(try restored.editTimeline("film").spans, played.spans)
        let legacy = try JSONDecoder().decode(Edit.self, from: Data(#"{"clips":[{"sequence":"scene"}]}"#.utf8))
        let json = String(decoding: try JSONEncoder().encode(legacy), as: UTF8.self)
        for field in ["nestedEdit", "multicam", "masterAudio", "exactTicks"] { XCTAssertFalse(json.contains(field)) }
    }

    func testBoundedReferencesAndUnsupportedMediaAreRejected() throws {
        let scene = try ShotTests.staged()
        let parent = Edit(clips: [.init(nestedEdit: "child")])
        let plain = Edit(clips: [.init(sequence: "scene")])
        var library = ["child": plain]
        for depth in 0..<9 {
            library["level\(depth)"] = Edit(clips: [.init(nestedEdit: depth == 0 ? "child" : "level\(depth - 1)")])
        }
        XCTAssertThrowsError(try library["level8"]?.timeline(scene.cutscenes, edits: library))
        var layered = plain
        layered.audioTracks = [EditAudioClip(audio: "dialogue", start: 0)]
        XCTAssertThrowsError(try parent.timeline(scene.cutscenes, edits: ["child": layered]))
        let mixed = Edit(clips: plain.clips, audioMix: EditAudioMix())
        XCTAssertThrowsError(try parent.timeline(scene.cutscenes, edits: ["child": mixed]))
        XCTAssertThrowsError(try parent.timeline(scene.cutscenes, edits: ["child": Edit(clips: plain.clips, fps: 30)]))
        var tooMany = Edit(clips: Array(repeating: EditClip(nestedEdit: "child"), count: 513))
        library["child"] = Edit(clips: plain.clips + plain.clips)
        XCTAssertThrowsError(try tooMany.timeline(scene.cutscenes, edits: library))
        tooMany.clips = [EditClip(nestedEdit: "child", start: 1, end: 241)]
        XCTAssertThrowsError(try tooMany.timeline(scene.cutscenes, edits: library))
        var invalid = cameras()
        invalid.angles[1].id = invalid.angles[0].id
        XCTAssertThrowsError(try Edit(clips: [.init(multicam: invalid)]).timeline(scene.cutscenes))
        invalid = cameras()
        invalid.switches[2].tick = 6
        XCTAssertThrowsError(try Edit(clips: [.init(multicam: invalid)]).timeline(scene.cutscenes))
        invalid = cameras()
        invalid.master = "missing"
        XCTAssertThrowsError(try Edit(clips: [.init(multicam: invalid)]).timeline(scene.cutscenes))
        invalid = cameras()
        invalid.angles[1].offset = 59
        XCTAssertThrowsError(try Edit(clips: [.init(multicam: invalid)]).timeline(scene.cutscenes))
        XCTAssertThrowsError(try Edit(clips: plain.clips, videoTracks: [.init(clip: .init(multicam: cameras()), at: 0)]).timeline(scene.cutscenes))
    }

    func testSwitchesKeepASingleMasterVoiceAndMatchUncutSamples() throws {
        let game = try ShotTests.staged()
        let tone = try AudioClip(sampleRate: 24_000, frames: (0..<240).map { i in
            V2(repeating: 0.15 * sinf(Float(i) * .pi / 12))
        })
        game.register(sound: tone, as: "tone")
        try game.upsert(Entity(id: "horn", position: D3(0, 1, -2), audio: SoundEmitter(clip: "tone")))
        var group = cameras()
        group.angles.reverse()
        let edit = Edit(clips: [.init(multicam: group, start: 2, end: 16)], fps: 60)
        let player = try EditPlayer(game, edit: edit)
        var reference = EditClip(sequence: "scene", shot: "wide")
        reference.trimStart = 4
        reference.trimEnd = 42
        let uncut = try EditPlayer(game, edit: Edit(clips: [reference], fps: 60))
        let printed = try edit.flattening(0, sequences: game.cutscenes)
        let flattened = try EditPlayer(game, edit: printed)
        XCTAssertEqual(player.timeline.spans.map(\.source), [4..<8, 70..<74, 12..<18])
        XCTAssertEqual(player.timeline.spans, flattened.timeline.spans)
        var audible = false
        let master = try XCTUnwrap(player.timeline.audio(at: 0).first?.clip)
        for tick in 0..<14 {
            let voices = player.timeline.audio(at: tick)
            XCTAssertEqual(voices.map(\.clip), [master])
            XCTAssertEqual(voices.map(\.tick), [tick + 4])
            XCTAssertEqual(voices.first?.gain.0, 1)
            XCTAssertEqual(voices.first?.gain.1, 1)
            let samples = try player.sound()
            XCTAssertEqual(samples, try uncut.sound(), "audio changed at tick \(tick)")
            XCTAssertEqual(samples, try flattened.sound())
            audible = audible || samples.contains { $0 != 0 }
            try player.step()
            try uncut.step()
            try flattened.step()
        }
        XCTAssertTrue(audible)
        try player.seek(to: 5)
        XCTAssertEqual(try player.game(clip: 1).currentShot?.name, "close")
        XCTAssertEqual(try player.game(clip: 1).playback?.tick, 71)
        XCTAssertEqual(try player.game(clip: master).playback?.tick, 9)
    }

    func testRegisteredTakesKeepTheirSyncThroughANestedSlice() throws {
        let a = EditAngle(id: "A", video: "boom", offset: 7)
        let b = EditAngle(id: "B", video: "reverse", offset: 2)
        var group = EditMulticam(angles: [a, b], master: a.id, switches: [.init(tick: 0, angle: a.id)])
        try group.switchAngle(to: b.id, at: 5)
        try group.switchAngle(to: a.id, at: 8)
        try group.switchAngle(to: b.id, at: 9)
        let child = Edit(clips: [.init(multicam: group, end: 14)])
        let parent = Edit(clips: [.init(nestedEdit: "conversation", start: 4, end: 11)])
        var videos = [
            "boom": VideoInfo(width: 32, height: 18, ticks: 21, fps: 24, hasAudio: true),
            "reverse": VideoInfo(width: 32, height: 18, ticks: 22, fps: 24, hasAudio: false)
        ]
        let timeline = try parent.timeline([:], videos: videos, edits: ["conversation": child])
        XCTAssertEqual(timeline.spans.map(\.source), [11..<12, 7..<10, 15..<16, 11..<13])
        XCTAssertEqual(timeline.spans.map(\.record), [0..<1, 1..<4, 4..<5, 5..<7])
        XCTAssertTrue(timeline.videoSpans.isEmpty)
        let id = try XCTUnwrap(timeline.audio(at: 0).first?.clip)
        XCTAssertEqual(timeline.allSpans[id].clip.video, "boom")
        XCTAssertEqual(timeline.allSpans[id].source, 11..<18)
        XCTAssertEqual(timeline.allSpans[id].record, 0..<7)
        XCTAssertTrue((0..<7).allSatisfy { timeline.audio(at: $0).map(\.clip) == [id] })
        group.master = "B"
        XCTAssertThrowsError(try Edit(clips: [.init(multicam: group)]).timeline([:], videos: videos))
        videos["reverse"] = nil
        XCTAssertThrowsError(try parent.timeline([:], videos: videos, edits: ["conversation": child]))
    }

    func testSteppedAndTimedFramesShareExpandedCameraCuts() throws {
        let game = try ShotTests.staged()
        let child = Edit(clips: [.init(multicam: cameras(), end: 16)], fps: 60)
        try game.setEdit(child, named: "dialogue")
        try game.setEdit(Edit(clips: [.init(nestedEdit: "dialogue", start: 2, end: 15)], fps: 60), named: "film")
        var item = RenderJobItem(output: "cut.####.exr")
        (item.edit, item.width, item.height, item.renderer, item.fps) = ("film", 32, 18, .software, 60)
        item.shutterSamples = 1
        let plan = try item.plan()
        let timed = try TimedEdit(plan, game: game, base: FileManager.default.temporaryDirectory)
        let player = try EditPlayer(game, edit: "film")
        let renderer = try FrameRenderer.portable(.software, samples: 1, bounces: 1)
        XCTAssertEqual(timed.timeline.spans, player.timeline.spans)
        XCTAssertEqual(timed.timeline.layers(time: 3.75).first?.clip, 0)
        XCTAssertEqual(timed.timeline.layers(time: 4).first?.tick, 70)
        for tick in [0, 3, 4, 7, 8, 12] {
            try player.seek(to: tick)
            let stepped = try player.picture(renderer, settings: plan.settings, display: false)
            let exported = try timed.frame(tick, renderer: renderer, settings: plan.settings, display: false)
            XCTAssertEqual(stepped.pixels, exported.image.pixels, "tick \(tick)")
        }
    }
}
