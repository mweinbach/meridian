import Foundation
import XCTest
@testable import Meridian
#if os(macOS)
import AVFoundation
import CoreMedia
#endif

final class PictureRateTests: XCTestCase {
    private var sequences: [String: Cutscene] {
        ["film": Cutscene(duration: 240, cameras: [CameraKey(tick: 0, position: .zero)])]
    }

    func testAbsoluteEdgesOverADayWithoutDrift() throws {
        for rate in PictureRate.choices {
            let grid = EditFrameGrid(rate)
            // A whole number of complete rate periods, close to 24 hours.
            let periods = 86_400 / rate.denominator
            let frames = periods * rate.numerator, seconds = periods * rate.denominator
            let shutter = MovieShutter(ticks: seconds * 60, fps: rate.numerator, fpsDenominator: rate.denominator,
                                       degrees: 360, frameAligned: true)
            XCTAssertEqual(shutter.frames, frames)
            XCTAssertEqual(rate.timestamp(frames), Int64(seconds * rate.numerator))
            XCTAssertEqual(grid.tick(frames), seconds * 60)
            XCTAssertEqual(rate.sample(frames), seconds * 48_000)
            let sampler = ShutterSampler(fps: rate.numerator, fpsDenominator: rate.denominator, degrees: 180, samples: 2)
            XCTAssertEqual(sampler.open(frames), Double(seconds * 60))
            for frame in stride(from: 0, to: frames, by: 997) {
                let edge = grid.tick(frame)
                XCTAssertEqual(grid.boundary(edge), frame)
                XCTAssertEqual(grid.shifted(edge, by: 1), grid.tick(frame + 1))
                XCTAssertEqual(shutter[frame].first, edge)
                XCTAssertEqual(shutter[frame].open, sampler.open(frame))
                let error = abs(rate.sample(frame) * rate.numerator - frame * rate.denominator * 48_000)
                XCTAssertLessThanOrEqual(error * 2, rate.numerator)
            }
        }
    }

    func testSingleFrameCutsAndDissolvesUseAbsoluteRecordEdges() throws {
        for rate in PictureRate.choices {
            let grid = EditFrameGrid(rate), one = grid.tick(1)
            let clip = EditClip(sequence: "film", start: 0, end: one)
            var transition = clip
            transition.dissolve = one
            var cut = Edit(clips: Array(repeating: [clip, transition], count: 450).flatMap { $0 })
            cut.pictureRate = rate
            let timeline = try cut.timeline(sequences)
            let conform = EditConform(title: "Cadence", fps: rate.numerator, fpsDenominator: rate.denominator)
            let events = try EditExport.events(cut, sequences: sequences, conform: conform)
            XCTAssertEqual(events.count, 900)
            XCTAssertEqual(timeline.duration, grid.tick(900))
            for (index, e) in events.enumerated() {
                XCTAssertEqual(e.recordIn, index)
                XCTAssertEqual(e.recordOut, index + 1)
                XCTAssertEqual(timeline.spans[index].record, grid.tick(index)..<grid.tick(index + 1))
                if index % 2 == 1 {
                    XCTAssertEqual(e.dissolve, 1)
                    XCTAssertEqual(timeline.spans[index].dissolveTicks, grid.tick(index + 1) - grid.tick(index))
                    XCTAssertEqual(timeline.layers(at: grid.tick(index)).map(\.clip), [index - 1, index])
                }
            }
        }
    }

    func testSamplePhaseAndNonzeroFrameRange() throws {
        let rate = PictureRate(30_000, denominator: 1001)
        XCTAssertEqual((0...5).map(rate.sample), [0, 1602, 3203, 4805, 6406, 8008])
        var item = RenderJobItem(output: "take.mov")
        item.edit = "cut"
        item.pictureRate = rate
        item.frameRange = [2, 2]
        let plan = try item.plan()
        let schedule = plan.schedule(ticks: EditFrameGrid(rate).tick(7))
        let range = try plan.editFrameRange(totalFrames: schedule.frames)
        XCTAssertEqual(range, 1..<2)
        let slice = MovieTiming(schedule, frames: range)
        XCTAssertEqual(slice.samples, 1602..<3203)
        XCTAssertEqual(slice.duration, 1001 * 8)
        let next = MovieTiming(schedule, frames: 2..<7)
        let all = MovieTiming(schedule, frames: 1..<7)
        XCTAssertEqual(slice.samples.upperBound, next.samples.lowerBound)
        XCTAssertEqual(slice.samples.count + next.samples.count, all.samples.count)
        XCTAssertEqual(slice.duration + next.duration, all.duration)
        XCTAssertEqual(next.samples.upperBound, rate.sample(7))
        XCTAssertNotEqual(next.samples.upperBound, schedule.ticks * 800)
        let film = PictureRate(24_000, denominator: 1001)
        let one = MovieShutter(ticks: 3, fps: film.numerator, fpsDenominator: 1001, degrees: 0, frameAligned: true)
        XCTAssertEqual(one.frames, 1)
        XCTAssertEqual(MovieTiming(one, frames: 0..<1).samples, 0..<2002)
    }

    func testProjectedCueFallsInsideThePriorSimulationBuffer() throws {
        let film = PictureRate(24_000, denominator: 1001)
        let grid = EditFrameGrid(film)
        let tone = try AudioClip(sampleRate: 48_000, frames: Array(repeating: V2(repeating: 0.25), count: 8_000))
        // Frame one is tick three on the timeline, but begins 402 samples
        // into tick two. The next frame edge is at 4004, not at 3 + 3 ticks.
        let cue = EditAudioClip(audio: "voice", start: grid.tick(1), duration: grid.tick(1))
        var mix = [Float]()
        for tick in 0..<6 {
            var buffer = Array(repeating: Float.zero, count: 1600)
            EditAudioMixer.mix([cue], at: tick, editDuration: 12, rate: film, into: &buffer) { _ in tone }
            mix += buffer
        }
        let audible = stride(from: 0, to: mix.count, by: 2).filter { mix[$0] > 0 }.map { $0 / 2 }
        XCTAssertEqual(audible, Array(2002..<4004))
        let mixer = EditBusMixer(EditAudioMix())
        var routed = [Int]()
        for tick in 0..<6 {
            var buffer = Array(repeating: Float.zero, count: 1600)
            mixer.render([cue], at: tick, duration: 12, rate: film, into: &buffer) { _ in tone }
            for i in 0..<800 where buffer[i * 2] > 0 { routed.append(tick * 800 + i) }
        }
        XCTAssertEqual(routed, audible)
        XCTAssertEqual(grid.sample(at: 1), 800, "An off-grid sound remains on its tick")
    }

    func testShotUsesCadenceAtItsActualStart() {
        let clock = PictureRate(50), grid = EditFrameGrid(clock)
        let shot = grid.tick(2)..<grid.tick(8)
        XCTAssertEqual(shot.count, 8)
        let schedule = MovieShutter(ticks: shot.count, fps: 50, degrees: 0, frameAligned: true, origin: shot.lowerBound)
        XCTAssertEqual(schedule.frames, 6)
        for frame in 0..<6 {
            XCTAssertEqual(schedule[frame].first, grid.tick(frame + 2) - shot.lowerBound)
        }
        XCTAssertEqual(MovieTiming(schedule, frames: 0..<6).samples.count, 6 * 960)
    }

    func testJobInheritsTheDocumentAndValidatesFractionalExposure() throws {
        let scene = Game(terrain: false)
        try scene.setCutscene(try XCTUnwrap(sequences["film"]), named: "film")
        let film = PictureRate(24_000, denominator: 1001)
        var edit = Edit(clips: [EditClip(sequence: "film", start: 0, end: 3)])
        edit.pictureRate = film
        try scene.setEdit(edit, named: "minute")
        let bytes = Data(#"{"items":[{"output":"film.####.png","edit":"minute"}]}"#.utf8)
        let expanded = try RenderJob.decode(bytes).expandingShots { _ in scene }
        let plan = try XCTUnwrap(expanded.plans().first)
        XCTAssertEqual(plan.pictureRate, film)
        XCTAssertEqual(plan.frames(ticks: 3), 1)
        var item = plan.item
        item.shutter = 144_000.0 / 1001
        XCTAssertNoThrow(try item.plan())
        item.shutter = 143.8
        XCTAssertThrowsError(try item.plan())
        item.pictureRate = PictureRate(50)
        item.shutter = 300
        let override = try RenderJob(items: [item]).expandingShots { _ in scene }
        XCTAssertEqual(try override.plans()[0].pictureRate, PictureRate(50))
    }

    func testDropFrameSkipsOnlyLabels() throws {
        for multiplier in [1, 2] {
            let rate = PictureRate(30_000 * multiplier, denominator: 1001)
            let base = rate.nominal
            XCTAssertEqual(rate.timecode(base * 60 - 1), multiplier == 1 ? "00:00:59;29" : "00:00:59;59")
            XCTAssertEqual(rate.timecode(base * 60), multiplier == 1 ? "00:01:00;02" : "00:01:00;04")
            XCTAssertEqual(rate.timecode(17_982 * multiplier), "00:10:00;00")
            XCTAssertEqual(rate.timecode(107_892 * multiplier), "01:00:00;00")
            let grid = EditFrameGrid(rate)
            let edit = Edit(clips: [EditClip(sequence: "film", start: 0, end: grid.tick(1))],
                            fps: rate.numerator, fpsDenominator: rate.denominator)
            let conform = EditConform(title: "Drop", fps: rate.numerator, fpsDenominator: rate.denominator)
            let edl = try EditExport.edl(edit, sequences: sequences, conform: conform)
            XCTAssertTrue(edl.contains("FCM: DROP FRAME"))
            XCTAssertTrue(edl.contains("01:00:00;00 01:00:00;01"))
            let data = try EditExport.otio(edit, sequences: sequences, conform: conform)
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let origin = try XCTUnwrap(root["global_start_time"] as? [String: Any])
            XCTAssertEqual(origin["rate"] as? Double, rate.value)
            XCTAssertEqual(origin["value"] as? Double, Double(rate.hour))
        }
        XCTAssertEqual(PictureRate(24_000, denominator: 1001).timecode(1440), "00:01:00:00")
        XCTAssertEqual(PictureRate(50).timecode(2999), "00:00:59:49")
    }

    func testLegacyBytesAndExactRateValidation() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()
        for legacy in [#"{"clips":[{"sequence":"film"}]}"#, #"{"clips":[{"sequence":"film"}],"fps":24}"#,
                       #"{"clips":[{"sequence":"film"}],"fps":30,"handles":2}"#] {
            let bytes = Data(legacy.utf8)
            let edit = try decoder.decode(Edit.self, from: bytes)
            XCTAssertEqual(try encoder.encode(edit), bytes)
            XCTAssertEqual(edit.pictureRate.denominator, 1)
        }
        let job = Data(#"{"items":[{"fps":30,"output":"cut.mov"}]}"#.utf8)
        XCTAssertEqual(try encoder.encode(RenderJob.decode(job)), job)
        for rate in PictureRate.choices {
            var edit = Edit(clips: [EditClip(sequence: "film")])
            edit.pictureRate = rate
            let saved = try decoder.decode(Edit.self, from: encoder.encode(edit))
            XCTAssertEqual(saved.pictureRate, rate)
            var item = RenderJobItem(output: "cut.mov")
            item.pictureRate = rate
            XCTAssertEqual(try RenderJob.decode(encoder.encode(RenderJob(items: [item]))).plans()[0].pictureRate, rate)
        }
        for rate in [PictureRate(30_000), PictureRate(30, denominator: 1001), PictureRate(24_000, denominator: 0),
                     PictureRate(60_000, denominator: 1000), PictureRate(24, denominator: -1)] {
            var item = RenderJobItem(output: "bad.mov")
            item.pictureRate = rate
            XCTAssertThrowsError(try item.plan())
            var edit = Edit(clips: [EditClip(sequence: "film")])
            edit.pictureRate = rate
            XCTAssertThrowsError(try edit.timeline(sequences))
        }
    }

    #if os(macOS)
    @MainActor func testMovieTimestampsAndSoundForNonzeroRange() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Native movie export requires macOS 26") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scene = Game(terrain: false)
        try scene.setCutscene(try XCTUnwrap(sequences["film"]), named: "film")
        var cut = Edit(clips: [EditClip(sequence: "film", start: 0, end: 60)])
        let flat = FrameRenderer(name: "Cadence", indirect: false) { _, settings, _ in
            let w = settings.renderWidth, h = settings.renderHeight
            return HDRFrame(width: w, height: h, pixels: Array(repeating: V3(0.2, 0.3, 0.4), count: w * h))
        }
        for timed in [false, true] {
            let rate = PictureRate(timed ? 60_000 : 30_000, denominator: 1001)
            cut.pictureRate = rate
            try scene.setEdit(cut, named: "cut")
            var item = RenderJobItem(output: timed ? "timed.mov" : "edit.mov")
            item.pictureRate = rate
            item.edit = "cut"
            item.width = 64
            item.height = 36
            item.audio = true
            item.frameRange = [3, 9]
            if timed { item.subTick = .blend }
            let plan = try item.plan(), url = root.appendingPathComponent(item.output)
            if timed {
                let edit = try TimedEdit(plan, game: scene, base: root)
                try await AppleTimedMovie.export(edit, to: url, frames: flat)
            } else {
                let player = try EditPlayer(scene, edit: cut)
                let range = try plan.editClosedFrameRange(totalFrames: plan.frames(ticks: player.duration))
                try await AppleEditMovie.export(player, base: scene, to: url, frames: flat, settings: plan.settings,
                                                audio: true, frameRange: range)
            }
            let asset = AVURLAsset(url: url)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            let video = try XCTUnwrap(videoTracks.first), audio = try XCTUnwrap(audioTracks.first)
            let picture = try await video.load(.timeRange), sound = try await audio.load(.timeRange)
            let duration = Double(7 * 1001) / Double(rate.numerator)
            XCTAssertEqual(picture.duration.seconds, duration, accuracy: 1 / Double(MovieTiming.scale))
            XCTAssertEqual(sound.duration.seconds, Double(rate.sample(9) - rate.sample(2)) / 48_000, accuracy: 1 / 48_000.0)
            let reader = try AVAssetReader(asset: asset)
            // Validate presented frames. Compressed passthrough also returns
            // decoder preroll and postroll samples outside the displayed range.
            let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            reader.add(output)
            XCTAssertTrue(reader.startReading())
            var points = [CMTime]()
            while let sample = output.copyNextSampleBuffer() { points.append(CMSampleBufferGetPresentationTimeStamp(sample)) }
            XCTAssertEqual(points.count, 7)
            for (index, point) in points.sorted().enumerated() {
                XCTAssertEqual(CMTimeCompare(point, CMTime(value: Int64(index * 1001), timescale: Int32(rate.numerator))), 0)
            }
        }
    }
    #endif
}
