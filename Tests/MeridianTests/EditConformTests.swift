import Foundation
import XCTest
@testable import Meridian

final class EditConformTests: XCTestCase {
    private var sequences: [String: Cutscene] {
        var scene = Cutscene(duration: 240, cameras: [CameraKey(tick: 0, position: .zero)])
        scene.shots = [Shot(name: "A", start: 0, end: 60), Shot(name: "B", start: 60, end: 120)]
        return ["film": scene]
    }

    private typealias Object = [String: Any]

    private func tracks(_ data: Data) throws -> [[Object]] {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
        let stack = try XCTUnwrap(json["tracks"] as? Object)
        let tracks = try XCTUnwrap(stack["children"] as? [Object])
        return try tracks.map { try XCTUnwrap($0["children"] as? [Object]) }
    }

    private func time(_ item: Object, _ key: String, at rate: Double) throws -> Double {
        let t = try XCTUnwrap(item[key] as? Object)
        let value = try XCTUnwrap(t["value"] as? Double)
        let scale = try XCTUnwrap(t["rate"] as? Double)
        return value * rate / scale
    }

    func testFrameBoundariesTrimsTransitionsAndHandles() throws {
        for (fps, one) in [(24, 3), (25, 2), (30, 2), (60, 1)] {
            let grid = EditFrameGrid(fps)
            var a = EditClip(sequence: "film", shot: "A")
            a.fadeIn = one
            var b = EditClip(sequence: "film", shot: "B")
            b.trimStart = one
            b.trimEnd = one
            b.dissolve = one
            b.fadeOut = one
            let edit = Edit(clips: [a, b], fps: fps, handles: one)
            let conform = EditConform(title: "Handles", fps: fps, handles: one)
            let events = try EditExport.events(edit, sequences: sequences, conform: conform)
            XCTAssertEqual(events[0].fadeIn, 1)
            XCTAssertEqual(events[0].mediaFrames, fps + 1)
            XCTAssertEqual(events[1].mediaFrames, fps + 2)
            XCTAssertEqual(events[1].sourceIn, 2)
            XCTAssertEqual(events[1].sourceOut, fps)
            XCTAssertEqual(events[1].dissolve, 1)
            XCTAssertEqual(events[1].fadeOut, 1)
            XCTAssertEqual(events[1].recordOut, 2 * fps - 2)
            let timeline = try edit.timeline(sequences)
            XCTAssertEqual(timeline.duration, grid.tick(2 * fps - 2))
            XCTAssertEqual(timeline.dissolveHandles.first?.ticks, one)
            let shot = try XCTUnwrap(sequences["film"]?.shot(named: "B"))
            var job = RenderJobItem(output: "B.####.png")
            job.sequence = "film"
            job.shot = "B"
            job.handles = one
            job.fps = fps
            let plan = try job.plan()
            let media = plan.range(of: shot, in: try XCTUnwrap(sequences["film"]))
            XCTAssertEqual(media, grid.tick(fps - 1)..<grid.tick(2 * fps + 1))
            XCTAssertEqual(plan.frames(ticks: media.count), fps + 2)

            let edl = try EditExport.edl(edit, sequences: sequences, conform: conform)
            let rows = edl.split(separator: "\n").filter { $0.contains(" D ") }
            XCTAssertEqual(rows.count, 3)
            XCTAssertTrue(rows.allSatisfy { $0.contains(" 001 ") })
            XCTAssertTrue(edl.contains("01:00:01:00 01:00:01:" + String(format: "%02d", fps - 3)))
            let video = try tracks(EditExport.otio(edit, sequences: sequences, conform: conform))[0]
            let offsets = try video.filter { $0["OTIO_SCHEMA"] as? String == "Transition.1" }.map {
                try time($0, "in_offset", at: Double(fps)) + time($0, "out_offset", at: Double(fps))
            }
            XCTAssertEqual(offsets, [1, 1, 1])
            XCTAssertThrowsError(try EditExport.events(edit, sequences: sequences, conform: EditConform(title: "Short", fps: fps)))
        }
    }

    func testOneFrameCutsNeverAccumulateRounding() throws {
        for fps in [24, 25, 30, 60] {
            let grid = EditFrameGrid(fps)
            let one = EditClip(sequence: "film", start: 0, end: grid.tick(1))
            let edit = Edit(clips: Array(repeating: one, count: 4 * fps), fps: fps)
            let timeline = try edit.timeline(sequences)
            XCTAssertEqual(timeline.duration, 240)
            let conform = EditConform(title: "Cadence", fps: fps)
            let events = try EditExport.events(edit, sequences: sequences, conform: conform)
            for (i, event) in events.enumerated() {
                XCTAssertEqual(event.recordIn, i)
                XCTAssertEqual(event.recordOut, i + 1)
                XCTAssertEqual(timeline.spans[i].record, grid.tick(i)..<grid.tick(i + 1))
                XCTAssertEqual(timeline.layers(at: grid.tick(i)).first?.clip, i)
            }
            let children = try tracks(EditExport.otio(edit, sequences: sequences, conform: conform))[0]
            let durations = try children.map { try time(XCTUnwrap($0["source_range"] as? Object), "duration", at: Double(fps)) }
            XCTAssertEqual(durations, Array(repeating: 1.0, count: 4 * fps))
            let edl = try EditExport.edl(edit, sequences: sequences, conform: conform)
            XCTAssertTrue(edl.contains("01:00:04:00"))
            let schedule = MovieShutter(ticks: grid.tick(1), fps: fps, degrees: 0, frameAligned: true)
            XCTAssertEqual(schedule.frames, 1)
            XCTAssertEqual(MovieShutter(ticks: grid.tick(1), fps: fps, degrees: 0).frames,
                           (grid.tick(1) * fps + 59) / 60, "uncut gameplay keeps the original cadence")
        }
    }

    func testLegacyWholeTicksAndOffGridDiagnostics() throws {
        let legacy = Data(#"{"clips":[{"sequence":"film","start":5,"end":60}],"handles":5}"#.utf8)
        var edit = try JSONDecoder().decode(Edit.self, from: legacy)
        let conform = EditConform(title: "Old", handles: 5)
        XCTAssertEqual(try EditExport.events(edit, sequences: sequences, conform: conform).first?.sourceIn, 2)
        edit.clips[0].start = 1
        XCTAssertEqual(try edit.timeline(sequences).spans[0].source, 1..<60)
        XCTAssertThrowsError(try EditExport.events(edit, sequences: sequences, conform: conform)) { error in
            XCTAssertTrue(String(describing: error).contains("between frames"))
        }
        edit.clips[0].start = 0
        edit.clips[0].fadeIn = 5
        let pal = EditConform(title: "PAL", fps: 25, handles: 12)
        XCTAssertEqual(try EditExport.events(edit, sequences: sequences, conform: pal).first?.fadeIn, 2)
    }

    func testTrimmedLoopWrapsAtMediaEndAndStopsAtPictureOut() throws {
        let clip = try AudioClip(sampleRate: 8_000, frames: Array(repeating: .zero, count: 8_000))
        let edit = Edit(clips: [EditClip(sequence: "film", start: 0, end: 120)], fps: 25,
                        audioTracks: [EditAudioClip(audio: "chime", start: 15, trimStart: 0.75, loop: true)])
        let conform = EditConform(title: "Repeat", fps: 25)
        XCTAssertThrowsError(try EditExport.otio(edit, sequences: sequences, conform: conform))
        let data = try EditExport.otio(edit, sequences: sequences, conform: conform) { _ in (clip, nil) }
        let audio = try tracks(data)[1]
        let spans = try audio.map { try XCTUnwrap($0["source_range"] as? Object) }
        XCTAssertEqual(try spans.map { try time($0, "start_time", at: 60) }, [0, 45, 0, 0])
        XCTAssertEqual(try spans.map { try time($0, "duration", at: 60) }, [15, 15, 60, 30])
        let refs = try XCTUnwrap(audio[1]["media_references"] as? [String: Object])
        XCTAssertEqual(refs["DEFAULT_MEDIA"]?["OTIO_SCHEMA"] as? String, "MissingReference.1")
    }

    func testOTIORetimeUsesRecordLengthAndKeepsMediaOut() throws {
        let cut = Edit(clips: [EditClip(sequence: "film", start: 0, end: 60, speed: 2),
                              EditClip(sequence: "film", start: 60, end: 120, speed: 0.5)], fps: 24)
        let conform = EditConform(title: "Warp", fps: 24)
        let edl = try EditExport.edl(cut, sequences: sequences, conform: conform)
        XCTAssertEqual(edl.split(separator: "\n").filter { $0.hasPrefix("M2 ") }.count, 2)
        let video = try tracks(EditExport.otio(cut, sequences: sequences, conform: conform))[0]
        let ranges = try video.map { try XCTUnwrap($0["source_range"] as? Object) }
        XCTAssertEqual(try ranges.map { try time($0, "duration", at: 24) }, [12, 48])
        XCTAssertEqual(try ranges.map { try time($0, "start_time", at: 24) }, [0, 24])
        let effects = try video.map { try XCTUnwrap(($0["effects"] as? [Object])?.first) }
        XCTAssertEqual(effects.compactMap { $0["time_scalar"] as? Double }, [2, 0.5])
        XCTAssertEqual(effects.compactMap { $0["OTIO_SCHEMA"] as? String }, ["LinearTimeWarp.1", "LinearTimeWarp.1"])
    }
}
