import XCTest
@testable import Meridian

final class RayTests: XCTestCase {
    private let forward = V3(0, 0, -1)

    private func plane(cells: Int = 1) -> Mesh {
        var vertices = [Vertex](), indices = [UInt32]()
        for y in 0...cells {
            for x in 0...cells {
                let uv = V2(Float(x), Float(y)) / Float(cells)
                let p = uv * 2 - V2(repeating: 1)
                vertices.append(Vertex(position: V3(p.x, p.y, 0), normal: -forward, uv: uv))
                if x > 0 && y > 0 {
                    let a = UInt32((y - 1) * (cells + 1) + x - 1)
                    let b = a + 1, d = a + UInt32(cells + 1), c = d + 1
                    // Deliberately mixed winding, sharing the diagonal a-c.
                    indices += [a, b, c, a, d, c]
                }
            }
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    private func texel(_ value: V4) throws -> Texture2D {
        try Texture2D(width: 1, height: 1, pixels: [value])
    }

    func testParallelSlabsAndWatertightSharedEdgesThroughBothHierarchies() throws {
        let mesh = plane(cells: 8)
        let draws = (0..<20).map { i in
            Draw(mesh: mesh, material: Material(), offset: V3(0, 0, -Float(20 - i)))
        }
        let world = RayCache().world(draws)
        let ray = V3(-0.0, 0, -1)
        for step in -16...16 {
            let x = Float(step) / 16
            let origin = V3(x, x, 0)
            let hit = try XCTUnwrap(world.hit(origin: origin, direction: ray, minimum: 5.5, maximum: 6))
            XCTAssertEqual(hit.draw, 14)
            XCTAssertEqual(hit.distance, 6, accuracy: 1e-5)
            XCTAssertEqual(hit.uv.x, (x + 1) / 2, accuracy: 1e-5)
            XCTAssertEqual(hit.normal, -forward)
            XCTAssertFalse(world.occluded(origin: origin, direction: ray, minimum: 5.5, maximum: 5.99))
            XCTAssertTrue(world.occluded(origin: origin, direction: ray, minimum: 5.5, maximum: 6.01))
        }
        XCTAssertFalse(world.occluded(origin: V3(1.1, 0, 0), direction: ray, minimum: 0, maximum: .infinity))
    }

    func testScaledRotatedInstanceRetainsWorldDistanceAndBackFaceOrientation() throws {
        let draw = Draw(mesh: plane(), material: Material(), offset: V3(-12, 6, 3),
                        scale: V3(-2, 0.6, 5), yaw: 0.83)
        let target = draw.transform(V3(0.25, -0.75, 0))
        let axis = draw.transformNormal(V3(0, 0, 1))
        let world = RayCache().world([draw])
        for ray in [axis, -axis] {
            let origin = target - ray * 7
            let hit = try XCTUnwrap(world.hit(origin: origin, direction: ray, minimum: 6.99, maximum: 7.01))
            XCTAssertEqual(hit.distance, 7, accuracy: 1e-5)
            XCTAssertEqual(hit.uv.x, 0.625, accuracy: 1e-5)
            XCTAssertEqual(hit.uv.y, 0.125, accuracy: 1e-5)
            XCTAssertEqual(dot(hit.normal, ray), -1, accuracy: 1e-5)
            XCTAssertFalse(world.occluded(origin: origin, direction: ray, minimum: 0, maximum: 6.99))
        }
    }

    func testCutoutsContinueToNextSurfaceAndReuseDoesNotStaleInstances() throws {
        let mask = try Texture2D(width: 2, height: 1, pixels: [V4(1, 1, 1, 0), V4(1, 1, 1, 1)])
        let mesh = plane()
        let cache = RayCache()
        let front = Draw(mesh: mesh, material: Material(albedo: mask, alphaCutoff: 0.5), offset: forward)
        let behind = Draw(mesh: mesh, material: Material(), offset: forward * 2)
        let world = cache.world([front, behind])
        let changed = cache.world([Draw(mesh: mesh, material: Material(), offset: forward * 3)])
        let hole = V3(-0.5, 0, 0), solid = V3(0.5, 0, 0)
        XCTAssertEqual(world.hit(origin: hole, direction: forward, minimum: 0, maximum: 4)?.draw, 1)
        XCTAssertFalse(world.occluded(origin: hole, direction: forward, minimum: 0, maximum: 1.5))
        XCTAssertTrue(world.occluded(origin: solid, direction: forward, minimum: 0, maximum: 1.5))
        XCTAssertEqual(changed.hit(origin: hole, direction: forward, minimum: 0, maximum: 4)?.distance, 3)
        XCTAssertNil(cache.world([]).hit(origin: hole, direction: forward, minimum: 0, maximum: 4))
    }

    func testMappedSurfaceAndPointShadowFromOutsideFrustumAtLargeOrigin() throws {
        let renderer = RayRenderer(), settings = try RenderSettings(width: 1, height: 1)
        let camera = Camera(position: D3(1e12, -1e12, 1e12))
        let light = PointLight(position: camera.position + D3(4, 0, 2), intensity: 200, radius: 20)
        let mesh = plane()
        let receiver = Material(albedo: try texel(V4(1, 0, 0, 1)), orm: try texel(V4(0, 1, 1, 1)))
        let blocker = Draw(mesh: mesh, material: Material(), offset: V3(3, 0, 1), scale: V3(repeating: 0.4))
        func sample(_ material: Material, extra: [Draw]) throws -> V3 {
            let target = Draw(mesh: mesh, material: material, offset: forward * 2)
            let scene = RenderScene(camera: camera, draws: [target] + extra, sunColor: .zero,
                                    fogDensity: 0, lights: [light])
            return try renderer.render(scene, settings: settings, samples: 1, bounces: 1).pixels[0]
        }
        let lit = try sample(receiver, extra: [])
        XCTAssertGreaterThan(lit.x, 1)
        XCTAssertLessThan(lit.y, 0.1 * lit.x)
        XCTAssertEqual(try sample(receiver, extra: [blocker]), .zero)
        var tilted = receiver
        tilted.normalMap = try texel(V4(0.1, 0.5, 0.8, 1))
        XCTAssertEqual(try sample(tilted, extra: []), .zero)
    }

    func testTiledHDRReflectionSeesEmissiveObjectBehindCameraAndRepeatsExactly() throws {
        let mesh = plane(), scale = V3(repeating: 30)
        let mirror = Draw(mesh: mesh, material: Material(metallic: 1, roughness: 0.05),
                          offset: forward * 2, scale: scale)
        let red = Draw(mesh: mesh, material: Material(color: .zero, metallic: 1, emission: V3(9, 0, 0)),
                       offset: -forward * 2, scale: scale)
        let scene = RenderScene(camera: Camera(fovY: 0.35), draws: [mirror, red], sunColor: .zero, fogDensity: 0)
        let settings = try RenderSettings(width: 17, height: 9, scale: 2)
        let renderer = RayRenderer()
        let frame = try renderer.render(scene, settings: settings, samples: 3, bounces: 1)
        let again = try renderer.render(scene, settings: settings, samples: 3, bounces: 1)
        XCTAssertEqual(frame.width, 34)
        XCTAssertEqual(frame.height, 18)
        XCTAssertEqual(frame.pixels, again.pixels)
        let mean = frame.pixels.reduce(V3.zero, +) / Float(frame.pixels.count)
        XCTAssertGreaterThan(mean.x, 8)
        XCTAssertLessThan(mean.y + mean.z, 0.02)
    }

    func testAdditionalDiffuseBounceReturnsLightAcrossParallelPanels() throws {
        let mesh = plane(), scale = V3(repeating: 100)
        let panels = [forward, -forward].map {
            Draw(mesh: mesh, material: Material(color: V3(repeating: 0.8)), offset: $0 * 2, scale: scale)
        }
        let scene = RenderScene(camera: Camera(fovY: 0.1), draws: panels, sunColor: .zero, fogDensity: 0,
                                lights: [PointLight(position: .zero)])
        let settings = try RenderSettings(width: 1, height: 1)
        let renderer = RayRenderer()
        let one = try renderer.render(scene, settings: settings, samples: 64, bounces: 1).pixels[0]
        let two = try renderer.render(scene, settings: settings, samples: 64, bounces: 2).pixels[0]
        XCTAssertGreaterThan(two.x, one.x + 0.01)
    }

    func testInvalidRayBudgetsAndCameraThrowBeforeRendering() throws {
        let settings = try RenderSettings(width: 1, height: 1)
        let renderer = RayRenderer()
        let scene = RenderScene(camera: Camera(), draws: [])
        for samples in [0, Int.max] {
            XCTAssertThrowsError(try renderer.render(scene, settings: settings, samples: samples, bounces: 1)) {
                XCTAssertEqual($0 as? RayRenderError, .invalidSamples)
            }
        }
        for bounces in [-1, 17] {
            XCTAssertThrowsError(try renderer.render(scene, settings: settings, samples: 1, bounces: bounces)) {
                XCTAssertEqual($0 as? RayRenderError, .invalidBounces)
            }
        }
        let invalid = RenderScene(camera: Camera(near: 0), draws: [])
        XCTAssertThrowsError(try renderer.render(invalid, settings: settings, samples: 1, bounces: 1)) {
            XCTAssertEqual($0 as? RayRenderError, .invalidCamera)
        }
    }
}
