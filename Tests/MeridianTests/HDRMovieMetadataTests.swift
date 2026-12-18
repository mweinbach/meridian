import Foundation
import XCTest
@testable import Meridian
#if os(macOS)
import AVFoundation
#endif

final class HDRMovieMetadataTests: XCTestCase {
    private let display = MasteringDisplay(chromaticities: MasteringPrimaries.p3D65.chromaticities, minLuminance: 0.005, maxLuminance: 1000)

    func testPayloadsMatchTheSEILayouts() throws {
        // Green, blue, red and white in steps of 0.00002, then peak and black in steps of 0.0001 cd/m², big-endian.
        let words = [13250, 34500, 7500, 3000, 34000, 16000, 15635, 16450].flatMap { [UInt8($0 >> 8), UInt8($0 & 0xff)] }
        XCTAssertEqual(display.payload, words + [0x00, 0x98, 0x96, 0x80] + [0, 0, 0, 50])
        XCTAssertEqual(MasteringDisplay(payload: display.payload), display)
        XCTAssertNil(MasteringDisplay(payload: [1, 2, 3]))
        let light = ContentLight(maxCLL: 1000, maxFALL: 258)
        XCTAssertEqual(light.payload, [0x03, 0xe8, 0x01, 0x02])
        XCTAssertEqual(ContentLight(payload: light.payload), light)
        XCTAssertEqual(MasteringPrimaries.rec2020.chromaticities.prefix(2), [0.708, 0.292])
        XCTAssertTrue(MasteringPrimaries.allCases.allSatisfy { $0.chromaticities.suffix(2) == [0.3127, 0.3290] }, "named gamuts are D65")
    }

    func testTheMeterReadsLightLevelsFromEncodedCodes() {
        func frame(_ transform: DisplayTransform, _ colors: [V3]) -> [UInt16] {
            colors.flatMap { c -> [UInt16] in
                let signal = transform.encode(c)
                return [signal.x, signal.y, signal.z].map(DisplayTransform.code)
            }
        }
        // Scene white is 203 cd/m² under both transforms; PQ is absolute, HLG is read on the 1000 cd/m² reference display.
        for transform in [DisplayTransform.pq, .hlg] {
            let meter = LightMeter(transform)
            meter.add(frame(transform, [V3(1, 1, 1), V3(0, 0, 0), V3(0, 0, 0), V3(0, 0, 0)]))
            XCTAssertEqual(Double(meter.light.maxCLL), 203, accuracy: 1.5, "\(transform)")
            XCTAssertEqual(Double(meter.light.maxFALL), 203 / 4, accuracy: 1.5, "\(transform)")
            // Levels are maxima over frames: a darker frame changes nothing, a brighter one raises both.
            meter.add(frame(transform, [V3(0.2, 0.2, 0.2), V3(0.2, 0.2, 0.2), V3(0, 0, 0), V3(0, 0, 0)]))
            XCTAssertEqual(Double(meter.light.maxCLL), 203, accuracy: 1.5)
            XCTAssertEqual(Double(meter.light.maxFALL), 203 / 4, accuracy: 1.5)
            meter.add(frame(transform, [V3](repeating: V3(100, 100, 100), count: 4)))
            // Highlights roll off toward the 1000 cd/m² peak and never pass it.
            XCTAssertEqual(Double(meter.light.maxCLL), 1000, accuracy: 2, "\(transform)")
            XCTAssertEqual(meter.light.maxFALL, meter.light.maxCLL)
        }
        // The brightest component counts, not luminance: saturated red reads as its red level.
        let red = LightMeter(.pq)
        red.add([DisplayTransform.code(DisplayTransform.pq(500.0 / 10000)), 0, 0])
        XCTAssertEqual(Double(red.light.maxCLL), 500, accuracy: 1)
        XCTAssertEqual(LightMeter.pqNits(DisplayTransform.pq(0.01)), 100, accuracy: 0.01)
        XCTAssertEqual(LightMeter.hlgScene(DisplayTransform.hlg(0.26496)), 0.26496, accuracy: 1e-5)
        XCTAssertEqual(LightMeter(.hlg).light, ContentLight(maxCLL: 0, maxFALL: 0))
        // Full HLG signal is the reference display's peak, not a level above it.
        let full = LightMeter(.hlg)
        full.add([65535, 65535, 65535])
        XCTAssertEqual(full.light, ContentLight(maxCLL: 1000, maxFALL: 1000))
    }

    func testJobsValidateHDRMetadataAndOmitItWhenUnused() throws {
        var item = RenderJobItem(output: "m.mov")
        (item.codec, item.transform) = (.prores422HQ, .pq)
        XCTAssertNil(try item.plan().hdr)
        (item.masteringPrimaries, item.masteringLuminance, item.maxCLL, item.maxFALL) = (.p3D65, [0.005, 1000], 800, 120)
        XCTAssertEqual(try item.plan().hdr, MovieHDR(mastering: display, light: ContentLight(maxCLL: 800, maxFALL: 120)))
        (item.maxCLL, item.maxFALL, item.measureLightLevel) = (nil, nil, true)
        XCTAssertEqual(try item.plan().hdr, MovieHDR(mastering: display, measure: true))
        (item.masteringPrimaries, item.masteringChromaticities) = (nil, MasteringPrimaries.rec2020.chromaticities)
        XCTAssertEqual(try item.plan().hdr?.mastering?.chromaticities, MasteringPrimaries.rec2020.chromaticities)

        func rejected(_ change: (inout RenderJobItem) -> Void, _ words: String, line: UInt = #line) {
            var bad = RenderJobItem(output: "m.mov")
            (bad.codec, bad.transform, bad.masteringPrimaries, bad.masteringLuminance) = (.hevc10, .hlg, .rec2020, [0, 600])
            XCTAssertNoThrow(try bad.plan(), line: line)
            change(&bad)
            XCTAssertThrowsError(try bad.plan(), line: line) {
                XCTAssertEqual(($0 as? RenderJobError)?.message.contains(words), true, "\($0)", line: line)
            }
        }
        rejected({ $0.transform = .filmic; $0.codec = .h264 }, "pq or hlg")
        rejected({ $0.transform = nil }, "pq or hlg")
        rejected({ $0.output = "f.####.exr"; $0.transform = nil; $0.codec = nil }, "movie")
        rejected({ $0.masteringChromaticities = MasteringPrimaries.p3D65.chromaticities }, "not both")
        rejected({ $0.masteringLuminance = nil }, "masteringLuminance")
        rejected({ $0.masteringPrimaries = nil }, "masteringLuminance")
        rejected({ $0.masteringLuminance = [600, 600] }, "black < peak")
        rejected({ $0.masteringLuminance = [0, 20000] }, "10000")
        rejected({ $0.masteringPrimaries = nil; $0.masteringChromaticities = [0.7, 0.3, 0.2] }, "eight numbers")
        rejected({ $0.masteringPrimaries = nil; $0.masteringChromaticities = [0.7, 0.3, 0.2, 0.7, 0.1, 0.05, 0.31, 1.2] }, "eight numbers")
        rejected({ $0.maxCLL = 400 }, "come together")
        rejected({ $0.maxCLL = 100; $0.maxFALL = 400 }, "maxFALL 1...maxCLL")
        rejected({ $0.maxCLL = 70000; $0.maxFALL = 400 }, "65535")
        rejected({ $0.maxCLL = 400; $0.maxFALL = 100; $0.measureLightLevel = true }, "omit them")

        let json = #"{"output":"m.mov","codec":"hevc10","transform":"pq","masteringPrimaries":"p3D65","masteringLuminance":[0.005,1000],"measureLightLevel":true}"#
        XCTAssertEqual(try JSONDecoder().decode(RenderJobItem.self, from: Data(json.utf8)).plan().hdr, MovieHDR(mastering: display, measure: true))
        let plain = String(decoding: try JSONEncoder().encode(RenderJobItem(output: "m.mov")), as: UTF8.self)
        XCTAssertFalse(plain.contains("mastering") || plain.contains("max") || plain.contains("measure"))
    }

    #if os(macOS)
    /// Stated values go through the encoder, measured ones through the finished file's header;
    /// both must be in the video track's format description, whatever the codec, file type or soundtrack.
    @MainActor func testMoviesCarryStatedAndMeasuredMetadataInTheirFormatDescription() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie encoding requires macOS 26") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "actor", position: D3(-1, 0, -4), velocity: D3(1, 0, 0)))
        let frames = try FrameRenderer.portable(.cpuPath, samples: 1, bounces: 1)
        let settings = try RenderSettings(width: 64, height: 36)
        let stated = MovieHDR(mastering: display, light: ContentLight(maxCLL: 800, maxFALL: 120))
        let measured = MovieHDR(mastering: display, measure: true)
        var levels = [DisplayTransform: ContentLight]()
        let cases: [(String, MovieCodec, DisplayTransform, Bool, MovieHDR?)] = [
            ("a.mp4", .hevc10, .pq, true, stated), ("b.mp4", .hevc10, .pq, true, measured), ("c.mov", .hevc10, .hlg, false, measured),
            ("d.mov", .prores422HQ, .pq, false, stated), ("e.mov", .prores422HQ, .pq, true, measured),
            ("f.mov", .prores4444, .hlg, true, stated), ("g.mov", .prores4444, .hlg, false, MovieHDR(measure: true)),
            ("h.mp4", .hevc10, .pq, false, nil), ("i.mov", .prores4444, .pq, false, MovieHDR(light: ContentLight(maxCLL: 400, maxFALL: 90)))
        ]
        for (name, codec, transform, audio, hdr) in cases {
            let url = root.appendingPathComponent(name)
            let report = try await AppleMovie.export(game, to: url, frames: frames, settings: settings, ticks: 30, fps: 24,
                                                     hud: false, audio: audio, codec: codec, transform: transform, hdr: hdr)
            let back = try await AppleMovie.hdr(of: url)
            XCTAssertEqual(back.mastering, hdr?.mastering, name)
            if hdr?.measure == true {
                let light = try XCTUnwrap(report.light, name)
                XCTAssertEqual(back.light, light, name)
                XCTAssertTrue((1...1000).contains(light.maxCLL) && (1...light.maxCLL).contains(light.maxFALL), "\(name) \(light)")
                // The same pictures measure the same under every codec.
                XCTAssertEqual(levels[transform] ?? light, light, name)
                levels[transform] = light
            } else {
                XCTAssertNil(report.light)
                XCTAssertEqual(back.light, hdr?.light, name)
            }
            // The rewritten header still describes a playable movie: every frame, the soundtrack and the colour tags.
            let movie = AVURLAsset(url: url)
            let tracks = try await movie.loadTracks(withMediaType: .video)
            let video = try XCTUnwrap(tracks.first)
            let formats = try await video.load(.formatDescriptions)
            let format = try XCTUnwrap(formats.first)
            let tags = try XCTUnwrap(CMFormatDescriptionGetExtensions(format) as? [String: Any])
            XCTAssertEqual(tags[kCMFormatDescriptionExtension_TransferFunction as String] as? String,
                           transform == .pq ? AVVideoTransferFunction_SMPTE_ST_2084_PQ : AVVideoTransferFunction_ITU_R_2100_HLG, name)
            let sound = try await movie.loadTracks(withMediaType: .audio)
            XCTAssertEqual(sound.count, audio ? 1 : 0, name)
            let duration = try await movie.load(.duration)
            XCTAssertEqual(duration.seconds, 0.5, accuracy: 0.001, name)
            let reader = try AVAssetReader(asset: movie)
            let output = AVAssetReaderTrackOutput(track: video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64ARGB])
            reader.add(output)
            XCTAssertTrue(reader.startReading(), name)
            var decoded = 0
            let check = LightMeter(transform)
            while let sample = output.copyNextSampleBuffer() {
                decoded += 1
                check.add(try codes(XCTUnwrap(CMSampleBufferGetImageBuffer(sample))))
            }
            XCTAssertEqual(decoded, 12, name)
            XCTAssertEqual(reader.status, .completed, name)
            // Measuring the decoded pictures again gives the reported levels, within what a lossy codec moves.
            // HEVC at 64 x 36 rounds off the peak of a small bright cloud by up to about a tenth; ProRes barely moves it.
            if let light = report.light {
                let hevc = codec == .hevc10
                XCTAssertEqual(Double(check.light.maxFALL), Double(light.maxFALL),
                               accuracy: hevc ? max(3, 0.05 * Double(light.maxFALL)) : 3, name)
                XCTAssertEqual(Double(check.light.maxCLL), Double(light.maxCLL), accuracy: (hevc ? 0.1 : 0.06) * Double(light.maxCLL), name)
            }
        }
        // A brighter grade measures brighter.
        let bright = root.appendingPathComponent("bright.mov")
        let raised = try RenderSettings(width: 64, height: 36, exposure: 3)
        let report = try await AppleMovie.export(game, to: bright, frames: frames, settings: raised, ticks: 6, fps: 24, hud: false,
                                                 audio: false, codec: .prores422HQ, transform: .pq, hdr: MovieHDR(measure: true))
        XCTAssertGreaterThan(try XCTUnwrap(report.light).maxFALL, try XCTUnwrap(levels[.pq]).maxFALL)
        // SDR has no such metadata.
        do {
            _ = try await AppleMovie.export(game, to: root.appendingPathComponent("sdr.mp4"), frames: frames, settings: settings,
                                            ticks: 6, hud: false, audio: false, hdr: stated)
            XCTFail("an SDR movie accepted HDR metadata")
        } catch { XCTAssertEqual(error as? AppleMovie.Failure, .invalidSettings) }
    }

    /// Full-range RGB codes of a decoded 64ARGB frame (big-endian 16-bit samples).
    private func codes(_ buffer: CVPixelBuffer) -> [UInt16] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let (width, height, stride) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), CVPixelBufferGetBytesPerRow(buffer))
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        var rgb = [UInt16]()
        rgb.reserveCapacity(width * height * 3)
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt16.self)
            for x in 0..<width { for c in 1...3 { rgb.append(UInt16(bigEndian: row[x * 4 + c])) } }
        }
        return rgb
    }

    /// Timed movies (exact frame times, shutter samples) take the metadata from the job item.
    @MainActor func testTimedMovieJobsMeasureAndReportLightLevels() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie encoding requires macOS 26") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "actor", position: D3(-1, 0, -4), velocity: D3(1, 0, 0)))
        var item = RenderJobItem(output: "timed.mov")
        (item.width, item.height, item.fps, item.ticks, item.shutter, item.shutterSamples) = (64, 36, 24, 12, 180, 2)
        (item.renderer, item.samples, item.bounces, item.audio) = (.cpuPath, 1, 1, false)
        (item.codec, item.transform, item.masteringPrimaries, item.masteringLuminance) = (.prores422HQ, .pq, .rec2020, [0.0001, 4000])
        item.measureLightLevel = true
        let plan = try item.plan()
        XCTAssertTrue(plan.timed)
        let url = root.appendingPathComponent("timed.mov")
        let report = try await AppleTimedMovie.export(plan, game: try game.fork(), ticks: 12, base: root, to: url,
                                                      frames: FrameRenderer.portable(plan))
        let back = try await AppleMovie.hdr(of: url)
        XCTAssertEqual(back.mastering, MasteringDisplay(chromaticities: MasteringPrimaries.rec2020.chromaticities,
                                                        minLuminance: 0.0001, maxLuminance: 4000))
        XCTAssertEqual(back.light, try XCTUnwrap(report.light))
        XCTAssertGreaterThan(try XCTUnwrap(back.light).maxCLL, 0)
    }
    #endif
}
