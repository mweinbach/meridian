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
}
