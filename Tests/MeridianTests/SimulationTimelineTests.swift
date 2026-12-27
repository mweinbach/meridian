import Foundation
import XCTest
@testable import Meridian

final class SimulationTimelineTests: XCTestCase {
    private let source = SimulationCacheSource(sequence: "take")
    private let replace = SimulationBakeOptions(replace: true)

    private func file(_ name: String = "take") -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("simulation-\(UUID().uuidString)")
            .appendingPathComponent(name + ".mcache")
        let directory = url.deletingLastPathComponent()
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return url
    }

    private func stage() throws -> Game {
        let scene = Game(terrain: false)
        try scene.upsert(Entity(id: "handle", position: D3(0, 3, 0), body: Body(mass: 1)))
        try scene.upsert(Entity(id: "weight", position: D3(1.5, 3, 0), body: Body(mass: 4)))
        var line = Entity(id: "line", position: D3(0, 3, 0))
        line.deformable = Deformable(kind: .rope, pins: [
            DeformablePin(vertices: [0], to: "handle"), DeformablePin(vertices: [12], to: "weight", attach: true)
        ], rope: DeformableRope(points: [.zero, D3(1.5, 0, 0)], segments: 12))
        try scene.upsert(line)
        try direct(scene, end: 2)
        return scene
    }

    private func direct(_ scene: Game, end: Double) throws {
        let drive = PropertyTrack(target: .entity("handle"), path: "position",
                                  keys: [(0, [0, 3, 0]), (20, [0, 3, 0]), (40, [0, 3, end * 0.05])],
                                  interpolation: .linear)
        let gate = PropertyTrack(target: .entity("handle"), path: "physics.kinematic",
                                 keys: [(0, [1]), (43, [0])], interpolation: .constant)
        try scene.setCutscene(Cutscene(duration: 48, cameras: [
            CameraKey(tick: 0, position: D3(0, 4, 10)),
            CameraKey(tick: 20, position: D3(0, 3, 9), interpolation: .linear),
            CameraKey(tick: 40, position: D3(end, 3, 7))
        ], tracks: [drive, gate]), named: "take")
    }

    func testLateKeyReusesOnlyTheUnaffectedWorldAndMatchesAFullBake() throws {
        let game = try stage(), url = file(), reference = file("reference")
        let original = try game.save()
        try SimulationCache.bake(game, source: source, frames: 49, to: url)
        let openPlayer = try SimulationCachePlayer(url: url, scene: game)
        try direct(game, end: -4)
        let edited = try game.save()
        let plan = try SimulationCache.timeline(of: url, scene: game, source: source, frames: 49)
        guard case .stale = plan.status else { return XCTFail("An edited file is never playable as-is") }
        XCTAssertEqual(plan.remaining, 19..<49, "the previous segment and a sweep guard tick are dirty")
        XCTAssertFalse(plan.ready)
        XCTAssertGreaterThan(plan.decodedFrameBytes, 0)
        XCTAssertGreaterThan(plan.estimatedBytes, 0)
        XCTAssertEqual(plan.stored, 49)
        let report = try SimulationCache.bake(game, source: source, frames: 49, to: url, options: replace)
        XCTAssertEqual(report.resumedAt, 19)
        XCTAssertEqual(report.baked, 30)
        XCTAssertEqual(try game.save(), edited, "rebaking leaves the document alone")
        try SimulationCache.bake(game, source: source, frames: 49, to: reference)
        let a = try SimulationCacheReader(url: url), b = try SimulationCacheReader(url: reference)
        for i in [0, 1, 8, 17, 18, 19, 20, 29, 30, 39, 40, 47, 48] {
            XCTAssertEqual(try a.columns(at: i), try b.columns(at: i), "all columns including events at \(i)")
        }
        let player = try SimulationCachePlayer(url: url, scene: game)
        XCTAssertEqual(try player.seek(6).cutscenes["take"], game.cutscenes["take"])
        let full = try SimulationCachePlayer(url: reference, scene: game)
        XCTAssertEqual(try player.present(at: 18.5).save(), try full.present(at: 18.5).save())
        let earlier = Game(terrain: false)
        try earlier.load(original)
        // Read an uncached frame after replacement. Each player keeps the generation it opened.
        XCTAssertEqual(try openPlayer.seek(40).cutscenes["take"], earlier.cutscenes["take"])
        XCTAssertEqual(try player.seek(40).cutscenes["take"], game.cutscenes["take"])
        XCTAssertThrowsError(try SimulationCachePlayer(url: url, scene: earlier))
        XCTAssertTrue(try SimulationCache.timeline(of: url, scene: game, source: source, frames: 49).ready)
    }

    func testPinsInvalidateBothDirectionsAndUnrelatedFilesDoNot() throws {
        let game = try stage(), url = file()
        try SimulationCache.bake(game, source: source, frames: 24, to: url)
        let neighbour = url.deletingLastPathComponent().appendingPathComponent("take-old.mcache")
        try Data("not a checkpoint".utf8).write(to: neighbour)
        let plan = try SimulationCache.timeline(of: url, scene: game, source: source, frames: 24)
        XCTAssertTrue(plan.ready)
        let soft = try XCTUnwrap(plan.tracks.first { $0.entities.contains("line") })
        let rigid = try XCTUnwrap(plan.tracks.first { $0.entities.contains("weight") })
        XCTAssertTrue(soft.inputs.contains("weight"))
        XCTAssertTrue(soft.inputs.contains("handle"))
        XCTAssertTrue(rigid.inputs.contains("line"))
        try direct(game, end: -1)
        var carrier = try XCTUnwrap(game.entities["weight"])
        carrier.position.z += 0.1
        try game.upsert(carrier)
        let stale = try SimulationCache.timeline(of: url, scene: game, source: source, frames: 24)
        XCTAssertEqual(stale.reusable, 0, "a changed pin carrier invalidates every solver")
        let report = try SimulationCache.bake(game, source: source, frames: 24, to: url, options: replace)
        XCTAssertNil(report.resumedAt)
        XCTAssertEqual(report.baked, 24)
        XCTAssertEqual(try Data(contentsOf: neighbour), Data("not a checkpoint".utf8))
    }

    func testCancellationDuringPrefixAndDuringSimulationKeepsThePreviousGeneration() throws {
        let game = try stage(), url = file()
        try SimulationCache.bake(game, source: source, frames: 42, to: url)
        let original = try Data(contentsOf: url)
        let prior = try game.fork()
        try direct(game, end: -2)
        for stop in [4, 25, 41] {
            var latest = 0
            XCTAssertThrowsError(try SimulationCache.bake(game, source: source, frames: 42, to: url, options: replace,
                                                         progress: { latest = $0 }, cancelled: { latest >= stop })) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertEqual(try Data(contentsOf: url), original)
            XCTAssertEqual(try SimulationCachePlayer(url: url, scene: prior).frames, 42)
            let files = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            XCTAssertEqual(files, [url.lastPathComponent])
        }
    }

    func testImportedGeometryIsPinnedByContentButSiblingOutputsAreIgnored() throws {
        let scene = try stage(), url = file()
        let root = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let mesh = root.appendingPathComponent("support.obj")
        let receipt = root.appendingPathComponent("shot-0004.receipt")
        let original = Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".utf8)
        try original.write(to: mesh)
        try scene.register(SceneAsset(kind: "mesh", path: "support.obj"), as: "support", assetRoot: root)
        try scene.upsert(Entity(id: "guide", mesh: "support", position: D3(0, 1, 0)))
        try SimulationCache.bake(scene, source: source, frames: 24, to: url)
        try Data("separate receipt".utf8).write(to: receipt)
        XCTAssertTrue(try SimulationCache.timeline(of: url, scene: scene, source: source, frames: 24).ready)
        try Data("v 0 0 0\nv 2 0 0\nv 0 1 0\nf 1 2 3\n".utf8).write(to: mesh)
        guard case .stale(let why) = SimulationCache.status(of: url, scene: scene, source: source) else {
            return XCTFail("A path alone cannot stand in for the source geometry")
        }
        XCTAssertTrue(why.joined().contains("asset"))
        try direct(scene, end: -2)
        XCTAssertEqual(try SimulationCache.timeline(of: url, scene: scene, source: source, frames: 24).reusable, 0)
        try original.write(to: mesh)
        XCTAssertGreaterThan(try SimulationCache.timeline(of: url, scene: scene, source: source, frames: 24).reusable, 0)
        try SimulationCache.bake(scene, source: source, frames: 24, to: url, options: replace)
        XCTAssertEqual(try Data(contentsOf: receipt), Data("separate receipt".utf8))
    }

    func testRestoreAndContinuationPreserveSolverState() throws {
        let game = try stage(), url = file()
        try SimulationCache.bake(game, source: source, frames: 15, to: url)
        let player = try SimulationCachePlayer(url: url, scene: game)
        let resumed = try XCTUnwrap(try player.continuation())
        let stepped = try game.cacheStart(source)
        stepped.step(ticks: 14)
        for _ in 0..<6 {
            XCTAssertEqual(try resumed.simulationColumns(), try stepped.simulationColumns())
            stepped.step()
            resumed.step()
        }
        let original = try Data(contentsOf: url)
        var latest = 0
        XCTAssertThrowsError(try SimulationCache.bake(game, source: source, frames: 32, to: url,
                                                     progress: { latest = $0 }, cancelled: { latest >= 19 }))
        XCTAssertEqual(try Data(contentsOf: url), original)
        let extended = try SimulationCache.bake(game, source: source, frames: 32, to: url)
        XCTAssertEqual(extended.resumedAt, 15)
        XCTAssertEqual(extended.baked, 17)
    }

    func testPublishedGenerationChangedDuringBakeIsNotOverwritten() throws {
        let game = try stage(), url = file(), other = file("other")
        try SimulationCache.bake(game, source: source, frames: 23, to: url)
        try SimulationCache.bake(game, source: source, frames: 12, to: other)
        let newer = try Data(contentsOf: other)
        try direct(game, end: -3)
        var failure: Error?
        XCTAssertThrowsError(try SimulationCache.bake(game, source: source, frames: 28, to: url, options: replace, progress: { tick in
            if tick == 21 {
                do { try newer.write(to: url, options: .atomic) } catch { failure = error }
            }
        }))
        XCTAssertNil(failure)
        XCTAssertEqual(try Data(contentsOf: url), newer)
    }

    func testPinnedShotCannotDonateAWholeSequenceCheckpoint() throws {
        let game = try stage(), url = file()
        var sequence = try XCTUnwrap(game.cutscenes["take"])
        sequence.shots = [Shot(name: "close", start: 0, end: 48)]
        try game.setCutscene(sequence, named: "take")
        let pinned = SimulationCacheSource(sequence: "take", shot: "close")
        try SimulationCache.bake(game, source: pinned, frames: 30, to: url)
        let plan = try SimulationCache.timeline(of: url, scene: game, source: source, frames: 30)
        XCTAssertEqual(plan.reusable, 0)
        XCTAssertThrowsError(try SimulationCachePlayer(url: url, scene: game, source: source))
        let report = try SimulationCache.bake(game, source: source, frames: 30, to: url, options: replace)
        XCTAssertNil(report.resumedAt)
        XCTAssertEqual(report.baked, 30)
    }

    func testCoupledWaterAndCostumeParityAcrossHandoff() throws {
        let scene = try CacheStage.workshop(ocean: false)
        let url = file(), full = file("full")
        func camera(_ x: Double) throws {
            try scene.setCutscene(Cutscene(duration: 30, cameras: [
                CameraKey(tick: 0, position: D3(0, 3, 10)),
                CameraKey(tick: 12, position: D3(0, 3, 8), interpolation: .linear),
                CameraKey(tick: 29, position: D3(x, 3, 7))
            ]), named: "take")
        }
        try camera(4)
        try SimulationCache.bake(scene, source: source, frames: 31, to: url)
        try camera(-3)
        let plan = try SimulationCache.timeline(of: url, scene: scene, source: source, frames: 31)
        XCTAssertTrue(plan.tracks.contains { $0.entities.contains("tank") })
        XCTAssertTrue(plan.tracks.contains { $0.entities.contains("banner") && $0.inputs.contains("tank") })
        let report = try SimulationCache.bake(scene, source: source, frames: 31, to: url, options: replace)
        XCTAssertEqual(report.resumedAt, 11)
        try SimulationCache.bake(scene, source: source, frames: 31, to: full)
        let edited = try SimulationCacheReader(url: url), reference = try SimulationCacheReader(url: full)
        for n in [0, 1, 10, 11, 12, 19, 28, 30] {
            XCTAssertEqual(try edited.columns(at: n), try reference.columns(at: n), "coupled tick \(n)")
        }
    }

    func testSmokeAndLossyDisplayFramesCannotSeedALateEdit() throws {
        for smoke in [true, false] {
            let game = try stage(), url = file()
            var options = replace
            if smoke {
                var domain = Entity(id: "domain", position: D3(3, 2, 1))
                domain.smokeVolume = SmokeVolume(resolution: [8, 8, 8], kind: .smoke)
                try game.upsert(domain)
            } else { options.floatBits = 12 }
            try SimulationCache.bake(game, source: source, frames: 28, to: url, options: options)
            try direct(game, end: 0.5)
            let plan = try SimulationCache.timeline(of: url, scene: game, source: source, frames: 28)
            XCTAssertEqual(plan.reusable, 0)
            XCTAssertTrue(plan.explanation.lowercased().contains(smoke ? "smoke" : "lossless"))
            let report = try SimulationCache.bake(game, source: source, frames: 28, to: url, options: options)
            XCTAssertNil(report.resumedAt)
            XCTAssertEqual(report.baked, 28)
        }
    }

    func testExactSmokeHandoffFromAnEarlierPartialBake() throws {
        let game = try stage(), url = file(), full = file("full")
        var domain = Entity(id: "domain", mesh: "cube", position: D3(0, 2, 0), scale: V3(2, 2, 2))
        domain.smokeVolume = SmokeVolume(resolution: [8, 8, 8], kind: .smoke)
        try game.upsert(domain)
        var emitter = Entity(id: "feed", mesh: "sphere", position: D3(0, 1.6, 0),
                             scale: V3(0.4, 0.4, 0.4), hidden: true)
        emitter.smokeEmitter = SmokeEmitter(shape: .sphere, density: 2, temperature: 2, fuel: 0,
                                            velocity: V3(0, 1, 0), noise: 0.1, rate: 25)
        try game.upsert(emitter)
        try SimulationCache.bake(game, source: source, frames: 9, to: url)
        try direct(game, end: -3)
        let plan = try SimulationCache.timeline(of: url, scene: game, source: source, frames: 26)
        XCTAssertEqual(plan.reusable, 9)
        XCTAssertGreaterThan(plan.smokeSolverBytes, 0)
        let result = try SimulationCache.bake(game, source: source, frames: 26, to: url, options: replace)
        XCTAssertEqual(result.resumedAt, 9)
        try SimulationCache.bake(game, source: source, frames: 26, to: full)
        let player = try SimulationCachePlayer(url: url, scene: game)
        let fresh = try SimulationCachePlayer(url: full, scene: game)
        let a = try XCTUnwrap(try player.continuation())
        let b = try XCTUnwrap(try fresh.continuation())
        for _ in 0..<3 {
            XCTAssertEqual(a.gameplayStart(), b.gameplayStart(), "compares the exact Float32 smoke grid")
            a.step()
            b.step()
        }
    }
}
