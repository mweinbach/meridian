import XCTest
@_spi(MeridianShaders) @testable import Meridian
#if canImport(MetalKit)
import func Metal.MTLCreateSystemDefaultDevice
#endif

final class LightGridTests: XCTestCase {
    private let eye = D3(1e12, 7, -1e12)

    func testTileCoverageIncludesFrustumEdgesAndEyeCrossings() {
        let camera = Camera(position: eye, fovY: .pi / 2, near: 0.1, far: 40)
        let offsets = [D3(0, 0, -10), D3(10.3, 0, -10), D3(-2, 3, -3), D3(0, 0, 0.4), D3(0, 0, 2), D3(0, 0, -48)]
        let lights = offsets.map { PointLight(position: eye + $0, radius: 1) }
        let grid = LightGrid(RenderScene(camera: camera, draws: [], lights: lights), aspect: 1)
        XCTAssertNotEqual(grid.mask(at: V2(0.5, 0.5)) & 1, 0)
        XCTAssertEqual(grid.mask(at: V2(0.05, 0.05)) & 1, 0)
        XCTAssertNotEqual(grid.mask(at: V2(0.999, 0.5)) & 2, 0)
        XCTAssertNotEqual(grid.mask(at: V2(0.16, 0.01)) & 4, 0)
        XCTAssertTrue(grid.masks.allSatisfy { $0 & 8 != 0 && $0 & 48 == 0 })
        // Check ray-sphere coverage over a non-square view, including corners.
        for aspect: Float in [0.56, 1, 2.3] {
            let test = LightGrid(RenderScene(camera: camera, draws: [], lights: lights), aspect: aspect)
            var missed = 0
            for y in 0...36 {
                for x in 0...64 {
                    let uv = V2(Float(x) / 64, Float(y) / 36)
                    let ray = D3(camera.ray(through: uv, aspect: aspect))
                    let mask = test.mask(at: uv)
                    for (i, offset) in offsets.enumerated() {
                        let closest = min(40 / -ray.z, max(0.1 / -ray.z, ray.projected(on: offset)))
                        if (ray * closest - offset).norm < 1, mask & (1 << i) == 0 { missed += 1 }
                    }
                }
            }
            XCTAssertEqual(missed, 0)
        }
    }

    func testFixtureTracksMovingAndStagedParentsAndInheritedVisibility() throws {
        let game = Game(terrain: false)
        game.camera.position = eye
        var rig = Entity(id: "rig", position: eye, yaw: .pi / 2, velocity: D3(0, 0, -2))
        try game.upsert(rig)
        var lamp = Entity(id: "lamp", position: .zero, scale: V3(2, 2, 2), parent: "rig")
        lamp.light = PointLight(position: D3(0, 0, -0.5), cone: SpotCone(direction: V3(0, 0, -1)))
        try game.upsert(lamp)
        game.step(ticks: 30)
        let light = try XCTUnwrap(game.scene().lights.first)
        XCTAssertEqual(light.position.x - eye.x, 1, accuracy: 0.0001)
        XCTAssertEqual(light.position.z - eye.z, -1, accuracy: 0.004)
        XCTAssertEqual(try XCTUnwrap(light.cone?.direction.x), 1, accuracy: 0.00001)
        let shot = Cutscene(duration: 20, cameras: [.init(tick: 0, position: eye)],
                            actors: ["rig": [.init(tick: 0, position: eye + D3(0, 1, 0), yaw: 0)]])
        try game.setCutscene(shot, named: "Aim")
        try game.playCutscene("Aim")
        let copy = Game()
        try copy.load(game.save())
        XCTAssertEqual(copy.scene().lights.first?.position, eye + D3(0, 1, -1))
        XCTAssertEqual(copy.scene().lights.first?.cone?.direction, V3(0, 0, -1))
        rig.hidden = true
        try copy.upsert(rig)
        XCTAssertTrue(copy.scene().lights.isEmpty)
        lamp.light?.cone?.outer = 0.04
        XCTAssertThrowsError(try copy.upsert(lamp))
    }

    func testBoundedSelectionRetainsLargeInfluentialLights() {
        var lights = (0..<48).map { i in
            PointLight(position: eye + D3(0, 0, -Double(i + 1)), intensity: 0.1, radius: 0.08)
        }
        let main = PointLight(position: eye + D3(0, 0, -60), intensity: 200, radius: 75)
        lights.append(main)
        let selected = PointLight.active(lights, to: eye)
        XCTAssertEqual(selected.count, 32)
        XCTAssertEqual(selected.last, main)
        XCTAssertEqual(selected.first, lights.first)
        XCTAssertFalse(selected.contains(lights[47]))
    }

    @MainActor func testThirtySecondSpotlightMatchesAStandaloneLightAcrossRenderers() async throws {
        let camera = Camera(position: eye)
        let wall = Draw(mesh: .cube(), material: Material(), offset: V3(0, 0, -4.5), scale: V3(14, 12, 1))
        let dead = PointLight(position: eye + D3(0, 0, 2), radius: 0.01)
        let key = PointLight(position: eye, color: V3(0.2, 1, 0.4), intensity: 90, radius: 9,
                             cone: SpotCone(direction: V3(0, 0, -1), inner: 0.12, outer: 0.28))
        func scene(_ lamps: [PointLight]) -> RenderScene {
            RenderScene(camera: camera, draws: [wall], sunColor: .zero, fogDensity: 0, lights: lamps)
        }
        let crowded = scene(Array(repeating: dead, count: 31) + [key])
        XCTAssertTrue(LightGrid(crowded, aspect: 1).masks.allSatisfy { $0 == 0x80000000 })
        let settings = try RenderSettings(width: 33, height: 33)
        func check(_ draw: (RenderScene) throws -> HDRFrame) throws {
            let dark = try draw(scene([])), single = try draw(scene([key])), many = try draw(crowded)
            let center = 16 * 33 + 16, edge = 16 * 33 + 1
            XCTAssertGreaterThan(many.pixels[center].y, dark.pixels[center].y + 0.4)
            XCTAssertEqual(single.pixels[center].y, many.pixels[center].y, accuracy: 0.002)
            XCTAssertEqual(many.pixels[edge].y, dark.pixels[edge].y, accuracy: 0.002)
        }
        let cpu = SoftwareRenderer()
        try check { cpu.render($0, settings: settings) }
        let tracer = RayRenderer()
        try check { try tracer.render($0, settings: settings, samples: 2, bounces: 1) }
        #if canImport(MetalKit)
        let frameBytes = (31 + 12) * 16
        let lightingBytes = 32 * 48 + 144 * 4
        XCTAssertEqual(MemoryLayout<FrameUniforms>.stride, frameBytes + lightingBytes)
        if let device = MTLCreateSystemDefaultDevice() {
            let metal = try AppleRenderer()
            try check { try metal.render($0, settings: settings) }
            if device.supportsRaytracing {
                let path = try MetalRayRenderer()
                try check { try path.render($0, settings: settings, samples: 2, bounces: 1) }
            }
        }
        #endif
    }
}
