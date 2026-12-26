import Foundation
import XCTest
#if canImport(MetalKit)
import MetalKit
#endif
@testable import Meridian

final class OrthographicTests: XCTestCase {
    func testLegacyCameraAndWorldRoundTrip() throws {
        let old = Camera(position: D3(4, 10, -7), yaw: 0.7, pitch: -0.4)
        let data = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("orthographicHeight"))
        XCTAssertEqual(try JSONDecoder().decode(Camera.self, from: data), old)
        XCTAssertFalse(Camera(orthographicHeight: 0).isValid)
        XCTAssertFalse(Camera(orthographicHeight: .infinity).isValid)
        var camera = old
        camera.roll = 0.3
        for height: Float? in [nil, 6] {
            camera.orthographicHeight = height
            for aspect: Float in [0.65, 1.8] {
                for uv in [V2(0.05, 0.8), V2(0.8, 0.12), V2(0.5, 0.5)] {
                    let ray = camera.viewRay(through: uv, aspect: aspect)
                    if height != nil { XCTAssertEqual(ray.direction, camera.forward) }
                    else { XCTAssertEqual(ray.origin, .zero) }
                    for depth: Float in [0.25, 24] {
                        let d = depth / Meridian.dot(ray.direction, camera.forward)
                        let p = camera.position + D3(ray.origin + ray.direction * d)
                        let screen = try XCTUnwrap(camera.project(p, aspect: aspect))
                        XCTAssertEqual(screen.depth, depth, accuracy: 1e-5)
                        XCTAssertEqual(screen.uv.x, uv.x, accuracy: 1e-5)
                        XCTAssertEqual(screen.uv.y, uv.y, accuracy: 1e-5)
                    }
                }
            }
        }
    }

    func testRigAndSequenceRoundTripAndProjectionCut() throws {
        let source = CameraRig(near: 0.5, far: 30, orthographicHeight: 12)
        let data = try JSONEncoder().encode(source)
        XCTAssertEqual(try JSONDecoder().decode(CameraRig.self, from: data), source)
        let keys = [CameraKey(tick: 0, position: .zero, orthographicHeight: 8),
                    CameraKey(tick: 10, position: .zero, orthographicHeight: 4),
                    CameraKey(tick: 20, position: .zero)]
        let timeline = Cutscene(duration: 30, cameras: keys)
        let game = Game(seed: 3, terrain: false)
        try game.setCutscene(timeline, named: "Plan")
        XCTAssertEqual(try game.posed(sequence: "Plan", at: 5).viewCamera.orthographicHeight, 6)
        XCTAssertEqual(try game.posed(sequence: "Plan", at: 19).viewCamera.orthographicHeight, 4)
        XCTAssertFalse(try game.posed(sequence: "Plan", at: 20).viewCamera.isOrthographic)
    }

    func testSidePlanesAndPerspectiveFallback() {
        let camera = Camera(near: 0.1, far: 100, orthographicHeight: 4)
        let scene = RenderScene(camera: camera, draws: [V3(2, 0, -1), V3(8, 0, -90), V3(0, -4, -90)].map {
            Draw(mesh: .cube(), material: Material(color: .zero), offset: $0)
        })
        XCTAssertEqual(scene.visibleDraws(aspect: 2).count, 1)
        XCTAssertTrue(camera.isValid)
        XCTAssertNil(camera.project(D3(0, 0, -0.01), aspect: 1))
        XCTAssertNil(camera.project(D3(0, 0, -101), aspect: 1))
        var perspective = camera
        perspective.orthographicHeight = nil
        let span = perspective.frameHeight(at: 2)
        XCTAssertEqual(perspective.frameHeight(at: 12), 6 * span, accuracy: 1e-5)
        XCTAssertEqual(camera.frameHeight(at: 2), camera.frameHeight(at: 12))
    }

    func testWindowEdgesAndScaleAreIndependentOfDepthAndFOV() throws {
        var camera = Camera(near: 1, far: 500, orthographicHeight: 10)
        let near = try XCTUnwrap(camera.project(D3(4, 1, -1), aspect: 2))
        camera.fovY = 0.7
        let far = try XCTUnwrap(camera.project(D3(4, 1, -500), aspect: 2))
        XCTAssertEqual(near.uv, far.uv)
        let a = camera.viewRay(through: .zero, aspect: 2)
        let b = camera.viewRay(through: V2(1, 1), aspect: 2)
        XCTAssertEqual(a.origin, V3(-10, 5, 0))
        XCTAssertEqual(b.origin, V3(10, -5, 0))
        XCTAssertEqual(a.direction, b.direction)
        camera.orthographicHeight = nil
        XCTAssertNotEqual(camera.viewRay(through: .zero, aspect: 2).direction,
                          camera.viewRay(through: V2(1, 1), aspect: 2).direction)
    }

    func testOffAxisPickingClippingAndAuthoredCameras() throws {
        let game = Game(seed: 3, terrain: false)
        game.camera = Camera(near: 1, far: 10, orthographicHeight: 4)
        try game.upsert(Entity(id: "box", mesh: "cube", position: D3(2, 0, -6)))
        let uv = V2(0.75, 0.5)
        let hit = try XCTUnwrap(game.surfaceHit(uv: uv, aspect: 2))
        XCTAssertEqual(hit.id, "box")
        XCTAssertEqual(hit.point.x, 2, accuracy: 1e-5)
        XCTAssertEqual(game.pick(uv: uv, aspect: 2, where: { _ in true }), "box")
        XCTAssertNil(game.pick(uv: V2(0.5, 0.5), aspect: 2))
        game.camera.far = 4
        XCTAssertNil(game.pick(uv: uv, aspect: 2))
        game.camera.far = 10
        game.camera.near = 8
        XCTAssertNil(game.pick(uv: uv, aspect: 2))
        let rig = CameraRig(near: 0.1, far: 100, orthographicHeight: 8)
        XCTAssertNil(rig.problem)
        XCTAssertNotNil(CameraRig(focalLength: 25, orthographicHeight: 4).problem)
        var item = Entity(id: "plan", position: .zero)
        item.camera = rig
        try game.upsert(item)
        let view = try XCTUnwrap(game.cameraView("plan"))
        XCTAssertEqual(view.orthographicHeight, 8)
        let framed = try game.framing(["box"], fill: 0.8, from: view, aspect: 1)
        XCTAssertTrue(framed.isOrthographic)
        XCTAssertLessThan(try XCTUnwrap(framed.orthographicHeight), 8)
        XCTAssertEqual(try XCTUnwrap(framed.project(D3(2, 0, -6), aspect: 1)).uv.x, 0.5, accuracy: 1e-5)
    }

    func testEqualFootprintsAndClippedDepthAcrossRenderers() throws {
        let scene = Self.testScene()
        let settings = try RenderSettings(width: 64, height: 32)
        let raster = SoftwareRenderer().render(scene, settings: settings)
        let renderer = RayRenderer()
        let beauty = try renderer.render(scene, settings: settings, samples: 1, bounces: 1)
        let trace = try renderer.renderWithPasses(scene, settings: settings, samples: 1, bounces: 1, passes: [.position])
        for image in [raster, beauty, trace.frame] {
            for y in 0..<32 {
                let row = image.pixels[(y * 64)..<(y * 64 + 64)]
                XCTAssertEqual(row.filter { $0.x > 3 }.count, (12..<20).contains(y) ? 16 : 0)
            }
        }
        XCTAssertEqual(trace.passes.position[16 * 64 + 48].x, 2.0625, accuracy: 1e-4)
        let passes = PassTracer().render(scene, previous: scene, width: 64, height: 32, passes: [.depth, .motion, .position])
        XCTAssertEqual(passes.depth[16 * 64 + 16], 2, accuracy: 1e-5)
        XCTAssertEqual(passes.depth[16 * 64 + 48], 12, accuracy: 1e-5)
        XCTAssertEqual(passes.depth[16 * 64 + 32], PassFrame.background)
        XCTAssertEqual(passes.motion[16 * 64 + 48].x, 0, accuracy: 1e-4)
        XCTAssertEqual(passes.position[16 * 64 + 16].x, -1.9375, accuracy: 1e-4)
    }

    #if canImport(MetalKit)
    @MainActor func testOffscreenMetalProjection() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let settings = try RenderSettings(width: 64, height: 32)
        let frame = try MetalRenderer().render(Self.testScene(), settings: settings)
        let row = frame.pixels[(16 * 64)..<(17 * 64)]
        XCTAssertEqual(row.filter { $0.x > 3 }.count, 16)
        XCTAssertLessThan(frame.pixels[16 * 64 + 32].x, 3)
    }

    #if os(macOS)
    func testOffscreenMetalPathOrigins() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsRaytracing,
              device.argumentBuffersSupport == .tier2, device.readWriteTextureSupport == .tier2 else {
            throw XCTSkip("No Metal ray-tracing device")
        }
        let frame = try MetalRayRenderer().render(Self.testScene(), settings: RenderSettings(width: 64, height: 32),
                                                  samples: 1, bounces: 1)
        let row = frame.pixels[(16 * 64)..<(17 * 64)]
        XCTAssertEqual(row.filter { $0.x > 3 }.count, 16)
        XCTAssertLessThan(frame.pixels[16 * 64 + 32].x, 3)
    }
    #endif
    #endif

    private static func testScene() -> RenderScene {
        let points = [V3(-0.5, -0.5, 0), V3(0.5, -0.5, 0), V3(0.5, 0.5, 0), V3(-0.5, 0.5, 0)]
        let mesh = Mesh(vertices: points.map { Vertex(position: $0, normal: V3(0, 0, 1), uv: .zero) },
                        indices: [0, 1, 2, 0, 2, 3])
        let offsets = [V3(-2, 0, -2), V3(2, 0, -12), V3(0, 0, -0.75), V3(0, 0, -14)]
        let material = Material(color: .zero, emission: V3(6, 0, 0))
        return RenderScene(camera: Camera(near: 1, far: 13, orthographicHeight: 4),
                           draws: offsets.map { Draw(mesh: mesh, material: material, offset: $0) }, fogDensity: 0)
    }
}
