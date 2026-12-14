#if os(macOS)
import Metal
import XCTest
@testable import Meridian

/// The Metal path tracer against the CPU one, for light that has to be
/// sampled to be found: a mapped emitter and a small sun in a panorama.
final class MetalRayLightTests: XCTestCase {
    private func renderer() throws -> MetalRayRenderer {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
              device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 else {
            throw XCTSkip("No ray-tracing Metal device")
        }
        return try MetalRayRenderer()
    }

    private func mean(_ frame: HDRFrame) -> Float { EmissionRoom.mean(frame) }

    /// Spread of the green channel over a wall that is evenly lit, relative to its mean.
    private func noise(_ frame: HDRFrame) -> Float {
        let m = mean(frame)
        let variance = frame.pixels.reduce(Float(0)) { $0 + ($1.y - m) * ($1.y - m) } / Float(frame.pixels.count)
        return variance.squareRoot() / max(m, 1e-6)
    }

    func testEmissionMappedPanelLightsTheRoomAsOnTheCPU() throws {
        let metal = try renderer()
        let settings = try RenderSettings(width: 16, height: 16)
        for walls in [V3.zero, V3(repeating: 0.8)] {
            let scene = EmissionRoom.scene(walls: walls, panel: try EmissionRoom.mapped())
            let reference = mean(try RayRenderer().render(scene, settings: settings, samples: 64, bounces: 6))
            let traced = mean(try metal.render(scene, settings: settings, samples: 64, bounces: 6))
            XCTAssertEqual(traced, reference, accuracy: reference * 0.05, "walls \(walls.x)")
        }
        // Looking at the panel shows the map itself, bright half and dark half.
        let towards = RenderScene(camera: Camera(yaw: .pi, fovY: 0.3), draws: EmissionRoom.scene(walls: .zero, panel: try EmissionRoom.mapped()).draws,
                                  sunColor: .zero, fogDensity: 0)
        let wide = try RenderSettings(width: 32, height: 8)
        let frame = try metal.render(towards, settings: wide, samples: 4, bounces: 1)
        let cpu = try RayRenderer().render(towards, settings: wide, samples: 4, bounces: 1)
        for x in [8, 23] {
            XCTAssertEqual(frame.pixels[4 * 32 + x].y, cpu.pixels[4 * 32 + x].y, accuracy: 0.5, "column \(x)")
        }
        XCTAssertGreaterThan(max(frame.pixels[4 * 32 + 8].y, frame.pixels[4 * 32 + 23].y), 30)
        XCTAssertLessThan(min(frame.pixels[4 * 32 + 8].y, frame.pixels[4 * 32 + 23].y), 1)
    }

    /// A dim sky with a sun two texels wide, in front of a wall. Without
    /// sampling the map the sun is found by one scattered ray in hundreds.
    func testSmallSunInAPanoramaIsSampledAsOnTheCPU() throws {
        let metal = try renderer()
        let width = 64, height = 32
        // Find the sun's texel by lighting the wall's normal with a map that stores its own coordinates.
        let coordinates = (0..<(width * height)).map { V4(Float($0 % width), Float($0 / width), 0, 1) }
        let locator = ImageLighting(probe: try EnvironmentProbe(panorama: Texture2D(width: width, height: height, pixels: coordinates)),
                                    sky: SkyLight(map: "Locator"))
        let towards = normalized(V3(0.3, 0.5, 1))
        let found = locator.radiance(towards)
        let column = Int(found.x.rounded()), row = Int(found.y.rounded())
        var pixels = [V4](repeating: V4(0.05, 0.05, 0.05, 1), count: width * height)
        for y in row...(row + 1) { for x in column...(column + 1) { pixels[y * width + x] = V4(3000, 3000, 3000, 1) } }
        let lighting = ImageLighting(probe: try EnvironmentProbe(panorama: Texture2D(width: width, height: height, pixels: pixels)),
                                     sky: SkyLight(map: "Sun"))
        XCTAssertGreaterThan(lighting.radiance(towards).y, 500)
        let wall = Draw(mesh: EmissionRoom.quad(V3(-4, -4, -3), V3(4, -4, -3), V3(4, 4, -3), V3(-4, 4, -3), normal: V3(0, 0, 1)),
                        material: Material(color: V3(repeating: 0.8), roughness: 1), offset: .zero)
        var scene = RenderScene(camera: Camera(fovY: 0.1), draws: [wall], sunColor: .zero, fogDensity: 0)
        scene.imageLighting = lighting
        let settings = try RenderSettings(width: 24, height: 24)
        let cpu = RayRenderer()
        let reference = try cpu.render(scene, settings: settings, samples: 32, bounces: 2)
        cpu.samplesLights = false
        let scattered = try cpu.render(scene, settings: settings, samples: 32, bounces: 2)
        let traced = try metal.render(scene, settings: settings, samples: 32, bounces: 2)
        XCTAssertEqual(mean(traced), mean(reference), accuracy: mean(reference) * 0.05)
        XCTAssertLessThan(noise(traced), noise(reference) * 1.5 + 0.01)
        XCTAssertLessThan(noise(traced), noise(scattered) * 0.25)
    }
    func testLampInChromeAtTheLastVertexIsSteadyAsOnTheCPU() throws {
        let metal = try renderer()
        let settings = try RenderSettings(width: 32, height: 32)
        let lamps = MirrorRoom.lamps(try metal.render(MirrorRoom.scene, settings: settings, samples: 8, bounces: 1))
        let reference = MirrorRoom.lamps(try RayRenderer().render(MirrorRoom.scene, settings: settings, samples: 8, bounces: 1))
        let lamp = MirrorRoom.radiance, count = Float(lamps.count)
        XCTAssertEqual(lamps.reduce(0, +) / count, reference.reduce(0, +) / count, accuracy: lamp * 0.05)
        XCTAssertLessThan(lamps.max()!, lamp * 2)
        XCTAssertGreaterThan(lamps.min()!, lamp * 0.25)
    }

    /// A tight clamp leaves the panel's direct light on the floor and takes
    /// the light bounced off the white walls, on both tracers alike.
    func testClampRemovesBouncedLightAsOnTheCPU() throws {
        let metal = try renderer(), cpu = RayRenderer()
        let settings = try RenderSettings(width: 16, height: 16)
        let white = EmissionRoom.scene(walls: V3(repeating: 0.8), panel: EmissionRoom.plain)
        let free = mean(try metal.render(white, settings: settings, samples: 64, bounces: 6))
        for limit: Float in [0.001, 0.5] {
            metal.clamp = limit
            cpu.clamp = limit
            let traced = mean(try metal.render(white, settings: settings, samples: 64, bounces: 6))
            let reference = mean(try cpu.render(white, settings: settings, samples: 64, bounces: 6))
            XCTAssertEqual(traced, reference, accuracy: reference * 0.05, "clamp \(limit)")
            XCTAssertLessThan(traced, free * 0.9, "clamp \(limit)")
        }
        metal.clamp = nil
        XCTAssertEqual(mean(try metal.render(white, settings: settings, samples: 64, bounces: 6)), free, accuracy: free * 0.001)
    }
    /// A panel standing square to the wall it lights, so most of the wall sees
    /// it at a grazing angle. The shadow ray to a point on the panel must not
    /// be stopped by the panel itself.
    func testPanelSeenAtAGrazingAngleLightsAsOnTheCPU() throws {
        let metal = try renderer()
        let dark = Material(color: .zero, roughness: 1)
        var draws = EmissionRoom.scene(walls: .zero, panel: dark).draws
        for (x, tilt): (Float, Float) in [(-1.5, 0), (1.6, 0.35)] {
            draws.append(Draw(mesh: EmissionRoom.quad(V3(x, -0.5, -0.9), V3(x + tilt, -0.5, 0.1), V3(x + tilt, 0.5, 0.1),
                                                      V3(x, 0.5, -0.9), normal: V3(x < 0 ? 1 : -1, 0, 0)),
                              material: EmissionRoom.plain, offset: V3(0.013, 0.007, -0.021)))
        }
        let scene = RenderScene(camera: Camera(fovY: 1.2), draws: draws, sunColor: .zero, fogDensity: 0)
        let settings = try RenderSettings(width: 32, height: 16)
        let traced = try metal.render(scene, settings: settings, samples: 128, bounces: 1)
        let reference = try RayRenderer().render(scene, settings: settings, samples: 128, bounces: 1)
        for band in 0..<8 {
            func level(_ frame: HDRFrame) -> Float {
                (0..<16).reduce(Float(0)) { sum, y in sum + (0..<4).reduce(Float(0)) { $0 + frame.pixels[y * 32 + band * 4 + $1].y } } / 64
            }
            XCTAssertEqual(level(traced), level(reference), accuracy: level(reference) * 0.06 + mean(reference) * 0.02, "band \(band)")
        }
    }
}
#endif
