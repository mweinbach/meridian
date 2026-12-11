import XCTest
@testable import Meridian

final class PhysicsRestTests: XCTestCase {
    func testWalkerCanNudgeDynamicPropsButCannotPullOrMoveHeavyPropsAsFar() throws {
        func travel(mass: Float, input: Float) throws -> Double {
            let game = Game(terrain: false)
            try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
            try game.upsert(Entity(id: "crate", position: D3(0, 0.5, -0.82),
                                   body: Body(mass: mass, restitution: 0, friction: 0.55)))
            game.setView(.firstPerson, at: .zero)
            game.step(ticks: 60)
            game.step(Input(move: V3(0, 0, input)), ticks: 16)
            let crate = game.entities["crate"]!
            XCTAssertLessThanOrEqual(-game.player!.feet.z + 0.3, -crate.position.z - 0.46)
            return -crate.position.z - 0.82
        }
        XCTAssertGreaterThan(try travel(mass: 10, input: 5), 0.4)
        XCTAssertLessThan(try travel(mass: 10000, input: 5), 0.01)
        XCTAssertEqual(try travel(mass: 10, input: -5), 0, accuracy: 0.0001)
    }

    private func scene() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "base", position: D3(0, -0.5, 0), scale: V3(50, 1, 30), solid: true))
        for i in 0..<2 {
            try game.upsert(Entity(id: "stack\(i)", position: D3(0, Double(i) + 0.5, 0), body: Body(restitution: 0)))
        }
        try game.upsert(Entity(id: "distant", position: D3(0, 0.5, 7), body: Body()))
        try game.upsert(Entity(id: "rolling", mesh: "sphere", position: D3(-17, 0.55, 0),
                               scale: V3(repeating: 0.5), velocity: D3(30, 0, 0),
                               body: Body(mass: 2, gravity: 0, shape: .sphere)))
        return game
    }

    func testContactIslandWakesOnTheImpactTickAndPreservesUnrelatedSupport() throws {
        let game = try scene()
        game.step(ticks: 31)
        XCTAssertEqual(game.sleepingBodyCount, 3)
        let support = try XCTUnwrap(game.contacts.first { $0.a == "base" && $0.b == "stack0" })
        XCTAssertEqual(Double(support.impulse), 2 * 9.80665 * Game.timeStep, accuracy: 0.003)
        let other = game.entities["distant"]
        for _ in 0..<6 {
            game.step()
            if game.contacts.contains(where: { $0.a == "rolling" && $0.b == "stack0" }) {
                XCTAssertGreaterThan(game.entities["stack0"]!.velocity.x, 5)
                XCTAssertEqual(game.sleepingBodyCount, 1)
                XCTAssertTrue(game.physicsRest.sleeping("distant"))
                XCTAssertEqual(game.entities["distant"], other)
                return
            }
        }
        XCTFail("No contact between moving sphere and sleeping stack")
    }

    func testSaveAcrossSettlingBoundaryAndWakeOnRemovedSupport() throws {
        let game = try scene()
        game.step(ticks: 22)
        let copy = Game()
        try copy.load(game.save())
        game.step(ticks: 8)
        copy.step(ticks: 8)
        XCTAssertEqual(game.sleepingBodyCount, 3)
        XCTAssertEqual(try copy.save(), try game.save())
        let after = Game()
        try after.load(game.save())
        XCTAssertEqual(after.sleepingBodyCount, 3)
        game.step(ticks: 12)
        after.step(ticks: 12)
        XCTAssertEqual(try after.save(), try game.save())
        XCTAssertTrue(copy.remove("base"))
        XCTAssertEqual(copy.sleepingBodyCount, 0)
        copy.step(ticks: 4)
        XCTAssertLessThan(copy.entities["distant"]!.position.y, 0.48)
    }

    func testSlowFreeMotionAndSlidingDoNotFreeze() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "ground", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(Entity(id: "drift", position: D3(2, 3, 0), velocity: D3(0.001, 0, 0), body: Body(gravity: 0)))
        try game.upsert(Entity(id: "slide", position: D3(0, 0.5, 0), velocity: D3(0.03, 0, 0),
                               body: Body(restitution: 0, friction: 0)))
        game.step(ticks: 120)
        XCTAssertEqual(game.sleepingBodyCount, 0)
        XCTAssertEqual(game.entities["drift"]!.position.x, 2.002, accuracy: 0.000001)
        XCTAssertEqual(game.entities["slide"]!.position.x, 0.06, accuracy: 0.0001)
    }

    func testMalformedContactCacheCannotReplaceActiveWorld() throws {
        let game = try scene()
        game.step(ticks: 30)
        let before = try game.save()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: before) as? [String: Any])
        var rest = try XCTUnwrap(json["physicsRest"] as? [String: Any])
        rest["contacts"] = []
        json["physicsRest"] = rest
        XCTAssertThrowsError(try game.load(JSONSerialization.data(withJSONObject: json)))
        XCTAssertEqual(try game.save(), before)
    }
}
