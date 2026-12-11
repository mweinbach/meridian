import Foundation
import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class ImportedOceanContactTests: XCTestCase {
    private let sea = Ocean(height: 0.45, direction: V2(1, 0), windSpeed: 7)

    /// Each part is a vertical post with a one-metre clear gap to the next.
    private func glb(_ finishes: [Material]) throws -> Data {
        let source = Game(terrain: false)
        let parts = try finishes.enumerated().map { index, finish in
            let post = try Mesh.cube().transformed(translation: V3(2 * Float(index), 0, 0), scale: V3(1, 3, 1))
            return Model.Part(mesh: post, material: finish)
        }
        source.register(model: Model(parts: parts), as: "posts")
        try source.upsert(Entity(id: "Pier", mesh: "posts", position: .zero))
        return try source.exportGLB(entity: "Pier")
    }

    private func hit(_ game: Game, _ x: Double) -> FootstepSurface? {
        game.oceanSample(x: x, z: 0, includeContact: true)?.contact?.surface
    }

    func testTextureTagParticipatesWithoutPhysicsAndSurvivesReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try glb([Material(metallic: 1)]).write(to: root.appendingPathComponent("Pier.glb"))
        try Data("P3\n1 1\n255\n114 83 42\n".utf8).write(to: root.appendingPathComponent("Post.ppm"))
        let game = Game(terrain: false)
        game.environment.ocean = sea
        try game.register(SceneAsset(kind: "model", path: "Pier.glb"), as: "posts", assetRoot: root)
        try game.register(SceneAsset(kind: "texture", path: "Post.ppm", surface: .wood), as: "oak", assetRoot: root)
        var pier = Entity(id: "Pier", mesh: "posts", position: .zero, texture: "oak")
        try game.upsert(pier)
        XCTAssertEqual(hit(game, 0.5), .wood)
        XCTAssertNotNil(game.scene().oceanContact)
        let copy = Game(terrain: false)
        try copy.load(game.save(), assetRoot: root)
        XCTAssertEqual(hit(copy, 0.5), .wood)
        pier.surface = .rubber
        try copy.upsert(pier)
        XCTAssertEqual(hit(copy, 0.5), .rubber)
        pier.surface = .water
        try copy.upsert(pier)
        XCTAssertNil(hit(copy, 0.5))
    }

    func testOnlyOpaquePartsContributeAndRespectOverrides() throws {
        let orm = try Texture2D(width: 1, height: 1, pixels: [V4(1, 0.5, 0, 1)])
        let clear = try Texture2D(width: 1, height: 1, pixels: [.zero])
        let data = try glb([Material(metallic: 1), Material(metallic: 1, orm: orm),
                            Material(kind: .glass), Material(albedo: clear, alphaCutoff: 0.5)])
        let game = Game(terrain: false)
        game.environment.ocean = sea
        game.register(model: try Model(data: data, baseURL: FileManager.default.temporaryDirectory), as: "posts")
        var pier = Entity(id: "Pier", mesh: "posts", position: .zero)
        try game.upsert(pier)
        XCTAssertNil(hit(game, 0.5), "Untargeted decorative models stay outside the shoreline")
        pier.solid = true
        try game.upsert(pier)
        XCTAssertEqual(hit(game, 0.5), .metal)
        XCTAssertNil(hit(game, 1))
        XCTAssertEqual(hit(game, 1.5), .stone)
        XCTAssertNil(hit(game, 3.5))
        XCTAssertNil(hit(game, 5.5))
        pier.shading = .glass
        pier.partShading = [1: .standard]
        pier.surface = .wood
        try game.upsert(pier)
        XCTAssertNil(hit(game, 0.5))
        XCTAssertEqual(hit(game, 1.5), .wood)
        XCTAssertNil(hit(game, 3.5))
    }

    func testMovingImportUsesBodyAndWaterlineEmitterWithoutAVisualPass() throws {
        let game = Game(terrain: false)
        game.environment.ocean = sea
        game.camera = Camera(position: D3(0, 0.7, 3))
        let model = Model(parts: [Model.Part(mesh: .cube(), material: Material(metallic: 1))])
        game.register(model: model, as: "float")
        var buoy = Entity(id: "Buoy", mesh: "float", position: .zero, scale: V3(1, 3, 1),
                          velocity: D3(-1, 0, 0), body: Body(kind: .kinematic))
        try game.upsert(buoy)
        XCTAssertEqual(hit(game, 0.5), .metal)
        XCTAssertEqual(game.surfaceMaterial(of: buoy), .metal)
        let wall = try XCTUnwrap(game.oceanObstacles(sea, eye: .zero, clock: game.poseClock).first)
        XCTAssertEqual(wall.velocity, V3(-1, 0, 0))
        XCTAssertTrue(game.oceanObstacles(sea, eye: .zero, clock: game.poseClock,
                                         bedFor: .init(center: .zero, direction: V2(0, 1), width: 3,
                                                       height: 1.2, firstTick: 0)).isEmpty)
        game.register(sound: try AudioClip(sampleRate: 48000, frames: [V2(repeating: 0.2)]), as: "surf")
        buoy.body = nil
        buoy.audio = SoundEmitter(clip: "surf", occlusion: false, waterline: true)
        try game.upsert(buoy)
        XCTAssertEqual(SoundScene(game).sources.count, 1)
        buoy.hidden = true
        try game.upsert(buoy)
        XCTAssertTrue(SoundScene(game).sources.isEmpty)
    }

    func testReplacingAnImportedFinishUpdatesReboundAndWaveformTogether() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        func replace(_ metallic: Float) {
            let source = Model(parts: [Model.Part(mesh: .cube(), material: Material(metallic: metallic))])
            XCTAssertTrue(game.register(model: source, as: "plate"))
        }
        replace(0)
        let plate = Entity(id: "deck", mesh: "plate", position: D3(0,-0.1,0), scale: V3(3,0.2,3), solid: true)
        var sphere = Entity(id: "striker", position: D3(0,0.11,0), scale: V3(repeating: 0.2),
                            velocity: D3(0,-2,0), body: Body(shape: .sphere))
        sphere.physicalMaterial = "metal"
        try game.upsert(plate)
        try game.upsert(sphere)
        XCTAssertNil(game.contactSurfaces().profiles[plate.id])
        replace(1)
        let finish = try XCTUnwrap(game.contactSurfaces().profiles[plate.id])
        XCTAssertEqual(finish, .preset(.metal))
        game.step()
        let hit = try XCTUnwrap(game.contactSoundEvents.first?.excitation)
        XCTAssertEqual(hit.a.material, finish)
        XCTAssertEqual(hit.b.material, finish)
        let rebound = try XCTUnwrap(game.entities[sphere.id]).velocity.y
        XCTAssertEqual(rebound, 2 * hit.pair.restitution, accuracy: 1e-5)
    }
}
