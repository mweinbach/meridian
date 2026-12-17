import Dispatch
import XCTest
@testable import Meridian

/// A closed room lit only by a one-metre panel of known radiance. The camera
/// is inside, looking square at the far wall, the "floor", three metres under
/// the panel.
enum EmissionRoom {
    static let radiance: Float = 20, reflectance: Float = 0.8, height: Float = 2.99

    static func quad(_ a: V3, _ b: V3, _ c: V3, _ d: V3, normal: V3) -> Mesh {
        let uvs = [V2(0, 0), V2(1, 0), V2(1, 1), V2(0, 1)]
        let vertices = zip([a, b, c, d], uvs).map { Vertex(position: $0, normal: normal, uv: $1) }
        return Mesh(vertices: vertices, indices: [0, 1, 2, 0, 2, 3])
    }

    static func scene(walls: V3, panel: Material, fovY: Float = 0.1) -> RenderScene {
        let wall = Material(color: walls, roughness: 1)
        let floor = Material(color: V3(repeating: reflectance), roughness: 1)
        var draws = [Draw(mesh: quad(V3(-2, -2, -2), V3(2, -2, -2), V3(2, 2, -2), V3(-2, 2, -2), normal: V3(0, 0, 1)),
                          material: floor, offset: .zero),
                     Draw(mesh: quad(V3(-2, -2, 1), V3(2, -2, 1), V3(2, 2, 1), V3(-2, 2, 1), normal: V3(0, 0, -1)),
                          material: wall, offset: .zero),
                     Draw(mesh: quad(V3(-0.5, -0.5, 0.99), V3(0.5, -0.5, 0.99), V3(0.5, 0.5, 0.99), V3(-0.5, 0.5, 0.99),
                                     normal: V3(0, 0, -1)), material: panel, offset: .zero)]
        for side: Float in [-2, 2] {
            draws.append(Draw(mesh: quad(V3(side, -2, -2), V3(side, 2, -2), V3(side, 2, 1), V3(side, -2, 1),
                                         normal: V3(side < 0 ? 1 : -1, 0, 0)), material: wall, offset: .zero))
            draws.append(Draw(mesh: quad(V3(-2, side, -2), V3(2, side, -2), V3(2, side, 1), V3(-2, side, 1),
                                         normal: V3(0, side < 0 ? 1 : -1, 0)), material: wall, offset: .zero))
        }
        return RenderScene(camera: Camera(fovY: fovY), draws: draws, sunColor: .zero, fogDensity: 0)
    }

    static var plain: Material { Material(color: .zero, roughness: 1, emission: V3(repeating: radiance)) }

    /// Half the panel at twice the radiance and half dark: the same light at
    /// the point under its centre, carried by a map with values above one.
    static func mapped() throws -> Material {
        let pixels = (0..<1024).map { i in i % 32 < 16 ? V4(2 * radiance, 2 * radiance, 2 * radiance, 1) : V4(0, 0, 0, 1) }
        var material = Material(color: .zero, roughness: 1, emission: V3(repeating: 1))
        material.emissionMap = try Texture2D(width: 32, height: 32, pixels: pixels)
        return material
    }

    /// Radiance a perfectly diffuse floor returns from the point under the
    /// centre of a square emitter: reflectance × irradiance / π.
    static var lambert: Float {
        let a: Float = 0.5, h = height, r = (a * a + h * h).squareRoot()
        let irradiance = 4 * radiance / 2 * (2 * a / r * atanf(a / r))
        return reflectance * irradiance / .pi
    }

    static func mean(_ frame: HDRFrame) -> Float {
        frame.pixels.reduce(Float(0)) { $0 + $1.y } / Float(frame.pixels.count)
    }
}

final class EmissionLightTests: XCTestCase {
    private func floor(_ scene: RenderScene, sampling: Bool, samples: Int, bounces: Int) throws -> Float {
        let renderer = RayRenderer()
        renderer.samplesLights = sampling
        return EmissionRoom.mean(try renderer.render(scene, settings: RenderSettings(width: 16, height: 16),
                                                     samples: samples, bounces: bounces))
    }

    /// Absorbing walls leave only the panel's direct light, which has a closed
    /// form. The floor's thin dielectric coat keeps it a few percent under a
    /// perfect diffuser, which the tolerance allows for.
    func testFloorUnderPanelMatchesTheAnalyticIrradianceWithAndWithoutLightSampling() throws {
        let scene = EmissionRoom.scene(walls: .zero, panel: EmissionRoom.plain)
        let sampled = try floor(scene, sampling: true, samples: 64, bounces: 2)
        let found = try floor(scene, sampling: false, samples: 1024, bounces: 2)
        let expected = EmissionRoom.lambert
        XCTAssertEqual(sampled, expected, accuracy: expected * 0.05)
        XCTAssertEqual(found, expected, accuracy: expected * 0.05)
        XCTAssertEqual(sampled, found, accuracy: expected * 0.03)
    }

    func testWhiteRoomAgreesWithAndWithoutLightSamplingAndGathersBouncedLight() throws {
        let scene = EmissionRoom.scene(walls: V3(repeating: 0.8), panel: EmissionRoom.plain)
        let sampled = try floor(scene, sampling: true, samples: 64, bounces: 8)
        let found = try floor(scene, sampling: false, samples: 1024, bounces: 8)
        XCTAssertEqual(sampled, found, accuracy: sampled * 0.04)
        XCTAssertGreaterThan(sampled, EmissionRoom.lambert * 1.5)
    }

    func testEmissionMapAboveOneLightsLikeTheSameUniformPanelAndIsUnbiased() throws {
        let scene = EmissionRoom.scene(walls: .zero, panel: try EmissionRoom.mapped())
        let sampled = try floor(scene, sampling: true, samples: 64, bounces: 2)
        let found = try floor(scene, sampling: false, samples: 1024, bounces: 2)
        let expected = EmissionRoom.lambert
        XCTAssertEqual(sampled, expected, accuracy: expected * 0.05)
        XCTAssertEqual(sampled, found, accuracy: expected * 0.04)
    }

    func testMapWithNoEmissionColourGlowsAndStrengthScalesIt() throws {
        let game = Game(terrain: false)
        let map = try Texture2D(width: 1, height: 1, pixels: [V4(0.5, 0.25, 0, 1)])
        game.register(texture: map, as: "Sign/emission")
        var entity = Entity(id: "sign", position: .zero)
        entity.emissionMap = "Sign/emission"
        entity.emissionStrength = 6
        try game.upsert(entity)
        let material = try XCTUnwrap(game.scene().draws.first?.material)
        XCTAssertTrue(material.emissionMap === map)
        XCTAssertEqual(material.emitted(at: V2(0.5, 0.5)), V3(3, 1.5, 0))
        XCTAssertEqual(material.meanEmission, V3(3, 1.5, 0))
    }

    /// Tiles are traced in parallel. One worker walking the pixels in order,
    /// and four renders racing each other, must all give the same bytes.
    func testSameSceneAndSeedGiveTheSameBytesOnOneThreadOrMany() throws {
        let scene = EmissionRoom.scene(walls: V3(repeating: 0.8), panel: try EmissionRoom.mapped(), fovY: 1.2)
        let settings = try RenderSettings(width: 40, height: 24)
        let renderer = RayRenderer()
        let frame = try renderer.render(scene, settings: settings, samples: 3, bounces: 4, seed: 7)
        let pass = RayPass(scene, world: renderer.cache.world(scene.allDraws), width: 40, height: 24,
                           samples: 3, bounces: 4, seed: 7)
        let serial = (0..<(40 * 24)).map { pass.pixel($0 % 40, $0 / 40, index: $0, frost: nil) }
        XCTAssertEqual(serial, frame.pixels)
        nonisolated(unsafe) var racing = [[V3]](repeating: [], count: 4)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 4) { i in
            let pixels = (try? RayRenderer().render(scene, settings: settings, samples: 3, bounces: 4, seed: 7))?.pixels ?? []
            lock.withLock { racing[i] = pixels }
        }
        for pixels in racing { XCTAssertEqual(pixels, frame.pixels) }
        XCTAssertNotEqual(try renderer.render(scene, settings: settings, samples: 3, bounces: 4, seed: 8).pixels, frame.pixels)
    }

    func testRasteriserAddsTheMappedEmissionAfterLighting() throws {
        let pixels = (0..<1024).map { i in i % 32 < 16 ? V4(4, 0, 0, 1) : V4(0, 0, 6, 1) }
        var material = Material(color: .zero, metallic: 1, emission: V3(repeating: 1))
        material.emissionMap = try Texture2D(width: 32, height: 32, pixels: pixels)
        let mesh = EmissionRoom.quad(V3(-3, -3, -3), V3(3, -3, -3), V3(3, 3, -3), V3(-3, 3, -3), normal: V3(0, 0, 1))
        let scene = RenderScene(camera: Camera(fovY: .pi / 2), draws: [Draw(mesh: mesh, material: material, offset: .zero)],
                                sunColor: .zero, fogDensity: 0)
        let frame = try SoftwareRenderer().render(scene, settings: RenderSettings(width: 32, height: 32))
        XCTAssertEqual(frame.pixels[16 * 32 + 8], V3(4, 0, 0))
        XCTAssertEqual(frame.pixels[16 * 32 + 24], V3(0, 0, 6))
    }
}
