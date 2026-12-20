import Foundation
import XCTest
@testable import Meridian

final class PerIslandTOITests: XCTestCase {
    private func buildProjectileAndCalmScene(calmCount: Int, sleeping: Bool = false) throws -> Game {
        let game = Game(terrain: false)
        // Floor far beneath the calm bodies.
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                               scale: V3(400, 1, 400), solid: true))
        // Static target wall on the +X side for the fast projectile.
        try game.upsert(Entity(id: "wall", mesh: "cube", position: D3(5.0, 2.0, 0),
                               scale: V3(0.5, 6.0, 6.0), solid: true))
        // Fast projectile aimed straight at the wall (triggers TOI split).
        try game.upsert(Entity(id: "bullet", mesh: "sphere", position: D3(4.2, 2.0, 0),
                               scale: V3(repeating: 0.2),
                               velocity: D3(80, 0, 0),
                               body: Body(kind: .dynamic, mass: 0.5, restitution: 0.5, gravity: 0, shape: .sphere)))

        // Calm separated bodies placed far away from the projectile (x <= -10),
        // spaced apart so each rests or falls independently without overlapping the bullet.
        let side = max(1, Int(ceil(Double(calmCount).squareRoot())))
        for i in 0..<calmCount {
            let row = i / side
            let col = i % side
            let y: Double = sleeping ? 0.25 : 0.35 + Double(i % 3) * 0.05
            let id = String(format: "calm_%05d", i)
            try game.upsert(Entity(id: id, mesh: "cube",
                                   position: D3(-15.0 - Double(col) * 1.5, y, Double(row - side / 2) * 1.5),
                                   scale: V3(repeating: 0.5),
                                   body: Body(kind: .dynamic, mass: 1.0, restitution: 0.0, friction: 0.6)))
        }
        return game
    }

    func testCalmBodiesStepOnceWhileFastProjectileIsSliced() throws {
        let calmCount = 24
        let game = try buildProjectileAndCalmScene(calmCount: calmCount)
        let substeps = game.physics.substeps

        var sawSplit = false
        var hitWall = false
        for _ in 0..<5 {
            game.step()
            let w = game.physicsWorld.work
            if w.toiSplits > 0 {
                sawSplit = true
                // Every calm body advances once per physical substep (plus the bullet itself
                // advances once on each substep that did not split).
                XCTAssertEqual(w.toiCalmSubsteps, substeps)
                XCTAssertEqual(w.toiCalmBodyAdvances, calmCount * substeps + (substeps - w.toiSplits))
                // The fast projectile takes more than 1 sub-slice in the substep that split.
                XCTAssertGreaterThan(w.toiFastSubsteps, w.toiSplits)
                XCTAssertGreaterThanOrEqual(game.physicsWorld.lastTOISubsteps, 2)
            }
            if let b = game.entities["bullet"], b.velocity.x < 0 {
                hitWall = true
            }
        }
        XCTAssertTrue(sawSplit, "Expected fast projectile to trigger a per-island TOI split")
        XCTAssertTrue(hitWall, "Expected fast projectile to collide with and rebound from the wall")
        let finalBullet = try XCTUnwrap(game.entities["bullet"])
        XCTAssertLessThan(finalBullet.position.x, 4.75, "Projectile must not tunnel through the wall")
    }

    func testNoSplitPathIsBitIdenticalToGlobal() throws {
        func makeCalm() throws -> Game {
            let g = Game(terrain: false)
            try g.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                                scale: V3(40, 1, 40), solid: true))
            for i in 0..<12 {
                try g.upsert(Entity(id: "b\(i)", mesh: "cube",
                                    position: D3(Double(i - 6) * 1.2, 0.25 + Double(i % 2) * 0.6, 0),
                                    scale: V3(repeating: 0.5),
                                    body: Body(kind: .dynamic, mass: 1.0)))
            }
            return g
        }
        let split = try makeCalm()
        let global = try makeCalm()
        global.physicsWorld.splitTOI = false
        for _ in 0..<30 {
            split.step()
            global.step()
            XCTAssertEqual(split.physicsWorld.work.toiSplits, 0)
            XCTAssertEqual(try split.save(), try global.save())
        }
    }

    func testDeterministicAcrossRunsAndThreadCounts() throws {
        func run(threads: Int) throws -> Data {
            let game = try buildProjectileAndCalmScene(calmCount: 40)
            game.physicsThreads = threads
            game.step(ticks: 20)
            return try game.save()
        }
        let ref = try run(threads: 1)
        XCTAssertEqual(try run(threads: 1), ref)
        XCTAssertEqual(try run(threads: 2), ref)
        XCTAssertEqual(try run(threads: 4), ref)
    }

    func testReboundAndCrossGroupContactAreNotDropped() throws {
        // Projectile bounces off an angled wall directly into a waiting calm box
        // located outside its initial pre-bounce swept path.
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                               scale: V3(40, 1, 40), solid: true))
        var wall = Entity(id: "wall", mesh: "cube", position: D3(2.0, 1.0, 0),
                          scale: V3(0.4, 4.0, 4.0), solid: true)
        wall.yaw = Float.pi * 0.25
        try game.upsert(wall)
        // Waiting calm box placed to the side (+Z) where the bullet ricochets.
        try game.upsert(Entity(id: "target", mesh: "cube", position: D3(1.5, 1.0, 0.9),
                               scale: V3(repeating: 0.5),
                               body: Body(kind: .dynamic, mass: 0.5, restitution: 0.6, gravity: 0)))
        // Distant calm box so per-island TOI activates.
        try game.upsert(Entity(id: "far", mesh: "cube", position: D3(-20, 0.25, 0),
                               scale: V3(repeating: 0.5),
                               body: Body(kind: .dynamic, mass: 1.0)))
        try game.upsert(Entity(id: "bullet", mesh: "sphere", position: D3(1.0, 1.0, 0),
                               scale: V3(repeating: 0.2),
                               velocity: D3(90, 0, 0),
                               body: Body(kind: .dynamic, mass: 1.0, restitution: 0.95, friction: 0, gravity: 0, shape: .sphere)))

        let startTarget = try XCTUnwrap(game.entities["target"]).position
        game.step(ticks: 10)
        let endTarget = try XCTUnwrap(game.entities["target"]).position
        let moved = (endTarget - startTarget).norm
        let vel = try XCTUnwrap(game.entities["target"]).velocity.norm
        XCTAssertTrue(moved > 0.05 || vel > 0.5, "Ricochet must strike the waiting target (moved=\(moved), vel=\(vel))")
    }

    func testScalingBenchmark1kAnd10k() throws {
        func measure(calmCount: Int, ticks: Int, split: Bool) throws -> (msPerTick: Double, splits: Int, fallbacks: Int, peakSub: Int) {
            let game = try buildProjectileAndCalmScene(calmCount: calmCount, sleeping: true)
            game.physicsWorld.splitTOI = split
            // Put the fast projectile inside a tight perfectly elastic bounce corridor so it
            // bounces many times per substep and exercises deep TOI slicing continuously.
            let elasticWall = Body(kind: .kinematic, mass: 1, restitution: 1.0, friction: 0.0)
            try game.upsert(Entity(id: "wall", mesh: "cube", position: D3(4.7, 2.0, 0),
                                   scale: V3(0.5, 6.0, 6.0), body: elasticWall))
            try game.upsert(Entity(id: "wallBack", mesh: "cube", position: D3(3.6, 2.0, 0),
                                   scale: V3(0.5, 6.0, 6.0), body: elasticWall))
            var bullet = try XCTUnwrap(game.entities["bullet"])
            bullet.position = D3(4.15, 2.0, 0)
            bullet.body?.restitution = 1.0
            bullet.body?.friction = 0.0
            bullet.velocity = D3(250, 0, 0)
            try game.upsert(bullet)
            game.step()
            var totalSplits = 0
            var totalFallbacks = 0
            var peakSub = 0
            let t0 = Date()
            for _ in 0..<ticks {
                game.step()
                let w = game.physicsWorld.work
                totalSplits += w.toiSplits
                totalFallbacks += w.toiFallbacks
                peakSub = max(peakSub, w.maxTOISubsteps)
            }
            let ms = Date().timeIntervalSince(t0) * 1000.0 / Double(ticks)
            return (ms, totalSplits, totalFallbacks, peakSub)
        }

        let r1kSplit = try measure(calmCount: 1_000, ticks: 10, split: true)
        let r1kGlobal = try measure(calmCount: 1_000, ticks: 10, split: false)
        print(String(format: "[PerIslandTOI 1k] split=%.2f ms/tick (splits=%d fb=%d peak=%d) global=%.2f ms/tick (peak=%d) speedup=%.2fx",
                     r1kSplit.msPerTick, r1kSplit.splits, r1kSplit.fallbacks, r1kSplit.peakSub,
                     r1kGlobal.msPerTick, r1kGlobal.peakSub,
                     r1kGlobal.msPerTick / max(1e-6, r1kSplit.msPerTick)))
        XCTAssertGreaterThan(r1kSplit.splits, 0)
        XCTAssertEqual(r1kSplit.fallbacks, 0)

        guard ProcessInfo.processInfo.environment["CI"] == nil else { return }
        let r10kSplit = try measure(calmCount: 10_000, ticks: 5, split: true)
        let r10kGlobal = try measure(calmCount: 10_000, ticks: 5, split: false)
        print(String(format: "[PerIslandTOI 10k] split=%.2f ms/tick (splits=%d fb=%d peak=%d) global=%.2f ms/tick (peak=%d) speedup=%.2fx",
                     r10kSplit.msPerTick, r10kSplit.splits, r10kSplit.fallbacks, r10kSplit.peakSub,
                     r10kGlobal.msPerTick, r10kGlobal.peakSub,
                     r10kGlobal.msPerTick / max(1e-6, r10kSplit.msPerTick)))
        XCTAssertGreaterThan(r10kSplit.splits, 0)
        XCTAssertEqual(r10kSplit.fallbacks, 0)
    }

    func testDistanceJointToMovingKinematicMatchesGlobalTOI() throws {
        func run(split: Bool) throws -> (pos: D3, vel: D3, splits: Int) {
            let game = Game(terrain: false)
            game.physicsWorld.splitTOI = split
            try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.5, 0),
                                   scale: V3(400, 1, 400), solid: true))
            // Low static wall in front of `fast` (y = 3.5...5.5) to trigger TOI pair splits
            // while staying completely clear of the moving kinematic `anchor` at y = 7.0.
            try game.upsert(Entity(id: "wall", mesh: "cube", position: D3(0.8, 4.5, 0),
                                   scale: V3(0.4, 2.0, 4.0), solid: true))
            // Moving kinematic anchor kept well separated from the fast body (no collision pair).
            try game.upsert(Entity(id: "anchor", mesh: "cube", position: D3(0, 7.0, 0),
                                   scale: V3(repeating: 0.4),
                                   velocity: D3(40, 0, 0),
                                   body: Body(kind: .kinematic, mass: 1.0, restitution: 0, gravity: 0)))
            // Fast dynamic sphere triggering TOI splits while tethered to the moving kinematic anchor.
            try game.upsert(Entity(id: "fast", mesh: "sphere", position: D3(0, 5.0, 0),
                                   scale: V3(repeating: 0.2),
                                   velocity: D3(90, 0, 0),
                                   body: Body(kind: .dynamic, mass: 1.0, restitution: 0.2, gravity: 0, shape: .sphere)))
            try game.setJoint(DistanceJoint(a: "fast", b: "anchor", length: 2.0), named: "tether")
            // Distant calm dynamic body so island splitting executes rather than early-returning.
            try game.upsert(Entity(id: "calm", mesh: "cube", position: D3(-50, 0.5, 0),
                                   scale: V3(repeating: 0.5),
                                   body: Body(kind: .dynamic, mass: 1.0)))
            var splits = 0
            for _ in 0..<4 {
                game.step()
                splits += game.physicsWorld.work.toiSplits
            }
            let e = try XCTUnwrap(game.entities["fast"])
            return (e.position, e.velocity, splits)
        }

        let splitRes = try run(split: true)
        let globalRes = try run(split: false)
        XCTAssertGreaterThan(splitRes.splits, 0, "Expected per-island TOI splitting with fast body + calm body")
        XCTAssertEqual(splitRes.pos.x, globalRes.pos.x, accuracy: 1e-3, "pos.x mismatch: \(splitRes.pos) vs \(globalRes.pos)")
        XCTAssertEqual(splitRes.pos.y, globalRes.pos.y, accuracy: 1e-3, "pos.y mismatch: \(splitRes.pos) vs \(globalRes.pos)")
        XCTAssertEqual(splitRes.pos.z, globalRes.pos.z, accuracy: 1e-3, "pos.z mismatch: \(splitRes.pos) vs \(globalRes.pos)")
        XCTAssertEqual(splitRes.vel.x, globalRes.vel.x, accuracy: 5e-2, "vel.x mismatch: \(splitRes.vel) vs \(globalRes.vel)")
        XCTAssertEqual(splitRes.vel.y, globalRes.vel.y, accuracy: 5e-2, "vel.y mismatch: \(splitRes.vel) vs \(globalRes.vel)")
    }
}
