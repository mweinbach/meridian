import XCTest
@testable import Meridian

/// Rolling resistance by the travel of the point of contact, over a patch
/// that grows with the load it bears. Every expectation here is worked out
/// by hand from the two materials, not read back from the solver.
final class RollingLoadTests: XCTestCase {
    static let gravity = 9.81

    static func pair(_ one: FootstepSurface, _ two: FootstepSurface = .stone) -> ContactMaterial {
        ContactMaterial(.preset(one), .preset(two))
    }

    /// Hertz for a ball: a = ∛(3NR / 4E*), and the two coefficients.
    static func ball(_ pair: ContactMaterial, radius: Double, load: Double) -> (rolling: Double, spin: Double, patch: Double) {
        let dent = cbrt(3 * load * radius / (4 * pair.effectiveModulus)), relief = radius * pair.roughness
        let k = 3 * Double.pi / 16
        return (pair.lossFactor * min(0.25, (relief + k * k * dent * dent).squareRoot() / radius),
                pair.friction * min(1.0 / 6, (relief * 4 / 9 + k * k * dent * dent).squareRoot() / radius),
                (relief + dent * dent).squareRoot())
    }

    /// Hertz for a roller on a line: b = √(4NR / πLE*).
    static func roller(_ pair: ContactMaterial, radius: Double, length: Double, load: Double)
        -> (rolling: Double, spin: Double, patch: Double) {
        let dent = 4 * load * radius / (.pi * length * pair.effectiveModulus), relief = radius * pair.roughness
        return (pair.lossFactor * min(0.25, (relief + dent * 4 / 9).squareRoot() / radius),
                pair.friction * min(1.0 / 6, (relief * 4 / 9 + dent * 16 / (9 * .pi * .pi)).squareRoot() / radius),
                (relief + dent).squareRoot())
    }

    /// A wide floor of one material, tilted by `slope` radians about Z.
    static func stage(floor material: String = "stone", slope: Double = 0, without: Set<PhysicsChange> = []) throws -> Game {
        let game = Game(terrain: false)
        game.physicsWorld.changes = PhysicsChanges(without: without)
        let up = D3(sin(slope), cos(slope), 0)
        var floor = Entity(id: "floor", position: up * -0.5, scale: V3(400, 1, 400), solid: true)
        floor.rotation = Quaternion(axis: D3(0, 0, 1), angle: -slope)
        floor.physicalMaterial = material
        try game.upsert(floor)
        return game
    }

    /// Cover the floor with a cloth of this material.
    static func lay(_ game: Game, _ cloth: PhysicalMaterial) throws {
        try game.setPhysicalMaterial(cloth, named: "felt")
        var floor = try XCTUnwrap(game.entities["floor"])
        floor.physicalMaterial = "felt"
        try game.upsert(floor)
    }

    /// A ball resting on the floor at `x`, `z`, rolling without slip at `speed` along X.
    static func roll(_ game: Game, _ id: String = "ball", of material: String = "rubber", mass: Float, radius: Double = 0.25,
                     x: Double = 0, z: Double = 0, speed: Double = 0, spin: V3? = nil, gyration: Double? = nil,
                     slope: Double = 0) throws {
        let up = D3(sin(slope), cos(slope), 0)
        var ball = Entity(id: id, mesh: "sphere", position: up * radius + D3(x, 0, z), scale: V3(repeating: Float(2 * radius)),
                          velocity: D3(speed, 0, 0),
                          body: Body(mass: mass, restitution: 0, angularVelocity: spin ?? V3(0, 0, Float(-speed / radius)),
                                     shape: .sphere, radiusOfGyration: gyration.map { V3(repeating: Float($0)) }))
        ball.physicalMaterial = material
        try game.upsert(ball)
    }

    /// Step until everything sleeps, at most `limit` ticks.
    @discardableResult static func settle(_ game: Game, limit: Int) -> Int {
        var tick = 0
        while tick < limit, !game.physicsSleeping {
            game.step()
            tick += 1
        }
        return tick
    }

    /// The drag on a rolling body is the coefficient times the load. A body
    /// whose mass does not turn stops in v² / (2 c g). One that turns carries
    /// its spin too, and goes further by 1 + k²/R²: a solid ball, with
    /// k² = 2R²/5, stops in 7 v² / (10 c g). Both within 2 %.
    func testABallRollsToRestInTheDistanceItsLoadedCoefficientGives() throws {
        let radius = 0.25, mass = 60.0, speed = 1.0
        let c = Self.ball(Self.pair(.rubber), radius: radius, load: mass * Self.gravity).rolling
        XCTAssertEqual(c, 0.0126, accuracy: 0.0003, "rubber on stone under 60 kg")
        for (gyration, turning) in [(nil, 0.4), (0.05 * radius, 0.0025)] as [(Double?, Double)] {
            let game = try Self.stage()
            try Self.roll(game, mass: Float(mass), radius: radius, speed: speed, gyration: gyration)
            game.step(ticks: 30)
            let report = try XCTUnwrap(game.bodyReport("ball")?.turning?.first)
            XCTAssertEqual(try XCTUnwrap(report.load), mass * Self.gravity, accuracy: mass * Self.gravity * 0.01)
            XCTAssertEqual(report.rolling, c, accuracy: c * 0.005)
            let ticks = Self.settle(game, limit: 1500)
            XCTAssertLessThan(ticks, 1500, "the ball never came to rest")
            let expected = (1 + turning) * speed * speed / (2 * c * Self.gravity)
            XCTAssertEqual(game.entities["ball"]!.position.x, expected, accuracy: expected * 0.02, "k²/R² = \(turning)")
        }
    }

    /// Two rubber balls of one size, one eight times as heavy. The heavier
    /// sinks in further, and stops sooner by the ratio of the coefficients.
    func testAHeavierBallOfTheSameSizeStopsSoonerByThePredictedRatio() throws {
        let radius = 0.25, speed = 0.8, light = 20.0, heavy = 160.0
        func travelled(_ mass: Double, without: Set<PhysicsChange> = []) throws -> Double {
            let game = try Self.stage(without: without)
            try Self.roll(game, mass: Float(mass), radius: radius, speed: speed)
            XCTAssertLessThan(Self.settle(game, limit: 2400), 2400)
            return game.entities["ball"]!.position.x
        }
        let pair = Self.pair(.rubber)
        let one = Self.ball(pair, radius: radius, load: light * Self.gravity).rolling
        let two = Self.ball(pair, radius: radius, load: heavy * Self.gravity).rolling
        XCTAssertGreaterThan(two / one, 1.4, "eight times the load is well over a third more resistance")
        let far = try travelled(light), near = try travelled(heavy)
        XCTAssertEqual(near / far, one / two, accuracy: 0.02 * one / two)
        // Sized by relief alone, the load makes no difference.
        let before = try travelled(light, without: [.rollingLoad]), same = try travelled(heavy, without: [.rollingLoad])
        XCTAssertEqual(same / before, 1, accuracy: 0.005)
        XCTAssertGreaterThan(before, far)
    }

    /// A ball stands on a slope whose tangent is less than its coefficient
    /// under the load it bears there. On a steeper one it gathers speed at
    /// g (sin θ − c cos θ) / (1 + k²/R²), and rolls away.
    ///
    /// A ball that gathers less than three centimetres a second each second
    /// moves under the sleep rule's two millimetres in its twenty-four
    /// ticks and is put to sleep, here up to 1.4 times the critical
    /// tangent. That rule is older than this and was not changed, so the
    /// rate is measured before it can act and the rolling away further up.
    func testABallStandsBelowItsCriticalTangentAndRollsAbove() throws {
        let radius = 0.25, mass = 60.0
        func scene(_ share: Double) throws -> (game: Game, slope: Double, c: Double) {
            // The load is the weight across the slope, which the coefficient is hardly changed by.
            var slope = 0.0, c = 0.0
            for _ in 0..<4 {
                c = Self.ball(Self.pair(.rubber), radius: radius, load: mass * Self.gravity * cos(slope)).rolling
                slope = atan(share * c)
            }
            let game = try Self.stage(slope: slope)
            try Self.roll(game, mass: Float(mass), radius: radius, slope: slope)
            return (game, slope, c)
        }
        func moved(_ game: Game, _ slope: Double) -> Double {
            (game.entities["ball"]!.position - D3(sin(slope), cos(slope), 0) * radius).norm
        }
        for share in [0.8, 0.93] {
            let (game, slope, _) = try scene(share)
            game.step(ticks: 900)
            XCTAssertLessThan(moved(game, slope), 0.002, "\(share) of the critical tangent: the ball crept")
            XCTAssertTrue(game.physicsSleeping, "\(share): the ball never slept")
        }
        for share in [1.3, 1.6] {
            let (game, slope, c) = try scene(share)
            // The first few ticks of a contact are not yet a load it is known to bear.
            game.step(ticks: 10)
            let early = game.entities["ball"]!.velocity.norm
            game.step(ticks: 10)
            let expected = Self.gravity * (sin(slope) - c * cos(slope)) / 1.4 * 10 / 60
            XCTAssertEqual(game.entities["ball"]!.velocity.norm - early, expected, accuracy: expected * 0.05, "\(share)")
        }
        for share in [1.6, 2.0] {
            let (game, slope, _) = try scene(share)
            game.step(ticks: 900)
            XCTAssertGreaterThan(moved(game, slope), 0.3, "\(share) of the critical tangent: the ball stayed put")
        }
    }

    /// A ball at rest on a slope, its point of contact carried by one
    /// substep of its weight 0.4 mm/s down the slope and travelling a
    /// twentieth of that across it, which is what a resting body in a heap
    /// is left with by its neighbours. With `held` it is held about the axis
    /// its weight would roll it on, with the whole of its arm. Without, the
    /// little travel chose the axis, square to the slope, and the weight was
    /// not resisted at all: in the heaps of the benchmark three rows in four
    /// on the ground and the walls that travelled slower than one substep of
    /// their loads were of that kind. A ball that travels faster than that
    /// is resisted about its own travel either way.
    func testABallStartingFromRestIsHeldAboutTheAxisItsWeightWouldRollItOn() throws {
        let radius = 0.25, n = D3(0, 1, 0), pull = D3(0.0004, 0, 0)
        var ball = RigidBody(Entity(id: "ball", mesh: "sphere", position: D3(0, radius, 0), scale: V3(repeating: Float(2 * radius)),
                                    body: Body(mass: 60, shape: .sphere)))
        let floor = RigidBody(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(8, 1, 8), solid: true))
        func row(travel: Double, catches: Bool) throws -> TurningResistance {
            // Turning about X makes the point travel along Z, across the slope.
            ball.motion.angular = D3(travel / radius, 0, 0)
            let surface = ContactSurface(pair: nil, water: nil, wetness: 0, rollingRadius: radius, rollingLimit: 0.003,
                                         holdsStill: true, travels: true, lean: 0.5, catches: catches)
            return try XCTUnwrap(TurningResistance(travelling: ball, floor, contact: surface, normal: n, slide: pull, driven: pull))
        }
        let rolls = D3(0, 0, -1)
        let held = try row(travel: 0.00002, catches: true), before = try row(travel: 0.00002, catches: false)
        XCTAssertEqual(held.axis.projected(on: rolls), 1, accuracy: 1e-12)
        XCTAssertEqual(held.arm, 0.003, accuracy: 1e-15)
        XCTAssertEqual(before.axis.projected(on: rolls), 0, accuracy: 1e-12, "the weight's own axis was left free")
        for catches in [true, false] {
            let rolling = try row(travel: 0.002, catches: catches)
            XCTAssertEqual(rolling.axis.projected(on: D3(1, 0, 0)), 1, accuracy: 1e-12)
        }
    }

    /// A ball turning about the contact normal travels nowhere, so nothing
    /// rolls: it slows at 5 c g / 2R by its spin coefficient, whatever its
    /// rolling coefficient is.
    func testAPivotingBallIsSlowedBySpinFrictionAlone() throws {
        let radius = 0.25
        func stops(rolling: Double) throws -> Int {
            let game = try Self.stage()
            var felt = PhysicalMaterial.preset(.stone)
            felt.rolling = rolling
            felt.spin = 0.02
            try Self.lay(game, felt)
            try Self.roll(game, of: "stone", mass: 20, radius: radius, spin: V3(0, 10, 0))
            for tick in 1...900 {
                game.step()
                if abs(game.entities["ball"]!.body!.angularVelocity!.y) < 1e-3 {
                    XCTAssertLessThan(game.entities["ball"]!.position.norm - radius, 1e-3, "the ball wandered")
                    return tick
                }
            }
            return 900
        }
        let expected = 10 / (2.5 * 0.02 * Self.gravity / radius) * 60
        let none = try stops(rolling: 0), steep = try stops(rolling: 0.3)
        XCTAssertEqual(Double(none), expected, accuracy: expected * 0.03 + 1)
        XCTAssertEqual(steep, none, "a rolling coefficient fifteen times the spin one changes nothing")

        // Derived, the spin coefficient grows with the load as the rolling one does.
        let mass = 60.0, c = Self.ball(Self.pair(.rubber), radius: radius, load: mass * Self.gravity).spin
        let game = try Self.stage()
        try Self.roll(game, mass: Float(mass), radius: radius, spin: V3(0, 10, 0))
        var still = 900
        for tick in 1...900 where still == 900 {
            game.step()
            if abs(game.entities["ball"]!.body!.angularVelocity!.y) < 1e-3 { still = tick }
        }
        let derived = 10 / (2.5 * c * Self.gravity / radius) * 60
        XCTAssertEqual(Double(still), derived, accuracy: derived * 0.03 + 1)
    }

    /// A drum lying on its side rolls across its axis and cannot roll along
    /// it. Sent across at v it stops in 3 v² / (4 c g), a solid cylinder
    /// carrying half its mass again in its spin. Sent along its axis it
    /// slides, and stops in v² / (2 μ g) whatever its rolling coefficient.
    func testADrumRollsAcrossItsAxisAndSlidesAlongIt() throws {
        let radius = 0.25, length = 1.2
        func drum(_ game: Game, of material: String, velocity: D3, spin: V3?) throws {
            var e = Entity(id: "drum", position: D3(0, radius, 0), scale: V3(Float(2 * radius), Float(2 * radius), Float(length)),
                           velocity: velocity,
                           body: Body(mass: 40, restitution: 0, angularVelocity: spin, shape: .cylinder,
                                      collider: ColliderSettings(axis: .z)))
            e.physicalMaterial = material
            try game.upsert(e)
        }
        func felt(_ game: Game) throws -> ContactMaterial {
            var cloth = PhysicalMaterial.preset(.stone)
            cloth.rolling = 0.05
            try Self.lay(game, cloth)
            return ContactMaterial(cloth, .preset(.stone))
        }
        // Across, on a cloth that sets the coefficient.
        let across = try Self.stage()
        _ = try felt(across)
        try drum(across, of: "stone", velocity: D3(1.2, 0, 0), spin: V3(0, 0, Float(-1.2 / radius)))
        XCTAssertLessThan(Self.settle(across, limit: 1200), 1200)
        let rolled = 3 * 1.2 * 1.2 / (4 * 0.05 * Self.gravity)
        XCTAssertEqual(across.entities["drum"]!.position.x, rolled, accuracy: rolled * 0.02)
        XCTAssertLessThan(abs(across.entities["drum"]!.position.z), 0.01)

        // Along, on the same cloth: friction alone, to 4 % over the forty ticks it lasts.
        let along = try Self.stage()
        let pair = try felt(along)
        try drum(along, of: "stone", velocity: D3(0, 0, 4), spin: nil)
        XCTAssertLessThan(Self.settle(along, limit: 600), 600)
        let slid = 16 / (2 * pair.friction * Self.gravity)
        XCTAssertEqual(along.entities["drum"]!.position.z, slid, accuracy: slid * 0.04)
        XCTAssertLessThan(abs(along.entities["drum"]!.position.x), 0.01)

        // Across with nothing set: a rubber drum on stone, on the line it touches along.
        let plain = try Self.stage()
        try drum(plain, of: "rubber", velocity: D3(0.6, 0, 0), spin: V3(0, 0, Float(-0.6 / radius)))
        let c = Self.roller(Self.pair(.rubber), radius: radius, length: length, load: 40 * Self.gravity).rolling
        XCTAssertLessThan(Self.settle(plain, limit: 2400), 2400)
        let derived = 3 * 0.36 / (4 * c * Self.gravity)
        XCTAssertEqual(plain.entities["drum"]!.position.x, derived, accuracy: derived * 0.02)
    }

    /// A rubber wheel carries a load on its axle and is driven by a motor of
    /// limited torque τ against a damper of d newtons per metre a second.
    /// Rolling resistance takes c N of the drive, so the wheel settles at
    /// v = (τ/R − c N) / d, and does not start at all below τ = c N R.
    func testAMotorDrivenWheelSettlesAtTheSpeedRollingResistanceLeavesIt() throws {
        let radius = 0.3, width = 0.2, wheel = 5.0, carried = 45.0, damping = 20.0
        let load = (wheel + carried) * Self.gravity
        let c = Self.roller(Self.pair(.rubber), radius: radius, length: width, load: load).rolling
        func run(torque: Double, ticks: Int) throws -> (speed: Double, travelled: Double, report: TurningReport) {
            let game = try Self.stage()
            var rim = Entity(id: "wheel", position: D3(0, radius, 0), scale: V3(Float(2 * radius), Float(2 * radius), Float(width)),
                             body: Body(mass: Float(wheel), restitution: 0, shape: .cylinder, collider: ColliderSettings(axis: .z)))
            rim.physicalMaterial = "rubber"
            try game.upsert(rim)
            try game.upsert(Entity(id: "carriage", position: D3(0, 1, 0), scale: V3(0.4, 0.2, 0.4),
                                   body: Body(mass: Float(carried), restitution: 0)))
            var axle = try game.joint(.hinge, a: "wheel", b: "carriage", anchor: D3(0, radius, 0), axis: D3(0, 0, 1))
            axle.angular[0].motor = Joint.Motor(velocity: -200, maxForce: torque)
            try game.setBodyJoint(axle, named: "axle")
            // The carriage is free to travel and to bear down on the wheel, and may not turn.
            var guide = try game.joint(.sixDOF, a: "carriage", anchor: D3(0, 1, 0))
            guide.linear = [Joint.Axis(.free, spring: Joint.Spring(stiffness: 0, damping: damping)), Joint.Axis(.free),
                            Joint.Axis(.locked)]
            guide.angular = [Joint.Axis(.locked), Joint.Axis(.locked), Joint.Axis(.locked)]
            try game.setBodyJoint(guide, named: "guide")
            game.step(ticks: ticks)
            let report = try XCTUnwrap(game.bodyReport("wheel")?.turning?.first { $0.on == "floor" })
            return (abs(game.entities["wheel"]!.velocity.x), abs(game.entities["wheel"]!.position.x), report)
        }
        let driven = try run(torque: 2 * c * load * radius, ticks: 1200)
        XCTAssertEqual(try XCTUnwrap(driven.report.load), load, accuracy: load * 0.02)
        XCTAssertEqual(driven.report.rolling, c, accuracy: c * 0.01)
        XCTAssertEqual(driven.speed, c * load / damping, accuracy: 0.02 * c * load / damping)
        let stalled = try run(torque: 0.5 * c * load * radius, ticks: 300)
        XCTAssertLessThan(stalled.travelled, 0.001)
        XCTAssertLessThan(stalled.speed, 1e-4)
    }

    /// A board on four balls presses each of them into the floor, and each
    /// resists rolling by what its share of the board makes of its patch.
    func testABallUnderAStackBearsItsShareAndResistsMore() throws {
        let radius = 0.25, own = 5.0, board = 200.0
        let game = try Self.stage()
        for (n, (x, z)) in [(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5), (0.5, 0.5)].enumerated() {
            try Self.roll(game, "ball\(n)", mass: Float(own), radius: radius, x: x, z: z)
        }
        try Self.roll(game, "bare", mass: Float(own), radius: radius, x: 4)
        try game.upsert(Entity(id: "board", position: D3(0, 2 * radius + 0.1, 0), scale: V3(1.6, 0.2, 1.6),
                               body: Body(mass: Float(board), restitution: 0)))
        game.step(ticks: 240)
        XCTAssertTrue(game.physicsSleeping)
        let pair = Self.pair(.rubber), load = (own + board / 4) * Self.gravity
        let pressed = Self.ball(pair, radius: radius, load: load), free = Self.ball(pair, radius: radius, load: own * Self.gravity)
        for n in 0..<4 {
            let report = try XCTUnwrap(game.bodyReport("ball\(n)")?.turning?.first { $0.on == "floor" })
            // Four supports under one rigid board do not share it evenly: here to within 3 %.
            let borne = try XCTUnwrap(report.load), share = Self.ball(pair, radius: radius, load: borne)
            XCTAssertEqual(borne, load, accuracy: load * 0.03)
            XCTAssertEqual(report.rolling, share.rolling, accuracy: share.rolling * 0.001)
            XCTAssertEqual(report.spin, share.spin, accuracy: share.spin * 0.001)
            XCTAssertEqual(try XCTUnwrap(report.patch), share.patch, accuracy: share.patch * 0.001)
            XCTAssertEqual(report.rolling, pressed.rolling, accuracy: pressed.rolling * 0.02)
        }
        let bare = try XCTUnwrap(game.bodyReport("bare")?.turning?.first)
        XCTAssertEqual(bare.rolling, free.rolling, accuracy: free.rolling * 0.01)
        XCTAssertGreaterThan(pressed.rolling / free.rolling, 1.3)
    }

    /// The `loaded` benchmark: everything rolls to rest, and of two rubber
    /// balls of one size the heavy one stops sooner by the ratio of their
    /// coefficients. With the patch sized by relief alone they stop together.
    func testTheLoadedBenchmarkStopsTheHeavySooner() throws {
        func run(without: Set<PhysicsChange>, ticks: Int) throws -> (light: Double, heavy: Double, asleep: Bool) {
            let (game, _) = try PhysicsBenchmark.loaded.build()
            game.physicsWorld.changes = PhysicsChanges(without: without)
            Self.settle(game, limit: ticks)
            return (game.entities["light"]!.position.z + 40, game.entities["heavy"]!.position.z + 40, game.physicsSleeping)
        }
        let now = try run(without: [], ticks: 1500), mat = Self.pair(.rubber, .rubber)
        XCTAssertTrue(now.asleep)
        for (travelled, mass) in [(now.light, 5.0), (now.heavy, 300)] {
            let c = Self.ball(mat, radius: 0.25, load: mass * Self.gravity).rolling, expected = 7 / (10 * c * Self.gravity)
            XCTAssertEqual(travelled, expected, accuracy: expected * 0.02, "\(mass) kg")
        }
        XCTAssertGreaterThan(now.light / now.heavy, 2.5)
        let before = try run(without: [.rollingLoad], ticks: 1200)
        XCTAssertEqual(before.light, before.heavy, accuracy: 0.001)
    }

    /// What the documents quote: a quarter-metre ball and a wheel of the
    /// same radius, twenty centimetres wide, each solid and of its own
    /// material, at rest on stone. Sized by relief alone the figures are the
    /// ones in the second column.
    func testTheDerivedCoefficientsOfStoneWoodRubberAndSteelOnStone() throws {
        let radius = 0.25, width = 0.2
        var lines = [String]()
        for (name, surface) in [("stone", FootstepSurface.stone), ("wood", .wood), ("rubber", .rubber), ("metal", .metal)] {
            for wheel in [false, true] {
                let game = try Self.stage()
                var body = Entity(id: "body", mesh: wheel ? "cube" : "sphere", position: D3(0, radius, 0),
                                  scale: V3(Float(2 * radius), Float(2 * radius), Float(wheel ? width : 2 * radius)),
                                  body: Body(restitution: 0, shape: wheel ? .cylinder : .sphere, solidFraction: 1,
                                             collider: wheel ? ColliderSettings(axis: .z) : nil))
                body.physicalMaterial = name
                try game.upsert(body)
                game.step(ticks: 90)
                let mass = Double(game.entities["body"]!.body!.mass), load = mass * Self.gravity, pair = Self.pair(surface)
                let report = try XCTUnwrap(game.bodyReport("body")?.turning?.first)
                let expected = wheel ? Self.roller(pair, radius: radius, length: width, load: load)
                    : Self.ball(pair, radius: radius, load: load)
                XCTAssertEqual(report.rolling, expected.rolling, accuracy: expected.rolling * 0.01, "\(name) \(wheel)")
                XCTAssertEqual(report.spin, expected.spin, accuracy: expected.spin * 0.01, "\(name) \(wheel)")
                let unloaded = wheel ? Self.roller(pair, radius: radius, length: width, load: 0) : Self.ball(pair, radius: radius, load: 0)
                lines.append(String(format: "%@ %@ %.1f kg  rolling %.5f (relief alone %.5f)  spin %.5f (%.5f)  patch %.2f mm",
                                    name, wheel ? "wheel" : "ball", mass, report.rolling, unloaded.rolling, report.spin,
                                    unloaded.spin, (report.patch ?? 0) * 1000))
            }
        }
        if ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_ROLLING"] != nil { print(lines.joined(separator: "\n")) }
        // Hard pairs are within a few hundredths of what relief alone gave. Rubber is not.
        let stone = Self.pair(.stone), rubber = Self.pair(.rubber)
        XCTAssertEqual(Self.ball(stone, radius: radius, load: 174 * Self.gravity).rolling
                       / Self.ball(stone, radius: radius, load: 0).rolling, 1, accuracy: 0.02)
        XCTAssertGreaterThan(Self.ball(rubber, radius: radius, load: 73 * Self.gravity).rolling
                             / Self.ball(rubber, radius: radius, load: 0).rolling, 1.4)
    }

    /// The load a patch is sized for is part of what a run carries, so a
    /// fork, a reload and four threads go on exactly as one run does.
    func testLoadedRollingReplaysAcrossThreadsAForkAndAReload() throws {
        func scene(threads: Int) throws -> Game {
            let game = try Self.stage(slope: atan(0.02))
            for n in 0..<6 {
                try Self.roll(game, "ball\(n)", of: n % 2 == 0 ? "rubber" : "wood", mass: Float(10 + 30 * n), radius: 0.2,
                              x: Double(n) * 0.9, z: Double(n % 3) - 1, speed: 0.6, slope: atan(0.02))
            }
            var drum = Entity(id: "drum", position: D3(-2, 0.25, 0), scale: V3(0.5, 0.5, 1.2), velocity: D3(0.4, 0, 0.3),
                              body: Body(mass: 40, restitution: 0, angularVelocity: V3(0, 2, -1), shape: .cylinder,
                                         collider: ColliderSettings(axis: .z)))
            drum.physicalMaterial = "rubber"
            try game.upsert(drum)
            game.physicsThreads = threads
            return game
        }
        let first = try scene(threads: 1), again = try scene(threads: 1), threaded = try scene(threads: 4)
        for game in [first, again, threaded] { game.step(ticks: 30) }
        let fork = try first.fork()
        let reloaded = Game(terrain: false)
        try reloaded.load(try first.save())
        for game in [first, again, threaded, fork, reloaded] { game.step(ticks: 120) }
        let saved = try first.save()
        XCTAssertEqual(try again.save(), saved, "a second run differs")
        XCTAssertEqual(try fork.save(), saved, "a fork differs")
        XCTAssertEqual(try reloaded.save(), saved, "a reloaded game differs")
        XCTAssertEqual(try threaded.save(), saved, "four threads differ from one")
    }
}
