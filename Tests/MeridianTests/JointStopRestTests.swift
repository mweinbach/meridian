import XCTest
@testable import Meridian

/// A limb that lies on a rigid stop lies still, whatever else acts about the
/// same joint, and the stop still holds when the load on it is a whole figure.
final class JointStopRestTests: XCTestCase {
    /// A 40 cm limb hinged at one end to the world, lying level on its stop
    /// under its own weight, with the friction every ragdoll joint has.
    static func limb(friction: Double?, without: Set<PhysicsChange> = []) throws -> Game {
        let game = Game(terrain: false)
        game.physicsWorld.changes = PhysicsChanges(without: without)
        try game.upsert(Entity(id: "limb", position: D3(0.2, 1, 0), scale: V3(0.4, 0.08, 0.08),
                               body: Body(mass: 1.5, restitution: 0)))
        var hinge = try game.joint(.hinge, a: "limb", anchor: D3(0, 1, 0), axis: D3(0, 0, 1))
        hinge.angular[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: 0, upper: 2), friction: friction)
        try game.setBodyJoint(hinge, named: "elbow")
        return game
    }

    /// The largest change of velocity from one tick to the next after the
    /// first second, and the tick the scene fell asleep, or nil.
    static func unrest(_ game: Game, ticks: Int, of ids: [String]) -> (shake: Double, asleep: Int?) {
        var last = [String: D3](), shake = 0.0, asleep: Int?
        for tick in 1...ticks {
            game.step()
            for id in ids {
                let velocity = game.entities[id]!.velocity
                if tick > 60, let before = last[id] { shake = max(shake, (velocity - before).norm) }
                last[id] = velocity
            }
            if asleep == nil, game.physicsSleeping { asleep = tick }
        }
        return (shake, asleep)
    }

    func testALimbOnItsStopLiesStillBesideTheFrictionOfItsJoint() throws {
        for friction in [nil, 0.7] as [Double?] {
            let game = try Self.limb(friction: friction)
            let rest = Self.unrest(game, ticks: 240, of: ["limb"])
            let label = friction == nil ? "no friction" : "friction"
            XCTAssertLessThan(rest.shake, PhysicsRest.steady, "\(label): the limb shakes on its stop")
            XCTAssertNotNil(rest.asleep, "\(label): the limb never slept")
            let tip = game.entities["limb"]!.rotation.rotate(D3(1, 0, 0))
            XCTAssertEqual(atan2(tip.y, tip.x), 0, accuracy: 0.002, "\(label): the limb is not on its stop")
        }
    }

    /// The heap of the `ragdolls` benchmark. Its limbs lie on their stops
    /// across one another, and before each joint's locks answered its other
    /// rows at once they shook there: with friction against spin in force
    /// the heap was still awake after 700 ticks.
    func testAHeapOfFiguresFallsAsleep() throws {
        let game = Game(terrain: false)
        try PhysicsBenchmark.figures(game)
        var asleep: Int?
        for tick in 1...300 where asleep == nil {
            game.step()
            if game.physicsSleeping { asleep = tick }
        }
        XCTAssertNotNil(asleep, "eight figures in a heap were still awake after five seconds")
    }

    /// The figure is flung at 4 m/s while one forearm is held, so its whole
    /// weight comes onto the elbow's stop, some 700 N·m of it.
    func testAFigureHungByOneForearmKeepsItsElbowWithinItsStop() throws {
        for (capsules, fling) in [(false, D3(-4, 0, 0)), (true, D3(0, 0, -4)), (true, D3(0, 0, 4))] {
            let game = Game(terrain: false)
            try PhysicsBenchmark.figures(game, count: 1, apart: true, capsules: capsules)
            game.remove("floor")
            for id in game.entities.keys.sorted() {
                var part = try XCTUnwrap(game.entities[id])
                if id == "doll0.forearmL" { part.body?.kind = .kinematic } else { part.velocity = fling }
                try game.upsert(part)
            }
            var low = 0.0, high = 0.0, load = 0.0
            for _ in 0..<480 {
                game.step()
                let bend = try XCTUnwrap(game.jointState(named: "doll0.forearmL")?.axes.first { $0.motion == .limited })
                low = min(low, bend.value)
                high = max(high, bend.value)
                if bend.stop != .free { load = max(load, abs(bend.load)) }
                for axis in try XCTUnwrap(game.jointState(named: "doll0.armL")).axes where axis.motion == .limited {
                    XCTAssertLessThan(abs(axis.value), 1.3 + 0.03, "the shoulder passed its \(axis.name) stop")
                }
            }
            let label = "capsules \(capsules), flung \(fling)"
            XCTAssertGreaterThan(load, 300, "\(label): the elbow never came onto its stop")
            // The elbow bends from 0.05 rad one way to 2.4 the other.
            XCTAssertGreaterThan(low, -2.4 - 0.02, "\(label): the elbow bent past its stop")
            XCTAssertLessThan(high, 0.05 + 0.02, "\(label): the elbow bent backwards past its stop")
            XCTAssertLessThan(game.entities["doll0.pelvis"]!.velocity.norm, 3, "\(label): the figure is thrown about")
        }
    }
}
