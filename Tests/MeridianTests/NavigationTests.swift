import XCTest
@testable import Meridian

final class NavigationTests: XCTestCase {
    let origin = D3(1e12, 0, -1e12)
    private func stage() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: origin + D3(0, -0.5, 0),
                               scale: V3(30, 1, 30), solid: true, surface: .wood))
        try game.upsert(Entity(id: "walker", position: origin + D3(-5, 0, 0)))
        return game
    }

    func testThinRotatedWallDetourAndDeterministicFollow() throws {
        let game = try stage()
        let end = origin + D3(5, 0, 0)
        try game.upsert(Entity(id: "wall", position: origin + D3(0, 1, 0),
                               scale: V3(0.04, 2, 5), yaw: .pi / 7, solid: true))
        try game.upsert(Entity(id: "trigger", position: origin + D3(0, 1, -4), scale: V3(2, 2, 20), body: Body(kind: .trigger)))
        let path = try game.navigate("walker", to: end, speed: 4)
        XCTAssertGreaterThan(path.points.count, 2)
        XCTAssertGreaterThan(path.distance, 10)
        XCTAssertEqual(path, try game.findPath(from: origin + D3(-5, 0, 0), to: end))
        game.step(ticks: 52)
        let restored = try game.fork()
        for _ in 0..<250 {
            game.step()
            let p = game.entities["walker"]!.position
            XCTAssertNil(CharacterObstacle(game.entities["wall"]!).span(p, 0.309))
        }
        restored.step(ticks: 250)
        XCTAssertEqual(game.routes["walker"]?.status, .arrived)
        XCTAssertLessThan((game.entities["walker"]!.position - end).norm, 0.0021)
        XCTAssertEqual(try game.save(), try restored.save())
    }

    func testBridgeHeadroomStepsUnsupportedGapsAndBudget() throws {
        let game = try stage()
        let start = origin - D3(4, 0, 0), goal = origin + D3(4, 0, 0)
        try game.upsert(Entity(id: "bridge", position: origin + D3(0, 2.3, 0), scale: V3(12, 0.4, 4), solid: true))
        XCTAssertEqual(try game.findPath(from: start, to: goal).points, [start, goal])
        XCTAssertEqual(try game.findPath(from: start + D3(0, 2.5, 0), to: goal + D3(0, 2.5, 0)).points.count, 2)
        try game.upsert(Entity(id: "step", position: origin + D3(0, 0.1, 0), scale: V3(1, 0.2, 1), solid: true))
        XCTAssertEqual(try game.findPath(from: start, to: goal).points.count, 2)
        try game.upsert(Entity(id: "beam", position: origin + D3(0, 2, 0), scale: V3(1, 0.2, 1), solid: true))
        XCTAssertGreaterThan(try game.findPath(from: start, to: goal).points.count, 2)
        XCTAssertThrowsError(try game.findPath(from: start, to: goal, maxExpanded: 1)) {
            XCTAssertEqual($0 as? NavigationError, .searchLimit)
        }
        XCTAssertThrowsError(try game.findPath(from: start, to: goal + D3(100, 0, 0))) {
            XCTAssertEqual($0 as? NavigationError, .noSupport)
        }
        XCTAssertThrowsError(try game.findPath(from: start, to: goal, cellSize: 0))
    }

    func testReplansAfterEditAndUsesFootstepSamples() throws {
        let game = try stage()
        game.register(sound: try AudioClip(sampleRate: 24000, frames: Array(repeating: V2(0.5, 0.5), count: 2400)), as: "boots")
        try game.setFootstepSounds(["wood": ["boots"]])
        let end = origin + D3(5, 0, 0)
        let direct = try game.navigate("walker", to: end, speed: 3)
        XCTAssertEqual(direct.points.count, 2)
        game.step(ticks: 22)
        XCTAssertEqual(game.soundEvents.last?.emitter.clip, "boots")
        try game.upsert(Entity(id: "obstacle", position: origin + D3(0, 1, 0), scale: V3(1, 2, 1), solid: true))
        game.step(ticks: 280)
        let route = try XCTUnwrap(game.routes["walker"])
        XCTAssertEqual(route.status, .arrived)
        XCTAssertGreaterThan(route.path.expanded, 0)
        XCTAssertEqual(game.entities["walker"]!.position.x, end.x, accuracy: 0.002)
        game.stopNavigation("walker")
        XCTAssertNil(game.routes["walker"])
    }

    func testSealedRoomAndOpeningInDestructibleWall() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "deck", position: D3(0, -0.5, 0), scale: V3(3, 1, 12), solid: true))
        let start = D3(0, 0, 3), end = D3(0, 0, -3)
        var wall = Entity(id: "wall", position: D3(0, 1.5, 0), scale: V3(5, 3, 0.2), solid: true)
        wall.fracture = Fracture(columns: 8, rows: 6)
        try game.upsert(wall)
        XCTAssertThrowsError(try game.findPath(from: start, to: end)) {
            XCTAssertEqual($0 as? NavigationError, .unreachable)
        }
        _ = try game.damage(at: D3(0, 1, 0), radius: 1.65, energy: 12)
        for id in game.entities.keys where id.contains("rubble") { game.remove(id) }
        XCTAssertEqual(try game.findPath(from: start, to: end).points.count, 2)
    }
}
