import XCTest
@testable import Meridian

final class EmissionStrengthAnimationTests: XCTestCase {
    private func linear(_ target: AnimationTarget, _ path: String, _ keys: [(Double, [Double])]) -> PropertyTrack {
        PropertyTrack(target: target, path: path, keys: keys.map { (tick: $0.0, value: $0.1) }, interpolation: .linear)
    }

    private func ramp(_ target: AnimationTarget) -> PropertyTrack {
        linear(target, "emissionStrength", [(0, [1]), (60, [4])])
    }

    private func stage() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Glow", position: .zero, scale: V3(repeating: 3), emission: V3(repeating: 2)))
        let shot = Cutscene(duration: 61, cameras: [CameraKey(tick: 0, position: D3(0, 0, 3))],
                            tracks: [ramp(.entity("Glow"))])
        try game.setCutscene(shot, named: "Ramp")
        return game
    }

    func testEntityEmissionStrengthFollowsItsTrack() throws {
        let game = try stage()
        try game.playCutscene("Ramp")
        try game.seekCutscene(to: 30)
        let halfway = try XCTUnwrap(game.presentedEntity("Glow")?.emissionStrength)
        XCTAssertGreaterThan(halfway, 1)
        XCTAssertLessThan(halfway, 4)
        XCTAssertEqual(halfway, 2.5, accuracy: 1e-4)
        try game.seekCutscene(to: 60)
        XCTAssertEqual(try XCTUnwrap(game.presentedEntity("Glow")?.emissionStrength), 4, accuracy: 1e-4)
        XCTAssertNil(game.entities["Glow"]?.emissionStrength, "Playback leaves stored data alone")
    }

    func testMaterialEmissionStrengthFollowsItsTrack() throws {
        let game = Game(terrain: false)
        try game.setVisualMaterial(VisualMaterial(emission: V3(repeating: 2)), named: "Hull")
        var e = Entity(id: "Bow", position: .zero)
        e.visualMaterial = "Hull"
        try game.upsert(e)
        let shot = Cutscene(duration: 61, cameras: [CameraKey(tick: 0, position: D3(0, 0, 3))],
                            tracks: [ramp(.material("Hull"))])
        try game.setCutscene(shot, named: "Ramp")
        try game.playCutscene("Ramp")
        try game.seekCutscene(to: 30)
        XCTAssertEqual(try XCTUnwrap(game.presentedVisualMaterials["Hull"]?.emissionStrength), 2.5, accuracy: 1e-4)
        try game.seekCutscene(to: 60)
        XCTAssertEqual(try XCTUnwrap(game.presentedVisualMaterials["Hull"]?.emissionStrength), 4, accuracy: 1e-4)
        XCTAssertNil(game.visualMaterials["Hull"]?.emissionStrength, "The library keeps its stored value")
        let bow = try XCTUnwrap(game.presentedEntity("Bow"))
        XCTAssertEqual(try XCTUnwrap(game.draws(for: bow).first?.material.emission), V3(repeating: 8))
    }

    func testEntityStrengthOneOverridesABoundMaterialStrength() throws {
        let game = Game(terrain: false)
        try game.setVisualMaterial(VisualMaterial(emission: V3(repeating: 1), emissionStrength: 4), named: "Lamp")
        var e = Entity(id: "Sign", position: .zero)
        e.visualMaterial = "Lamp"
        try game.upsert(e)
        let shot = Cutscene(duration: 61, cameras: [CameraKey(tick: 0, position: .zero)],
                            tracks: [linear(.entity("Sign"), "emissionStrength", [(0, [1]), (30, [1])])])
        try game.setCutscene(shot, named: "Hold")
        try game.playCutscene("Hold")
        try game.seekCutscene(to: 30)
        let presented = try XCTUnwrap(game.presentedEntity("Sign"))
        XCTAssertEqual(presented.emissionStrength, 1)
        let resolved = VisualMaterial.resolve(presented, library: game.visualMaterials)
        XCTAssertEqual(resolved.emissionStrength, 1)
        XCTAssertEqual(try XCTUnwrap(game.draws(for: presented).first?.material.emission), V3(repeating: 1))
    }

    func testOutOfRangeEmissionStrengthKeysAreRefused() throws {
        let game = try stage()
        func message(_ track: PropertyTrack) -> String? {
            do {
                try game.setCutscene(Cutscene(duration: 61, cameras: [CameraKey(tick: 0, position: .zero)],
                                              tracks: [track]), named: "Bad")
            } catch { return String(describing: error) }
            return nil
        }
        for value in [-0.5, 65505.0] {
            let text = try XCTUnwrap(message(linear(.entity("Glow"), "emissionStrength", [(0, [1]), (60, [value])])))
            XCTAssertTrue(text.contains("outside 0.0...65504.0"), text)
        }
        try game.setVisualMaterial(VisualMaterial(), named: "Hull")
        let material = try XCTUnwrap(message(linear(.material("Hull"), "emissionStrength", [(0, [70000])])))
        XCTAssertTrue(material.contains("outside 0.0...65504.0"), material)
    }

    func testAnimatedEmissionStrengthBrightensARenderedFrame() throws {
        let game = try stage()
        game.environment.sunColor = .zero
        game.environment.fogDensity = 0
        let settings = try RenderSettings(width: 64, height: 64)
        let renderer = SoftwareRenderer()
        func brightness(at tick: Int) throws -> Float {
            try game.seekCutscene(to: tick)
            let frame = renderer.render(game.scene(indirect: false), settings: settings)
            return frame.pixels.reduce(Float(0)) { $0 + $1.y } / Float(frame.pixels.count)
        }
        try game.playCutscene("Ramp")
        let start = try brightness(at: 0)
        let end = try brightness(at: 60)
        XCTAssertGreaterThan(start, 0.1)
        XCTAssertGreaterThan(end, start * 1.5)
    }
}
