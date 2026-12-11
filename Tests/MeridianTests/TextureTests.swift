import Foundation
import XCTest
@testable import Meridian

final class TextureTests: XCTestCase {
    func testOddDimensionsUseAreaWeightsAndPreserveHDRMean() throws {
        let pixels = (0..<15).map { V4(Float($0), 0, $0 == 14 ? 15 : 0, 1) }
        let texture = try Texture2D(width: 5, height: 3, pixels: pixels)
        XCTAssertEqual(texture.levels.map(\.width), [5, 2, 1])
        XCTAssertEqual(texture.levels.map(\.height), [3, 1, 1])
        let reduced = texture.levels[1].pixels
        XCTAssertEqual(reduced[0].x, 5.8, accuracy: 0.00001)
        XCTAssertEqual(reduced[1].x, 8.2, accuracy: 0.00001)
        XCTAssertEqual(reduced[1].z, 2)
        XCTAssertEqual(texture.sample(V2.zero, lod: .infinity), V4(7, 0, 1, 1))

        let strip = try Texture2D(width: 1, height: 15, pixels: pixels)
        XCTAssertEqual(strip.levels.last?.pixels[0].x ?? 0, 7, accuracy: 0.00001)
        XCTAssertEqual(strip.levels.last?.pixels[0].z ?? 0, 1, accuracy: 0.00001)
    }

    func testRepeatSeamsNegativeCoordinatesAndTrilinearBlend() throws {
        let texture = try Texture2D(width: 2, height: 2, pixels: [0, 2, 4, 6].map { V4(repeating: Float($0)) })
        XCTAssertEqual(texture.sample(V2(-0.25, -1.25), lod: -1).x, 6)
        XCTAssertEqual(texture.sample(V2(1, 0.25), lod: 0).x, 1)
        XCTAssertEqual(texture.sample(V2(0.25, 0), lod: 0).x, 2)
        XCTAssertEqual(texture.sample(V2(-0.25, 0.75), lod: 0.5).x, 4.5)
        XCTAssertEqual(texture.sample(V2(.greatestFiniteMagnitude, 0), lod: 0).x, 3)
        XCTAssertEqual(texture.sample(V2(.nan, 0), lod: 0), .zero)
    }

    func testRejectsImpossibleOrNonFiniteRawTextures() {
        XCTAssertThrowsError(try Texture2D(width: Int.max, height: 2, pixels: []))
        XCTAssertThrowsError(try Texture2D(width: 0, height: 1, pixels: []))
        XCTAssertThrowsError(try Texture2D(width: 2, height: 1, pixels: [.zero]))
        XCTAssertThrowsError(try Texture2D(width: 1, height: 1, pixels: [V4(0, .infinity, 0, 1)]))
    }

    func testBinaryPPMKeepsWhitespaceAndCommentBytesInRaster() throws {
        let image = Data("P6\r\n# Material\n1 1\n255\r\n".utf8) + Data([10, 32, 35])
        let texture = try Texture2D(data: image, sRGB: false)
        XCTAssertEqual(texture.levels[0].pixels[0], V4(10, 32, 35, 255) / 255)
        let wide = Data("P6\n1 1\n65535\n".utf8) + Data([128, 1, 255, 255, 0, 0])
        let pixel = try Texture2D(data: wide, sRGB: false).levels[0].pixels[0]
        XCTAssertEqual(pixel, V4(32769, 65535, 0, 65535) / 65535)
    }

    func testPlainPPMTransfersToLinearBeforeFiltering() throws {
        let image = Data("P3\n2 1\n100\n50 0 4 # gray ramp\n100 100 100".utf8)
        let color = try Texture2D(data: image)
        XCTAssertEqual(color.levels[0].pixels[0].x, 0.214041, accuracy: 0.000001)
        XCTAssertEqual(color.levels[0].pixels[0].z, 0.04 / 12.92, accuracy: 0.000001)
        XCTAssertEqual(color.levels[1].pixels[0].x, 0.6070205, accuracy: 0.000001)
        let data = try Texture2D(data: image, sRGB: false)
        XCTAssertEqual(data.levels[1].pixels[0].x, 0.75)
    }

    func testRejectsInvalidOrTruncatedPPM() {
        for text in ["P3 1 1 0 0 0 0", "P3 1 1 9 10 2 3", "P6 8192 8192 255\nabc",
                     "P6 99999999999999999999 2 255\n", "P6 1 1 50\nabc", "P6 1 1 255\nxy"] {
            XCTAssertThrowsError(try Texture2D(data: Data(text.utf8)))
        }
    }

    // Independent PNG fixtures encoded with zlib: fixed, stored and dynamic blocks.
    func testAllPNGFiltersIncludingPaethAndByteOverflow() throws {
        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAAFCAYAAACAcVaiAAAAPElEQVR4nGNguMP1P2Cf8uEFC2zaGY03aX8NeCR5BISZjK8pfoNh5jQp9xynO7J3DwExC1j0keQ3oLJvAM2WHtKeLpPbAAAAAElFTkSuQmCC"))
        let level = try Texture2D(data: image, sRGB: false).levels[0]
        for y in 0..<5 {
            for x in 0..<3 {
                let r = Float((80 * x + 51 * y) & 255)
                let g = Float((220 - 30 * x - 42 * y) & 255)
                let b = Float(10 + x * 25 + y * 33)
                let a = Float(255 - x * 60 - y * 10)
                XCTAssertEqual(level.pixels[y * 3 + x], V4(r, g, b, a) / 255)
            }
        }
    }

    func testAdam7PackedPaletteAndLinearAlpha() throws {
        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAcAAAAFAgMAAAGD8y7dAAAADFBMVEX/AAAA/wAAAP/////7AGD2AAAAAnRSTlMAgJsrThgAAAAjSURBVHgBARgA5/8AAAAAAAAAoACgACIAdAB0AHQAsbAAsbAqVQWBaWzUFgAAAABJRU5ErkJggg=="))
        let level = try Texture2D(data: image).levels[0]
        let palette = [V4(1, 0, 0, 0), V4(0, 1, 0, 128 / 255), V4(0, 0, 1, 1), V4(repeating: 1)]
        for y in 0..<5 {
            for x in 0..<7 {
                XCTAssertEqual(level.pixels[y * 7 + x], palette[(x + 2 * y) % 4])
            }
        }
    }

    func testSplitDynamicPNGPreserves16BitChannelsAndOverlappingRuns() throws {
        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAAAgEAQAAABYBGpMAAAAAUlEQVR4duaE5gAAAABJREFUNa8GHgAAABJJREFUnO3QMRHAMBDAsA+WUml4lXkCwhWSNwAAAE1JREFUQ0M9afV5vvXsec/5q6MDtA3QAdoG6ABtA3SAtgE6QNsAHaBtgA7QNkAHaBugA7QN0AHaBugAbQN0gLYBOkDbAB2gbYAO0DZAB2gvsutkSkMkAAAAAklEQVSstcVCCVwAAAAASUVORK5CYII="))
        let level = try Texture2D(data: image, sRGB: false).levels[0]
        XCTAssertEqual(level.pixels[2046], V4(32769, 32769, 32769, 9029) / 65535)
        XCTAssertEqual(level.pixels[2047], V4(68, 68, 68, 65535) / 65535)
    }

    func testTruecolorTransparencyAndPNGChecksums() throws {
        var image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAABnRSTlMAgAACAATbqad0AAAAD0lEQVR4nGNoYGJpZGIBAASsAQ7yGbfxAAAAAElFTkSuQmCC"))
        let level = try Texture2D(data: image).levels[0]
        XCTAssertEqual(level.pixels[0].x, 0.2158605, accuracy: 0.000001)
        XCTAssertEqual(level.pixels[0].w, 0)
        XCTAssertEqual(level.pixels[1].w, 1)
        XCTAssertThrowsError(try Texture2D(data: image.dropLast()))
        image[29] ^= 1
        XCTAssertThrowsError(try Texture2D(data: image))
    }

    func testRejectsCorruptPNGWithValidChunkCRCs() throws {
        // Bad Adler-32, oversized expansion, invalid palette index, invalid filter, excessive width.
        let fixtures = [
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNoAAAAggABmnXxlgAAAABJRU5ErkJggg==",
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAAC0lEQVR4nGNoYAAAAQMAgT5MxZMAAAAASUVORK5CYII=",
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQMAAAAl21bKAAAAA1BMVEUAAACnej3aAAAACklEQVR4nGNoAAAAggCBd81ytgAAAABJRU5ErkJggg==",
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNlAAAADAAGjm0zfwAAAABJRU5ErkJggg==",
            "iVBORw0KGgoAAAANSUhEUv////8AAAABCAAAAAAlN0kWAAAACUlEQVR4nGMAAAABAAFe/335AAAAAElFTkSuQmCC",
        ]
        for fixture in fixtures {
            let image = try XCTUnwrap(Data(base64Encoded: fixture))
            XCTAssertThrowsError(try Texture2D(data: image))
        }
    }
}
