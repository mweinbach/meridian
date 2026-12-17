import XCTest
@testable import Meridian

final class ColliderQueryTests: XCTestCase {
    func testVisibleSphereMatchesThePhysicsAndPickingRadii() throws {
        let game = Game(terrain: false)
        var ball = Entity(id: "ball", mesh: "sphere", position: D3(0, 0, -4), scale: V3(3, 2, 4),
                          body: Body(kind: .kinematic, shape: .sphere))
        try game.upsert(ball)
        let hit = try XCTUnwrap(game.castSegment(from: .zero, to: D3(0, 0, -8)))
        let pick = try XCTUnwrap(game.surfaceHit(uv: V2(repeating: 0.5), aspect: 1))
        XCTAssertEqual(hit.distance, 3, accuracy: 0.0001)
        XCTAssertEqual(Double(pick.distance), hit.distance, accuracy: 0.0001)
        ball.pitch = 0.4
        try game.upsert(ball)
        XCTAssertEqual(game.scene().allDraws[0].radius, 1, accuracy: 0.0001)
        ball.body = nil
        ball.pitch = nil
        try game.upsert(ball)
        XCTAssertEqual(game.scene().allDraws[0].scale, ball.scale)
    }

    func testNearestSurfaceAtLargeCoordinatesTriggerAndInsideOrigin() throws {
        let game = Game(terrain: false)
        let p = D3(1e12, -2, 1e12)
        try game.upsert(Entity(id: "glass", position: p + D3(0, 0, -1), body: Body(kind: .trigger)))
        try game.upsert(Entity(id: "ball", position: p + D3(0, 0, -3),
                               body: Body(kind: .kinematic, shape: .sphere), surface: .metal))
        try game.upsert(Entity(id: "wall", position: p + D3(0, 0, -6), scale: V3(10, 2, 0.5), yaw: .pi / 4, solid: true))
        let end = p - D3(0, 0, 12)
        let sphere = try XCTUnwrap(game.castSegment(from: p, to: end))
        XCTAssertEqual(sphere.id, "ball")
        XCTAssertEqual(sphere.surface, .metal)
        XCTAssertEqual(sphere.distance, 2.5, accuracy: 1e-5)
        XCTAssertEqual(sphere.normal, V3(0, 0, 1))
        XCTAssertEqual(game.castSegment(from: p, to: end, includeTriggers: true)?.id, "glass")
        let wall = try XCTUnwrap(game.castSegment(from: p, to: end, excluding: "ball"))
        XCTAssertEqual(wall.distance, 6 - 0.25 * sqrt(2.0), accuracy: 0.0001)
        XCTAssertEqual(wall.normal.z, sqrtf(0.5), accuracy: 0.0001)
        XCTAssertEqual(game.castSegment(from: p + D3(0, 0, -3), to: end)?.distance, 0)
        XCTAssertNil(game.castSegment(from: p, to: p))
    }

    func testHierarchyIndexTracksEditsMoversAndRemoval() throws {
        let game = Game(terrain: false)
        for i in 1...100 {
            try game.upsert(Entity(id: "wall\(i)", position: D3(Double(i), 0, -3), solid: true))
        }
        var anchor = Entity(id: "pivot", position: D3(0, 0, -2))
        try game.upsert(anchor)
        try game.upsert(Entity(id: "attached", position: .zero, parent: "pivot", solid: true))
        func hit() -> String? { game.castSegment(from: .zero, to: D3(0, 0, -10))?.id }
        XCTAssertEqual(hit(), "attached")
        anchor.position.x = 1
        anchor.velocity.x = -1
        try game.upsert(anchor)
        XCTAssertNil(hit())
        game.step(ticks: 60)
        XCTAssertEqual(hit(), "attached")
        XCTAssertTrue(game.remove("pivot"))
        XCTAssertNil(hit())
        XCTAssertEqual(game.castSegment(from: .zero, to: D3(100, 0, -3))?.id, "wall83")
    }

    func testMovingPlatformCarriesWithoutSpuriousFootstepsAndReleasesOnJump() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "lift", position: D3(0, -0.5, 0), velocity: D3(2, -0.8, 0), spin: .pi / 2))
        try game.upsert(Entity(id: "deck", position: .zero, scale: V3(5, 1, 5), parent: "lift",
                               solid: true, surface: .wood))
        game.setView(.firstPerson, at: D3(1, 0, 0))
        XCTAssertEqual(game.player?.supportID, "deck")
        game.step(ticks: 60)
        var player = try XCTUnwrap(game.player)
        XCTAssertEqual(player.feet.x, 2, accuracy: 0.001)
        XCTAssertEqual(player.feet.z, 1, accuracy: 0.001)
        XCTAssertEqual(player.feet.y, -0.8, accuracy: 0.001)
        XCTAssertEqual(player.supportID, "deck")
        XCTAssertNil(game.lastFootfall)
        let saved = try game.save()
        let copy = Game()
        try copy.load(saved)
        let jump = Input(move: V3(0, 1, 0))
        game.step(jump, ticks: 10)
        copy.step(jump, ticks: 10)
        XCTAssertEqual(game.player, copy.player)
        player = try XCTUnwrap(game.player)
        XCTAssertNil(player.supportID)
        XCTAssertFalse(player.grounded)
        XCTAssertLessThan(player.feet.x, 2.1)
        XCTAssertGreaterThan(player.feet.y, -0.1)
    }

    func testCastUsesFractureOpeningAndRestoresIndexOnLoad() throws {
        let game = Game(terrain: false)
        var wall = Entity(id: "wall", position: D3(0, 0, -3), scale: V3(8, 4, 0.2), solid: true)
        wall.fracture = Fracture(columns: 8, rows: 4)
        try game.upsert(wall)
        let data = try game.save()
        let p = D3(0, 0, -10)
        XCTAssertEqual(game.castSegment(from: .zero, to: p)?.id, "wall")
        _ = try game.damage(at: wall.position, radius: 1.5, energy: 10)
        for id in game.entities.keys where id != "wall" { game.remove(id) }
        XCTAssertNil(game.castSegment(from: .zero, to: p))
        try game.load(data)
        XCTAssertEqual(game.castSegment(from: .zero, to: p)?.id, "wall")
    }
}
