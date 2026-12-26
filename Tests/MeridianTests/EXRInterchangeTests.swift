import Foundation
import XCTest
@testable import Meridian

final class EXRInterchangeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func write(_ parts: [EXRPart], _ name: String = "frame") throws -> Data {
        let url = root.appendingPathComponent(name + ".exr")
        try OpenEXR.write(parts, to: url)
        return try Data(contentsOf: url)
    }

    private func flat() -> ImageLayers {
        var image = ImageLayers(width: 3, height: 3)
        image.set("fog.R", (0...8).map { Float($0) * 0.25 })
        image.set("Z", (0...8).map { Float($0) * 0.000123 })
        image.half = ["fog.R"]
        image.attributes["shot"] = "left eye"
        return image
    }

    private func deep(_ tiles: EXRTileSize? = nil, compression: EXRCompression = .none) throws -> EXRPart {
        try EXRPart(width: 3, height: 3, sampleCounts: [2, 0, 1, 0, 1, 2, 0, 0, 0],
                    channels: ["A": [0, 0.25, 0.5, 1, 1.25, 1.5], "Z": [0, 1, 20, 40, 50, 51]],
                    half: ["A"], name: "volume", tiles: tiles, compression: compression)
    }

    func testTiledEdgesAndLayerNamesForEveryAvailableCodec() throws {
        let source = flat(), tile = EXRTileSize(width: 2, height: 2)
        for codec in EXRCompression.allCases where codec.isAvailable {
            let file = try write([EXRPart(source, tiles: tile, compression: codec)])
            XCTAssertEqual(file[5] & 2, 2)
            let tiled = try XCTUnwrap(OpenEXR.read(file).first)
            XCTAssertEqual(tiled.tiles, tile)
            XCTAssertEqual(tiled.half, source.half)
            XCTAssertNil(tiled.sampleCounts)
            XCTAssertEqual(tiled.compression, codec)
            let result = try ImageLayers(exr: file)
            XCTAssertEqual(result.attributes, source.attributes)
            XCTAssertEqual(result.channels, source.channels)
            XCTAssertThrowsError(try OpenEXR.read(Data(file.dropLast())))
        }
    }

    func testMixedPartsRetainNamesChannelsStorageAndIndependentMetadata() throws {
        let tile = EXRTileSize(width: 2, height: 2)
        var second = flat()
        second.set("Z", [Float](repeating: -1, count: 9))
        second.attributes["shot"] = "right eye"
        let data = try write([EXRPart(flat(), name: "left"), EXRPart(second, name: "right", tiles: tile),
                              try deep(tile, compression: .rle)])
        XCTAssertEqual(data[5] & 0x1a, 0x18)
        XCTAssertThrowsError(try ImageLayers(exr: data))
        let parts = try OpenEXR.read(data)
        XCTAssertEqual(parts.compactMap(\.name), ["left", "right", "volume"])
        let left = try XCTUnwrap(parts.first), right = try XCTUnwrap(parts.first { $0.name == "right" })
        XCTAssertNil(left.tiles)
        XCTAssertEqual(right.tiles, tile)
        XCTAssertEqual(left.channels, flat().channels)
        XCTAssertEqual(try right.imageLayers().channels, second.channels)
        XCTAssertEqual(right.attributes, second.attributes)
        XCTAssertEqual(left.attributes["shot"], "left eye")
        XCTAssertEqual(parts.last?.sampleCounts, try deep().sampleCounts)
        XCTAssertEqual(parts.last?.channels, try deep().channels)
        XCTAssertThrowsError(try parts.last?.imageLayers())
        XCTAssertEqual(try write(parts), data, "stable part order and byte layout")
        let url = root.appendingPathComponent("frame.exr")
        XCTAssertTrue(FrameFile.isComplete(url))
        try data.dropLast().write(to: url)
        XCTAssertFalse(FrameFile.isComplete(url))
    }

    /// Known 3x3 fixture from OpenEXR 3.5.2 DeepTiledOutputFile. Keep the
    /// reference payloads literally, independent of Meridian's EXR writer and
    /// predictor. The last two tiles have no samples and the last is 1x1.
    func testReferenceDeepTileCountsAndSamples() throws {
        func le(_ value: Int) -> [UInt8] {
            (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
        }
        func field(_ name: String, _ type: String, _ value: [UInt8]) -> [UInt8] {
            Array((name + "\0" + type + "\0").utf8) + le(value.count) + value
        }
        var bytes: [UInt8] = [0x76, 0x2f, 0x31, 1, 2, 8, 0, 0]
        let channel = le(0) + le(1) + le(1)
        let alpha = [UInt8(65), 0] + le(1) + channel, depth = [UInt8(90), 0] + le(2) + channel
        let window = le(0) + le(0) + le(2) + le(2)
        bytes += field("channels", "chlist", alpha + depth + [0])
        bytes += field("chunkCount", "int", le(4))
        bytes += field("compression", "compression", [1])
        bytes += field("dataWindow", "box2i", window)
        bytes += field("displayWindow", "box2i", window)
        bytes += field("lineOrder", "lineOrder", [0])
        bytes += field("pixelAspectRatio", "float", le(0x3f800000))
        bytes += field("screenWindowCenter", "v2f", le(0) + le(0))
        bytes += field("screenWindowWidth", "float", le(0x3f800000))
        bytes += field("tiles", "tiledesc", le(2) + le(2) + [0])
        bytes += field("type", "string", Array("deeptile".utf8))
        bytes += field("version", "int", le(1))
        bytes.append(0)
        XCTAssertEqual(bytes.count, 390)
        for offset in [422, 491, 556, 600] { bytes += le(offset) + le(0) }
        let counts: [[UInt8]] = [
            [0xf8, 2, 0x7e, 0x82, 0x7e, 0x80, 0x80, 0x81, 0x7f, 7, 0x80],
            [0xfc, 1, 0x7f, 0x82, 0x7e, 3, 0x80], [0xff, 0, 6, 0x80], [0, 0, 0, 0]
        ]
        let samples: [[UInt8]] = [
            [0, 0, 0, 0x34, 0, 0, 0, 0, 0, 0, 0x80, 0x3f, 0, 0x3c, 0, 0, 0x20, 0x42],
            [0, 0x38, 0, 0, 0xa0, 0x41, 0, 0x3d, 0, 0x3e, 0, 0, 0x48, 0x42, 0, 0, 0x4c, 0x42],
            [], []
        ]
        for i in 0..<4 {
            bytes += le(i % 2) + le(i / 2) + le(0) + le(0)
            for size in [counts[i].count, samples[i].count, samples[i].count] { bytes += le(size) + le(0) }
            bytes += counts[i] + samples[i]
        }
        let part = try XCTUnwrap(OpenEXR.read(Data(bytes)).first)
        XCTAssertEqual(part.sampleCounts, try deep().sampleCounts)
        XCTAssertEqual(part.channels, try deep().channels)
        XCTAssertEqual(part.half, ["A"])
        XCTAssertEqual(part.tiles, EXRTileSize(width: 2, height: 2))
    }

    func testReferenceReaderReencodesTiledMultipartAndDeepWhenInstalled() throws {
        #if os(macOS) || os(Linux)
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        guard let tool = (paths + ["/opt/homebrew/bin", "/usr/local/bin"]).map({ $0 + "/exrmetrics" })
            .first(where: FileManager.default.isExecutableFile) else { throw XCTSkip("OpenEXR exrmetrics not installed") }
        let tile = EXRTileSize(width: 2, height: 2)
        let beauty = EXRPart(flat(), name: "beauty", tiles: tile, compression: .rle)
        let other = EXRPart(flat(), name: "data", compression: .none)
        let cases: [[EXRPart]] = [[beauty], [beauty, other], [try deep()], [try deep(tile, compression: .rle)]]
        for (i, original) in cases.enumerated() {
            _ = try write(original, "in")
            let input = root.appendingPathComponent("in.exr"), output = root.appendingPathComponent("out\(i).exr")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = ["--convert", "-z", "none", input.path, "-o", output.path]
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "OpenEXR rejected case \(i)")
            let back = try OpenEXR.read(Data(contentsOf: output))
            XCTAssertEqual(back.count, original.count)
            for (actual, expected) in zip(back, original) {
                XCTAssertEqual(actual.sampleCounts, expected.sampleCounts)
                XCTAssertEqual(actual.channels, expected.channels)
                XCTAssertEqual(actual.half, expected.half)
                XCTAssertEqual(actual.tiles, expected.tiles)
                if original.count > 1 { XCTAssertEqual(actual.name, expected.name) }
            }
        }
        #else
        throw XCTSkip("needs a process to run OpenEXR tools")
        #endif
    }

    func testDeepSamplesSurviveScanlinesAndClippedTilesIncludingEmptyRows() throws {
        let layouts: [EXRTileSize?] = [nil, EXRTileSize(width: 2, height: 2), EXRTileSize(width: 4, height: 4)]
        for tile in layouts {
            for codec in [EXRCompression.none, .rle, .zips] where codec.isAvailable {
                let source = try deep(tile, compression: codec)
                let file = try write([source])
                XCTAssertEqual(file[5] & 0x1a, 8)
                XCTAssertThrowsError(try ImageLayers(exr: file))
                let part = try XCTUnwrap(OpenEXR.read(file).first)
                XCTAssertEqual(part.tiles, tile)
                XCTAssertEqual(part.sampleCounts, source.sampleCounts)
                XCTAssertEqual(part.channels, source.channels)
                XCTAssertEqual(part.half, source.half)
                XCTAssertEqual(part.compression, codec)
                XCTAssertThrowsError(try part.imageLayers())
                XCTAssertEqual(try write([part]), file)
            }
        }
        let empty = try EXRPart(width: 1, height: 1, sampleCounts: [0], channels: ["Z": []])
        let back = try XCTUnwrap(OpenEXR.read(write([empty])).first)
        XCTAssertEqual(back.sampleCounts, [0])
        XCTAssertEqual(back.channels["Z"], [])
    }

    func testInvalidInputsFailBeforeReplacingAnExistingFile() throws {
        let original = try write([EXRPart(flat())])
        XCTAssertThrowsError(try write([EXRPart(flat(), name: "same"), EXRPart(flat(), name: "same")]))
        XCTAssertThrowsError(try write([EXRPart(flat()), EXRPart(flat(), name: "other")]))
        XCTAssertThrowsError(try write([EXRPart(flat(), tiles: EXRTileSize(width: 0))]))
        XCTAssertThrowsError(try EXRPart(width: 1, height: 1, sampleCounts: [-1], channels: ["Z": []]))
        XCTAssertThrowsError(try EXRPart(width: 1, height: 1, sampleCounts: [], channels: ["Z": []]))
        XCTAssertThrowsError(try EXRPart(width: 1, height: 1, sampleCounts: [2], channels: ["Z": [1], "A": [1, 1]]))
        XCTAssertThrowsError(try EXRPart(width: 1, height: 1, sampleCounts: [1], channels: ["Z": [1]], compression: .piz))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("frame.exr")), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["frame.exr"])
    }

    func testBadCoordinatesOffsetsUnsupportedLevelsAndCountsAreErrors() throws {
        let tiles = EXRTileSize(width: 2, height: 2)
        let file = try write([EXRPart(flat(), tiles: tiles, compression: .none)])
        let tileField = try XCTUnwrap(file.firstRange(of: Data("tiles\0tiledesc\0".utf8))).upperBound
        var bad = file
        bad[tileField + 4 + 8] = 1
        XCTAssertThrowsError(try OpenEXR.read(bad)) { error in
            guard let failure = error as? EXRFailure, case .unsupported(let reason) = failure else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("mip"))
        }
        // Last flat tile is clipped to one pixel: 16 coordinates + 4 length + 6 bytes of data.
        bad = file
        bad[bad.count - 26] = 0
        XCTAssertThrowsError(try OpenEXR.read(bad))
        let single = try EXRPart(width: 2, height: 1, sampleCounts: [2, 0], channels: ["Z": [1, 3]])
        let deep = try write([single])
        // 8-byte offset, y, three 64-bit sizes, two cumulative counts, two float samples.
        for byte in [deep.count - 52 + 7, deep.count - 24, deep.count - 12] {
            var invalid = deep
            invalid[byte] = 0xff
            XCTAssertThrowsError(try OpenEXR.read(invalid))
        }
        var descending = deep
        descending[deep.count - 12] = 1
        XCTAssertThrowsError(try OpenEXR.read(descending))
        XCTAssertThrowsError(try OpenEXR.read(Data(deep.dropLast(1))))
    }

    func testRenderJobExportsTheRequestedPartsAndTiledPassFiles() throws {
        let job = try RenderJob.decode(Data(#"{"items":[{"output":"test/f.####.exr","width":16,"height":8,"renderer":"software","ticks":2,"passes":["depth","normal","object"],"passFiles":true,"exrLayout":"tiledMultipart"}]}"#.utf8))
        let plan = try XCTUnwrap(job.plans().first)
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "box", position: D3(0, 0.5, -4)))
        let (copy, ticks) = try RenderSequence.prepare(plan, base: root, game: game)
        _ = try RenderSequence.run(plan, game: copy, ticks: ticks, base: root, renderer: FrameRenderer.portable(plan))
        let url = root.appendingPathComponent("test/f.0001.exr")
        let parts = try OpenEXR.read(Data(contentsOf: url))
        XCTAssertEqual(parts.compactMap(\.name), ["beauty", "depth", "normal", "object"])
        XCTAssertTrue(parts.allSatisfy { $0.sampleCounts == nil && $0.tiles == EXRTileSize() })
        XCTAssertEqual(parts.first?.half, ["R", "G", "B"])
        XCTAssertEqual(parts.last?.attributes["cryptomatte/\(ObjectMatte.key)/name"], "CryptoObject")
        for pass in plan.passes {
            let part = try XCTUnwrap(parts.first { $0.name == pass.rawValue })
            let side = try Data(contentsOf: root.appendingPathComponent("test/f.\(pass.rawValue).0001.exr"))
            XCTAssertEqual(try ImageLayers(exr: side).channels, part.channels)
            XCTAssertEqual(try OpenEXR.read(side).first?.tiles, EXRTileSize())
        }
        XCTAssertTrue(FrameFile.isComplete(url))
        var item = RenderJobItem(output: "test/a.####.exr")
        XCTAssertEqual(try item.plan().exrLayout, .scanline)
        item.exrLayout = .multipart
        XCTAssertThrowsError(try item.plan())
        item.exrLayout = .tiled
        item.output = "a.####.png"
        XCTAssertThrowsError(try item.plan())
        XCTAssertThrowsError(try RenderJob.decode(Data(#"{"items":[{"output":"a.#.exr","exrLayout":"deep"}]}"#.utf8)))
    }
}
