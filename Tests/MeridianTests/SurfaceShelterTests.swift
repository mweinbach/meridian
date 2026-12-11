import XCTest
@_spi(MeridianShaders) @testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class SurfaceShelterTests: XCTestCase {
    private let eye = D3(1e12, 3, -1e12)

    private func shelter(_ id: String, _ center: D3, _ size: V3) -> Entity {
        var room = Entity(id: id, position: center, scale: size, hidden: true)
        room.reverb = ReverbZone(blend: 10, shelter: true)
        return room
    }

    @MainActor func testOneFloorStaysWetOutsideAndDryInsideAcrossRenderers() async throws {
        let game = Game(terrain: false)
        game.camera = Camera(position: eye, pitch: -0.47, fovY: 0.85)
        game.environment.sunDirection = normalized(V3(-0.35, 0.95, 0.6))
        game.environment.fogDensity = 0
        try game.upsert(Entity(id: "floor", position: eye + D3(0, -1.35, -4), scale: V3(20, 0.2, 18)))
        let dry = game.scene()
        game.environment.weather = Weather(wetness: 1)
        let wet = game.scene()
        // The bottom of the room coincides exactly with the floor.
        try game.upsert(shelter("room", eye + D3(-2.1, -0.25, -1.8), V3(4.6, 2, 5)))
        let split = game.scene()
        XCTAssertEqual(split.allDraws.count, 1)
        XCTAssertEqual(split.weather?.wetness, 1)
        XCTAssertEqual(game.weather(at: eye)?.wetness, 0)
        let settings = try RenderSettings(width: 96, height: 48)
        func check(_ render: (RenderScene) throws -> HDRFrame) throws {
            let a = try render(dry), b = try render(wet), c = try render(split)
            for (offset, expected) in [(0, a), (48, b)] {
                var contrast: Float = 0, error: Float = 0
                for row in 24...38 {
                    for x in 16...31 {
                        let i = row * 96 + x + offset
                        contrast = max(contrast, length(a.pixels[i] - b.pixels[i]))
                        error = max(error, length(c.pixels[i] - expected.pixels[i]))
                    }
                }
                XCTAssertGreaterThan(contrast, 0.01)
                XCTAssertLessThan(error, 0.002)
            }
        }
        let raster = SoftwareRenderer(), path = RayRenderer()
        try check { raster.render($0, settings: settings) }
        try check { try path.render($0, settings: settings, samples: 2, bounces: 1) }
        #if canImport(MetalKit)
        if let device = MTLCreateSystemDefaultDevice() {
            let metal = try MetalRenderer()
            try check { try metal.render($0, settings: settings) }
            #if compiler(>=6.4) && canImport(MetalFX)
            if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
                let direct = try DirectMetalRenderer()
                try check { try direct.render($0, settings: settings) }
            }
            #endif
            #if os(macOS)
            if device.supportsRaytracing {
                let rays = try MetalRayRenderer()
                try check { try rays.render($0, settings: settings, samples: 2, bounces: 1) }
            }
            #endif
        }
        #endif
    }

    func testMirroredRoomTransformsPreserveSkinOilAndExteriorWeather() throws {
        let game = Game(terrain: false)
        game.camera = Camera(position: eye, pitch: -0.3)
        game.environment.weather = Weather(wetness: 0.83)
        game.environment.skin = SkinSettings(initialOil: 0.62)
        game.environment.ocean = Ocean()
        var room = shelter("tilted", eye + D3(0, -1, -2), V3(5, 2, 1))
        room.yaw = .pi / 2
        room.roll = 0.1
        try game.upsert(room)
        let scene = game.scene()
        for view in [scene, try XCTUnwrap(scene.reflection())] {
            let lighting = SoftwareLighting(view, extent: V2(1, 1), shadows: nil, reflection: nil)
            let (x, y, z) = view.shelterRows(0)
            for offset in [D3(0, 0, 1.5), D3(0.9, 0, 0)] {
                let point = room.position + offset, p = V3(point - view.camera.position)
                let sheltered = game.isWeatherSheltered(at: point)
                XCTAssertEqual(sheltered, offset.x == 0)
                XCTAssertEqual([x, y, z].allSatisfy { abs(($0 * V4(p, 1)).sum()) <= 1 }, sheltered)
                let local = lighting.surfaceWeather(at: p)
                XCTAssertEqual(local.wetness, sheltered ? 0 : 0.83)
                XCTAssertEqual(local.skin.z, local.wetness)
                XCTAssertEqual(local.skin.x, 0.62, accuracy: 0.00001)
                XCTAssertEqual(local.skin.w, 1)
            }
        }
    }

    func testNearestFourUseDistanceToWallsAndIgnoreAcousticBlend() throws {
        let game = Game(terrain: false)
        game.camera.position = eye
        game.environment.weather = Weather(wetness: 1)
        for i in 1...5 {
            try game.upsert(shelter("booth-\(i)", eye + D3(0, 0, Double(-i * 2)), V3(repeating: 1)))
        }
        try game.upsert(shelter("hangar", eye + D3(100, 0, 0), V3(202, 2, 2)))
        let scene = game.scene()
        XCTAssertEqual(scene.shelters.map(\.center), [V3(100,0,0), V3(0,0,-2), V3(0,0,-4), V3(0,0,-6)])
        XCTAssertTrue(game.isWeatherSheltered(at: eye + D3(0, 0, -10)))
        XCTAssertFalse(scene.shelters.contains { $0.contains(V3(0, 0, -3)) })
        XCTAssertEqual(scene.shelterRows(4).0, .zero)
    }
}
