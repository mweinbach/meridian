#if os(macOS)
import Metal
import XCTest
@testable import Meridian

final class MetalRayTests: XCTestCase {
    private func renderer() throws -> MetalRayRenderer {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
              device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 else {
            throw XCTSkip("No ray-tracing Metal device")
        }
        return try MetalRayRenderer()
    }

    private func quad() -> Mesh {
        let vertices = [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)].map {
            Vertex(position: V3($0.x, $0.y, 0), normal: V3(0, 0, 1), uv: ($0 + 1) * 0.5)
        }
        return Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3])
    }

    func testSharedMeshCutoutsNearClipAndHDRReadback() throws {
        let renderer = try renderer(), mesh = quad()
        let camera = Camera(position: D3(1e12, 1, -1e12), near: 0.1)
        let settings = try RenderSettings(width: 26, height: 14, scale: 0.5, exposure: -18)
        let back = Draw(mesh: mesh, material: Material(color: .zero, metallic: 1, emission: V3(9, 0, 0)),
                        offset: V3(0, 0, -3), scale: V3(5, 3, 1))
        let clipped = Draw(mesh: mesh, material: Material(emission: V3(0, 0, 80)), offset: V3(0, 0, -0.01))
        for alpha: Float in [0.25, 0.75, 0.25] {
            let texture = try Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, alpha)])
            let material = Material(color: .zero, metallic: 1, emission: V3(0, 5, 0), albedo: texture, alphaCutoff: 0.5)
            let front = Draw(mesh: mesh, material: material, offset: V3(0, 0, -2), scale: V3(-2, 2, 1))
            let scene = RenderScene(camera: camera, draws: [back, clipped, front], sunColor: .zero, fogDensity: 0)
            let frame = try renderer.render(scene, settings: settings, samples: 1, bounces: 1)
            XCTAssertEqual(frame.width, 13)
            XCTAssertEqual(frame.height, 7)
            let center = frame.pixels[3 * 13 + 6]
            XCTAssertEqual(center.x, alpha < 0.5 ? 9 : 0, accuracy: 0.05)
            XCTAssertEqual(center.y, alpha < 0.5 ? 0 : 5, accuracy: 0.05)
            XCTAssertLessThan(center.z, 0.1)
        }
        let empty = RenderScene(camera: Camera(), draws: [], sunDirection: V3(0, 0, -1))
        let one = try RenderSettings(width: 1, height: 1)
        XCTAssertGreaterThan(try renderer.render(empty, settings: one, samples: 1, bounces: 1).pixels[0].x, 70)
        XCTAssertThrowsError(try renderer.render(empty, settings: one, samples: 0, bounces: 1))
        XCTAssertThrowsError(try renderer.render(empty, settings: one, samples: 1, bounces: 17))
    }

    func testOffscreenCutoutShadowsLightAtLargeWorldOrigin() throws {
        let renderer = try renderer(), mesh = quad()
        let camera = Camera(position: D3(-1e12, 2, 1e12), fovY: 0.02)
        let wall = Draw(mesh: mesh, material: Material(), offset: V3(0, 0, -4))
        let light = PointLight(position: camera.position + D3(3, 0, -1), intensity: 360, radius: 20)
        func center(_ alpha: Float) throws -> V3 {
            let image = try Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, alpha)])
            let blocker = Draw(mesh: mesh, material: Material(color: .zero, albedo: image, alphaCutoff: 0.5),
                               offset: V3(1.5, 0, -2.5), scale: V3(repeating: 0.6))
            let scene = RenderScene(camera: camera, draws: [wall, blocker], sunColor: .zero, fogDensity: 0, lights: [light])
            let frame = try renderer.render(scene, settings: RenderSettings(width: 3, height: 3), samples: 32, bounces: 1)
            return frame.pixels[4]
        }
        let lit = try center(0.2), shaded = try center(0.9)
        XCTAssertGreaterThan(lit.x, shaded.x + 2)
        XCTAssertGreaterThan(lit.y, shaded.y + 2)
    }

    func testDenoisingSmoothsDiffuseNoiseWithoutSmearingEmissionOrChangingRawCaptures() throws {
        let renderer = try renderer(), mesh = quad()
        let wall = Draw(mesh: mesh, material: Material(color: V3(0.08, 0.25, 0.9)),
                        offset: V3(-1, 0, -2), scale: V3(1, 2, 1))
        let sign = Draw(mesh: mesh, material: Material(color: .zero, metallic: 1, emission: V3(18, 0, 0)),
                        offset: V3(1, 0, -2), scale: V3(1, 2, 1))
        let scene = RenderScene(camera: Camera(fovY: 0.65), draws: [wall, sign], sunColor: .zero, fogDensity: 0)
        let settings = try RenderSettings(width: 64, height: 32)
        func noise(_ image: HDRFrame) -> Float {
            var difference: Float = 0
            for y in 2..<30 {
                for x in 2..<30 {
                    let i = y * image.width + x
                    difference += abs(image.pixels[i].z - image.pixels[i + 1].z)
                }
            }
            return difference
        }
        for samples in [1, 24] {
            let raw = try renderer.render(scene, settings: settings, samples: samples, bounces: 1)
            let clean = try renderer.render(scene, settings: settings, samples: samples, bounces: 1, denoise: true)
            XCTAssertLessThan(noise(clean), noise(raw) * 0.55)
            for y in 0..<32 {
                let boundary = y * 64 + 32
                XCTAssertLessThan(length(clean.pixels[boundary] - raw.pixels[boundary]), 0.0001)
                XCTAssertLessThan(clean.pixels[boundary - 1].x, 0.6)
            }
            let again = try renderer.render(scene, settings: settings, samples: samples, bounces: 1)
            XCTAssertEqual(raw.pixels, again.pixels)
        }
    }

    func testTwoGlossyReflectionsReachEmitterBehindCamera() throws {
        let renderer = try renderer(), mesh = quad()
        let mirror = Material(metallic: 1, roughness: 0.05)
        let first = Draw(mesh: mesh, material: mirror, offset: V3(0, 0, -3), yaw: -.pi / 4)
        let second = Draw(mesh: mesh, material: mirror, offset: V3(5, 0, -3), yaw: .pi / 4)
        let panel = Draw(mesh: mesh, material: Material(color: .zero, emission: V3(12, 0, 0)), offset: V3(5, 0, 1))
        let settings = try RenderSettings(width: 3, height: 3)
        func capture(_ draws: [Draw]) throws -> V3 {
            let scene = RenderScene(camera: Camera(fovY: 0.02), draws: draws, sunColor: .zero, fogDensity: 0)
            return try renderer.render(scene, settings: settings, samples: 32, bounces: 2).pixels[4]
        }
        let reflected = try capture([first, second, panel])
        let sky = try capture([first, second])
        XCTAssertGreaterThan(reflected.x, sky.x + 7)
        XCTAssertLessThan(reflected.y, 1)
        XCTAssertEqual(try capture([first, second, panel]), reflected)
    }
}
#endif
