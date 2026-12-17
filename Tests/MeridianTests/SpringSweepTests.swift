import XCTest
@testable import Meridian

/// A body that a spring pulls or swings must stop at what it meets, as a
/// body that a motor drives does, however few substeps the scene runs with
/// and however stiff the spring.
final class SpringSweepTests: XCTestCase {
    /// How stiff: a frequency in hertz with a damping ratio, or newtons a metre.
    enum Stiffness: CustomStringConvertible {
        case hertz(Double), physical(Double)

        var spring: Joint.Spring {
            switch self {
            case .hertz(let f): Joint.Spring(frequency: f, dampingRatio: 0.2)
            case .physical(let k): Joint.Spring(stiffness: k, damping: 0)
            }
        }

        var description: String {
            switch self {
            case .hertz(let f): "\(f) Hz"
            case .physical(let k): "\(k) N/m"
            }
        }
    }

    static let stiffnesses: [Stiffness] = [.hertz(5), .hertz(30), .hertz(200), .hertz(1e4),
                                           .physical(1e3), .physical(1e6), .physical(1e10), .physical(1e15)]

    enum Rig: String, CaseIterable {
        /// A thin plate on a slide, pulled through a thin wall.
        case plate
        /// The same plate without weight.
        case weightlessPlate
        /// A free thin plate pulled by a distance spring anchored beyond the wall.
        case tetheredPlate
        /// A blade on a hinge with a torsional spring, and a thin post.
        case blade
        /// The blade fixed to a hub that the spring turns.
        case weldedBlade
        /// A slab hung over a thin floor from a distance spring anchored under it.
        case slab
        /// Four thin links, sprung straight, swung past a thin rail.
        case chain
        /// The blade on a motor of unbounded force.
        case strongMotor
        /// The blade fixed to a kinematic hub that spins.
        case kinematicHub
        /// The blade thrown at a stop that returns all its speed, with the post behind it.
        case bouncingStop
        /// The blade on a free hinge, geared to a hub that a motor turns.
        case gearedBlade
    }

    static func game(substeps: Int, without: Set<PhysicsChange>) -> Game {
        let game = Game(terrain: false)
        game.physics.substeps = substeps
        game.physicsWorld.changes = PhysicsChanges(without: without)
        return game
    }

    /// The rig, and a measure of how far its body has come: past 1 it is
    /// through the thing in its way, and at about 0.9 it has reached it.
    static func build(_ rig: Rig, _ stiffness: Stiffness, substeps: Int, without: Set<PhysicsChange> = [],
                      angle: Double = 1.4) throws -> (Game, () throws -> Double) {
        let game = game(substeps: substeps, without: without)
        func spring(target: Double) -> Joint.Spring {
            var spring = stiffness.spring
            spring.target = target
            return spring
        }
        func heading(_ id: String) throws -> Double {
            let tip = try XCTUnwrap(game.entities[id]).rotation.rotate(D3(1, 0, 0))
            return atan2(-tip.z, tip.x)
        }
        switch rig {
        case .plate, .weightlessPlate:
            try game.upsert(Entity(id: "plate", position: D3(0, 1, 0), scale: V3(0.01, 1, 1),
                                   body: Body(mass: 2, restitution: 0, friction: 0.3, gravity: rig == .plate ? 1 : 0)))
            var slide = try game.joint(.slider, a: "plate", anchor: D3(0, 1, 0), axis: D3(1, 0, 0))
            slide.linear[0].spring = spring(target: 2)
            try game.setBodyJoint(slide, named: "slide")
            try game.upsert(Entity(id: "wall", position: D3(1, 1, 0), scale: V3(0.02, 3, 3), solid: true))
            return (game, { try XCTUnwrap(game.entities["plate"]).position.x / 0.985 })
        case .tetheredPlate:
            try game.upsert(Entity(id: "plate", position: D3(0, 1, 0), scale: V3(0.01, 1, 1),
                                   body: Body(mass: 2, restitution: 0, friction: 0.3, gravity: 0)))
            guard case .hertz(let f) = stiffness else { throw XCTSkip("a distance spring takes a frequency") }
            try game.setJoint(DistanceJoint(a: "plate", anchorB: D3(2, 1, 0), length: 0.001, mode: .spring,
                                            frequency: min(60, f), dampingRatio: 0.2), named: "tether")
            try game.upsert(Entity(id: "wall", position: D3(1, 1, 0), scale: V3(0.02, 3, 3), solid: true))
            return (game, { try XCTUnwrap(game.entities["plate"]).position.x / 0.985 })
        case .blade, .weldedBlade:
            let lift = rig == .weldedBlade ? 0.2 : 0.0
            try game.upsert(Entity(id: "blade", position: D3(0, 1 + lift, 0), scale: V3(2, 0.2, 0.01),
                                   body: Body(mass: 2, restitution: 0, friction: 0.3)))
            if rig == .weldedBlade {
                try game.upsert(Entity(id: "arm", position: D3(0, 1, 0), scale: V3(repeating: 0.2),
                                       body: Body(mass: 1, restitution: 0, friction: 0.3)))
                try game.setBodyJoint(try game.joint(.fixed, a: "blade", b: "arm", anchor: D3(0, 1.1, 0)), named: "weld")
            }
            var hub = try game.joint(.hinge, a: rig == .weldedBlade ? "arm" : "blade", anchor: D3(0, 1, 0), axis: D3(0, 1, 0))
            hub.angular[0].spring = spring(target: min(.pi, angle + 1.2))
            try game.setBodyJoint(hub, named: "hub")
            try game.upsert(Entity(id: "post", position: D3(0.9 * cos(angle), 1 + lift, -0.9 * sin(angle)),
                                   scale: V3(0.02, 1, 0.02), solid: true))
            return (game, { try heading("blade") / angle })
        case .slab:
            try game.upsert(Entity(id: "slab", position: D3(0, 1, 0), scale: V3(1, 0.01, 1),
                                   body: Body(mass: 2, restitution: 0, friction: 0.3)))
            guard case .hertz(let f) = stiffness else { throw XCTSkip("a distance spring takes a frequency") }
            try game.setJoint(DistanceJoint(a: "slab", anchorB: D3(0, -1, 0), length: 0.001, mode: .spring,
                                            frequency: min(60, f), dampingRatio: 0.2), named: "tether")
            try game.upsert(Entity(id: "floor", position: D3(0, 0, 0), scale: V3(4, 0.02, 4), solid: true))
            return (game, { (1 - (try XCTUnwrap(game.entities["slab"]).position.y)) / 0.985 })
        case .chain:
            for n in 0..<4 {
                try game.upsert(Entity(id: "link\(n)", position: D3(0.25 + 0.5 * Double(n), 1, 0), scale: V3(0.5, 0.2, 0.02),
                                       body: Body(mass: 0.5, restitution: 0, friction: 0.3)))
                var hinge = try game.joint(.hinge, a: "link\(n)", b: n == 0 ? nil : "link\(n - 1)",
                                           anchor: D3(0.5 * Double(n), 1, 0), axis: D3(0, 1, 0))
                hinge.angular[0].spring = n == 0 ? spring(target: min(.pi, angle + 1.2)) : spring(target: 0)
                try game.setBodyJoint(hinge, named: "hinge\(n)")
            }
            // The rail lies along the radius, so that no link can slip round its end.
            try game.upsert(Entity(id: "rail", position: D3(0, 1, -1.5), scale: V3(0.02, 0.02, 2.4), solid: true))
            return (game, {
                let p = try XCTUnwrap(game.entities["link3"]).position
                return atan2(-p.z, p.x) / (0.5 * .pi)
            })
        case .strongMotor, .gearedBlade, .kinematicHub, .bouncingStop:
            let lift = rig == .kinematicHub ? 0.2 : 0.0
            var body = Body(mass: 2, restitution: 0, friction: 0.3)
            if rig == .bouncingStop { body.angularVelocity = V3(0, -30, 0) }
            try game.upsert(Entity(id: "blade", position: D3(0, 1 + lift, 0), scale: V3(2, 0.2, 0.01), body: body))
            var hub = try game.joint(.hinge, a: "blade", anchor: D3(0, 1, 0), axis: D3(0, 1, 0))
            switch rig {
            case .strongMotor:
                hub.angular[0].motor = Joint.Motor(velocity: 60, maxForce: 1e12)
                try game.setBodyJoint(hub, named: "hub")
            case .gearedBlade:
                try game.setBodyJoint(hub, named: "hub")
                try game.upsert(Entity(id: "wheel", position: D3(0, 1, 3), scale: V3(repeating: 0.3),
                                       body: Body(mass: 1, restitution: 0, friction: 0.3)))
                var axle = try game.joint(.hinge, a: "wheel", anchor: D3(0, 1, 3), axis: D3(0, 1, 0))
                axle.angular[0].motor = Joint.Motor(velocity: 60, maxForce: 400)
                try game.setBodyJoint(axle, named: "axle")
                try game.setCoupling(JointCoupling(a: "axle", b: "hub", ratio: -1), named: "belt")
            case .kinematicHub:
                try game.upsert(Entity(id: "arm", position: D3(0, 1, 0), scale: V3(repeating: 0.2), spin: -20,
                                       body: Body(kind: .kinematic, restitution: 0, friction: 0.3)))
                try game.setBodyJoint(try game.joint(.fixed, a: "blade", b: "arm", anchor: D3(0, 1.1, 0)), named: "weld")
            default:
                hub.angular[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: -0.4, upper: 3, restitution: 1))
                try game.setBodyJoint(hub, named: "hub")
            }
            try game.upsert(Entity(id: "post", position: D3(0.9 * cos(angle), 1 + lift, -0.9 * sin(angle)),
                                   scale: V3(0.02, 1, 0.02), solid: true))
            return (game, { try heading("blade") / angle })
        }
    }

    /// The furthest the rig's body came in `ticks`.
    static func furthest(_ rig: Rig, _ stiffness: Stiffness, substeps: Int, without: Set<PhysicsChange> = [],
                         angle: Double = 1.4, ticks: Int = 60) throws -> Double {
        let (game, progress) = try build(rig, stiffness, substeps: substeps, without: without, angle: angle)
        var most = -Double.infinity
        for _ in 0..<ticks {
            game.step()
            most = max(most, try progress())
        }
        return most
    }

    /// Prints which rigs pass through, by substeps and stiffness. Gated:
    /// set MERIDIAN_MEASURE_SPRINGS=1.
    func testMeasureWhatPassesThrough() throws {
        guard ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_SPRINGS"] != nil else { throw XCTSkip("measurement") }
        let without = Set((ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_SPRINGS"] ?? "").split(separator: ",").compactMap { PhysicsChange(rawValue: String($0)) })
        for rig in Rig.allCases {
            let driven = [.strongMotor, .kinematicHub, .bouncingStop, .gearedBlade].contains(rig)
            for stiffness in driven ? [.hertz(5)] : Self.stiffnesses {
                var line = "\(rig.rawValue), \(stiffness):"
                for substeps in [1, 2, 4, 8] {
                    var through = 0, short = 0, count = 0
                    let angles = [.plate, .weightlessPlate, .tetheredPlate, .slab, .chain].contains(rig) ? [1.4] : [0.6, 1.0, 1.4, 1.8]
                    for angle in angles {
                        guard let most = try? Self.furthest(rig, stiffness, substeps: substeps, without: without, angle: angle)
                        else { continue }
                        count += 1
                        if most > 1.08 { through += 1 }
                        if most < 0.85 { short += 1 }
                    }
                    line += "  \(substeps): \(through)/\(count)" + (short > 0 ? " (\(short) short)" : "")
                }
                print(line)
            }
        }
    }

    /// No rig of `rigs` comes through at any substep count from one to
    /// eight, at any stiffness, and every one reaches what is in its way.
    private func hold(_ rigs: [Rig], angles: [Double] = [1.4], _ stiffnesses: [Stiffness] = SpringSweepTests.stiffnesses,
                      file: StaticString = #filePath, line: UInt = #line) throws {
        for rig in rigs {
            for stiffness in stiffnesses {
                for substeps in 1...8 {
                    for angle in angles {
                        let most: Double
                        do { most = try Self.furthest(rig, stiffness, substeps: substeps, angle: angle) } catch is XCTSkip { continue }
                        let what = "\(rig.rawValue), \(stiffness), \(substeps) substeps, \(angle) rad"
                        XCTAssertLessThan(most, 1.08, what, file: file, line: line)
                        XCTAssertGreaterThan(most, 0.85, what, file: file, line: line)
                    }
                }
            }
        }
    }

    func testNoPlateOnASpringPassesAThinWall() throws {
        try hold([.plate, .weightlessPlate, .tetheredPlate, .slab])
    }

    func testNoBladeOnATorsionalSpringPassesAThinPost() throws {
        try hold([.blade], angles: [1.0, 1.8])
    }

    func testNoBladeFixedToASprungHubPassesAThinPost() throws {
        try hold([.weldedBlade], angles: [1.0, 1.8])
    }

    func testNoChainOfSprungLinksPassesAThinRail() throws {
        try hold([.chain], Array(Self.stiffnesses.prefix(4)))
    }

    func testNoChainOnSpringsGivenInNewtonsPassesAThinRail() throws {
        try hold([.chain], Array(Self.stiffnesses.suffix(4)))
    }

    /// What else pushes: a motor with no bound to speak of, a gear that
    /// passes a motor's push to another joint, and a stop that returns all
    /// the speed it is struck with.
    func testAnUnboundedMotorAGearAndABouncingStopStopAtThePostToo() throws {
        try hold([.strongMotor, .gearedBlade, .bouncingStop], angles: [0.6, 1.4], [.hertz(5)])
    }

    /// Left out, the correction gives back the scene it found.
    func testWithoutTheCorrectionTheyPassAsTheyDid() throws {
        let cases: [(Rig, Stiffness, Int)] = [(.blade, .hertz(1e4), 1), (.weldedBlade, .hertz(200), 2), (.chain, .physical(1e15), 1),
                                              (.strongMotor, .hertz(5), 1), (.gearedBlade, .hertz(5), 1)]
        for (rig, stiffness, substeps) in cases {
            let most = try Self.furthest(rig, stiffness, substeps: substeps, without: [.springs])
            XCTAssertGreaterThan(most, 1.08, "\(rig.rawValue), \(stiffness), \(substeps) substeps")
        }
    }

    /// Joules of motion in every free body of the game.
    private static func motion(_ game: Game) -> Double {
        game.entities.values.reduce(0) { $0 + (game.bodyReport($1.id)?.kineticEnergy ?? 0) }
    }

    private static func asleep(_ game: Game) -> Bool {
        game.entities.values.allSatisfy { $0.body?.kind != .dynamic || game.bodyReport($0.id)?.sleeping == true }
    }

    /// A spring that is stretched while its body lies against what it met
    /// leaves the body as still as a weight would: it falls asleep there
    /// and stays where it is, however stiff the spring.
    func testABodyHeldAgainstAnObstacleByItsSpringSleepsThere() throws {
        for rig in [Rig.plate, .slab, .blade, .weldedBlade] {
            for stiffness in Self.stiffnesses {
                for substeps in [1, 2, 4, 8] {
                    guard let (game, progress) = try? Self.build(rig, stiffness, substeps: substeps) else { continue }
                    let what = "\(rig.rawValue), \(stiffness), \(substeps) substeps"
                    game.step(ticks: 120)
                    XCTAssertTrue(Self.asleep(game), what)
                    let rested = try progress()
                    XCTAssertGreaterThan(rested, 0.9, what)
                    XCTAssertLessThan(rested, 1.02, what)
                    game.step(ticks: 120)
                    XCTAssertTrue(Self.asleep(game), what)
                    XCTAssertEqual(try progress(), rested, accuracy: 1e-9, what)
                    XCTAssertEqual(Self.motion(game), 0, what)
                }
            }
        }
    }

    /// A chain whose joints are sprung stiffer than a substep resolves lies
    /// along the rail with its own springs bent against it, and comes to rest.
    func testAStifflySprungChainComesToRestAlongItsRail() throws {
        for stiffness in [Stiffness.hertz(200), .hertz(1e4)] {
            let (game, progress) = try Self.build(.chain, stiffness, substeps: 4)
            game.step(ticks: 400)
            var most = 0.0
            for _ in 0..<80 {
                game.step()
                most = max(most, Self.motion(game))
            }
            XCTAssertLessThan(most, 1e-3, "\(stiffness)")
            XCTAssertLessThan(try progress(), 1.02, "\(stiffness)")
        }
    }

    /// With nothing in its way a spring swings its body as it did. A thin
    /// blade turns fast enough for its substeps to be cut into slices, and
    /// each slice gets its share of the push.
    func testAFreeSpringSwingsAsItDidWithoutTheCorrection() throws {
        for substeps in [1, 4] {
            var headings = [[Double]]()
            for without in [Set<PhysicsChange>(), [.springs]] {
                let game = Self.game(substeps: substeps, without: without)
                try game.upsert(Entity(id: "blade", position: D3(0, 1, 0), scale: V3(2, 0.2, 0.01),
                                       body: Body(mass: 2, restitution: 0, friction: 0.3)))
                var hub = try game.joint(.hinge, a: "blade", anchor: D3(0, 1, 0), axis: D3(0, 1, 0))
                hub.angular[0].spring = Joint.Spring(target: 1, frequency: 2, dampingRatio: 0.05)
                try game.setBodyJoint(hub, named: "hub")
                var seen = [Double]()
                for _ in 0..<4 {
                    game.step(ticks: 15)
                    let tip = try XCTUnwrap(game.entities["blade"]).rotation.rotate(D3(1, 0, 0))
                    seen.append(atan2(-tip.z, tip.x))
                }
                headings.append(seen)
            }
            // Released a radian from its target, it is nearly a radian past it half a period on.
            XCTAssertEqual(headings[0][0], 2, accuracy: 0.2, "\(substeps) substeps")
            XCTAssertEqual(headings[0][1], 0, accuracy: 0.4, "\(substeps) substeps")
            for (now, before) in zip(headings[0], headings[1]) {
                XCTAssertEqual(now, before, accuracy: 0.03, "\(substeps) substeps")
            }
        }
    }

    /// The oscillator of a whole substep, taken part of the way.
    func testAPartOfASubstepGetsItsShareOfTheSpring() {
        for (stride, damping) in [(0.01, 0.02), (0.5, 0.1), (4.0, 0.4), (1e6, 0.0), (1e12, 1e3)] {
            let whole = JointRow.oscillator(stride: stride, damping: damping)
            let all = JointRow.oscillator(stride: stride, damping: damping, fraction: 1)
            XCTAssertEqual(all.keep, whole.keep)
            XCTAssertEqual(all.kick, whole.kick)
            let half = JointRow.oscillator(stride: stride, damping: damping, fraction: 0.5)
            XCTAssertEqual(half.keep * half.keep, whole.keep, accuracy: 0.02 * max(whole.keep, 1e-3), "\(stride)")
            XCTAssertLessThan(half.kick, whole.kick + 1e-12, "\(stride)")
            var last = whole.kick
            for fraction in [0.25, 1.0 / 16, 1.0 / 64, 1e-4] {
                let part = JointRow.oscillator(stride: stride, damping: damping, fraction: fraction)
                // The speed a slice asks for is kick over its length: never more than half the error a substep.
                XCTAssertLessThanOrEqual(part.kick / fraction, 0.5001, "\(stride), \(fraction)")
                XCTAssertLessThan(part.kick, last + 1e-15, "\(stride), \(fraction)")
                XCTAssertGreaterThanOrEqual(part.kick, 0)
                last = part.kick
            }
        }
    }

    /// The `sprung` benchmark: every plate, blade, hub and slab comes to
    /// what stands in its way, is stopped by it and falls asleep there. One
    /// substep is too coarse for the two chains: rounding decides whether
    /// their links, sprung at up to 10 kHz, settle or keep swinging.
    func testTheSprungBenchmarkRestsWithNothingThrough() throws {
        /// How many of the 24 lie within a few centimetres of their obstacle.
        func arrived(_ game: Game) -> Int {
            func turned(_ id: String) -> Bool {
                let tip = game.entities[id]!.rotation.rotate(D3(1, 0, 0))
                return abs(atan2(-tip.z, tip.x) - PhysicsBenchmark.sprungAngle) < 0.05
            }
            return (0..<8).count { abs(game.entities["plate\($0)"]!.position.x - Double($0) * 6 - 0.985) < 0.01 }
                + (0..<8).count { turned("blade\($0)") } + (0..<4).count { turned("hub\($0)") }
                + (0..<4).count { abs(game.entities["slab\($0)"]!.position.y - 0.015) < 0.01 }
        }
        for (substeps, limit) in [(1, 1200), (4, 400)] {
            let (game, _) = try PhysicsBenchmark.sprung.build()
            game.physics.substeps = substeps
            var most = 0, ticks = 0
            while ticks < limit, !game.physicsSleeping {
                game.step()
                ticks += 1
                most = max(most, PhysicsBenchmark.sprungThrough(game))
            }
            XCTAssertEqual(most, 0, "\(substeps) substeps")
            XCTAssertGreaterThanOrEqual(game.sleepingBodyCount, substeps == 1 ? 28 : 36, "\(substeps) substeps")
            XCTAssertEqual(arrived(game), 24, "\(substeps) substeps")
        }
        // Left out, a body that a stiff spring drives into its wall again and
        // again spends every slice of the tick on a moment of it, and holds
        // up the whole world: two seconds on, most have not arrived.
        let (game, _) = try PhysicsBenchmark.sprung.build()
        game.physicsWorld.changes = PhysicsChanges(without: [.springs])
        game.step(ticks: 120)
        XCTAssertLessThan(arrived(game), 16)
        XCTAssertFalse(game.physicsSleeping)
    }

    /// A game that is copied or saved in mid-swing replays to the same bytes.
    func testASprungChainReplaysAcrossAForkAndALoad() throws {
        let (game, _) = try Self.build(.chain, .hertz(200), substeps: 2)
        game.step(ticks: 12)
        let fork = try game.fork(), saved = try game.save()
        let loaded = Game(terrain: false)
        try loaded.load(saved)
        for copy in [game, fork, loaded] { copy.step(ticks: 40) }
        XCTAssertEqual(try fork.save(), try game.save())
        XCTAssertEqual(try loaded.save(), try game.save())
    }
}
