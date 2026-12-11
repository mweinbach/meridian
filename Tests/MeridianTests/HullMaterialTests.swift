import XCTest
@testable import Meridian

final class HullMaterialTests: XCTestCase {
    private func launch(_ surface: FootstepSurface? = nil,
                        configure: (Game, inout Entity) throws -> Void = { _,_ in }) throws -> [HullSplash] {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, spray: 1, windSpeed: 8)
        var hull = Entity(id: "Float", position: .zero, velocity: D3(2,0,0),
                          body: Body(shape: .sphere, buoyancy: 2), surface: surface)
        try configure(game,&hull)
        try game.upsert(hull)
        game.step(ticks: 8)
        return game.oceanSpray
    }

    func testBreakageChangesSprayWithoutMovingTheWaterline() throws {
        let base = try launch()
        XCTAssertEqual(base.count,4)
        XCTAssertEqual(base,try launch(.stone))
        for surface: FootstepSurface in [.metal,.wood,.rubber,.sand] {
            let spray = try launch(surface)
            XCTAssertEqual(spray.count,base.count)
            for (event,reference) in zip(spray,base) {
                XCTAssertEqual(event.point,reference.point)
                XCTAssertEqual(event.speed,reference.speed * surface.waterResponse.breakage,accuracy:1e-6)
            }
        }
        XCTAssertTrue(try launch(.water).isEmpty)
        XCTAssertTrue(try launch { _,hull in hull.hidden = true }.isEmpty)
        XCTAssertTrue(try launch { _,hull in hull.shading = .glass }.isEmpty)
        XCTAssertTrue(try launch { _,hull in hull.alphaCutoff = 0.4 }.isEmpty)
    }

    func testTagPrecedenceAndImportedFinishes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("P3\n1 1\n255\n114 83 42\n".utf8).write(to: root.appendingPathComponent("plank.ppm"))
        func paint(_ game: Game, _ hull: inout Entity) throws {
            try game.register(SceneAsset(kind: "texture",path: "plank.ppm",surface: .wood),
                              as: "plank",assetRoot: root)
            hull.texture = "plank"
            hull.metallic = 1
        }
        XCTAssertEqual(try launch(configure: paint),try launch(.wood))
        XCTAssertEqual(try launch(.rubber,configure: paint),try launch(.rubber))
        XCTAssertTrue(try launch(.water,configure: paint).isEmpty)
        func model(_ material: Material, override: ShadingModel? = nil) throws -> [HullSplash] {
            try launch { game,hull in
                game.register(model: Model(parts: [.init(mesh: .cube(),material: material)]),as: "float")
                hull.mesh = "float"
                if let override { hull.partShading = [0:override] }
            }
        }
        let orm = try Texture2D(width: 1,height: 1,pixels: [V4(1,0.5,0,1)])
        XCTAssertEqual(try model(Material(metallic: 1)),try launch(.metal))
        XCTAssertEqual(try model(Material(metallic: 1,orm: orm)),try launch(.stone))
        XCTAssertTrue(try model(Material(),override: .glass).isEmpty)
        XCTAssertEqual(try model(Material(metallic: 1,kind: .glass),override: .standard),try launch(.metal))
    }

    func testOnlyTheOwnerDrivesTheColliderSplashAndSpinContributes() throws {
        let fender = try launch(.metal) { game,hull in
            try game.upsert(hull)
            try game.upsert(Entity(id: "Fender", position: .zero,parent: hull.id,surface: .rubber))
        }
        XCTAssertEqual(fender,try launch(.metal))
        func rotating(_ spin: Float) throws -> [HullSplash] {
            try launch(.wood) { _,hull in
                hull.body?.shape = .box
                hull.velocity = .zero
                hull.spin = spin
            }
        }
        XCTAssertTrue(try rotating(0).isEmpty)
        XCTAssertFalse(try rotating(3).isEmpty)
    }
}
