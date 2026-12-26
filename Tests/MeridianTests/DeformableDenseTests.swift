import Foundation
import XCTest
@testable import Meridian
#if canImport(Darwin)
import Darwin
#endif

final class DeformableDenseTests: XCTestCase {
    func testLegacyAndExplicitParticleBudgets() throws {
        let old = try JSONDecoder().decode(Deformable.self, from: Data(#"{"kind":"cloth"}"#.utf8))
        XCTAssertNil(old.particleBudget)
        XCTAssertEqual(old.resolvedParticleBudget, 20_000)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("particleBudget"))
        XCTAssertFalse(Deformable(kind: .soft, particleBudget: 100_001).isValid)
        XCTAssertFalse(Deformable(kind: .cloth, particleBudget: 0).isValid)
        let game = Game(terrain: false)
        let shape = gridMesh(cells: 141)
        game.register(mesh: shape, as: "large")
        var sheet = Entity(id: "cloth", mesh: "large", position: .zero)
        sheet.deformable = old
        XCTAssertThrowsError(try game.upsert(sheet))
        sheet.deformable?.particleBudget = 20_164
        try game.upsert(sheet)
        XCTAssertEqual(game.deformableReport("cloth")?.particles, 20_164)
        sheet.deformable?.particleBudget = 20_163
        XCTAssertThrowsError(try game.upsert(sheet))
        XCTAssertEqual(game.entities["cloth"]?.deformable?.particleBudget, 20_164)
        let saved = try game.save()
        let other = Game(terrain: false)
        other.register(mesh: shape, as: "large")
        try other.load(saved)
        XCTAssertEqual(other.entities["cloth"]?.deformable, game.entities["cloth"]?.deformable)
    }

    func testBroadPhaseKeepsSweptBlocksInIndexOrderAfterRefit() {
        var tree = DeformableParticleTree()
        let start = (0..<2051).map { D3(Double($0), 0, 0) }
        var moved = start
        moved[1900] = D3(-2, 0, 0)
        tree.update(start, moved)
        var candidates = [Int]()
        tree.query(D3(repeating: -0.1), D3(repeating: 0.1), into: &candidates)
        XCTAssertTrue(candidates.contains(0))
        XCTAssertTrue(candidates.contains(1900))
        XCTAssertEqual(candidates, candidates.sorted())
        XCTAssertEqual(Set(candidates).count, candidates.count)
        tree.update(start, start)
        candidates.removeAll()
        tree.query(D3(repeating: -0.1), D3(repeating: 0.1), into: &candidates)
        XCTAssertFalse(candidates.contains(1900))
        XCTAssertLessThan(candidates.count, start.count / 8)
    }

    /// Opt in for resource profiling. This runs the actual bake and seek
    /// entry points, plus one instrumented solver tick of the same scene.
    func testMeasureDenseOfflineBake() throws {
        guard ProcessInfo.processInfo.environment["MERIDIAN_MEASURE_DEFORMABLES"] == "1" else {
            throw XCTSkip("Set MERIDIAN_MEASURE_DEFORMABLES=1 for the dense bake")
        }
        let game = Game(terrain: false)
        let cells = 143, count = (cells + 1) * (cells + 1)
        let settings = Deformable(kind: .cloth, substeps: 1, particleBudget: 25_000)
        let sheet = try addCloth(game, cells: cells, at: D3(0, 0.009, 0), size: 6, settings)
        for i in 0..<8 {
            let p = D3(Double(i % 4) - 1.5, -0.05, Double(i / 4) - 0.5)
            try game.upsert(Entity(id: "peg\(i)", position: p, scale: V3(0.12, 0.1, 0.12), solid: true))
        }
        let quality = SimulationQuality(deformableSubsteps: 8, deformableBudget: 50)
        let source = SimulationCacheSource()
        let reference = try game.cacheStart(source)
        reference.simulationQuality = quality
        let rig = try XCTUnwrap(reference.deformableRig(sheet, settings))
        let state = reference.deformableState(sheet.id, rig, settings, at: sheet)
        var frame = reference.deformableFrame(sheet, settings, rig, state)
        XCTAssertEqual(frame.substeps, 2)
        XCTAssertEqual(frame.colliders.count, 8)
        var solver = DeformableSolver(rig, settings, state: state)
        solver.step(&frame)
        let evaluations = frame.substeps * frame.colliders.count
        let allPoints = count * evaluations, allFaces = (rig.triangles.count / 3) * evaluations
        XCTAssertEqual(solver.x.count, 20_736)
        XCTAssertGreaterThan(solver.contacts, 0)
        XCTAssertLessThan(solver.particleVisits, allPoints / 4)
        XCTAssertLessThan(solver.faceVisits, allFaces / 4)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dense-\(UUID().uuidString).mcache")
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try SimulationCache.bake(game, source: source, frames: 3, to: url,
                                              options: SimulationBakeOptions(quality: quality))
        let player = try SimulationCachePlayer(url: url, scene: game)
        let first = try player.seek(1)
        XCTAssertEqual(first.deformableParticles("cloth"), solver.x)
        let last = try player.seek(2)
        reference.step(ticks: 2)
        XCTAssertEqual(last.deformableParticles("cloth"), reference.deformableParticles("cloth"))
        XCTAssertEqual(result.quality, quality)
        print("Dense cloth \(count) particles, \(frame.substeps) steps/tick, \(result.frames) frames, "
              + "\(result.seconds) s, \(result.bytes) bytes, "
              + "first tick visits \(solver.particleVisits)/\(allPoints) particles, \(solver.faceVisits)/\(allFaces) faces")
        #if canImport(Darwin)
        var usage = rusage()
        if getrusage(RUSAGE_SELF, &usage) == 0 { print("XCTest process peak resident bytes \(usage.ru_maxrss)") }
        #endif
    }
}
