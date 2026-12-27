import Foundation
import XCTest
@testable import Meridian
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
import CoreGraphics
import CoreVideo
#endif

final class VideoFootageTests: XCTestCase {
    func testEncodedRampsAndHighlightsEnterTheSameLinearSpaceAsShots() {
        typealias Curve = VideoColor.Transfer
        XCTAssertEqual(Curve.sRGB.decode(0.5), 0.214041, accuracy: 1e-5)
        XCTAssertEqual(Curve.rec709.decode(0.5), 0.189465, accuracy: 1e-5)
        XCTAssertEqual(Curve.linear.decode(0.5), 0.5)
        XCTAssertEqual(Curve.pq.decode(0.58069), 1, accuracy: 0.001)
        XCTAssertEqual(Curve.pq.decode(0.751827), 1000 / 203, accuracy: 0.001)
        XCTAssertEqual(Curve.hlg.decode(0.75), 1, accuracy: 0.001)
        XCTAssertGreaterThan(Curve.hlg.decode(1), 3.7)
        for curve in [Curve.pq, .hlg, .sRGB, .rec709] {
            let ramp = (0...1023).map { curve.decode(Float($0) / 1023) }
            XCTAssertEqual(ramp.first, 0)
            XCTAssertTrue(zip(ramp, ramp.dropFirst()).allSatisfy { $0 < $1 }, curve.rawValue)
        }
        for transform in [DisplayTransform.pq, .hlg] {
            let input = V3(2.0, 0.16, 0.7)
            let signal = transform.encode(input)
            let curve: Curve = transform == .pq ? .pq : .hlg
            let c = VideoColor.Primaries.rec2020.rec709(V3(curve.decode(signal.x), curve.decode(signal.y), curve.decode(signal.z)))
            for channel in 0..<3 { XCTAssertEqual(c[channel], input[channel], accuracy: 0.001) }
        }
        let red = VideoColor.Primaries.rec2020.rec709(V3(1, 0, 0))
        XCTAssertGreaterThan(red.x, 1.6)
        XCTAssertLessThan(red.y, 0)
    }

    func testLegacyAssetCodingAndOfflineTimelineDoNotDependOnAppleReaders() throws {
        var movie = try JSONDecoder().decode(SceneAsset.self, from: Data(#"{"kind":"video","path":"take.mov"}"#.utf8))
        XCTAssertNil(movie.videoLink)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let info = VideoInfo(width: 1920, height: 1080, ticks: 120, fps: 24, hasAudio: true)
        var link = VideoLink(sourceSHA256: String(repeating: "a", count: 64), info: info)
        link.previewProxy = true
        link.proxySHA256 = "../other.mov"
        movie.videoLink = link
        let game = Game(terrain: false)
        XCTAssertThrowsError(try game.register(movie, as: "plate", assetRoot: root))
        link.proxySHA256 = String(repeating: "b", count: 64)
        movie.videoLink = link
        try game.register(movie, as: "plate", assetRoot: root)
        try game.setEdit(Edit(clips: [.init(video: "plate", start: 20, end: 72)]), named: "cut")
        let copy = Game(terrain: false)
        try copy.load(game.save(), assetRoot: root)
        XCTAssertEqual(copy.videos["plate"], info)
        XCTAssertEqual(try EditPlayer(copy, edit: "cut").duration, 52)
        XCTAssertEqual(copy.videoStatus("plate")?.source, .missing)
        XCTAssertEqual(copy.videoStatus("plate")?.proxy, .missing)
        XCTAssertThrowsError(try copy.assets.videos["plate"]?.file(forPreview: false, key: "plate"))
        try Data("a different source".utf8).write(to: root.appendingPathComponent("take.mov"))
        XCTAssertEqual(copy.videoStatus("plate")?.source, .changed)
        XCTAssertThrowsError(try copy.assets.videos["plate"]?.file(forPreview: true, key: "plate"))
    }

    #if canImport(AVFoundation)
    func testBigEndianDeepRampPreservesAdjacentTenBitStepsAndOrientation() throws {
        var made: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 4, 2, kCVPixelFormatType_64ARGB, nil, &made), kCVReturnSuccess)
        let buffer = try XCTUnwrap(made)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let row = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<2 {
            let p = base.advanced(by: y * row).assumingMemoryBound(to: UInt16.self)
            for x in 0..<4 {
                let code = y == 0 ? (720 + x) : (10 + x)
                p[x * 4] = 65535
                for i in 1...3 { p[x * 4 + i] = UInt16((code * 65535) / 1023).bigEndian }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let table = (0...65535).map { VideoColor.Transfer.pq.decode(Float($0) / 65535) }
        let rotate = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 2, ty: 0)
        let image = try VideoPictures.linearFrame(buffer, width: 2, height: 4, transform: rotate, primaries: .rec2020, table: table)
        for y in 0..<4 {
            XCTAssertLessThan(image.pixels[2 * y].x, 0.01)
            let bright = image.pixels[2 * y + 1]
            XCTAssertGreaterThan(bright.x, 2.5)
            XCTAssertEqual(bright.x, bright.y, accuracy: 0.0001)
            if y > 0 { XCTAssertGreaterThan(bright.x, image.pixels[2 * y - 1].x) }
        }
    }

    func testByteSDRUsesSRGBAndFiltersAfterLinearization() throws {
        var made: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 2, 1, kCVPixelFormatType_32BGRA, nil, &made), kCVReturnSuccess)
        let buffer = try XCTUnwrap(made)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        let raw = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        for (i, byte) in [0, 128, 255, 255, 255, 128, 0, 255].enumerated() { raw[i] = UInt8(byte) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let table = (0...255).map { VideoColor.Transfer.sRGB.decode(Float($0) / 255) }
        let frame = try VideoPictures.linearFrame(buffer, width: 1, height: 1, transform: .identity, primaries: .rec709, table: table)
        XCTAssertEqual(frame.pixels[0].x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(frame.pixels[0].y, 0.215861, accuracy: 1e-5)
        XCTAssertEqual(frame.pixels[0].z, 0.5, accuracy: 1e-6)
    }
    #endif

    #if os(macOS)
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Four different holds, with an empty leading edit and a portrait track matrix.
    @available(macOS 26, *)
    @MainActor private func writeHolds(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: AppleMovie.videoSettings(.h264, .filmic, 128, 72, PictureRate(30)))
        input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 72, ty: 0)
        let attributes = CVPixelBufferCreationAttributes(pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
                                                        size: CVImageSize(width: 128, height: 72))
        let stream = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(stream.pixelBufferPool)
        for (time, color) in [(30, [230, 16, 16]), (36, [16, 230, 16]), (54, [16, 16, 230]), (57, [230, 230, 16])] {
            var rgba = [UInt8](repeating: 255, count: 128 * 72 * 4)
            for i in stride(from: 0, to: rgba.count, by: 4) {
                for channel in 0...2 { rgba[i + channel] = UInt8(color[channel]) }
            }
            let pixels = try AppleMovie.pixelBuffer(pool, rgba: &rgba, width: 128, height: 72)
            try await stream.append(pixels, with: CMTime(value: Int64(time), timescale: 60))
        }
        writer.endSession(atSourceTime: CMTime(value: 72, timescale: 60))
        stream.finish()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? AppleMovie.Failure.incomplete }
    }

    @MainActor func testVariableHoldsNonzeroOriginAndScrubReuse() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Fixture encoding requires macOS 26") }
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("holds.mov")
        try await writeHolds(url)
        let source = try VideoFile(url)
        XCTAssertEqual(source.info.width, 72)
        XCTAssertEqual(source.info.height, 128)
        XCTAssertEqual(source.origin, 0.5, accuracy: 0.001)
        let player = try VideoPictures(asset: AVURLAsset(url: url), color: source.info.color)
        func rgb(_ tick: Double) throws -> V3 {
            try player.picture(tick: tick, width: 18, height: 32).pixels[50]
        }
        let initial = try rgb(0)
        XCTAssertGreaterThan(initial.x, 0.5)
        let starts = player.starts
        XCTAssertEqual(try rgb(5.9), initial)
        let green = try rgb(6)
        XCTAssertGreaterThan(green.y, 0.5)
        XCTAssertEqual(try rgb(23.99), green)
        XCTAssertGreaterThan(try rgb(24).z, 0.5)
        XCTAssertGreaterThan(try rgb(30).x, 0.5)
        XCTAssertEqual(player.starts, starts)
        XCTAssertEqual(try rgb(12), green)
        XCTAssertEqual(try rgb(2), initial)
        XCTAssertEqual(player.starts, starts + 2)
    }

    @MainActor func testTaggedTenBitHighlightsSurviveTheMovieReader() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Fixture encoding requires macOS 26") }
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = try RenderSettings(width: 128, height: 72)
        let frames = FrameRenderer(name: "HDR steps", indirect: false) { _, size, _ in
            let stops: [Float] = [0.05, 0.5, 1, 2]
            let colors = (0..<(size.renderWidth * size.renderHeight)).map { i in
                V3(repeating: stops[(i % size.renderWidth) * 4 / size.renderWidth])
            }
            return HDRFrame(width: size.renderWidth, height: size.renderHeight, pixels: colors)
        }
        for transform in [DisplayTransform.pq, .hlg] {
            let url = root.appendingPathComponent(transform.rawValue + ".mov")
            try await AppleMovie.export(Game(terrain: false), to: url, frames: frames, settings: settings,
                                        ticks: 6, hud: false, audio: false, codec: .prores422HQ, transform: transform)
            let file = try VideoFile(url)
            XCTAssertEqual(file.info.color?.transfer, transform == .pq ? .pq : .hlg)
            XCTAssertEqual(file.info.color?.primaries, .rec2020)
            let reader = try VideoPictures(asset: AVURLAsset(url: url), color: file.info.color)
            let frame = try reader.picture(tick: 0, width: 128, height: 72)
            for (i, level) in [Float(0.05), 0.5, 1, 2].enumerated() {
                let pixel = frame.pixels[36 * 128 + 16 + i * 32]
                XCTAssertEqual(pixel.x, level, accuracy: max(0.015, level * 0.06), transform.rawValue)
                XCTAssertEqual(pixel.z, pixel.x, accuracy: 0.04)
            }
        }
    }

    @MainActor func testProxyIdentityOfflineReopenAndOriginalOnlyFinal() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Fixture encoding requires macOS 26") }
        let root = try directory()
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        let source = root.appendingPathComponent("take.mov")
        let other = root.appendingPathComponent("different.mov")
        let settings = try RenderSettings(width: 192, height: 108)
        let frames = FrameRenderer(name: "two halves", indirect: false) { _, size, _ in
            let count = size.renderWidth * size.renderHeight
            let pixels = (0..<count).map { $0 % size.renderWidth < size.renderWidth / 2 ? V3(1, 0, 0) : V3(0, 0, 1) }
            return HDRFrame(width: size.renderWidth, height: size.renderHeight, pixels: pixels)
        }
        let sourceGame = Game(terrain: false)
        try await AppleMovie.export(sourceGame, to: source, frames: frames, settings: settings, ticks: 24, hud: false, audio: true)
        try await AppleMovie.export(sourceGame, to: other, frames: frames, settings: settings, ticks: 10, hud: false, audio: true)
        let linked = try SceneAsset.video(path: "take.mov", root: root)
        let ready = try await linked.makingVideoProxy(root: root, maximumDimension: 96)
        let game = Game(terrain: false)
        try game.register(ready, as: "lead", assetRoot: root)
        let cut = Edit(clips: [EditClip(video: "lead", start: 0, end: 24)])
        try game.setEdit(cut, named: "dialogue")
        let status = try XCTUnwrap(game.videoStatus("lead"))
        XCTAssertTrue(status.usesProxy)
        XCTAssertEqual(status.proxyInfo?.width, 96)
        XCTAssertEqual(status.proxyInfo?.hasAudio, true)
        let media = try XCTUnwrap(game.assets.videos["lead"])
        let cache = try media.file(forPreview: true, key: "lead").url
        XCTAssertNotEqual(cache, source)
        XCTAssertEqual(try media.file(forPreview: false, key: "lead").url, source)
        let saved = try game.save()
        let player = try EditPlayer(game, edit: "dialogue")
        func picture(_ player: EditPlayer) throws -> HDRFrame { try player.picture(frames, settings: settings, display: false) }
        let online = try picture(player)
        let thumb = try player.withVideoPreviews { try picture(player) }
        XCTAssertGreaterThan(thumb.pixels[24].x, thumb.pixels[24].z)
        XCTAssertEqual(try picture(player).pixels, online.pixels, "Preview selection cannot leak into exports.")
        let copied = root.appendingPathComponent("copy", isDirectory: true)
        try SceneAsset.copy(from: source, to: copied.appendingPathComponent(ready.path))
        game.relocateCopiedVideos(to: copied)
        XCTAssertEqual(game.videoStatus("lead")?.source, .online)
        XCTAssertEqual(game.videoStatus("lead")?.proxy, .missing)
        let scene = root.appendingPathComponent("offline.json")
        try saved.write(to: scene)
        try files.moveItem(at: source, to: root.appendingPathComponent("found.mov"))
        XCTAssertThrowsError(try picture(player))
        let relocated = try EditPlayer(game, edit: "dialogue")
        XCTAssertEqual(try relocated.withVideoPreviews { try picture(relocated) }.pixels, online.pixels)
        XCTAssertEqual(try picture(relocated).pixels, online.pixels)
        let offline = Game(terrain: false)
        XCTAssertEqual(try offline.openScene(at: scene).standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertEqual(offline.videoStatus("lead")?.source, .missing)
        XCTAssertTrue(try XCTUnwrap(offline.videoStatus("lead")).usesProxy)
        try files.copyItem(at: other, to: source)
        XCTAssertEqual(offline.videoStatus("lead")?.source, .changed)
        XCTAssertEqual(offline.videoStatus("lead")?.proxy, .stale)
        let replaced = Game(terrain: false)
        try replaced.load(saved, assetRoot: root)
        XCTAssertEqual(replaced.videoStatus("lead")?.source, .changed)
        XCTAssertFalse(try XCTUnwrap(replaced.videoStatus("lead")).usesProxy)
        try files.removeItem(at: source)
        let reopened = try EditPlayer(offline, edit: "dialogue")
        XCTAssertEqual(try reopened.withVideoPreviews { try picture(reopened) }.pixels, thumb.pixels)
        XCTAssertEqual(try reopened.withVideoPreviews { try reopened.sound() }.count, 1600)
        XCTAssertThrowsError(try picture(reopened)) { XCTAssertTrue(String(describing: $0).contains("original")) }
        XCTAssertThrowsError(try reopened.sound())
        var job = RenderJobItem(output: "final.####.exr")
        job.edit = "dialogue"
        job.width = 192
        job.height = 108
        job.renderer = .software
        let plan = try job.plan()
        XCTAssertThrowsError(try offline.renderAssetKey(plan, base: root))
        let timed = try TimedEdit(plan, game: offline, base: root)
        XCTAssertThrowsError(try timed.frame(0, renderer: frames, settings: settings, display: false))
        XCTAssertThrowsError(try offline.relinkVideo("lead", to: "different.mov", root: root))
        XCTAssertThrowsError(try offline.relinkVideo("lead", to: "different.mov", root: root, allowReplacement: true))
        XCTAssertEqual(offline.meridianAssets["lead"], ready, "A shorter replacement cannot invalidate a trim.")
        try offline.relinkVideo("lead", to: "found.mov", root: root)
        XCTAssertEqual(offline.videoStatus("lead")?.source, .online)
        XCTAssertEqual(offline.videoStatus("lead")?.proxy, .ready)
        XCTAssertEqual(offline.edits["dialogue"], cut)
        XCTAssertEqual(try picture(EditPlayer(offline, edit: "dialogue")).pixels, online.pixels)
        let relinked = try XCTUnwrap(offline.meridianAssets["lead"])
        try offline.register(relinked.previewingVideoProxy(false), as: "lead", assetRoot: root)
        XCTAssertFalse(try XCTUnwrap(offline.videoStatus("lead")).usesProxy)
        try Data("incomplete".utf8).write(to: cache, options: .atomic)
        XCTAssertEqual(offline.videoStatus("lead")?.proxy, .stale)
        try files.removeItem(at: cache)
        XCTAssertEqual(offline.videoStatus("lead")?.proxy, .missing)
        XCTAssertEqual(try picture(EditPlayer(offline, edit: "dialogue")).pixels, online.pixels)
    }
    #endif
}
