import Foundation
import XCTest
@testable import Meridian

/// What a deformable and a dynamic body do to each other where they touch.
final class DeformableCouplingTests: XCTestCase {
    /// Mass times velocity, summed over a deformable's particles.
    private func momentum(_ game: Game, _ id: String) throws -> D3 {
        let world = try XCTUnwrap(game.presentedEntity(id)), settings = try XCTUnwrap(world.deformable)
        let rig = try XCTUnwrap(game.deformableRig(world, settings))
        let state = try XCTUnwrap(game.deformables.states[id])
        return zip(state.velocities, rig.inverseMass).reduce(D3.zero) { $0 + $1.0 / $1.1 }
    }

    /// With no gravity, no air and nothing else to touch, a puck that runs
    /// into a soft block gives it momentum and keeps the rest: none is made.
    func testABodyThatHitsASoftBlockSharesItsMomentumAndMakesNone() throws {
        let game = try deformableStage(floor: false)
        var block = Entity(id: "block", position: D3(0, 0, 0))
        block.deformable = Deformable(kind: .soft, density: 20, damping: 0, gravity: 0, windResponse: 0)
        try game.upsert(block)
        // Wide enough to meet the block's corners: only particles collide.
        var puck = Entity(id: "puck", position: D3(0, 1.2, 0), scale: V3(1.4, 0.4, 1.4), body: Body(mass: 5, gravity: 0))
        puck.velocity = D3(0, -3, 0)
        try game.upsert(puck)
        var highest = -Double.infinity
        for tick in 0..<90 {
            game.step()
            let now = try XCTUnwrap(game.entities["puck"]).velocity
            let total = try momentum(game, "block") + now * 5
            XCTAssertEqual(total.y, -15, accuracy: 1e-6, "tick \(tick)")
            XCTAssertEqual(total.x, 0, accuracy: 1e-6)
            XCTAssertEqual(total.z, 0, accuracy: 1e-6)
            highest = max(highest, now.y)
        }
        let after = try XCTUnwrap(game.entities["puck"])
        XCTAssertGreaterThan(after.velocity.y, -2.5, "the block slowed it")
        XCTAssertLessThan(highest, 0.5, "and did not throw it back")
        XCTAssertLessThan(try momentum(game, "block").y, -5, "the block took what the puck lost")
        XCTAssertGreaterThan(after.position.y, try XCTUnwrap(game.deformableReport("block")).center.y, "it did not pass through")
    }

    /// A slab a twentieth of a soft block's weight lands on it. The block is
    /// much the heavier, so the slab is stopped where it lands: it is not
    /// thrown back up, and then it lies still instead of rattling or
    /// wandering off.
    func testALightSlabLandsOnAHeavySoftBlockAndLiesStill() throws {
        let game = try deformableStage()
        var jelly = Entity(id: "jelly", position: D3(0, 0.6, 0))
        jelly.deformable = Deformable(kind: .soft)
        try game.upsert(jelly)
        game.step(ticks: 120)
        try game.upsert(Entity(id: "slab", position: D3(0, 1.6, 0), scale: V3(1.6, 0.3, 1.6), body: Body(mass: 50)))
        var fastestUp = 0.0
        for _ in 0..<240 {
            game.step()
            fastestUp = max(fastestUp, try XCTUnwrap(game.entities["slab"]).velocity.y)
        }
        XCTAssertLessThan(fastestUp, 1.5, "it came down at 3 m/s and was not thrown back")
        let landed = try XCTUnwrap(game.entities["slab"])
        var low = landed.position, high = low
        for _ in 0..<120 {
            game.step()
            let slab = try XCTUnwrap(game.entities["slab"])
            low = pointwiseMin(low, slab.position)
            high = pointwiseMax(high, slab.position)
            XCTAssertLessThan(D3(slab.body?.angularVelocity ?? .zero).norm, 0.01)
        }
        XCTAssertGreaterThan(low.y, 1.1, "on the block, not through it")
        XCTAssertLessThan((high - low).norm, 0.002, "two seconds without moving two millimetres")
        XCTAssertLessThan(D3(landed.position.x, 0, landed.position.z).norm, 0.03, "where it was dropped")
    }

    /// A slack rope strung between two posts starts with its particles an
    /// even step apart along the curve it hangs in, so no link starts stretched.
    func testAHangingRopeStartsWithoutStrain() throws {
        let game = try deformableStage(floor: false)
        var cable = Entity(id: "cable", position: D3(0, 2, 0))
        cable.deformable = Deformable(kind: .rope, pins: [DeformablePin(vertices: [0]), DeformablePin(vertices: [30])],
                                      rope: DeformableRope(points: [D3(-1.5, 2, 0), D3(1.5, 2, 0)], segments: 30, length: 3.6))
        try game.upsert(cable)
        let start = try XCTUnwrap(game.deformableReport("cable"))
        XCTAssertLessThan(start.maxStrain, 0.005)
        XCTAssertEqual(try XCTUnwrap(start.length), 3.6, accuracy: 0.01)
    }
}
