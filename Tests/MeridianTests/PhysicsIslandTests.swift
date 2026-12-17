import XCTest
@testable import Meridian

/// Islands are solved, put to sleep and woken one at a time, and none of
/// it changes a byte between runs, threads, forks or reloads.
final class PhysicsIslandTests: XCTestCase {
    private func crate(_ id: String, _ p: D3, size: Float = 0.5, mass: Float = 20) -> Entity {
        Entity(id: id, position: p, scale: V3(repeating: size), body: Body(mass: mass, restitution: 0))
    }

    private func tower(_ game: Game, _ name: String, at x: Double, boxes: Int = 4, drop: Double = 0.01) throws {
        for n in 0..<boxes {
            try game.upsert(crate("\(name)\(n)", D3(x, 0.25 + drop + (0.5 + drop) * Double(n), 0)))
        }
    }

    /// A door on a hinge, a puppet of three bars, a cart on four sprung wheels and a
    /// crate on a platform that can be driven, each well apart on one floor.
    private func yard() throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(60, 1, 60), solid: true))
        try game.upsert(Entity(id: "door", position: D3(0.5, 1.2, 0), scale: V3(1, 2, 0.1), body: Body(mass: 15, restitution: 0)))
        var hinge = try game.joint(.hinge, a: "door", anchor: D3(0, 1.2, 0), axis: D3(0, 1, 0))
        hinge.angular[0].motor = Joint.Motor(velocity: 0, maxForce: 200)
        try game.setBodyJoint(hinge, named: "hinge")
        // Three bars end to end on ball joints, dropped flat.
        for n in 0..<3 {
            try game.upsert(Entity(id: "bar\(n)", position: D3(-8 + 0.8 * Double(n), 0.2, 0), scale: V3(0.7, 0.2, 0.2),
                                   body: Body(mass: 6, restitution: 0)))
            if n > 0 {
                try game.setBodyJoint(game.joint(.ball, a: "bar\(n - 1)", b: "bar\(n)", anchor: D3(-8.4 + 0.8 * Double(n), 0.2, 0)),
                                      named: "link\(n)")
            }
        }
        try game.upsert(Entity(id: "chassis", position: D3(8, 0.6, 0), scale: V3(1.4, 0.3, 2.4), body: Body(mass: 300, restitution: 0)))
        for (name, x, z) in [("frontL", 1.1, 0.9), ("frontR", -1.1, 0.9), ("rearL", 1.1, -0.9), ("rearR", -1.1, -0.9)] {
            let centre = D3(8 + x, 0.35, z)
            try game.upsert(Entity(id: name, mesh: "sphere", position: centre, scale: V3(repeating: 0.7),
                                   body: Body(mass: 20, restitution: 0, friction: 1, shape: .sphere)))
            var joint = try game.joint(.wheel, a: name, b: "chassis", anchor: centre, axis: D3(1, 0, 0), up: D3(0, 1, 0))
            joint.linear[1] = Joint.Axis(.limited, limit: Joint.Limit(lower: -0.2, upper: 0.2),
                                         spring: Joint.Spring(stiffness: 30_000, damping: 2_500))
            try game.setBodyJoint(joint, named: name + "Axle")
        }
        try game.upsert(Entity(id: "lift", position: D3(0, 0.25, 9), scale: V3(2, 0.5, 2), body: Body(kind: .kinematic)))
        try game.upsert(crate("load", D3(0, 0.76, 9)))
        return game
    }

    private func asleep(_ game: Game, _ ids: [String]) -> Bool { ids.allSatisfy { game.bodyReport($0)?.sleeping == true } }

    func testAPileSettlesTheSameWhetherOrNotAnotherStandsBesideIt() throws {
        func run(neighbour: Bool) throws -> [D3] {
            let game = Game(terrain: false)
            try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(60, 1, 60), solid: true))
            try tower(game, "a", at: 0)
            // The neighbour is taller, lands later and takes longer to settle.
            if neighbour { try tower(game, "z", at: 7, boxes: 7, drop: 0.03) }
            game.step(ticks: 90)
            if neighbour { XCTAssertEqual(game.bodyIslands.count, 2) }
            return (0..<4).map { game.entities["a\($0)"]!.position }
        }
        XCTAssertEqual(try run(neighbour: false), try run(neighbour: true))
    }

    func testAnyNumberOfThreadsGivesTheSameBytes() throws {
        for (scene, ticks) in [(PhysicsBenchmark.piles, 10), (.crowd, 16)] {
            let one = try scene.run(ticks: ticks, timed: false)
            XCTAssertGreaterThan(one.islands, 8, scene.rawValue)
            for threads in [2, 5] {
                XCTAssertEqual(try scene.run(ticks: ticks, timed: false, threads: threads), one, "\(scene) on \(threads)")
            }
        }
        let game = try yard(), other = try yard()
        other.physicsThreads = 4
        XCTAssertEqual(other.physicsThreads, 4)
        game.step(ticks: 40)
        other.step(ticks: 40)
        XCTAssertEqual(try game.save(), try other.save())
    }

    func testJointedIslandsFallAsleepAndWakeOneAtATime() throws {
        let game = try yard()
        let puppet = ["bar0", "bar1", "bar2"], cart = ["chassis", "frontL", "frontR", "rearL", "rearR"]
        game.step(ticks: 420)
        XCTAssertEqual(game.sleepingBodyCount, 10, "\(game.bodyIslands.filter { !$0.sleeping })")
        XCTAssertEqual(game.bodyIslands.count, 4)
        XCTAssertTrue(game.bodyIslands.allSatisfy(\.sleeping))
        XCTAssertEqual(game.bodyIsland(of: "rearL")?.bodies, cart)
        let rested = game.entities.mapValues(\.position)
        game.step(ticks: 30)
        XCTAssertEqual(game.entities.mapValues(\.position), rested)

        // A motor given a speed wakes what its joint holds, and only that.
        try game.updateBodyJoint("hinge") { $0.angular[0].motor?.velocity = 0.5 }
        XCTAssertFalse(asleep(game, ["door"]))
        XCTAssertTrue(asleep(game, puppet + cart + ["load"]))
        game.step(ticks: 30)
        XCTAssertEqual(try XCTUnwrap(game.jointState(named: "hinge")).axes[3].rate, 0.5, accuracy: 0.01)
        XCTAssertTrue(asleep(game, puppet + cart + ["load"]))

        // A push on one bar wakes the whole puppet, and only the puppet.
        try game.applyImpulse(D3(0, 12, 0), to: "bar2")
        XCTAssertEqual(puppet.filter { game.bodyReport($0)?.sleeping == true }, [])
        XCTAssertTrue(asleep(game, cart + ["load"]))
        game.step(ticks: 12)
        XCTAssertTrue(asleep(game, cart + ["load"]))
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["bar2"]).position.y, 0.11)

        // A push on a wheel wakes the cart through its axle.
        try game.applyImpulse(D3(0, 0, 5), to: "rearL")
        XCTAssertEqual(cart.filter { game.bodyReport($0)?.sleeping == true }, [])
        XCTAssertTrue(asleep(game, ["load"]))

        // A platform that starts to move carries what stands on it.
        var lift = try XCTUnwrap(game.entities["lift"])
        lift.velocity = D3(0.5, 0, 0)
        try game.upsert(lift)
        game.step(ticks: 60)
        XCTAssertEqual(try XCTUnwrap(game.entities["load"]).position.x, 0.5, accuracy: 0.05)
        XCTAssertFalse(asleep(game, ["load"]))
    }

    func testAStackWokenByATouchKeepsItsLoadsAndSleepsAgain() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(60, 1, 60), solid: true))
        try tower(game, "a", at: 0, boxes: 6)
        game.step(ticks: 90)
        XCTAssertEqual(game.sleepingBodyCount, 6)
        let before = (0..<6).map { game.entities["a\($0)"]!.position }
        try game.applyImpulse(D3(0, 0.02, 0), to: "a5")
        XCTAssertEqual(game.sleepingBodyCount, 0)
        var moved = 0.0
        for _ in 0..<60 {
            game.step()
            for n in 0..<5 { moved = max(moved, (game.entities["a\(n)"]!.position - before[n]).norm) }
        }
        // Solved from zero, the lower boxes would sink under the weight above before they were pushed back.
        XCTAssertLessThan(moved, 0.00002)
        XCTAssertEqual(game.sleepingBodyCount, 6)
    }

    func testBodiesLyingAHairApartDoNotKeepWakingEachOther() throws {
        // The pyramid lies still at tick 14. Its boxes then fall asleep, the
        // outer ones a few ticks apart. When a waking box that grazed a
        // sleeping neighbour in mid-slice woke it, this took until tick 50.
        let rest = try XCTUnwrap(PhysicsBenchmark.pyramid.run(ticks: 60, timed: false).restTick)
        XCTAssertLessThan(rest, 40)
        XCTAssertEqual(try PhysicsBenchmark.pyramid.run(ticks: 60, timed: false).sleeping, 55)
    }

    func testForkAndReloadContinueASceneOfSleepingIslandsToTheSameBytes() throws {
        let game = try yard()
        game.step(ticks: 420)
        XCTAssertEqual(game.sleepingBodyCount, 10)
        let saved = try game.save()
        let reloaded = Game(terrain: false)
        try reloaded.load(saved)
        XCTAssertEqual(reloaded.sleepingBodyCount, 10)
        XCTAssertEqual(try reloaded.save(), saved)
        let fork = try game.fork()
        var halfway = [Data]()
        for copy in [game, reloaded, fork] {
            try copy.applyImpulse(D3(6, 20, 0), to: "bar1")
            try copy.updateBodyJoint("hinge") { $0.angular[0].motor?.velocity = -0.4 }
            copy.step(ticks: 25)
            halfway.append(try copy.save())
        }
        XCTAssertEqual(halfway[0], halfway[1])
        XCTAssertEqual(halfway[0], halfway[2])
        // Reloaded in the middle of settling, with the cart still asleep.
        let late = Game(terrain: false)
        try late.load(halfway[0])
        game.step(ticks: 200)
        late.step(ticks: 200)
        XCTAssertEqual(try game.save(), try late.save())
    }

    func testTheSolverAsItWasStillReplaysTheBytesItMadeBeforeIslands() throws {
        try skipUnlessRecordedHere()
        // Checksums of commit 7948932, before a scene was divided, a body
        // was put back or a jointed body could sleep.
        let before: [(PhysicsBenchmark, Int, String)] = [
            (.stack, 120, "f904c9de3c594cf9"), (.pyramid, 40, "97bef404c5de61b0"), (.chain, 120, "4153ca1e59a9245a"),
            (.pile, 40, "fe25cd7541dcc2d3"), (.shapes, 40, "52f8d519ae166f1e"), (.landscape, 30, "ca18a973d16eddff"),
            (.bridge, 60, "b82d7fab28aeaa67"), (.ragdolls, 40, "9c7ac0e0935e014a"), (.cart, 60, "5a9093634204ea3c")
        ]
        for (scene, ticks, checksum) in before {
            XCTAssertEqual(try scene.run(ticks: ticks, timed: false, before: true).checksum, checksum, scene.rawValue)
        }
    }
}
