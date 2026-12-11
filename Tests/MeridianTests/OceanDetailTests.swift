import XCTest
@_spi(MeridianShaders) @testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class OceanDetailTests: XCTestCase {
    func testWrappedDetailAxesAndSplashZoneRespectAuthoredScale() {
        for heading in [V2(-0.8, 0.61), V2(0.01, 0.0003), V2(0.5, -3)] {
            let ocean = Ocean(height: 0.75, direction: heading)
            let axis = ocean.detailAxis
            XCTAssertEqual(axis.x * 256, (axis.x * 256).rounded())
            XCTAssertEqual(axis.y * 256, (axis.y * 256).rounded())
            XCTAssertEqual((axis * axis).sum(), 1, accuracy: 0.006)
            let point = V2(12.75, -9.875)
            let wet = ocean.splashWetness(at: point, elevation: 0.31)
            XCTAssertEqual(wet, ocean.splashWetness(at: point + V2(-4096,4096), elevation: 0.31))
            XCTAssertGreaterThan(wet, 0.2)
            XCTAssertEqual(ocean.splashWetness(at: point, elevation: 1.2), 0)
            XCTAssertEqual(Ocean(height: 0.05).splashWetness(at: point, elevation: 0.31), 0)
        }
    }

    func testSaltSprayStaysOutsideSheltersAndOffActorsInDryWeather() throws {
        let game = Game(terrain: false)
        let anchor = D3(1e12, 3, -1e12)
        game.camera.position = anchor
        game.environment.ocean = Ocean(level: 2)
        var room = Entity(id: "dry", position: anchor + D3(0, -1, 0), scale: V3(repeating: 2), hidden: true)
        room.reverb = ReverbZone(shelter: true)
        try game.upsert(room)
        let scene = game.scene()
        let lighting = SoftwareLighting(scene, extent: V2(repeating: 1), shadows: nil, reflection: nil)
        XCTAssertEqual(lighting.surfaceWeather(at: V3(0,-1,0)).wetness, 0)
        let outside = V3(2,-1,0)
        XCTAssertEqual(lighting.surfaceWeather(at: outside).wetness, 0.96, accuracy: 0.0001)
        for kind in [SurfaceKind.skin, .fabric, .liquid, .hair, .eye] {
            XCTAssertEqual(lighting.surfaceWeather(at: outside, kind: kind).wetness, 0)
        }
        XCTAssertEqual(lighting.surfaceWeather(at: V3(2,1,0)).wetness, 0)
    }

    func testContactFoamFollowsAPostAndLeavesOpenFlatWaterUnchanged() throws {
        let game = Game(terrain: false)
        game.camera = Camera(position: D3(0,1.5,3), pitch: -0.4, fovY: 0.85)
        game.environment.ocean = Ocean(height: 0, foam: 0)
        game.environment.sunColor = V3(repeating: 1.5)
        game.environment.fogDensity = 0
        let settings = try RenderSettings(width: 161, height: 91)
        let open = game.scene()
        game.environment.ocean?.foam = 1
        let still = game.scene()
        try game.upsert(Entity(id: "post", position: .zero, scale: V3(0.6, 2.2, 0.6)))
        let foamy = game.scene()
        game.environment.ocean?.foam = 0
        let clear = game.scene()
        func verify(_ render: (RenderScene) throws -> HDRFrame) throws {
            let a = try render(open), b = try render(still)
            XCTAssertTrue(a.pixels == b.pixels, "Flat, obstacle-free water generated foam")
            let c = try render(clear), d = try render(foamy)
            let repeatFrame = try render(foamy)
            XCTAssertTrue(d.pixels == repeatFrame.pixels, "Contact foam changed on a repeated frame")
            let changed = c.pixels.indices.filter { length(c.pixels[$0] - d.pixels[$0]) > 0.01 }
            XCTAssertGreaterThan(changed.count, 10)
            XCTAssertTrue(changed.allSatisfy { abs($0 % settings.width - 80) < 40 })
        }
        let cpu = SoftwareRenderer()
        try verify { cpu.render($0, settings: settings) }
        #if canImport(MetalKit)
        if MTLCreateSystemDefaultDevice() != nil {
            let metal = try MetalRenderer()
            try verify { try metal.render($0, settings: settings) }
        }
        #endif
    }
}
