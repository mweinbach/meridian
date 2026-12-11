import XCTest
@testable import Meridian

final class ClothTests: XCTestCase {
    private let anchor = D3(1e12, 2, -1e12)
    private func stage(_ settings: ClothSettings = .init(), segments: Int = 9, pitch: Float = .pi / 2) throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.7, height: 1.4, segments: segments), as: "sheet")
        var banner = Entity(id: "flag", mesh: "sheet", position: anchor, pitch: pitch)
        banner.cloth = settings
        try game.upsert(banner)
        game.camera.position = anchor + D3(0, 0, 3)
        return game
    }

    func testPinsWindTopologyAndDeterministicContinuation() throws {
        let game = try stage()
        game.environment.weather = Weather(wind: V3(0.5, 0, 4.8), wetness: 0.4)
        let rest = try XCTUnwrap(game.mesh("sheet"))
        game.step(ticks: 72)
        let draw = try XCTUnwrap(game.scene().allDraws.first)
        XCTAssertEqual(draw.material.kind, .fabric)
        XCTAssertTrue(draw.mesh.topology === rest.topology)
        XCTAssertTrue(draw.mesh === game.scene().allDraws.first?.mesh)
        for i in 0..<10 {
            let vertex = draw.mesh.vertices[i]
            XCTAssertEqual(vertex.position.y, 0.7, accuracy: 0.00001)
            XCTAssertEqual(vertex.position.z, 0, accuracy: 0.00001)
            XCTAssertEqual(vertex.uv, rest.vertices[i].uv)
        }
        XCTAssertGreaterThan(draw.mesh.vertices.last!.position.z, 0.15)
        XCTAssertTrue(draw.mesh.vertices.allSatisfy { abs(length($0.normal) - 1) < 0.0001 })
        let saved = try game.save()
        let restored = Game()
        try restored.load(saved)
        for copy in [game, restored] { copy.step(ticks: 61) }
        XCTAssertEqual(try game.save(), try restored.save())
        XCTAssertTrue(game.remove("flag"))
        XCTAssertTrue(game.clothMotion.isEmpty)
        XCTAssertTrue(game.clothGrids.isEmpty)
    }

    func testDrapeRespectsWorldContactsAndIgnoresTriggers() throws {
        let game = try stage(ClothSettings(pins: .top), pitch: 0)
        let free = try game.fork()
        let table = Entity(id: "table", position: anchor - D3(0, 0.55, 0), scale: V3(4, 0.3, 4),
                           solid: true)
        try game.upsert(table)
        try free.upsert(Entity(id: "zone", position: table.position, scale: table.scale, body: Body(kind: .trigger)))
        for copy in [game, free] { copy.step(ticks: 115) }
        let points = try XCTUnwrap(game.clothMotion["flag"]?.particles)
        let unblocked = try XCTUnwrap(free.clothMotion["flag"]?.particles)
        XCTAssertGreaterThan(points.map { $0.point.y }.min()!, -0.4)
        XCTAssertLessThan(points.map { $0.point.y }.min()!, -0.34)
        XCTAssertLessThan(unblocked.map { $0.point.y }.min()!, -0.8)
        let orb = Entity(id: "orb", position: anchor, body: Body(kind: .kinematic, shape: .sphere))
        let hit = ClothObstacle(center: .zero, shape: CharacterObstacle(orb))
        XCTAssertEqual(length(hit.project(.zero, padding: 0.02)), 0.52, accuracy: 0.00001)
    }

    func testMovingSeamAndInvalidBindingsAreAtomic() throws {
        let game = try stage(ClothSettings(pins: .left, gravity: 0))
        try game.upsert(Entity(id: "carrier", position: anchor, velocity: D3(0, 0, 2)))
        try game.reparent("flag", to: "carrier")
        game.step(ticks: 7)
        let points = try XCTUnwrap(game.clothMotion["flag"]?.particles)
        XCTAssertEqual(points[10].point.z, 0, accuracy: 0.0001)
        XCTAssertLessThan(points[19].point.z, -0.05)
        let saved = try game.save()
        var bad = game.entities["flag"]!
        bad.solid = true
        XCTAssertThrowsError(try game.upsert(bad))
        bad.solid = nil
        bad.cloth?.bend = 1.1
        XCTAssertThrowsError(try game.upsert(bad))
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "plane", segments: 96), as: "sheet"))
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "box"), as: "sheet"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        var motion = try XCTUnwrap((json["clothMotion"] as? [String: [String: Any]])?["flag"])
        motion["particles"] = []
        json["clothMotion"] = ["flag": motion]
        XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: json)))
        XCTAssertEqual(saved, try game.save())
        try game.modelShape(ShapeRecipe(kind: "plane", segments: 6), as: "sheet")
        game.step()
        XCTAssertEqual(game.clothMotion["flag"]?.particles.count, 49)
    }

    func testFabricHasTwoSidedSheenAndMaskControl() {
        let n = V3(0, 0, 1), front = normalized(V3(1, 0, 0.3)), back = -front
        let plain = V3(repeating: 0.2)
        func response(_ mask: Float, _ light: V3) -> V3 {
            CharacterLighting(kind: .fabric, mask: mask).response(plain, base: V3(1, 0.2, 0.1),
                normal: n, view: front, light: light, roughness: 0.65)
        }
        XCTAssertEqual(response(0, front), plain)
        XCTAssertGreaterThan(response(1, front).x, plain.x)
        XCTAssertGreaterThan(response(1, back).x, response(1, back).z)
    }
}
