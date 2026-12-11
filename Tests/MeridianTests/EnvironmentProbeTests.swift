import XCTest
import Foundation
@testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class EnvironmentProbeTests: XCTestCase {
    func testRGBEPlainAndRLEScanlinesAndTruncation() throws {
        for width in [2, 7, 8, 130, 512] {
            let pixels = (0..<(width * 2)).map { i in
                i < width ? V3(48, 9, 0.5) : V3(Float(i % 32) / 8, 0, 0.0625)
            }
            let data = HDRFrame(width: width, height: 2, pixels: pixels).radiance()
            let level = try Texture2D(radiance: data).levels[0]
            XCTAssertEqual(level.width, width)
            XCTAssertEqual(level.height, 2)
            for (i, p) in level.pixels.enumerated() {
                XCTAssertLessThan(length(pixels[i] - V3(p.x, p.y, p.z)), 0.04)
            }
            XCTAssertThrowsError(try Texture2D(radiance: data.dropLast()))
        }
        let header = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 2 +X 8\n".utf8)
        for row: [UInt8] in [[2, 2, 0, 8, 0], [2, 2, 0, 8, 139, 180], [2, 2, 0, 7, 8]] {
            XCTAssertThrowsError(try Texture2D(radiance: header + Data(row)))
        }
        XCTAssertThrowsError(try EnvironmentProbe(radiance: HDRFrame(width: 2, height: 2, pixels: [.zero, .zero, .zero, .zero]).radiance()))
    }

    func testUniformEnergyAndDirectionalRotation() throws {
        let radiance = V3(2.25, 0.5, 3.5)
        let uniform = HDRFrame(width: 128, height: 64, pixels: Array(repeating: radiance, count: 8192))
        let probe = try EnvironmentProbe(radiance: uniform.radiance())
        let sky = SkyLight(map: "Morning", rotation: 1.273, intensity: 2, tint: V3(1, 2, 1))
        let lighting = ImageLighting(probe: probe, sky: sky)
        for n in [V3(0, 1, 0), V3(1, 0, 0), V3(0, -1, 0), V3(0, 0, 1)] {
            XCTAssertLessThan(length(lighting.irradiance(n) - V3(4.5, 2, 7)), 0.005)
            XCTAssertEqual(lighting.background(n), V3(4.5, 2, 7))
        }
        let split = (0..<2048).map { i in i % 64 >= 32 ? V4(2, 0, 0, 1) : V4(0, 0, 2, 1) }
        let half = try EnvironmentProbe(panorama: Texture2D(width: 64, height: 32, pixels: split))
        let bright = ImageLighting(probe: half, sky: SkyLight(map: "North"))
        let turned = ImageLighting(probe: half, sky: SkyLight(map: "North", rotation: .pi))
        XCTAssertGreaterThan(bright.irradiance(V3(1, 0, 0)).x, 1.85)
        XCTAssertLessThan(turned.irradiance(V3(1, 0, 0)).x, 0.15)
        XCTAssertEqual(turned.radiance(V3(1, 0, 0)), V3(0, 0, 2))
    }

    func testEnvironmentPersistsAndMissingProbeFailsWithoutMutating() throws {
        let data = HDRFrame(width: 16, height: 8, pixels: Array(repeating: V3(3, 1, 0.5), count: 128)).radiance()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try data.write(to: root.appendingPathComponent("sky.hdr"))
        let game = Game(terrain: false)
        game.environment.skyLight = SkyLight(map: "Dawn", intensity: 0.85)
        game.environment.effects = SceneEffects(sunAngle: 0.18)
        game.environment.shadowRadius = 1.5
        XCTAssertThrowsError(try game.save())
        try game.register(SceneAsset(kind: "environment", path: "sky.hdr"), as: "Dawn", assetRoot: root)
        let bytes = try game.save(), copy = Game(terrain: false)
        try copy.load(bytes, assetRoot: root)
        XCTAssertEqual(copy.environment, game.environment)
        XCTAssertTrue(try game.fork().environmentProbe("Dawn") === game.environmentProbe("Dawn"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("sky.hdr"))
        XCTAssertThrowsError(try copy.load(bytes, assetRoot: root))
        XCTAssertEqual(try copy.save(), bytes)
    }

    func testPanoramaSamplingAndContactLightingInAllAvailableBackends() throws {
        let colors = (0..<2048).map { i in V4(Float(i % 64) / 32, Float(i / 64) / 16, 0.5, 1) }
        let probe = try EnvironmentProbe(panorama: Texture2D(width: 64, height: 32, pixels: colors))
        var scene = RenderScene(camera: Camera(), draws: [])
        scene.imageLighting = ImageLighting(probe: probe, sky: SkyLight(map: "Gradient", rotation: 0.29, intensity: 0.42))
        let settings = try RenderSettings(width: 82, height: 50)
        let cpu = SoftwareRenderer().render(scene, settings: settings)
        let middle = 25 * 82 + 41
        func check(_ frame: HDRFrame) {
            XCTAssertLessThan(length(frame.pixels[middle] - cpu.pixels[middle]), 0.03)
            XCTAssertTrue(frame.pixels.allSatisfy { length($0).isFinite })
        }
        check(try RayRenderer().render(scene, settings: settings, samples: 1, bounces: 1))
        #if canImport(MetalKit)
        if let gpu = MTLCreateSystemDefaultDevice() {
            check(try MetalRenderer().render(scene, settings: settings))
            if gpu.supportsRaytracing {
                check(try MetalRayRenderer().render(scene, settings: settings, samples: 1, bounces: 1))
            }
        }
        #endif
        let box = Draw(mesh: .cube(), material: Material(), offset: V3(0, 0, -2))
        var lit = RenderScene(camera: Camera(), draws: [box], sunDirection: normalized(V3(-1, 1, 1)))
        lit.imageLighting = scene.imageLighting
        lit.effects = SceneEffects(sunAngle: 0.2, occlusion: 1, vignette: 0.45, saturation: 0, bloom: true)
        lit.shadowRadius = 2
        let frame = SoftwareRenderer().render(lit, settings: settings)
        XCTAssertEqual(frame.pixels[middle].x, frame.pixels[middle].y, accuracy: 0.0001)
        #if canImport(MetalKit)
        if MTLCreateSystemDefaultDevice() != nil {
            let result = try MetalRenderer().render(lit, settings: settings)
            XCTAssertEqual(result.pixels[middle].x, result.pixels[middle].y, accuracy: 0.005)
            XCTAssertTrue(result.pixels.allSatisfy { length($0).isFinite })
        }
        #endif
    }
}
