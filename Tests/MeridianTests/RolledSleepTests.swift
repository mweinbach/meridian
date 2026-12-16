import XCTest
@testable import Meridian

/// Regression tests for `PhysicsChange.rolled`: `PhysicsRest.settle` measures a
/// sphere, capsule or cylinder's turning speed from its exact furthest surface
/// speed about the current angular-velocity axis instead of its bounding-box
/// half-diagonal (`angular.norm * half.norm`).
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

    /// On `landscape` `k = 62`, the lone 2:1 capsule `b070` stays awake past
    /// tick 2,400 without `rolled` because `half.norm` rejects its turnaround
    /// (ticks 1,104–1,127) where speed stays below 0.04 m/s, surface turn speed
    /// below 0.05 m/s, and displacement within 3.6 mm. Enabling `rolled` on a
    /// fork at tick 1,000 puts it to sleep at tick 1,128.
    func testLandscapeK62RecoversWhenRolledIsEnabledMidRun() throws {
        let (off, _) = try PhysicsBenchmark.landscape.build()
        var physics = WorldPhysics()
        physics.gravity = WorldPhysics.standardGravity * (1 + 62 * 1e-6)
        off.physics = physics
        off.physicsWorld.changes = PhysicsChanges(without: [.rolled])
        XCTAssertNil(Self.restTick(of: off, limit: 1000))
        let on = try off.fork()
        on.physicsWorld.changes = PhysicsChanges()
        let recovered = try XCTUnwrap(Self.restTick(of: on, limit: 200))
        XCTAssertEqual(1000 + recovered, 1128)
        XCTAssertNil(Self.restTick(of: off, limit: 200))
    }

    /// Leaving `rolled` out reproduces the `dc4aa8d` (`carried` + `slack`)
    /// checksums bit for bit, and `landscape` and the other 120-tick scenes are
    /// unchanged while bodies remain awake.
    func testWithoutRolledReproducesPreRolledChecksumsBitForBit() throws {
        let pinned120: [(PhysicsBenchmark, String)] = [
            (.landscape, "2732cb9bec52949c"),
            (.crowd, "4a6fba6885b8820e"),
            (.mound, "93e9c518ff4bf36"),
            (.loaded, "78fd2fe35d716497")
        ]
        for (scene, bytes) in pinned120 {
            XCTAssertEqual(try scene.run(ticks: 120, timed: false, without: [.rolled]).checksum, bytes, scene.rawValue)
            XCTAssertEqual(try scene.run(ticks: 120, timed: false).checksum, bytes, "\(scene.rawValue) on")
        }
        let rollersOff = try PhysicsBenchmark.rollers.run(ticks: 1500, timed: false, without: [.rolled])
        XCTAssertEqual(rollersOff.restTick, 1347)
        XCTAssertEqual(rollersOff.checksum, "ef739ea9619a518")
    }
}
