import XCTest
@testable import Meridian

final class LiquidCouplingTests: XCTestCase {
    // One litre at x = -0.06, with 1 cm of clearance before the paddle.
    private var litre: LiquidSettings {
        LiquidSettings(size: V3(repeating: 1), spacing: 0.1,
                       fillMin: V3(0.39, 0.45, 0.45), fillMax: V3(0.49, 0.55, 0.55),
                       initialVelocity: V3(2, 0, 0), viscosity: 0)
    }

    private func impact(_ settings: LiquidSettings, body: Body = Body(),
                        yaw: Float = 0, origin: D3 = .zero, velocity: D3 = .zero) throws -> Game {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        var tank = Entity(id: "tank", position: origin, yaw: yaw)
        tank.liquid = settings
        try game.upsert(tank)
        let frame = Basis(tank)
        let paddle = Entity(id: "paddle", position: origin + frame.rotate(D3(0.1, 0, 0)),
                            scale: V3(0.2, 0.4, 0.4), yaw: yaw, velocity: frame.rotate(velocity), body: body)
        try game.upsert(paddle)
        return game
    }

    func testInheritedAndExplicitGravityRemainDistinctAcrossSnapshots() throws {
        let json = JSONEncoder()
        let decoded = try JSONDecoder().decode(LiquidSettings.self, from: Data("{}".utf8))
        XCTAssertNil(decoded.gravityOverride)
        XCTAssertNil(decoded.density)
        XCTAssertTrue(decoded.twoWay)
        XCTAssertEqual(decoded.gravity, V3(0, -9.80665, 0))
        let data = try json.encode(decoded)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(keys["gravity"])
        XCTAssertNil(keys["density"])
        var nominal = decoded
        nominal.gravity = decoded.gravity
        XCTAssertNotEqual(nominal, decoded)
        let override = try JSONDecoder().decode(LiquidSettings.self, from: json.encode(nominal))
        XCTAssertEqual(override.gravityOverride, decoded.gravity)
        for value: Float in [0, -1, .nan, .infinity, 20_001] {
            XCTAssertFalse(LiquidSettings(density: value).isValid)
        }

        let game = Game(terrain: false)
        game.physics.gravity = 1.625
        game.physics.waterDensity = 1025
        var tank = Entity(id: "tank", position: .zero, yaw: .pi / 2)
        tank.liquid = litre
        tank.liquid?.initialVelocity = .zero
        try game.upsert(tank)
        game.step()
        let report = try XCTUnwrap(game.liquidReport("tank"))
        XCTAssertEqual(report.gravity, D3(0, -1.625, 0))
        XCTAssertEqual(report.density, 1025)
        XCTAssertEqual(report.mass, 1.025, accuracy: 1e-6)
        XCTAssertEqual(report.momentum.y, -1.025 * 1.625 / 60, accuracy: 1e-5)
        XCTAssertEqual(report.potentialEnergy, report.mass * 1.625 * report.center.y, accuracy: 1e-8)
        let restored = Game(terrain: false)
        try restored.load(game.save())
        XCTAssertNil(restored.entities["tank"]?.liquid?.gravityOverride)
        let state = try XCTUnwrap(restored.liquidState("tank"))
        restored.physics.gravity = 0
        restored.step()
        let drift = try XCTUnwrap(restored.liquidState("tank"))
        XCTAssertEqual(drift.velocities[0].y, state.velocities[0].y, accuracy: 1e-5)
        tank.liquid?.gravity = V3(3, 0, 0)
        tank.liquid?.density = 840
        tank.liquid?.twoWay = false
        tank.liquid?.substeps = 4
        try restored.upsert(tank)
        XCTAssertEqual(restored.liquidState("tank"), drift)
        restored.step()
        let relative = try XCTUnwrap(restored.liquidReport("tank"))
        XCTAssertEqual(relative.gravity.z, 3, accuracy: 1e-6)
        XCTAssertEqual(relative.mass, 0.84, accuracy: 1e-6)
        XCTAssertEqual(relative.momentum.z, 0.84 * 3 / 60, accuracy: 1e-5)
        let copy = Game(terrain: false)
        try copy.load(restored.save())
        XCTAssertEqual(copy.entities["tank"]?.liquid, tank.liquid)
        copy.physics.gravity = 5
        copy.physics.waterDensity = 700
        XCTAssertEqual(copy.liquidReport("tank")?.density, 840)
        XCTAssertEqual(copy.liquidReport("tank")?.gravity, relative.gravity)
    }

    func testInelasticContactUsesEffectiveMassAndConservesMomentum() throws {
        for substeps in [1, 2, 4, 6] {
            for density: Float in [500, 1000, 1800] {
                var settings = litre
                settings.substeps = substeps
                settings.density = density
                let game = try impact(settings)
                let before = try XCTUnwrap(game.liquidReport("tank"))
                game.step()
                let fluid = try XCTUnwrap(game.liquidReport("tank"))
                let paddle = try XCTUnwrap(game.entities["paddle"])
                // With a 1 kg stationary body and no external force, the
                // common speed is 2m / (m+1), for parcel mass m.
                let common = 2 * before.mass / (before.mass + 1)
                XCTAssertEqual(paddle.velocity.x, common, accuracy: 0.00001)
                XCTAssertEqual(fluid.momentum.x / fluid.mass, common, accuracy: 0.00001)
                XCTAssertEqual((fluid.momentum + paddle.velocity - before.momentum).norm, 0, accuracy: 0.00001)
                XCTAssertEqual(fluid.kineticEnergy + 0.5 * paddle.velocity.x * paddle.velocity.x,
                               0.5 * (before.mass + 1) * common * common, accuracy: 0.00005)
            }
        }
    }

    func testOffCenterHitTransfersSpinInWorldSpace() throws {
        var settings = litre
        settings.fillMin.y += 0.1
        settings.fillMax.y += 0.1
        let game = try impact(settings, yaw: .pi / 2, origin: D3(1e12, 3, -1e12))
        let initial = try XCTUnwrap(game.liquidReport("tank"))
        game.step()
        let report = try XCTUnwrap(game.liquidReport("tank"))
        let body = try XCTUnwrap(game.entities["paddle"])
        let omega = D3(try XCTUnwrap(body.body?.angularVelocity))
        // I = m (0.2² + 0.4²) / 12 about the world X axis. The velocity
        // denominator includes (0.1 m)² / I in addition to both inverse masses.
        let inertia = 0.2 / 12
        let impulse = 2 / (1 + 1 + 0.01 / inertia)
        XCTAssertEqual(omega.x, impulse * 0.1 / inertia, accuracy: 0.0001)
        XCTAssertEqual(body.velocity.z, impulse, accuracy: 0.00001)
        XCTAssertEqual(report.angularMomentum.x + inertia * omega.x, initial.angularMomentum.x, accuracy: 0.00001)
        XCTAssertEqual((report.momentum + body.velocity - initial.momentum).norm, 0, accuracy: 0.00001)
        let energy = report.kineticEnergy + 0.5 * (body.velocity.z * body.velocity.z + inertia * omega.x * omega.x)
        XCTAssertLessThan(energy, initial.kineticEnergy)
    }

    func testMovingBodyTransfersMomentumBackToStationaryWater() throws {
        var settings = litre
        settings.initialVelocity = .zero
        let game = try impact(settings, body: Body(mass: 2), velocity: D3(-1.5, 0, 0))
        game.step()
        let report = try XCTUnwrap(game.liquidReport("tank"))
        let velocity = try XCTUnwrap(game.entities["paddle"]?.velocity.x)
        XCTAssertEqual(velocity, -1, accuracy: 0.00001)
        XCTAssertEqual(report.momentum.x + 2 * velocity, -3, accuracy: 0.00001)
        XCTAssertLessThan(report.kineticEnergy + velocity * velocity, 2.25)
    }

    func testSymmetricPairDoesNotAddAnOrderDependentSpin() throws {
        var settings = litre
        settings.fillMin.y = 0.4
        settings.fillMax.y = 0.6
        settings.substeps = 1
        let game = try impact(settings)
        game.step()
        let report = try XCTUnwrap(game.liquidReport("tank"))
        XCTAssertEqual(report.particles, 2)
        let paddle = try XCTUnwrap(game.entities["paddle"])
        // Two equal parcels straddling the centre share 4 kg·m/s with
        // the paddle. A single sequential pass would give it a spin.
        XCTAssertEqual(paddle.velocity.x, 4.0 / 3, accuracy: 1e-5)
        XCTAssertEqual(report.momentum.x + paddle.velocity.x, 4, accuracy: 1e-5)
        XCTAssertEqual(length(paddle.body?.angularVelocity ?? .zero), 0, accuracy: 1e-5)
    }

    func testFastPaddleCannotTransferMomentumPastTheFluidTravelLimit() throws {
        var settings = litre
        settings.initialVelocity = .zero
        settings.substeps = 1
        let game = try impact(settings, body: Body(mass: 100), velocity: D3(-6, 0, 0))
        game.step()
        let fluid = try XCTUnwrap(game.liquidReport("tank"))
        let paddle = try XCTUnwrap(game.entities["paddle"])
        XCTAssertEqual(fluid.peakSpeed, 0.48 * 0.1 * 60, accuracy: 1e-5)
        XCTAssertEqual(fluid.momentum.x + 100 * paddle.velocity.x, -600, accuracy: 1e-5)
    }

    func testPrescribedContactsTriggersAndPrerollNeverKickBodies() throws {
        for kind in [Body.Kind.dynamic, .kinematic, .trigger] {
            var settings = litre
            settings.twoWay = kind != .dynamic
            let game = try impact(settings, body: Body(kind: kind))
            game.step()
            XCTAssertEqual(game.entities["paddle"]?.velocity, .zero)
            let report = try XCTUnwrap(game.liquidReport("tank"))
            XCTAssertEqual(report.momentum.x, kind == .trigger ? 2 : 0, accuracy: 0.00001)
        }
        var free = litre
        free.collisions = false
        let disabled = try impact(free)
        disabled.step()
        XCTAssertEqual(disabled.entities["paddle"]?.velocity, .zero)
        XCTAssertEqual(try XCTUnwrap(disabled.liquidReport("tank")).momentum.x, 2, accuracy: 0.00001)
        let settled = try impact(litre)
        let original = settled.entities["paddle"]
        try settled.preRoll(ticks: 2)
        XCTAssertEqual(settled.tick, 0)
        XCTAssertEqual(settled.entities["paddle"], original)
        XCTAssertEqual(try XCTUnwrap(settled.liquidReport("tank")).momentum.x, 0, accuracy: 0.00001)
    }

    func testPlacingAColliderInStillWaterDoesNotCreateAKick() throws {
        var settings = litre
        settings.fillMin.x = 0.5
        settings.fillMax.x = 0.6
        settings.initialVelocity = .zero
        let game = try impact(settings)
        game.step()
        let report = try XCTUnwrap(game.liquidReport("tank"))
        XCTAssertEqual(report.center.x, -0.05, accuracy: 1e-6)
        XCTAssertEqual(report.kineticEnergy, 0, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(game.entities["paddle"]).velocity.norm, 0, accuracy: 1e-6)
    }

    func testOneTickSlideSweepsRootAndAttachedPaddlesWithoutLeavingVelocity() throws {
        for attached in [false, true] {
            let game = Game(terrain: false)
            var tank = Entity(id: "tank", position: .zero)
            tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1, fillMin: V3(repeating: 0.45),
                                         fillMax: V3(repeating: 0.55), gravity: .zero)
            try game.upsert(tank)
            let paddle = V3(0.005, 0.4, 0.4), height: Double = attached ? 1.4 : 0
            try game.upsert(Entity(id: "rail", position: D3(-0.3, height, 0),
                                   scale: attached ? V3(repeating: 1) : paddle, body: Body(kind: .kinematic)))
            if attached {
                try game.upsert(Entity(id: "fin", position: D3(0, -height, 0), scale: paddle, parent: "rail", solid: true))
            }
            try game.slide(Slide(target: "rail", to: D3(0.3, height, 0), duration: 1))
            let id = attached ? "fin" : "rail"
            let before = try XCTUnwrap(game.worldEntity(id))
            XCTAssertEqual(game.oceanMotion(of: before, clock: game.poseClock).linear, .zero)
            game.step()
            let result = try XCTUnwrap(game.liquidReport("tank"))
            XCTAssertEqual(result.center.x, 0.3525, accuracy: 1e-5)
            XCTAssertGreaterThan(result.momentum.x, 0)
            XCTAssertNil(game.slides["rail"])
            XCTAssertEqual(game.entities["rail"]?.velocity, .zero)
            let after = try XCTUnwrap(game.worldEntity(id))
            XCTAssertEqual(game.oceanMotion(of: after, clock: game.poseClock).linear, .zero)
            let saved = try game.fork()
            game.step()
            saved.step()
            XCTAssertEqual(game.liquidState("tank"), saved.liquidState("tank"))
        }
    }

    func testWeldedPaddleAppliesTorqueAboutTheRootAndUsesTheStruckMaterial() throws {
        func hit(_ surface: FootstepSurface) throws -> (Game, Basis) {
            let game = Game(terrain: false)
            game.physics.gravity = 0
            var tank = Entity(id: "tank", position: D3(1e9, 4, -1e9), yaw: .pi / 2)
            tank.liquid = litre
            tank.liquid?.substeps = 1
            let frame = Basis(tank)
            try game.upsert(tank)
            try game.upsert(Entity(id: "shaft", position: tank.position + frame.rotate(D3(0.1,0.7,0)),
                                    scale: V3(repeating: 0.2), yaw: tank.yaw, body: Body(), surface: .wood))
            try game.upsert(Entity(id: "blade", position: D3(0,-3.5,0), scale: V3(1,2,2),
                                    parent: "shaft", solid: true, surface: surface))
            game.step()
            return (game, frame)
        }
        let (game, frame) = try hit(.metal)
        XCTAssertEqual(game.dynamicOwner(of: "blade"), "shaft")
        let shaft = try XCTUnwrap(game.entities["shaft"])
        let inertia = (0.2 * 0.2 + 0.2 * 0.2) / 12
        let impulse = 2 / (1 + 1 + 0.7 * 0.7 / inertia)
        let linear = frame.inverse(shaft.velocity)
        let spin = frame.inverse(D3(try XCTUnwrap(shaft.body?.angularVelocity)))
        XCTAssertEqual(linear.x, impulse, accuracy: 1e-5)
        XCTAssertEqual(spin.z, 0.7 * impulse / inertia, accuracy: 1e-5)
        XCTAssertEqual(game.entities["blade"]?.velocity, .zero)
        let fluid = try XCTUnwrap(game.liquidReport("tank"))
        XCTAssertEqual((shaft.velocity + fluid.momentum - frame.rotate(D3(2,0,0))).norm, 0, accuracy: 1e-5)
        let work = try XCTUnwrap(game.liquidState("tank")?.dissipation)
        let final = fluid.kineticEnergy + 0.5 * (linear.x * linear.x + inertia * spin.z * spin.z)
        XCTAssertEqual(work.energy, 2 - final, accuracy: 1e-5)
        let (soft, _) = try hit(.rubber)
        XCTAssertGreaterThan(work.coupling, 10 * (try XCTUnwrap(soft.liquidState("tank")?.dissipation)).coupling)
    }

    func testTwoWeldedBladesShareOneMassAndCancelOppositeTorques() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        var tank = Entity(id: "tank", position: .zero)
        tank.liquid = litre
        tank.liquid?.fillMin.y = 0.4
        tank.liquid?.fillMax.y = 0.6
        tank.liquid?.substeps = 1
        try game.upsert(tank)
        try game.upsert(Entity(id: "shaft", position: D3(0.8,0,0), scale: V3(repeating: 0.2), body: Body()))
        for sign in [-1.0, 1.0] {
            try game.upsert(Entity(id: "blade \(sign)", position: D3(-3.5,0.25 * sign,0),
                                    scale: V3(1,0.425,1), parent: "shaft", solid: true))
        }
        game.step()
        let root = try XCTUnwrap(game.entities["shaft"])
        XCTAssertEqual(root.velocity.x, 4.0 / 3, accuracy: 1e-5)
        XCTAssertLessThan(length(root.body?.angularVelocity ?? .zero), 1e-5)
        let report = try XCTUnwrap(game.liquidReport("tank"))
        XCTAssertEqual(root.velocity.x + report.momentum.x, 4, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(game.liquidState("tank")?.dissipation).energy, 4.0 / 3, accuracy: 1e-5)
    }

    func testFallingBlockDisplacesWaterWithoutSpendingItsImpactEnergyTwice() throws {
        let game = Game(terrain: false)
        var tank = Entity(id: "pool", position: .zero)
        tank.liquid = LiquidSettings(size: V3(repeating: 0.8), spacing: 0.08,
                                     fillMax: V3(1, 0.5, 1), viscosity: 0.08, iterations: 4)
        try game.upsert(tank)
        try game.upsert(Entity(id: "float", position: D3(0, 0.24, 0), scale: V3(repeating: 0.24),
                               body: Body(mass: 2, restitution: 0)))
        let initial = try XCTUnwrap(game.bodyReport("float"))
        game.step(ticks: 9)
        let falling = try XCTUnwrap(game.bodyReport("float"))
        XCTAssertLessThan(falling.velocity.y, -1.4)
        game.step()
        let impact = try XCTUnwrap(game.bodyReport("float"))
        let pool = try XCTUnwrap(game.liquidReport("pool"))
        XCTAssertEqual(pool.tick, impact.tick)
        XCTAssertEqual(pool.particles, 500)
        XCTAssertGreaterThan(impact.velocity.y, falling.velocity.y)
        // The contact can spend the block's fall energy once. Reusing its
        // prescribed sweep as fluid velocity used to create 17 J in the pool.
        XCTAssertLessThan(pool.kineticEnergy, initial.potentialEnergy - impact.potentialEnergy)
        game.step(ticks: 30)
        let settled = try XCTUnwrap(game.bodyReport("float"))
        XCTAssertGreaterThan(settled.position.y, 0)
        XCTAssertLessThan(settled.position.y, 0.15)
        XCTAssertLessThan(abs(settled.velocity.y), 0.5)
    }

    func testSurgingPoolReplaysThroughDynamicContact() throws {
        let settings = LiquidSettings(size: V3(1.6, 0.8, 0.8), spacing: 0.1,
                                      fillMax: V3(0.4, 0.65, 1), initialVelocity: V3(1.5, 0, 0))
        let game = try impact(settings, body: Body(mass: 14))
        game.physics.gravity = 9.80665
        game.step(ticks: 7)
        let copy = try game.fork()
        game.step(ticks: 6)
        XCTAssertGreaterThan(try XCTUnwrap(game.entities["paddle"]).velocity.x, 0.2)
        for _ in 0..<12 { copy.advance(Input(), seconds: 1 / 120) }
        XCTAssertEqual(game.liquidState("tank"), copy.liquidState("tank"))
        XCTAssertEqual(game.entities["paddle"], copy.entities["paddle"])
        XCTAssertTrue(try XCTUnwrap(game.liquidState("tank")).valid(for: settings))
        XCTAssertEqual(try game.save(), try copy.save())
    }
}
