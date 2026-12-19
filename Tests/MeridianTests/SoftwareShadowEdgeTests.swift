import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
import XCTest
@testable import Meridian

final class SoftwareShadowEdgeTests: XCTestCase {
    /// A lookup moves off the surface before it is projected, so a point just
    /// inside a cascade can land on its last row or past it. Reading the four
    /// texels around it then ran off the end of the map.
    func testLookupsAtTheEdgeOfACascadeStayInsideTheMap() throws {
        let ground = Draw(mesh: .cube(), material: Material(), offset: V3(0, -0.5, 0), scale: V3(400, 0.5, 400))
        for angle: Float in [0, 0.02] {
            var scene = RenderScene(camera: Camera(position: D3(0, 0.2, -0.75), fovY: 0.6, far: 90), draws: [ground])
            scene.shadowRadius = 2
            scene.effects = SceneEffects(sunAngle: angle, farShadowRadius: 6)
            let shadows = try XCTUnwrap(SoftwareShadows(scene, resolution: 256))
            let sun = normalized(scene.sunDirection)
            let right = normalized(cross(V3(0, 1, 0), sun)), up = cross(sun, right)
            let normals = [right, -right, up, -up, normalized(right + up), normalized(right - up),
                           normalized(up - right), -normalized(right + up), sun, normalized(sun + up)]
            // Finer than a texel of the close cascade, across both cascades and beyond.
            let step: Float = 0.004
            var lookups = 0
            for along in stride(from: Float(-7), through: 7, by: step) {
                for across: Float in [-6.5, -5.99, -2.01, -1.99, -0.3, 0, 0.7, 1.985, 2.01, 5.98, 6.4] {
                    for (a, b) in [(along, across), (across, along), (along, along)] {
                        let p = right * a + up * b
                        for normal in normals {
                            let lit = shadows.visibility(p, normal: normal)
                            XCTAssertTrue(lit >= 0 && lit <= 1, "visibility \(lit) at \(a), \(b)")
                            lookups += 1
                        }
                    }
                }
            }
            XCTAssertGreaterThan(lookups, 100_000)
        }
    }

    /// The camera positions where a render of the default ground crashed.
    func testRendersThatLookTowardTheSunSideOfTheMap() throws {
        let ground = Draw(mesh: .cube(), material: Material(), offset: V3(0, -0.5, 0), scale: V3(400, 0.5, 400))
        for position in [V3(-1.9, 0.75, -1.4), V3(0, 0.2, -0.75)] {
            let forward = normalized(-position)
            let camera = Camera(position: D3(position), yaw: atan2f(forward.x, -forward.z), pitch: asinf(forward.y), fovY: 0.6, far: 90)
            let scene = RenderScene(camera: camera, draws: [ground])
            let frame = SoftwareRenderer().render(scene, settings: try RenderSettings(width: 160, height: 120))
            XCTAssertEqual(frame.width, 160)
        }
    }

    func testShadowScratchPoolReusesBuffersAndIsDeterministicConcurrently() throws {
        let ground = Draw(mesh: .cube(), material: Material(), offset: V3(0, -0.5, 0), scale: V3(6, 0.2, 6))
        let box = Draw(mesh: .cube(), material: Material(), offset: V3(0, 0.5, 0), scale: V3(repeating: 1))
        let camera = Camera(position: D3(2.2, 1.6, 2.6), yaw: -0.7, pitch: -0.35, fovY: 0.8, near: 0.01, far: 50)
        let settings = try RenderSettings(width: 120, height: 90)
        let renderer = SoftwareRenderer()

        // Scene with no shadow casters must not borrow or allocate a shadow depth buffer.
        let unlit = RenderScene(camera: camera, draws: [Draw(mesh: .cube(), material: Material(kind: .glass), offset: V3(0, 0.5, 0))])
        _ = renderer.render(unlit, settings: settings)
        XCTAssertEqual(renderer.shadowPool.allocationCount, 0)

        // Explicit shadowRadius selects a single near cascade (1 buffer); default deep
        // near=0.01 view activates near + automatic far cascades (2 buffers total).
        var singleScene = RenderScene(camera: camera, draws: [ground, box],
                                      sunDirection: normalized(V3(-0.5, 0.72, 0.87)),
                                      sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0)
        singleScene.shadowRadius = 4
        _ = renderer.render(singleScene, settings: settings)
        XCTAssertEqual(renderer.shadowPool.allocationCount, 1, "Single-cascade scene should allocate exactly one near buffer")

        // Repeated sequential renders reuse the exact same shadow buffers after frame 1.
        let scene = RenderScene(camera: camera, draws: [ground, box],
                                sunDirection: normalized(V3(-0.5, 0.72, 0.87)),
                                sunColor: V3(4.2, 3.74, 3.28), fogDensity: 0)
        let first = renderer.render(scene, settings: settings)
        let afterFirst = renderer.shadowPool.allocationCount
        XCTAssertEqual(afterFirst, 2, "Dual-cascade scene reuses the near buffer and allocates one automatic far buffer")
        for _ in 0..<15 {
            let next = renderer.render(scene, settings: settings)
            XCTAssertEqual(next.pixels, first.pixels, "Reused scratch buffer must yield bit-identical pixels")
        }
        XCTAssertEqual(renderer.shadowPool.allocationCount, afterFirst, "Zero shadow-buffer reallocation after frame 1")

        // Concurrent renders sharing one SoftwareRenderer stay race-free and bit-identical.
        #if canImport(Dispatch)
        final class Results: @unchecked Sendable {
            let lock = NSLock()
            var frames: [HDRFrame?]
            init(count: Int) { frames = [HDRFrame?](repeating: nil, count: count) }
        }
        let workers = 4
        let group = DispatchGroup()
        let results = Results(count: workers)
        for i in 0..<workers {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                let rendered = renderer.render(scene, settings: settings)
                results.lock.lock()
                results.frames[i] = rendered
                results.lock.unlock()
            }
        }
        group.wait()
        for i in 0..<workers {
            XCTAssertEqual(results.frames[i]?.pixels, first.pixels, "Concurrent worker \(i) differed from sequential reference")
        }
        #endif
    }
}
