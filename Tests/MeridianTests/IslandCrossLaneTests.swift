import Foundation
import XCTest
@testable import Meridian

/// Island sleep against what other parts of the engine hang on rigid bodies:
/// ropes and cloth that push on them, and a ragdoll that carries a bound surface.
final class IslandCrossLaneTests: XCTestCase {
    private func rope(_ id: String, from a: D3, to b: D3, length: Double? = nil, pins: [DeformablePin]) -> Entity {
        var entity = Entity(id: id, position: a)
        entity.deformable = Deformable(kind: .rope, pins: pins,
                                       rope: DeformableRope(points: [.zero, b - a], segments: 20, length: length))
        return entity
    }

    /// A box at rest on the floor, tied by a slack rope to a post. When the
    /// post is carried away the rope goes taut and must drag the box with it,
    /// asleep or not.
    func testARopeDragsABoxThatHasComeToRest() throws {
        let game = try deformableStage()
        try game.upsert(Entity(id: "post", position: D3(0, 0.6, 0), scale: V3(0.2, 0.2, 0.2), body: Body(kind: .kinematic)))
        try game.upsert(Entity(id: "box", position: D3(1.5, 0.2, 0), scale: V3(0.4, 0.4, 0.4), body: Body(mass: 2)))
        try game.upsert(rope("rope", from: D3(0, 0.6, 0), to: D3(1.5, 0.3, 0), length: 2.2,
                             pins: [DeformablePin(vertices: [0], to: "post"), DeformablePin(vertices: [20], to: "box", attach: true)]))
        var slept = false
        for _ in 0..<900 where !slept {
            game.step()
            slept = game.bodyIsland(of: "box")?.sleeping == true
        }
        let rested = try XCTUnwrap(game.entities["box"]).position
        XCTAssertLessThan(abs(rested.y - 0.2), 0.02, "the box is on the floor")
        XCTAssertLessThan(abs(rested.x - 1.5), 0.3, "a slack rope did not pull it far")

        for _ in 0..<150 {
            var post = try XCTUnwrap(game.entities["post"])
            post.position.x -= 0.02
            try game.upsert(post)
            game.step()
        }
        game.step(ticks: 60)
        let dragged = try XCTUnwrap(game.entities["box"]).position
        XCTAssertLessThan(dragged.x, rested.x - 1.5, "the rope pulled the box after the post (slept first: \(slept))")
        let report = try XCTUnwrap(game.deformableReport("rope"))
        XCTAssertLessThan(try XCTUnwrap(report.length), 2.2 * 1.05, "and did it without stretching")
    }

    /// A pile that sleeps, a crate swinging on a rope and a cloth lying on a
    /// loose box, saved half way: the loaded scene and a fork carry on to the
    /// same bytes as the game that kept running.
    func testSleepingIslandsAndDeformablesSurviveSaveLoadAndFork() throws {
        func stage() throws -> Game {
            let game = try deformableStage()
            for n in 0..<4 {
                try game.upsert(Entity(id: "pile\(n)", position: D3(-3, 0.25 + 0.5 * Double(n), 0), scale: V3(0.5, 0.5, 0.5),
                                       body: Body(mass: 1)))
            }
            try game.upsert(Entity(id: "crate", position: D3(1.5, 3, 0), scale: V3(0.4, 0.4, 0.4), body: Body(mass: 5)))
            try game.upsert(rope("line", from: D3(0, 3, 0), to: D3(1.5, 3, 0),
                                 pins: [DeformablePin(vertices: [0]), DeformablePin(vertices: [20], to: "crate", attach: true)]))
            try game.upsert(Entity(id: "stool", position: D3(4, 0.3, 0), scale: V3(0.6, 0.6, 0.6), body: Body(mass: 0.5)))
            try addCloth(game, "cover", cells: 10, at: D3(4, 1, 0), size: 1.6)
            return game
        }
        let game = try stage()
        game.step(ticks: 240)
        XCTAssertEqual(game.bodyIsland(of: "pile0")?.bodies.count, 4)
        XCTAssertEqual(game.bodyIsland(of: "pile0")?.sleeping, true, "the pile is asleep while the crate still swings")
        XCTAssertEqual(game.bodyIsland(of: "crate")?.sleeping, false)
        let midpoint = try game.save()

        let loaded = try stage()
        try loaded.load(midpoint)
        XCTAssertEqual(try loaded.save(), midpoint)
        let forked = try game.fork()
        game.step(ticks: 180)
        loaded.step(ticks: 180)
        forked.step(ticks: 180)
        let end = try game.save()
        XCTAssertEqual(try forked.save(), end, "a fork continues identically")
        XCTAssertEqual(try loaded.save(), end, "so does a loaded save")

        let again = try stage()
        again.physicsThreads = 4
        again.step(ticks: 420)
        XCTAssertEqual(try again.save(), end, "and the thread count changes nothing")
    }

    /// A ragdoll on a shape bound to an authored skeleton falls, comes to
    /// rest and sleeps. Asleep, the surface it carries stays exactly where it
    /// is; turning the ragdoll's weight back wakes it.
    func testASleepingRagdollHoldsItsBoundSurfaceStillAndWakes() throws {
        let game = try RigFixture.game()
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try game.upsert(Entity(id: "hero", mesh: "arm", position: D3(0, 1, 0)))
        let limbs = RagdollDescription(bones: [.init("upper"), .init("lower", kind: .hinge, axis: D3(1, 0, 0), range: [-2, 2])], mass: 8)
        try game.buildRagdoll("hero", limbs)
        try game.updateRagdoll("hero") { $0.weight = 1 }
        var slept: Int?
        for tick in 0..<1200 where slept == nil {
            game.step()
            if game.bodyIsland(of: "hero.upper")?.sleeping == true { slept = tick }
        }
        XCTAssertNotNil(slept, "a jointed ragdoll lying on the floor goes to sleep")
        let resting = try RigFixture.posed(game).map(\.position)
        game.step(ticks: 120)
        XCTAssertEqual(try RigFixture.posed(game).map(\.position), resting, "asleep, the surface does not move at all")
        XCTAssertLessThan(game.jointError.linear, 0.01)

        try game.applyImpulse(D3(0, 40, 0), to: "hero.upper")
        game.step(ticks: 10)
        XCTAssertEqual(game.bodyIsland(of: "hero.upper")?.sleeping, false, "a kick wakes it")
        XCTAssertNotEqual(try RigFixture.posed(game).map(\.position), resting)
    }
}
