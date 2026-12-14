import XCTest
@testable import Meridian

/// A dark room where two lamps are seen only by two reflections: off a
/// polished far wall, then off a chrome wall behind the camera. The chrome
/// wall is the last vertex of a one-bounce path.
enum MirrorRoom {
    static let radiance: Float = 10
    /// Pixels of a 32 by 32 frame that see the middle of a lamp, on both sides.
    static let pixels = [6, 7, 8, 9, 22, 23, 24, 25].flatMap { x in (14...17).map { $0 * 32 + x } }

    static var scene: RenderScene {
        let quad = EmissionRoom.quad
        let dark = Material(color: .zero, roughness: 1)
        let lamp = Material(color: .zero, roughness: 1, emission: V3(repeating: radiance))
        var draws = [Draw(mesh: quad(V3(-2, -2, -2), V3(2, -2, -2), V3(2, 2, -2), V3(-2, 2, -2), V3(0, 0, 1)),
                          material: Material(metallic: 1, roughness: 0.02), offset: .zero),
                     Draw(mesh: quad(V3(-2, -2, 1), V3(2, -2, 1), V3(2, 2, 1), V3(-2, 2, 1), V3(0, 0, -1)),
                          material: Material(metallic: 1, roughness: 0.05), offset: .zero)]
        for side: Float in [-1, 1] {
            let x = side, wall = 2 * side
            draws.append(Draw(mesh: quad(V3(x - 0.3, -0.3, -1.9), V3(x + 0.3, -0.3, -1.9), V3(x + 0.3, 0.3, -1.9),
                                         V3(x - 0.3, 0.3, -1.9), V3(0, 0, 1)), material: lamp, offset: .zero))
            draws.append(Draw(mesh: quad(V3(wall, -2, -2), V3(wall, 2, -2), V3(wall, 2, 1), V3(wall, -2, 1), V3(-side, 0, 0)),
                              material: dark, offset: .zero))
            draws.append(Draw(mesh: quad(V3(-2, wall, -2), V3(2, wall, -2), V3(2, wall, 1), V3(-2, wall, 1), V3(0, -side, 0)),
                              material: dark, offset: .zero))
        }
        return RenderScene(camera: Camera(fovY: 0.5), draws: draws, sunColor: .zero, fogDensity: 0)
    }

    static func lamps(_ frame: HDRFrame) -> [Float] { pixels.map { frame.pixels[$0].y } }
}

final class RayGatherTests: XCTestCase {
    private let settings = try! RenderSettings(width: 32, height: 32)
    private func mean(_ values: [Float]) -> Float { values.reduce(0, +) / Float(values.count) }

    /// At the last vertex the lamp used to be found only by a direct sample
    /// standing alone. On chrome that sample is nothing, or hundreds of times
    /// the lamp. One scattered ray weighed against it settles every pixel.
    func testLampInChromeAtTheLastVertexIsSteadyAndMatchesScatteredRaysAlone() throws {
        let sampled = RayRenderer(), scattered = RayRenderer()
        scattered.samplesLights = false
        let a = MirrorRoom.lamps(try sampled.render(MirrorRoom.scene, settings: settings, samples: 8, bounces: 1))
        let b = MirrorRoom.lamps(try scattered.render(MirrorRoom.scene, settings: settings, samples: 8, bounces: 1))
        let lamp = MirrorRoom.radiance
        // The lamps' edges blur a little in the chrome, so their mean sits just under the lamp.
        XCTAssertEqual(mean(b), lamp, accuracy: lamp * 0.1)
        XCTAssertEqual(mean(a), mean(b), accuracy: lamp * 0.04)
        XCTAssertLessThan(a.max()!, lamp * 2)
        XCTAssertGreaterThan(a.min()!, lamp * 0.25)
    }

    func testClampLeavesSharpReflectionsAndDirectLightAndRemovesBouncedLight() throws {
        let limited = RayRenderer()
        limited.clamp = 0.001
        let lamps = MirrorRoom.lamps(try limited.render(MirrorRoom.scene, settings: settings, samples: 8, bounces: 1))
        let free = MirrorRoom.lamps(try RayRenderer().render(MirrorRoom.scene, settings: settings, samples: 8, bounces: 1))
        XCTAssertEqual(lamps, free)
        let small = try RenderSettings(width: 16, height: 16)
        let white = EmissionRoom.scene(walls: V3(repeating: 0.8), panel: EmissionRoom.plain)
        let direct = EmissionRoom.mean(try RayRenderer().render(EmissionRoom.scene(walls: .zero, panel: EmissionRoom.plain),
                                                                settings: small, samples: 64, bounces: 8))
        let clamped = EmissionRoom.mean(try limited.render(white, settings: small, samples: 64, bounces: 8))
        XCTAssertEqual(clamped, direct, accuracy: direct * 0.05)
    }

    func testClampAboveEverySampleChangesNothing() throws {
        let white = EmissionRoom.scene(walls: V3(repeating: 0.8), panel: EmissionRoom.plain)
        let small = try RenderSettings(width: 16, height: 16)
        let loose = RayRenderer()
        loose.clamp = 65504
        XCTAssertEqual(try loose.render(white, settings: small, samples: 4, bounces: 4).pixels,
                       try RayRenderer().render(white, settings: small, samples: 4, bounces: 4).pixels)
    }
}
