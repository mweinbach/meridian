import XCTest
@testable import Meridian

/// A body that a motor drives must stop at what it meets, however few
/// substeps the scene runs with and however thin either of the two is.
final class DrivenSweepTests: XCTestCase {
    static let angles = [2.0, 2.3, 2.6, 2.9, 3.2, 3.5, 3.8]

    enum Rig { case hinged, weightless, welded }

    /// A two-metre blade, a centimetre thick, on a 400 N·m motor asking for
    /// 60 rad/s, and a two-centimetre post in its path at `angle`.
    static func blade(_ rig: Rig = .hinged, angle: Double, substeps: Int, without: Set<PhysicsChange> = []) throws -> Game {
        let game = Game(terrain: false)
        game.physics.substeps = substeps
        game.physicsWorld.changes = PhysicsChanges(without: without)
        let lift = rig == .welded ? 0.2 : 0.0
        try game.upsert(Entity(id: "blade", position: D3(0, 1 + lift, 0), scale: V3(2, 0.2, 0.01),
                               body: Body(mass: 2, restitution: 0, friction: 0.3, gravity: rig == .weightless ? 0 : 1)))
        if rig == .welded {
            // The motor turns a hub, and the blade is fixed to the hub.
            try game.upsert(Entity(id: "arm", position: D3(0, 1, 0), scale: V3(repeating: 0.2),
                                   body: Body(mass: 1, restitution: 0, friction: 0.3)))
            try game.setBodyJoint(try game.joint(.fixed, a: "blade", b: "arm", anchor: D3(0, 1.1, 0)), named: "weld")
        }
        var hub = try game.joint(.hinge, a: rig == .welded ? "arm" : "blade", anchor: D3(0, 1, 0), axis: D3(0, 1, 0))
        hub.angular[0].motor = Joint.Motor(velocity: 60, maxForce: 400)
        try game.setBodyJoint(hub, named: "hub")
        try game.upsert(Entity(id: "post", position: D3(0.9 * cos(angle), 1 + lift, -0.9 * sin(angle)),
                               scale: V3(0.02, 1, 0.02), solid: true))
        return game
    }

    /// The furthest the blade turned in a second, and the angle at which
    /// one of its two ends meets the post.
    static func sweep(_ game: Game, angle: Double) throws -> (turned: Double, reach: Double) {
        var turned = 0.0, last = 0.0
        for _ in 0..<60 {
            game.step()
            let tip = try XCTUnwrap(game.entities["blade"]).rotation.rotate(D3(1, 0, 0))
            var now = atan2(-tip.z, tip.x)
            while now < last - .pi { now += 2 * .pi }
            while now > last + .pi { now -= 2 * .pi }
            last = now
            turned = max(turned, abs(now))
        }
        // Past half a turn away it is the blade's other end that arrives.
        return (turned, angle < .pi ? angle : angle - .pi)
    }

    private func check(_ rig: Rig, substeps: [Int], file: StaticString = #filePath, line: UInt = #line) throws {
        for count in substeps {
            for angle in Self.angles {
                let (turned, reach) = try Self.sweep(try Self.blade(rig, angle: angle, substeps: count), angle: angle)
                XCTAssertGreaterThan(turned, reach - 0.2, "the blade never reached the post at \(angle), \(count) substeps",
                                     file: file, line: line)
                XCTAssertLessThan(turned, reach + 0.1, "the blade went through the post at \(angle), \(count) substeps",
                                  file: file, line: line)
            }
        }
    }

    func testAMotorDrivenBladeStopsAtAThinPostAtOneAndTwoSubsteps() throws {
        try check(.hinged, substeps: [1, 2])
    }

    func testABladeFixedToADrivenHubStopsAtAThinPost() throws {
        try check(.welded, substeps: [1, 2])
    }

    func testAWeightlessDrivenBladeStopsAtAThinPost() throws {
        try check(.weightless, substeps: [1, 2])
    }

    /// The switches give back the solver as it was: the blade is turned
    /// through the post by speed the motor added after the sweep. `springs`
    /// stops a motor at what it touches too, so both are left out.
    func testLeavingTheBoundOutLetsTheBladeThroughAgain() throws {
        var through = 0
        for angle in Self.angles {
            let (turned, reach) = try Self.sweep(try Self.blade(angle: angle, substeps: 1, without: [.drives, .springs]), angle: angle)
            if turned >= reach + 0.1 { through += 1 }
        }
        XCTAssertEqual(through, 6, "of seven angles at one substep")
    }

    /// A blade that holds still against the post is not shaken by the bound:
    /// the motor pushes, the post answers, and the blade stays where it met it.
    func testABladeHeldAgainstThePostStaysPut() throws {
        let game = try Self.blade(angle: 2.6, substeps: 1)
        game.step(ticks: 90)
        func heading() throws -> Double {
            let tip = try XCTUnwrap(game.entities["blade"]).rotation.rotate(D3(1, 0, 0))
            return atan2(-tip.z, tip.x)
        }
        let held = try heading()
        var widest = 0.0
        for _ in 0..<60 {
            game.step()
            widest = max(widest, abs(try heading() - held))
        }
        XCTAssertEqual(held, 2.6, accuracy: 0.05)
        XCTAssertLessThan(widest, 0.002, "the blade chatters against the post")
    }

    /// A kinematic body is moved by its own motion and swept by it, turning
    /// included, so a thin spinning blade strikes a thin free post each time.
    func testAKinematicSpinningBladeStrikesAThinFreePost() throws {
        for substeps in [1, 2, 4] {
            for angle in Self.angles {
                let game = Game(terrain: false)
                game.physics.substeps = substeps
                try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
                try game.upsert(Entity(id: "blade", position: D3(0, 1, 0), scale: V3(2, 0.2, 0.01), spin: -20,
                                       body: Body(kind: .kinematic, restitution: 0, friction: 0.3)))
                let start = D3(0.9 * cos(angle), 1, -0.9 * sin(angle))
                try game.upsert(Entity(id: "post", position: start, scale: V3(0.02, 2, 0.02),
                                       body: Body(mass: 1, restitution: 0, friction: 0.5)))
                game.step(ticks: 30)
                let moved = (try XCTUnwrap(game.entities["post"]).position - start).norm
                XCTAssertGreaterThan(moved, 0.05, "the blade passed the post untouched at \(angle), \(substeps) substeps")
            }
        }
    }

    func testADrivenBladeIsTheSameOnEveryRunForkAndThreadCount() throws {
        func scene(threads: Int) throws -> Game {
            let game = try Self.blade(.welded, angle: 2.3, substeps: 1)
            try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
            for n in 0..<6 {
                try game.upsert(Entity(id: "crate\(n)", position: D3(4 + Double(n % 3), 0.3 + 0.61 * Double(n / 3), 2),
                                       scale: V3(repeating: 0.6), body: Body(mass: 5)))
            }
            game.physicsThreads = threads
            return game
        }
        let first = try scene(threads: 1), again = try scene(threads: 1), threaded = try scene(threads: 4)
        for game in [first, again, threaded] { game.step(ticks: 8) }
        let fork = try first.fork()
        let reloaded = Game(terrain: false)
        try reloaded.load(try first.save())
        for game in [first, again, threaded, fork, reloaded] { game.step(ticks: 40) }
        let saved = try first.save()
        XCTAssertEqual(try again.save(), saved, "a second run differs")
        XCTAssertEqual(try fork.save(), saved, "a fork differs")
        XCTAssertEqual(try reloaded.save(), saved, "a reloaded game differs")
        XCTAssertEqual(try threaded.save(), saved, "four threads differ from one")
    }

    /// The `mill` benchmark: fourteen blades that reach their posts together.
    /// At one substep, without the bound, every one of them went through.
    func testNoBladeOfTheMillPassesItsPost() throws {
        func through(without: Set<PhysicsChange>) throws -> Int {
            let (game, _) = try PhysicsBenchmark.mill.build()
            game.physics.substeps = 1
            game.physicsWorld.changes = PhysicsChanges(without: without)
            var turned = [String: Double](), last = [String: Double]()
            for _ in 0..<60 {
                game.step()
                for id in (0..<7).flatMap({ ["blade\($0)", "hub\($0)"] }) {
                    let tip = try XCTUnwrap(game.entities[id]).rotation.rotate(D3(1, 0, 0)), before = last[id] ?? 0
                    var now = atan2(-tip.z, tip.x)
                    while now < before - .pi { now += 2 * .pi }
                    while now > before + .pi { now -= 2 * .pi }
                    last[id] = now
                    turned[id] = max(turned[id] ?? 0, abs(now))
                }
            }
            XCTAssertEqual(turned.count, 14)
            for (id, angle) in turned { XCTAssertGreaterThan(angle, PhysicsBenchmark.millAngle - 0.2, "\(id) never reached its post") }
            return turned.values.filter { $0 > PhysicsBenchmark.millAngle + 0.1 }.count
        }
        XCTAssertEqual(try through(without: []), 0)
        XCTAssertEqual(try through(without: [.drives, .springs]), 14)
        // Either correction alone still stops every blade.
        XCTAssertEqual(try through(without: [.drives]), 0)
        XCTAssertEqual(try through(without: [.springs]), 0)
    }
}
