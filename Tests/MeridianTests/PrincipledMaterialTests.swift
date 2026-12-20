import Foundation
import XCTest
@testable import Meridian
#if os(macOS)
import Metal
#endif

final class PrincipledMaterialTests: XCTestCase {
    private static let sphere = Mesh.sphere(segments: 40)

    private static func uniformScene(_ draws: [Draw], sky: V3 = V3(repeating: 1),
                                     eye: D3 = D3(0, 0, 3.2), target: D3 = .zero,
                                     fovY: Float = 0.55) throws -> RenderScene {
        let dir = normalized(V3(target - eye))
        let cam = Camera(position: eye, yaw: atan2f(dir.x, -dir.z), pitch: asinf(dir.y),
                         fovY: fovY, near: 0.05, far: 100)
        let rel = -V3(eye)
        let placed = draws.map { Draw(mesh: $0.mesh, material: $0.material, offset: $0.offset + rel, scale: $0.scale, yaw: $0.yaw) }
        var scene = RenderScene(camera: cam, draws: placed, sunColor: .zero, fogDensity: 0)
        let map = try Texture2D(width: 2, height: 1, pixels: [V4(sky, 1), V4(sky, 1)])
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: map), sky: SkyLight(map: "uniform"))
        return scene
    }

    private static func checkerTexture(cells: Int = 8) throws -> Texture2D {
        let size = cells * 16
        var pixels = [V4](repeating: .zero, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                let even = ((x / 16) + (y / 16)) % 2 == 0
                pixels[y * size + x] = even ? V4(0.78, 0.78, 0.76, 1) : V4(0.08, 0.09, 0.11, 1)
            }
        }
        return try Texture2D(width: size, height: size, pixels: pixels)
    }

    private static func centerDiskStats(_ frame: HDRFrame, radiusFraction: Float = 0.28) -> (mean: V3, maxVal: Float, anyBad: Bool) {
        let cx = Float(frame.width) * 0.5, cy = Float(frame.height) * 0.5
        let r2 = (min(cx, cy) * radiusFraction) * (min(cx, cy) * radiusFraction)
        var sum = V3.zero
        var count = 0
        var maxVal: Float = 0
        var anyBad = false
        for y in 0..<frame.height {
            for x in 0..<frame.width {
                let dx = Float(x) + 0.5 - cx, dy = Float(y) + 0.5 - cy
                guard dx * dx + dy * dy <= r2 else { continue }
                let p = frame.pixels[y * frame.width + x]
                if !p.x.isFinite || !p.y.isFinite || !p.z.isFinite || p.x < 0 || p.y < 0 || p.z < 0 {
                    anyBad = true
                    continue
                }
                sum += p
                maxVal = max(maxVal, p.max())
                count += 1
            }
        }
        return (count > 0 ? sum / Float(count) : .zero, maxVal, anyBad)
    }

    private static func meanRGB(_ frame: HDRFrame) -> (mean: V3, maxVal: Float, anyBad: Bool) {
        var sum = V3.zero
        var maxVal: Float = 0
        var anyBad = false
        for p in frame.pixels {
            if !p.x.isFinite || !p.y.isFinite || !p.z.isFinite || p.x < 0 || p.y < 0 || p.z < 0 {
                anyBad = true
                continue
            }
            sum += p
            maxVal = max(maxVal, p.max())
        }
        return (sum / Float(max(1, frame.pixels.count)), maxVal, anyBad)
    }

    #if os(macOS)
    private func metalRay() throws -> MetalRayRenderer {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
              device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 else {
            throw XCTSkip("No ray-tracing Metal device")
        }
        return try MetalRayRenderer()
    }

    func testObjectUniformsLayout() {
        XCTAssertEqual(MemoryLayout<ObjectUniforms>.stride, 256)
        XCTAssertEqual(MemoryLayout<ObjectUniforms>.alignment, 16)
    }
    #endif

    func testCodableOmissionRoundTripValidationAndPresets() throws {
        let plain = VisualMaterial(color: V3(0.4, 0.5, 0.6), roughness: 0.3)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let plainJSON = String(decoding: try encoder.encode(plain), as: UTF8.self)
        for key in ["specular", "specularTint", "ior", "clearcoat", "clearcoatRoughness",
                    "sheen", "sheenRoughness", "sheenTint", "transmission", "attenuationColor",
                    "attenuationDistance", "thinWalled", "subsurface", "subsurfaceRadius",
                    "subsurfaceScale", "opacity"] {
            XCTAssertFalse(plainJSON.contains("\"\(key)\""), "Plain material should omit \(key)")
        }

        let full = VisualMaterial(
            color: V3(0.7, 0.5, 0.3), emission: V3(0.1, 0, 0), metallic: 0.2, roughness: 0.25,
            specular: 1.4, specularTint: V3(0.9, 0.8, 1.0), ior: 1.62,
            clearcoat: 0.85, clearcoatRoughness: 0.04,
            sheen: 0.6, sheenRoughness: 0.35, sheenTint: V3(0.8, 0.4, 0.9),
            transmission: 0.5, attenuationColor: V3(0.2, 0.9, 0.4), attenuationDistance: 0.75,
            thinWalled: true, subsurface: 0.3, subsurfaceRadius: V3(1.2, 0.4, 0.15),
            subsurfaceScale: 0.05, opacity: 0.8
        )
        XCTAssertTrue(full.isValid, full.validationError ?? "")
        let decoded = try JSONDecoder().decode(VisualMaterial.self, from: try encoder.encode(full))
        XCTAssertEqual(decoded, full)

        // All presets (existing 10 + new 7) are present and valid.
        let required = ["matte", "plastic", "rubber", "steel", "gold", "glass", "stone", "wood", "skin", "lamp",
                        "carPaint", "ceramic", "clearGlass", "frostedGlass", "velvet", "wax", "jade"]
        for name in required {
            let preset = try XCTUnwrap(VisualMaterial.presets[name], "Missing preset \(name)")
            XCTAssertTrue(preset.isValid, "Preset \(name) invalid: \(preset.validationError ?? "")")
        }

        // Validation refusals
        let invalid: [(String, VisualMaterial)] = [
            ("specular low", VisualMaterial(specular: -0.1)),
            ("specular high", VisualMaterial(specular: 2.1)),
            ("specular NaN", VisualMaterial(specular: .nan)),
            ("specularTint high", VisualMaterial(specularTint: V3(1.1, 1, 1))),
            ("specularTint neg", VisualMaterial(specularTint: V3(-0.1, 0, 0))),
            ("ior low", VisualMaterial(ior: 0.99)),
            ("ior high", VisualMaterial(ior: 3.01)),
            ("clearcoat high", VisualMaterial(clearcoat: 1.5)),
            ("clearcoatRoughness neg", VisualMaterial(clearcoatRoughness: -0.01)),
            ("sheen high", VisualMaterial(sheen: 1.1)),
            ("sheenRoughness high", VisualMaterial(sheenRoughness: 2)),
            ("sheenTint high", VisualMaterial(sheenTint: V3(0, 1.2, 0))),
            ("transmission neg", VisualMaterial(transmission: -0.2)),
            ("attenuationColor high", VisualMaterial(attenuationColor: V3(2, 1, 1))),
            ("attenuationDistance tiny", VisualMaterial(attenuationDistance: 0.00001)),
            ("attenuationDistance huge", VisualMaterial(attenuationDistance: 2e6)),
            ("subsurface high", VisualMaterial(subsurface: 1.2)),
            ("subsurfaceRadius zero", VisualMaterial(subsurfaceRadius: V3(0, 0.2, 0.1))),
            ("subsurfaceRadius huge", VisualMaterial(subsurfaceRadius: V3(1, 11, 1))),
            ("subsurfaceScale neg", VisualMaterial(subsurfaceScale: -0.01)),
            ("subsurfaceScale huge", VisualMaterial(subsurfaceScale: 11)),
            ("opacity neg", VisualMaterial(opacity: -0.1)),
            ("opacity high", VisualMaterial(opacity: 1.01)),
        ]
        for (label, mat) in invalid {
            XCTAssertFalse(mat.isValid, "\(label) should be rejected")
            XCTAssertNotNil(mat.validationError, "\(label) should provide an error message")
        }

        // AnimationRegistry round-trip
        var anim = VisualMaterial()
        AnimationRegistry.set([0.75], "clearcoat", on: &anim)
        XCTAssertEqual(anim.clearcoat, 0.75)
        XCTAssertEqual(AnimationRegistry.value("clearcoat", of: anim), [0.75])
        AnimationRegistry.set([0], "clearcoat", on: &anim)
        XCTAssertNil(anim.clearcoat)
        AnimationRegistry.set([0.9, 0.5, 0.2], "sheenTint", on: &anim)
        XCTAssertEqual(anim.sheenTint, V3(0.9, 0.5, 0.2))
    }

    func testWhiteFurnaceEnergyConservation() throws {
        let white = V3(repeating: 1)
        let cases: [(String, Material)] = [
            ("diffuse", Material(color: white, roughness: 0.9, specular: 0)),
            ("dielectric_ior3_rough", Material(color: white, roughness: 1.0, ior: 3.0)),
            ("specular_max", Material(color: white, roughness: 0.5, specular: 2.0, ior: 2.0)),
            ("metallic_smooth", Material(color: white, metallic: 1, roughness: 0.05, clearcoat: 0)),
            ("metallic_rough", Material(color: white, metallic: 1, roughness: 0.8, specular: 1)),
            ("clearcoat_smooth", Material(color: white, roughness: 0.6, clearcoat: 1.0, clearcoatRoughness: 0.03)),
            ("clearcoat_rough", Material(color: white, roughness: 0.6, clearcoat: 1.0, clearcoatRoughness: 0.6)),
            ("sheen_tight", Material(color: white, roughness: 0.8, sheen: 1.0, sheenRoughness: 0.2)),
            ("sheen_broad", Material(color: white, roughness: 0.8, sheen: 1.0, sheenRoughness: 0.9)),
            ("coat_plus_sheen", Material(color: white, roughness: 0.5, clearcoat: 1.0, clearcoatRoughness: 0.05, sheen: 1.0, sheenRoughness: 0.4)),
            ("trans_smooth_thick", Material(color: white, roughness: 0.01, ior: 1.5, transmission: 1.0)),
            ("trans_rough_thick", Material(color: white, roughness: 0.35, ior: 1.5, transmission: 1.0)),
            ("trans_thin", Material(color: white, roughness: 0.15, ior: 1.5, transmission: 1.0, thinWalled: true)),
            ("subsurface_white", Material(color: white, roughness: 0.4, subsurface: 1.0, subsurfaceRadius: V3(1, 1, 1), subsurfaceScale: 0.05)),
            ("opacity_half", Material(color: white, roughness: 0.7, clearcoat: 0.5, opacity: 0.5)),
        ]
        let cpu = RayRenderer()
        let settings = try RenderSettings(width: 24, height: 24)
        print("WHITE_FURNACE_CPU:")
        for (name, mat) in cases {
            let scene = try Self.uniformScene([Draw(mesh: Self.sphere, material: mat, offset: .zero, scale: V3(repeating: 0.7))])
            let frame = try cpu.render(scene, settings: settings, samples: 64, bounces: 8)
            let stats = Self.centerDiskStats(frame, radiusFraction: 0.55)
            print("  \(name) mean=(\(String(format: "%.4f,%.4f,%.4f", stats.mean.x, stats.mean.y, stats.mean.z))) max=\(String(format: "%.4f", stats.maxVal))")
            XCTAssertFalse(stats.anyBad, "NaN/Inf/neg in \(name)")
            // Allow modest Monte Carlo variance (0.04) over 64 spp averaged over the sphere disk.
            XCTAssertLessThanOrEqual(stats.mean.max(), 1.04, "Energy gain in \(name): \(stats.mean)")
            XCTAssertGreaterThan(stats.mean.min(), 0.25, "Unexpectedly dark in \(name): \(stats.mean)")
        }
        #if os(macOS)
        let gpu = try metalRay()
        print("WHITE_FURNACE_METAL:")
        for (name, mat) in cases {
            let scene = try Self.uniformScene([Draw(mesh: Self.sphere, material: mat, offset: .zero, scale: V3(repeating: 0.7))])
            let frame = try gpu.render(scene, settings: settings, samples: 128, bounces: 8)
            let stats = Self.centerDiskStats(frame, radiusFraction: 0.55)
            print("  \(name) mean=(\(String(format: "%.4f,%.4f,%.4f", stats.mean.x, stats.mean.y, stats.mean.z))) max=\(String(format: "%.4f", stats.maxVal))")
            XCTAssertFalse(stats.anyBad, "Metal NaN/Inf/neg in \(name)")
            XCTAssertLessThanOrEqual(stats.mean.max(), 1.03, "Metal energy gain in \(name): \(stats.mean)")
        }
        #endif
    }

    func testRandomParametersProduceNoNaNOrInf() throws {
        var state: UInt64 = 0x1234_5678_9abc_def0
        func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) * (1.0 / 16777216.0)
        }
        let cpu = RayRenderer()
        let sw = SoftwareRenderer()
        #if os(macOS)
        let gpu = try metalRay()
        let mr = try MetalRenderer()
        let directRender: ((RenderScene, RenderSettings) throws -> HDRFrame)?
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, *), DirectMetalRenderer.isSupported {
            let dmr = try DirectMetalRenderer()
            directRender = { try dmr.render($0, settings: $1) }
        } else { directRender = nil }
        #else
        directRender = nil
        #endif
        #endif
        let settings = try RenderSettings(width: 8, height: 8)
        for i in 0..<12 {
            let mat = Material(
                color: V3(next(), next(), next()),
                metallic: i == 0 ? 0 : next(),
                roughness: i == 0 ? 0 : next(),
                specular: next() * 2,
                specularTint: V3(next(), next(), next()),
                ior: 1 + next() * 2,
                clearcoat: i == 1 ? 1 : next(),
                clearcoatRoughness: i == 1 ? 0 : next(),
                sheen: i == 2 ? 1 : next(),
                sheenRoughness: i == 2 ? 0 : next(),
                sheenTint: V3(next(), next(), next()),
                transmission: next() > 0.4 ? next() : 0,
                attenuationColor: V3(next(), next(), next()),
                attenuationDistance: next() > 0.3 ? (0.0001 + next() * 5) : nil,
                thinWalled: next() > 0.5,
                subsurface: next() > 0.4 ? next() : 0,
                subsurfaceRadius: V3(0.0001 + next() * 2, 0.0001 + next() * 2, 0.0001 + next() * 2),
                subsurfaceScale: next() * 0.5,
                opacity: i == 3 ? 0 : (0.1 + next() * 0.9)
            )
            let floor = Draw(mesh: .cube(), material: Material(color: V3(0.4, 0.4, 0.4), roughness: 0.8),
                             offset: V3(0, -1, 0), scale: V3(6, 0.2, 6))
            let ball = Draw(mesh: Self.sphere, material: mat, offset: .zero, scale: V3(repeating: 0.6))
            var scene = try Self.uniformScene([floor, ball], sky: V3(0.7, 0.8, 0.9))
            scene.sunDirection = normalized(V3(0.5, 0.7, 0.5))
            scene.sunColor = V3(3, 2.8, 2.5)
            XCTAssertFalse(Self.meanRGB(try cpu.render(scene, settings: settings, samples: 4, bounces: 4)).anyBad, "CPU fuzz \(i)")
            XCTAssertFalse(Self.meanRGB(sw.render(scene, settings: settings)).anyBad, "SW fuzz \(i)")
            #if os(macOS)
            XCTAssertFalse(Self.meanRGB(try gpu.render(scene, settings: settings, samples: 4, bounces: 4)).anyBad, "GPU PT fuzz \(i)")
            XCTAssertFalse(Self.meanRGB(try mr.render(scene, settings: settings)).anyBad, "Metal raster fuzz \(i)")
            if let directRender {
                XCTAssertFalse(Self.meanRGB(try directRender(scene, settings)).anyBad, "DirectMetal fuzz \(i)")
            }
            #endif
        }
    }

    func testZeroRegressionAndDeterminism() throws {
        let plain = Material(color: V3(0.6, 0.3, 0.2), metallic: 0.2, roughness: 0.45)
        XCTAssertFalse(plain.hasPrincipledLayers)
        XCTAssertFalse(plain.isPrincipledActive)
        // Explicit neutral defaults keep principledFlags == 0 as well.
        let neutral = Material(color: V3(0.6, 0.3, 0.2), metallic: 0.2, roughness: 0.45,
                               specular: 1, specularTint: V3(repeating: 1), ior: 1.5,
                               clearcoat: 0, sheen: 0, transmission: 0, subsurface: 0, opacity: 1)
        XCTAssertFalse(neutral.isPrincipledActive)

        let settings = try RenderSettings(width: 24, height: 24)
        let sPlain = try Self.uniformScene([Draw(mesh: Self.sphere, material: plain, offset: .zero, scale: V3(repeating: 0.6))], sky: V3(0.8, 0.85, 0.9))
        let sNeutral = try Self.uniformScene([Draw(mesh: Self.sphere, material: neutral, offset: .zero, scale: V3(repeating: 0.6))], sky: V3(0.8, 0.85, 0.9))
        let cpu = RayRenderer()
        let a = try cpu.render(sPlain, settings: settings, samples: 8, bounces: 3)
        let b = try cpu.render(sNeutral, settings: settings, samples: 8, bounces: 3)
        XCTAssertEqual(a.png(settings: settings), b.png(settings: settings), "Neutral defaults must match nil bit-identically on CPU PT")

        let sw = SoftwareRenderer()
        XCTAssertEqual(sw.render(sPlain, settings: settings).png(settings: settings),
                       sw.render(sNeutral, settings: settings).png(settings: settings), "Neutral defaults must match nil on SW raster")

        // Determinism on complex layered material
        let layered = Material(color: V3(0.8, 0.6, 0.4), roughness: 0.25, clearcoat: 0.8, clearcoatRoughness: 0.04,
                               sheen: 0.4, sheenTint: V3(0.9, 0.7, 1.0), subsurface: 0.6, subsurfaceScale: 0.06, opacity: 0.75)
        let sLayer = try Self.uniformScene([Draw(mesh: Self.sphere, material: layered, offset: .zero, scale: V3(repeating: 0.6))], sky: V3(0.8, 0.85, 0.9))
        XCTAssertEqual(try cpu.render(sLayer, settings: settings, samples: 8, bounces: 4).png(settings: settings),
                       try cpu.render(sLayer, settings: settings, samples: 8, bounces: 4).png(settings: settings))
        #if os(macOS)
        let gpu = try metalRay()
        XCTAssertEqual(try gpu.render(sLayer, settings: settings, samples: 16, bounces: 4).png(settings: settings),
                       try gpu.render(sLayer, settings: settings, samples: 16, bounces: 4).png(settings: settings))
        let mr = try MetalRenderer()
        XCTAssertEqual(try mr.render(sPlain, settings: settings).png(settings: settings),
                       try mr.render(sNeutral, settings: settings).png(settings: settings))
        #endif
    }

    #if os(macOS)
    func testCPUAndMetalPathTracerAgreement() throws {
        let cpu = RayRenderer()
        let gpu = try metalRay()
        let checker = try Self.checkerTexture()
        let floor = Draw(mesh: .cube(), material: Material(color: V3(repeating: 1), roughness: 0.9, albedo: checker),
                         offset: V3(0, -0.7, 0), scale: V3(8, 0.2, 8))
        func matFromPreset(_ name: String) -> Material {
            let v = VisualMaterial.presets[name]!
            var m = Material(color: v.color, metallic: v.metallic, roughness: v.roughness)
            m.applyLayers(from: v)
            return m
        }
        let cases: [(String, Material, Float)] = [
            ("carPaint", matFromPreset("carPaint"), 0.06),
            ("velvet", matFromPreset("velvet"), 0.06),
            ("clearGlass", matFromPreset("clearGlass"), 0.12),
            ("frostedGlass", matFromPreset("frostedGlass"), 0.09),
            ("emeraldThick", Material(color: V3(0.95, 0.99, 0.96), roughness: 0.02, ior: 1.52, transmission: 1,
                                      attenuationColor: V3(0.05, 0.85, 0.25), attenuationDistance: 0.5, thinWalled: false), 0.12),
            ("emeraldThin", Material(color: V3(0.95, 0.99, 0.96), roughness: 0.02, ior: 1.52, transmission: 1,
                                     attenuationColor: V3(0.05, 0.85, 0.25), attenuationDistance: 0.5, thinWalled: true), 0.09),
            ("wax", matFromPreset("wax"), 0.08),
            ("opacity50", Material(color: V3(0.2, 0.5, 0.9), roughness: 0.4, opacity: 0.5), 0.07),
        ]
        let settings = try RenderSettings(width: 32, height: 32)
        print("CPU_VS_METAL_AGREEMENT:")
        for (name, mat, tol) in cases {
            let ball = Draw(mesh: Self.sphere, material: mat, offset: V3(0, 0, 0), scale: V3(repeating: 0.6))
            var scene = try Self.uniformScene([floor, ball], sky: V3(0.7, 0.78, 0.9), eye: D3(0, 0.45, 2.8), target: D3(0, -0.05, 0))
            scene.sunDirection = normalized(V3(0.6, 0.8, 0.4))
            scene.sunColor = V3(2.2, 2.1, 1.9)
            let cf = try cpu.render(scene, settings: settings, samples: 96, bounces: 8)
            let gf = try gpu.render(scene, settings: settings, samples: 128, bounces: 8)
            let cs = Self.centerDiskStats(cf, radiusFraction: 0.35).mean
            let gs = Self.centerDiskStats(gf, radiusFraction: 0.35).mean
            let diff = max(abs(cs.x - gs.x), max(abs(cs.y - gs.y), abs(cs.z - gs.z)))
            print("  \(name) cpu=(\(String(format: "%.3f,%.3f,%.3f", cs.x, cs.y, cs.z))) gpu=(\(String(format: "%.3f,%.3f,%.3f", gs.x, gs.y, gs.z))) maxDiff=\(String(format: "%.4f", diff))")
            XCTAssertLessThan(diff, tol, "CPU/Metal mismatch for \(name): cpu=\(cs) gpu=\(gs)")
        }

        // Verify thick emerald glass is noticeably greener/darker than thin-walled emerald glass (Beer-Lambert).
        let thick = cases[4].1, thin = cases[5].1
        let sThick = try Self.uniformScene([floor, Draw(mesh: Self.sphere, material: thick, offset: .zero, scale: V3(repeating: 0.6))],
                                           sky: V3(0.85, 0.85, 0.85), eye: D3(0, 0.3, 2.6))
        let sThin = try Self.uniformScene([floor, Draw(mesh: Self.sphere, material: thin, offset: .zero, scale: V3(repeating: 0.6))],
                                          sky: V3(0.85, 0.85, 0.85), eye: D3(0, 0.3, 2.6))
        let mThick = Self.centerDiskStats(try gpu.render(sThick, settings: settings, samples: 64, bounces: 8), radiusFraction: 0.3).mean
        let mThin = Self.centerDiskStats(try gpu.render(sThin, settings: settings, samples: 64, bounces: 8), radiusFraction: 0.3).mean
        XCTAssertGreaterThan(mThin.x - mThick.x, 0.15, "Thick emerald must absorb red much more than thin-walled: thick=\(mThick) thin=\(mThin)")
    }
    #endif

    func testGLTFAndUSDRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-pbr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let game = Game(seed: 1, terrain: false)
        let plain = VisualMaterial(color: V3(0.5, 0.4, 0.3), roughness: 0.5)
        let rich = VisualMaterial(
            color: V3(0.7, 0.8, 0.9), metallic: 0.1, roughness: 0.2,
            specular: 0.8, specularTint: V3(1.0, 0.85, 0.7), ior: 1.58,
            clearcoat: 0.9, clearcoatRoughness: 0.05,
            sheen: 0.6, sheenRoughness: 0.4, sheenTint: V3(1.0, 0.5, 0.25),
            transmission: 0.7, attenuationColor: V3(0.1, 0.8, 0.3), attenuationDistance: 0.6,
            thinWalled: false, subsurface: 0.4, subsurfaceRadius: V3(0.9, 0.3, 0.1),
            subsurfaceScale: 0.05, opacity: 0.65
        )
        let thinMat = VisualMaterial(color: V3(0.9, 0.95, 1.0), roughness: 0.1, transmission: 0.9, thinWalled: true)
        try game.setVisualMaterial(plain, named: "Plain")
        try game.setVisualMaterial(rich, named: "Rich")
        try game.setVisualMaterial(thinMat, named: "Thin")

        var ePlain = Entity(id: "PlainBox", position: D3(-2, 0, 0)); ePlain.visualMaterial = "Plain"
        var eRich = Entity(id: "RichBall", mesh: "sphere", position: D3(0, 0, 0)); eRich.visualMaterial = "Rich"
        var eThin = Entity(id: "ThinBall", mesh: "sphere", position: D3(2, 0, 0)); eThin.visualMaterial = "Thin"
        try game.upsert(ePlain); try game.upsert(eRich); try game.upsert(eThin)

        // glTF plain omits extensionsUsed & alphaMode BLEND
        let plainGLB = try game.exportGLB(entity: "PlainBox")
        let plainJSON = String(decoding: try GLTFSource.chunks(plainGLB).0, as: UTF8.self)
        XCTAssertFalse(plainJSON.contains("extensionsUsed"))
        XCTAssertFalse(plainJSON.contains("BLEND"))

        // glTF rich round-trip
        let richGLB = try game.exportGLB(entity: "RichBall")
        let richJSON = String(decoding: try GLTFSource.chunks(richGLB).0, as: UTF8.self)
        for ext in ["KHR_materials_ior", "KHR_materials_specular", "KHR_materials_clearcoat",
                    "KHR_materials_sheen", "KHR_materials_transmission", "KHR_materials_volume"] {
            XCTAssertTrue(richJSON.contains(ext), "Missing glTF extension \(ext)")
        }
        XCTAssertTrue(richJSON.contains("\"alphaMode\":\"BLEND\""))
        let imported = try XCTUnwrap(Model(data: richGLB, baseURL: dir).parts.first?.material)
        XCTAssertEqual(imported.specular ?? -1, 0.8, accuracy: 1e-5)
        XCTAssertEqual(imported.ior ?? -1, 1.58, accuracy: 1e-5)
        XCTAssertEqual(imported.clearcoat ?? -1, 0.9, accuracy: 1e-5)
        XCTAssertEqual(imported.clearcoatRoughness ?? -1, 0.05, accuracy: 1e-5)
        XCTAssertEqual(imported.sheen ?? -1, 0.6, accuracy: 1e-5)
        XCTAssertEqual(imported.sheenRoughness ?? -1, 0.4, accuracy: 1e-5)
        XCTAssertEqual((imported.sheenTint ?? .zero).y, 0.5, accuracy: 1e-5)
        XCTAssertEqual(imported.transmission ?? -1, 0.7, accuracy: 1e-5)
        XCTAssertEqual((imported.attenuationColor ?? .zero).y, 0.8, accuracy: 1e-5)
        XCTAssertEqual(imported.attenuationDistance ?? -1, 0.6, accuracy: 1e-5)
        XCTAssertEqual(imported.opacity ?? -1, 0.65, accuracy: 1e-5)

        let thinGLB = try game.exportGLB(entity: "ThinBall")
        let importedThin = try XCTUnwrap(Model(data: thinGLB, baseURL: dir).parts.first?.material)
        XCTAssertEqual(importedThin.thinWalled, true)

        // USD round-trip
        let usdURL = dir.appendingPathComponent("scene.usda")
        let pkg = try game.exportUSD()
        XCTAssertFalse(pkg.layer.contains("meridian:clearcoat"))
        try pkg.write(to: usdURL)
        let projectDir = dir.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let fresh = Game(seed: 2, terrain: false)
        let report = try fresh.importUSD(from: usdURL, assetRoot: projectDir, options: USDImportOptions(name: "PBR"))
        XCTAssertTrue(report.warnings.isEmpty, "Unexpected USD warnings: \(report.warnings)")
        let uPlain = try XCTUnwrap(fresh.visualMaterial(named: try XCTUnwrap(fresh.entities["PlainBox"]?.visualMaterial)))
        XCTAssertNil(uPlain.clearcoat); XCTAssertNil(uPlain.ior); XCTAssertNil(uPlain.opacity)
        let uRich = try XCTUnwrap(fresh.visualMaterial(named: try XCTUnwrap(fresh.entities["RichBall"]?.visualMaterial)))
        XCTAssertEqual(uRich.specular ?? -1, 0.8, accuracy: 1e-5)
        XCTAssertEqual((uRich.specularTint ?? .zero).z, 0.7, accuracy: 1e-5)
        XCTAssertEqual(uRich.ior ?? -1, 1.58, accuracy: 1e-5)
        XCTAssertEqual(uRich.clearcoat ?? -1, 0.9, accuracy: 1e-5)
        XCTAssertEqual(uRich.clearcoatRoughness ?? -1, 0.05, accuracy: 1e-5)
        XCTAssertEqual(uRich.sheen ?? -1, 0.6, accuracy: 1e-5)
        XCTAssertEqual(uRich.sheenRoughness ?? -1, 0.4, accuracy: 1e-5)
        XCTAssertEqual((uRich.sheenTint ?? .zero).z, 0.25, accuracy: 1e-5)
        XCTAssertEqual(uRich.transmission ?? -1, 0.7, accuracy: 1e-5)
        XCTAssertEqual((uRich.attenuationColor ?? .zero).x, 0.1, accuracy: 1e-5)
        XCTAssertEqual(uRich.attenuationDistance ?? -1, 0.6, accuracy: 1e-5)
        XCTAssertEqual(uRich.thinWalled, false)
        XCTAssertEqual(uRich.subsurface ?? -1, 0.4, accuracy: 1e-5)
        XCTAssertEqual((uRich.subsurfaceRadius ?? .zero).x, 0.9, accuracy: 1e-5)
        XCTAssertEqual(uRich.subsurfaceScale ?? -1, 0.05, accuracy: 1e-5)
        XCTAssertEqual(uRich.opacity ?? -1, 0.65, accuracy: 1e-5)
        let uThin = try XCTUnwrap(fresh.visualMaterial(named: try XCTUnwrap(fresh.entities["ThinBall"]?.visualMaterial)))
        XCTAssertEqual(uThin.thinWalled, true)

        #if os(macOS)
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/usdchecker") {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/usdchecker")
            proc.arguments = [usdURL.path]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            try proc.run()
            proc.waitUntilExit()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertEqual(proc.terminationStatus, 0, "usdchecker failed:\n\(output)")
        }
        #endif
    }

    func testBenchmarkAndOptionalContactSheets() throws {
        let outDir = ProcessInfo.processInfo.environment["MERIDIAN_PRINCIPLED_PNG_DIR"]
        let bench = outDir != nil || ProcessInfo.processInfo.environment["MERIDIAN_PRINCIPLED_BENCH"] != nil
        guard bench else { return }

        let checker = try Self.checkerTexture(cells: 16)
        let floor = Draw(mesh: .cube(), material: Material(color: V3(repeating: 1), roughness: 0.85, albedo: checker),
                         offset: V3(0, -0.7, 0), scale: V3(22, 0.2, 22))
        // Speed delta: standard vs principled layered on CPU and Metal path tracers
        let stdMat = Material(color: V3(0.55, 0.12, 0.12), metallic: 0.72, roughness: 0.34)
        let layMat = Material(color: V3(0.55, 0.12, 0.12), metallic: 0.72, roughness: 0.34,
                              clearcoat: 1, clearcoatRoughness: 0.03, sheen: 0.25, sheenRoughness: 0.4)
        let sStd = try Self.uniformScene([floor, Draw(mesh: Self.sphere, material: stdMat, offset: .zero, scale: V3(repeating: 0.6))],
                                         sky: V3(0.7, 0.78, 0.9), eye: D3(0, 0.4, 2.6))
        let sLay = try Self.uniformScene([floor, Draw(mesh: Self.sphere, material: layMat, offset: .zero, scale: V3(repeating: 0.6))],
                                         sky: V3(0.7, 0.78, 0.9), eye: D3(0, 0.4, 2.6))
        let bSettings = try RenderSettings(width: 256, height: 192)
        let cpu = RayRenderer()
        _ = try cpu.render(sStd, settings: bSettings, samples: 4, bounces: 4)
        let t0 = Date()
        _ = try cpu.render(sStd, settings: bSettings, samples: 32, bounces: 6)
        let cpuStdMs = Date().timeIntervalSince(t0) * 1000
        let t1 = Date()
        _ = try cpu.render(sLay, settings: bSettings, samples: 32, bounces: 6)
        let cpuLayMs = Date().timeIntervalSince(t1) * 1000
        print(String(format: "BENCH_CPU_PT 256x192@32spp: standard=%.1f ms layered=%.1f ms delta=%+.1f%%",
                     cpuStdMs, cpuLayMs, (cpuLayMs / cpuStdMs - 1) * 100))
        #if os(macOS)
        let gpu = try metalRay()
        _ = try gpu.render(sStd, settings: bSettings, samples: 4, bounces: 4)
        let gSettings = try RenderSettings(width: 512, height: 384)
        let gt0 = Date()
        _ = try gpu.render(sStd, settings: gSettings, samples: 128, bounces: 6)
        let gpuStdMs = Date().timeIntervalSince(gt0) * 1000
        let gt1 = Date()
        _ = try gpu.render(sLay, settings: gSettings, samples: 128, bounces: 6)
        let gpuLayMs = Date().timeIntervalSince(gt1) * 1000
        print(String(format: "BENCH_METAL_PT 512x384@128spp: standard=%.1f ms layered=%.1f ms delta=%+.1f%%",
                     gpuStdMs, gpuLayMs, (gpuLayMs / gpuStdMs - 1) * 100))
        #endif

        guard let outDir else { return }
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        func preset(_ name: String) -> Material {
            let v = VisualMaterial.presets[name]!
            var m = Material(color: v.color, metallic: v.metallic, roughness: v.roughness)
            m.applyLayers(from: v)
            return m
        }
        let emeraldThick = Material(color: V3(0.95, 0.99, 0.96), roughness: 0.02, ior: 1.52, transmission: 1,
                                    attenuationColor: V3(0.04, 0.85, 0.22), attenuationDistance: 0.45, thinWalled: false)
        let emeraldThin = Material(color: V3(0.95, 0.99, 0.96), roughness: 0.02, ior: 1.52, transmission: 1,
                                   attenuationColor: V3(0.04, 0.85, 0.22), attenuationDistance: 0.45, thinWalled: true)
        let ghost = Material(color: V3(0.25, 0.55, 0.95), roughness: 0.3, opacity: 0.4)
        let balls: [(String, Material)] = [
            ("matte", preset("matte")),
            ("carPaint", preset("carPaint")),
            ("ceramic", preset("ceramic")),
            ("velvet", preset("velvet")),
            ("clearGlass", preset("clearGlass")),
            ("frostedGlass", preset("frostedGlass")),
            ("emeraldThick", emeraldThick),
            ("emeraldThin", emeraldThin),
            ("wax", preset("wax")),
            ("jade", preset("jade")),
            ("ghost40", ghost),
            ("gold", preset("gold")),
        ]
        // Studio-style gradient HDR panorama for crisp reflections on clearcoat & glass
        let pw = 128, ph = 64
        var pano = [V4](repeating: .zero, count: pw * ph)
        for y in 0..<ph {
            let v = Float(y) / Float(ph - 1)
            let elev = (0.5 - v) * Float.pi
            for x in 0..<pw {
                let u = Float(x) / Float(pw - 1)
                let az = (u - 0.5) * 2 * Float.pi
                var c = elev > 0 ? mix(V3(0.55, 0.62, 0.72), V3(0.18, 0.28, 0.45), sinf(elev))
                    : mix(V3(0.35, 0.34, 0.33), V3(0.12, 0.12, 0.13), -sinf(elev))
                // Softbox highlights for specular readability
                if elev > 0.35 && elev < 0.85 && abs(az - 0.7) < 0.32 { c += V3(5.5, 5.2, 4.8) }
                if elev > 0.20 && elev < 0.55 && abs(az + 1.1) < 0.25 { c += V3(2.4, 2.8, 3.6) }
                pano[y * pw + x] = V4(c, 1)
            }
        }
        let lighting = ImageLighting(probe: EnvironmentProbe(panorama: try Texture2D(width: pw, height: ph, pixels: pano)),
                                     sky: SkyLight(map: "studio"))
        let checkerWall = Draw(mesh: .cube(), material: Material(color: V3(repeating: 1), roughness: 0.9, albedo: checker),
                               offset: V3(0, 2.0, -4.2), scale: V3(14, 6, 0.2))
        var draws: [Draw] = [
            Draw(mesh: .cube(), material: Material(color: V3(repeating: 1), roughness: 0.88, albedo: checker),
                 offset: V3(0, -0.7, 0), scale: V3(18, 0.2, 18)),
            checkerWall
        ]
        // 3 rows x 4 columns with clean spacing so all 12 balls are separated and unclipped
        for (idx, (_, mat)) in balls.enumerated() {
            let col = idx % 4, row = idx / 4
            let x = (Float(col) - 1.5) * 1.55
            let z = (Float(row) - 1.0) * 1.75
            draws.append(Draw(mesh: Self.sphere, material: mat, offset: V3(x, -0.02, z), scale: V3(repeating: 0.56)))
        }
        let eye = D3(0, 4.15, 7.9), target = D3(0, -0.08, 0.05)
        let dir = normalized(V3(target - eye))
        let cam = Camera(position: eye, yaw: atan2f(dir.x, -dir.z), pitch: asinf(dir.y), fovY: 0.52, near: 0.05, far: 100)
        let rel = -V3(eye)
        let placed = draws.map { Draw(mesh: $0.mesh, material: $0.material, offset: $0.offset + rel, scale: $0.scale, yaw: $0.yaw) }
        var sheet = RenderScene(camera: cam, draws: placed,
                                sunDirection: normalized(V3(0.45, 0.72, -0.52)),
                                sunColor: V3(2.8, 2.6, 2.3), fogDensity: 0,
                                lights: [PointLight(position: D3(-3.5, 2.2, 3.5), color: V3(0.85, 0.92, 1.0), intensity: 28, radius: 14)])
        sheet.imageLighting = lighting

        let sSheet = try RenderSettings(width: 960, height: 640)
        let sw = SoftwareRenderer()
        try sw.render(sheet, settings: sSheet).png(settings: sSheet)
            .write(to: URL(fileURLWithPath: outDir).appendingPathComponent("sheet-software.png"))
        #if os(macOS)
        let mr = try MetalRenderer()
        try mr.render(sheet, settings: sSheet).png(settings: sSheet)
            .write(to: URL(fileURLWithPath: outDir).appendingPathComponent("sheet-metal-raster.png"))
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, *), DirectMetalRenderer.isSupported {
            let dmr = try DirectMetalRenderer()
            try dmr.render(sheet, settings: sSheet).png(settings: sSheet)
                .write(to: URL(fileURLWithPath: outDir).appendingPathComponent("sheet-direct-metal.png"))
        }
        #endif
        try gpu.render(sheet, settings: sSheet, samples: 128, bounces: 8).png(settings: sSheet)
            .write(to: URL(fileURLWithPath: outDir).appendingPathComponent("sheet-metal-pt.png"))
        #endif
        // CPU path tracer hero close-up of 4 showcase balls (carPaint, velvet, clearGlass, wax)
        let heroBalls = [
            Draw(mesh: Self.sphere, material: preset("carPaint"), offset: V3(-2.1, -0.02, 0), scale: V3(repeating: 0.58)),
            Draw(mesh: Self.sphere, material: preset("velvet"), offset: V3(-0.7, -0.02, 0), scale: V3(repeating: 0.58)),
            Draw(mesh: Self.sphere, material: preset("clearGlass"), offset: V3(0.7, -0.02, 0), scale: V3(repeating: 0.58)),
            Draw(mesh: Self.sphere, material: preset("wax"), offset: V3(2.1, -0.02, 0), scale: V3(repeating: 0.58)),
        ]
        let hEye = D3(0, 0.9, 4.4), hTarget = D3(0, 0.0, 0)
        let hDir = normalized(V3(hTarget - hEye))
        let hCam = Camera(position: hEye, yaw: atan2f(hDir.x, -hDir.z), pitch: asinf(hDir.y), fovY: 0.42, near: 0.05, far: 100)
        let hRel = -V3(hEye)
        let hDraws = ([draws[0], draws[1]] + heroBalls).map {
            Draw(mesh: $0.mesh, material: $0.material, offset: $0.offset + hRel, scale: $0.scale, yaw: $0.yaw)
        }
        var hero = RenderScene(camera: hCam, draws: hDraws,
                               sunDirection: normalized(V3(0.45, 0.72, -0.52)),
                               sunColor: V3(3.2, 2.8, 2.3), fogDensity: 0,
                               lights: [PointLight(position: D3(-2.5, 1.8, 3.0), color: V3(0.85, 0.92, 1.0), intensity: 22, radius: 12)])
        hero.imageLighting = lighting
        let hSettings = try RenderSettings(width: 640, height: 240)
        try cpu.render(hero, settings: hSettings, samples: 48, bounces: 8).png(settings: hSettings)
            .write(to: URL(fileURLWithPath: outDir).appendingPathComponent("hero-cpu-pt.png"))
        #if os(macOS)
        try gpu.render(hero, settings: hSettings, samples: 128, bounces: 8).png(settings: hSettings)
            .write(to: URL(fileURLWithPath: outDir).appendingPathComponent("hero-metal-pt.png"))
        #endif
        print("WROTE_SHEETS_TO \(outDir)")
    }

    func testUSDPrincipledAnisotropyAndMapsRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-pbr-usd-maps-\(UUID().uuidString)")
        let srcRoot = dir.appendingPathComponent("src")
        let dstRoot = dir.appendingPathComponent("dst")
        try FileManager.default.createDirectory(at: srcRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let game = Game(seed: 3, terrain: false)
        func registerMask(_ key: String, value: Float) throws {
            let tex = try Texture2D(width: 4, height: 4, pixels: Array(repeating: V4(value, value, value, 1), count: 16))
            let url = srcRoot.appendingPathComponent("\(key).png")
            try tex.png(sRGB: true).write(to: url)
            try game.register(SceneAsset(kind: "texture", path: "\(key).png"), as: key, assetRoot: srcRoot)
        }
        try registerMask("coatMask", value: 0.7)
        try registerMask("sheenMask", value: 0.4)
        try registerMask("transMask", value: 0.6)
        try registerMask("opMask", value: 0.8)

        let full = VisualMaterial(
            color: V3(0.6, 0.5, 0.4), metallic: 0.8, roughness: 0.25,
            clearcoat: 0.6, sheen: 0.8, transmission: 0.5, opacity: 0.75,
            anisotropy: 0.72, anisotropyRotation: 0.25, energyCompensation: false,
            clearcoatMap: "coatMask", sheenMap: "sheenMask", transmissionMap: "transMask", opacityMap: "opMask"
        )
        var variant = full
        variant.anisotropy = 0.2
        let cutout = VisualMaterial(
            color: V3(0.4, 0.4, 0.4), alphaCutoff: 0.5, opacityMap: "opMask"
        )
        try game.setVisualMaterial(full, named: "BrushedFull")
        try game.setVisualMaterial(variant, named: "BrushedVariant")
        try game.setVisualMaterial(cutout, named: "CutoutWithMask")

        var e1 = Entity(id: "Full", position: D3(-2, 0, 0)); e1.visualMaterial = "BrushedFull"
        var e2 = Entity(id: "Var", position: D3(0, 0, 0)); e2.visualMaterial = "BrushedVariant"
        var e3 = Entity(id: "Cut", position: D3(2, 0, 0)); e3.visualMaterial = "CutoutWithMask"
        try game.upsert(e1); try game.upsert(e2); try game.upsert(e3)

        let usdURL = dir.appendingPathComponent("aniso.usda")
        let pkg = try game.exportUSD()
        XCTAssertTrue(pkg.layer.contains("inputs:clearcoat.connect"))
        XCTAssertTrue(pkg.layer.contains("inputs:opacity.connect"))
        XCTAssertTrue(pkg.layer.contains("meridian:anisotropy"))
        XCTAssertTrue(pkg.layer.contains("meridian:sheenMap"))
        XCTAssertTrue(pkg.layer.contains("meridian:transmissionMap"))
        XCTAssertTrue(pkg.layer.contains("meridian:opacityMap"))
        try pkg.write(to: usdURL)

        let fresh = Game(seed: 4, terrain: false)
        let report = try fresh.importUSD(from: usdURL, assetRoot: dstRoot, options: USDImportOptions(name: "Aniso"))
        XCTAssertTrue(report.warnings.isEmpty, "Unexpected USD warnings: \(report.warnings)")

        let mFull = try XCTUnwrap(fresh.visualMaterial(named: try XCTUnwrap(fresh.entities["Full"]?.visualMaterial)))
        let mVar = try XCTUnwrap(fresh.visualMaterial(named: try XCTUnwrap(fresh.entities["Var"]?.visualMaterial)))
        let mCut = try XCTUnwrap(fresh.visualMaterial(named: try XCTUnwrap(fresh.entities["Cut"]?.visualMaterial)))

        XCTAssertEqual(mFull.anisotropy ?? -1, 0.72, accuracy: 1e-4)
        XCTAssertEqual(mVar.anisotropy ?? -1, 0.2, accuracy: 1e-4, "Deduplication key must distinguish anisotropy")
        XCTAssertEqual(mFull.anisotropyRotation ?? -1, 0.25, accuracy: 1e-4)
        XCTAssertEqual(mFull.energyCompensation, false)
        XCTAssertEqual(mFull.clearcoat ?? -1, 0.6, accuracy: 1e-4)
        XCTAssertEqual(mFull.opacity ?? -1, 0.75, accuracy: 1e-4)

        for (label, key, expected) in [
            ("clearcoatMap", mFull.clearcoatMap, Float(0.7)),
            ("sheenMap", mFull.sheenMap, Float(0.4)),
            ("transmissionMap", mFull.transmissionMap, Float(0.6)),
            ("opacityMap", mFull.opacityMap, Float(0.8)),
        ] {
            let k = try XCTUnwrap(key, "Missing round-tripped \(label)")
            let tex = try XCTUnwrap(fresh.assets.textures[k], "Missing loaded texture for \(label)")
            XCTAssertEqual(tex.levels[0][0].x, expected, accuracy: 0.02, "\(label) value mismatch")
        }
        XCTAssertNotNil(mCut.opacityMap, "opacityMap must survive alongside alphaCutoff via meridian:opacityMap")
        XCTAssertEqual(mCut.alphaCutoff ?? -1, 0.5, accuracy: 1e-4)
    }
}
