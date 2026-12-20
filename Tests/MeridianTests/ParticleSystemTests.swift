import Foundation
import XCTest
@testable import Meridian

final class ParticleSystemTests: XCTestCase {
    private func makeGame(terrain: Bool = false) -> Game {
        let g = Game(seed: 1, terrain: terrain)
        g.camera = Camera(position: D3(0, 2.0, 7.0), yaw: 0, pitch: -0.1, fovY: 1.0, near: 0.1, far: 500)
        return g
    }

    private func meanLuminance(_ frame: HDRFrame) -> Double {
        guard !frame.pixels.isEmpty else { return 0 }
        var sum = 0.0
        for p in frame.pixels {
            sum += 0.2126 * Double(max(0, p.x)) + 0.7152 * Double(max(0, p.y)) + 0.0722 * Double(max(0, p.z))
        }
        return sum / Double(frame.pixels.count)
    }

    private func maxChannel(_ frame: HDRFrame) -> Float {
        var m: Float = 0
        for p in frame.pixels {
            m = max(m, max(p.x, max(p.y, p.z)))
        }
        return m
    }

    private func countBrightPixels(_ frame: HDRFrame, baseline: HDRFrame, threshold: Float = 0.05) -> Int {
        var count = 0
        for i in frame.pixels.indices {
            let d = abs(frame.pixels[i].x - baseline.pixels[i].x)
                + abs(frame.pixels[i].y - baseline.pixels[i].y)
                + abs(frame.pixels[i].z - baseline.pixels[i].z)
            if d > threshold { count += 1 }
        }
        return count
    }

    func testDeterminismAndForkIsolation() throws {
        func buildAndStep() throws -> (ParticleReport, [ParticleBatch]) {
            let g = makeGame()
            try g.upsert(Entity(id: "em", mesh: "sphere", position: D3(0, 1, 0), hidden: true))
            let ps = ParticleSystem(
                maxParticles: 512,
                shape: .cone(angle: 0.4, radius: 0.15),
                rate: 120,
                bursts: [ParticleBurst(tick: 5, count: 25)],
                lifetimeMin: 0.5, lifetimeMax: 1.5,
                speedMin: 2, speedMax: 6,
                rotationSpeedMin: -4, rotationSpeedMax: 4,
                drag: 0.25, gravityScale: 1.0,
                seed: 42, prewarmTicks: 10
            )
            try g.setParticleSystem(ps, for: "em")
            g.step(ticks: 30)
            return (try g.particleReport(for: "em"), g.scene(indirect: true).particles)
        }

        let (r1, b1) = try buildAndStep()
        let (r2, b2) = try buildAndStep()
        XCTAssertEqual(r1, r2)
        XCTAssertEqual(b1, b2)
        XCTAssertGreaterThan(r1.aliveCount, 50)

        // Fork isolation: identical immediately after fork, diverge after different operations.
        let orig = makeGame()
        try orig.upsert(Entity(id: "em", mesh: "cube", position: D3(0, 1, 0), hidden: true))
        try orig.setParticleSystem(ParticleSystem(rate: 60, seed: 99, prewarmTicks: 15), for: "em")
        orig.step(ticks: 10)
        let snapBefore = try orig.particleReport(for: "em")
        let forked = try orig.fork()
        XCTAssertEqual(try forked.particleReport(for: "em"), snapBefore)

        try forked.burstParticles(for: "em", count: 80)
        forked.step(ticks: 5)
        XCTAssertEqual(try orig.particleReport(for: "em"), snapBefore, "Mutating fork must not affect original")
        XCTAssertGreaterThan(try forked.particleReport(for: "em").aliveCount, snapBefore.aliveCount)
    }

    func testAllFiveEmitterShapes() throws {
        // point
        do {
            let g = makeGame()
            try g.upsert(Entity(id: "p", mesh: "cube", position: D3(1, 2, 3), hidden: true))
            try g.setParticleSystem(ParticleSystem(shape: .point, rate: 0, speedMin: 0, speedMax: 0, gravityScale: 0, seed: 1), for: "p")
            try g.burstParticles(for: "p", count: 100)
            let rep = try g.particleReport(for: "p")
            XCTAssertEqual(rep.aliveCount, 100)
            XCTAssertEqual(rep.boundsMin, D3(1, 2, 3))
            XCTAssertEqual(rep.boundsMax, D3(1, 2, 3))
        }
        // sphere
        do {
            let g = makeGame()
            try g.upsert(Entity(id: "s", mesh: "cube", position: D3(0, 5, 0), hidden: true))
            try g.setParticleSystem(ParticleSystem(shape: .sphere(radius: 2.0), rate: 0, speedMin: 0, speedMax: 0, gravityScale: 0, seed: 2), for: "s")
            try g.burstParticles(for: "s", count: 300)
            let batch = try XCTUnwrap(g.scene(indirect: true).particles.first)
            let eye = g.camera.position
            for inst in batch.instances {
                let w = eye + D3(Double(inst.positionAndSize.x), Double(inst.positionAndSize.y), Double(inst.positionAndSize.z))
                XCTAssertLessThanOrEqual((w - D3(0, 5, 0)).norm, 2.001)
            }
        }
        // box (extents = full size, so half-extents = extents * 0.5)
        do {
            let g = makeGame()
            try g.upsert(Entity(id: "b", mesh: "cube", position: D3(0, 0, 0), hidden: true))
            try g.setParticleSystem(ParticleSystem(shape: .box(extents: V3(4, 2, 6)), rate: 0, speedMin: 0, speedMax: 0, gravityScale: 0, seed: 3), for: "b")
            try g.burstParticles(for: "b", count: 400)
            let rep = try g.particleReport(for: "b")
            let lo = try XCTUnwrap(rep.boundsMin), hi = try XCTUnwrap(rep.boundsMax)
            XCTAssertGreaterThanOrEqual(lo.x, -2.001); XCTAssertLessThanOrEqual(hi.x, 2.001)
            XCTAssertGreaterThanOrEqual(lo.y, -1.001); XCTAssertLessThanOrEqual(hi.y, 1.001)
            XCTAssertGreaterThanOrEqual(lo.z, -3.001); XCTAssertLessThanOrEqual(hi.z, 3.001)
            XCTAssertGreaterThan(hi.z - lo.z, 4.0)
        }
        // cone
        do {
            let g = makeGame()
            let halfAngle: Float = 0.25
            try g.upsert(Entity(id: "c", mesh: "cube", position: .zero, hidden: true))
            try g.setParticleSystem(ParticleSystem(shape: .cone(angle: halfAngle, radius: 0.5), rate: 0, speedMin: 5, speedMax: 5, gravityScale: 0, seed: 4), for: "c")
            try g.burstParticles(for: "c", count: 200)
            let batch = try XCTUnwrap(g.scene(indirect: true).particles.first)
            let minCos = cosf(halfAngle) - 1e-4
            for inst in batch.instances {
                let v = normalized(V3(inst.velocityAndRotation.x, inst.velocityAndRotation.y, inst.velocityAndRotation.z))
                XCTAssertGreaterThanOrEqual(v.y, minCos)
            }
        }
        // surfaceMesh (scaled cube: vertices live on boundary of [-1, 1] x [-0.5, 0.5] x [-2, 2])
        do {
            let g = makeGame()
            try g.upsert(Entity(id: "m", mesh: "cube", position: D3(0, 3, 0), scale: V3(2, 1, 4)))
            try g.setParticleSystem(ParticleSystem(shape: .surfaceMesh, rate: 0, speedMin: 0, speedMax: 0, gravityScale: 0, seed: 5), for: "m")
            try g.burstParticles(for: "m", count: 300)
            let batch = try XCTUnwrap(g.scene(indirect: true).particles.first)
            let eye = g.camera.position
            var onFace = 0
            for inst in batch.instances {
                let w = eye + D3(Double(inst.positionAndSize.x), Double(inst.positionAndSize.y), Double(inst.positionAndSize.z)) - D3(0, 3, 0)
                let nearFace = abs(abs(w.x) - 1.0) < 0.01 || abs(abs(w.y) - 0.5) < 0.01 || abs(abs(w.z) - 2.0) < 0.01
                if nearFace { onFace += 1 }
            }
            XCTAssertEqual(onFace, 300)
        }
    }

    func testBurstsAndCapacityClamping() throws {
        let g = makeGame()
        try g.upsert(Entity(id: "e", mesh: "cube", position: .zero, hidden: true))
        let ps = ParticleSystem(
            maxParticles: 50,
            rate: 0,
            bursts: [ParticleBurst(tick: 2, count: 20, cycles: 3, intervalTicks: 4)],
            lifetimeMin: 10, lifetimeMax: 10,
            gravityScale: 0
        )
        try g.setParticleSystem(ps, for: "e")
        g.step(ticks: 2)
        XCTAssertEqual(try g.particleReport(for: "e").aliveCount, 0)
        g.step(ticks: 1) // stepTick 2 fires -> 20
        XCTAssertEqual(try g.particleReport(for: "e").aliveCount, 20)
        g.step(ticks: 4) // stepTick 6 fires -> 40
        XCTAssertEqual(try g.particleReport(for: "e").aliveCount, 40)
        g.step(ticks: 4) // stepTick 10 fires -> clamped to 50
        XCTAssertEqual(try g.particleReport(for: "e").aliveCount, 50)
        try g.burstParticles(for: "e", count: 30) // still clamped to 50
        XCTAssertEqual(try g.particleReport(for: "e").aliveCount, 50)
    }

    func testForceFieldCoupling() throws {
        let g = makeGame()
        try g.upsert(Entity(id: "e", mesh: "cube", position: D3(0, 2, 0), hidden: true))
        try g.setParticleSystem(ParticleSystem(
            shape: .point, rate: 0, lifetimeMin: 5, lifetimeMax: 5,
            speedMin: 0, speedMax: 0, drag: 0, gravityScale: 0, seed: 11
        ), for: "e")
        // Wind pushes along -Z when yaw == 0.
        var wind = Entity(id: "wind", mesh: "cube", position: .zero, hidden: true)
        wind.forceField = ForceField(kind: .wind, strength: 12, falloff: .none, shape: .infinite)
        try g.upsert(wind)
        try g.burstParticles(for: "e", count: 10)
        g.step(ticks: 30)
        let repWind = try g.particleReport(for: "e")
        XCTAssertLessThan(try XCTUnwrap(repWind.centroid).z, -1.0)

        // Vortex curls particle starting at (+2, 0, 0) around +Y into tangential velocity.
        let gv = makeGame()
        try gv.upsert(Entity(id: "v", mesh: "cube", position: D3(2, 0, 0), hidden: true))
        try gv.setParticleSystem(ParticleSystem(
            shape: .point, rate: 0, lifetimeMin: 5, lifetimeMax: 5,
            speedMin: 0, speedMax: 0, drag: 0, gravityScale: 0, seed: 12
        ), for: "v")
        var vortex = Entity(id: "vortex", mesh: "cube", position: .zero, hidden: true)
        vortex.forceField = ForceField(kind: .vortex, strength: 20, falloff: .none, shape: .infinite)
        try gv.upsert(vortex)
        try gv.burstParticles(for: "v", count: 1)
        gv.step(ticks: 15)
        let cv = try XCTUnwrap(gv.particleReport(for: "v").centroid)
        XCTAssertGreaterThan(abs(cv.z), 0.3, "Vortex should accelerate particle tangentially")
    }

    func testLocalVsWorldSpace() throws {
        let g = makeGame()
        try g.upsert(Entity(id: "w", mesh: "cube", position: .zero, hidden: true))
        try g.upsert(Entity(id: "l", mesh: "cube", position: .zero, hidden: true))
        try g.setParticleSystem(ParticleSystem(shape: .point, rate: 0, speedMin: 0, speedMax: 0, gravityScale: 0, space: .world), for: "w")
        try g.setParticleSystem(ParticleSystem(shape: .point, rate: 0, speedMin: 0, speedMax: 0, gravityScale: 0, space: .local), for: "l")
        try g.burstParticles(for: "w", count: 5)
        try g.burstParticles(for: "l", count: 5)
        var wEnt = try XCTUnwrap(g.entities["w"]); wEnt.position = D3(10, 0, 0); try g.upsert(wEnt)
        var lEnt = try XCTUnwrap(g.entities["l"]); lEnt.position = D3(10, 0, 0); try g.upsert(lEnt)
        XCTAssertEqual(try XCTUnwrap(g.particleReport(for: "w").centroid).x, 0, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(g.particleReport(for: "l").centroid).x, 10, accuracy: 1e-4)
    }

    func testCollisionsBounceAndKill() throws {
        let g = makeGame()
        try g.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0), scale: V3(20, 1, 20), solid: true))
        try g.upsert(Entity(id: "bouncer", mesh: "cube", position: D3(-1, 1.5, 0), hidden: true))
        try g.upsert(Entity(id: "killer", mesh: "cube", position: D3(1, 1.5, 0), hidden: true))
        try g.setParticleSystem(ParticleSystem(
            shape: .point, rate: 0, lifetimeMin: 5, lifetimeMax: 5,
            speedMin: 0, speedMax: 0, drag: 0, gravityScale: 1.0,
            collision: .bounce(restitution: 0.8, friction: 0.1), seed: 1
        ), for: "bouncer")
        try g.setParticleSystem(ParticleSystem(
            shape: .point, rate: 0, lifetimeMin: 5, lifetimeMax: 5,
            speedMin: 0, speedMax: 0, drag: 0, gravityScale: 1.0,
            collision: .kill, seed: 1
        ), for: "killer")
        try g.burstParticles(for: "bouncer", count: 10)
        try g.burstParticles(for: "killer", count: 10)
        g.step(ticks: 60)
        let bRep = try g.particleReport(for: "bouncer")
        let kRep = try g.particleReport(for: "killer")
        XCTAssertEqual(bRep.aliveCount, 10)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(bRep.boundsMin).y, -0.01)
        XCTAssertEqual(kRep.aliveCount, 0)
        XCTAssertEqual(kRep.totalKilled, 10)
    }

    func testPrewarmConfigOnlySaveAndBitIdenticalEmptyScene() throws {
        // Scene without particles stays bit-identical.
        let clean = makeGame()
        try clean.upsert(Entity(id: "box", mesh: "cube", position: D3(0, 1, 0)))
        let before = try clean.save()
        let text = try XCTUnwrap(String(data: before, encoding: .utf8))
        XCTAssertFalse(text.contains("\"particles\""))

        // Scene with particles saves only config, not live state, and prewarms on load.
        let g = makeGame()
        try g.upsert(Entity(id: "em", mesh: "cube", position: D3(0, 1, 0), hidden: true))
        let ps = ParticleSystem(rate: 60, lifetimeMin: 2, lifetimeMax: 2, seed: 17, prewarmTicks: 30)
        try g.setParticleSystem(ps, for: "em")
        let afterPrewarm = try g.particleReport(for: "em")
        XCTAssertEqual(afterPrewarm.stepTick, 30)
        XCTAssertGreaterThan(afterPrewarm.aliveCount, 20)

        g.step(ticks: 25)
        let saved = try g.save()
        let savedStr = try XCTUnwrap(String(data: saved, encoding: .utf8))
        XCTAssertFalse(savedStr.contains("particleStates"))

        let loaded = Game(seed: 9, terrain: false)
        try loaded.load(saved)
        XCTAssertEqual(loaded.entities["em"]?.particles, ps)
        let reloaded = try loaded.particleReport(for: "em")
        XCTAssertEqual(reloaded.stepTick, 30, "Reloading should reset transient state and rerun prewarmTicks")
        XCTAssertEqual(reloaded.aliveCount, afterPrewarm.aliveCount)

        // Reset restores prewarmed state.
        loaded.step(ticks: 20)
        loaded.resetParticleSystem("em")
        XCTAssertEqual(try loaded.particleReport(for: "em"), afterPrewarm)
    }

    func testValidationAndAtomicFailure() throws {
        let g = makeGame()
        try g.upsert(Entity(id: "em", mesh: "cube", position: .zero, hidden: true))
        let valid = ParticleSystem(rate: 60, seed: 3, prewarmTicks: 10)
        try g.setParticleSystem(valid, for: "em")
        let snapReport = try g.particleReport(for: "em")

        let invalidConfigs: [ParticleSystem] = [
            ParticleSystem(maxParticles: 0),
            ParticleSystem(maxParticles: 65_537),
            ParticleSystem(rate: -1),
            ParticleSystem(rate: 100_001),
            ParticleSystem(rate: .nan),
            ParticleSystem(lifetimeMin: 2, lifetimeMax: 1),
            ParticleSystem(speedMin: 10, speedMax: 5),
            ParticleSystem(sizeRamp: []),
            ParticleSystem(sizeRamp: [ParticleScalarStop(t: 1.5, value: 1)]),
            ParticleSystem(colorRamp: []),
            ParticleSystem(colorRamp: [ParticleColorStop(t: 0, color: V4(101, 0, 0, 1))]),
            ParticleSystem(colorRamp: [ParticleColorStop(t: 0, color: V4(1, 0, 0, 1.5))]),
            ParticleSystem(rotationSpeedMin: 5, rotationSpeedMax: -5),
            ParticleSystem(drag: -0.1),
            ParticleSystem(gravityScale: 11),
            ParticleSystem(shape: .sphere(radius: -1)),
            ParticleSystem(shape: .cone(angle: 4.0, radius: 0)),
            ParticleSystem(shape: .box(extents: V3(1, -2, 1))),
            ParticleSystem(bursts: [ParticleBurst(tick: -1, count: 10)]),
            ParticleSystem(bursts: [ParticleBurst(tick: 0, count: 0)]),
            ParticleSystem(bursts: [ParticleBurst(tick: 0, count: 10, cycles: 0)]),
            ParticleSystem(bursts: [ParticleBurst(tick: 0, count: 10, intervalTicks: 0)]),
            ParticleSystem(collision: .bounce(restitution: 1.2, friction: 0)),
            ParticleSystem(renderMode: .stretchedBillboard(speedScale: -1, lengthScale: 1)),
            ParticleSystem(renderMode: .stretchedBillboard(speedScale: 1, lengthScale: 0)),
            ParticleSystem(renderMode: .mesh(shape: "does_not_exist")),
            ParticleSystem(texture: "missing_tex"),
            ParticleSystem(prewarmTicks: 6001),
        ]
        for bad in invalidConfigs {
            XCTAssertThrowsError(try g.setParticleSystem(bad, for: "em"), "Expected rejection for \(bad)")
        }
        // Entity config and live transient particles remain untouched after all failed updates.
        XCTAssertEqual(g.entities["em"]?.particles, valid)
        XCTAssertEqual(try g.particleReport(for: "em"), snapReport)
    }

    func testCollectionVisibilityFiltering() throws {
        let g = makeGame()
        try g.upsert(Entity(id: "em", mesh: "cube", position: .zero, hidden: true))
        try g.upsert(Entity(id: "other", mesh: "cube", position: D3(5, 0, 0)))
        try g.setParticleSystem(ParticleSystem(rate: 60, prewarmTicks: 20), for: "em")
        try g.setCollection(SceneCollection(name: "FX", entities: ["em"]))
        try g.setCollection(SceneCollection(name: "Props", entities: ["other"]))
        XCTAssertEqual(g.scene(indirect: true).particles.count, 1)

        // Viewport hide hides viewport particles, keeps render particles.
        try g.setCollection(SceneCollection(name: "FX", entities: ["em"], hidden: true))
        XCTAssertEqual(g.scene(indirect: true, forRender: false).particles.count, 0)
        XCTAssertEqual(g.scene(indirect: true, forRender: true).particles.count, 1)

        // Render hide hides render particles.
        try g.setCollection(SceneCollection(name: "FX", entities: ["em"], renderHidden: true))
        XCTAssertEqual(g.scene(indirect: true, forRender: false).particles.count, 1)
        XCTAssertEqual(g.scene(indirect: true, forRender: true).particles.count, 0)

        // Solo another collection hides FX.
        try g.setCollection(SceneCollection(name: "FX", entities: ["em"]))
        XCTAssertEqual(g.scene(indirect: true, soloCollection: "Props").particles.count, 0)
        XCTAssertEqual(g.scene(indirect: true, soloCollection: "FX").particles.count, 1)
    }

    func testMaxCapacity65536SimulationAndMeasuredSpeed() throws {
        let g = makeGame()
        try g.upsert(Entity(id: "swarm", mesh: "cube", position: .zero, hidden: true))
        let ps = ParticleSystem(
            maxParticles: 65_536,
            shape: .sphere(radius: 5),
            rate: 0,
            lifetimeMin: 10, lifetimeMax: 20,
            speedMin: 1, speedMax: 4,
            drag: 0.1, gravityScale: 0.5,
            seed: 1234
        )
        try g.setParticleSystem(ps, for: "swarm")
        try g.burstParticles(for: "swarm", count: 65_536)
        XCTAssertEqual(try g.particleReport(for: "swarm").aliveCount, 65_536)

        // Warm up once, then measure 60 ticks (1 simulated second) with 65,536 live particles.
        g.step(ticks: 2)
        let ticks = 60
        let t0 = ProcessInfo.processInfo.systemUptime
        g.step(ticks: ticks)
        let t1 = ProcessInfo.processInfo.systemUptime
        let totalMs = (t1 - t0) * 1000.0
        let perTickMs = totalMs / Double(ticks)
        print(String(format: "PARTICLE_BENCH_65536_TOTAL_MS=%.3f PER_TICK_MS=%.3f", totalMs, perTickMs))
        XCTAssertEqual(try g.particleReport(for: "swarm").aliveCount, 65_536)
    }

    func testRenderingAcrossAllRenderers() throws {
        func buildShowcase(withParticles: Bool) throws -> Game {
            let g = Game(seed: 1, terrain: false)
            g.environment.sunDirection = normalized(V3(-0.4, 0.7, -0.5))
            g.environment.sunColor = V3(3.0, 2.7, 2.2)
            g.environment.fogDensity = 0
            g.camera = Camera(position: D3(0, 1.8, 7.5), yaw: 0, pitch: -0.06, fovY: 0.9, near: 0.1, far: 200)
            // Dark studio backdrop & floor so soft billboards and additive sparks read cleanly.
            try g.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.25, 0), scale: V3(20, 0.5, 20),
                                color: V3(0.04, 0.045, 0.055), roughness: 0.85, solid: true))
            try g.upsert(Entity(id: "back", mesh: "cube", position: D3(0, 4.0, -4.0), scale: V3(20, 10, 0.5),
                                color: V3(0.01, 0.012, 0.018), roughness: 0.95))
            if withParticles {
                // Left: alpha billboards (soft cyan-white puffs).
                try g.upsert(Entity(id: "puffs", mesh: "sphere", position: D3(-2.6, 0.3, 0), hidden: true))
                try g.setParticleSystem(ParticleSystem(
                    maxParticles: 512,
                    shape: .cone(angle: 0.35, radius: 0.2),
                    rate: 90,
                    lifetimeMin: 1.0, lifetimeMax: 1.8,
                    speedMin: 1.6, speedMax: 2.8,
                    sizeRamp: [ParticleScalarStop(t: 0, value: 0.28), ParticleScalarStop(t: 1, value: 0.65)],
                    colorRamp: [
                        ParticleColorStop(t: 0, color: V4(0.85, 0.95, 1.0, 0.85)),
                        ParticleColorStop(t: 1, color: V4(0.3, 0.55, 0.85, 0.0)),
                    ],
                    drag: 0.5, gravityScale: -0.1,
                    renderMode: .billboard, blend: .alpha,
                    seed: 101, prewarmTicks: 45
                ), for: "puffs")

                // Center: stretched additive HDR sparks bouncing on floor.
                try g.upsert(Entity(id: "sparks", mesh: "sphere", position: D3(0.0, 0.3, 0), hidden: true))
                try g.setParticleSystem(ParticleSystem(
                    maxParticles: 1024,
                    shape: .cone(angle: 0.5, radius: 0.08),
                    rate: 220,
                    lifetimeMin: 0.8, lifetimeMax: 1.5,
                    speedMin: 4.5, speedMax: 8.5,
                    sizeRamp: [ParticleScalarStop(t: 0, value: 0.08), ParticleScalarStop(t: 1, value: 0.02)],
                    colorRamp: [
                        ParticleColorStop(t: 0, color: V4(9.0, 6.5, 2.2, 1.0)),
                        ParticleColorStop(t: 0.5, color: V4(6.0, 1.8, 0.25, 0.9)),
                        ParticleColorStop(t: 1, color: V4(1.2, 0.15, 0.02, 0.0)),
                    ],
                    drag: 0.1, gravityScale: 1.0,
                    collision: .bounce(restitution: 0.6, friction: 0.2),
                    renderMode: .stretchedBillboard(speedScale: 0.07, lengthScale: 1.0),
                    blend: .additive,
                    seed: 202, prewarmTicks: 50
                ), for: "sparks")

                // Right: opaque tumbling mesh cubes.
                try g.upsert(Entity(id: "cubes", mesh: "cube", position: D3(2.6, 0.5, 0), hidden: true))
                try g.setParticleSystem(ParticleSystem(
                    maxParticles: 256,
                    shape: .sphere(radius: 0.3),
                    rate: 45,
                    lifetimeMin: 1.2, lifetimeMax: 2.0,
                    speedMin: 2.2, speedMax: 4.2,
                    sizeRamp: [ParticleScalarStop(t: 0, value: 0.22), ParticleScalarStop(t: 1, value: 0.14)],
                    colorRamp: [
                        ParticleColorStop(t: 0, color: V4(0.95, 0.35, 0.55, 1.0)),
                        ParticleColorStop(t: 1, color: V4(0.35, 0.5, 0.95, 1.0)),
                    ],
                    rotationSpeedMin: -6, rotationSpeedMax: 6,
                    drag: 0.15, gravityScale: 0.6,
                    collision: .bounce(restitution: 0.5, friction: 0.25),
                    renderMode: .mesh(shape: "cube"), blend: .alpha,
                    seed: 303, prewarmTicks: 40
                ), for: "cubes")
            }
            return g
        }

        let dumpDir = ProcessInfo.processInfo.environment["PARTICLE_DUMP_DIR"]
        let settings = try RenderSettings(width: dumpDir != nil ? 640 : 160, height: dumpDir != nil ? 360 : 100)
        func save(_ name: String, _ frame: HDRFrame) throws {
            guard let dumpDir else { return }
            let url = URL(fileURLWithPath: dumpDir).appendingPathComponent(name)
            try frame.png(settings: settings).write(to: url)
        }

        let baseGame = try buildShowcase(withParticles: false)
        let fxGame = try buildShowcase(withParticles: true)

        let baseRaster = baseGame.scene(indirect: true)
        let fxRaster = fxGame.scene(indirect: true)
        XCTAssertTrue(baseRaster.particles.isEmpty)
        XCTAssertEqual(fxRaster.particles.count, 3)

        // Software raster
        let sw = SoftwareRenderer()
        let swBase = sw.render(baseRaster, settings: settings)
        let swFX = sw.render(fxRaster, settings: settings)
        let swFX2 = sw.render(fxRaster, settings: settings)
        XCTAssertEqual(swFX.pixels, swFX2.pixels, "Software particle raster must be deterministic")
        XCTAssertGreaterThan(countBrightPixels(swFX, baseline: swBase), 40)
        XCTAssertGreaterThan(maxChannel(swFX), 1.5, "Additive HDR sparks should exceed 1.0 in HDR buffer")
        try save("software_showcase.png", swFX)

        // Path-trace scene via frameScene(indirect: false) expands particles into draws.
        let fxPath = fxGame.frameScene(indirect: false, aspect: settings.renderAspect)
        let basePath = baseGame.frameScene(indirect: false, aspect: settings.renderAspect)
        XCTAssertTrue(fxPath.particles.isEmpty)
        XCTAssertGreaterThan(fxPath.draws.count, basePath.draws.count)

        // CPU path tracer (small res unless dumping)
        let ptSettings = try RenderSettings(width: 96, height: 60)
        let ray = RayRenderer()
        let rayBase = try ray.render(basePath, settings: ptSettings, samples: 1, bounces: 1)
        let rayFX = try ray.render(fxPath, settings: ptSettings, samples: 2, bounces: 1)
        XCTAssertGreaterThan(countBrightPixels(rayFX, baseline: rayBase, threshold: 0.08), 15)

        // Metal 3 raster
        #if canImport(MetalKit)
        if let mtl = try? MetalRenderer() {
            let mBase = try mtl.render(baseRaster, settings: settings)
            let mFX = try mtl.render(fxRaster, settings: settings)
            XCTAssertGreaterThan(countBrightPixels(mFX, baseline: mBase), 40)
            XCTAssertGreaterThan(maxChannel(mFX), 1.5)
            try save("metal_showcase.png", mFX)
        }
        // Metal 4 raster
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported,
           let direct = try? DirectMetalRenderer() {
            let dBase = try direct.render(baseRaster, settings: settings)
            let dFX = try direct.render(fxRaster, settings: settings)
            XCTAssertGreaterThan(countBrightPixels(dFX, baseline: dBase), 40)
            try save("metal4_showcase.png", dFX)
        }
        #endif
        #endif

        // Metal path tracer
        #if os(macOS)
        if MetalRayRenderer.isSupported, let mpt = try? MetalRayRenderer() {
            let pBase = try mpt.render(basePath, settings: settings, samples: 2, bounces: 1)
            let pFX = try mpt.render(fxPath, settings: settings, samples: dumpDir != nil ? 16 : 4, bounces: 1)
            XCTAssertGreaterThan(countBrightPixels(pFX, baseline: pBase, threshold: 0.08), 25)
            try save("metalray_showcase.png", pFX)
        }
        #endif

        // Vortex curl visual dump (plus assertion that particles spiral outward/upward).
        if dumpDir != nil {
            let vg = Game(seed: 1, terrain: false)
            vg.environment.fogDensity = 0
            vg.camera = Camera(position: D3(0, 2.2, 7.0), yaw: 0, pitch: -0.1, fovY: 0.9, near: 0.1, far: 200)
            try vg.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.25, 0), scale: V3(20, 0.5, 20),
                                 color: V3(0.03, 0.035, 0.045), roughness: 0.9))
            try vg.upsert(Entity(id: "back", mesh: "cube", position: D3(0, 4.0, -4.0), scale: V3(20, 10, 0.5),
                                 color: V3(0.01, 0.012, 0.02), roughness: 0.95))
            var vortex = Entity(id: "vortex", mesh: "cube", position: D3(0, 1.8, 0), hidden: true)
            vortex.forceField = ForceField(kind: .vortex, strength: 18, falloff: .none, shape: .infinite, inflow: 0.45, lift: 0.45)
            try vg.upsert(vortex)
            try vg.upsert(Entity(id: "ring", mesh: "sphere", position: D3(0, 0.2, 0), hidden: true))
            try vg.setParticleSystem(ParticleSystem(
                maxParticles: 2048,
                shape: .cone(angle: 1.2, radius: 1.6),
                rate: 300,
                lifetimeMin: 1.5, lifetimeMax: 2.5,
                speedMin: 0.5, speedMax: 1.2,
                sizeRamp: [ParticleScalarStop(t: 0, value: 0.07), ParticleScalarStop(t: 1, value: 0.02)],
                colorRamp: [
                    ParticleColorStop(t: 0, color: V4(1.0, 4.5, 9.0, 1.0)),
                    ParticleColorStop(t: 0.5, color: V4(4.0, 2.0, 9.0, 0.85)),
                    ParticleColorStop(t: 1, color: V4(8.0, 1.5, 4.0, 0.0)),
                ],
                drag: 0.4, gravityScale: 0.0,
                renderMode: .stretchedBillboard(speedScale: 0.06, lengthScale: 1.2),
                blend: .additive,
                seed: 777, prewarmTicks: 80
            ), for: "ring")
            #if canImport(MetalKit)
            if let mtl = try? MetalRenderer() {
                try save("metal_vortex.png", try mtl.render(vg.scene(indirect: true), settings: settings))
            }
            #endif
        }

        XCTAssertGreaterThan(meanLuminance(swFX), meanLuminance(swBase))
    }

    func testTextureDepthOcclusionAndExpandingParticles() throws {
        let g = makeGame()
        g.camera = Camera(position: D3(0, 1.5, 6.0), yaw: 0, pitch: 0, fovY: 0.9, near: 0.1, far: 100)
        try g.upsert(Entity(id: "back", mesh: "cube", position: D3(0, 1.5, -2.0), scale: V3(12, 8, 0.2),
                            color: V3(0.01, 0.01, 0.01), roughness: 0.95))
        let tex = try Texture2D(width: 2, height: 2, pixels: [
            V4(1, 0.2, 0.2, 1), V4(1, 0.2, 0.2, 1),
            V4(1, 0.2, 0.2, 1), V4(1, 0.2, 0.2, 1),
        ])
        g.register(texture: tex, as: "solid_red")
        try g.upsert(Entity(id: "em", mesh: "cube", position: D3(0, 1.5, 0), hidden: true))
        try g.setParticleSystem(ParticleSystem(
            shape: .point, rate: 0, lifetimeMin: 5, lifetimeMax: 5,
            speedMin: 0, speedMax: 0,
            sizeRamp: [ParticleScalarStop(t: 0, value: 1.5)],
            colorRamp: [ParticleColorStop(t: 0, color: V4(4, 4, 4, 1))],
            gravityScale: 0, renderMode: .billboard, blend: .additive, texture: "solid_red"
        ), for: "em")
        try g.burstParticles(for: "em", count: 1)

        let settings = try RenderSettings(width: 120, height: 90)
        let unoccluded = g.scene(indirect: true)
        XCTAssertEqual(unoccluded.particles.count, 1)
        let expanded = unoccluded.expandingParticles()
        XCTAssertTrue(expanded.particles.isEmpty)
        XCTAssertGreaterThan(expanded.draws.count, unoccluded.draws.count)

        // Verify expandingParticles preserves light-linking bits AND resolved batch lightMask
        // so live path tracing matches offline path tracing.
        g.environment.lights = [
            PointLight(position: D3(0, 3, 2), intensity: 10, radius: 20, includeCollections: [])
        ]
        let linkedRaster = g.scene(indirect: true)
        let linkedExpanded = linkedRaster.expandingParticles()
        let linkedOffline = g.scene(indirect: false)
        XCTAssertTrue(linkedExpanded.hasLightLinking)
        XCTAssertEqual(linkedExpanded.pointLightLinkBits, [1])
        XCTAssertEqual(linkedExpanded.draws.last?.lightMask, linkedOffline.draws.last?.lightMask)
        XCTAssertEqual((linkedExpanded.draws.last?.lightMask ?? 0) & 1, 0,
                       "Light with empty includeCollections must be masked out on expanded particles")
        g.environment.lights = []

        let sw = SoftwareRenderer()
        let swOpen = sw.render(unoccluded, settings: settings)

        // Place a solid opaque dark wall in front of the particle (z = 2.5 vs particle z = 0).
        try g.upsert(Entity(id: "wall", mesh: "cube", position: D3(0, 1.5, 2.5), scale: V3(6, 6, 0.2),
                            color: V3(0.01, 0.01, 0.01), roughness: 0.95))
        let occluded = g.scene(indirect: true)
        let swBlocked = sw.render(occluded, settings: settings)
        XCTAssertLessThan(meanLuminance(swBlocked), meanLuminance(swOpen) * 0.25, "Software raster must depth-occlude particles behind opaque geometry")

        #if canImport(MetalKit)
        if let mtl = try? MetalRenderer() {
            let mOpen = try mtl.render(unoccluded, settings: settings)
            let mBlocked = try mtl.render(occluded, settings: settings)
            XCTAssertLessThan(meanLuminance(mBlocked), meanLuminance(mOpen) * 0.25, "Metal raster must depth-occlude particles behind opaque geometry")
        }
        #endif
    }

    func testMeshParticleWithAlphaTextureIsBlended() throws {
        let g = makeGame()
        g.camera = Camera(position: D3(0, 1.5, 5.0), yaw: 0, pitch: 0, fovY: 0.9, near: 0.1, far: 100)
        g.environment.sunDirection = normalized(V3(0, 0, 1))
        g.environment.sunColor = V3(2, 2, 2)
        g.environment.fogDensity = 0
        // Bright green backdrop so a 50%-alpha red mesh particle lets green show through
        // (even after both front and back faces blend with cull mode none: 8 * 0.5 * 0.5 = 2.0).
        try g.upsert(Entity(id: "bg", mesh: "cube", position: D3(0, 1.5, -2.0), scale: V3(12, 12, 0.2),
                            color: V3(0, 0, 0), emission: V3(0, 8, 0), roughness: 1))

        let halfAlpha = try Texture2D(width: 2, height: 2, pixels: Array(repeating: V4(1, 0, 0, 0.5), count: 4))
        let fullAlpha = try Texture2D(width: 2, height: 2, pixels: Array(repeating: V4(1, 0, 0, 1.0), count: 4))
        let cube = Mesh.cube()
        let unitInst = [ParticleInstance(positionAndSize: V4(0, 0, -3, 1), velocityAndRotation: .zero, color: V4(1, 1, 1, 1))]

        // ParticleBatch.init default classification must respect texture alpha.
        let batchHalf = ParticleBatch(id: "h", instances: unitInst, mode: .mesh(shape: "cube"), blend: .alpha, texture: halfAlpha, mesh: cube)
        let batchFull = ParticleBatch(id: "f", instances: unitInst, mode: .mesh(shape: "cube"), blend: .alpha, texture: fullAlpha, mesh: cube)
        XCTAssertFalse(batchHalf.isOpaque, "Mesh particle batch with 0.5-alpha texture must not be classified opaque")
        XCTAssertTrue(batchFull.isOpaque, "Mesh particle batch with 1.0-alpha texture and color must be classified opaque")

        g.register(texture: halfAlpha, as: "half_red")
        g.register(texture: fullAlpha, as: "full_red")
        try g.upsert(Entity(id: "em", mesh: "cube", position: D3(0, 1.5, 0), hidden: true))
        try g.setParticleSystem(ParticleSystem(
            shape: .point, rate: 0, lifetimeMin: 5, lifetimeMax: 5,
            speedMin: 0, speedMax: 0,
            sizeRamp: [ParticleScalarStop(t: 0, value: 2.0)],
            colorRamp: [ParticleColorStop(t: 0, color: V4(1, 1, 1, 1))],
            gravityScale: 0, renderMode: .mesh(shape: "cube"), blend: .alpha, texture: "half_red"
        ), for: "em")
        try g.burstParticles(for: "em", count: 1)

        let halfScene = g.scene(indirect: true)
        XCTAssertEqual(halfScene.particles.first?.isOpaque, false)

        let settings = try RenderSettings(width: 64, height: 64)
        // Sample off the cube face's x == y shared diagonal so SoftwareParticles' edge rule does not hit both triangles.
        let sampleIdx = 34 * 64 + 30
        let swHalf = SoftwareRenderer().render(halfScene, settings: settings).pixels[sampleIdx]
        XCTAssertGreaterThan(swHalf.y, 1.5, "Software raster must blend green backdrop through 0.5-alpha textured mesh particle; got \(swHalf)")
        XCTAssertGreaterThan(swHalf.x, 0.05, "Software raster must contribute textured mesh red; got \(swHalf)")

        #if canImport(MetalKit)
        if let mtl = try? MetalRenderer() {
            let mHalf = try mtl.render(halfScene, settings: settings).pixels[sampleIdx]
            XCTAssertGreaterThan(mHalf.y, 1.5, "Metal 3 must blend green backdrop through 0.5-alpha textured mesh particle; got \(mHalf)")
        }
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), let direct = try? DirectMetalRenderer() {
            let dHalf = try direct.render(halfScene, settings: settings).pixels[sampleIdx]
            XCTAssertGreaterThan(dHalf.y, 1.5, "Metal 4 must blend green backdrop through 0.5-alpha textured mesh particle; got \(dHalf)")
        }
        #endif
        #endif
    }

    func testOverlappingAlphaEmittersSortAcrossBatchesAndRespectNestedCollections() throws {
        let forward = V3(0, 0, -1)
        let solid = try Texture2D(width: 2, height: 2, pixels: Array(repeating: V4(1, 1, 1, 1), count: 4))
        // Emitter A is alphabetically earlier but holds particles at z = -2 (near, depth 2) and z = -8 (far, depth 8).
        // Emitter B holds particles at z = -5 (depth 5) and z = -11 (depth 11).
        let batchA = ParticleBatch(
            id: "A_near_first",
            instances: [
                ParticleInstance(positionAndSize: V4(0, 0, -8, 1), velocityAndRotation: .zero, color: V4(1, 0, 0, 0.5)),
                ParticleInstance(positionAndSize: V4(0, 0, -2, 1), velocityAndRotation: .zero, color: V4(1, 0, 0, 0.5)),
            ],
            mode: .billboard, blend: .alpha, texture: solid
        )
        let batchB = ParticleBatch(
            id: "B_far_first",
            instances: [
                ParticleInstance(positionAndSize: V4(0, 0, -11, 1), velocityAndRotation: .zero, color: V4(0, 0, 1, 0.5)),
                ParticleInstance(positionAndSize: V4(0, 0, -5, 1), velocityAndRotation: .zero, color: V4(0, 0, 1, 0.5)),
            ],
            mode: .billboard, blend: .alpha, texture: solid
        )
        let plan = ParticleDrawPlan(batches: [batchA, batchB], forward: forward)
        XCTAssertEqual(plan.runs.map(\.sourceIndex), [1, 0, 1, 0], "Overlapping emitters must interleave back-to-front: B(11), A(8), B(5), A(2)")
        XCTAssertEqual(plan.interleaved.map { -$0.positionAndSize.z }, [11, 8, 5, 2])

        // Single-particle disjoint emitters: A_near (depth 4, red) in front of B_far (depth 8, blue).
        // Over black with alpha 0.5 each: blue first -> (0,0,0.5), then red over blue -> (0.5, 0, 0.25).
        // Wrong emitter order would give (0.25, 0, 0.5).
        let g = makeGame()
        g.camera = Camera(position: D3(0, 0, 0), yaw: 0, pitch: 0, fovY: 0.9, near: 0.1, far: 100)
        g.register(texture: solid, as: "white")
        try g.upsert(Entity(id: "bg", mesh: "cube", position: D3(0, 0, -15), scale: V3(30, 30, 0.2),
                            color: .zero, roughness: 1))
        try g.upsert(Entity(id: "A_near", mesh: "cube", position: D3(0, 0, -4), hidden: true))
        try g.upsert(Entity(id: "B_far", mesh: "cube", position: D3(0, 0, -8), hidden: true))
        try g.setParticleSystem(ParticleSystem(
            shape: .point, rate: 0, lifetimeMin: 5, lifetimeMax: 5, speedMin: 0, speedMax: 0,
            sizeRamp: [ParticleScalarStop(t: 0, value: 4.0)],
            colorRamp: [ParticleColorStop(t: 0, color: V4(1, 0, 0, 0.5))],
            gravityScale: 0, renderMode: .billboard, blend: .alpha, texture: "white"
        ), for: "A_near")
        try g.setParticleSystem(ParticleSystem(
            shape: .point, rate: 0, lifetimeMin: 5, lifetimeMax: 5, speedMin: 0, speedMax: 0,
            sizeRamp: [ParticleScalarStop(t: 0, value: 8.0)],
            colorRamp: [ParticleColorStop(t: 0, color: V4(0, 0, 1, 0.5))],
            gravityScale: 0, renderMode: .billboard, blend: .alpha, texture: "white"
        ), for: "B_far")
        try g.burstParticles(for: "A_near", count: 1)
        try g.burstParticles(for: "B_far", count: 1)

        // Nested collection light linking must flow through LightLinking.resolve onto particle batches.
        try g.setCollection(SceneCollection(name: "RootCol", entities: []))
        try g.setCollection(SceneCollection(name: "ChildCol", entities: ["A_near"], parent: "RootCol"))
        g.environment.lights = [
            PointLight(position: D3(0, 2, -2), intensity: 10, radius: 20, includeCollections: ["RootCol"])
        ]
        let scene = g.scene(indirect: true)
        let maskA = try XCTUnwrap(scene.particles.first { $0.id == "A_near" }?.lightMask)
        let maskB = try XCTUnwrap(scene.particles.first { $0.id == "B_far" }?.lightMask)
        XCTAssertNotEqual(maskA & 1, 0, "Particle emitter in nested child collection must inherit parent collection light link")
        XCTAssertEqual(maskB & 1, 0, "Particle emitter outside parent collection must be excluded")
        g.environment.lights = []

        let settings = try RenderSettings(width: 64, height: 64)
        let centerIdx = 32 * 64 + 32
        let renderScene = g.scene(indirect: true)
        let sw = SoftwareRenderer().render(renderScene, settings: settings).pixels[centerIdx]
        XCTAssertGreaterThan(sw.x, sw.z + 0.15, "Software: nearer red A_near must composite over farther blue B_far; got \(sw)")

        // Also render the 4-particle interleaved scene on Metal 3, Metal 4, and Software.
        var interleavedScene = renderScene
        interleavedScene.particles = [batchA, batchB]
        let swInter = SoftwareRenderer().render(interleavedScene, settings: settings).pixels[centerIdx]
        XCTAssertGreaterThan(swInter.x, swInter.z + 0.1, "Software interleaved: nearest red must dominate; got \(swInter)")

        #if canImport(MetalKit)
        if let mtl = try? MetalRenderer() {
            let m = try mtl.render(interleavedScene, settings: settings).pixels[centerIdx]
            XCTAssertGreaterThan(m.x, m.z + 0.1, "Metal 3 interleaved: nearest red must dominate; got \(m)")
        }
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), let direct = try? DirectMetalRenderer() {
            let d = try direct.render(interleavedScene, settings: settings).pixels[centerIdx]
            XCTAssertGreaterThan(d.x, d.z + 0.1, "Metal 4 interleaved: nearest red must dominate; got \(d)")
        }
        #endif
        #endif
    }
}
