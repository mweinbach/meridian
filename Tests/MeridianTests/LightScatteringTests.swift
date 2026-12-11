import XCTest
@_spi(MeridianShaders) @testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class LightScatteringTests: XCTestCase {
    private let forward = V3(0, 0, -1)
    private let camera = Camera(fovY: 0.52, near: 0.03, far: 60)

    private func lamp(_ gain: Float? = 1) -> PointLight {
        PointLight(position: D3(-4, 0, -10), color: V3(1, 0.7, 0.3), intensity: 4000, radius: 20,
                   cone: SpotCone(direction: V3(1, 0, 0), inner: 0.08, outer: 0.2, scattering: gain))
    }

    private func volume(_ light: PointLight, eye: Camera? = nil) -> LightScattering {
        LightScattering(RenderScene(camera: eye ?? camera, draws: [], fogDensity: 0.01, lights: [light]))
    }

    func testOptInAndFourLightBudgetKeepTheLastBankIndex() throws {
        let old = try JSONDecoder().decode(SpotCone.self, from: Data(#"{"direction":[1,0,0]}"#.utf8))
        XCTAssertNil(old.scattering)
        XCTAssertFalse(lamp(-1).isValid)
        XCTAssertFalse(lamp(8.1).isValid)
        XCTAssertFalse(volume(lamp(nil)).active)
        XCTAssertFalse(volume(lamp(0)).active)
        XCTAssertFalse(volume(PointLight(position: .zero)).active)
        var behind = lamp(8)
        behind.position = D3(0, 0, 1)
        behind.cone?.direction = -forward
        XCTAssertFalse(volume(behind).active)
        behind.cone?.direction = forward
        XCTAssertTrue(volume(behind).active)
        let lights = Array(repeating: lamp(nil), count: 27) + [lamp(0.25), lamp(0.75), lamp(0.125), lamp(1), lamp(0.5)]
        var scene = RenderScene(camera: camera, draws: [], fogDensity: 0.01, lights: lights)
        let words = (0..<4).map { Int(scene.shaftUniform[$0]) }
        XCTAssertEqual(words.map { $0 & 31 }, [30, 28, 31, 27])
        XCTAssertEqual(words.map { Float($0 >> 5) / 4096 }, [1, 0.75, 0.5, 0.25])
        let one = volume(lamp()).radiance(forward, distance: .infinity)
        XCTAssertEqual(LightScattering(scene).radiance(forward, distance: .infinity).x, one.x * 2.5, accuracy: 0.0001)
        scene.fogDensity = 0
        XCTAssertEqual(scene.shaftUniform, .zero)
    }

    func testClippingUsesTheForwardConeAndVisibleSegment() {
        let light = lamp()
        let shaft = volume(light)
        let full = shaft.radiance(forward, distance: 11)
        XCTAssertGreaterThan(full.x, 0.05)
        XCTAssertEqual(shaft.radiance(forward, distance: 9), .zero)
        XCTAssertGreaterThan(shaft.radiance(forward, distance: 10).x, 0)
        XCTAssertLessThan(shaft.radiance(forward, distance: 10).x, full.x)
        XCTAssertEqual(shaft.radiance(forward, distance: .infinity), full)
        XCTAssertEqual(shaft.radiance(forward, distance: 20, origin: V3(0, 1, 0)), .zero)
        var clipped = camera
        clipped.far = 9
        XCTAssertEqual(volume(light, eye: clipped).radiance(forward, distance: .infinity), .zero)
        clipped = camera
        clipped.near = 11
        XCTAssertEqual(volume(light, eye: clipped).radiance(forward, distance: .infinity), .zero)
        var off = light
        off.cone?.direction = V3(-1, 0, 0)
        XCTAssertEqual(volume(off).radiance(forward, distance: 20), .zero)
        off = light
        off.radius = 3.999
        XCTAssertEqual(volume(off).radiance(forward, distance: 20), .zero)
        var far = camera, moved = light
        far.position = D3(1e12, 0, -1e12)
        moved.position += far.position
        XCTAssertEqual(volume(moved, eye: far).radiance(forward, distance: 11), full)
    }

    func testFourSamplesFollowDenseReferenceAcrossConeDegeneracies() {
        // Brute-force world-space integration without analytic cone clipping.
        // Exercise side views, a ray parallel to the cone wall, an observer
        // inside the cone, and a light pointing away from the camera.
        func dense(_ source: PointLight) -> Float {
            let light = LocalLight(source, eye: .zero)
            let step: Float = 30 / 16384
            var sum: Float = 0
            for i in 0..<16384 {
                let depth = camera.near + (Float(i) + 0.5) * step
                let delta = light.center - forward * depth
                let r2 = dot(delta, delta)
                let r = sqrtf(r2)
                let toward = delta / r
                let phase = 1.1764 - 0.84 * dot(toward, forward)
                let fade = saturate(1 - r2 / 400)
                let strength = light.weight(towardLight: toward) * fade * fade / (r2 + 0.0064)
                sum += strength * expf(-0.01 * (depth + r)) / (phase * sqrtf(phase))
            }
            return sum * step * 0.01 * 0.06030 * source.intensity
        }
        for (offset, axis) in [(4.0, V3(1, 0, 0)), (4.0, V3(1, 0.15, 0)),
                               (0.72, V3(sinf(0.2), 0, -cosf(0.2))), (0.0, forward), (0.0, -forward)] {
            var source = lamp()
            source.position.x = -offset
            source.cone?.direction = axis
            let value = volume(source).radiance(forward, distance: 30).x
            let reference = dense(source)
            XCTAssertGreaterThan(reference, 0)
            XCTAssertEqual(value, reference, accuracy: 0.05 * reference)
        }
    }

    func testRainAdvectsContinuouslyAcrossWorldOriginRebases() {
        func sample(_ x: Double, _ drift: Float) -> V3 {
            var eye = camera, source = lamp()
            eye.position.x = x
            source.position.x += x
            let scene = RenderScene(camera: eye, draws: [], fogDensity: 0.01, lights: [source],
                                    weather: Weather(rain: 1), cloudOffset: V2(drift, 0))
            return LightScattering(scene).radiance(forward, distance: .infinity)
        }
        let a = sample(0, 0)
        XCTAssertEqual(sample(4096, 0), a)
        XCTAssertEqual(sample(4095.999, 0).x, sample(4096.001, 0).x, accuracy: 0.001)
        XCTAssertGreaterThan(length(sample(0, 0.04) - a), 0.001)
    }

    func testMirrorDoesNotScatterBehindTheWaterPlane() throws {
        var eye = camera, source = lamp()
        eye.position.y = 1
        source.position = D3(-4, -0.7, -3)
        let surface = Draw(mesh: .cube(), material: Material(kind: .water), offset: V3(0, -1, -10))
        let scene = RenderScene(camera: eye, draws: [surface], fogDensity: 0.01, lights: [source], waterLevel: 0)
        let mirror = try XCTUnwrap(scene.reflection())
        let ray = normalized(V3(0, 0.1, -1))
        XCTAssertGreaterThan(volume(source, eye: mirror.camera).radiance(ray, distance: 30).x, 0)
        XCTAssertEqual(LightScattering(mirror).radiance(ray, distance: 30), .zero)
    }

    func testLongColumnsAverageRainPocketsAroundAnOnAxisBeacon() {
        let source = PointLight(position: D3(0, 0, -50), intensity: 14800, radius: 225,
                                cone: SpotCone(direction: -forward, inner: 0.032, outer: 0.084, scattering: 0.64))
        let clear = volume(source)
        let rainy = LightScattering(RenderScene(camera: camera, draws: [], fogDensity: 0.01,
                                                 lights: [source], weather: Weather(rain: 1)))
        for i in 0...10 {
            let ray = normalized(V3(Float(i) * 0.003, 0, -1))
            let glow = clear.radiance(ray, distance: .infinity).x
            XCTAssertGreaterThan(glow, 0)
            XCTAssertEqual(rainy.radiance(ray, distance: .infinity).x, glow, accuracy: 0.055 * glow)
        }
    }

    func testViewRayStopsAtForegroundAcrossRenderers() throws {
        let wall = Draw(mesh: .cube(), material: Material(color: .zero, metallic: 1),
                        offset: V3(-1.2, 0, -4.5), scale: V3(2.9, 4, 0.25))
        let black = EnvironmentProbe(panorama: try Texture2D(width: 1, height: 1, pixels: [.zero]))
        func scene(_ covered: Bool, _ gain: Float?) -> RenderScene {
            var eye = camera, source = lamp(gain)
            eye.position = D3(1e12 + 37, 5, -1e12 + 11)
            source.position += eye.position
            var scene = RenderScene(camera: eye, draws: covered ? [wall] : [], sunColor: .zero,
                                    fogDensity: 0.01, lights: [source], weather: Weather(rain: 0.45),
                                    cloudOffset: V2(0.48, -0.3))
            scene.imageLighting = ImageLighting(probe: black, sky: SkyLight(map: "black"))
            return scene
        }
        let settings = try RenderSettings(width: 33, height: 25)
        let center = 12 * 33 + 16
        let expected = LightScattering(scene(false, 1)).radiance(forward, distance: .infinity)
        func check(_ render: (RenderScene) throws -> HDRFrame) throws {
            let empty = try render(scene(false, 1))
            let off = try render(scene(true, nil))
            let on = try render(scene(true, 1))
            XCTAssertTrue(on.pixels.allSatisfy { length($0).isFinite })
            XCTAssertLessThan(length(empty.pixels[center] - expected), 0.002)
            XCTAssertLessThan(length(on.pixels[center] - off.pixels[center]), 0.001)
            XCTAssertGreaterThan(on.pixels[center + 6].x, off.pixels[center + 6].x + 0.02)
            XCTAssertLessThan(length(on.pixels[22] - off.pixels[22]), 0.001)
        }
        let raster = SoftwareRenderer(), rays = RayRenderer()
        try check { raster.render($0, settings: settings) }
        try check { try rays.render($0, settings: settings, samples: 1, bounces: 1) }
        #if canImport(MetalKit)
        if let gpu = MTLCreateSystemDefaultDevice() {
            let metal = try MetalRenderer()
            try check { try metal.render($0, settings: settings) }
            #if os(macOS)
            if gpu.supportsRaytracing {
                let path = try MetalRayRenderer()
                try check { try path.render($0, settings: settings, samples: 1, bounces: 1) }
            }
            #endif
        }
        #endif
    }
}
