import XCTest
@testable import Meridian

final class BasinSceneTests: XCTestCase {
    private func lake(at origin: D3 = .zero, yaw: Float = 0, level: Float = 0.5) throws -> Game {
        let game = Game(terrain: false)
        var e = Entity(id: "lake", position: origin, yaw: yaw)
        e.basin = BasinSettings(columns: 20, rows: 12, cellSize: 0.25, level: level)
        try game.upsert(e)
        return game
    }

    func testProbesAndGravityDoNotReseedOrDirtyTheInitialScene() throws {
        let game = try lake(at: D3(1e10, 39.5, -1e10), yaw: .pi / 2)
        let p = SIMD2<Double>(1e10 - 0.125, -1e10 + 0.375)
        let original = try game.save()
        let sample = try XCTUnwrap(game.basinSample("lake", at: p))
        XCTAssertEqual(sample.bed, 39.5)
        XCTAssertEqual(sample.elevation, 40)
        XCTAssertEqual(sample.bedPressure, 4903.325, accuracy: 1e-6)
        XCTAssertNil(game.basinSample("lake", at: .zero))
        XCTAssertEqual(game.basinReport("lake")?.volume, 7.5)
        let firstMesh = game.basinMesh("lake")
        XCTAssertEqual(try game.save(), original)
        game.step(ticks: 4)
        XCTAssertTrue(firstMesh === game.basinMesh("lake"))
        let delta = try game.adjustBasin("lake", at: p, radius: 0.05, volume: 0.03125, velocity: V2(0, 2))
        XCTAssertEqual(delta, 0.03125, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(game.basinSample("lake", at: p)).velocity.y, 2, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(game.basinReport("lake")).momentum.x, 125, accuracy: 1e-5)
        XCTAssertFalse(firstMesh === game.basinMesh("lake"))
        let moving = game.basinState("lake")
        game.physics = WorldPhysics(gravity: 2, waterDensity: 800)
        XCTAssertEqual(game.basinState("lake"), moving)
        XCTAssertEqual(game.basinSample("lake", at: p)?.bedPressure, 1600)
        let copy = try game.fork()
        copy.step(ticks: 24)
        XCTAssertEqual(game.tick, 4)
        let disk = Game()
        try disk.load(game.save())
        disk.step(ticks: 24)
        XCTAssertEqual(copy.basinState("lake"), disk.basinState("lake"))
        XCTAssertEqual(copy.basinReport("lake")?.tick, 28)
        XCTAssertEqual(try XCTUnwrap(copy.basinReport("lake")).volume, 7.53125, accuracy: 0.00001)
    }

    func testGeometryBakeUsesActualMeshTopsAndPreservesBanksOnRotation() throws {
        let origin = D3(345, 4, -30)
        let game = try lake(at: origin, yaw: .pi / 2)
        let dam = Entity(id: "dam", position: origin + D3(0, 0.5, 0), scale: V3(3, 1, 0.5))
        try game.upsert(dam)
        try game.upsert(Entity(id: "hidden", position: origin, hidden: true))
        try game.upsert(Entity(id: "drifting", position: origin, body: Body()))
        XCTAssertEqual(game.basinBedSources, ["dam"])
        try game.bakeBasinBed("lake", from: ["dam"], terrain: false)
        let p = SIMD2(origin.x, origin.z)
        let bank = try XCTUnwrap(game.basinSample("lake", at: p))
        XCTAssertEqual(bank.depth, 0)
        XCTAssertEqual(bank.bed, 5, accuracy: 0.00001)
        XCTAssertEqual(game.basinSample("lake", at: p + SIMD2(0, 1))?.depth, 0.5)
        XCTAssertEqual(game.basinReport("lake")?.wetCells, 18 * 12)
        let before = try game.save()
        for set in [[], ["missing"], ["lake"], ["drifting"], ["hidden"]] {
            XCTAssertThrowsError(try game.bakeBasinBed("lake", from: set, terrain: false))
            XCTAssertEqual(try game.save(), before)
        }
        XCTAssertThrowsError(try game.bakeBasinBed("lake", from: [], terrain: true))
        XCTAssertEqual(try game.save(), before)
        game.step(ticks: 12)
        XCTAssertEqual(game.basinSample("lake", at: p)?.depth, 0)
    }

    func testDryCellHasNoGeometryAndLiquidMaterialRendersOnlyWhenFilled() throws {
        let game = try lake(level: 0)
        XCTAssertNil(game.basinMesh("lake"))
        XCTAssertTrue(game.scene().draws.isEmpty)
        let image = try Texture2D(width: 2, height: 2, pixels: Array(repeating: V4(repeating: 1), count: 4))
        game.register(texture: image, as: "Ripple")
        var tank = try XCTUnwrap(game.entities["lake"])
        tank.normalMap = "Ripple"
        tank.uv = UVMapping(scale: V2(2, 3))
        try game.upsert(tank)
        _ = try game.adjustBasin("lake", at: .zero, radius: 0.6, volume: 0.24, velocity: V2(1, 0))
        let draw = try XCTUnwrap(game.scene().draws.first)
        XCTAssertEqual(draw.material.kind, .liquid)
        XCTAssertTrue(draw.material.normalMap === image)
        XCTAssertTrue(draw.mesh.vertices.contains { abs($0.liquidSample.z) > 0.5 })
        let moving = game.basinState("lake")
        tank.uv?.scale = V2(1, 1)
        tank.basin?.friction = 0.07
        try game.upsert(tank)
        XCTAssertEqual(moving, game.basinState("lake"))
        XCTAssertFalse(draw.mesh === game.basinMesh("lake"))
        XCTAssertTrue(game.remove("lake"))
        XCTAssertNil(game.basinState("lake"))
        XCTAssertTrue(game.basinStates.isEmpty)
        XCTAssertTrue(game.basinMeshes.isEmpty)
    }

    func testBadInputsAndCorruptStatePreserveScene() throws {
        let game = try lake()
        var e = try XCTUnwrap(game.entities["lake"])
        e.liquid = LiquidSettings()
        XCTAssertThrowsError(try game.upsert(e))
        e.liquid = nil
        e.solid = true
        XCTAssertThrowsError(try game.upsert(e))
        XCTAssertThrowsError(try game.adjustBasin("lake", at: .zero, radius: .nan, volume: 1))
        XCTAssertThrowsError(try game.adjustBasin("lake", at: SIMD2(100, 100), radius: 0.2, volume: 1))
        game.step()
        let before = try game.save()
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: before) as? [String: Any])
        var states = try XCTUnwrap(root["basinStates"] as? [String: [String: Any]])
        states["lake"]?["cells"] = [[-1,0,0]]
        root["basinStates"] = states
        XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: root)))
        XCTAssertEqual(try game.save(), before)
    }
}
