import XCTest
import Meridian
@testable import MeridianAndroid

final class AndroidHostTests: XCTestCase {
    func testGPUSizingKeepsOutputNativeAndRecoversAfterSlowFrames() throws {
        let layout = try XCTUnwrap(SurfaceLayout(width: 2400, height: 1080))
        var resolution = try MobileResolution(layout)
        XCTAssertEqual(resolution.settings.renderWidth, 1280)
        XCTAssertEqual(resolution.settings.renderHeight, 576)
        for _ in 0..<64 { try resolution.update(seconds: 0.05) }
        XCTAssertEqual(resolution.settings.renderWidth, 640)
        for _ in 0..<160 { try resolution.update(seconds: 0.006) }
        XCTAssertEqual(resolution.settings.renderWidth, 1536)
        XCTAssertEqual(resolution.settings.width, 2400)
        XCTAssertEqual(resolution.settings.height, 1080)
        XCTAssertEqual(layout.settings.width, 640)
    }

    func testCrossedPointersKeepTheirSticksAndReleaseIndependently() {
        var navigation = TouchNavigation()
        let size = V2(1000, 500)
        navigation.press(id: 9, at: V2(250, 250), in: size)
        navigation.press(id: 2, at: V2(750, 250), in: size)
        navigation.move(id: 2, to: V2(200, 50))
        navigation.move(id: 9, to: V2(800, 50))
        let input = navigation.input
        XCTAssertGreaterThan(input.move.x, 0)
        XCTAssertGreaterThan(input.move.z, 0)
        XCTAssertLessThan(input.look.x, 0)
        XCTAssertGreaterThan(input.look.y, 0)
        navigation.release(id: 9)
        XCTAssertEqual(navigation.input.move, .zero)
        XCTAssertEqual(navigation.input.look, input.look)
        navigation.move(id: 2, to: V2(751, 251))
        XCTAssertEqual(navigation.input.look, .zero)
    }

    func testLiftDoesNotHijackTravelAfterFingerIndexChanges() {
        let size = V2(1920, 1080)
        var navigation = TouchNavigation()
        navigation.press(id: 4, at: V2(100, 600), in: size)
        navigation.press(id: 7, at: V2(600, 600), in: size)
        navigation.release(id: 4)
        navigation.move(id: 7, to: V2(600, 50))
        XCTAssertGreaterThan(navigation.input.move.y, 0)
        XCTAssertEqual(navigation.input.move.z, 0)
        navigation.release(id: 7)
        XCTAssertEqual(navigation.input.move, .zero)
    }

    func testRotatedWindowKeepsPhysicalCoordinatesForTouches() throws {
        let layout = try XCTUnwrap(SurfaceLayout(width: 1080, height: 2160))
        XCTAssertEqual(layout.windowSize, V2(1080, 2160))
        XCTAssertEqual(layout.settings.width * 2, layout.settings.height)
        XCTAssertLessThan(layout.settings.height, 2160)
        XCTAssertNil(SurfaceLayout(width: 0, height: 2160))
    }

    func testRGBAWritesSkipPaddingMeasuredInPixels() throws {
        let layout = try XCTUnwrap(SurfaceLayout(width: 2, height: 2))
        let pixels = [UInt8](0..<16)
        var memory = [UInt8](repeating: 255, count: 24)
        memory.withUnsafeMutableBytes { bytes in
            layout.writeRGBA(pixels, to: bytes.baseAddress!, stride: 3)
        }
        let padding = [UInt8](repeating: 255, count: 4)
        XCTAssertEqual(memory, Array(pixels.prefix(8)) + padding + Array(pixels.suffix(8)) + padding)
    }
}
