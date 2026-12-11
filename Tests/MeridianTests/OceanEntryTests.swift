import XCTest
@testable import Meridian

final class OceanEntryTests: XCTestCase {
    private func walk(_ y: Double, spray: Float? = 1, height: Float = 0) throws -> Game {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: height, spray: spray, windSpeed: 6)
        try game.upsert(Entity(id: "Pier", position: D3(0, y - 0.25, 0), scale: V3(8, 0.5, 28),
                               solid: true, surface: .wood))
        game.setView(.thirdPerson, at: D3(0, y, 0))
        return game
    }

    func testWetFootPlantsReleaseOnTheActualSideWithoutChangingTheWalk() throws {
        let game = try walk(-0.11), dry = try walk(0.52, height: 0.22)
        let disabled = try walk(-0.11, spray: nil)
        let input = Input(move: V3(0, 0, 2.4))
        var sides = Set<Bool>()
        for _ in 0..<110 {
            for state in [game, dry, disabled] { state.step(input) }
            XCTAssertEqual(game.player, disabled.player)
            XCTAssertTrue(dry.oceanSpray.isEmpty)
            XCTAssertTrue(disabled.oceanSpray.isEmpty)
            if let foot = game.lastFootfall, foot.tick == game.tick {
                let splash = try XCTUnwrap(game.oceanSpray.last)
                XCTAssertEqual(splash.tick, game.tick)
                XCTAssertEqual(splash.point, D3(foot.point.x, 0, foot.point.z))
                XCTAssertEqual(splash.outward.x < 0, foot.left)
                XCTAssertTrue(splash.valid(at: game.tick))
                sides.insert(foot.left)
            }
        }
        XCTAssertEqual(sides, [true, false])
        game.step(ticks: HullSplash.lifetime + 1)
        XCTAssertTrue(game.oceanSpray.isEmpty)
    }

    func testPlayerEntryPrecedesSwimmingAndDoesNotFireAgainAtChestDepth() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0.35, spray: 0.8, windSpeed: 7)
        game.setView(.thirdPerson, at: D3(0, 1.32, 0))
        let input = Input(move: V3(0, 0, 1.1))
        var ticks = Set<Int>()
        for _ in 0..<80 {
            let old = try XCTUnwrap(game.player)
            game.step(input)
            let player = try XCTUnwrap(game.player)
            let new = game.oceanSpray.filter { $0.tick == game.tick }
            if let splash = new.first {
                XCTAssertFalse(player.swimming)
                XCTAssertEqual(new.count, 6)
                XCTAssertGreaterThanOrEqual(old.feet.y, splash.point.y)
                XCTAssertLessThanOrEqual(player.feet.y, splash.point.y)
                XCTAssertGreaterThan(splash.speed, 1)
                XCTAssertNotEqual(splash.point.y, 0)
                ticks.insert(game.tick)
            }
        }
        XCTAssertEqual(ticks.count, 1)
        XCTAssertTrue(game.player?.swimming == true)
    }

    func testSweptStoneEnteringBetweenFramesAndFastExit() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, spray: 1)
        game.environment.weather = Weather(wind: V3(1.2, 0, 0))
        let drop = Entity(id: "Stone", position: D3(0, 0.19, 0), scale: V3(repeating: 0.12),
                          velocity: D3(3, -27, 0), body: Body(gravity: 0, shape: .sphere), surface: .stone)
        try game.upsert(drop)
        var leaving = drop
        leaving.id = "Rising"
        leaving.position = D3(1, -0.19, 0)
        leaving.velocity.y = 27
        try game.upsert(leaving)
        game.step()
        XCTAssertEqual(game.oceanSpray.count, 3)
        for shot in game.oceanSpray {
            XCTAssertEqual(shot.plunge, true)
            XCTAssertEqual(shot.point.x, 3 * (0.19 - 0.06) / 27, accuracy: 1e-6)
            XCTAssertEqual(shot.point.y, 0)
            XCTAssertEqual(shot.wind.x, 1.2, accuracy: 1e-6)
            XCTAssertTrue(shot.valid(at: game.tick))
        }
        XCTAssertLessThan(try XCTUnwrap(game.entities["Stone"]).position.y, -0.06)
        game.step(ticks: 5)
        XCTAssertEqual(game.oceanSpray.count, 3)
    }

    func testTouchingAtATickBoundaryCountsOnlyWhenTheStoneSubmerges() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, spray: 1)
        let stone = Entity(id: "Stone", position: D3(0, 0.125, 0), scale: V3(repeating: 0.25),
                           velocity: D3(0, -2, 0), body: Body(gravity: 0, shape: .sphere))
        try game.upsert(stone)
        game.step(ticks: 8)
        XCTAssertFalse(game.oceanSpray.isEmpty)
        XCTAssertEqual(Set(game.oceanSpray.map(\.tick)), [1])
    }

    func testTiltedBoxHitsItsLowestCornerAndDescendsWithoutRepeatedSplashes() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, spray: 1)
        let box = Entity(id: "Crate", position: D3(0, 0.51, 0), scale: V3(1, 0.35, 0.62),
                         velocity: D3(0, -4.8, 0), roll: 0.62, body: Body(gravity: 0))
        try game.upsert(box)
        game.step(ticks: 10)
        XCTAssertEqual(game.oceanSpray.count, 6)
        let shot = try XCTUnwrap(game.oceanSpray.first)
        XCTAssertLessThan(shot.point.x, -0.2)
        XCTAssertEqual(shot.point.y, 0)
    }

    func testMaterialControlsEntryEnergyAndTriggerVolumesDoNotSplash() throws {
        func speed(_ surface: FootstepSurface, kind: Body.Kind = .dynamic) throws -> Float {
            let game = Game(terrain: false)
            game.environment.ocean = Ocean(height: 0, spray: 1)
            let drop = Entity(id: "Drop", position: D3(0, 0.14, 0), scale: V3(repeating: 0.2),
                              velocity: D3(0, -5, 0), body: Body(kind: kind, gravity: 0), surface: surface)
            try game.upsert(drop)
            game.step()
            return game.oceanSpray.map(\.speed).max() ?? 0
        }
        let rock = try speed(.stone), wood = try speed(.wood), rubber = try speed(.rubber)
        XCTAssertGreaterThan(rock, wood)
        XCTAssertGreaterThan(wood, rubber)
        XCTAssertGreaterThan(rubber, 0)
        XCTAssertEqual(try speed(.water), 0)
        XCTAssertEqual(try speed(.stone, kind: .trigger), 0)
    }

    func testSprayRespectsAHighSpeedStoneAndKeepsTheHistoryBounded() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(height: 0, spray: 1)
        for i in 0..<24 {
            let stone = Entity(id: "Stone \(i)", position: D3(Double(i), 0.15, 0), scale: V3(repeating: 0.24),
                               velocity: D3(0, -5, 0), body: Body(gravity: 0))
            try game.upsert(stone)
        }
        game.step()
        XCTAssertEqual(game.oceanSpray.count, HullSplash.capacity)
        XCTAssertTrue(game.oceanSpray.allSatisfy { $0.valid(at: game.tick) })
        let restored = Game(terrain: false)
        try restored.load(game.save())
        XCTAssertEqual(restored.oceanSpray, game.oceanSpray)
        XCTAssertTrue(restored.oceanSpray.allSatisfy { $0.plunge == true })
    }

    func testFootPlantsSurviveForkAndReplay() throws {
        let original = try walk(-0.18, height: 0.06)
        try original.playReplay(GameReplay(duration: 90, keys: [.init(tick: 0, move: V3(0, 0, 2.4))]))
        original.step(ticks: 4)
        XCTAssertFalse(original.oceanSpray.isEmpty)
        let copy = try original.fork(), restored = Game(terrain: false)
        try restored.load(original.save())
        for _ in 0..<70 {
            original.step()
            copy.step()
            restored.step()
            XCTAssertEqual(original.oceanSpray, copy.oceanSpray)
            XCTAssertEqual(original.oceanSpray, restored.oceanSpray)
            XCTAssertEqual(original.player, restored.player)
        }
    }
}
