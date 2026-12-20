import XCTest
@testable import Meridian

final class MaterialAnimationTests: XCTestCase {
    private func game() throws -> Game {
        let g = Game(terrain: false)
        try g.setVisualMaterial(VisualMaterial(color: V3(0.2, 0.2, 0.2), roughness: 0.5), named: "Hull")
        for (i, id) in ["Bow", "Stern"].enumerated() {
            var e = Entity(id: id, position: D3(Double(i) * 3, 0, 0))
            e.visualMaterial = "Hull"
            try g.upsert(e)
        }
        return g
    }

    private func pulse(_ target: String = "material:Hull", path: String = "emission") -> PropertyTrack {
        PropertyTrack(target: AnimationTarget(target)!, path: path,
                      keys: [(0, [0, 0, 0]), (30, [4, 2, 0]), (60, [0, 0, 0])], interpolation: .linear)
    }

    private func drawn(_ g: Game, _ id: String) throws -> Material {
        try XCTUnwrap(g.draws(for: XCTUnwrap(g.entities[id])).first?.material)
    }

    func testTargetParsesListsAndReadsValues() throws {
        let g = try game()
        XCTAssertEqual(AnimationTarget("material:Hull"), .material("Hull"))
        XCTAssertEqual(AnimationTarget.material("Rusty hull").description, "material:Rusty hull")
        XCTAssertNil(AnimationTarget("material:"))
        XCTAssertEqual(AnimationRegistry.properties(for: .material("Hull")).map(\.path), [
            "color", "emission", "emissionStrength", "metallic", "roughness",
            "specular", "specularTint", "ior",
            "clearcoat", "clearcoatRoughness",
            "sheen", "sheenRoughness", "sheenTint",
            "transmission", "attenuationColor", "attenuationDistance",
            "subsurface", "subsurfaceRadius", "subsurfaceScale",
            "opacity", "anisotropy", "anisotropyRotation"
        ])
        let values = try XCTUnwrap(g.animatableValues(of: .material("Hull")))
        XCTAssertEqual(values.first { $0.property.path == "roughness" }?.value, [0.5])
        XCTAssertNil(g.animatableValues(of: .material("steel")), "Presets are not library entries")
        let data = try JSONEncoder().encode(pulse())
        XCTAssertEqual(try JSONDecoder().decode(PropertyTrack.self, from: data), pulse())
    }

    func testLoopAnimatesEveryUserOnlyWhenPresented() throws {
        let g = try game()
        XCTAssertThrowsError(try g.setLoop(SceneLoop(duration: 60, tracks: [pulse("material:Missing")]), named: "Pulse"))
        XCTAssertThrowsError(try g.setLoop(SceneLoop(duration: 60, tracks: [pulse("material:steel")]), named: "Pulse"))
        try g.setLoop(SceneLoop(duration: 60, tracks: [pulse()]), named: "Pulse")
        g.step(ticks: 30)
        XCTAssertEqual(g.presentedVisualMaterials["Hull"]?.emission, V3(4, 2, 0))
        XCTAssertEqual(try drawn(g, "Bow").emission, V3(4, 2, 0))
        XCTAssertEqual(try drawn(g, "Stern").emission, V3(4, 2, 0))
        XCTAssertEqual(g.scene(indirect: false).draws.filter { $0.material.emission == V3(4, 2, 0) }.count, 2)
        // Stored data, physics and save files never see the animated value.
        XCTAssertEqual(g.visualMaterials["Hull"]?.emission, .zero)
        XCTAssertEqual(g.appearance(of: g.entities["Bow"]!).emission, .zero)
        let saved = try g.save()
        let reloaded = Game(terrain: false)
        try reloaded.load(saved)
        XCTAssertEqual(reloaded.animations["Pulse"]?.tracks.first?.target, .material("Hull"))
        XCTAssertEqual(reloaded.presentedVisualMaterials["Hull"]?.emission, V3(4, 2, 0))
        XCTAssertEqual(try reloaded.save(), saved)
    }

    func testSequenceTrackStagesAndLayersOverLoops() throws {
        let g = try game()
        try g.setLoop(SceneLoop(duration: 60, tracks: [pulse()]), named: "Pulse")
        let roughness = PropertyTrack(target: .material("Hull"), path: "roughness", keys: [(0, [0.1]), (60, [0.9])],
                                      interpolation: .linear)
        let glow = PropertyTrack(target: .material("Hull"), path: "emission", keys: [(0, [0, 0, 0]), (30, [8, 8, 8])],
                                 interpolation: .linear)
        let shot = Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: D3(0, 2, 8))], tracks: [roughness, glow])
        try g.setCutscene(shot, named: "Reveal")
        XCTAssertEqual(shot.staging(g.visualMaterials["Hull"]!, named: "Hull", at: 30).roughness, 0.5, accuracy: 1e-6)
        try g.playCutscene("Reveal")
        g.step(ticks: 15)
        let staged = try XCTUnwrap(g.presentedVisualMaterials["Hull"])
        XCTAssertEqual(staged.roughness, 0.3, accuracy: 1e-6)
        XCTAssertEqual(try drawn(g, "Bow").roughness, 0.3, accuracy: 1e-6)
        XCTAssertEqual(staged.emission, V3(4, 4, 4), "The sequence track layers over the loop")
        var broken = shot
        broken.tracks = [PropertyTrack(target: .material("Hull"), path: "texture", keys: [(0, [1])])]
        XCTAssertThrowsError(try g.setCutscene(broken, named: "Bad"))
    }

    func testRenameRetargetsAndDeleteDropsTracks() throws {
        let g = try game()
        try g.setVisualMaterial(VisualMaterial(), named: "Spare")
        try g.setLoop(SceneLoop(duration: 60, tracks: [pulse()]), named: "Pulse")
        try g.setLoop(SceneLoop(duration: 60, tracks: [pulse(), pulse("material:Spare", path: "color")]), named: "Both")
        let shot = Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 2, 8))], tracks: [pulse("material:Spare", path: "color")])
        try g.setCutscene(shot, named: "Shot")
        try g.renameVisualMaterial("Hull", to: "Keel")
        XCTAssertEqual(g.animations["Pulse"]?.tracks.map(\.target), [.material("Keel")])
        XCTAssertEqual(g.visualMaterialUsers("Keel"), ["Bow", "Stern"])
        XCTAssertTrue(g.materialIsAnimated("Keel"))
        XCTAssertFalse(g.materialIsAnimated("Hull"))
        try g.setVisualMaterial(nil, named: "Spare")
        XCTAssertEqual(g.animations["Both"]?.tracks.map(\.target), [.material("Keel")])
        XCTAssertNil(g.cutscenes["Shot"]?.tracks)
        try g.assignVisualMaterial(nil, to: ["Bow", "Stern"])
        try g.setVisualMaterial(nil, named: "Keel")
        XCTAssertNil(g.animations["Pulse"], "A loop left without tracks is removed")
        XCTAssertNil(g.animations["Both"])
        let reloaded = Game(terrain: false)
        try reloaded.load(try g.save())
    }
}
