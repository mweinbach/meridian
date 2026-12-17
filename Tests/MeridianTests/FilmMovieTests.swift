#if os(macOS)
import AVFoundation
import Metal
import XCTest
@testable import Meridian

final class FilmMovieTests: XCTestCase {
    func testMetalPathSeedsRepeatAndDecorrelate() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
              device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 else {
            throw XCTSkip("No ray-tracing Metal device")
        }
        let renderer = try MetalRayRenderer()
        let vertices = [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)].map {
            Vertex(position: V3($0.x, $0.y, 0), normal: V3(0, 0, 1), uv: ($0 + 1) * 0.5)
        }
        let wall = Draw(mesh: Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3]), material: Material(roughness: 0.6),
                        offset: V3(0, 0, -3), scale: V3(repeating: 3))
        let scene = RenderScene(camera: Camera(), draws: [wall])
        let settings = try RenderSettings(width: 24, height: 16)
        func render(_ seed: UInt32) throws -> [V3] {
            try renderer.render(scene, settings: settings, samples: 2, bounces: 2, seed: seed).pixels
        }
        let still = try renderer.render(scene, settings: settings, samples: 2, bounces: 2).pixels
        XCTAssertEqual(try render(0), still)
        let seeded = try render(9)
        XCTAssertEqual(try render(9), seeded, "accumulation restarts on every call")
        XCTAssertNotEqual(seeded, still)
        XCTAssertNotEqual(try render(10), seeded)
    }

    @MainActor func testDeepCodecsCarryHDRTagsAndPictures() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Movie encoding requires macOS 26") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "actor", position: D3(-1, 0, -4), velocity: D3(1, 0, 0)))
        let frames = try FrameRenderer.portable(.cpuPath, samples: 1, bounces: 1)
        let settings = try RenderSettings(width: 64, height: 36)
        let cases: [(String, MovieCodec, DisplayTransform, String, String, String)] = [
            ("pq.mp4", .hevc10, .pq, AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunction_SMPTE_ST_2084_PQ, "x265"),
            ("hlg.mov", .prores4444, .hlg, AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunction_ITU_R_2100_HLG, "ap4h"),
            ("sdr.mov", .prores422HQ, .filmicRec709, AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunction_ITU_R_709_2, "apch"),
        ]
        let before = try game.save()
        for (name, codec, transform, primaries, transfer, fourCC) in cases {
            let url = root.appendingPathComponent(name)
            var calls = [Int]()
            let report = try await AppleMovie.export(game, to: url, frames: frames, settings: settings, ticks: 30, fps: 24,
                                                     shutter: 180, hud: false, audio: false, codec: codec,
                                                     transform: transform, progress: { frame, _ in calls.append(frame) })
            XCTAssertEqual(report.frames, 12)
            XCTAssertEqual(report.integratedFrames, 12)
            XCTAssertEqual(calls.count, 12)
            let movie = AVURLAsset(url: url)
            let tracks = try await movie.loadTracks(withMediaType: .video)
            let track = try XCTUnwrap(tracks.first)
            let formats = try await track.load(.formatDescriptions)
            let format = try XCTUnwrap(formats.first)
            let tags = try XCTUnwrap(CMFormatDescriptionGetExtensions(format) as? [String: Any])
            XCTAssertEqual(tags[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String, primaries, name)
            XCTAssertEqual(tags[kCMFormatDescriptionExtension_TransferFunction as String] as? String, transfer, name)
            let subtype = CMFormatDescriptionGetMediaSubType(format)
            let code = String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: subtype >> $0) }, encoding: .ascii)
            XCTAssertEqual(code, fourCC == "x265" ? "hvc1" : fourCC, name)
            let duration = try await movie.load(.duration)
            XCTAssertEqual(duration.seconds, 0.5, accuracy: 0.001)
            let generator = AVAssetImageGenerator(asset: movie)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let image = try await generator.image(at: CMTime(value: 6, timescale: 24)).image
            let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 256,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 36))
            let pixels = UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: 64 * 36 * 4)
            let mean = Double(pixels.enumerated().filter { $0.offset % 4 != 3 }.reduce(0) { $0 + Int($1.element) }) / Double(64 * 36 * 3)
            XCTAssertGreaterThan(mean, 10, "\(name) decodes to a visible picture")
        }
        XCTAssertEqual(try game.save(), before)
    }
}
#endif
