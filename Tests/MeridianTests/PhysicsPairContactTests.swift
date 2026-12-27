import Dispatch
import Foundation
import XCTest
@testable import Meridian

final class PhysicsPairContactTests: XCTestCase {
    /// Separate supports, a sensor that reports every body, and a ball
    /// that arrives at the first sleeper after the supports have settled.
    private func yard(count: Int = 132) throws -> Game {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "base", position: D3(8, -0.5, 8), scale: V3(36, 1, 36), solid: true))
        try game.upsert(Entity(id: "gate", position: D3(8, 0.5, 8), scale: V3(36, 0.1, 36),
                               body: Body(kind: .trigger)))
        for i in 0..<count {
            let p = D3(Double(i % 12) * 1.5, 0.5, Double(i / 12) * 1.5)
            let shape: Body.Shape = i % 7 == 1 ? .cylinder : (i % 7 == 2 ? .sphere : .box)
            try game.upsert(Entity(id: "box\(i)", position: p, body: Body(restitution: 0, shape: shape)))
        }
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(-3, 0.5, 0), scale: V3(repeating: 0.5),
                               velocity: D3(4, 0, 0), body: Body(gravity: 0, shape: .sphere)))
        return game
    }

    /// Compare reports in delivery order, including triggers, impulse totals
    /// and points. A final position checksum alone misses row reordering.
    private func compare(_ reference: Game, _ other: Game, ticks: Int, observe: (Game) -> Void = { _ in }) throws {
        for tick in 1...ticks {
            reference.step()
            other.step()
            let whereAt = "tick \(tick), \(other.physicsThreads) threads"
            XCTAssertEqual(other.contacts, reference.contacts, whereAt)
            XCTAssertEqual(other.physicsWorld.thrusts, reference.physicsWorld.thrusts, whereAt)
            XCTAssertEqual(other.physicsWorld.manifolds.loads, reference.physicsWorld.manifolds.loads, whereAt)
            XCTAssertEqual(other.physicsWorld.work, reference.physicsWorld.work, whereAt)
            XCTAssertEqual(other.entities, reference.entities, whereAt)
            XCTAssertEqual(other.sleepingBodyCount, reference.sleepingBodyCount, whereAt)
            observe(other)
        }
        XCTAssertEqual(try other.save(), try reference.save())
    }

    func testWarmRestartAndRepeatedRunsAcrossWorkerCounts() throws {
        let reference = try yard()
        reference.step(ticks: 6)
        XCTAssertGreaterThan(reference.physicsWorld.work.resumed, 0)
        let saved = try reference.save()
        for threads in [2, 3, 3] {
            let serial = Game(terrain: false), parallel = Game(terrain: false)
            try serial.load(saved)
            try parallel.load(saved)
            parallel.physicsThreads = threads
            let probe = ContactProbe()
            parallel.physicsWorld.contactProbe = probe
            try compare(serial, parallel, ticks: 36)
            XCTAssertGreaterThan(probe.dispatches, 0)
            XCTAssertEqual(probe.peakWorkers, threads)
            XCTAssertGreaterThan(probe.wakes, 0)
            XCTAssertGreaterThan(parallel.sleepingBodyCount, 0)
            XCTAssertFalse(parallel.physicsRest.sleeping("box0"))
            XCTAssertTrue(parallel.contacts.contains(where: \.trigger))
        }
        reference.step(ticks: 36)
        let restarted = Game(terrain: false)
        try restarted.load(saved)
        restarted.physicsThreads = 4
        restarted.step(ticks: 36)
        XCTAssertEqual(try restarted.save(), try reference.save())
    }

    func testTurningSplitWithParallelCalmPassAndGlobalSlices() throws {
        func scene(split: Bool, threads: Int) throws -> Game {
            let game = try yard()
            game.physics.substeps = 1
            let angle = 0.4
            try game.upsert(Entity(id: "bar", position: D3(0, 5, 0), scale: V3(2, 0.1, 0.02),
                                   body: Body(mass: 5, restitution: 0, friction: 0, gravity: 0,
                                              angularVelocity: V3(0, 40, 0))))
            var stop = Entity(id: "stop", position: D3(cos(angle), 5, -sin(angle)), scale: V3(0.5, 0.5, 0.02), solid: true)
            stop.rotation = Quaternion(axis: D3(0, 1, 0), angle: angle)
            try game.upsert(stop)
            // Inside the swept padding of the first turn, above the actual
            // blade. The fast group has enough candidates to dispatch too.
            for i in 0..<132 {
                try game.upsert(Entity(id: "pin\(i)", position: D3(Double(i - 66) * 0.012, 5.07, 0),
                                       scale: V3(repeating: 0.01), solid: true))
            }
            game.physicsWorld.splitTOI = split
            if !split {
                try game.upsert(Entity(id: "base", mesh: "cube", position: D3(8, -0.5, 8), scale: V3(36, 1, 36),
                                       body: Body(kind: .kinematic, shape: .mesh)))
                game.physicsWorld.changes = PhysicsChanges(without: [.depths, .parted, .claimed, .stacked, .paired])
            }
            game.physicsThreads = threads
            return game
        }
        for split in [true, false] {
            let serial = try scene(split: split, threads: 1)
            let parallel = try scene(split: split, threads: 4)
            let probe = ContactProbe()
            parallel.physicsWorld.contactProbe = probe
            var touched = false
            try compare(serial, parallel, ticks: 2) { game in
                if game.contacts.contains(where: { Set([$0.a, $0.b]) == ["bar", "stop"] }) { touched = true }
            }
            XCTAssertTrue(touched)
            XCTAssertGreaterThan(probe.parallelPairs, 0)
            if split {
                XCTAssertGreaterThan(probe.fastDispatches, 0)
                XCTAssertGreaterThan(probe.calmDispatches, 0)
            }
        }
    }

    func testSmallPairsStaySerialAndLargeSlicesReduceInAdmissionOrder() throws {
        let small = try yard(count: 3)
        small.physicsThreads = 64
        let smallProbe = ContactProbe()
        small.physicsWorld.contactProbe = smallProbe
        small.step()
        XCTAssertGreaterThan(smallProbe.candidates, 0)
        XCTAssertEqual(smallProbe.dispatches, 0)
        XCTAssertTrue(small.physicsWorld.contactBatches.isEmpty)

        // Every pair touches. A full wave leaves a short serial tail.
        // Compare the tree's order with the sweep's across the join.
        func sensors(threads: Int) throws -> Game {
            let game = Game(terrain: false)
            try game.upsert(Entity(id: "moving", position: .zero, velocity: D3(0, 0.1, 0), body: Body(gravity: 0)))
            for i in 0..<46 {
                try game.upsert(Entity(id: "sensor\(i)", position: .zero, body: Body(kind: .trigger, shape: .sphere)))
            }
            game.physicsWorld.sweepLimit = threads == 1 ? .max : 0
            game.physicsThreads = threads
            game.physicsWorld.contactProbe = ContactProbe()
            return game
        }
        let serial = try sensors(threads: 1), parallel = try sensors(threads: 2)
        try compare(serial, parallel, ticks: 2)
        let probe = try XCTUnwrap(parallel.physicsWorld.contactProbe)
        XCTAssertEqual(try XCTUnwrap(serial.physicsWorld.contactProbe).dispatches, 0)
        XCTAssertEqual(probe.peakWorkers, 2)
        XCTAssertGreaterThanOrEqual(probe.dispatches, 2)
        XCTAssertGreaterThan(probe.candidates, probe.parallelPairs)
        XCTAssertEqual(parallel.contacts.count, 47 * 46 / 2)
        XCTAssertTrue(parallel.contacts.allSatisfy { $0.trigger && $0.impulse == 0 })
    }

    /// Reporting only. The step time includes island solving. The pair
    /// timer spans intersection, the synchronous join and row registration.
    func testContactBenchmark() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_CONTACT_BENCHMARK"] == "1",
                          "Set MERIDIAN_CONTACT_BENCHMARK=1 to compare contact scheduling in release mode")
        let scenes: [(PhysicsBenchmark, Int)] = [(.stack, 6), (.mound, 90), (.field, 36), (.piles, 7)]
        let ticks = 12
        for (scene, warmup) in scenes {
            var baseline: (bytes: Data, counts: [Int])?
            for threads in [1, 2, 4] {
                let (game, _) = try scene.build()
                game.physicsThreads = threads
                game.step(ticks: warmup)
                let probe = ContactProbe()
                game.physicsWorld.contactProbe = probe
                let start = DispatchTime.now().uptimeNanoseconds
                game.step(ticks: ticks)
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                let bytes = try game.save()
                let stages = [probe.slices, probe.candidates, probe.patches, probe.points, probe.rows]
                if let baseline {
                    XCTAssertEqual(bytes, baseline.bytes, scene.rawValue)
                    XCTAssertEqual(stages, baseline.counts, scene.rawValue)
                } else {
                    baseline = (bytes, stages)
                }
                if scene == .field { XCTAssertGreaterThan(game.sleepingBodyCount, 0) }
                if scene == .stack || threads == 1 { XCTAssertEqual(probe.dispatches, 0) }
                if threads > 1 && (scene == .piles || scene == .mound) { XCTAssertGreaterThan(probe.dispatches, 0) }
                XCTAssertLessThanOrEqual(probe.peakWorkers, threads)
                let unit = 1_000_000.0 * Double(ticks)
                print("contacts scene=\(scene.rawValue) threads=\(threads) ticks=\(ticks) sleeping=\(game.sleepingBodyCount)"
                      + " slices=\(probe.slices) candidates=\(probe.candidates) patches=\(probe.patches)"
                      + " points=\(probe.points) rows=\(probe.rows) dispatches=\(probe.dispatches)"
                      + " parallelPairs=\(probe.parallelPairs) peakWorkers=\(probe.peakWorkers)"
                      + " pairMsPerTick=\(Double(probe.nanoseconds) / unit) stepMsPerTick=\(Double(elapsed) / unit)")
            }
        }
    }
}
