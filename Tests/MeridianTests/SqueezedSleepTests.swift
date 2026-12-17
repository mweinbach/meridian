import XCTest
@testable import Meridian

/// A body held between two others with nothing under it is as much at rest
/// as one that stands on something, and may sleep.
final class SqueezedSleepTests: XCTestCase {
    /// A ball in a groove between two walls that lean five degrees apart.
    /// Each pushes it almost level, eleven times harder than it weighs, and
    /// neither counts as ground: a wall that steep bears nothing by itself.
    static func scene(without: Set<PhysicsChange> = []) throws -> Game {
        let game = Game(terrain: false)
        game.physicsWorld.changes = PhysicsChanges(without: without)
        let lean = 5 * Double.pi / 180, radius = 0.25
        for (name, side) in [("left", 1.0), ("right", -1.0)] {
            // The face that looks into the groove passes through the origin.
            let normal = D3(side * cos(lean), sin(lean), 0), along = D3(-side * sin(lean), cos(lean), 0)
            var wall = Entity(id: name, position: along * 2 - normal * 0.5, scale: V3(1, 6, 4), solid: true)
            wall.rotation = Quaternion(axis: D3(0, 0, 1), angle: side * lean)
            try game.upsert(wall)
        }
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(0, radius / sin(lean) + 0.002, 0),
                               scale: V3(repeating: Float(2 * radius)), body: Body(mass: 2, restitution: 0, shape: .sphere)))
        return game
    }

    func testABallWedgedBetweenTwoWallsSleeps() throws {
        let game = try Self.scene()
        let start = game.entities["ball"]!.position
        var asleep: Int?
        for tick in 1...300 where asleep == nil {
            game.step()
            if game.bodyReport("ball")?.sleeping == true { asleep = tick }
        }
        XCTAssertNotNil(asleep, "the wedged ball never slept")
        XCTAssertLessThan((game.entities["ball"]!.position - start).norm, 0.01, "the ball was not held")
        XCTAssertEqual(game.contacts.filter { $0.impulse > 0 }.count, 2)
        for contact in game.contacts { XCTAssertLessThan(abs(contact.normal.y), 0.12, "a wall this steep is not ground") }
    }

    func testLeavingTheChangeOutKeepsTheWedgedBallAwake() throws {
        // `wedged` would bear it as well: its walls lift it by friction.
        let game = try Self.scene(without: [.squeezed, .wedged])
        game.step(ticks: 300)
        XCTAssertEqual(game.bodyReport("ball")?.sleeping, false)
        XCTAssertLessThan(game.entities["ball"]!.velocity.norm, 1e-3, "it is awake though it does not move")
    }

    func testAFallingBodyBetweenTwoOthersDoesNotSleep() throws {
        // Brushed on both sides by walls it only touches: no load, so not held.
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "left", position: D3(-0.76, 50, 0), scale: V3(1, 120, 4), solid: true))
        try game.upsert(Entity(id: "right", position: D3(0.76, 50, 0), scale: V3(1, 120, 4), solid: true))
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(0, 100, 0), scale: V3(repeating: 0.5),
                               body: Body(mass: 2, restitution: 0, shape: .sphere)))
        game.step(ticks: 90)
        XCTAssertEqual(game.bodyReport("ball")?.sleeping, false)
        XCTAssertLessThan(game.entities["ball"]!.velocity.y, -5)
    }
}
