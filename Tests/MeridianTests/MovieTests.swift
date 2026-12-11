#if os(macOS)
import AVFoundation
import Metal
import XCTest
@testable import Meridian

final class MovieTests: XCTestCase {
    @MainActor func testSynchronizedExportPreservesSimulationAndAbortedTake() async throws {
        guard #available(macOS 26, *), MTLCreateSystemDefaultDevice() != nil else {
            throw XCTSkip("Movie encoding requires macOS 26 and a Metal device")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("shot.mp4")
        let game = Game(terrain: false)
        let clip = try AudioClip(sampleRate: 24000, frames: (0..<240).map { i in V2(repeating: 0.2 * sinf(Float(i) * .pi / 12)) })
        game.register(sound: clip, as: "tone")
        try game.upsert(Entity(id: "actor", position: D3(-1, 0, -4), velocity: D3(1, 0, 0),
                               audio: SoundEmitter(clip: "tone")))
        let renderer = try AppleRenderer()
        let settings = try RenderSettings(width: 160, height: 90)
        let before = try game.save()
        try await AppleMovie.export(game, to: url, renderer: renderer, settings: settings, ticks: 180, fps: 24, hud: false)
        let movie = AVURLAsset(url: url)
        let video = try await movie.loadTracks(withMediaType: .video)
        let audio = try await movie.loadTracks(withMediaType: .audio)
        XCTAssertEqual(video.count, 1)
        XCTAssertEqual(audio.count, 1)
        let formats = try await XCTUnwrap(video.first).load(.formatDescriptions)
        let format = try XCTUnwrap(formats.first)
        let properties = try XCTUnwrap(CMFormatDescriptionGetExtensions(format) as? [String:Any])
        XCTAssertEqual(properties[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String,
                       AVVideoColorPrimaries_ITU_R_709_2)
        XCTAssertEqual(properties[kCMFormatDescriptionExtension_TransferFunction as String] as? String,
                       AVVideoTransferFunction_IEC_sRGB)
        XCTAssertEqual(properties[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String,
                       AVVideoYCbCrMatrix_ITU_R_709_2)
        let duration = try await movie.load(.duration)
        XCTAssertEqual(duration.seconds, 3, accuracy: 0.001)
        let v = try await XCTUnwrap(video.first).load(.timeRange)
        let a = try await XCTUnwrap(audio.first).load(.timeRange)
        XCTAssertEqual(v.duration.seconds, a.duration.seconds, accuracy: 1.0 / 48000)
        let data = try Data(contentsOf: url)
        enum Cancel: Error { case stop }
        do {
            try await AppleMovie.export(game, to: url, renderer: renderer, settings: settings, ticks: 60) { tick, _ in
                if tick == 4 { throw Cancel.stop }
                return Input()
            }
            XCTFail("The injected failure should abort the take")
        } catch Cancel.stop {}
        XCTAssertEqual(data, try Data(contentsOf: url))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["shot.mp4"])
        XCTAssertEqual(try game.save(), before)
    }
}
#endif
