import Foundation
import XCTest
@testable import Meridian

final class EditExchangeTests: XCTestCase {
    private typealias Object = [String: Any]
    private let paths = ["rush": "file:///Film/Close%20up.mov", "bell": "file:///Film/Bell.wav"]
    private let videos = ["rush": VideoInfo(width: 320, height: 180, ticks: 240, fps: 30, hasAudio: true)]

    private var sequences: [String: Cutscene] {
        var film = Cutscene(duration: 240, cameras: [CameraKey(tick: 0, position: .zero)])
        film.shots = [Shot(name: "Wide", start: 0, end: 60), Shot(name: "Reverse", start: 60, end: 120)]
        return ["film": film]
    }

    /// Metadata-only movie registration keeps this interchange fixture portable.
    /// V2 and V3 overlap on authored track 2. V4 extends two seconds past V1.
    private func fixture() throws -> (Edit, OTIOReader, EditExchangeFile) {
        var intro = EditClip(sequence: "film", shot: "Wide")
        intro.fadeIn = 6
        var rush = EditClip(video: "rush", start: 0, end: 144, speed: 2, gain: 0.75)
        rush.trimStart = 12
        rush.trimEnd = 12
        rush.dissolve = 6
        rush.fadeOut = 6
        var panel = EditClip(video: "rush", start: 60, end: 120)
        panel.fadeIn = 4
        let video = [
            EditVideoClip(clip: EditClip(sequence: "film", start: 0, end: 120, speedCurve: Curve(constant: 1)), at: 120, track: 4),
            EditVideoClip(clip: EditClip(sequence: "film", shot: "Reverse"), at: 30, track: 2, opacity: 0.5,
                          position: [0.7, 0.2], scale: 0.4),
            EditVideoClip(clip: panel, at: 60, track: 2)
        ]
        let sounds = [
            EditAudioClip(audio: "bell", start: 15, trimStart: 0.25, duration: 154, fadeIn: 4, gain: 0.5, loop: true,
                          bus: "Foley", send: .init(bus: "Room", gain: 0.375)),
            EditAudioClip(audio: "bell", start: 21, trimStart: 0.0125, duration: 12, fadeOut: 3)
        ]
        let mix = EditAudioMix(buses: [.init("Scene", mute: true),
                                       .init("Foley", gainCurve: Curve(constant: 0.75), solo: true, lowDB: 3),
                                       .init("Room", pan: -0.25, delayTicks: 6)],
                               defaultBus: "Scene", master: .init("Master", compressor: .init(), ceiling: 0.9))
        let caption = EditOverlay(kind: .text, start: 15, duration: 60, text: "At the door", track: 3)
        intro.grade = CompositeStack(exposure: 0.25)
        let cut = Edit(clips: [intro, rush], fps: 30, handles: 6, grade: CompositeStack(exposure: -0.125),
                       overlays: [caption], audioTracks: sounds, videoTracks: video, audioMix: mix)
        let sound = try AudioClip(sampleRate: 8_000, frames: Array(repeating: .zero, count: 8_000))
        let conform = EditConform(title: "Handoff", fps: 30, handles: 6, media: "renders/{shot}.####.exr", firstFrame: 1001)
        let plan = try EditOTIO(cut, sequences: sequences, conform: conform, videos: videos, moviePaths: paths)
        let file = try plan.write { _ in (sound, URL(string: self.paths["bell"]!)) }
        let reader = OTIOReader(sequences: sequences, videos: videos, paths: paths, sound: { $0 == "bell" ? sound : nil })
        return (cut, reader, file)
    }

    func testFractionalRateRoundTripWithAudioAndIndependentPicture() throws {
        let rate = PictureRate(24_000, denominator: 1001)
        let grid = EditFrameGrid(rate)
        let clip = EditClip(sequence: "film", end: grid.tick(20))
        let track = EditVideoClip(clip: EditClip(sequence: "film", end: grid.tick(5)), at: grid.tick(3))
        let cue = EditAudioClip(audio: "bell", start: grid.tick(1), duration: grid.tick(1))
        let sound = try AudioClip(sampleRate: 48_000, frames: Array(repeating: .zero, count: 8_000))
        var edit = Edit(clips: [clip], audioTracks: [cue], videoTracks: [track])
        edit.pictureRate = rate
        let plan = try EditOTIO(edit, sequences: sequences, conform: EditConform(title: "Sync", edit: edit))
        let file = try plan.write { _ in (sound, URL(string: self.paths["bell"]!)) }
        let reader = OTIOReader(sequences: sequences, videos: [:], paths: paths, sound: { _ in sound })
        XCTAssertEqual(try reader.read(file.data).edit, edit)
    }

    func testMixerWithoutExtraAudioTracksSurvivesOTIO() throws {
        let mix = EditAudioMix(buses: [.init("Scene", gain: 0.5)], defaultBus: "Scene")
        let edit = Edit(clips: [.init(sequence: "film", shot: "Wide")], audioMix: mix)
        let data = try EditExport.otio(edit, sequences: sequences, conform: EditConform(title: "Mix", edit: edit))
        let reader = OTIOReader(sequences: sequences)
        XCTAssertEqual(try reader.read(data).edit, edit)
    }

    func testMultitrackRoundTripReadsActualStackAndAuthoredSettings() throws {
        let (cut, reader, file) = try fixture()
        XCTAssertEqual(file.events, 5)
        XCTAssertEqual(file.frames, 120)
        XCTAssertTrue(file.warnings.contains { $0.contains("opacity") })
        XCTAssertTrue(file.warnings.contains { $0.contains("Mixer routing") })
        let result = try reader.read(file.data)
        XCTAssertEqual(result.title, "Handoff")
        XCTAssertEqual(result.edit, cut)
        let timeline = try result.edit.timeline(sequences, videos: videos)
        XCTAssertEqual(timeline.duration, 240)
        XCTAssertEqual(timeline.videoSpans.map(\.index), [3, 4, 2])
        XCTAssertEqual(timeline.spans.last?.source, 12..<132)
        XCTAssertEqual(timeline.spans.last?.record, 60..<120)
        XCTAssertEqual(timeline.allSpans.last?.record, 60..<120)
        XCTAssertThrowsError(try EditExport.edl(cut, sequences: sequences, conform: EditConform(title: "cut", fps: 30)))
    }

    func testMissingSourcesRequireRelinkAndTimingsCannotBeHiddenByMetadata() throws {
        let (_, reader, file) = try fixture()
        var missing = reader
        missing.paths["rush"] = nil
        XCTAssertThrowsError(try missing.read(file.data)) { XCTAssertTrue(String(describing: $0).contains("rush")) }
        missing = reader
        missing.sound = { _ in nil }
        XCTAssertThrowsError(try missing.read(file.data)) { XCTAssertTrue(String(describing: $0).contains("bell")) }
        missing = OTIOReader(sequences: [:], videos: videos, paths: paths, sound: reader.sound)
        XCTAssertThrowsError(try missing.read(file.data)) { XCTAssertTrue(String(describing: $0).contains("film")) }

        let text = String(decoding: file.data, as: UTF8.self)
        for (from, to) in [("LinearTimeWarp.1", "FreezeFrame.1"), ("Close%20up.mov", "Elsewhere.mov"), ("Stack.1", "Track.1")] {
            let changed = text.replacingOccurrences(of: from, with: to)
            XCTAssertNotEqual(text, changed)
            XCTAssertThrowsError(try reader.read(Data(changed.utf8)))
        }
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: file.data) as? Object)
        var metadata = document.meridian
        metadata["audioMix"] = try EditOTIO.object(EditAudioMix())
        var rerouted = document
        rerouted["metadata"] = ["meridian": metadata]
        XCTAssertThrowsError(try reader.read(JSONSerialization.data(withJSONObject: rerouted))) {
            XCTAssertTrue(String(describing: $0).contains("unknown bus Foley"))
        }
        var stack = try XCTUnwrap(document["tracks"] as? Object)
        var tracks = try XCTUnwrap(stack["children"] as? [Object])
        var children = try XCTUnwrap(tracks[0]["children"] as? [Object])
        let index = try XCTUnwrap(children.firstIndex { $0["OTIO_SCHEMA"] as? String == "Clip.2" })
        var range = try XCTUnwrap(children[index]["source_range"] as? Object)
        range["duration"] = ["OTIO_SCHEMA": "RationalTime.1", "rate": 30, "value": 29]
        children[index]["source_range"] = range
        tracks[0]["children"] = children
        stack["children"] = tracks
        document["tracks"] = stack
        XCTAssertThrowsError(try reader.read(JSONSerialization.data(withJSONObject: document)))
    }

    func testPlainExternalCutUsesReferenceAndTrimWithoutMeridianSettings() throws {
        let data = Data(#"""
        {"OTIO_SCHEMA":"Timeline.1","name":"external",
         "global_start_time":{"OTIO_SCHEMA":"RationalTime.1","value":0,"rate":30},
         "tracks":{"OTIO_SCHEMA":"Stack.1","children":[{"OTIO_SCHEMA":"Track.1","kind":"Video","children":[
           {"OTIO_SCHEMA":"Clip.2","name":"Close","active_media_reference_key":"camera",
            "media_references":{"camera":{"OTIO_SCHEMA":"ExternalReference.1","target_url":"file:///Film/Close%20up.mov"}},
            "source_range":{"OTIO_SCHEMA":"TimeRange.1",
              "start_time":{"OTIO_SCHEMA":"RationalTime.1","value":6,"rate":30},
              "duration":{"OTIO_SCHEMA":"RationalTime.1","value":12,"rate":30}}}
         ]}]}}
        """#.utf8)
        let result = try OTIOReader(sequences: [:], videos: videos, paths: paths).read(data)
        XCTAssertEqual(result.edit.clips.first?.video, "rush")
        XCTAssertEqual(result.edit.clips.first?.start, 12)
        XCTAssertEqual(result.edit.clips.first?.end, 36)
        XCTAssertEqual(result.edit.clips.first?.name, "Close")
        XCTAssertThrowsError(try OTIOReader(sequences: [:], videos: videos).read(data))
    }

    /// A two-frame picture with a separate WAV cut and no Meridian metadata.
    private func externalAudio(_ rate: PictureRate, gap: Int, length: Int, clock: Double) throws -> EditAudioClip {
        func time(_ value: Int, _ scale: Double) -> Object {
            ["OTIO_SCHEMA": "RationalTime.1", "value": value, "rate": scale]
        }
        func clip(_ key: String, trim: Object, duration: Object) -> Object {
            ["OTIO_SCHEMA": "Clip.1", "media_reference": ["OTIO_SCHEMA": "ExternalReference.1", "target_url": paths[key]!],
             "source_range": ["OTIO_SCHEMA": "TimeRange.1", "start_time": trim, "duration": duration]]
        }
        let picture = clip("rush", trim: time(0, rate.value), duration: time(2, rate.value))
        let silence: Object = ["OTIO_SCHEMA": "Gap.1", "source_range": [
            "OTIO_SCHEMA": "TimeRange.1", "start_time": time(0, clock), "duration": time(gap, clock)]]
        let audio = clip("bell", trim: time(17, 48_000), duration: time(length, clock))
        let tracks: [Object] = [
            ["OTIO_SCHEMA": "Track.1", "kind": "Video", "children": [picture]],
            ["OTIO_SCHEMA": "Track.1", "kind": "Audio", "children": [silence, audio]]
        ]
        let timeline: Object = ["OTIO_SCHEMA": "Timeline.1", "global_start_time": time(0, rate.value),
                                "tracks": ["OTIO_SCHEMA": "Stack.1", "children": tracks]]
        let sound = try AudioClip(sampleRate: 48_000, frames: Array(repeating: .zero, count: 8_000))
        let reader = OTIOReader(sequences: [:], videos: videos, paths: paths, sound: { _ in sound })
        let result = try reader.read(JSONSerialization.data(withJSONObject: timeline))
        return try XCTUnwrap(result.edit.audioTracks?.first)
    }

    func testExternalAudioUsesBothPictureEdgesAtEveryRate() throws {
        for rate in PictureRate.choices {
            let grid = EditFrameGrid(rate)
            let voice = try externalAudio(rate, gap: 1, length: 1, clock: rate.value)
            XCTAssertEqual(voice.start, grid.tick(1))
            XCTAssertEqual(voice.trimStart, 17.0 / 48_000)
            let duration = try XCTUnwrap(voice.duration)
            XCTAssertEqual(grid.offset(voice.start, by: duration), grid.tick(2))
            XCTAssertEqual(EditAudioMixer.startSample(voice, rate: rate), rate.sample(1))
            let samples = try externalAudio(rate, gap: rate.sample(1), length: rate.sample(2) - rate.sample(1), clock: 48_000)
            XCTAssertEqual(samples, voice)
        }
    }

    func testExternalAudioKeepsTickCutsAndRejectsUnrepresentableTimes() throws {
        let voice = try externalAudio(PictureRate(24), gap: 1, length: 2, clock: 60)
        XCTAssertEqual(voice.start, 1)
        XCTAssertEqual(voice.duration, 2)
        XCTAssertThrowsError(try externalAudio(PictureRate(24), gap: 1, length: 2_000, clock: 48_000))
        XCTAssertThrowsError(try externalAudio(PictureRate(24), gap: 1, length: 2, clock: 24))
    }

    func testFramePhaseAndShotHandlesSurviveRoundTrip() throws {
        for fps in [24, 25, 30, 60] {
            let grid = EditFrameGrid(fps)
            var incoming = EditClip(sequence: "film", shot: "Reverse")
            incoming.trimStart = grid.tick(1)
            incoming.trimEnd = grid.tick(1)
            incoming.dissolve = grid.tick(1)
            let top = EditVideoClip(clip: EditClip(sequence: "film", end: grid.tick(1)), at: grid.tick(1), track: 5)
            let cut = Edit(clips: [EditClip(sequence: "film", shot: "Wide"), incoming], fps: fps,
                           handles: grid.tick(1), videoTracks: [top])
            let conform = EditConform(title: "Film", fps: fps, handles: grid.tick(1))
            let data = try EditExport.otio(cut, sequences: sequences, conform: conform)
            let imported = try OTIOReader(sequences: sequences).read(data)
            XCTAssertEqual(imported.edit, cut)
            XCTAssertEqual(try imported.edit.timeline(sequences).videoSpans.first?.record, grid.tick(1)..<grid.tick(2))
        }
    }

    func testReferenceEDLRequiresAnExplicitExistingFileAndUsesUpperPictureOut() throws {
        let game = Game()
        try game.setCutscene(try XCTUnwrap(sequences["film"]), named: "film")
        let root = FileManager.default.temporaryDirectory
        let url = root.appendingPathComponent(UUID().uuidString + ".mov")
        let cut = Edit(clips: [EditClip(sequence: "film", shot: "Wide")], fps: 30,
                       videoTracks: [EditVideoClip(clip: EditClip(sequence: "film", shot: "Reverse"), at: 120)])
        let conform = EditConform(title: "Review", fps: 30)
        func export() throws -> EditExchangeFile {
            try EditExport.exchange(cut, game: game, assetRoot: root, conform: conform, format: .referenceEDL(url))
        }
        XCTAssertThrowsError(try export())
        // Only the user's link is checked. No rendering or decoding in exchange.
        try Data([1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try export()
        XCTAssertEqual(file.events, 1)
        XCTAssertEqual(file.frames, 90)
        XCTAssertFalse(file.warnings.isEmpty)
        let text = String(decoding: file.data, as: UTF8.self)
        XCTAssertTrue(text.contains("00:00:00:00 00:00:03:00 01:00:00:00 01:00:03:00"))
        XCTAssertTrue(text.contains(url.absoluteString))
    }

    #if os(macOS) || os(Linux)
    func testIndependentOpenTimelineIOReader() throws {
        guard let python = ProcessInfo.processInfo.environment["OTIO_PYTHON"], !python.isEmpty else {
            throw XCTSkip("Set OTIO_PYTHON to an interpreter with OpenTimelineIO installed")
        }
        let (_, reader, file) = try fixture()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".otio")
        try file.data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        child.arguments = [python, "-c", #"""
        import sys
        import opentimelineio as otio
        t = otio.adapters.read_from_file(sys.argv[1])
        assert t.duration().to_frames(30) == 120
        assert t.metadata["meridian"]["audioMix"]["buses"][2]["delayTicks"] == 6
        v1, v2, v3, v4 = t.video_tracks()
        assert isinstance(v1[2].media_reference, otio.schema.ImageSequenceReference)
        assert v1[2].media_reference.start_frame == 1001
        assert v1[2].media_reference.available_range.duration.to_frames(30) == 33
        assert isinstance(v1[3], otio.schema.Transition) and v1[3].out_offset.value == 3
        movie = v1[4]
        assert movie.media_reference.target_url.endswith("Close%20up.mov")
        assert movie.media_reference.available_range.duration.to_frames(30) == 120
        assert movie.source_range.start_time.value == 6 and movie.effects[0].time_scalar == 2
        assert movie.duration().to_frames(30) == 30 and movie.metadata["meridian"]["sourceOut"] == 66
        assert isinstance(v2[0], otio.schema.Gap) and v2[0].duration().to_frames(30) == 15
        assert v2[1].metadata["meridian"]["placement"]["track"] == 2
        assert v3[-1].range_in_parent().start_time.to_frames(30) == 30
        assert v4[-1].range_in_parent().start_time.to_frames(30) == 60
        assert v4[-1].effects[0].metadata["meridian"]["speedCurve"]
        a, b, bed, accent = t.audio_tracks()
        # The linked lane contains gaps and transitions for the silent intro.
        linked, = a.find_clips()
        assert linked.media_reference.target_url == movie.media_reference.target_url
        assert linked.range_in_parent() == movie.range_in_parent()
        assert b[-1].source_range.start_time.to_frames(30) == 30
        assert len(bed) == 4 and bed[1].source_range.start_time.to_seconds() == 0.25
        assert accent[1].source_range.start_time.to_seconds() == 0.0125
        otio.adapters.write_to_file(t, sys.argv[1])
        """#, url.path]
        try child.run()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
        XCTAssertEqual(try reader.read(Data(contentsOf: url)).edit, try reader.read(file.data).edit)
    }
    #endif
}
