import Foundation
import XCTest
@testable import Meridian

final class OutputTests: XCTestCase {
    func testSettingsBoundBothAllocationsBeforeConversion() throws {
        XCTAssertThrowsError(try RenderSettings(width: Int.max, height: Int.max))
        XCTAssertThrowsError(try RenderSettings(width: 0, height: 1))
        let cinema = try RenderSettings(width: 8192, height: 4608, scale: 2)
        XCTAssertEqual(cinema.renderWidth, 16384)
        XCTAssertEqual(cinema.renderHeight, 9216)
        XCTAssertThrowsError(try RenderSettings(width: 16384, height: 9217, scale: 0.5))
        XCTAssertThrowsError(try RenderSettings(width: 8192, height: 4609, scale: 2))
        XCTAssertThrowsError(try RenderSettings(width: 8193, height: 1, scale: 2))
        for scale: Float in [0, -1, 4.1, .nan, .infinity] {
            XCTAssertThrowsError(try RenderSettings(width: 1, height: 1, scale: scale))
        }
        for ev: Float in [-25, 25, .nan, .infinity] {
            XCTAssertThrowsError(try RenderSettings(width: 1, height: 1, exposure: ev))
        }
        let small = try RenderSettings(width: 5, height: 1, scale: 0.5)
        XCTAssertEqual(small.renderWidth, 3)
        XCTAssertEqual(small.renderHeight, 1)
    }

    func testSupersamplingIntegratesPartialPixelFootprintsBeforeToneMapping() throws {
        let settings = try RenderSettings(width: 2, height: 1, scale: 2.5)
        var pixels = [V3](repeating: .zero, count: 15)
        pixels[0].y = 7.5
        pixels[7].x = 15 // Split across the two footprints.
        pixels[14].z = 7.5
        let source = HDRFrame(width: 5, height: 3, pixels: pixels)
        let expected = HDRFrame(width: 2, height: 1, pixels: [V3(1, 1, 0), V3(1, 0, 1)])
        XCTAssertEqual(source.rgba8(settings: settings), expected.rgba8(settings: settings))
    }

    func testMagnificationPreservesEdgesAndInterpolatesInLinearLight() throws {
        let settings = try RenderSettings(width: 3, height: 3, scale: 0.5)
        let white = V3(repeating: 1)
        let source = HDRFrame(width: 2, height: 2, pixels: [white, .zero, .zero, .zero])
        let half = white * 0.5
        let expected = HDRFrame(width: 3, height: 3, pixels: [
            white, half, .zero, half, white * 0.25, .zero, .zero, .zero, .zero
        ])
        XCTAssertEqual(source.rgba8(settings: settings), expected.rgba8(settings: settings))
    }

    func testDisplayEncodingMatchesExposedFilmicCurveAndSRGB() throws {
        let settings = try RenderSettings(width: 512, height: 1, exposure: 1)
        let ramp = (0..<512).map { i in V3(Float(i) / 128, Float(i) / 8192, Float(i) / 131072) }
        let frame = HDRFrame(width: ramp.count, height: 1, pixels: ramp)
        let rgba = frame.rgba8(settings: settings)
        for (i, color) in ramp.enumerated() {
            for channel in 0..<3 {
                let x = 2 * Double(color[channel])
                let y = min(1, x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14))
                let s = y <= 0.0031308 ? 12.92 * y : 1.055 * pow(y, 1 / 2.4) - 0.055
                XCTAssertEqual(Double(rgba[4 * i + channel]), 255 * s, accuracy: 0.5001)
            }
            XCTAssertEqual(rgba[4 * i + 3], 255)
        }
    }

    func testPPMContainsTopFirstRGBAndHandlesNonFiniteChannels() throws {
        let settings = try RenderSettings(width: 1, height: 2, exposure: 24)
        let frame = HDRFrame(width: 1, height: 2, pixels: [
            V3(.nan, .infinity, -.infinity), V3(-1, 0, .greatestFiniteMagnitude)
        ])
        var expected = Data("P6\n1 2\n255\n".utf8)
        expected.append(contentsOf: [0, 255, 0, 0, 0, 255])
        XCTAssertEqual(frame.ppm(settings: settings), expected)
    }

    func testPFMIsPackedLittleEndianBottomFirstWithoutClipping() {
        let frame = HDRFrame(width: 1, height: 2, pixels: [V3(1, 0, -1), V3(2, 0.5, 4)])
        var expected = Data("PF\n1 2\n-1.0\n".utf8)
        expected.append(contentsOf: [
            0, 0, 0, 64, 0, 0, 0, 63, 0, 0, 128, 64,
            0, 0, 128, 63, 0, 0, 0, 0, 0, 0, 128, 191
        ])
        XCTAssertEqual(frame.pfm(), expected)
    }

    func testShortRadianceScanlineUsesFlatRGBEAndBoundsExponents() {
        let frame = HDRFrame(width: 3, height: 1, pixels: [
            V3(1, 0.5, 2), V3(.leastNonzeroMagnitude, -1, .nan), V3(.greatestFiniteMagnitude, 0, 0)
        ])
        var expected = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 3\n".utf8)
        expected.append(contentsOf: [64, 32, 128, 130, 0, 0, 0, 0, 255, 0, 0, 255])
        XCTAssertEqual(frame.radiance(), expected)
    }

    func testRadiancePacketsRoundTripAcrossRunAndLiteralLimits() throws {
        let width = 259
        let green = (0..<width).map { UInt8(truncatingIfNeeded: $0) }
        let row = green.map { V3(1, Float($0) / 128, 0) }
        let pixels = row + [V3](repeating: .zero, count: width)
        let data = HDRFrame(width: width, height: 2, pixels: pixels).radiance()
        let header = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 2 +X 259\n".utf8)
        XCTAssertTrue(data.starts(with: header))
        var bytes = data.dropFirst(header.count).makeIterator()
        let zeros = [UInt8](repeating: 0, count: width)
        let first: [[UInt8]] = [Array(repeating: 128, count: width), green, zeros, Array(repeating: 129, count: width)]
        for y in 0..<2 {
            let marker = try (0..<4).map { _ in try XCTUnwrap(bytes.next()) }
            XCTAssertEqual(marker, [2, 2, 1, 3])
            for channel in 0..<4 {
                var decoded = [UInt8]()
                while decoded.count < width {
                    let n = Int(try XCTUnwrap(bytes.next()))
                    guard n > 0 else { return XCTFail("Zero-length Radiance packet") }
                    if n > 128 {
                        let value = try XCTUnwrap(bytes.next())
                        decoded.append(contentsOf: repeatElement(value, count: n - 128))
                    } else {
                        for _ in 0..<n { decoded.append(try XCTUnwrap(bytes.next())) }
                    }
                }
                XCTAssertEqual(decoded, y == 0 ? first[channel] : zeros)
            }
        }
        XCTAssertNil(bytes.next())
    }

    func testDynamicScaleRejectsOutliersAndRecoversWithinBounds() throws {
        XCTAssertThrowsError(try DynamicResolution(targetFPS: .nan))
        XCTAssertThrowsError(try DynamicResolution(minimumScale: 1, maximumScale: 0.5))
        var controller = try DynamicResolution(targetFPS: 60, minimumScale: 0.4, maximumScale: 0.9)
        for seconds: Double in [.nan, .infinity, -1, 0] { controller.update(frameSeconds: seconds) }
        controller.update(frameSeconds: 0.5)
        for _ in 0..<7 { controller.update(frameSeconds: 1 / 60) }
        XCTAssertEqual(controller.scale, 0.9)
        for _ in 0..<80 { controller.update(frameSeconds: 1 / 20) }
        XCTAssertEqual(controller.scale, 0.4)
        for _ in 0..<128 { controller.update(frameSeconds: 1 / 120) }
        XCTAssertEqual(controller.scale, 0.9)
    }
}
