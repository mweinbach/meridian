import Foundation
import XCTest
#if canImport(MetalKit)
import MetalKit
#endif
@testable import Meridian

final class HighResolutionTextureTests: XCTestCase {
    private typealias RGBA = SIMD4<UInt8>

    func testDisplacementIsSixteenBitLinearAndUsesTheNormalField() throws {
        let recipe = MaterialRecipe(pattern: .granite, size: 97, seed: 41, heightMap: true)
        let maps = try recipe.generate()
        let bytes = try XCTUnwrap(maps.height)
        XCTAssertEqual(Array(bytes[24...25]), [16, 0]) // grayscale, two bytes per sample
        let height = try Texture2D(data: bytes, sRGB: false)
        let normal = try Texture2D(data: maps.normal, sRGB: false)
        XCTAssertEqual(height.storageByteCount, 2 * height.levels.reduce(0) { $0 + $1.count })
        XCTAssertEqual(height.png(sRGB: false), bytes)
        let side = recipe.size, step = 1 / Float(side)
        func field(_ x: Int, _ y: Int) -> Float {
            let i = (x + side) % side, j = (y + side) % side
            return recipe.texel((Float(i) + 0.5) * step, (Float(j) + 0.5) * step).height
        }
        for y in [0, 1, side / 2, side - 1] {
            for x in [0, 9, side / 2, side - 1] {
                let i = y * side + x
                XCTAssertEqual(height.levels[0][i].x, 0.5 + field(x, y) / 8, accuracy: 0.51 / 65535)
                let d = Float(side) / 512
                let dz = V3((field(x - 1, y) - field(x + 1, y)) * d,
                            (field(x, y - 1) - field(x, y + 1)) * d, 1)
                let expected = normalized(dz) * 0.5 + 0.5
                let raw = normal.levels[0][i]
                XCTAssertLessThan(Meridian.length(V3(raw.x, raw.y, raw.z) - expected), 0.0035)
            }
        }
        var flat = recipe
        flat.relief = 0
        XCTAssertEqual(try flat.generate().height, bytes)
        flat.heightMap = nil
        XCTAssertNil(try flat.generate().height)
        XCTAssertEqual(try JSONDecoder().decode(MaterialRecipe.self, from: JSONEncoder().encode(flat)), flat)
    }

    func testPackedMipsFilterInLinearLightAndPreserveCutoutEdges() throws {
        let values = [RGBA(255, 0, 0, 255), RGBA(0, 0, 255, 0), RGBA(255, 0, 0, 255), RGBA(0, 0, 255, 0)]
        let base = Texture2D.Level(validatedWidth: 2, height: 2, storage: .rgba8(values, sRGB: true))
        let texture = Texture2D(base: base)
        XCTAssertEqual(texture.storageByteCount, 20)
        XCTAssertEqual(base.pixels[2], V4(1, 0, 0, 1))
        let average = texture.sample(.zero, lod: 1)
        XCTAssertEqual(average.x, 0.5, accuracy: 0.004)
        XCTAssertEqual(average.z, 0.5, accuracy: 0.004)
        XCTAssertEqual(average.w, 0.5, accuracy: 0.002)
        let sample = texture.sample(V2(-0.75, 0.25), lod: 0.5)
        XCTAssertEqual(sample.x, 0.75, accuracy: 0.003)
        let filtered = texture.preservingCoverage(at: 0.45)
        XCTAssertEqual(filtered.levels[0].pixels, base.pixels)
        XCTAssertEqual(filtered.levels[1][0].x, 1)
        XCTAssertEqual(filtered.levels[1][0].z, 0)
        XCTAssertEqual(filtered.storageByteCount, texture.storageByteCount)
        let card = Texture2D.Level(validatedWidth: 4, height: 1,
                                   storage: .rgba8([values[0], values[1], values[1], values[1]], sRGB: true))
        let corrected = Texture2D(base: card).preservingCoverage(at: 0.55)
        XCTAssertGreaterThanOrEqual(corrected.levels[1][0].w, 0.55)
        XCTAssertLessThan(corrected.levels[1][1].w, 0.55)

        let odd = (0..<15).map { RGBA(UInt8($0 * 13), 0, 255, 255) }
        let data = Texture2D(base: .init(validatedWidth: 5, height: 3, storage: .rgba8(odd, sRGB: false)))
        XCTAssertEqual(data.levels[1][0].x, 5.8 * 13 / 255, accuracy: 0.51 / 255)
        XCTAssertEqual(data.levels[1][1].x, 8.2 * 13 / 255, accuracy: 0.51 / 255)
        XCTAssertEqual(data.levels[2][0].x, 7.0 * 13 / 255, accuracy: 1.0 / 255)
    }

    func testStreamedPNGDecodesIdenticallyAcrossBandsAndRejectsTrailingBytes() throws {
        // Exercise both the small portable inflater and the large accelerated
        // path. Repeated patterns cross row boundaries and the zlib window.
        for (w, h) in [(91, 26), (1023, 345)] {
            let row = (0..<(3 * w)).map { UInt8(truncatingIfNeeded: $0 * 37) }
            let image = PNGScanlines(width: w, height: h, format: .rgb, compress: true)
            for _ in 0..<h { image.append(row) }
            let png = image.finish()
            let texture = try Texture2D(data: png, sRGB: false)
            for i in [0, w, w * h - 1] {
                let start = (i % w) * 3
                let expected = V4(Float(row[start]), Float(row[start + 1]), Float(row[start + 2]), 255) / 255
                XCTAssertEqual(texture.levels[0][i], expected)
            }
            var chunks = Array(png[33..<(png.count - 12)])
            chunks.insert(0, at: chunks.count - 4)
            let length = UInt32(chunks.count - 12).bigEndian
            withUnsafeBytes(of: length) { chunks.replaceSubrange(0..<4, with: $0) }
            try chunks.withUnsafeBufferPointer { ptr in
                var stream = TextureInflate(chunks: ptr)
                XCTAssertThrowsError(try stream.decode(size: h * (1 + 3 * w)))
            }
        }
    }

    func testPortableStoredRowsCrossShortAndEmptyIDATChunks() throws {
        let row = (0..<(3 * 4096)).map { UInt8(truncatingIfNeeded: $0 * 41) }
        let file = HDRFrame.png(width: 4096, height: 1, rgb: row)
        let payload = Array(file[41..<(file.count - 16)])
        var png = Data(file.prefix(33))
        var start = 0
        for end in [1, 5, 20, 20, 7103, payload.count - 1, payload.count] {
            withUnsafeBytes(of: UInt32(end - start).bigEndian) { png.append(contentsOf: $0) }
            let offset = png.count
            png.append(contentsOf: "IDAT".utf8)
            png.append(contentsOf: payload[start..<end])
            let crc = png.withUnsafeBytes { TexturePNG.checksum($0.bindMemory(to: UInt8.self), offset..<$0.count) }
            withUnsafeBytes(of: crc.bigEndian) { png.append(contentsOf: $0) }
            start = end
        }
        png.append(file.suffix(12))
        let split = try Texture2D(data: png, sRGB: false)
        XCTAssertEqual(split.levels[0].pixels, try Texture2D(data: file, sRGB: false).levels[0].pixels)
    }

    func testLargeAxesAndInvalidSizesAreCheckedBeforeAllocation() throws {
        let layer = TexturePainting.Layer(shape: .rectangle, points: [.zero, V2(1, 1)], color: V3(0.5, 0.25, 0))
        for (x, y) in [(8192, 1), (1, 8192)] {
            let decal = try TexturePainting(width: x, height: y, layers: [layer]).png()
            let texture = try Texture2D(data: decal)
            XCTAssertEqual(texture.levels.count, 14)
            XCTAssertEqual(texture.levels[0].width, x)
            XCTAssertEqual(texture.levels[0].height, y)
            XCTAssertEqual(texture.sample(.zero, lod: 13).x, 0.5, accuracy: 0.004)
        }
        XCTAssertThrowsError(try MaterialRecipe(pattern: .granite, size: Int.max).generate())
        XCTAssertThrowsError(try Mesh.cube().bakeORM(size: 8193))
    }

    func testHighResolutionStoneTilesAndAddsFineDetail() throws {
        let a = MaterialRecipe(pattern: .granite, size: 4096, seed: 47)
        let b = MaterialRecipe(pattern: .granite, size: 8192, seed: 47)
        var change: Float = 0
        for index in 0..<32 {
            let u = Float(index) / 32, v = Float((index * 7) % 32) / 32
            let sample = b.texel(u, v), repeatTile = b.texel(u + 1, v - 1)
            XCTAssertEqual(sample.height, repeatTile.height, accuracy: 0.0002)
            XCTAssertLessThan(Meridian.length(sample.base - repeatTile.base), 0.001)
            change += abs(sample.height - a.texel(u, v).height)
        }
        XCTAssertGreaterThan(change, 0.01)
    }

    #if canImport(MetalKit)
    func testMetalUploadOfColorAndLinearMipsUsesTheEncodedBytes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        for sRGB in [false, true] {
            let values = [RGBA(128, 255, 2, 191), RGBA(65, 78, 120, 100)]
            let map = Texture2D(base: .init(validatedWidth: 2, height: 1, storage: .rgba8(values, sRGB: sRGB)))
            let texture = try metalTexture(map, device: device)
            XCTAssertEqual(texture.pixelFormat, sRGB ? .rgba8Unorm_srgb : .rgba8Unorm)
            XCTAssertEqual(texture.mipmapLevelCount, map.levels.count)
            for (index, level) in map.levels.enumerated() {
                guard case .rgba8(let expected, _) = level.storage else { return XCTFail("Expanded mip") }
                var bytes = [RGBA](repeating: .zero, count: expected.count)
                bytes.withUnsafeMutableBytes { buffer in
                    texture.getBytes(buffer.baseAddress!, bytesPerRow: level.width * 4,
                                     from: MTLRegionMake2D(0, 0, level.width, level.height), mipmapLevel: index)
                }
                XCTAssertEqual(bytes, expected)
            }
        }
    }
    #endif

    func testFullResolutionMaterialWorkingSetWhenRequested() throws {
        guard let raw = ProcessInfo.processInfo.environment["MERIDIAN_VERIFY_TEXTURES"],
              let side = Int(raw), [4096, 8192].contains(side) else { return }
        let recipe = MaterialRecipe(pattern: .granite, size: side, seed: 47, heightMap: true)
        let maps = try recipe.generate()
        let texels = (0...side.trailingZeroBitCount).reduce(0) { $0 + (side >> $1) * (side >> $1) }
        for (channel, data) in [("color", maps.color), ("normal", maps.normal), ("orm", maps.orm), ("height", try XCTUnwrap(maps.height))] {
            let texture = try Texture2D(data: data, sRGB: channel == "color")
            let level = texture.levels[0]
            XCTAssertEqual(level.width, side)
            XCTAssertEqual(level.height, side)
            XCTAssertEqual(texture.storageByteCount, (channel == "height" ? 2 : 4) * texels)
            let center = texture.sample(V2(repeating: 0.5), lod: 0)
            XCTAssertTrue(center.sum().isFinite)
            for y in [0, 524_288 / side - 1, 524_288 / side, side - 1] {
                let x = 43
                let p = recipe.texel((Float(x) + 0.5) / Float(side), (Float(y) + 0.5) / Float(side))
                let q = level[y * side + x]
                if channel == "color" { XCTAssertEqual(q.x, saturate(p.base.x), accuracy: 0.005) }
                if channel == "height" { XCTAssertEqual(q.x, 0.5 + p.height / 8, accuracy: 0.51 / 65535) }
                if channel == "orm" { XCTAssertEqual(q.x, saturate(p.ao), accuracy: 0.51 / 255) }
                if channel == "normal" {
                    let direction = V3(q.x, q.y, q.z) * 2 - V3(repeating: 1)
                    XCTAssertEqual(Meridian.length(direction), 1, accuracy: 0.008)
                    func field(_ x: Int, _ y: Int) -> Float {
                        recipe.texel((Float(x) + 0.5) / Float(side),
                                     (Float((y + side) % side) + 0.5) / Float(side)).height
                    }
                    let d = Float(side) / 512
                    let expected = Meridian.normalized(V3((field(x - 1, y) - field(x + 1, y)) * d,
                                                        (field(x, y - 1) - field(x, y + 1)) * d, 1))
                    XCTAssertLessThan(Meridian.length(direction - expected), 0.007)
                }
            }
        }
    }
}
