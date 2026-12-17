import XCTest
import Foundation
@testable import Meridian

/// Generated and captured environments lighting a scene in the renderers.
final class EnvironmentLightingTests: XCTestCase {
    /// The image as the renderer sees it after writing and reloading it.
    static func lighting(_ image: HDRFrame) throws -> ImageLighting {
        let probe = try EnvironmentProbe(file: EnvironmentRecipe.encode(image, exr: true, pixelType: .float))
        return ImageLighting(probe: probe, sky: SkyLight(map: "Test"))
    }

    /// A camera 10 m above the floor looking (all but) straight down: image
    /// right is +X and image up is -Z, and the frame spans about 6.2 m.
    /// Draw offsets in a RenderScene are relative to the camera.
    private func overhead(_ draws: [Draw], _ image: HDRFrame) throws -> RenderScene {
        var scene = RenderScene(camera: Camera(pitch: 0.001 - .pi / 2, fovY: 0.6), draws: draws,
                                sunColor: .zero, fogDensity: 0)
        scene.imageLighting = try Self.lighting(image)
        return scene
    }

    private func floor(_ albedo: Float) -> Draw {
        Draw(mesh: .cube(), material: Material(color: V3(repeating: albedo), roughness: 1), offset: V3(0, -10.05, 0),
             scale: V3(40, 0.1, 40))
    }

    /// Mean of a square of pixels centred on a column and row.
    private func patch(_ frame: HDRFrame, _ x: Int, _ y: Int, radius: Int = 2) -> V3 {
        var sum = V3.zero
        for j in (y - radius)...(y + radius) {
            for i in (x - radius)...(x + radius) { sum += frame.pixels[j * frame.width + i] }
        }
        return sum / Float((2 * radius + 1) * (2 * radius + 1))
    }

    func testUniformSkyLightsAnUpwardPlaneWithPiTimesItsRadiance() throws {
        let radiance: Float = 2
        let image = try EnvironmentGeneratorTests.recipe(#"{"width":256,"sky":{"model":"gradient","zenith":[2,2,2],"horizon":[2,2,2],"nadir":[2,2,2]}}"#).generate().image
        let scene = try overhead([floor(0.5)], image)
        let frame = try RayRenderer().render(scene, settings: RenderSettings(width: 32, height: 32), samples: 64, bounces: 1)
        // A Lambert plane of albedo ρ under irradiance πL leaves with radiance ρL.
        let centre = patch(frame, 16, 16, radius: 6)
        XCTAssertEqual(centre.x, 0.5 * radiance, accuracy: 0.5 * radiance * 0.06)
        XCTAssertEqual(centre.x, centre.z, accuracy: 0.01)
        XCTAssertNil(RayEnvironment(scene.imageLighting), "a smooth sky keeps the renderer's existing sampling")
    }

    func testGeneratedSunCastsTheShadowAwayFromItAndLightsTheFloorBySolidAngle() throws {
        let generated = try EnvironmentGeneratorTests.recipe(#"{"width":1024,"sky":{"model":"gradient","zenith":[0.01,0.01,0.01],"horizon":[0.01,0.01,0.01],"nadir":[0.01,0.01,0.01]},"sun":{"elevation":45,"azimuth":90,"color":[3,3,3],"limb":0,"softness":0}}"#).generate()
        let sun = try XCTUnwrap(generated.report.sun)
        XCTAssertGreaterThan(sun.direction.x, 0.7)
        XCTAssertEqual(sun.direction.y, sinf(.pi / 4), accuracy: 1e-4)
        // Irradiance is the face's radiance over the disc's solid angle.
        let radius = sun.size * .pi / 360
        let disc = 2 * Float.pi * (1 - cosf(radius))
        XCTAssertEqual(sun.radiance * disc / EnvironmentColor.luminance(sun.irradiance), 1, accuracy: 0.01)
        XCTAssertNotNil(RayEnvironment(try Self.lighting(generated.image)))
        let ball = Draw(mesh: .sphere(), material: Material(color: V3(repeating: 0.5), roughness: 1), offset: V3(0, -9, 0))
        let scene = try overhead([floor(0.5), ball], generated.image)
        let frame = try RayRenderer().render(scene, settings: RenderSettings(width: 64, height: 64), samples: 48, bounces: 1)
        // x = ±2 m on the floor: the sunward side is lit, the far side is in the ball's shadow.
        let lit = patch(frame, 53, 32), shade = patch(frame, 11, 32)
        let expected = 0.5 / Float.pi * 3 * cosf(.pi / 4) + 0.5 * 0.01
        XCTAssertEqual(lit.x, expected, accuracy: expected * 0.08)
        XCTAssertLessThan(shade.x, expected * 0.1)
        XCTAssertTrue(frame.pixels.allSatisfy { $0.x.isFinite && $0.x < 20 }, "no fireflies")
    }

    func testCapturedRoomWithOneBrightWindowRelightsASphereFromTheWindowSide() throws {
        let game = Game(terrain: false)
        game.environment.sunColor = .zero
        game.environment.skyLight = nil
        game.environment.fogDensity = 0
        let walls: [(String, D3, V3)] = [
            ("floor", D3(0, -0.1, 0), V3(6, 0.2, 6)), ("ceiling", D3(0, 3.1, 0), V3(6, 0.2, 6)),
            ("west", D3(-3.1, 1.5, 0), V3(0.2, 3.4, 6)), ("east", D3(3.1, 1.5, 0), V3(0.2, 3.4, 6)),
            ("north", D3(0, 1.5, -3.1), V3(6, 3.4, 0.2)), ("south", D3(0, 1.5, 3.1), V3(6, 3.4, 0.2)),
        ]
        for (id, position, scale) in walls {
            try game.upsert(Entity(id: id, position: position, scale: scale, color: V3(repeating: 0.4), roughness: 1))
        }
        try game.upsert(Entity(id: "window", position: D3(2.99, 1.5, 0), scale: V3(0.02, 1.2, 1.6),
                               color: .zero, emission: V3(30, 30, 30)))
        try game.upsert(Entity(id: "probe", mesh: "sphere", position: D3(0, 1.5, 0), scale: V3(repeating: 0.5)))
        for samples in [8, nil] as [Int?] {
            let capture = EnvironmentCapture(position: D3(0, 1.5, 0), width: 128, samples: samples, bounces: 2,
                                             exclude: ["probe"])
            let image = try game.captureEnvironment(capture)
            XCTAssertEqual(image.width, 128)
            XCTAssertEqual(image.height, 64)
            let report = EnvironmentReport(image)
            XCTAssertGreaterThan(report.peakDirection.x, 0.9, "mode \(String(describing: samples))")
            XCTAssertGreaterThan(report.dominantDirection.x, 0.7)
            // The excluded probe would fill the view from its own centre.
            XCTAssertGreaterThan(report.peakRadiance, 20)
            let lighting = try Self.lighting(image)
            XCTAssertGreaterThan(lighting.irradiance(V3(1, 0, 0)).x, 3 * lighting.irradiance(V3(-1, 0, 0)).x)
            var scene = RenderScene(camera: Camera(), draws: [
                Draw(mesh: .sphere(), material: Material(color: V3(repeating: 0.8), roughness: 1), offset: V3(0, 0, -4)),
            ], sunColor: .zero, fogDensity: 0)
            scene.imageLighting = lighting
            let frame = SoftwareRenderer().render(scene, settings: try RenderSettings(width: 64, height: 64))
            let right = patch(frame, 40, 32), left = patch(frame, 24, 32)
            XCTAssertGreaterThan(right.x, 2 * left.x, "mode \(String(describing: samples))")
        }
        XCTAssertEqual(game.entities["probe"]?.hidden, nil, "capturing leaves the live scene alone")
        XCTAssertThrowsError(try game.captureEnvironment(EnvironmentCapture(position: .zero, exclude: ["ghost"])))
        XCTAssertThrowsError(try game.captureEnvironment(EnvironmentCapture(position: .zero, width: 63)))
    }

    func testPanoramaRendererWrapsAndHasNoPinch() throws {
        // The sun sits on the seam, half in the first column and half in the last.
        let generated = try EnvironmentGeneratorTests.recipe(#"{"width":256,"sky":{},"sun":{"elevation":30,"azimuth":180}}"#).generate()
        var open = RenderScene(camera: Camera(), draws: [], sunColor: .zero, fogDensity: 0)
        open.imageLighting = try Self.lighting(generated.image)
        let sky = try RayRenderer().renderPanorama(open, width: 128, samples: 4, bounces: 1)
        let w = sky.width, h = sky.height
        var seam: Float = 0, inner: Float = 0
        for j in 0..<h {
            seam += length(sky.pixels[j * w] - sky.pixels[j * w + w - 1])
            inner += length(sky.pixels[j * w] - sky.pixels[j * w + 1])
        }
        XCTAssertLessThan(seam, inner * 0.5)
        for row in [0, h - 1] {
            let values = (0..<w).map { EnvironmentColor.luminance(sky.pixels[row * w + $0]) }
            XCTAssertLessThan((values.max()! - values.min()!) / (values.reduce(0, +) / Float(w)), 0.05, "row \(row)")
        }
        // A floor 10 m below: straight down sees it lit by the sky's upward irradiance.
        var grounded = RenderScene(camera: Camera(), draws: [floor(0.3)], sunColor: .zero, fogDensity: 0)
        grounded.imageLighting = open.imageLighting
        let below = try RayRenderer().renderPanorama(grounded, width: 128, samples: 16, bounces: 1)
        let bottom = (0..<w).map { below.pixels[(h - 1) * w + $0] }.reduce(V3.zero, +) / Float(w)
        let expected = generated.report.upwardIrradiance * (0.3 / .pi)
        XCTAssertEqual(bottom.x / expected.x, 1, accuracy: 0.1)
        XCTAssertEqual(bottom.z / expected.z, 1, accuracy: 0.1)
    }
}
