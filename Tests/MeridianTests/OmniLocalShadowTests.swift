import Foundation
import XCTest
@testable import Meridian

final class OmniLocalShadowTests: XCTestCase {
    private enum OmniKind: String, CaseIterable {
        case point, sphere, tube
    }

    private func makeWalledRoom(_ kind: OmniKind, camera: Camera) throws -> Game {
        let game = Game(terrain: false)
        var env = SceneEnvironment()
        env.sunColor = .zero
        env.fogDensity = 0
        if kind == .point {
            env.lights = [PointLight(position: D3(0, 2.2, 0), color: V3(1.0, 0.95, 0.88),
                                     intensity: 45, radius: 18, cone: nil, castsShadow: true)]
        }
        game.environment = env
        game.camera = camera

        // Floor, ceiling, and 4 walls forming an 8x5x8 room.
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.25, 0),
                               scale: V3(8.5, 0.5, 8.5), color: V3(0.75, 0.74, 0.72), roughness: 0.9))
        try game.upsert(Entity(id: "wallN", mesh: "cube", position: D3(0, 2.25, -4.0),
                               scale: V3(8.5, 5.0, 0.4), color: V3(0.78, 0.76, 0.74), roughness: 0.9))
        try game.upsert(Entity(id: "wallS", mesh: "cube", position: D3(0, 2.25, 4.0),
                               scale: V3(8.5, 5.0, 0.4), color: V3(0.78, 0.76, 0.74), roughness: 0.9))
        try game.upsert(Entity(id: "wallW", mesh: "cube", position: D3(-4.0, 2.25, 0),
                               scale: V3(0.4, 5.0, 8.5), color: V3(0.72, 0.62, 0.58), roughness: 0.9))
        try game.upsert(Entity(id: "wallE", mesh: "cube", position: D3(4.0, 2.25, 0),
                               scale: V3(0.4, 5.0, 8.5), color: V3(0.58, 0.66, 0.76), roughness: 0.9))

        // Four pillars around the central light (one toward each cardinal direction)
        // to exercise +X, -X, +Z, -Z cube faces simultaneously.
        let pillars: [(String, D3)] = [
            ("pE", D3(1.6, 1.4, 0.0)),
            ("pW", D3(-1.6, 1.4, 0.0)),
            ("pN", D3(0.0, 1.4, -1.6)),
            ("pS", D3(0.0, 1.4, 1.6)),
        ]
        for (id, pos) in pillars {
            try game.upsert(Entity(id: id, mesh: "cube", position: pos,
                                   scale: V3(0.55, 2.8, 0.55), color: V3(0.28, 0.29, 0.31), roughness: 0.65))
        }

        if kind == .sphere {
            var lamp = Entity(id: "lamp", position: D3(0, 2.2, 0), hidden: true)
            lamp.areaLight = AreaLight(shape: .sphere, color: V3(1.0, 0.92, 0.82), intensity: 280,
                                       radius: 0.14, normalize: false, range: 18, castsShadow: true)
            try game.upsert(lamp)
        } else if kind == .tube {
            var lamp = Entity(id: "lamp", position: D3(0, 2.2, 0), hidden: true)
            lamp.areaLight = AreaLight(shape: .tube, color: V3(0.92, 0.96, 1.0), intensity: 160,
                                       width: 0.8, radius: 0.08, normalize: false, range: 18, castsShadow: true)
            try game.upsert(lamp)
        }
        return game
    }

    private func darkScene(_ game: Game, ambient: Float = 0.0) -> RenderScene {
        var scene = game.scene(indirect: false)
        let tex = try! Texture2D(width: 4, height: 2, pixels: [V4](repeating: V4(ambient, ambient, ambient, 1), count: 8))
        scene.imageLighting = ImageLighting(probe: EnvironmentProbe(panorama: tex),
                                            sky: SkyLight(map: "studioBlack", intensity: 1, background: 1))
        return scene
    }

    private func meanLuma(_ frame: HDRFrame, x: Range<Int>, y: Range<Int>) -> Float {
        var sum: Double = 0
        var count = 0
        for py in y {
            for px in x {
                let c = frame.pixels[py * frame.width + px]
                XCTAssertTrue(c.x.isFinite && c.y.isFinite && c.z.isFinite)
                sum += Double(0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z)
                count += 1
            }
        }
        return count > 0 ? Float(sum / Double(count)) : 0
    }

    func testAtlasLayoutAndUniformSize() throws {
        XCTAssertLessThanOrEqual(MemoryLayout<AreaLightUniforms>.stride, 4096)
        XCTAssertEqual(MemoryLayout<AreaLightUniforms>.stride, 2320)

        // Spot-only scene stays exact 2048x2048.
        let spotGame = Game(terrain: false)
        spotGame.environment.sunColor = .zero
        spotGame.environment.lights = [PointLight(position: D3(0, 3, 0), color: V3(1, 1, 1), intensity: 20, radius: 10,
                                                  cone: SpotCone(direction: V3(0, -1, 0), inner: 0.4, outer: 0.8),
                                                  castsShadow: true)]
        try spotGame.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0), scale: V3(10, 1, 10)))
        let spotPlan = LocalShadowAtlas.plan(darkScene(spotGame), shadows: true)
        XCTAssertFalse(spotPlan.hasOmni)
        XCTAssertEqual(spotPlan.atlasWidth, 2048)
        XCTAssertEqual(spotPlan.atlasHeight, 2048)
        XCTAssertEqual(spotPlan.spotTileSize, 1024)
        XCTAssertEqual(spotPlan.slots.count, 1)

        // Omni point light expands to 4096x2048 with 512x512 cube faces.
        let cam = Camera(position: D3(0, 7.5, 0.01), yaw: 0, pitch: -1.56, fovY: 1.0)
        let omniGame = try makeWalledRoom(.point, camera: cam)
        let omniPlan = LocalShadowAtlas.plan(darkScene(omniGame), shadows: true)
        XCTAssertTrue(omniPlan.hasOmni)
        XCTAssertEqual(omniPlan.atlasWidth, 4096)
        XCTAssertEqual(omniPlan.atlasHeight, 2048)
        XCTAssertEqual(omniPlan.omniSlots.count, 1)
        XCTAssertEqual(omniPlan.pointSlotByIndex[0], LocalShadowAtlas.maximumSlots)
        XCTAssertTrue(omniPlan.views.allSatisfy { $0.tileSize == 512 })
    }

    func testOmniShadowsCastInAllFourDirectionsAcrossRenderers() throws {
        // Top-down camera looking straight down at the 4-pillar room.
        let cam = Camera(position: D3(0, 7.5, 0.01), yaw: 0, pitch: -1.56, fovY: 1.0)
        let settings = try RenderSettings(width: 96, height: 96)
        let sw = SoftwareRenderer()
        #if canImport(MetalKit)
        let metal = try MetalRenderer()
        #endif
        #if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
        var renderDirect: ((RenderScene, RenderSettings) throws -> HDRFrame)?
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let renderer = try DirectMetalRenderer()
            renderDirect = { try renderer.render($0, settings: $1) }
        }
        #endif

        for kind in OmniKind.allCases {
            let game = try makeWalledRoom(kind, camera: cam)
            let scene = darkScene(game)
            func verify(_ frame: HDRFrame, _ label: String) {
                // Diagonal floor patches are unoccluded (lit); patches radially outward behind
                // each of the 4 cardinal pillars are in shadow.
                let litNE = meanLuma(frame, x: 64..<74, y: 22..<32)
                let litSW = meanLuma(frame, x: 22..<32, y: 64..<74)
                let lit = 0.5 * (litNE + litSW)
                let darkE = meanLuma(frame, x: 80..<88, y: 45..<51)
                let darkW = meanLuma(frame, x: 8..<16, y: 45..<51)
                let darkN = meanLuma(frame, x: 45..<51, y: 8..<16)
                let darkS = meanLuma(frame, x: 45..<51, y: 80..<88)
                print(String(format: "[OmniShadow %@ %@] lit=%.4f E=%.4f W=%.4f N=%.4f S=%.4f",
                             kind.rawValue, label, lit, darkE, darkW, darkN, darkS))
                XCTAssertGreaterThan(lit, 0.04, "\(kind.rawValue) \(label) lit diagonal too dark")
                XCTAssertLessThan(darkE, lit * 0.45, "\(kind.rawValue) \(label) missing +X shadow")
                XCTAssertLessThan(darkW, lit * 0.45, "\(kind.rawValue) \(label) missing -X shadow")
                XCTAssertLessThan(darkN, lit * 0.45, "\(kind.rawValue) \(label) missing -Z shadow")
                XCTAssertLessThan(darkS, lit * 0.45, "\(kind.rawValue) \(label) missing +Z shadow")
            }

            verify(sw.render(scene, settings: settings), "SW")
            #if canImport(MetalKit)
            verify(try metal.render(scene, settings: settings), "Metal3")
            #endif
            #if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
            if let renderDirect {
                verify(try renderDirect(scene, settings), "Metal4")
            }
            #endif
        }
    }

    func testMixedSpotAndOmniAndCapacityCap() throws {
        // 1 spot + 4 omni + 1 extra omni (5th should be deterministically dropped).
        let cam = Camera(position: D3(0, 5, 5), yaw: 0, pitch: -0.7, fovY: 0.9)
        let game = try makeWalledRoom(.point, camera: cam)
        game.environment.lights.append(PointLight(position: D3(-2, 4, 2), color: V3(1, 1, 1),
                                                  intensity: 40, radius: 15,
                                                  cone: SpotCone(direction: normalized(V3(0.5, -1, -0.5)), inner: 0.3, outer: 0.7),
                                                  castsShadow: true))
        for k in 0..<4 {
            var lamp = Entity(id: "s\(k)", position: D3(Double(k) * 0.5 - 0.75, 3.0, 0.5), hidden: true)
            lamp.areaLight = AreaLight(shape: .sphere, color: V3(1, 1, 1), intensity: Float(10 + k * 5),
                                       radius: 0.1, range: 15, castsShadow: true)
            try game.upsert(lamp)
        }
        let scene = darkScene(game)
        let plan = LocalShadowAtlas.plan(scene, shadows: true)
        XCTAssertEqual(plan.slots.count, 1)
        XCTAssertEqual(plan.omniSlots.count, 4)
        XCTAssertEqual(plan.spotTileSize, 1024)
        let planAgain = LocalShadowAtlas.plan(scene, shadows: true)
        XCTAssertEqual(plan.areaSlotByIndex, planAgain.areaSlotByIndex)
        XCTAssertEqual(plan.pointSlotByIndex, planAgain.pointSlotByIndex)

        // Render mixed spot+omni in Metal 3 and Metal 4 to verify zero validation errors and finite output.
        let settings = try RenderSettings(width: 64, height: 48)
        _ = meanLuma(SoftwareRenderer().render(scene, settings: settings), x: 0..<64, y: 0..<48)
        #if canImport(MetalKit)
        _ = meanLuma(try MetalRenderer().render(scene, settings: settings), x: 0..<64, y: 0..<48)
        #endif
        #if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            _ = meanLuma(try DirectMetalRenderer().render(scene, settings: settings), x: 0..<64, y: 0..<48)
        }
        #endif
    }

    func testTimingAndOptionalVisualCaptures() throws {
        let outDir = ProcessInfo.processInfo.environment["MERIDIAN_OMNI_SHADOW_OUT"]
        let cam = Camera(position: D3(0.0, 6.2, 3.2), yaw: 0, pitch: -1.08, fovY: 0.95)
        let settings = try RenderSettings(width: 384, height: 384)
        let sw = SoftwareRenderer()
        #if canImport(MetalKit)
        let metal = try MetalRenderer()
        #endif
        #if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
        var renderDirect: ((RenderScene, RenderSettings) throws -> HDRFrame)?
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let renderer = try DirectMetalRenderer()
            renderDirect = { try renderer.render($0, settings: $1) }
        }
        #endif

        func timed(_ label: String, _ block: () throws -> HDRFrame) rethrows -> HDRFrame {
            let t0 = Date()
            let frame = try block()
            print(String(format: "[OmniShadow Timing] %@: %.2f ms", label, Date().timeIntervalSince(t0) * 1000))
            return frame
        }

        let kindsToRender: [OmniKind] = outDir != nil ? OmniKind.allCases : [.point]
        for kind in kindsToRender {
            let game = try makeWalledRoom(kind, camera: cam)
            let scene = darkScene(game, ambient: 0.015)
            // Warm up on tiny frame before timing.
            let warm = try RenderSettings(width: 64, height: 64)
            _ = sw.render(scene, settings: warm)
            let swFrame = timed("\(kind.rawValue) SW 384x384") { sw.render(scene, settings: settings) }
            #if canImport(MetalKit)
            _ = try metal.render(scene, settings: warm)
            let m3Frame = try timed("\(kind.rawValue) Metal3 384x384") { try metal.render(scene, settings: settings) }
            #endif
            #if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
            var m4Frame: HDRFrame?
            if let renderDirect {
                _ = try renderDirect(scene, warm)
                m4Frame = try timed("\(kind.rawValue) Metal4 384x384") { try renderDirect(scene, settings) }
            }
            #endif

            if let outDir {
                let dir = URL(fileURLWithPath: outDir, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                func save(_ f: HDRFrame, _ name: String) throws {
                    let p = dir.appendingPathComponent(name)
                    try f.png(settings: settings).write(to: p)
                    print("[OmniShadow PNG] \(p.path)")
                }
                try save(swFrame, "omni_\(kind.rawValue)_sw.png")
                #if canImport(MetalKit)
                try save(m3Frame, "omni_\(kind.rawValue)_metal3.png")
                #endif
                #if compiler(>=6.4) && canImport(MetalKit) && canImport(MetalFX)
                if let m4Frame { try save(m4Frame, "omni_\(kind.rawValue)_metal4.png") }
                #endif
                #if os(macOS)
                if MetalRayRenderer.isSupported {
                    let pt = try MetalRayRenderer()
                    let ptFrame = try timed("\(kind.rawValue) MetalPT 64spp") {
                        try pt.render(scene, settings: settings, samples: 64, bounces: 1)
                    }
                    try save(ptFrame, "omni_\(kind.rawValue)_pt.png")
                }
                #endif
            }
        }
    }
}
