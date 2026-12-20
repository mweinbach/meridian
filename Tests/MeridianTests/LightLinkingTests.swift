import Foundation
import XCTest
@testable import Meridian

final class LightLinkingTests: XCTestCase {
    private static func makeLinkedGame(linked: Bool, withLights: Bool = true, principled: Bool = false) throws -> Game {
        let game = Game(terrain: false)
        if principled {
            try game.setVisualMaterial(VisualMaterial(color: V3(0.85, 0.85, 0.85), roughness: 0.8, clearcoat: 0.01), named: "coat")
        }
        let eye = D3(0, 1.4, 5.2)
        let dir = normalized(V3(D3(0, 0.5, 0) - eye))
        game.camera = Camera(position: eye, yaw: atan2f(dir.x, -dir.z), pitch: asinf(dir.y),
                             fovY: 0.72, near: 0.1, far: 40)
        game.environment.sunDirection = normalized(V3(0, -1, 0))
        game.environment.sunColor = .zero
        game.environment.fogDensity = 0
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                               scale: V3(10, 1, 10), color: V3(0.12, 0.12, 0.14), roughness: 0.9))
        var left = Entity(id: "left", mesh: "cube", position: D3(-1.3, 0.5, 0),
                          scale: V3(1.1, 1.1, 1.1), color: V3(0.85, 0.85, 0.85), roughness: 0.8)
        var right = Entity(id: "right", mesh: "cube", position: D3(1.3, 0.5, 0),
                           scale: V3(1.1, 1.1, 1.1), color: V3(0.85, 0.85, 0.85), roughness: 0.8)
        if principled { left.visualMaterial = "coat"; right.visualMaterial = "coat" }
        try game.upsert(left)
        try game.upsert(right)
        if linked {
            try game.setCollection(SceneCollection(name: "leftOnly", entities: ["left"]))
            try game.setCollection(SceneCollection(name: "rightOnly", entities: ["right"]))
        }
        guard withLights else { return game }
        // Bright red area light linked to leftOnly (or all when unlinked).
        var key = Entity(id: "redArea", mesh: "cube", position: D3(0, 1.6, 3.0),
                         hidden: true)
        key.pitch = -0.25
        key.areaLight = AreaLight(shape: .rectangle, color: V3(1, 0, 0), intensity: 60,
                                  width: 2.0, height: 1.5, castsShadow: false,
                                  includeCollections: linked ? ["leftOnly"] : nil)
        try game.upsert(key)
        // Bright blue point light excluding leftOnly (so only illuminates right when linked).
        game.environment.lights = [
            PointLight(position: D3(0, 1.6, 3.0), color: V3(0, 0, 1), intensity: 100, radius: 20,
                       castsShadow: false, excludeCollections: linked ? ["leftOnly"] : nil)
        ]
        return game
    }

    private static func averageBox(_ frame: HDRFrame, x0: Int, y0: Int, x1: Int, y1: Int) -> V3 {
        var sum = V3.zero
        var n = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                sum += frame.pixels[y * frame.width + x]
                n += 1
            }
        }
        return n > 0 ? sum / Float(n) : .zero
    }

    func testValidationAnd32LightLimitAndJSONRoundTrip() throws {
        XCTAssertNotNil(LightLinking.fault(include: [""], exclude: nil))
        XCTAssertNotNil(LightLinking.fault(include: [" a"], exclude: nil))
        XCTAssertNotNil(LightLinking.fault(include: ["a", "a"], exclude: nil))
        XCTAssertNotNil(LightLinking.fault(include: nil, exclude: ["b", "b"]))
        XCTAssertNotNil(LightLinking.fault(include: ["a"], exclude: ["a"]))
        XCTAssertNil(LightLinking.fault(include: ["a"], exclude: ["b"]))
        XCTAssertNil(LightLinking.fault(include: [], exclude: nil))

        // Omit nil fields in JSON.
        let plain = PointLight(position: .zero)
        let plainJSON = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        XCTAssertFalse(plainJSON.contains("includeCollections"))
        XCTAssertFalse(plainJSON.contains("excludeCollections"))

        let linkedArea = AreaLight(includeCollections: ["hero"], excludeCollections: ["bg"])
        let data = try JSONEncoder().encode(linkedArea)
        let decoded = try JSONDecoder().decode(AreaLight.self, from: data)
        XCTAssertEqual(decoded.includeCollections, ["hero"])
        XCTAssertEqual(decoded.excludeCollections, ["bg"])

        // 32 simultaneously linked lights succeed; 33rd fails.
        let game = Game(terrain: false)
        var pts = [PointLight]()
        for i in 0..<32 {
            pts.append(PointLight(position: D3(Double(i), 2, 0), intensity: 10, radius: 5,
                                  includeCollections: ["g"]))
        }
        game.environment.lights = pts
        XCTAssertNoThrow(try game.validateLightLinks())
        var extra = Entity(id: "extra", mesh: "cube", position: D3(0, 3, 0), hidden: true)
        extra.areaLight = AreaLight(intensity: 10, includeCollections: ["g"])
        XCTAssertThrowsError(try game.upsert(extra))

        // Unlinked draw mask stays .max and reflection/LOD preserve it.
        var draw = Draw(mesh: Mesh.cube(), material: Material(), offset: .zero)
        XCTAssertEqual(draw.lightMask, UInt32.max)
        draw.lightMask = 0x5
        XCTAssertEqual(draw.replacing(mesh: Mesh.cube()).lightMask, 0x5)
        XCTAssertEqual(draw.modelingReady.lightMask, 0x5)
    }

    func testIncludeAndExcludeSemanticsAcrossRenderers() throws {
        let outDir = ProcessInfo.processInfo.environment["MERIDIAN_LANE1_PNG_OUT"]
        let w = outDir != nil ? 192 : 64
        let h = outDir != nil ? 128 : 48
        let settings = try RenderSettings(width: w, height: h)
        let gameBefore = try Self.makeLinkedGame(linked: false)
        let gameAfter = try Self.makeLinkedGame(linked: true)
        let gameAmbient = try Self.makeLinkedGame(linked: false, withLights: false)
        let sceneBefore = gameBefore.scene(indirect: false, aspect: settings.renderAspect)
        let sceneAfter = gameAfter.scene(indirect: false, aspect: settings.renderAspect)
        let sceneAmbient = gameAmbient.scene(indirect: false, aspect: settings.renderAspect)
        XCTAssertFalse(sceneBefore.hasLightLinking)
        XCTAssertTrue(sceneAfter.hasLightLinking)

        // Sample regions centered on the left and right cubes.
        let lx0 = w * 24 / 100, lx1 = w * 34 / 100
        let rx0 = w * 66 / 100, rx1 = w * 76 / 100
        let y0 = h * 48 / 100, y1 = h * 60 / 100

        func assertSeparated(_ name: String, before: HDRFrame, after: HDRFrame, ambient: HDRFrame) {
            let bL = Self.averageBox(before, x0: lx0, y0: y0, x1: lx1, y1: y1) - Self.averageBox(ambient, x0: lx0, y0: y0, x1: lx1, y1: y1)
            let bR = Self.averageBox(before, x0: rx0, y0: y0, x1: rx1, y1: y1) - Self.averageBox(ambient, x0: rx0, y0: y0, x1: rx1, y1: y1)
            let aL = Self.averageBox(after, x0: lx0, y0: y0, x1: lx1, y1: y1) - Self.averageBox(ambient, x0: lx0, y0: y0, x1: lx1, y1: y1)
            let aR = Self.averageBox(after, x0: rx0, y0: y0, x1: rx1, y1: y1) - Self.averageBox(ambient, x0: rx0, y0: y0, x1: rx1, y1: y1)
            XCTAssertGreaterThan(bL.x, 0.5, "\(name) before left red")
            XCTAssertGreaterThan(bL.z, 0.5, "\(name) before left blue")
            XCTAssertGreaterThan(bR.x, 0.5, "\(name) before right red")
            XCTAssertGreaterThan(bR.z, 0.5, "\(name) before right blue")
            // After linking: left loses blue point light, right loses red area light (net of sky ambient;
            // allow small 1-bounce indirect bounce from the blue-lit floor in path tracers).
            let bleedLimit: Float = name.contains("PT") ? max(0.25, 0.12 * max(bL.z, bR.x)) : 0.02
            XCTAssertGreaterThan(aL.x, 0.5, "\(name) after left red")
            XCTAssertLessThan(abs(aL.z), bleedLimit, "\(name) after left blue suppressed (net \(aL), before \(bL))")
            XCTAssertLessThan(abs(aR.x), bleedLimit, "\(name) after right red suppressed (net \(aR), before \(bR))")
            XCTAssertGreaterThan(aR.z, 0.5, "\(name) after right blue")
        }

        // Software raster
        let sw = SoftwareRenderer()
        assertSeparated("Software",
                        before: sw.render(sceneBefore, settings: settings),
                        after: sw.render(sceneAfter, settings: settings),
                        ambient: sw.render(sceneAmbient, settings: settings))

        // CPU path tracer
        let cpu = RayRenderer()
        let cpuBefore = try cpu.render(sceneBefore, settings: settings, samples: 8, bounces: 1)
        let cpuAfter = try cpu.render(sceneAfter, settings: settings, samples: 8, bounces: 1)
        let cpuAmb = try cpu.render(sceneAmbient, settings: settings, samples: 8, bounces: 1)
        assertSeparated("CPU PT", before: cpuBefore, after: cpuAfter, ambient: cpuAmb)

        #if os(macOS)
        let metal3 = try MetalRenderer()
        let m3Before = try metal3.render(sceneBefore, settings: settings)
        let m3After = try metal3.render(sceneAfter, settings: settings)
        let m3Amb = try metal3.render(sceneAmbient, settings: settings)
        assertSeparated("Metal 3 raster", before: m3Before, after: m3After, ambient: m3Amb)

        let pBefore = try Self.makeLinkedGame(linked: false, principled: true).scene(indirect: true, aspect: settings.renderAspect)
        let pAfter = try Self.makeLinkedGame(linked: true, principled: true).scene(indirect: true, aspect: settings.renderAspect)
        let pAmb = try Self.makeLinkedGame(linked: false, withLights: false, principled: true).scene(indirect: true, aspect: settings.renderAspect)
        assertSeparated("Metal 3 raster principled",
                        before: try metal3.render(pBefore, settings: settings),
                        after: try metal3.render(pAfter, settings: settings),
                        ambient: try metal3.render(pAmb, settings: settings))

        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let metal4 = try DirectMetalRenderer()
            let m4Before = try metal4.render(sceneBefore, settings: settings)
            let m4After = try metal4.render(sceneAfter, settings: settings)
            let m4Amb = try metal4.render(sceneAmbient, settings: settings)
            assertSeparated("Metal 4 raster", before: m4Before, after: m4After, ambient: m4Amb)
            assertSeparated("Metal 4 raster principled",
                            before: try metal4.render(pBefore, settings: settings),
                            after: try metal4.render(pAfter, settings: settings),
                            ambient: try metal4.render(pAmb, settings: settings))
        }
        #endif

        if MetalRayRenderer.isSupported {
            let gpu = try MetalRayRenderer()
            // Warm up unlinked and linked PSOs before timing.
            let warm = try RenderSettings(width: 16, height: 16)
            _ = try gpu.render(sceneBefore, settings: warm, samples: 1, bounces: 1)
            _ = try gpu.render(sceneAfter, settings: warm, samples: 1, bounces: 1)
            let tB = ContinuousClock.now
            let gpuBefore = try gpu.render(sceneBefore, settings: settings, samples: 16, bounces: 1)
            let dB = ContinuousClock.now - tB
            let tA = ContinuousClock.now
            let gpuAfter = try gpu.render(sceneAfter, settings: settings, samples: 16, bounces: 1)
            let dA = ContinuousClock.now - tA
            let gpuAmb = try gpu.render(sceneAmbient, settings: settings, samples: 16, bounces: 1)
            assertSeparated("Metal PT", before: gpuBefore, after: gpuAfter, ambient: gpuAmb)
            if ProcessInfo.processInfo.environment["MERIDIAN_LANE1_BENCH"] != nil {
                let bMs = Double(dB.components.seconds) * 1000 + Double(dB.components.attoseconds) * 1e-15
                let aMs = Double(dA.components.seconds) * 1000 + Double(dA.components.attoseconds) * 1e-15
                print(String(format: "BENCH lightLink %dx%d 16spp unlinked=%.2fms linked=%.2fms", w, h, bMs, aMs))
            }

            if let outDir {
                let folder = URL(fileURLWithPath: outDir, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try cpuBefore.png(settings: settings).write(to: folder.appendingPathComponent("ll-cpu-before.png"))
                try cpuAfter.png(settings: settings).write(to: folder.appendingPathComponent("ll-cpu-after.png"))
                try gpuBefore.png(settings: settings).write(to: folder.appendingPathComponent("ll-metal-pt-before.png"))
                try gpuAfter.png(settings: settings).write(to: folder.appendingPathComponent("ll-metal-pt-after.png"))
                try m3Before.png(settings: settings).write(to: folder.appendingPathComponent("ll-metal-raster-before.png"))
                try m3After.png(settings: settings).write(to: folder.appendingPathComponent("ll-metal-raster-after.png"))
            }
        }
        #endif
    }
}
