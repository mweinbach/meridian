import XCTest
@testable import Meridian

final class WeatherTests: XCTestCase {
    func testWindChangeDoesNotTeleportCloudsAndRestoresTheirPhase() throws {
        let game = Game(terrain: false)
        game.environment.weather = Weather(wind: V3(4, 0, 2))
        game.step(ticks: 3600)
        let offset = game.scene().cloudOffset
        XCTAssertEqual(offset.x, 0.72, accuracy: 0.00001)
        game.environment.weather?.wind = V3(-6, 0, 0)
        XCTAssertEqual(game.scene().cloudOffset, offset)
        game.step()
        XCTAssertEqual(game.scene().cloudOffset.x, offset.x - 0.0003, accuracy: 0.000001)
        let copy = Game()
        try copy.load(game.save())
        game.step(ticks: 60)
        copy.step(ticks: 60)
        XCTAssertEqual(game.scene().climateUniform, copy.scene().climateUniform)
    }

    func testRainMovesWithWindAndRestoresExactlyAtLargeCoordinates() throws {
        let game = Game(terrain: false)
        game.camera.position = D3(1e12, 6, -1e12)
        game.environment.weather = Weather(wind: V3(2, 0, -1), rain: 0.9, wetness: 0.3)
        let first = try XCTUnwrap(game.scene().allDraws.first { $0.material.kind == .rain })
        XCTAssertTrue(first.mesh === game.scene().allDraws.first?.mesh)
        XCTAssertFalse(first.material.kind.castsShadow)
        let start = first.mesh.vertices[0].position
        game.step()
        XCTAssertGreaterThan(game.rainPhase.x, 0)
        XCTAssertLessThan(game.rainPhase.y, 0)
        let next = try XCTUnwrap(game.scene().allDraws.first)
        XCTAssertNotEqual(start, next.mesh.vertices[0].position)
        game.step(ticks: 100)
        let restored = Game()
        try restored.load(game.save())
        game.step(ticks: 5)
        restored.step(ticks: 5)
        XCTAssertEqual(game.scene().allDraws[0].mesh.vertices.map(\.position), restored.scene().allDraws[0].mesh.vertices.map(\.position))
        game.environment.weather?.rain = 0
        XCTAssertTrue(game.scene().allDraws.isEmpty)
    }

    func testShelterAndTriggerHaveDifferentEffectsOnRainAndSound() throws {
        let game = Game(terrain: false)
        game.environment.weather = Weather(wind: V3(3, 0, 1), rain: 1)
        var roof = Entity(id: "roof", position: D3(0, 2, 0), scale: V3(50, 0.2, 50), body: Body(kind: .trigger))
        try game.upsert(roof)
        let outside = try XCTUnwrap(game.scene().allDraws.first { $0.material.kind == .rain })
        XCTAssertTrue(outside.mesh.vertices.contains { $0.position.y < 0 })
        XCTAssertEqual(SoundScene(game).rain, 1)
        roof.body = nil
        roof.solid = true
        try game.upsert(roof)
        let inside = try XCTUnwrap(game.scene().allDraws.first { $0.material.kind == .rain })
        XCTAssertLessThan(inside.mesh.vertices.count, outside.mesh.vertices.count)
        XCTAssertTrue(inside.mesh.vertices.allSatisfy { $0.position.y >= 2.099 })
        XCTAssertLessThan(SoundScene(game).rain, 0.3)
        XCTAssertTrue(game.remove("roof"))
        XCTAssertEqual(game.scene().allDraws[0].mesh.vertices.count, outside.mesh.vertices.count)
    }
}
