import XCTest
@testable import Meridian

/// Regression tests for `PhysicsChange.rolled` and `PhysicsChange.downslope`:
/// `rolled` measures a sphere, capsule or cylinder's turning speed in
/// `PhysicsRest.settle` from its exact furthest surface speed about the
/// current angular-velocity axis instead of `angular.norm * half.norm`, and
/// `downslope` refuses to sleep a free body on a sloped contact whose post-`atRest`
/// velocity accelerates strictly downhill over consecutive quiet ticks.
final class RolledSleepTests: XCTestCase {
    private static func unit(_ v: D3) -> D3 { v / v.norm }

    private static func rigidBody(shape: Body.Shape, scale: V3, axis: ColliderSettings.Axis? = nil,
                                  rotation: Quaternion = Quaternion(axis: unit(D3(1, 2, -1)), angle: 0.73),
                                  angularVelocity: V3) -> RigidBody {
        let collider = axis.map { ColliderSettings(axis: $0) }
        var entity = Entity(id: "b", mesh: shape == .sphere ? "sphere" : "cube", position: .zero, scale: scale,
                            body: Body(mass: 5, restitution: 0, angularVelocity: angularVelocity,
                                       shape: shape, collider: collider))
        entity.rotation = rotation
        return RigidBody(entity)
    }

    private static func restTick(of game: Game, limit: Int) -> Int? {
        for tick in 1...limit {
            game.step()
            if game.physicsSleeping { return tick }
        }
        return nil
    }

    func testSurfaceTurnSpeedMatchesExactGeometry() {
        let omega = D3(0.4, -0.9, 0.7)
        let rate = omega.norm

        // Sphere: r * |ω|, even under non-uniform scale where radius = half.min().
        let ball = Self.rigidBody(shape: .sphere, scale: V3(repeating: 0.84), angularVelocity: V3(omega))
        XCTAssertEqual(ball.surfaceTurnSpeed, 0.42 * rate, accuracy: 1e-6)
        XCTAssertEqual(ball.motion.angular.norm * ball.half.norm, 0.42 * 3.0.squareRoot() * ball.motion.angular.norm, accuracy: 1e-6)
        let flatBall = Self.rigidBody(shape: .sphere, scale: V3(1.0, 0.84, 1.2), angularVelocity: V3(omega))
        XCTAssertEqual(flatBall.surfaceTurnSpeed, 0.42 * flatBall.motion.angular.norm, accuracy: 1e-6)
        let still = Self.rigidBody(shape: .sphere, scale: V3(repeating: 0.84), angularVelocity: .zero)
        XCTAssertEqual(still.surfaceTurnSpeed, 0)

        // Box: unchanged half-diagonal bound.
        let box = Self.rigidBody(shape: .box, scale: V3(0.4, 0.6, 1.0), angularVelocity: V3(omega))
        XCTAssertEqual(box.surfaceTurnSpeed, box.motion.angular.norm * box.half.norm, accuracy: 1e-12)

        // 2:1 capsule (r = 0.2, core half = 0.2, total length = 0.8) across all axes.
        let rotation = Quaternion(axis: Self.unit(D3(0.3, -0.7, 0.648)), angle: 1.1)
        for axis in ColliderSettings.Axis.allCases {
            var scale = V3(repeating: 0.4)
            scale[axis.index] = 0.8
            let probe = Self.rigidBody(shape: .capsule, scale: scale, axis: axis, rotation: rotation, angularVelocity: V3(omega))
            let a = probe.basis[axis.index]

            // Pure roll about the symmetry axis: r * |ω| (2.45× smaller than half.norm * |ω|).
            let spin = Self.rigidBody(shape: .capsule, scale: scale, axis: axis, rotation: rotation, angularVelocity: V3(a * 0.25))
            XCTAssertEqual(spin.surfaceTurnSpeed, 0.2 * spin.motion.angular.norm, accuracy: 1e-6)
            XCTAssertEqual(spin.motion.angular.norm * spin.half.norm, 0.2 * 6.0.squareRoot() * spin.motion.angular.norm, accuracy: 1e-6)

            // Pure tumble perpendicular to the symmetry axis: (h + r) * |ω|.
            let u = probe.basis[(axis.index + 1) % 3]
            let tumble = Self.rigidBody(shape: .capsule, scale: scale, axis: axis, rotation: rotation, angularVelocity: V3(u * 0.25))
            XCTAssertEqual(tumble.surfaceTurnSpeed, 0.4 * tumble.motion.angular.norm, accuracy: 1e-6)

            // General rotation vs dense brute-force sampling over both hemispheres.
            let w = probe.motion.angular
            var best = 0.0
            for i in 0...360 {
                let phi = Double(i) * .pi / 360
                let sp = sin(phi), cp = cos(phi)
                for j in 0..<720 {
                    let theta = Double(j) * 2 * .pi / 720
                    let p = a * 0.2 + D3(sp * cos(theta), cp, sp * sin(theta)) * 0.2
                    best = max(best, w.crossed(with: p).norm)
                }
            }
            XCTAssertEqual(probe.surfaceTurnSpeed, best, accuracy: 1e-4)
        }

        // Cylinder (r = 0.3, half = 0.5) in both regimes and on the boundary r * across == h * |spin|.
        for axis in ColliderSettings.Axis.allCases {
            var scale = V3(repeating: 0.6)
            scale[axis.index] = 1.0
            let ref = Self.rigidBody(shape: .cylinder, scale: scale, axis: axis, rotation: rotation, angularVelocity: .zero)
            let a = ref.basis[axis.index], u = ref.basis[(axis.index + 1) % 3], v = ref.basis[(axis.index + 2) % 3]
            let cases: [(Double, Double)] = [
                (1.0, 0.0),   // pure spin: r * |ω|
                (0.0, 1.0),   // pure tumble: hypot(h, r) * |ω|
                (0.3, 1.0),   // radial > axial -> rate * hypot(h, r)
                (2.0, 0.4),   // radial < axial -> h * across + r * |spin|
                (0.6, 1.0)    // exact boundary: 0.3 * 1.0 == 0.5 * 0.6
            ]
            for (s, t) in cases {
                let body = Self.rigidBody(shape: .cylinder, scale: scale, axis: axis, rotation: rotation, angularVelocity: V3(a * s + u * t))
                let w = body.motion.angular
                var best = 0.0
                for j in 0..<4096 {
                    let theta = Double(j) * 2 * .pi / 4096
                    let p = a * 0.5 + (u * cos(theta) + v * sin(theta)) * 0.3
                    best = max(best, w.crossed(with: p).norm)
                }
                XCTAssertEqual(body.surfaceTurnSpeed, best, accuracy: 1e-5, "\(axis) (\(s), \(t))")
            }
        }

        // Degenerate zero-radius cylinder stays finite and returns half * across.
        let rodShape = ColliderShape(form: .cylinder(axis: 1, half: 0.5, radius: 0), half: D3(0, 0.5, 0),
                                     gyration: D3(1, 1, 1), volume: 1)
        let rod = RigidBody(Entity(id: "rod", position: .zero, body: Body(mass: 1, angularVelocity: V3(0.3, 2.0, 0.4))), shape: rodShape)
        XCTAssertTrue(rod.surfaceTurnSpeed.isFinite)
        XCTAssertEqual(rod.surfaceTurnSpeed, 0.5 * 0.5, accuracy: 1e-6)
    }

    /// A 2:1 capsule or sphere rolling below both `PhysicsRest.slow` (0.04 m/s)
    /// and 0.05 m/s at its actual surface begins its rest count immediately
    /// when `rolled` is on, whereas `half.norm` rejects it until it slows by
    /// another √6 (capsule) or √3 (sphere).
    func testSlowRollingCapsuleAndSphereCountTowardSleepImmediately() throws {
        func stage(shape: Body.Shape, speed: Double, radius: Double, without: Set<PhysicsChange>) throws -> Game {
            let game = Game(terrain: false)
            game.physicsWorld.changes = PhysicsChanges(without: without)
            var felt = PhysicalMaterial.preset(.stone)
            felt.rolling = 0.05
            try game.setPhysicalMaterial(felt, named: "felt")
            var floor = Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true)
            floor.physicalMaterial = "felt"
            try game.upsert(floor)
            let scale = shape == .capsule ? V3(Float(2 * radius), Float(2 * radius), Float(4 * radius)) : V3(repeating: Float(2 * radius))
            let collider = shape == .capsule ? ColliderSettings(axis: .z) : nil
            let body = Body(mass: 10, restitution: 0, angularVelocity: V3(0, 0, Float(-speed / radius)),
                            shape: shape, collider: collider)
            try game.upsert(Entity(id: "roller", mesh: shape == .sphere ? "sphere" : "cube",
                                   position: D3(0, radius, 0), scale: scale, velocity: D3(speed, 0, 0), body: body))
            return game
        }

        // Capsule: v = 0.036 m/s, surfaceTurnSpeed = 0.036 < 0.05, |ω|*half.norm = 0.088 > 0.05.
        let capOn = try stage(shape: .capsule, speed: 0.036, radius: 0.2, without: [])
        let capOff = try stage(shape: .capsule, speed: 0.036, radius: 0.2, without: [.rolled])
        capOn.step(); capOff.step()
        XCTAssertNotNil(capOn.physicsRest.samples["roller"], "capsule should begin counting under rolled")
        XCTAssertNil(capOff.physicsRest.samples["roller"], "half.norm rejects capsule at 0.036 m/s without rolled")
        let restOn = try XCTUnwrap(Self.restTick(of: capOn, limit: 60))
        let restOff = try XCTUnwrap(Self.restTick(of: capOff, limit: 60))
        XCTAssertEqual(restOn + 1, PhysicsRest.interval)
        XCTAssertGreaterThan(restOff, restOn)

        // Sphere: v = 0.036 m/s, surfaceTurnSpeed = 0.036 < 0.05, |ω|*half.norm = 0.062 > 0.05.
        let ballOn = try stage(shape: .sphere, speed: 0.036, radius: 0.2, without: [])
        let ballOff = try stage(shape: .sphere, speed: 0.036, radius: 0.2, without: [.rolled])
        ballOn.step(); ballOff.step()
        XCTAssertNotNil(ballOn.physicsRest.samples["roller"])
        XCTAssertNil(ballOff.physicsRest.samples["roller"])

        // Fork and save/load preserve `without: [.rolled]`.
        let src = try stage(shape: .capsule, speed: 0.036, radius: 0.2, without: [.rolled])
        src.step()
        let fork = try src.fork()
        let loaded = Game(terrain: false)
        loaded.physicsWorld.changes = src.physicsWorld.changes
        try loaded.load(src.save())
        for g in [src, fork, loaded] { g.step(ticks: 30) }
        XCTAssertEqual(try fork.save(), try src.save())
        XCTAssertEqual(try loaded.save(), try src.save())
    }

    /// A capsule rolling uphill onto a slope well above the rolling-resistance
    /// angle (tan = 0.05, ~2.9°) or starting from rest on it still rolls away
    /// instead of sleeping, and a capsule turning faster than 0.05 m/s at its
    /// surface stays awake.
    func testFastSpinAndSteepSlopeCapsuleDoNotFreeze() throws {
        let slope = atan(0.05), r = 0.2
        let up = D3(sin(slope), cos(slope), 0), tangent = D3(cos(slope), -sin(slope), 0)
        for v0 in [0.0, -0.3] {
            let game = Game(terrain: false)
            var floor = Entity(id: "floor", position: up * -0.5, scale: V3(400, 1, 400), solid: true)
            floor.rotation = Quaternion(axis: D3(0, 0, 1), angle: -slope)
            try game.upsert(floor)
            try game.upsert(Entity(id: "cap", mesh: "cube", position: up * r,
                                   scale: V3(Float(2 * r), Float(2 * r), Float(4 * r)),
                                   velocity: tangent * v0,
                                   body: Body(mass: 10, restitution: 0, angularVelocity: V3(0, 0, Float(-v0 / r)),
                                              shape: .capsule, collider: ColliderSettings(axis: .z))))
            XCTAssertNil(Self.restTick(of: game, limit: 300), "v0=\(v0) should roll away")
            XCTAssertGreaterThan(game.entities["cap"]!.position.x, 2.0)
        }

        // Upright capsule spinning about its own axis at surface speed 0.20 m/s > 0.05 stays awake.
        let flat = Game(terrain: false)
        try flat.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        try flat.upsert(Entity(id: "cap", mesh: "cube", position: D3(0, 0.4, 0), scale: V3(0.4, 0.8, 0.4),
                               body: Body(mass: 10, restitution: 0, angularVelocity: V3(0, 1.0, 0),
                                          shape: .capsule, collider: ColliderSettings(axis: .y))))
        flat.step(ticks: 30)
        XCTAssertFalse(flat.physicsSleeping)
    }

    /// Without `downslope`, enabling `rolled` mid-run on `landscape` `k = 62` lets
    /// capsule `b070` sleep at tick 1,128 during a shallow turnaround (ticks
    /// 1,104–1,127). With `downslope` on, `b070` keeps rolling past that apex
    /// instead of freezing mid-turnaround.
    func testLandscapeK62DoesNotFreezeAtTurnaroundUnderDownslope() throws {
        try skipUnlessRecordedHere()
        let (off, _) = try PhysicsBenchmark.landscape.build()
        var physics = WorldPhysics()
        physics.gravity = WorldPhysics.standardGravity * (1 + 62 * 1e-6)
        off.physics = physics
        off.physicsWorld.changes = PhysicsChanges(without: [.rolled, .downslope, .stacked, .paired, .islandTOI])
        XCTAssertNil(Self.restTick(of: off, limit: 1000))
        let rolledOnly = try off.fork()
        rolledOnly.physicsWorld.changes = PhysicsChanges(without: [.downslope, .stacked, .paired, .islandTOI])
        let frozen = try XCTUnwrap(Self.restTick(of: rolledOnly, limit: 200))
        XCTAssertEqual(1000 + frozen, 1128)
        let both = try off.fork()
        both.physicsWorld.changes = PhysicsChanges(without: [.stacked, .paired, .islandTOI])
        XCTAssertNil(Self.restTick(of: both, limit: 200), "downslope should not freeze b070 at its tick-1128 turnaround")
        XCTAssertNil(Self.restTick(of: off, limit: 200))
    }

    private static func stageRamp(shape: Body.Shape, slopeTan: Double, speed: Double, rolling: Double? = nil,
                                  friction: Float = 0.5, axis: ColliderSettings.Axis? = nil,
                                  alignToSlope: Bool = false, drop: Double = 0,
                                  without: Set<PhysicsChange> = []) throws -> (Game, D3) {
        let slope = atan(slopeTan)
        let radius = shape == .box ? 0.5 : (axis == .y ? 0.4 : 0.2)
        let up = D3(sin(slope), cos(slope), 0), down = D3(cos(slope), -sin(slope), 0)
        let game = Game(terrain: false)
        game.physicsWorld.changes = PhysicsChanges(without: without)
        if let rolling {
            var mat = PhysicalMaterial.preset(.stone)
            mat.rolling = rolling
            mat.friction = Double(friction)
            try game.setPhysicalMaterial(mat, named: "rampMat")
        }
        var floor = Entity(id: "floor", position: up * -0.5, scale: V3(400, 1, 400),
                           body: Body(kind: .kinematic, restitution: 0, friction: friction))
        floor.rotation = Quaternion(axis: D3(0, 0, 1), angle: -slope)
        if rolling != nil { floor.physicalMaterial = "rampMat" }
        try game.upsert(floor)
        var scale: V3 = shape == .box ? V3(1, 1, 1) : V3(repeating: 0.4)
        if let axis { scale[axis.index] = 0.8 }
        let omega: V3 = (shape == .box || alignToSlope) ? .zero : V3(0, 0, Float(-speed / radius))
        var entity = Entity(id: "body", mesh: shape == .sphere ? "sphere" : "cube",
                            position: up * (radius + drop), scale: scale, velocity: down * speed,
                            body: Body(mass: 10, restitution: 0, friction: friction, angularVelocity: omega,
                                       shape: shape, collider: axis.map { ColliderSettings(axis: $0) }))
        if alignToSlope { entity.rotation = Quaternion(axis: D3(0, 0, 1), angle: -slope) }
        try game.upsert(entity)
        return (game, down)
    }

    /// Spheres, capsules and cylinders entering or released at the apex of a
    /// turnaround on tan 0.01, 0.02 and 0.05 stone slopes (plus a shallow
    /// tan 0.005 stone slope above stone's c_r ≈ 0.0014) keep rolling downhill
    /// under `downslope`, rather than freezing inside the 24-tick sleep window.
    func testRoundBodiesAtTurnaroundApexOnStoneKeepRolling() throws {
        let shapes: [(String, Body.Shape, ColliderSettings.Axis?)] = [
            ("sphere", .sphere, nil),
            ("capsule", .capsule, .z),
            ("cylinder", .cylinder, .z)
        ]
        for (name, shape, axis) in shapes {
            for slopeTan in [0.005, 0.01, 0.02, 0.05] {
                for v0 in [-0.3, -0.05, -0.025, -0.015, 0.0] {
                    let (game, down) = try Self.stageRamp(shape: shape, slopeTan: slopeTan, speed: v0, axis: axis)
                    XCTAssertNil(Self.restTick(of: game, limit: 900), "\(name) tan=\(slopeTan) v0=\(v0) froze on stone")
                    let end = try XCTUnwrap(game.entities["body"])
                    XCTAssertGreaterThan(end.velocity.projected(on: down), 0.1,
                                         "\(name) tan=\(slopeTan) v0=\(v0) did not accelerate downhill")
                }
            }
            // Without `downslope`, each shape freezes inside the turnaround on tan 0.01 at v0 = -0.015.
            let (legacy, _) = try Self.stageRamp(shape: shape, slopeTan: 0.01, speed: -0.015, axis: axis, without: [.downslope])
            XCTAssertNotNil(Self.restTick(of: legacy, limit: 120), "\(name) tan=0.01 v0=-0.015 should reproduce pre-downslope freeze")
        }
    }

    /// The same round bodies on felt (rolling = 0.05) at tan 0.02 sleep both
    /// from rest and after rolling uphill into a turnaround, while a box on a
    /// slope below its friction angle, a capsule aligned along the slope, and an
    /// upright cylinder also sleep.
    func testHeldBodiesOnSlopesAndHollowsSleep() throws {
        let shapes: [(String, Body.Shape, ColliderSettings.Axis?)] = [
            ("sphere", .sphere, nil),
            ("capsule", .capsule, .z),
            ("cylinder", .cylinder, .z)
        ]
        for (name, shape, axis) in shapes {
            for v0 in [0.0, -0.02, -0.3] {
                let (game, _) = try Self.stageRamp(shape: shape, slopeTan: 0.02, speed: v0, rolling: 0.05, axis: axis)
                XCTAssertNotNil(Self.restTick(of: game, limit: 240), "\(name) on felt tan=0.02 v0=\(v0) failed to sleep")
            }
        }
        // Box on slopes below friction angle (0.20 and 0.45 with μ = 0.50).
        for slopeTan in [0.20, 0.45] {
            let (box, _) = try Self.stageRamp(shape: .box, slopeTan: slopeTan, speed: 0, friction: 0.5, alignToSlope: true)
            XCTAssertNotNil(Self.restTick(of: box, limit: 120), "box on tan=\(slopeTan) failed to sleep")
        }
        // Capsule lying along the slope and cylinder standing upright on tan 0.02 stone.
        let (along, _) = try Self.stageRamp(shape: .capsule, slopeTan: 0.02, speed: 0, axis: .x, alignToSlope: true)
        XCTAssertNotNil(Self.restTick(of: along, limit: 120), "capsule aligned along slope failed to sleep")
        let (upright, _) = try Self.stageRamp(shape: .cylinder, slopeTan: 0.02, speed: 0, axis: .y, alignToSlope: true)
        XCTAssertNotNil(Self.restTick(of: upright, limit: 120), "upright cylinder on tan=0.02 failed to sleep")

        // Sphere on flat stone ground sleeps.
        let (flat, _) = try Self.stageRamp(shape: .sphere, slopeTan: 0, speed: 0)
        XCTAssertNotNil(Self.restTick(of: flat, limit: 60), "sphere on flat ground failed to sleep")

        // Sphere in a shallow ±0.05 stone V-hollow sleeps at the crease.
        let hollow = Game(terrain: false)
        let slope = atan(0.05), r = 0.2
        for sgn in [-1.0, 1.0] {
            let angle = sgn * slope
            let up = D3(-sin(angle), cos(angle), 0)
            var plane = Entity(id: sgn < 0 ? "left" : "right",
                               position: D3(sgn * 5 * cos(slope), 5 * sin(slope), 0) - up * 0.5,
                               scale: V3(10, 1, 10), solid: true)
            plane.rotation = Quaternion(axis: D3(0, 0, 1), angle: angle)
            try hollow.upsert(plane)
        }
        try hollow.upsert(Entity(id: "ball", mesh: "sphere", position: D3(0, r / cos(slope), 0),
                                 scale: V3(repeating: Float(2 * r)), velocity: D3(0.05, 0, 0),
                                 body: Body(mass: 10, restitution: 0, shape: .sphere)))
        XCTAssertNotNil(Self.restTick(of: hollow, limit: 120), "sphere in V-hollow failed to sleep")
    }

    /// `downhill` streak persists across `fork()` and `save()`/`load()` mid-window,
    /// clears once asleep, and `downslope` rejects a sleeping sample with `downhill` set.
    func testDownslopePersistsDownhillStreakAndValidatesSavedSample() throws {
        let (src, _) = try Self.stageRamp(shape: .sphere, slopeTan: 0.01, speed: -0.015)
        src.step(ticks: 18)
        let sample = try XCTUnwrap(src.physicsRest.samples["body"])
        XCTAssertGreaterThanOrEqual(sample.downhill ?? 0, PhysicsRest.downhillRun)
        let fork = try src.fork()
        let saved = try src.save()
        let loaded = Game(terrain: false)
        try loaded.load(saved)
        XCTAssertEqual(loaded.physicsRest.samples["body"]?.downhill, sample.downhill)
        for g in [src, fork, loaded] { g.step(ticks: 24) }
        XCTAssertFalse(src.physicsSleeping)
        XCTAssertEqual(try fork.save(), try src.save())
        XCTAssertEqual(try loaded.save(), try src.save())

        // A sleeping body's sample omits `downhill`, and injecting one fails validation.
        let (felt, _) = try Self.stageRamp(shape: .sphere, slopeTan: 0.02, speed: 0, rolling: 0.05)
        XCTAssertNotNil(Self.restTick(of: felt, limit: 60))
        XCTAssertNil(felt.physicsRest.samples["body"]?.downhill)
        let feltData = try felt.save()
        XCTAssertFalse(String(decoding: feltData, as: UTF8.self).contains("\"downhill\""))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: feltData) as? [String: Any])
        var rest = try XCTUnwrap(json["physicsRest"] as? [String: Any])
        var samples = try XCTUnwrap(rest["samples"] as? [String: [String: Any]])
        samples["body"]?["downhill"] = 1
        rest["samples"] = samples
        json["physicsRest"] = rest
        XCTAssertThrowsError(try loaded.load(JSONSerialization.data(withJSONObject: json)))
    }

    /// Leaving `downslope` out reproduces the `rolled` checksums bit for bit, and
    /// leaving both `rolled` and `downslope` out reproduces `dc4aa8d` bit for bit.
    func testWithoutRolledReproducesPreRolledChecksumsBitForBit() throws {
        try skipUnlessRecordedHere()
        let pinned120: [(PhysicsBenchmark, String)] = [
            (.landscape, "2732cb9bec52949c"),
            (.crowd, "4a6fba6885b8820e"),
            (.mound, "93e9c518ff4bf36"),
            (.loaded, "78fd2fe35d716497")
        ]
        for (scene, bytes) in pinned120 {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: [.rolled, .downslope, .stacked, .paired, .islandTOI]).checksum, bytes, scene.rawValue)
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: [.downslope, .stacked, .paired, .islandTOI]).checksum, bytes, "\(scene.rawValue) no downslope")
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: [.stacked, .paired, .islandTOI]).checksum, bytes, "\(scene.rawValue) before stacked")
        }
        let rollersBeforeRolled = try PhysicsBenchmark.rollers.run(ticks: 1500, timed: false, without: [.rolled, .downslope])
        XCTAssertEqual(rollersBeforeRolled.restTick, 1347)
        XCTAssertEqual(rollersBeforeRolled.checksum, "ef739ea9619a518")
        let rollersBeforeDownslope = try PhysicsBenchmark.rollers.run(ticks: 1500, timed: false, without: [.downslope])
        XCTAssertEqual(rollersBeforeDownslope.restTick, 1346)
        XCTAssertEqual(rollersBeforeDownslope.checksum, "ef739ea9619a518")
    }
}
