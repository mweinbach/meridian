import Foundation
import XCTest
@testable import Meridian

final class AmbientOcclusionTests: XCTestCase {
    func testCodableOmissionDefaultsAndValidation() throws {
        let base = SceneEffects()
        let encoded = try JSONEncoder().encode(base)
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(json.contains("ambientOcclusion"), "nil ambientOcclusion must be omitted from JSON")

        let partial = try JSONDecoder().decode(AmbientOcclusionSettings.self, from: Data(#"{"enabled":true,"radius":1.5}"#.utf8))
        XCTAssertTrue(partial.enabled)
        XCTAssertEqual(partial.radius, 1.5)
        XCTAssertEqual(partial.strength, 1.0)
        XCTAssertEqual(partial.bias, 0.05)
        XCTAssertEqual(partial.directions, 4)
        XCTAssertEqual(partial.steps, 6)
        XCTAssertEqual(partial.falloff, 2.0)
        XCTAssertTrue(partial.bilateral)
        XCTAssertTrue(partial.isValid)
        XCTAssertNoThrow(try partial.validate())

        var withAO = base
        withAO.ambientOcclusion = partial
        let roundTripped = try JSONDecoder().decode(SceneEffects.self, from: try JSONEncoder().encode(withAO))
        XCTAssertEqual(roundTripped, withAO)
        XCTAssertTrue(withAO.isValid)

        // Invalid values rejected with clear field names.
        let badCases: [(String, (inout AmbientOcclusionSettings) -> Void)] = [
            ("radius", { $0.radius = 0.01 }),
            ("radius", { $0.radius = 25 }),
            ("radius", { $0.radius = .nan }),
            ("strength", { $0.strength = -0.1 }),
            ("strength", { $0.strength = 4.5 }),
            ("bias", { $0.bias = 0.6 }),
            ("directions", { $0.directions = 0 }),
            ("directions", { $0.directions = 9 }),
            ("steps", { $0.steps = 1 }),
            ("steps", { $0.steps = 13 }),
            ("falloff", { $0.falloff = 0.05 }),
            ("falloff", { $0.falloff = .infinity }),
        ]
        for (field, mutate) in badCases {
            var bad = AmbientOcclusionSettings(enabled: true)
            mutate(&bad)
            XCTAssertFalse(bad.isValid, "Expected invalid for \(field)")
            var eff = SceneEffects(ambientOcclusion: bad)
            XCTAssertFalse(eff.isValid)
            eff.ambientOcclusion = bad
            XCTAssertThrowsError(try bad.validate()) { error in
                XCTAssertTrue(error.localizedDescription.contains(field), "Error should name \(field): \(error)")
            }
        }
    }

    func testCameraParametersSuppressesLegacyOcclusionWhenEnabled() {
        let camera = Camera(fovY: 1.0)
        let off = SceneEffects(occlusion: 0.8, vignette: 0, saturation: 1, ambientOcclusion: nil)
        XCTAssertNotNil(off.cameraParameters(camera, height: 100))
        XCTAssertEqual(off.cameraParameters(camera, height: 100)?.y, 0.8)

        let disabled = SceneEffects(occlusion: 0.8, vignette: 0, saturation: 1,
                                    ambientOcclusion: AmbientOcclusionSettings(enabled: false))
        XCTAssertEqual(disabled.cameraParameters(camera, height: 100), off.cameraParameters(camera, height: 100))

        let enabledOnly = SceneEffects(occlusion: 0.8, vignette: 0, saturation: 1,
                                       ambientOcclusion: AmbientOcclusionSettings(enabled: true))
        XCTAssertNil(enabledOnly.cameraParameters(camera, height: 100))

        let enabledWithVig = SceneEffects(occlusion: 0.8, vignette: 0.25, saturation: 1.1,
                                          ambientOcclusion: AmbientOcclusionSettings(enabled: true))
        let params = enabledWithVig.cameraParameters(camera, height: 100)
        XCTAssertEqual(params?.y, 0)
        XCTAssertEqual(params?.z, 0.25)
        XCTAssertEqual(params?.w, 1.1)
    }

    func testSoftwareGTAOFlatCornerAndDeterminism() {
        let w = 64, h = 64
        let pixels = [V3](repeating: V3(repeating: 1), count: w * h)
        let flatDepth = [Float](repeating: 4.0, count: w * h)
        let ao = AmbientOcclusionSettings(enabled: true, radius: 1.5, strength: 1.5, bias: 0.04,
                                          directions: 4, steps: 6, falloff: 2.0, bilateral: true)

        // Flat plane stays unoccluded (1.0).
        let flatOut = flatDepth.withUnsafeBufferPointer {
            SceneEffects.applyGTAO(pixels, depth: $0, width: w, height: h, fovY: 0.9, settings: ao)
        }
        for c in flatOut {
            XCTAssertEqual(c.x, 1.0, accuracy: 1e-4)
        }

        // Concave L-corner: left half wall juts closer to camera, right half is back wall.
        var cornerDepth = [Float](repeating: 4.0, count: w * h)
        for y in 0..<h {
            for x in 0..<(w / 2) {
                let distFromSeam = Float(w / 2 - x) / Float(w / 2)
                cornerDepth[y * w + x] = 4.0 - distFromSeam * 2.0
            }
        }
        let cornerOut1 = cornerDepth.withUnsafeBufferPointer {
            SceneEffects.applyGTAO(pixels, depth: $0, width: w, height: h, fovY: 0.9, settings: ao)
        }
        let cornerOut2 = cornerDepth.withUnsafeBufferPointer {
            SceneEffects.applyGTAO(pixels, depth: $0, width: w, height: h, fovY: 0.9, settings: ao)
        }
        XCTAssertEqual(cornerOut1, cornerOut2, "CPU GTAO must be deterministic")

        let seamVal = cornerOut1[(h / 2) * w + (w / 2 + 1)].x
        let farVal = cornerOut1[(h / 2) * w + (w - 4)].x
        XCTAssertLessThan(seamVal, farVal - 0.08, "Concave seam (\(seamVal)) should be darker than flat wall (\(farVal))")

        // Strength 0 leaves pixels untouched.
        var zero = ao
        zero.strength = 0
        let untouched = cornerDepth.withUnsafeBufferPointer {
            SceneEffects.applyGTAO(pixels, depth: $0, width: w, height: h, fovY: 0.9, settings: zero)
        }
        XCTAssertEqual(untouched, pixels)
    }

    func testSoftwareRendererBitIdenticalWhenDisabledAndSuppressesLegacy() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0), scale: V3(10, 1, 10), color: V3(0.7, 0.7, 0.7)))
        try game.upsert(Entity(id: "wall", mesh: "cube", position: D3(0, 1.5, -2), scale: V3(10, 4, 0.5), color: V3(0.7, 0.7, 0.7)))
        try game.upsert(Entity(id: "box", mesh: "cube", position: D3(0, 0.5, -1.25), scale: V3(1, 1, 1), color: V3(0.7, 0.7, 0.7)))
        game.camera.position = D3(0, 1.2, 3.6)
        game.camera.pitch = -0.18
        let settings = try RenderSettings(width: 64, height: 48)
        let renderer = SoftwareRenderer()

        game.environment.effects = SceneEffects(occlusion: 1.0, ambientOcclusion: nil)
        let ref = renderer.render(game.scene(aspect: settings.renderAspect), settings: settings)

        game.environment.effects = SceneEffects(occlusion: 1.0, ambientOcclusion: AmbientOcclusionSettings(enabled: false))
        let dis = renderer.render(game.scene(aspect: settings.renderAspect), settings: settings)
        XCTAssertEqual(ref.pixels, dis.pixels, "Disabled ambientOcclusion must be bit-identical to nil")

        let ao = AmbientOcclusionSettings(enabled: true, radius: 1.2, strength: 1.4)
        game.environment.effects = SceneEffects(occlusion: 0.0, ambientOcclusion: ao)
        let withAO0 = renderer.render(game.scene(aspect: settings.renderAspect), settings: settings)
        game.environment.effects = SceneEffects(occlusion: 2.0, ambientOcclusion: ao)
        let withAO2 = renderer.render(game.scene(aspect: settings.renderAspect), settings: settings)
        XCTAssertEqual(withAO0.pixels, withAO2.pixels, "Legacy occlusion must be suppressed when GTAO is enabled")
        XCTAssertNotEqual(ref.pixels, withAO0.pixels)
    }
}
