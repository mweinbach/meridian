import Foundation
import XCTest
@testable import Meridian

final class AdaptiveSamplingTests: XCTestCase {
    private static func makeScene() -> RenderScene {
        let eye = D3(0, 1.5, 4.5)
        let dir = normalized(V3(D3(0, 0.4, 0) - eye))
        let camera = Camera(position: eye, yaw: atan2f(dir.x, -dir.z), pitch: asinf(dir.y),
                            fovY: 0.72, near: 0.1, far: 40)
        let shift = -V3(eye)
        let cube = Mesh.cube()
        let draws = [
            Draw(mesh: cube, material: Material(color: V3(0.45, 0.45, 0.45), roughness: 0.85),
                 offset: shift + V3(0, -0.5, 0), scale: V3(10, 1, 10)),
            Draw(mesh: cube, material: Material(color: V3(0.8, 0.25, 0.2), roughness: 0.25),
                 offset: shift + V3(-0.7, 0.5, 0), scale: V3(1, 1, 1), yaw: 0.4),
            Draw(mesh: cube, material: Material(color: V3(0.25, 0.55, 0.85), roughness: 0.5),
                 offset: shift + V3(0.8, 0.75, -0.4), scale: V3(0.9, 1.5, 0.9), yaw: -0.3),
        ]
        var scene = RenderScene(camera: camera, draws: draws,
                                sunDirection: normalized(V3(0.6, 0.8, 0.4)),
                                sunColor: V3(3.6, 3.4, 3.0), fogDensity: 0)
        let fwd = normalized(V3(0, 0.5, 0) - V3(-2.5, 3.0, 2.0))
        let right = normalized(cross(fwd, V3(0, 1, 0)))
        let up = cross(right, fwd)
        scene.areaLights = [
            SceneAreaLight(id: "softbox", position: D3(-2.5, 3.0, 2.0),
                           right: right, up: up, forward: fwd,
                           light: AreaLight(shape: .rectangle, color: V3(1, 0.9, 0.75), intensity: 28,
                                            width: 1.5, height: 1.0))
        ]
        return scene
    }

    func testValidationRejectsInvalidValues() throws {
        XCTAssertNil(try AdaptiveSampling.resolve(noiseThreshold: nil, minSamples: nil, samples: 32))
        let def = try XCTUnwrap(try AdaptiveSampling.resolve(noiseThreshold: 0.02, minSamples: nil, samples: 64))
        XCTAssertEqual(def.minSamples, 16)
        let small = try XCTUnwrap(try AdaptiveSampling.resolve(noiseThreshold: 0.02, minSamples: nil, samples: 8))
        XCTAssertEqual(small.minSamples, 8)

        XCTAssertThrowsError(try AdaptiveSampling.resolve(noiseThreshold: nil, minSamples: 4, samples: 32))
        XCTAssertThrowsError(try AdaptiveSampling.resolve(noiseThreshold: 0.0, minSamples: nil, samples: 32))
        XCTAssertThrowsError(try AdaptiveSampling.resolve(noiseThreshold: 0.00005, minSamples: nil, samples: 32))
        XCTAssertThrowsError(try AdaptiveSampling.resolve(noiseThreshold: 1.01, minSamples: nil, samples: 32))
        XCTAssertThrowsError(try AdaptiveSampling.resolve(noiseThreshold: .nan, minSamples: nil, samples: 32))
        XCTAssertThrowsError(try AdaptiveSampling.resolve(noiseThreshold: .infinity, minSamples: nil, samples: 32))
        XCTAssertThrowsError(try AdaptiveSampling.resolve(noiseThreshold: 0.05, minSamples: 0, samples: 32))
        XCTAssertThrowsError(try AdaptiveSampling.resolve(noiseThreshold: 0.05, minSamples: 33, samples: 32))

        // RenderJobItem validation
        var rasterItem = RenderJobItem(output: "out.####.exr")
        rasterItem.renderer = .software
        rasterItem.noiseThreshold = 0.05
        XCTAssertThrowsError(try rasterItem.plan())

        var badMin = RenderJobItem(output: "out.####.exr")
        badMin.renderer = .cpuPath
        badMin.samples = 16
        badMin.noiseThreshold = 0.05
        badMin.minSamples = 32
        XCTAssertThrowsError(try badMin.plan())
    }

    func testCPUNilDisabledBitIdenticalAndAdaptiveDeterministic() throws {
        let scene = Self.makeScene()
        let settings = try RenderSettings(width: 48, height: 36)
        let a = RayRenderer()
        let base1 = try a.render(scene, settings: settings, samples: 16, bounces: 2)
        XCTAssertNil(a.lastAdaptiveStats)
        let base2 = try a.render(scene, settings: settings, samples: 16, bounces: 2,
                                 noiseThreshold: nil, minSamples: nil)
        XCTAssertEqual(base1.pixels, base2.pixels)
        XCTAssertNil(a.lastAdaptiveStats)

        a.recordSampleCounts = true
        let adapt1 = try a.render(scene, settings: settings, samples: 32, bounces: 2,
                                  noiseThreshold: 0.02, minSamples: 4)
        let stats1 = try XCTUnwrap(a.lastAdaptiveStats)
        let counts1 = try XCTUnwrap(a.lastSampleCounts)

        let b = RayRenderer()
        b.recordSampleCounts = true
        let adapt2 = try b.render(scene, settings: settings, samples: 32, bounces: 2,
                                  noiseThreshold: 0.02, minSamples: 4)
        let stats2 = try XCTUnwrap(b.lastAdaptiveStats)
        let counts2 = try XCTUnwrap(b.lastSampleCounts)

        XCTAssertEqual(adapt1.pixels, adapt2.pixels)
        XCTAssertEqual(stats1, stats2)
        XCTAssertEqual(counts1, counts2)
        XCTAssertLessThan(stats1.averageSamples, 32.0)
        XCTAssertGreaterThanOrEqual(stats1.averageSamples, 4.0)
        XCTAssertGreaterThan(stats1.convergedFraction, 0.1)
        XCTAssertLessThanOrEqual(stats1.convergedFraction, 1.0)
        // Clear blue sky band (below the procedural cloud strip near y = 0) converges at minSamples.
        let skyRow = settings.height / 5
        XCTAssertEqual(counts1[skyRow * settings.width + settings.width / 2], 4)
    }

    #if os(macOS)
    func testMetalAdaptiveDeterministicAndHeatmap() throws {
        guard MetalRayRenderer.isSupported else { throw XCTSkip("Metal ray tracing unavailable") }
        let scene = Self.makeScene()
        let outDir = ProcessInfo.processInfo.environment["MERIDIAN_LANE1_PNG_OUT"]
        let settings = try RenderSettings(width: outDir != nil ? 256 : 64, height: outDir != nil ? 192 : 48)
        let gpu = try MetalRayRenderer()
        gpu.recordSampleCounts = true

        // Warm up both PSO variants (adaptive off and on) before timing steady-state render speed.
        let warmSettings = try RenderSettings(width: 16, height: 16)
        _ = try gpu.render(scene, settings: warmSettings, samples: 4, bounces: 1)
        _ = try gpu.render(scene, settings: warmSettings, samples: 4, bounces: 1,
                           noiseThreshold: 0.015, minSamples: 4)

        let t0 = ContinuousClock.now
        let full = try gpu.render(scene, settings: settings, samples: 64, bounces: 2)
        let d0 = ContinuousClock.now - t0
        let fullMs = Double(d0.components.seconds) * 1000 + Double(d0.components.attoseconds) * 1e-15
        XCTAssertNil(gpu.lastAdaptiveStats)

        let t1 = ContinuousClock.now
        let adapt1 = try gpu.render(scene, settings: settings, samples: 64, bounces: 2,
                                    noiseThreshold: 0.015, minSamples: 4)
        let d1 = ContinuousClock.now - t1
        let adaptMs = Double(d1.components.seconds) * 1000 + Double(d1.components.attoseconds) * 1e-15
        let stats1 = try XCTUnwrap(gpu.lastAdaptiveStats)
        let counts1 = try XCTUnwrap(gpu.lastSampleCounts)

        let adapt2 = try gpu.render(scene, settings: settings, samples: 64, bounces: 2,
                                    noiseThreshold: 0.015, minSamples: 4)
        XCTAssertEqual(adapt1.pixels, adapt2.pixels)
        XCTAssertEqual(stats1, gpu.lastAdaptiveStats)
        XCTAssertEqual(counts1, gpu.lastSampleCounts)
        XCTAssertLessThan(stats1.averageSamples, 64.0)
        XCTAssertGreaterThan(stats1.convergedFraction, 0.1)
        XCTAssertEqual(counts1[(settings.height / 5) * settings.width + settings.width / 2], 4)

        // Empty uniform-horizon scene (pitch below the procedural cloud layer) converges at minSamples everywhere.
        let flatCam = Camera(position: D3(0, 1.5, 4.5), yaw: 0, pitch: -0.5, fovY: 0.72, near: 0.1, far: 40)
        let skyScene = RenderScene(camera: flatCam, draws: [], sunDirection: scene.sunDirection,
                                   sunColor: scene.sunColor, fogDensity: 0)
        _ = try gpu.render(skyScene, settings: try RenderSettings(width: 32, height: 24),
                           samples: 32, bounces: 1, noiseThreshold: 0.02, minSamples: 4)
        let skyStats = try XCTUnwrap(gpu.lastAdaptiveStats)
        XCTAssertEqual(skyStats.averageSamples, 4.0, accuracy: 0.01)
        XCTAssertEqual(skyStats.convergedFraction, 1.0, accuracy: 0.001)

        if ProcessInfo.processInfo.environment["MERIDIAN_LANE1_BENCH"] != nil {
            print(String(format: "BENCH adaptive %dx%d full=%.1fms adapt=%.1fms avg=%.1f conv=%.1f%%",
                         settings.width, settings.height, fullMs, adaptMs,
                         stats1.averageSamples, stats1.convergedFraction * 100))
        }

        if let outDir {
            let folder = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try full.png(settings: settings).write(to: folder.appendingPathComponent("adaptive-full.png"))
            try adapt1.png(settings: settings).write(to: folder.appendingPathComponent("adaptive-on.png"))
            let heatPixels: [V3] = counts1.map { c in
                let t = Float(c) / 64.0
                return V3(saturate(t * 2.0 - 0.5), saturate(1.0 - abs(t * 2.0 - 1.0)), saturate(1.0 - t * 2.0))
            }
            let heat = HDRFrame(width: settings.width, height: settings.height, pixels: heatPixels)
            try heat.png(settings: settings).write(to: folder.appendingPathComponent("adaptive-heatmap.png"))
        }
    }
    #endif
}
