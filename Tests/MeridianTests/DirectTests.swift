#if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
import XCTest
@testable import Meridian

final class DirectTests: XCTestCase {
    private func splitScene(swapped: Bool, waterLevel: Double? = nil) throws -> RenderScene {
        let vertices = [V3(-1, -1, 0), V3(1, -1, 0), V3(1, 1, 0), V3(-1, 1, 0)].map {
            Vertex(position: $0, normal: V3(0, 0, 1), uv: V2($0.x, $0.y))
        }
        let mesh = Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3])
        func panel(_ x: Float, _ emission: V3) -> Draw {
            Draw(mesh: mesh, material: Material(color: .zero, metallic: 1, emission: emission),
                 offset: V3(x, 0, -3), scale: V3(2, 3, 1))
        }
        // The nearer cutout and farther opaque sheet must both leave the split visible.
        let mask = try Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, 0)])
        let front = Draw(mesh: mesh, material: Material(emission: V3(0, 0, 8), albedo: mask, alphaCutoff: 0.5),
                         offset: V3(0, 0, -1), scale: V3(4, 4, 1))
        let back = Draw(mesh: mesh, material: Material(emission: V3(0, 0, 8)),
                        offset: V3(0, 0, -6), scale: V3(8, 8, 1))
        let x: Float = swapped ? 2 : -2
        return RenderScene(camera: Camera(), draws: [panel(x, V3(6, 0, 0)), panel(-x, V3(0, 3, 0)), front, back],
                           sunColor: .zero, fogDensity: 0, waterLevel: waterLevel)
    }

    private func checkPanels(_ frame: HDRFrame, swapped: Bool, tolerance: Float) {
        for y in [frame.height / 4, frame.height * 3 / 4] {
            let left = frame.pixels[y * frame.width + frame.width / 4]
            let right = frame.pixels[y * frame.width + frame.width * 3 / 4]
            let (red, green) = swapped ? (right, left) : (left, right)
            XCTAssertEqual(red.x, 6, accuracy: tolerance)
            XCTAssertEqual(green.y, 3, accuracy: tolerance)
            XCTAssertLessThan(abs(red.y) + abs(red.z), tolerance)
            XCTAssertLessThan(abs(green.x) + abs(green.z), tolerance)
        }
    }

    func testHDRDepthAndCutoutsAcrossResizeAndPaddedRows() throws {
        guard #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported else {
            throw XCTSkip("Metal 4.1 unavailable")
        }
        let renderer = try DirectMetalRenderer()
        for swapped in [false, true] {
            let settings = try RenderSettings(width: swapped ? 158 : 194, height: 106, scale: 0.5, exposure: -8)
            let frame = try renderer.render(splitScene(swapped: swapped), settings: settings)
            XCTAssertEqual(frame.width, settings.renderWidth)
            XCTAssertEqual(frame.height, settings.renderHeight)
            checkPanels(frame, swapped: swapped, tolerance: 0.05)
        }
    }

    func testBloomFollowsHDRSourceWithAndWithoutMetalFX() throws {
        guard #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported else {
            throw XCTSkip("Metal 4.1 unavailable")
        }
        let renderer = try DirectMetalRenderer()
        let settings = try RenderSettings(width: 512, height: 288, scale: 0.5, exposure: -8)
        for scale in [false, true] where !scale || DirectMetalRenderer.supportsMetalFX {
            for swapped in [false, true] {
                let scene = try splitScene(swapped: swapped, waterLevel: 0)
                let frame = try renderer.render(scene, settings: settings, metalFX: scale)
                XCTAssertEqual(frame.width, scale ? settings.width : settings.renderWidth)
                let center = (frame.height / 2) * frame.width + frame.width / 2
                let direction = swapped ? -1 : 1
                let near = frame.pixels[center + 12 * direction]
                let far = frame.pixels[center + 80 * direction]
                XCTAssertGreaterThan(near.x, far.x + 0.002)
                XCTAssertGreaterThan(near.y, 2.8)
            }
        }
    }

    func testMetalFXResolvesLinearHDRAndUpdatesOutput() throws {
        guard #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.supportsMetalFX else {
            throw XCTSkip("Metal 4 FX spatial scaling unavailable")
        }
        let renderer = try DirectMetalRenderer()
        let native = try RenderSettings(width: 512, height: 288)
        let scene = try splitScene(swapped: false)
        XCTAssertThrowsError(try renderer.render(scene, settings: native, metalFX: true))
        for (width, swapped) in [(512, false), (512, true), (640, false)] {
            let settings = try RenderSettings(width: width, height: width * 9 / 16, scale: 0.5, exposure: -8)
            let frame = try renderer.render(splitScene(swapped: swapped), settings: settings, metalFX: true)
            XCTAssertEqual(frame.width, settings.width)
            XCTAssertEqual(frame.height, settings.height)
            checkPanels(frame, swapped: swapped, tolerance: 0.3)
        }
    }
}
#endif
