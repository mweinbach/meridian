import Foundation
import XCTest
@testable import Meridian

final class AreaLightTests: XCTestCase {
    private func makePlaneQuadMesh(width: Float, height: Float) -> Mesh {
        let hx = width * 0.5
        let hy = height * 0.5
        let n = V3(0, 0, -1)
        let verts = [
            Vertex(position: V3(-hx, -hy, 0), normal: n, uv: V2(0, 0)),
            Vertex(position: V3(-hx, hy, 0), normal: n, uv: V2(0, 1)),
            Vertex(position: V3(hx, hy, 0), normal: n, uv: V2(1, 1)),
            Vertex(position: V3(hx, -hy, 0), normal: n, uv: V2(1, 0))
        ]
        let indices: [UInt32] = [0, 1, 2, 0, 2, 3]
        return Mesh(vertices: verts, indices: indices)
    }

    private func meanRGB(_ frame: HDRFrame, xRange: Range<Int>? = nil, yRange: Range<Int>? = nil) -> V3 {
        let xs = xRange ?? 0..<frame.width
        let ys = yRange ?? 0..<frame.height
        var sum = D3.zero
        var count = 0
        for y in ys {
            for x in xs {
                let p = frame.pixels[y * frame.width + x]
                XCTAssertTrue(p.x.isFinite && p.y.isFinite && p.z.isFinite, "Non-finite pixel at (\(x),\(y)): \(p)")
                sum += D3(p)
                count += 1
            }
        }
        return count > 0 ? V3(sum / Double(count)) : .zero
    }

    private func luma(_ c: V3) -> Float {
        0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
    }

    private func aimPitchYaw(from: D3, to: D3) -> (pitch: Float, yaw: Float) {
        let d = to - from
        let len = max(1e-9, d.norm)
        let f = d / len
        let pitch = Float(asin(max(-1, min(1, f.y))))
        let yaw = Float(atan2(f.x, -f.z))
        return (pitch, yaw)
    }

    private func darkBoxRoom(floorRoughness: Float = 0.85, floorColor: V3 = V3(0.5, 0.5, 0.5),
                             camera: Camera = Camera(position: D3(0, 2.2, 5.2), yaw: 0, pitch: -0.32, fovY: 0.9)) throws -> Game {
        let game = Game(terrain: false)
        var env = SceneEnvironment()
        env.sunColor = .zero
        env.fogDensity = 0
        game.environment = env
        game.camera = camera
        let floor = Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                           scale: V3(16, 1, 16), color: floorColor, roughness: floorRoughness)
        try game.upsert(floor)
        return game
    }

    private func darkScene(_ game: Game, ambient: Float = 0) -> RenderScene {
        var scene = game.scene(indirect: false)
        let tex = try! Texture2D(width: 4, height: 2, pixels: [V4](repeating: V4(ambient, ambient, ambient, 1), count: 8))
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: tex),
                                            sky: SkyLight(map: "studioBlack", intensity: 1, background: 1))
        return scene
    }

    func testCodableOmissionAndRoundTrip() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let decoder = JSONDecoder()

        let bare = Entity(id: "bare", position: .zero)
        let bareJSON = try XCTUnwrap(String(data: encoder.encode(bare), encoding: .utf8))
        XCTAssertFalse(bareJSON.contains("areaLight"))

        let pt = PointLight(position: D3(1, 2, 3))
        let ptJSON = try XCTUnwrap(String(data: encoder.encode(pt), encoding: .utf8))
        XCTAssertFalse(ptJSON.contains("castsShadow"))

        let minimal = AreaLight()
        let minJSON = try XCTUnwrap(String(data: encoder.encode(minimal), encoding: .utf8))
        for key in ["normalize", "spread", "twoSided", "visibleInCamera", "range", "castsShadow", "shadowBias", "enabled"] {
            XCTAssertFalse(minJSON.contains("\"\(key)\""), "Expected nil \(key) omitted")
        }
        XCTAssertEqual(try decoder.decode(AreaLight.self, from: Data(minJSON.utf8)), minimal)

        let full = AreaLight(shape: .tube, color: V3(0.9, 0.7, 0.5), intensity: 42,
                             width: 2.5, height: 1.4, radius: 0.18, normalize: true,
                             spread: 1.1, twoSided: true, visibleInCamera: true,
                             range: 25, castsShadow: true, shadowBias: 0.004, enabled: false)
        let fullData = try encoder.encode(full)
        XCTAssertEqual(try decoder.decode(AreaLight.self, from: fullData), full)

        var ptShadow = PointLight(position: D3(0, 3, 0), castsShadow: true)
        ptShadow.cone = SpotCone()
        XCTAssertEqual(try decoder.decode(PointLight.self, from: encoder.encode(ptShadow)), ptShadow)
    }

    func testValidationRefusalsAndActiveCap() throws {
        let game = Game(terrain: false)
        func checkInvalid(_ mutate: (inout AreaLight) -> Void) {
            var e = Entity(id: "bad", position: .zero, hidden: true)
            var a = AreaLight()
            mutate(&a)
            e.areaLight = a
            XCTAssertThrowsError(try game.upsert(e))
        }
        checkInvalid { $0.intensity = -1 }
        checkInvalid { $0.intensity = .nan }
        checkInvalid { $0.intensity = 2e9 }
        checkInvalid { $0.width = 0 }
        checkInvalid { $0.height = 2e4 }
        checkInvalid { $0.radius = -0.1 }
        checkInvalid { $0.spread = 0.001 }
        checkInvalid { $0.spread = 4.0 }
        checkInvalid { $0.range = 0.001 }
        checkInvalid { $0.range = 2e6 }
        checkInvalid { $0.shadowBias = -0.01 }
        checkInvalid { $0.shadowBias = 0.2 }
        checkInvalid { $0.color = V3(-0.1, 1, 1) }
        checkInvalid { $0.color = V3(70000, 1, 1) }

        // Restore also validates areaLight.
        var valid = Entity(id: "ok", position: .zero, hidden: true)
        valid.areaLight = AreaLight(intensity: 10)
        try game.upsert(valid)
        let saved = try game.save()
        let restored = Game(terrain: false)
        try restored.load(saved)
        XCTAssertEqual(restored.entities["ok"]?.areaLight?.intensity, 10)

        // Cap at 16 deterministically by influence when > 16 are active.
        let many = Game(terrain: false)
        for i in 0..<24 {
            var e = Entity(id: String(format: "L%02d", i), position: D3(Double(i), 2, 0), hidden: true)
            e.areaLight = AreaLight(intensity: i < 16 ? 50 : 1)
            try many.upsert(e)
        }
        many.camera = Camera(position: D3(0, 2, 5))
        let scene = many.scene(indirect: false)
        XCTAssertEqual(scene.areaLights.count, AreaLight.maximumActive)
        let ids = scene.areaLights.map(\.id)
        XCTAssertEqual(ids, ids.sorted())
        XCTAssertEqual(Set(ids), Set((0..<16).map { String(format: "L%02d", $0) }))
    }

    func testAnimationRegistryAndPropertyDriver() throws {
        for path in ["areaLight.intensity", "areaLight.color", "areaLight.width",
                     "areaLight.height", "areaLight.radius", "areaLight.spread", "areaLight.enabled"] {
            XCTAssertNotNil(AnimationRegistry.property(path, on: .entity("k")), "Missing \(path)")
        }

        let game = Game(terrain: false)
        try game.upsert(Entity(id: "ctrl", position: D3(5, 0, 0)))
        try game.upsert(Entity(id: "lamp", position: D3(0, 3, 0), hidden: true))

        let driver = PropertyDriver(
            name: "dimmer",
            target: .property(target: .entity("lamp"), path: "areaLight.intensity"),
            variables: [DriverVariable(name: "x", kind: .property, target: .entity("ctrl"), path: "position", channel: 0)],
            expression: "x * 10"
        )
        // Rejected when entity has no areaLight.
        XCTAssertThrowsError(try game.setDriver(driver))

        var lamp = try XCTUnwrap(game.entities["lamp"])
        lamp.areaLight = AreaLight(intensity: 1)
        try game.upsert(lamp)
        try game.setDriver(driver)

        let presented = try XCTUnwrap(game.presentedEntity("lamp"))
        XCTAssertEqual(presented.areaLight?.intensity ?? 0, 50, accuracy: 0.01)

        // Removing areaLight while a driver targets it is rejected.
        lamp.areaLight = nil
        XCTAssertThrowsError(try game.upsert(lamp))
        XCTAssertNotNil(game.entities["lamp"]?.areaLight)
    }

    func testZeroRegressionWhenEmpty() throws {
        let gameA = try darkBoxRoom(floorRoughness: 0.5)
        try gameA.upsert(Entity(id: "box", mesh: "cube", position: D3(0, 0.5, 0), color: V3(0.7, 0.3, 0.2)))
        var env = gameA.environment
        env.sunColor = V3(3, 2.5, 2)
        env.lights = [PointLight(position: D3(2, 3, 2), intensity: 15, radius: 10, cone: SpotCone())]
        gameA.environment = env

        let gameB = Game(terrain: false)
        try gameB.load(try gameA.save())
        var disabled = Entity(id: "offLight", position: D3(0, 4, 0), hidden: true)
        disabled.areaLight = AreaLight(intensity: 100, enabled: false)
        try gameB.upsert(disabled)

        let sceneA = gameA.scene(indirect: false)
        let sceneB = gameB.scene(indirect: false)
        XCTAssertTrue(sceneA.areaLights.isEmpty)
        XCTAssertTrue(sceneB.areaLights.isEmpty)

        let settings = try RenderSettings(width: 64, height: 48)
        let sw = SoftwareRenderer()
        XCTAssertEqual(sw.render(sceneA, settings: settings).pixels, sw.render(sceneB, settings: settings).pixels)

        let cpuPT = RayRenderer()
        XCTAssertEqual(try cpuPT.render(sceneA, settings: settings, samples: 4, bounces: 1).pixels,
                       try cpuPT.render(sceneB, settings: settings, samples: 4, bounces: 1).pixels)

        #if canImport(MetalKit)
        let metal = try MetalRenderer()
        XCTAssertEqual(try metal.render(sceneA, settings: settings).pixels,
                       try metal.render(sceneB, settings: settings).pixels)
        #endif

        #if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let direct = try DirectMetalRenderer()
            XCTAssertEqual(try direct.render(sceneA, settings: settings).pixels,
                           try direct.render(sceneB, settings: settings).pixels)
        }
        #endif

        #if os(macOS)
        if MetalRayRenderer.isSupported {
            let gpuPT = try MetalRayRenderer()
            XCTAssertEqual(try gpuPT.render(sceneA, settings: settings, samples: 4, bounces: 1).pixels,
                           try gpuPT.render(sceneB, settings: settings, samples: 4, bounces: 1).pixels)
        }
        #endif
    }

    func testMISMatchesEmissiveQuadReference() throws {
        // Compare a downward-facing 2x2 rectangle AreaLight against a 2x2 emissive quad mesh
        // of identical radiance in a dark scene (floor only, bounce = 1).
        let radiance = V3(12, 10, 8)
        let width: Float = 2.0
        let height: Float = 2.0
        let lightPos = D3(0, 3.0, 0)

        let gameArea = try darkBoxRoom(floorRoughness: 0.7, floorColor: V3(0.6, 0.6, 0.6),
                                       camera: Camera(position: D3(0, 2.0, 4.5), yaw: 0, pitch: -0.45, fovY: 0.9))
        var lamp = Entity(id: "softbox", position: lightPos, hidden: true)
        lamp.pitch = -Float.pi * 0.5
        lamp.areaLight = AreaLight(shape: .rectangle, color: radiance, intensity: 1, width: width, height: height,
                                   visibleInCamera: true)
        try gameArea.upsert(lamp)

        let gameMesh = try darkBoxRoom(floorRoughness: 0.7, floorColor: V3(0.6, 0.6, 0.6),
                                       camera: Camera(position: D3(0, 2.0, 4.5), yaw: 0, pitch: -0.45, fovY: 0.9))
        gameMesh.register(mesh: makePlaneQuadMesh(width: width, height: height), as: "quad2x2")
        var card = Entity(id: "card", mesh: "quad2x2", position: lightPos, color: .zero, emission: radiance, roughness: 1)
        card.pitch = -Float.pi * 0.5
        try gameMesh.upsert(card)

        let settings = try RenderSettings(width: 96, height: 72)
        let roiX = 24..<72
        let roiY = 36..<66
        let cpu = RayRenderer()
        let cpuArea = meanRGB(try cpu.render(darkScene(gameArea), settings: settings, samples: 64, bounces: 1), xRange: roiX, yRange: roiY)
        let cpuMesh = meanRGB(try cpu.render(darkScene(gameMesh), settings: settings, samples: 64, bounces: 1), xRange: roiX, yRange: roiY)
        let relCPU = abs(luma(cpuArea) - luma(cpuMesh)) / max(1e-4, luma(cpuMesh))
        print(String(format: "[AreaLight MIS CPU] area=%.4f mesh=%.4f relDiff=%.2f%%", luma(cpuArea), luma(cpuMesh), relCPU * 100))
        XCTAssertGreaterThan(luma(cpuMesh), 0.1)
        XCTAssertLessThan(relCPU, 0.05, "CPU area light vs emissive quad differed by \(relCPU * 100)%")

        #if os(macOS)
        if MetalRayRenderer.isSupported {
            let gpu = try MetalRayRenderer()
            let gpuArea = meanRGB(try gpu.render(darkScene(gameArea), settings: settings, samples: 128, bounces: 1), xRange: roiX, yRange: roiY)
            let gpuMesh = meanRGB(try gpu.render(darkScene(gameMesh), settings: settings, samples: 128, bounces: 1), xRange: roiX, yRange: roiY)
            let relGPU = abs(luma(gpuArea) - luma(gpuMesh)) / max(1e-4, luma(gpuMesh))
            print(String(format: "[AreaLight MIS GPU] area=%.4f mesh=%.4f relDiff=%.2f%%", luma(gpuArea), luma(gpuMesh), relGPU * 100))
            XCTAssertLessThan(relGPU, 0.05, "Metal area light vs emissive quad differed by \(relGPU * 100)%")
        }
        #endif
    }

    func testCPUAndMetalPathTracerParityAllShapes() throws {
        #if os(macOS)
        guard MetalRayRenderer.isSupported else { throw XCTSkip("Metal ray tracing unavailable") }
        let cpu = RayRenderer()
        let gpu = try MetalRayRenderer()
        let settings = try RenderSettings(width: 64, height: 48)

        let cases: [(String, AreaLight, Float)] = [
            ("rectangle", AreaLight(shape: .rectangle, color: V3(1, 0.85, 0.7), intensity: 14, width: 2.0, height: 1.2), -Float.pi * 0.5),
            ("rectSpread", AreaLight(shape: .rectangle, color: V3(1, 1, 1), intensity: 25, width: 1.5, height: 1.5, spread: 0.9), -Float.pi * 0.5),
            ("rectTwoSided", AreaLight(shape: .rectangle, color: V3(0.9, 0.95, 1), intensity: 12, width: 1.8, height: 1.0, twoSided: true), Float.pi * 0.5),
            ("disk", AreaLight(shape: .disk, color: V3(0.7, 0.9, 1), intensity: 18, radius: 0.9), -Float.pi * 0.5),
            ("sphere", AreaLight(shape: .sphere, color: V3(1, 0.75, 0.5), intensity: 22, radius: 0.45), 0),
            ("tube", AreaLight(shape: .tube, color: V3(0.85, 1, 0.85), intensity: 20, width: 2.4, radius: 0.18), 0),
            ("normalized", AreaLight(shape: .rectangle, color: V3(1, 1, 1), intensity: 40, width: 2.0, height: 2.0, normalize: true), -Float.pi * 0.5)
        ]

        for (label, light, pitch) in cases {
            let game = try darkBoxRoom(floorRoughness: 0.65)
            var lamp = Entity(id: "lamp", position: D3(0, 2.8, 0), hidden: true)
            lamp.pitch = pitch
            lamp.areaLight = light
            try game.upsert(lamp)
            let scene = darkScene(game)
            let cMean = meanRGB(try cpu.render(scene, settings: settings, samples: 64, bounces: 1), xRange: 16..<48, yRange: 24..<44)
            let gMean = meanRGB(try gpu.render(scene, settings: settings, samples: 128, bounces: 1), xRange: 16..<48, yRange: 24..<44)
            let rel = abs(luma(cMean) - luma(gMean)) / max(1e-4, luma(gMean))
            print(String(format: "[AreaLight Parity %@] cpu=%.4f gpu=%.4f relDiff=%.2f%%", label, luma(cMean), luma(gMean), rel * 100))
            XCTAssertGreaterThan(luma(gMean), 0.05, "\(label) should illuminate floor")
            XCTAssertLessThan(rel, 0.08, "\(label) CPU vs Metal PT mismatch: \(rel * 100)%")
        }

        // visibleInCamera check: look directly at a glowing rectangle.
        let camGame = try darkBoxRoom(camera: Camera(position: D3(0, 1.5, 4), yaw: 0, pitch: 0, fovY: 0.8))
        var card = Entity(id: "card", position: D3(0, 1.5, 0), hidden: true)
        card.yaw = Float.pi // face +Z toward camera
        card.areaLight = AreaLight(shape: .rectangle, color: V3(1, 0.5, 0.25), intensity: 6, width: 2, height: 2, visibleInCamera: true)
        try camGame.upsert(card)
        let visCPU = meanRGB(try cpu.render(darkScene(camGame), settings: settings, samples: 4, bounces: 1), xRange: 28..<36, yRange: 20..<28)
        let visGPU = meanRGB(try gpu.render(darkScene(camGame), settings: settings, samples: 4, bounces: 1), xRange: 28..<36, yRange: 20..<28)
        XCTAssertEqual(visCPU.x, 6.0, accuracy: 0.05)
        XCTAssertEqual(visGPU.x, 6.0, accuracy: 0.05)

        card.areaLight?.visibleInCamera = false
        try camGame.upsert(card)
        let hidCPU = meanRGB(try cpu.render(darkScene(camGame), settings: settings, samples: 4, bounces: 1), xRange: 28..<36, yRange: 20..<28)
        let hidGPU = meanRGB(try gpu.render(darkScene(camGame), settings: settings, samples: 4, bounces: 1), xRange: 28..<36, yRange: 20..<28)
        XCTAssertLessThan(hidCPU.x, 2.0)
        XCTAssertLessThan(hidGPU.x, 2.0)
        #endif
    }

    func testSoftboxPenumbraAndRasterLocalShadows() throws {
        // 1. Small vs large rectangle area light penumbra width in path tracer.
        func shadowScan(size: Float) throws -> [Float] {
            let cam = Camera(position: D3(0, 6.5, 0.01), yaw: 0, pitch: -1.56, fovY: 0.9)
            let game = try darkBoxRoom(floorRoughness: 0.95, floorColor: V3(0.8, 0.8, 0.8), camera: cam)
            try game.upsert(Entity(id: "blocker", mesh: "cube", position: D3(0, 1.5, 0),
                                   scale: V3(0.8, 0.2, 2.5), color: V3(0.2, 0.2, 0.2)))
            var lamp = Entity(id: "lamp", position: D3(0, 4.0, 0), hidden: true)
            lamp.pitch = -Float.pi * 0.5
            lamp.areaLight = AreaLight(shape: .rectangle, color: V3(1, 1, 1), intensity: 60,
                                       width: size, height: size, normalize: true)
            try game.upsert(lamp)
            let settings = try RenderSettings(width: 128, height: 32)
            let frame: HDRFrame
            #if os(macOS)
            if MetalRayRenderer.isSupported {
                frame = try MetalRayRenderer().render(darkScene(game), settings: settings, samples: 96, bounces: 1)
            } else {
                frame = try RayRenderer().render(darkScene(game), settings: settings, samples: 32, bounces: 1)
            }
            #else
            frame = try RayRenderer().render(darkScene(game), settings: settings, samples: 32, bounces: 1)
            #endif
            return (0..<settings.width).map { x in luma(frame.pixels[16 * settings.width + x]) }
        }
        let smallScan = try shadowScan(size: 0.15)
        let largeScan = try shadowScan(size: 2.0)
        func penumbraWidth(_ scan: [Float]) -> Int {
            let rightHalf = Array(scan[64..<128])
            guard let hi = rightHalf.max(), let lo = rightHalf.min(), hi > lo + 1e-3 else { return 0 }
            let lowT = lo + 0.15 * (hi - lo)
            let highT = lo + 0.85 * (hi - lo)
            return rightHalf.filter { $0 > lowT && $0 < highT }.count
        }
        let smallW = penumbraWidth(smallScan)
        let largeW = penumbraWidth(largeScan)
        print("[AreaLight Penumbra] smallWidth=\(smallW) largeWidth=\(largeW)")
        XCTAssertGreaterThan(largeW, smallW, "Larger softbox should have a wider penumbra")

        // 2. Raster local shadows for rectangle AreaLight and spot PointLight.
        func checkRasterShadow(useArea: Bool) throws {
            let cam = Camera(position: D3(0, 5.5, 4.5), yaw: 0, pitch: -0.82, fovY: 0.9)
            let game = try darkBoxRoom(floorRoughness: 0.9, floorColor: V3(0.8, 0.8, 0.8), camera: cam)
            try game.upsert(Entity(id: "pillar", mesh: "cube", position: D3(0, 1.0, 0),
                                   scale: V3(1.0, 2.0, 1.0), color: V3(0.3, 0.3, 0.3)))
            if useArea {
                var lamp = Entity(id: "key", position: D3(-3.5, 3.5, 0), hidden: true)
                let aim = aimPitchYaw(from: lamp.position, to: D3(0, 0.5, 0))
                lamp.pitch = aim.pitch
                lamp.yaw = aim.yaw
                lamp.areaLight = AreaLight(shape: .rectangle, color: V3(1, 1, 1), intensity: 25,
                                           width: 1.0, height: 1.0, castsShadow: true)
                try game.upsert(lamp)
            } else {
                var env = game.environment
                env.lights = [PointLight(position: D3(-3.5, 3.5, 0), color: V3(1, 1, 1), intensity: 80, radius: 20,
                                         cone: SpotCone(direction: normalized(V3(3.5, -3.0, 0)), inner: 0.45, outer: 0.9),
                                         castsShadow: true)]
                game.environment = env
            }
            let scene = darkScene(game)
            let settings = try RenderSettings(width: 96, height: 72)
            func assertShadowed(_ frame: HDRFrame, _ label: String) {
                // Lit side is left of pillar (x ~ 22..34), shadowed side is right of pillar (x ~ 62..74).
                let lit = luma(meanRGB(frame, xRange: 20..<34, yRange: 38..<52))
                let dark = luma(meanRGB(frame, xRange: 64..<78, yRange: 38..<52))
                print(String(format: "[LocalShadow %@ %@] lit=%.4f dark=%.4f", useArea ? "area" : "spot", label, lit, dark))
                XCTAssertGreaterThan(lit, 0.05, "\(label) lit region too dark")
                XCTAssertLessThan(dark, lit * 0.45, "\(label) expected clear shadow behind pillar")
            }
            assertShadowed(SoftwareRenderer().render(scene, settings: settings), "SW")
            #if canImport(MetalKit)
            assertShadowed(try MetalRenderer().render(scene, settings: settings), "Metal")
            #endif
            #if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
            if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
                assertShadowed(try DirectMetalRenderer().render(scene, settings: settings), "Metal4")
            }
            #endif
        }
        try checkRasterShadow(useArea: true)
        try checkRasterShadow(useArea: false)

        // 3. castsShadow: false disables shadow occlusion in path tracers.
        let cam = Camera(position: D3(0, 5.5, 4.5), yaw: 0, pitch: -0.82, fovY: 0.9)
        let game = try darkBoxRoom(floorRoughness: 0.9, floorColor: V3(0.8, 0.8, 0.8), camera: cam)
        try game.upsert(Entity(id: "pillar", mesh: "cube", position: D3(0, 1.0, 0),
                               scale: V3(1.0, 2.0, 1.0), color: V3(0.3, 0.3, 0.3)))
        var lamp = Entity(id: "key", position: D3(-3.5, 3.5, 0), hidden: true)
        let aim = aimPitchYaw(from: lamp.position, to: D3(0, 0.5, 0))
        lamp.pitch = aim.pitch
        lamp.yaw = aim.yaw
        lamp.areaLight = AreaLight(shape: .rectangle, color: V3(1, 1, 1), intensity: 25, width: 1.0, height: 1.0, castsShadow: true)
        try game.upsert(lamp)
        let settings = try RenderSettings(width: 64, height: 48)
        let cpu = RayRenderer()
        let shadowed = luma(meanRGB(try cpu.render(darkScene(game), settings: settings, samples: 8, bounces: 1), xRange: 42..<52, yRange: 25..<34))
        lamp.areaLight?.castsShadow = false
        try game.upsert(lamp)
        let unshadowed = luma(meanRGB(try cpu.render(darkScene(game), settings: settings, samples: 8, bounces: 1), xRange: 42..<52, yRange: 25..<34))
        XCTAssertGreaterThan(unshadowed, shadowed * 2.0 + 0.05)
    }

    func testUSDRoundTripAllShapesAndChecker() throws {
        let game = Game(terrain: false)
        var env = SceneEnvironment()
        env.lights = [PointLight(position: D3(0, 5, 0), color: V3(1, 0.9, 0.8), intensity: 12, radius: 15, castsShadow: true)]
        game.environment = env

        var rect = Entity(id: "KeyRect", position: D3(-2, 3, 1), hidden: true)
        rect.yaw = 0.5
        rect.pitch = -0.4
        rect.areaLight = AreaLight(shape: .rectangle, color: V3(1, 0.8, 0.6), intensity: 20,
                                   width: 2.2, height: 1.1, normalize: true, spread: 1.0,
                                   twoSided: true, visibleInCamera: true, range: 18,
                                   castsShadow: true, shadowBias: 0.003)
        try game.upsert(rect)

        var disk = Entity(id: "RimDisk", position: D3(3, 2, -2), hidden: true)
        disk.areaLight = AreaLight(shape: .disk, color: V3(0.5, 0.75, 1), intensity: 30, radius: 0.8)
        try game.upsert(disk)

        var sphere = Entity(id: "BulbSphere", position: D3(0, 2.5, 0), hidden: true)
        sphere.areaLight = AreaLight(shape: .sphere, color: V3(1, 1, 1), intensity: 15, radius: 0.35, castsShadow: false)
        try game.upsert(sphere)

        var tube = Entity(id: "StripTube", position: D3(0, 4, -1), hidden: true)
        tube.areaLight = AreaLight(shape: .tube, color: V3(0.8, 1, 0.9), intensity: 18, width: 3.2, radius: 0.14)
        try game.upsert(tube)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("usd-area-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pkg = try game.exportUSD()
        XCTAssertTrue(pkg.layer.contains("def RectLight \"KeyRect\""))
        XCTAssertTrue(pkg.layer.contains("def DiskLight \"RimDisk\""))
        XCTAssertTrue(pkg.layer.contains("def SphereLight \"BulbSphere\""))
        XCTAssertTrue(pkg.layer.contains("bool treatAsPoint = 0"))
        XCTAssertTrue(pkg.layer.contains("def CylinderLight \"StripTube\""))

        let url = dir.appendingPathComponent("lights.usda")
        try pkg.layer.write(to: url, atomically: true, encoding: .utf8)

        #if os(macOS)
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/usdchecker") {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/usdchecker")
            proc.arguments = [url.path]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            try proc.run()
            proc.waitUntilExit()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertEqual(proc.terminationStatus, 0, "usdchecker failed:\n\(output)")
        }
        #endif

        let imported = Game(terrain: false)
        let report = try imported.importUSD(from: url, assetRoot: dir, options: USDImportOptions(name: "lights"))
        XCTAssertTrue(report.warnings.allSatisfy { !$0.contains("approximated as a point light") })

        // Original SphereLight with treatAsPoint = 1 stays a PointLight.
        XCTAssertEqual(imported.environment.lights.count, 1)
        XCTAssertEqual(imported.environment.lights[0].castsShadow, true)

        let ir = try XCTUnwrap(imported.entities["KeyRect"]?.areaLight)
        XCTAssertEqual(ir.shape, .rectangle)
        XCTAssertEqual(ir.width, 2.2, accuracy: 1e-3)
        XCTAssertEqual(ir.height, 1.1, accuracy: 1e-3)
        XCTAssertEqual(ir.normalize, true)
        XCTAssertEqual(ir.spread ?? 0, 1.0, accuracy: 1e-2)
        XCTAssertEqual(ir.twoSided, true)
        XCTAssertEqual(ir.visibleInCamera, true)
        XCTAssertEqual(ir.range ?? 0, 18, accuracy: 1e-2)
        XCTAssertEqual(ir.castsShadow, true)
        XCTAssertEqual(ir.shadowBias ?? 0, 0.003, accuracy: 1e-4)

        let id = try XCTUnwrap(imported.entities["RimDisk"]?.areaLight)
        XCTAssertEqual(id.shape, .disk)
        XCTAssertEqual(id.radius, 0.8, accuracy: 1e-3)

        let isp = try XCTUnwrap(imported.entities["BulbSphere"]?.areaLight)
        XCTAssertEqual(isp.shape, .sphere)
        XCTAssertEqual(isp.radius, 0.35, accuracy: 1e-3)
        XCTAssertEqual(isp.castsShadow, false)

        let it = try XCTUnwrap(imported.entities["StripTube"]?.areaLight)
        XCTAssertEqual(it.shape, .tube)
        XCTAssertEqual(it.width, 3.2, accuracy: 1e-3)
        XCTAssertEqual(it.radius, 0.14, accuracy: 1e-3)
    }

    func testDeterminismAndNoNaNOnLightPlane() throws {
        let game = try darkBoxRoom(floorRoughness: 0.2)
        // Put rectangle, disk, sphere, and tube literally intersecting/sitting on the floor plane y = 0.
        var r = Entity(id: "r", position: D3(0, 0, 0), hidden: true)
        r.pitch = -Float.pi * 0.5
        r.areaLight = AreaLight(shape: .rectangle, intensity: 20, width: 2, height: 2, twoSided: true)
        var d = Entity(id: "d", position: D3(1, 0, 0), hidden: true)
        d.areaLight = AreaLight(shape: .disk, intensity: 20, radius: 1, twoSided: true)
        var s = Entity(id: "s", position: D3(-1, 0, 0), hidden: true)
        s.areaLight = AreaLight(shape: .sphere, intensity: 20, radius: 0.8)
        var t = Entity(id: "t", position: D3(0, 0, -1), hidden: true)
        t.areaLight = AreaLight(shape: .tube, intensity: 20, width: 2, radius: 0.3)
        for e in [r, d, s, t] { try game.upsert(e) }

        let scene = darkScene(game)
        let settings = try RenderSettings(width: 64, height: 48)
        let sw1 = SoftwareRenderer().render(scene, settings: settings)
        let sw2 = SoftwareRenderer().render(scene, settings: settings)
        XCTAssertEqual(sw1.pixels, sw2.pixels)
        _ = meanRGB(sw1)

        let cpu1 = try RayRenderer().render(scene, settings: settings, samples: 4, bounces: 1)
        let cpu2 = try RayRenderer().render(scene, settings: settings, samples: 4, bounces: 1)
        XCTAssertEqual(cpu1.pixels, cpu2.pixels)
        _ = meanRGB(cpu1)

        #if canImport(MetalKit)
        let m1 = try MetalRenderer().render(scene, settings: settings)
        _ = meanRGB(m1)
        // Also exercise emissive-mesh + area-light pipelines (surfaceLitArea and surfaceLitPrincipledArea).
        var glow = Entity(id: "glow", mesh: "cube", position: D3(2.2, 0.8, -1.5),
                          scale: V3(repeating: 0.4), color: .zero, emission: V3(8, 8, 8))
        glow.emissionLight = true
        var paint = Entity(id: "paint", mesh: "sphere", position: D3(-1.5, 0.8, -1.0), scale: V3(repeating: 0.5))
        paint.visualMaterial = "carPaint"
        try game.upsert(glow)
        try game.upsert(paint)
        let litScene = darkScene(game)
        _ = meanRGB(try MetalRenderer().render(litScene, settings: settings))
        #if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            _ = meanRGB(try DirectMetalRenderer().render(litScene, settings: settings))
        }
        #endif
        #endif
        #if os(macOS)
        if MetalRayRenderer.isSupported {
            let g1 = try MetalRayRenderer().render(scene, settings: settings, samples: 4, bounces: 1)
            _ = meanRGB(g1)
        }
        #endif
    }

    func testTimingAndOptionalVisualCaptures() throws {
        let outDir = ProcessInfo.processInfo.environment["MERIDIAN_AREA_LIGHT_OUT"]

        func buildStudioScene() throws -> Game {
            let cam = Camera(position: D3(0, 2.3, 6.4), yaw: 0, pitch: -0.22, fovY: 0.82)
            let game = try darkBoxRoom(floorRoughness: 0.08, floorColor: V3(0.06, 0.06, 0.07), camera: cam)
            // Back wall for nice light falloff.
            try game.upsert(Entity(id: "wall", mesh: "cube", position: D3(0, 3.0, -5.0),
                                   scale: V3(16, 8, 0.4), color: V3(0.09, 0.09, 0.11), roughness: 0.75))
            // CarPaint sphere (left-center).
            var car = Entity(id: "carSphere", mesh: "sphere", position: D3(-1.35, 0.85, 0.2), scale: V3(repeating: 0.85))
            car.visualMaterial = "carPaint"
            try game.upsert(car)
            // Matte sphere (right-center).
            try game.upsert(Entity(id: "matteSphere", mesh: "sphere", position: D3(0.6, 0.75, 0.7),
                                   scale: V3(repeating: 0.75), color: V3(0.75, 0.74, 0.72), roughness: 0.88))
            // Tall pillar (right, casts crisp shadow).
            try game.upsert(Entity(id: "pillar", mesh: "cube", position: D3(2.0, 1.35, -0.6),
                                   scale: V3(0.65, 2.7, 0.65), color: V3(0.55, 0.56, 0.58), roughness: 0.55))

            // Warm rectangle softbox key (left, visibleInCamera: true).
            var key = Entity(id: "key", position: D3(-3.3, 2.6, 1.2), hidden: true)
            let keyAim = aimPitchYaw(from: key.position, to: D3(0, 0.9, 0))
            key.pitch = keyAim.pitch
            key.yaw = keyAim.yaw
            key.areaLight = AreaLight(shape: .rectangle, color: V3(1.0, 0.78, 0.55), intensity: 22,
                                      width: 1.8, height: 1.1, visibleInCamera: true, castsShadow: true)
            try game.upsert(key)

            // Cool disk rim (right-back).
            var rim = Entity(id: "rim", position: D3(3.4, 2.4, -1.6), hidden: true)
            let rimAim = aimPitchYaw(from: rim.position, to: D3(0, 0.9, 0.2))
            rim.pitch = rimAim.pitch
            rim.yaw = rimAim.yaw
            rim.areaLight = AreaLight(shape: .disk, color: V3(0.55, 0.78, 1.0), intensity: 28,
                                      radius: 0.75, castsShadow: true)
            try game.upsert(rim)

            // Overhead tube strip light.
            var tube = Entity(id: "strip", position: D3(0, 4.1, 0.2), hidden: true)
            tube.areaLight = AreaLight(shape: .tube, color: V3(0.95, 0.97, 1.0), intensity: 16,
                                       width: 3.4, radius: 0.10)
            try game.upsert(tube)

            // Subtle sphere fill for 4-light benchmark.
            var fill = Entity(id: "fill", position: D3(0, 1.8, 3.8), hidden: true)
            fill.areaLight = AreaLight(shape: .sphere, color: V3(0.85, 0.9, 1.0), intensity: 4, radius: 0.25)
            try game.upsert(fill)
            return game
        }

        let studio = try buildStudioScene()
        let scene = darkScene(studio, ambient: 0.008)
        let settings = try RenderSettings(width: 512, height: 384)
        func measure(_ label: String, _ block: () throws -> HDRFrame) rethrows -> HDRFrame {
            let t0 = Date()
            let frame = try block()
            let ms = Date().timeIntervalSince(t0) * 1000
            print(String(format: "[AreaLight Timing] %@: %.1f ms", label, ms))
            return frame
        }

        let sw = SoftwareRenderer()
        _ = sw.render(scene, settings: try RenderSettings(width: 64, height: 48))
        let swFrame = measure("SW raster 512x384 (4 lights, 2 shadows)") { sw.render(scene, settings: settings) }

        #if canImport(MetalKit)
        let metal = try MetalRenderer()
        _ = try metal.render(scene, settings: try RenderSettings(width: 64, height: 48))
        let metalFrame = try measure("Metal raster 512x384 (4 lights, 2 shadows)") { try metal.render(scene, settings: settings) }
        #endif

        #if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let direct = try DirectMetalRenderer()
            _ = try direct.render(scene, settings: try RenderSettings(width: 64, height: 48))
            _ = try measure("Metal4 raster 512x384 (4 lights, 2 shadows)") { try direct.render(scene, settings: settings) }
        }
        #endif

        guard let outDir else { return }
        let outURL = URL(fileURLWithPath: outDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        func save(_ frame: HDRFrame, _ name: String) throws {
            let data = frame.png(settings: settings)
            let dest = outURL.appendingPathComponent(name)
            try data.write(to: dest)
            print("[AreaLight PNG] \(dest.path)")
        }

        try save(swFrame, "01_studio_sw_raster.png")
        #if canImport(MetalKit)
        try save(metalFrame, "01_studio_metal_raster.png")
        #endif
        let cpuPT = RayRenderer()
        let cpuFrame = try measure("CPU PT 512x384 (48 spp, 2 bounces)") {
            try cpuPT.render(scene, settings: settings, samples: 48, bounces: 2)
        }
        try save(cpuFrame, "01_studio_cpu_pt_48spp.png")

        #if os(macOS)
        if MetalRayRenderer.isSupported {
            let gpuPT = try MetalRayRenderer()
            _ = try gpuPT.render(scene, settings: try RenderSettings(width: 64, height: 48), samples: 4, bounces: 2)
            let gpuFrame = try measure("Metal PT 512x384 (128 spp, 2 bounces)") {
                try gpuPT.render(scene, settings: settings, samples: 128, bounces: 2)
            }
            try save(gpuFrame, "01_studio_metal_pt_128spp.png")

            // 2. Narrow spread (30 deg) vs wide spread (180 deg) on a wall/floor.
            for (deg, tag) in [(Float(30), "02_spread_30deg.png"), (Float(180), "02_spread_180deg.png")] {
                let cam = Camera(position: D3(0, 2.0, 5.5), yaw: 0, pitch: -0.18, fovY: 0.85)
                let g = try darkBoxRoom(floorRoughness: 0.85, floorColor: V3(0.55, 0.55, 0.55), camera: cam)
                try g.upsert(Entity(id: "wall", mesh: "cube", position: D3(0, 2.5, -2.5),
                                    scale: V3(12, 6, 0.3), color: V3(0.65, 0.65, 0.65), roughness: 0.9))
                var lamp = Entity(id: "key", position: D3(0, 2.8, 0.8), hidden: true)
                lamp.pitch = -0.55
                lamp.areaLight = AreaLight(shape: .rectangle, color: V3(1, 0.92, 0.8), intensity: 40,
                                           width: 0.8, height: 0.8,
                                           spread: deg < 179 ? deg * Float.pi / 180 : nil)
                try g.upsert(lamp)
                let f = try gpuPT.render(darkScene(g, ambient: 0.004), settings: settings, samples: 64, bounces: 1)
                try save(f, tag)
            }

            // 3. Hard vs soft penumbra: 0.15 m vs 2.0 m rectangle softbox.
            for (sz, tag) in [(Float(0.15), "03_penumbra_015m.png"), (Float(2.0), "03_penumbra_200m.png")] {
                let cam = Camera(position: D3(0, 3.6, 4.8), yaw: 0, pitch: -0.58, fovY: 0.82)
                let g = try darkBoxRoom(floorRoughness: 0.85, floorColor: V3(0.7, 0.7, 0.7), camera: cam)
                try g.upsert(Entity(id: "pillar", mesh: "cube", position: D3(-0.3, 1.0, 0),
                                    scale: V3(0.6, 2.0, 0.6), color: V3(0.35, 0.35, 0.38), roughness: 0.7))
                var lamp = Entity(id: "key", position: D3(-3.0, 3.4, 0), hidden: true)
                let aim = aimPitchYaw(from: lamp.position, to: D3(0, 0.4, 0))
                lamp.pitch = aim.pitch
                lamp.yaw = aim.yaw
                lamp.areaLight = AreaLight(shape: .rectangle, color: V3(1, 0.92, 0.82), intensity: 65,
                                           width: sz, height: sz, normalize: true)
                try g.upsert(lamp)
                let f = try gpuPT.render(darkScene(g, ambient: 0.004), settings: settings, samples: 96, bounces: 1)
                try save(f, tag)
            }
        }
        #endif
    }
}
