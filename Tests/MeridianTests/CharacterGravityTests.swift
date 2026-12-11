import XCTest
@testable import Meridian

final class CharacterGravityTests: XCTestCase {
    func testCharacterSharesFreeFallAndKeepsMomentumWhenGravityChanges() throws {
        let game = Game(terrain: false)
        game.physics = WorldPhysics(gravity: 1.62, characterGravityScale: 1)
        try game.upsert(Entity(id: "weight", position: D3(4, 20, 0), body: Body()))
        game.setView(.firstPerson, at: D3(0, 20, 0))
        game.step(ticks: 60)
        let player = try XCTUnwrap(game.player)
        let weight = try XCTUnwrap(game.entities["weight"])
        XCTAssertEqual(player.fallingSpeed, 1.62, accuracy: 1e-10)
        XCTAssertEqual(player.fallingSpeed, -weight.velocity.y, accuracy: 1e-10)

        game.physics.gravity = 0
        let restored = Game()
        try restored.load(game.save())
        for world in [game, restored] { world.step(ticks: 30) }
        XCTAssertEqual(try XCTUnwrap(game.player).feet.y, player.feet.y - 0.81, accuracy: 1e-10)
        XCTAssertEqual(try restored.save(), try game.save())
    }

    func testControllerScaleOnlyAffectsPlayerAndWeightlessFeetDoNotSnapDown() throws {
        let game = Game(terrain: false)
        game.setView(.firstPerson, at: D3(0, 10, 0))
        game.step(ticks: 15)
        XCTAssertEqual(try XCTUnwrap(game.player).fallingSpeed, 5.5, accuracy: 1e-10)

        game.physics.characterGravityScale = 0
        try game.upsert(Entity(id: "weight", position: D3(4, 10, 0), body: Body()))
        game.step(ticks: 15)
        XCTAssertEqual(try XCTUnwrap(game.player).fallingSpeed, 5.5, accuracy: 1e-10)
        let velocity = try XCTUnwrap(game.entities["weight"]).velocity
        XCTAssertEqual(velocity.y, -WorldPhysics.standardGravity / 4, accuracy: 1e-10)

        var walker = CharacterController(mode: .firstPerson, feet: .zero)
        var camera = Camera()
        walker.update(input: Input(move: V3(1, 0, 0)), camera: &camera, dt: 1,
                      ground: { x, _ in -0.1 * x }, obstacles: [], physics: game.physics)
        XCTAssertEqual(walker.feet.y, 0)
        XCTAssertFalse(walker.grounded)
    }

    func testSheetsAndHairApplyLocalGravityToTheWorldField() throws {
        func stage(gravity: Double, scale: Float) throws -> Game {
            let game = Game(terrain: false)
            game.physics.gravity = gravity
            try game.modelShape(ShapeRecipe(kind: "plane", segments: 12), as: "sheet")
            for name in ["cloth", "fabric"] {
                var panel = Entity(id: name, mesh: "sheet", position: .zero)
                panel.cloth = ClothSettings(gravity: scale, collisions: false,
                                            fabric: name == "fabric" ? FabricSettings(preset: .canvas) : nil)
                try game.upsert(panel)
            }
            try game.modelShape(ShapeRecipe(kind: "hair", radius: 0.1, height: 0.4,
                                            thickness: 0.01, segments: 4), as: "groom")
            var lock = Entity(id: "lock", mesh: "groom", position: .zero, roll: .pi / 2)
            lock.hair = HairSettings(gravity: scale)
            try game.upsert(lock)
            game.step(ticks: 5)
            return game
        }
        let zero = try stage(gravity: 0, scale: 1)
        let normal = try stage(gravity: 8, scale: 1)
        let scaled = try stage(gravity: 4, scale: 2)
        for name in ["cloth", "fabric"] {
            let sheet = try XCTUnwrap(normal.clothMotion[name]?.particles)
            XCTAssertEqual(sheet.map(\.point), try XCTUnwrap(scaled.clothMotion[name]?.particles).map(\.point))
            XCTAssertEqual(sheet[0].point.y, 0)
            XCTAssertLessThan(try XCTUnwrap(sheet.last).point.y, -0.001)
            XCTAssertEqual(try XCTUnwrap(zero.clothMotion[name]?.particles.last).point.y, 0, accuracy: 1e-6)
        }
        // The rolled groom's local X axis points up in world space.
        let hair = try XCTUnwrap(normal.groomMotion["lock"]?.particles)
        let rest = try XCTUnwrap(zero.groomMotion["lock"]?.particles)
        XCTAssertEqual(hair.map(\.point), try XCTUnwrap(scaled.groomMotion["lock"]?.particles).map(\.point))
        XCTAssertEqual(hair.first?.point, rest.first?.point)
        XCTAssertLessThan(try XCTUnwrap(hair.last).point.x, try XCTUnwrap(rest.last).point.x - 0.001)
    }

    func testTurnedGarmentFallsInWorldSpaceAndKeepsPins() throws {
        let game = Game(terrain: false)
        let profile = (0...5).map { V2(0.2, Float($0) / 5) }
        let mesh = try ShapeRecipe(kind: "lathe", segments: 20, profile: profile).build()
        game.register(model: Model(parts: [Model.Part(mesh: mesh, material: Material())]), as: "shell")
        var coat = Entity(id: "coat", mesh: "shell", position: D3(1e12, 0, 0), roll: .pi / 2)
        coat.garment = GarmentSettings(parts: [0], pinY: 1, hemY: 0)
        try game.upsert(coat)
        game.physics.gravity = 0
        game.step()
        let still = try XCTUnwrap(game.garments.motion[coat.id]?.particles)
        XCTAssertTrue(still.allSatisfy { $0.offset == .zero })

        game.physics.gravity = WorldPhysics.standardGravity
        game.step(ticks: 3)
        let moving = try XCTUnwrap(game.garments.motion[coat.id]?.particles)
        XCTAssertTrue(moving.prefix(GarmentRig.columns).allSatisfy { $0.offset == .zero })
        let hem = moving.suffix(GarmentRig.columns)
        let drop = hem.reduce(0.0) { $0 + Basis(coat).rotate(D3($1.offset)).y } / Double(hem.count)
        XCTAssertLessThan(drop, -0.001)
    }
}
