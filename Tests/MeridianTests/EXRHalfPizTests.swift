import Foundation
import XCTest
@testable import Meridian

final class EXRHalfPizTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    /// A repeatable stream of 16-bit values.
    private func noise(_ count: Int, seed: UInt64 = 1, mask: UInt16 = 0xffff) -> [UInt16] {
        var state = seed
        return (0..<count).map { _ in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt16(truncatingIfNeeded: state >> 40) & mask
        }
    }

    func testHalfRoundsToNearestEvenAndClampsInsteadOfOverflowing() {
        let cases: [(Float, UInt16)] = [
            (0, 0), (-0.0, 0x8000), (1, 0x3c00), (-2, 0xc000), (0.5, 0x3800), (65504, 0x7bff), (-65504, 0xfbff),
            (0x1p-14, 0x0400), (0x1p-24, 0x0001), (0x1.8p-24, 0x0002), (0x1p-25, 0), (0x1.8p-25, 0x0001), (0x1p-26, 0),
            // Exactly between two halves: the even mantissa wins.
            (1 + 0x1p-11, 0x3c00), (1 + 0x3p-11, 0x3c02), (1 + 0x1.004p-11, 0x3c01),
            // A subnormal that rounds up into the smallest normal, and a normal that rounds up a power of two.
            (0x1.ffcp-15, 0x0400), (0x1.ffep0, 0x4000),
            // Past the largest half: the value clamps, so depth 1e10 and infinity stay finite.
            (65520, 0x7bff), (1e10, 0x7bff), (.infinity, 0x7bff), (-.infinity, 0xfbff), (-1e30, 0xfbff)
        ]
        for (value, bits) in cases {
            XCTAssertEqual(HalfFloat.bits(value), bits, "\(value)")
        }
        XCTAssertTrue(HalfFloat.value(HalfFloat.bits(.nan)).isNaN)
        XCTAssertEqual(HalfFloat.value(0x7c00), .infinity)
        // Every finite half survives the trip through a float.
        for bits in UInt16.min...UInt16.max where bits & 0x7c00 != 0x7c00 {
            XCTAssertEqual(HalfFloat.bits(HalfFloat.value(bits)), bits)
        }
        // And conversion picks the nearest: no half is closer to a value than the one chosen.
        for value in stride(from: Float(0.001), to: 4, by: 0.0137) {
            let bits = HalfFloat.bits(value), error = abs(HalfFloat.value(bits) - value)
            XCTAssertLessThanOrEqual(error, abs(HalfFloat.value(bits + 1) - value))
            XCTAssertLessThanOrEqual(error, abs(HalfFloat.value(bits - 1) - value))
        }
    }

    func testHuffmanRoundTripsRunsNoiseAndEveryValue() throws {
        let streams: [[UInt16]] = [
            [7], [0, 0], [UInt16](repeating: 9, count: 5000), Array(0...UInt16.max), noise(40_000),
            noise(9000, seed: 3, mask: 0x1f), [UInt16](repeating: 0, count: 300) + noise(700, seed: 5) + [UInt16](repeating: 65535, count: 600),
            // Fibonacci counts make the deepest tree a block this size can.
            [1, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144, 233, 377, 610, 987, 1597, 2584].enumerated().flatMap { i, n in
                [UInt16](repeating: UInt16(i * 37), count: n)
            }
        ]
        for words in streams {
            let packed = try XCTUnwrap(EXRHuffman.compress(words))
            XCTAssertEqual(EXRHuffman.decompress(packed[...], count: words.count), words)
            XCTAssertNil(EXRHuffman.decompress(packed[...], count: words.count + 1), "a wrong length is an error, not padding")
            XCTAssertNil(EXRHuffman.decompress(packed.dropLast(max(1, packed.count / 3)), count: words.count))
        }
        XCTAssertEqual(EXRHuffman.compress([]), [])
        let runs = try XCTUnwrap(EXRHuffman.compress([UInt16](repeating: 9, count: 5000)))
        XCTAssertLessThan(runs.count, 100, "repeats are sent as a count")
        // The header is first symbol, run symbol, table bytes, data bits and a reserved zero.
        let header = stride(from: 0, to: 20, by: 4).map { i in (0..<4).reduce(0) { $0 | Int(runs[i + $1]) << (8 * $1) } }
        XCTAssertEqual(header[0], 9)
        XCTAssertEqual(header[1], 10)
        XCTAssertEqual(20 + header[2] + (header[3] + 7) / 8, runs.count)
        XCTAssertEqual(header[4], 0)
    }

    func testPizBlocksRoundTripForEveryShapeAndValueRange() throws {
        let shapes: [(Int, Int, [Int])] = [
            (1, 1, [1]), (1, 7, [2]), (9, 1, [1, 2]), (2, 2, [1]), (3, 3, [2, 1]), (16, 32, [1, 1, 1]),
            (37, 21, [2, 1, 2, 1]), (64, 5, [1]), (5, 32, [2, 2])
        ]
        for (width, rows, words) in shapes {
            let block = EXRBlock(width: width, rows: rows, words: words)
            // Few distinct values use the 14-bit wavelet; full-range noise needs the 16-bit one.
            for mask: UInt16 in [0, 0x3ff, 0xffff] {
                let raw = noise(block.bytes / 2, seed: UInt64(width * 131 + rows), mask: mask).flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] }
                guard let packed = EXRPiz.compress(raw, block: block) else { return XCTFail("\(width)x\(rows) \(mask)") }
                XCTAssertEqual(EXRPiz.decompress(packed[...], block: block), raw, "\(width)x\(rows) \(words) \(mask)")
                XCTAssertNil(EXRPiz.decompress(packed.dropLast(2), block: block))
            }
        }
        // A smooth half-float ramp is where the wavelet earns its keep.
        let block = EXRBlock(width: 64, rows: 32, words: [1])
        let ramp = (0..<(64 * 32)).flatMap { i -> [UInt8] in
            let bits = HalfFloat.bits(Float(i % 64) / 64 + Float(i / 64) / 32)
            return [UInt8(bits & 0xff), UInt8(bits >> 8)]
        }
        let packed = try XCTUnwrap(EXRCompression.piz.compress(ramp, block: block))
        XCTAssertLessThan(packed.count, ramp.count / 2)
        XCTAssertEqual(EXRCompression.piz.decompress(packed[...], size: ramp.count, block: block), ramp)
        XCTAssertNil(EXRCompression.piz.compress(ramp), "PIZ cannot run without the block's shape")
    }

    func testFilesMixHalfAndFloatChannelsUnderEveryCodec() throws {
        // 70 rows span three 32-line PIZ blocks and five 16-line ZIP blocks, the last ones short.
        let width = 53, height = 70, count = width * height
        var image = ImageLayers(width: width, height: height)
        image.set(rgb: nil, (0..<count).map { i in V3(Float(i % width) / 9, sinf(Float(i) * 0.01) * 3, i % 97 == 0 ? 1e6 : 0.18) })
        image.set(rgb: "albedo", (0..<count).map { i in V3(Float(i % 5) / 4, 0.5, Float(i / width) / Float(height)) })
        image.set("Z", (0..<count).map { $0 % 11 == 0 ? PassFrame.background : Float($0) / 7 })
        image.set("motion.u", (0..<count).map { Float($0 % 13) - 6.25 })
        image.set("CryptoObject00.R", (0..<count).map { Float(bitPattern: ObjectMatte.id("e\($0 / 400)")) })
        image.attributes["cryptomatte/abc1234/name"] = "CryptoObject"
        image.store(nil)
        XCTAssertEqual(image.half, ["R", "G", "B", "albedo.R", "albedo.G", "albedo.B"])
        var sizes = [EXRCompression: Int]()
        for codec in EXRCompression.allCases where codec.isAvailable {
            let url = root.appendingPathComponent("\(codec.rawValue).exr")
            try image.writeEXR(to: url, compression: codec)
            let data = try Data(contentsOf: url)
            sizes[codec] = data.count
            let back = try ImageLayers(exr: data)
            XCTAssertEqual(back.half, image.half)
            XCTAssertEqual(back.attributes, image.attributes)
            for (name, values) in image.channels {
                let expected = image.half.contains(name) ? values.map { HalfFloat.value(HalfFloat.bits($0)) } : values
                XCTAssertEqual(back.channels[name]!.map(\.bitPattern), expected.map(\.bitPattern), "\(codec) \(name)")
            }
            XCTAssertTrue(FrameFile.isComplete(url))
            // What was read writes back to the same bytes: half values are already halves.
            let again = root.appendingPathComponent("again.exr")
            try back.writeEXR(to: again, compression: codec)
            XCTAssertEqual(try Data(contentsOf: again), data, "\(codec)")
            try data.prefix(data.count - 5).write(to: url)
            XCTAssertFalse(FrameFile.isComplete(url))
        }
        XCTAssertEqual(image.channels["R"]![count - 1], Float((count - 1) % width) / 9, "storing does not change the values in memory")
        // Half colour is 6 of 10 channels at half the bytes.
        var floats = image
        floats.store(.float)
        XCTAssertTrue(floats.half.isEmpty)
        let wide = root.appendingPathComponent("float.exr")
        try floats.writeEXR(to: wide, compression: EXRCompression.none)
        XCTAssertEqual(try Data(contentsOf: wide).count - sizes[.none]!, count * 6 * 2)
        XCTAssertLessThan(sizes[.piz]!, sizes[.none]!)
        var halves = image
        halves.store(.half)
        XCTAssertEqual(halves.half, Set(image.channels.keys).subtracting(["CryptoObject00.R"]), "an ID is a bit pattern and never narrows")
        // The background depth does not fit a half; it clamps to the largest instead of becoming infinite.
        let narrow = root.appendingPathComponent("half.exr")
        try halves.writeEXR(to: narrow, compression: .piz)
        let depth = try ImageLayers(exr: Data(contentsOf: narrow)).channels["Z"]!
        XCTAssertEqual(depth[0], 65504)
        XCTAssertEqual(depth[7], 1)
    }

    /// OpenEXR's own library, where its tools are installed, decodes the PIZ and
    /// half data this engine writes, and this engine decodes the PIZ it writes.
    func testOpenEXRReadsAndWritesTheSamePizAndHalfDataWhenInstalled() throws {
        #if os(macOS) || os(Linux)
        let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        guard let tool = (folders + ["/opt/homebrew/bin", "/usr/local/bin"]).map({ $0 + "/exrmetrics" })
            .first(where: FileManager.default.isExecutableFile) else { throw XCTSkip("exrmetrics from OpenEXR is not installed") }
        func convert(_ source: URL, to codec: String) throws -> Data {
            let out = root.appendingPathComponent(UUID().uuidString + ".exr")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = ["--convert", "-z", codec, source.path, "-o", out.path]
            (process.standardOutput, process.standardError) = (Pipe(), Pipe())
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "exrmetrics rejected \(source.lastPathComponent)")
            return try Data(contentsOf: out)
        }
        // Smooth colour keeps the block under 2^14 distinct words; the noise planes push it past, onto the 16-bit wavelet.
        for (label, width, height, noisy) in [("smooth", 53, 70, false), ("noisy", 200, 70, true), ("thin", 3, 33, true)] {
            let count = width * height
            let grain = noise(count * 3, seed: 11).map { Float($0) / 257 - 60 }
            var image = ImageLayers(width: width, height: height)
            image.set(rgb: nil, (0..<count).map { i in
                noisy ? V3(grain[i] + 60, grain[count + i] + 60, grain[2 * count + i] + 60)
                    : V3(Float(i % width) / 9, Float(i / width) / 16, i % 97 == 0 ? 1e6 : 0.18)
            })
            image.set("Z", (0..<count).map { $0 % 11 == 0 ? PassFrame.background : (noisy ? grain[$0] : Float($0 / width)) })
            image.set("motion.u", (0..<count).map { noisy ? grain[count + $0] : Float($0 % 4) })
            image.set("CryptoObject00.R", (0..<count).map { Float(bitPattern: ObjectMatte.id("e\($0 / 40)")) })
            image.store(nil)
            let expected = image.channels.mapValues { $0.map(\.bitPattern) }.merging(image.half.map { name in
                (name, image.channels[name]!.map { HalfFloat.value(HalfFloat.bits($0)).bitPattern })
            }) { $1 }
            for (written, theirs) in [(EXRCompression.piz, "none"), (.none, "piz"), (.piz, "piz"), (.rle, "zip")] {
                let ours = root.appendingPathComponent("\(label)-\(written.rawValue).exr")
                try image.writeEXR(to: ours, compression: written)
                let converted = try convert(ours, to: theirs)
                XCTAssertEqual(converted[converted.firstRange(of: Data("compression".utf8))!.upperBound + 17],
                               EXRCompression(rawValue: theirs)!.code)
                let back = try ImageLayers(exr: converted)
                XCTAssertEqual(back.half, image.half, "\(label) \(written) to \(theirs)")
                for (name, bits) in expected {
                    XCTAssertEqual(back.channels[name]!.map(\.bitPattern), bits, "\(label) \(written) to \(theirs): \(name)")
                }
            }
        }
        #else
        throw XCTSkip("needs a process to run OpenEXR's tools")
        #endif
    }

    func testJobsChooseThePixelTypePerLayerAndValidateTheOverride() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "runner", position: D3(-1, 0.5, -4), velocity: D3(3, 0, 0)))
        func render(_ name: String, _ type: EXRPixelType?, _ codec: EXRCompression?) throws -> (ImageLayers, ImageLayers, Int) {
            var item = RenderJobItem(output: "\(name)/f.####.exr")
            (item.width, item.height, item.fps, item.ticks) = (40, 36, 30, 2)
            (item.renderer, item.samples, item.bounces) = (.cpuPath, 2, 1)
            (item.passes, item.passFiles, item.pixelType, item.compression) = ([.depth, .normal, .motion, .object], true, type, codec)
            let plan = try item.plan()
            XCTAssertEqual(plan.pixelType, type)
            let (copy, ticks) = try RenderSequence.prepare(plan, base: root, game: game.fork())
            _ = try RenderSequence.run(plan, game: copy, ticks: ticks, base: root, renderer: FrameRenderer.portable(plan))
            let frame = try Data(contentsOf: root.appendingPathComponent("\(name)/f.0001.exr"))
            let normal = try Data(contentsOf: root.appendingPathComponent("\(name)/f.normal.0001.exr"))
            return (try ImageLayers(exr: frame), try ImageLayers(exr: normal), frame.count)
        }
        let (standard, normal, zipped) = try render("default", nil, nil)
        XCTAssertEqual(standard.half, ["R", "G", "B", "N.X", "N.Y", "N.Z"])
        XCTAssertEqual(normal.half, ["N.X", "N.Y", "N.Z"], "pass files follow the same rule")
        let (floats, _, wide) = try render("float", .float, nil)
        XCTAssertTrue(floats.half.isEmpty)
        XCTAssertGreaterThan(wide, zipped)
        let (halves, _, _) = try render("half", .half, .piz)
        XCTAssertEqual(halves.half, Set(halves.channels.keys.filter { !$0.hasPrefix("CryptoObject") }))
        // The three hold one render: half colour is the float colour rounded, and float data is untouched.
        for name in ["R", "G", "B", "N.X"] {
            XCTAssertEqual(standard.channels[name]!, floats.channels[name]!.map { HalfFloat.value(HalfFloat.bits($0)) }, name)
            XCTAssertEqual(halves.channels[name]!, standard.channels[name]!, name)
        }
        for name in ["Z", "motion.u", "CryptoObject00.R", "CryptoObject00.G"] {
            XCTAssertEqual(standard.channels[name]!.map(\.bitPattern), floats.channels[name]!.map(\.bitPattern), name)
        }
        XCTAssertEqual(halves.channels["CryptoObject00.R"]!.map(\.bitPattern), floats.channels["CryptoObject00.R"]!.map(\.bitPattern))
        XCTAssertTrue(halves.channels["Z"]!.contains(65504), "half depth clamps the background")

        var item = RenderJobItem(output: "m.mov")
        item.pixelType = .half
        XCTAssertThrowsError(try item.plan()) { XCTAssertEqual(($0 as? RenderJobError)?.message.contains("pixelType"), true) }
        item = RenderJobItem(output: "p.####.png")
        item.pixelType = .float
        XCTAssertThrowsError(try item.plan())
        item.passes = [.depth]
        XCTAssertNoThrow(try item.plan(), "PNG frames write their passes as EXR")
        let decoded = try JSONDecoder().decode(RenderJobItem.self, from: Data(#"{"output":"a.####.exr","pixelType":"half","compression":"piz"}"#.utf8))
        XCTAssertEqual(decoded.pixelType, .half)
        XCTAssertEqual(decoded.compression, .piz)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(RenderJobItem(output: "a.####.exr")), as: UTF8.self).contains("pixelType"))
    }
}
