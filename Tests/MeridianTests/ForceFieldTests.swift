import Foundation
import XCTest
@testable import Meridian

final class ForceFieldTests: XCTestCase {
    func testAllKindsFalloffsShapesAndRegularization() throws {
        let origin = Entity(id: "ff", position: .zero, scale: V3(4, 2, 6))

        // Wind blows along local forward (-Z at identity yaw).
        let wind = ForceField(kind: .wind, strength: 10)
        let fw = wind.sample(at: D3(1, 2, 3), velocity: .zero, mass: 2, entity: origin, time: 0)
        XCTAssertEqual(fw.x, 0, accuracy: 1e-9)
        XCTAssertEqual(fw.y, 0, accuracy: 1e-9)
        XCTAssertEqual(fw.z, -20, accuracy: 1e-9, "acceleration mode scales by mass")

        // Force mode does not scale by mass.
        let windForce = ForceField(kind: .wind, strength: 10, mode: .force)
        let fwf = windForce.sample(at: D3(1, 2, 3), velocity: .zero, mass: 5, entity: origin, time: 0)
        XCTAssertEqual(fwf.z, -10, accuracy: 1e-9)

        // Rotated wind (+pi/2 yaw -> local forward is +X? Check Basis: -z = (sin(yaw), 0, -cos(yaw)) = (1, 0, 0)).
        let turned = Entity(id: "ff", position: .zero, yaw: -.pi / 2)
        let fTurned = wind.sample(at: .zero, velocity: .zero, mass: 1, entity: turned, time: 0)
        XCTAssertEqual(fTurned.x, -10, accuracy: 1e-5)

        // Point repel and attract, plus regularization at r = 0.
        let repel = ForceField(kind: .point, strength: 12, falloff: .inverseSquare, minDistance: 0.5)
        let fAtZero = repel.sample(at: .zero, velocity: .zero, mass: 1, entity: origin, time: 0)
        XCTAssertTrue(fAtZero.x.isFinite && fAtZero.y.isFinite && fAtZero.z.isFinite)
        XCTAssertEqual(fAtZero, .zero)
        let fAtMin = repel.sample(at: D3(0.5, 0, 0), velocity: .zero, mass: 1, entity: origin, time: 0)
        XCTAssertEqual(fAtMin.x, 6.0, accuracy: 1e-9, "minD^2 / (minD^2 + minD^2) = 0.5")
        let attract = ForceField(kind: .point, strength: -8, falloff: .none)
        let fAttr = attract.sample(at: D3(0, 3, 0), velocity: .zero, mass: 1, entity: origin, time: 0)
        XCTAssertEqual(fAttr.y, -8, accuracy: 1e-9)

        // Vortex swirls tangentially around +Y (at +X, tangent = +Y x +X = -Z), inflow pulls to -X, lift pushes to +Y.
        let vortex = ForceField(kind: .vortex, strength: 10, inflow: 0.5, lift: 0.3)
        let fv = vortex.sample(at: D3(2, 0, 0), velocity: .zero, mass: 1, entity: origin, time: 0)
        XCTAssertEqual(fv.x, -5, accuracy: 1e-5)
        XCTAssertEqual(fv.y, 3, accuracy: 1e-5)
        XCTAssertEqual(fv.z, -10, accuracy: 1e-5)
        // On vortex axis: no NaN, only lift.
        let fvAxis = vortex.sample(at: D3(0, 5, 0), velocity: .zero, mass: 1, entity: origin, time: 0)
        XCTAssertEqual(fvAxis.x, 0, accuracy: 1e-5)
        XCTAssertEqual(fvAxis.y, 3, accuracy: 1e-5)
        XCTAssertEqual(fvAxis.z, 0, accuracy: 1e-5)

        // Turbulence is deterministic, finite, nonzero, and varies with position and time.
        let turb = ForceField(kind: .turbulence, strength: 15, noiseFrequency: 1.0, noiseSpeed: 1.0, seed: 7)
        let ft1 = turb.sample(at: D3(0.3, 0.7, 1.2), velocity: .zero, mass: 1, entity: origin, time: 0)
        let ft2 = turb.sample(at: D3(0.3, 0.7, 1.2), velocity: .zero, mass: 1, entity: origin, time: 0)
        let ft3 = turb.sample(at: D3(0.3, 0.7, 1.2), velocity: .zero, mass: 1, entity: origin, time: 1.5)
        XCTAssertEqual(ft1, ft2)
        XCTAssertNotEqual(ft1, ft3)
        XCTAssertGreaterThan(ft1.norm, 0.01)

        // Shapes & linear falloff.
        let sphere = ForceField(kind: .wind, strength: 10, falloff: .linear, minDistance: 1, maxDistance: 5, shape: .sphere)
        XCTAssertEqual(sphere.sample(at: D3(0.5, 0, 0), velocity: .zero, mass: 1, entity: origin, time: 0).z, -10, accuracy: 1e-9)
        XCTAssertEqual(sphere.sample(at: D3(3, 0, 0), velocity: .zero, mass: 1, entity: origin, time: 0).z, -5, accuracy: 1e-9)
        XCTAssertEqual(sphere.sample(at: D3(5.1, 0, 0), velocity: .zero, mass: 1, entity: origin, time: 0), .zero)

        let box = ForceField(kind: .wind, strength: 10, shape: .box) // half-extents (2, 1, 3)
        XCTAssertEqual(box.sample(at: D3(1.9, 0.9, 2.9), velocity: .zero, mass: 1, entity: origin, time: 0).z, -10, accuracy: 1e-9)
        XCTAssertEqual(box.sample(at: D3(2.1, 0, 0), velocity: .zero, mass: 1, entity: origin, time: 0), .zero)

        // Disabled field returns zero.
        let off = ForceField(kind: .wind, strength: 100, enabled: false)
        XCTAssertEqual(off.sample(at: .zero, velocity: .zero, mass: 1, entity: origin, time: 0), .zero)

        // Drag clamping: two massive drag fields together never reverse velocity in a single substep.
        let dragA = EvaluatedForceField(id: "a", field: ForceField(kind: .drag, strength: 5000), entity: origin)
        let dragB = EvaluatedForceField(id: "b", field: ForceField(kind: .drag, strength: 5000), entity: origin)
        let dt = Game.timeStep
        let v = D3(12, -4, 7)
        let fDrag = ForceField.netForce([dragA, dragB], at: .zero, velocity: v, mass: 3, time: 0, dt: dt)
        let vNext = v + (fDrag / 3.0) * dt
        XCTAssertEqual(vNext.x, 0, accuracy: 1e-12)
        XCTAssertEqual(vNext.y, 0, accuracy: 1e-12)
        XCTAssertEqual(vNext.z, 0, accuracy: 1e-12)
    }

    func testValidationRefusesOutOfRangeFields() throws {
        let game = Game(terrain: false)
        var e = Entity(id: "f", position: .zero)
        e.forceField = ForceField(kind: .drag, strength: -1)
        XCTAssertThrowsError(try game.upsert(e))
        e.forceField = ForceField(kind: .wind, strength: 2e6)
        XCTAssertThrowsError(try game.upsert(e))
        e.forceField = ForceField(kind: .point, strength: 5, minDistance: 10, maxDistance: 2)
        XCTAssertThrowsError(try game.upsert(e))
        e.forceField = ForceField(kind: .wind, strength: 5, noise: 3)
        XCTAssertThrowsError(try game.upsert(e))
        e.forceField = ForceField(kind: .vortex, strength: 5, inflow: 6)
        XCTAssertThrowsError(try game.upsert(e))
        XCTAssertTrue(game.entities.isEmpty)
    }

    func testRigidBodyWokenFromSleepAndAcceleratedAnalytically() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 9.8
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        var crate = Entity(id: "crate", mesh: "cube", position: D3(0, 0.5, 0), scale: V3(repeating: 1))
        // PhysicsRest requires positive friction and gravity to put a resting body to sleep.
        crate.body = Body(kind: .dynamic, mass: 2.5, restitution: 0, friction: 0.5)
        try game.upsert(crate)
        // Keep an unrelated distant body moving so PhysicsRest settles the resting crate into per-island sleep.
        var distant = Entity(id: "distant", mesh: "cube", position: D3(0, 100, 0), velocity: D3(1, 0, 0))
        distant.body = Body(kind: .dynamic, mass: 1, gravity: 0)
        try game.upsert(distant)
        // Step until crate goes to sleep.
        game.step(ticks: 40)
        XCTAssertTrue(game.physicsRest.sleeping("crate"), "Crate should rest and sleep before wind turns on")
        XCTAssertEqual(game.sleepingBodyCount, 1)

        // Add a free-floating probe to verify exact analytical a * dt without contact friction.
        var probe = Entity(id: "probe", mesh: "cube", position: D3(0, 10, 0), scale: V3(repeating: 1))
        probe.body = Body(kind: .dynamic, mass: 2.5, gravity: 0)
        try game.upsert(probe)

        // Turn on wind along -Z with acceleration 25 m/s² (exceeds static friction mu * g = 4.9 m/s²).
        var wind = Entity(id: "wind", position: .zero, hidden: true)
        wind.forceField = ForceField(kind: .wind, strength: 25, mode: .acceleration)
        try game.upsert(wind)

        let ticks = 15
        game.step(ticks: ticks)
        XCTAssertFalse(game.physicsRest.sleeping("crate"), "Wind should wake the sleeping crate")
        let movedCrate = try XCTUnwrap(game.entities["crate"])
        XCTAssertLessThan(movedCrate.velocity.z, -1.0)
        XCTAssertLessThan(movedCrate.position.z, -0.1)

        let movedProbe = try XCTUnwrap(game.entities["probe"])
        let expectedVz = -25.0 * (Double(ticks) * Game.timeStep)
        XCTAssertEqual(movedProbe.velocity.z, expectedVz, accuracy: 1e-4)
        XCTAssertLessThan(movedProbe.position.z, -0.1)
    }

    func testVortexSpinsRigidSphereAndSwirlsDeformableCloth() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0

        var vortex = Entity(id: "vortex", position: .zero, hidden: true)
        vortex.forceField = ForceField(kind: .vortex, strength: 15, inflow: 0.2, lift: 0.1)
        try game.upsert(vortex)

        var sphere = Entity(id: "ball", mesh: "sphere", position: D3(2, 0, 0), scale: V3(repeating: 0.5))
        sphere.body = Body(kind: .dynamic, mass: 1, gravity: 0, shape: .sphere)
        try game.upsert(sphere)

        // Hang a cloth plane anchored along its top edge at x = 2.
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.5, height: 1.0, segments: 6), as: "bannerMesh")
        var banner = Entity(id: "banner", mesh: "bannerMesh", position: D3(2, 0.5, 0), pitch: .pi / 2)
        var cloth = Deformable(kind: .cloth)
        cloth.gravity = 0
        cloth.pins = [DeformablePin(vertices: [0, 3, 6])]
        banner.deformable = cloth
        try game.upsert(banner)

        game.step(ticks: 30)

        let movedBall = try XCTUnwrap(game.entities["ball"])
        // Initial tangent at (2, 0, 0) is -Z, inflow is -X, lift is +Y.
        XCTAssertLessThan(movedBall.position.z, -0.1, "Vortex should push sphere tangentially toward -Z")
        XCTAssertLessThan(movedBall.position.x, 1.95, "Vortex inflow should pull sphere inward")
        XCTAssertGreaterThan(movedBall.position.y, 0.01, "Vortex lift should push sphere upward")

        let particles = try XCTUnwrap(game.deformableParticles("banner"))
        let minZ = particles.map(\.z).min() ?? 0
        XCTAssertLessThan(minZ, -0.15, "Vortex should swirl unpinned cloth particles toward -Z")
    }

    func testSceneWithoutForceFieldsIsBitIdentical() throws {
        func run(addThenRemove: Bool) throws -> Data {
            let game = Game(terrain: false)
            try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
            var box = Entity(id: "box", mesh: "cube", position: D3(0, 2, 0), velocity: D3(1.5, 0, -0.5))
            box.body = Body(kind: .dynamic, mass: 3)
            try game.upsert(box)
            if addThenRemove {
                var ff = Entity(id: "tmp", position: .zero, hidden: true)
                ff.forceField = ForceField(kind: .wind, strength: 100)
                try game.upsert(ff)
                game.remove("tmp")
            }
            game.step(ticks: 40)
            return try game.save()
        }

        let clean = try run(addThenRemove: false)
        let after = try run(addThenRemove: true)
        XCTAssertEqual(clean, after)
        let json = String(decoding: clean, as: UTF8.self)
        XCTAssertFalse(json.contains("forceField"), "Entity without forceField must omit the key")
        XCTAssertFalse(json.contains("cellFracture"), "Entity without cellFracture must omit the key")
    }

    func testCodableRoundTripAndAnimationRegistry() throws {
        let field = ForceField(kind: .vortex, strength: 22.5, falloff: .linear, maxDistance: 8, shape: .sphere, lift: 0.4)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(field)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("minDistance"), "nil optionals must be omitted")
        XCTAssertFalse(text.contains("noise"), "nil optionals must be omitted")
        let decoded = try JSONDecoder().decode(ForceField.self, from: data)
        XCTAssertEqual(decoded, field)

        let props = AnimationRegistry.properties(for: .entity("ff")).map(\.path)
        XCTAssertTrue(props.contains("forceField.strength"))
        XCTAssertTrue(props.contains("forceField.enabled"))
        XCTAssertTrue(props.contains("forceField.maxDistance"))

        var e = Entity(id: "ff", position: .zero)
        e.forceField = ForceField(kind: .wind, strength: 5)
        AnimationRegistry.set([18.0], "forceField.strength", on: &e)
        XCTAssertEqual(e.forceField?.strength, 18.0)
        AnimationRegistry.set([0.0], "forceField.enabled", on: &e)
        XCTAssertEqual(e.forceField?.isEnabled, false)

        // Micro-benchmark: 100,000 combined vortex + turbulence evaluations.
        let vEntry = EvaluatedForceField(id: "a", field: ForceField(kind: .vortex, strength: 15, inflow: 0.3, lift: 0.2), entity: e)
        let tEntry = EvaluatedForceField(id: "b", field: ForceField(kind: .turbulence, strength: 8, noiseFrequency: 1.0, noiseSpeed: 1.0), entity: e)
        let fields = [vEntry, tEntry]
        var sink = D3.zero
        let t0 = Date()
        for i in 0..<100_000 {
            let p = D3(Double(i & 255) * 0.05, Double((i >> 8) & 15) * 0.1, Double(i & 63) * 0.03)
            sink += ForceField.netForce(fields, at: p, velocity: D3(1, 0, -1), mass: 2.0, time: 0.5, dt: Game.timeStep)
        }
        let elapsedMs = Date().timeIntervalSince(t0) * 1000.0
        let nsPerSample = (elapsedMs * 1_000_000.0 / 100_000.0).rounded()
        print("BENCHMARK_FORCE_FIELD vortexPlusTurb100k=\((elapsedMs * 100).rounded() / 100)ms (\(nsPerSample)ns/sample) sink=\(sink.x.isFinite)")
    }
}
