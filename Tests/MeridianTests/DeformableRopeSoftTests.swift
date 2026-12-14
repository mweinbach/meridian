import Foundation
import XCTest
@testable import Meridian

final class DeformableRopeSoftTests: XCTestCase {
    private func rope(_ id: String, from a: D3, to b: D3, segments: Int = 20, pins: [DeformablePin]) -> Entity {
        var entity = Entity(id: id, position: a)
        entity.deformable = Deformable(kind: .rope, pins: pins, rope: DeformableRope(points: [.zero, b - a], segments: segments))
        return entity
    }

    func testARopeHoldsABoxAtItsLengthAndTheBoxSwings() throws {
        let game = try deformableStage(floor: false)
        let pivot = D3(0, 3, 0)
        try game.upsert(Entity(id: "box", position: D3(2, 3, 0), scale: V3(0.4, 0.4, 0.4), body: Body(mass: 5)))
        try game.upsert(rope("rope", from: pivot, to: D3(2, 3, 0),
                             pins: [DeformablePin(vertices: [0]), DeformablePin(vertices: [20], to: "box", attach: true)]))
        var farthest = 0.0, lowest = Double.infinity, left = Double.infinity, highest = -Double.infinity
        var longest = 0.0
        for tick in 0..<600 {
            game.step()
            let box = try XCTUnwrap(game.entities["box"])
            farthest = max(farthest, (box.position - pivot).norm)
            lowest = min(lowest, box.position.y)
            left = min(left, box.position.x)
            if tick > 60 { highest = max(highest, box.position.y) }
            longest = max(longest, try XCTUnwrap(game.deformableReport("rope")?.length))
        }
        XCTAssertLessThan(farthest, 2 * 1.01, "the box never gets further than the rope is long")
        XCTAssertLessThan(longest, 2 * 1.03, "and the rope itself hardly stretches")
        XCTAssertLessThan(lowest, 3 - 1.9, "it fell to the bottom of the arc")
        XCTAssertLessThan(left, -1.2, "and swung through to the other side")
        XCTAssertGreaterThan(highest, 3 - 0.8, "it keeps swinging")
        XCTAssertLessThan(highest, 3.02, "without gaining height it never had")
        let report = try XCTUnwrap(game.deformableReport("rope"))
        XCTAssertEqual(report.pinned, 1)
        XCTAssertEqual(report.attached, 1)
        // Without the rope the box would simply have fallen.
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["box"]).position.y, 0.5)
    }

    /// One box hangs weightless, the other falls beside it on a rope. What
    /// the rope takes from one body it gives the other, so together they
    /// gain exactly the momentum gravity gives the falling one.
    func testARopeBetweenTwoBodiesPullsOnBothAndKeepsTheirMomentum() throws {
        let game = try deformableStage(floor: false)
        try game.upsert(Entity(id: "float", position: D3(0, 3, 0), scale: V3(0.4, 0.4, 0.4), body: Body(mass: 4, gravity: 0)))
        try game.upsert(Entity(id: "weight", position: D3(1.5, 3, 0), scale: V3(0.4, 0.4, 0.4), body: Body(mass: 4)))
        try game.upsert(rope("tow", from: D3(0, 3, 0), to: D3(1.5, 3, 0), segments: 15, pins: [
            DeformablePin(vertices: [0], to: "float", attach: true), DeformablePin(vertices: [15], to: "weight", attach: true)]))
        var farthest = 0.0
        for _ in 0..<90 {
            game.step()
            let a = try XCTUnwrap(game.entities["float"]), b = try XCTUnwrap(game.entities["weight"])
            farthest = max(farthest, (a.position - b.position).norm)
        }
        let a = try XCTUnwrap(game.entities["float"]), b = try XCTUnwrap(game.entities["weight"])
        XCTAssertLessThan(farthest, 1.5 * 1.01)
        XCTAssertLessThan(a.position.y, 3 - 1, "the falling box dragged the weightless one down")
        XCTAssertGreaterThan(b.position.y, 3 - 0.5 * 9.80665 * 1.5 * 1.5 + 2, "which held it back")
        XCTAssertEqual(a.velocity.y + b.velocity.y, -9.80665 * 1.5, accuracy: 1e-6)
        XCTAssertEqual(a.velocity.x + b.velocity.x, 0, accuracy: 1e-6)
    }

    func testASlackRopeHangsBetweenItsEndsAndLiesOnTheFloor() throws {
        let game = try deformableStage()
        var cable = rope("cable", from: D3(-1, 2, 0), to: D3(1, 2, 0), segments: 30,
                         pins: [DeformablePin(vertices: [0]), DeformablePin(vertices: [30])])
        cable.deformable?.rope?.length = 3
        try game.upsert(cable)
        let start = try XCTUnwrap(game.deformableReport("cable"))
        XCTAssertEqual(try XCTUnwrap(start.length), 3, accuracy: 0.01, "it starts already hanging at its length")
        XCTAssertLessThan(start.low.y, 1.2)
        game.step(ticks: 180)
        let hung = try XCTUnwrap(game.deformableReport("cable"))
        XCTAssertEqual(try XCTUnwrap(hung.length), 3, accuracy: 0.03)
        XCTAssertEqual(hung.low.y, start.low.y, accuracy: 0.08, "the sag it started in is the sag it keeps")
        // Let go of both ends: it falls and lies on the floor at its radius.
        var loose = try XCTUnwrap(game.entities["cable"])
        loose.deformable?.pins = nil
        try game.upsert(loose)
        game.step(ticks: 150)
        let lying = try XCTUnwrap(game.deformableReport("cable"))
        XCTAssertEqual(lying.low.y, 0.02, accuracy: 0.01)
        XCTAssertLessThan(lying.high.y, 0.1)
    }

    func testASoftCubeDroppedOnTheFloorRecoversItsVolumeAndSleeps() throws {
        let game = try deformableStage()
        var jelly = Entity(id: "jelly", position: D3(0, 2, 0), yaw: 0.4, pitch: 0.3)
        jelly.deformable = Deformable(kind: .soft)
        try game.upsert(jelly)
        XCTAssertEqual(try XCTUnwrap(game.deformableReport("jelly")).particles, 8, "the cube's 24 vertices weld to its 8 corners")
        var smallest = Double.infinity, lowest = Double.infinity
        for _ in 0..<300 {
            game.step()
            let report = try XCTUnwrap(game.deformableReport("jelly"))
            smallest = min(smallest, try XCTUnwrap(report.volume))
            lowest = min(lowest, report.low.y)
        }
        let report = try XCTUnwrap(game.deformableReport("jelly"))
        XCTAssertGreaterThan(smallest, 0.9)
        XCTAssertGreaterThan(lowest, 0.004)
        XCTAssertEqual(try XCTUnwrap(report.volume), 1, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(report.restVolume), 1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(report.area), 6, accuracy: 0.1)
        XCTAssertLessThan(report.maxStrain, 0.02, "its edges are their own length again")
        XCTAssertEqual(report.low.y, 0.01, accuracy: 0.005, "it landed on a corner and fell flat on a face")
        XCTAssertEqual(report.high.y, 1.01, accuracy: 0.02)
        XCTAssertTrue(report.atRest)
    }

    func testASoftBallSquashesWhenItLandsThenRecoversAndSleeps() throws {
        let game = try deformableStage()
        var jelly = Entity(id: "jelly", mesh: "sphere", position: D3(0, 2.5, 0))
        jelly.deformable = Deformable(kind: .soft)
        try game.upsert(jelly)
        let rest = try XCTUnwrap(game.deformableReport("jelly"))
        let height = rest.high.y - rest.low.y
        var flattest = Double.infinity, smallest = Double.infinity, lowest = Double.infinity
        for _ in 0..<300 {
            game.step()
            let report = try XCTUnwrap(game.deformableReport("jelly"))
            flattest = min(flattest, report.high.y - report.low.y)
            smallest = min(smallest, try XCTUnwrap(report.volume))
            lowest = min(lowest, report.low.y)
        }
        let report = try XCTUnwrap(game.deformableReport("jelly")), volume = try XCTUnwrap(report.restVolume)
        XCTAssertLessThan(flattest, height * 0.93, "it squashed when it landed")
        XCTAssertGreaterThan(smallest, volume * 0.95, "but kept its volume while it did")
        XCTAssertGreaterThan(lowest, 0.004, "and stayed above the floor")
        XCTAssertEqual(try XCTUnwrap(report.volume), volume, accuracy: volume * 0.01)
        XCTAssertEqual(report.high.y - report.low.y, height, accuracy: height * 0.05, "it sags a little under its own weight")
        XCTAssertLessThan(abs(report.center.x) + abs(report.center.z), 0.05, "and has not rolled away")
        XCTAssertTrue(report.atRest)
    }

    /// A soft block lands on a box that hangs weightless: the box is driven down.
    func testADeformablePushesTheBodyItLandsOn() throws {
        let game = try deformableStage(floor: false)
        try game.upsert(Entity(id: "tray", position: D3(0, 1, 0), scale: V3(2, 0.2, 2), body: Body(mass: 3, gravity: 0)))
        var block = Entity(id: "block", position: D3(0, 2, 0))
        block.deformable = Deformable(kind: .soft, density: 20)
        try game.upsert(block)
        game.step(ticks: 10)
        XCTAssertEqual(try XCTUnwrap(game.entities["tray"]).position.y, 1, accuracy: 1e-9, "nothing has touched it yet")
        game.step(ticks: 50)
        let tray = try XCTUnwrap(game.entities["tray"])
        XCTAssertLessThan(tray.velocity.y, -0.5)
        XCTAssertLessThan(tray.position.y, 0.8)
        // The block rides it down instead of passing through.
        XCTAssertGreaterThan(try XCTUnwrap(game.deformableReport("block")).low.y, tray.position.y + 0.1)
    }

    func testADeformableAtRestSleepsAndWakesWhenSomethingArrives() throws {
        let game = try deformableStage()
        var jelly = Entity(id: "jelly", position: D3(0, 0.6, 0))
        jelly.deformable = Deformable(kind: .soft)
        try game.upsert(jelly)
        game.step(ticks: 200)
        XCTAssertTrue(try XCTUnwrap(game.deformableReport("jelly")).atRest)
        let asleep = try XCTUnwrap(game.deformables.states["jelly"])
        game.step(ticks: 30)
        XCTAssertEqual(game.deformables.states["jelly"], asleep, "asleep, it is not stepped")
        // A slab dropped on it wakes it, presses it down, and is held up by it.
        try game.upsert(Entity(id: "slab", position: D3(0, 1.6, 0), scale: V3(1.6, 0.3, 1.6), body: Body(mass: 600)))
        var woke = false, dented = Double.infinity
        for _ in 0..<90 {
            game.step()
            let report = try XCTUnwrap(game.deformableReport("jelly"))
            woke = woke || !report.atRest
            dented = min(dented, report.high.y)
        }
        XCTAssertTrue(woke)
        XCTAssertLessThan(dented, 0.99)
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["slab"]).position.y, 0.9, "the slab rests on the jelly, not the floor")
    }
}
