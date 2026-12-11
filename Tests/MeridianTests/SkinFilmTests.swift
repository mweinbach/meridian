import XCTest
@testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class SkinFilmTests: XCTestCase {
    private let n = V3(0, 0, 1)

    func testOptInRecoveryUsesSceneClockAndSurvivesRestore() throws {
        let game = Game(terrain: false)
        XCTAssertEqual(game.scene().skinUniform, .zero)
        let settings = SkinSettings(initialOil: 0.1, oil: 0.9, halfTime: 2, oilMap: true)
        XCTAssertEqual(settings.coverage(at: 0), 0.1)
        XCTAssertEqual(settings.coverage(at: 2), 0.5, accuracy: 1e-6)
        XCTAssertEqual(settings.coverage(at: 4), 0.7, accuracy: 1e-6)
        XCTAssertEqual(settings.coverage(at: 600), 0.9, accuracy: 1e-6)
        XCTAssertEqual(try JSONDecoder().decode(SkinSettings.self, from: Data("{}".utf8)), SkinSettings())
        game.environment.skin = settings
        game.environment.weather = Weather(wetness: 0.3)
        game.step(ticks: 120)
        let uniform = game.scene().skinUniform
        XCTAssertEqual(uniform.x, 0)
        XCTAssertEqual(uniform.y, 0.5, accuracy: 1e-6)
        XCTAssertEqual(uniform.z, 0.3)
        XCTAssertEqual(uniform.w, 1)
        let restored = Game()
        try restored.load(game.save())
        XCTAssertEqual(restored.scene().skinUniform, uniform)
        for invalid in [SkinSettings(initialOil: -0.1), SkinSettings(oil: 1.1),
                        SkinSettings(halfTime: 0), SkinSettings(halfTime: .infinity)] {
            game.environment.skin = invalid
            XCTAssertFalse(game.environment.isValid)
        }
    }

    func testLinearOilMapAndRainLeavePigmentAndPoreDetailIntact() throws {
        let texels = [V4(1, 0.42, 0, 1), V4(1, 0.42, 1, 1), V4(1, 0.42, 1, 0), V4(1, 0.42, 1, 0.5)]
        let map = try Texture2D(width: 4, height: 1, pixels: texels)
        let face = Material(color: V3(0.51, 0.22, 0.14), roughness: 1, kind: .skin, orm: map)
        func sample(_ i: Int, wet: Float = 0) -> SoftwareSurface {
            let uv = SoftwareUV(uv: V2((Float(i) + 0.5) / 4, 0.5), dx: .zero, dy: .zero)
            var s = SoftwareSurface(face, n, uv, skin: V4(0, 1, wet, 1))
            s.applyWeather(wet)
            return s
        }
        let dry = sample(0), oily = sample(1), wet = sample(1, wet: 1)
        XCTAssertEqual(oily.base, dry.base)
        XCTAssertEqual(wet.base, dry.base)
        XCTAssertEqual(wet.roughness, dry.roughness)
        XCTAssertNil(sample(2).character.film)
        XCTAssertEqual(sample(3).character.mask, 0.5)
        let film = try XCTUnwrap(oily.character.film)
        let water = try XCTUnwrap(wet.character.film)
        XCTAssertGreaterThan(film.weight, try XCTUnwrap(dry.character.film).weight)
        XCTAssertGreaterThan(water.weight, film.weight)
        XCTAssertLessThan(water.f0, film.f0)
        var distant = oily
        distant.filterNormal(V3(0.5, 0.5, 0.86))
        let before = oily.roughness * oily.roughness
        let after = distant.roughness * distant.roughness
        XCTAssertGreaterThan(after, before)
        XCTAssertEqual(film.alpha(after) - film.alpha(before), after - before, accuracy: 1e-6)
    }

    func testWhiteFurnaceAndWarmTerminator() {
        for controls in [V4(0, 0, 0, 1), V4(1, 0, 0, 1), V4(1, 0, 1, 1)] {
            let film = SkinFilm(controls, potential: 1, roughness: 0.42, up: 1)
            let skin = CharacterLighting(kind: .skin, mask: 1, film: film)
            func response(_ z: Float) -> V3 {
                let l = V3(max(0, 1 - z * z).squareRoot(), 0, z)
                return skin.response(.zero, base: V3(repeating: 1), normal: n, view: n, light: l, roughness: 0.42)
            }
            let edge = response(0)
            XCTAssertGreaterThan(edge.x, edge.y)
            XCTAssertGreaterThan(edge.y, edge.z)
            // At normal view the integrand is rotationally symmetric. Include
            // the back hemisphere, where the normalized wrap also contributes.
            let count = 4096
            var energy = V3.zero
            for i in 0..<count { energy += response(2 * (Float(i) + 0.5) / Float(count) - 1) }
            energy *= 4 * Float.pi / Float(count)
            XCTAssertGreaterThan(energy.min(), 0.96)
            XCTAssertLessThan(energy.max(), 1.005)

            // Grazing views no longer have rotational symmetry. Sampling the
            // full azimuth catches an overly bright diffuse rim under the film.
            let view = RayFrame.spherical(0.25, 0)
            var rim = V3.zero
            for y in 0..<64 {
                let z = (Float(y) + 0.5) / 32 - 1
                for x in 0..<128 {
                    let light = RayFrame.spherical(z, (Float(x) + 0.5) * .pi / 64)
                    rim += skin.response(.zero, base: V3(repeating: 1), normal: n, view: view,
                                         light: light, roughness: 0.42)
                }
            }
            rim *= 4 * Float.pi / (64 * 128)
            XCTAssertGreaterThan(rim.min(), 0.8)
            XCTAssertLessThan(rim.max(), 1.005)
        }
    }

    func testRaySamplingAndDensityAgreeOnTheTwoHighlightWidths() throws {
        let uv = SoftwareUV(uv: .zero, dx: .zero, dy: .zero)
        let material = Material(color: .zero, roughness: 0.5, kind: .skin)
        let surface = SoftwareSurface(material, n, uv, skin: V4(1, 0, 0, 1))
        let bsdf = RayBSDF(surface, view: n, water: false)
        let film = try XCTUnwrap(surface.character.film)
        let threshold: Float = 0.98
        // At normal view the GGX VNDF has this closed-form cone probability.
        func cone(_ alpha: Float) -> Float {
            (1 - threshold) / (1 - threshold + alpha * alpha * (1 + threshold))
        }
        let expected = cone(bsdf.alpha) * (1 - film.weight) + cone(film.alpha(bsdf.alpha)) * film.weight
        var rng = RaySampler(pixel: 17, sample: 0)
        var count = 0
        for _ in 0..<8192 where bsdf.sample(&rng).direction.z > threshold { count += 1 }
        XCTAssertEqual(Float(count) / 8192, expected, accuracy: 0.016)
        var density: Float = 0
        for i in 0..<256 {
            let z = threshold + (1 - threshold) * (Float(i) + 0.5) / 256
            density += bsdf.evaluate(RayFrame.spherical(z, 0)).pdf
        }
        XCTAssertEqual(density * (2 * .pi * (1 - threshold) / 256), expected, accuracy: 0.0001)
    }

    func testHighlightsBuildOnlyInPaintedRegionsAcrossRenderers() throws {
        let map = try Texture2D(width: 4, height: 1, pixels: [0, 0, 1, 1].map { V4(1, 0.42, $0, 1) })
        let corners = [V2(0, 0), V2(1, 0), V2(1, 1), V2(0, 1)]
        let vertices = corners.map { Vertex(position: V3(($0 - 0.5) * 0.4, 0), normal: n, uv: $0) }
        let mesh = Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3])
        let face = Material(color: V3(0.5, 0.22, 0.13), roughness: 1, kind: .skin, orm: map)
        let draw = Draw(mesh: mesh, material: face, offset: V3(0, 0, -1))
        func scene(time: Float, wetness: Float = 0) -> RenderScene {
            var scene = RenderScene(camera: Camera(fovY: 0.24), draws: [draw], sunDirection: n,
                                    sunColor: V3(repeating: 5), fogDensity: 0, time: time, weather: Weather(wetness: wetness))
            scene.skin = SkinSettings(initialOil: 0, oil: 1, halfTime: 1, oilMap: true)
            return scene
        }
        let settings = try RenderSettings(width: 48, height: 32)
        func patch(_ frame: HDRFrame, _ x: Int) -> Float {
            var sum: Float = 0
            for y in 12..<20 {
                for i in x..<(x + 6) { sum += rayLuminance(frame.pixels[y * frame.width + i]) }
            }
            return sum / 48
        }
        func check(_ render: (RenderScene) throws -> HDRFrame) throws {
            let bare = try render(scene(time: 0))
            let oily = try render(scene(time: 12))
            let wet = try render(scene(time: 12, wetness: 1))
            for frame in [bare, oily, wet] { XCTAssertTrue(frame.pixels.allSatisfy { length($0).isFinite }) }
            XCTAssertEqual(patch(oily, 8), patch(bare, 8), accuracy: 0.015)
            XCTAssertGreaterThan(patch(oily, 34), patch(bare, 34) * 1.35)
            XCTAssertGreaterThan(patch(wet, 8), patch(oily, 8) * 1.05)
        }
        func checkProbe(_ render: (RenderScene) throws -> HDRFrame) throws {
            // A tiny rectangular light straddles the panorama seam behind
            // the camera. Only the smoother lobe resolves the bright source.
            var pixels = [V4](repeating: .zero, count: 64 * 32)
            for y in 15...16 { for x in [0, 63] { pixels[64 * y + x] = V4(40, 40, 40, 1) } }
            let probe = EnvironmentProbe(panorama: try Texture2D(width: 64, height: 32, pixels: pixels))
            func lit(_ time: Float) throws -> HDRFrame {
                var frame = scene(time: time)
                frame.sunColor = .zero
                frame.imageLighting = ImageLighting(probe: probe, sky: SkyLight(map: "window"))
                return try render(frame)
            }
            let dry = try lit(0), oily = try lit(12)
            XCTAssertEqual(patch(oily, 8), patch(dry, 8), accuracy: 0.002)
            XCTAssertGreaterThan(patch(oily, 34), patch(dry, 34) * 1.15)
        }
        let raster = SoftwareRenderer(), path = RayRenderer()
        try check { raster.render($0, settings: settings) }
        try checkProbe { raster.render($0, settings: settings) }
        try check { try path.render($0, settings: settings, samples: 4, bounces: 1) }
        #if canImport(MetalKit)
        if let device = MTLCreateSystemDefaultDevice() {
            let metal = try MetalRenderer()
            try check { try metal.render($0, settings: settings) }
            try checkProbe { try metal.render($0, settings: settings) }
            #if os(macOS)
            if device.supportsRaytracing {
                let traced = try MetalRayRenderer()
                try check { try traced.render($0, settings: settings, samples: 4, bounces: 1) }
            }
            #endif
        }
        #endif
    }
}
