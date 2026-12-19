import Foundation
import XCTest
@testable import Meridian

final class WeightPaintSessionTests: XCTestCase {
    private func makeSymmetricRig(rings: Int = 21, segments: Int = 16) throws -> Game {
        let game = Game(terrain: false)
        let spine = (0..<rings).map { V3(0, -1 + 2 * Float($0) / Float(rings - 1), 0) }
        try game.modelShape(ShapeRecipe(kind: "sweep", radius: 0.35, segments: segments, spine: spine), as: "torso")
        let rig = Skeleton(joints: [
            SkeletonJoint(name: "root"),
            SkeletonJoint(name: "side.L", parent: "root", position: V3(0.3, 0, 0)),
            SkeletonJoint(name: "side.R", parent: "root", position: V3(-0.3, 0, 0)),
            SkeletonJoint(name: "top", parent: "root", position: V3(0, 0.8, 0)),
            SkeletonJoint(name: "front", parent: "root", position: V3(0, 0, 0.3))
        ])
        try game.setSkeleton(rig, named: "rig")
        let cage = try game.cage(ofShape: "torso")
        let all = JointWeights(joint: "root", vertices: Array(0..<cage.vertexCount),
                               weights: [Float](repeating: 1, count: cage.vertexCount))
        try game.setBinding(SkinBinding(shape: "torso", skeleton: "rig", vertices: cage.vertexCount, weights: [all]), named: "body")
        try game.upsert(Entity(id: "Hero", mesh: "body", position: .zero))
        return game
    }

    func testIncrementalSessionMatchesOneShotEditWeightsByteForByte() throws {
        let direct = try makeSymmetricRig()
        let incremental = try makeSymmetricRig()
        let joints = incremental.skeletons["rig"]!.joints.map(\.name)

        var edits: [WeightEdit] = []
        edits += WeightEdit.brushDab(kind: "add", joint: "side.L", amount: 0.45, point: V3(0.35, 0.2, 0),
                                     radius: 0.35, falloff: "smooth", mirrorAxes: ["x"], joints: joints)
        edits += WeightEdit.brushDab(kind: "add", joint: "top", amount: 0.5, point: V3(0, 0.5, 0.35),
                                     radius: 0.4, falloff: "linear", mirrorAxes: ["y"], joints: joints)
        edits += WeightEdit.brushDab(kind: "set", joint: "front", amount: 0.7, point: V3(0.1, -0.1, 0.35),
                                     radius: 0.3, falloff: "root", mirrorAxes: ["z"], joints: joints)
        edits += WeightEdit.brushDab(kind: "subtract", joint: "front", amount: 0.3, point: V3(0.1, -0.1, 0.35),
                                     radius: 0.25, falloff: "sharp", mirrorAxes: ["x", "y"], joints: joints)
        edits += WeightEdit.brushDab(kind: "smooth", joint: nil, amount: 0.6, count: 3, point: V3(0.2, 0.1, 0.25),
                                     radius: 0.5, falloff: "smooth", mirrorAxes: [], joints: joints)
        edits += WeightEdit.brushDab(kind: "smooth", joint: "side.L", amount: 0.4, count: 2, point: V3(0.3, 0.0, 0.0),
                                     radius: 0.45, falloff: "constant", mirrorAxes: [], joints: joints)
        edits.append(WeightEdit(kind: "prune", amount: 0.02, point: V3(0, 0, 0.35), radius: 0.6))
        edits.append(WeightEdit(kind: "limit", count: 3, point: V3(0, 0, 0.35), radius: 0.6))
        edits.append(WeightEdit(kind: "mirror", axis: "x", side: "positive"))

        let directReports = try direct.editWeights("body", edits)
        var session = try incremental.weightPaintSession(for: "body")
        var sessionReports: [WeightEdit.Report] = []
        for edit in edits {
            let result = try session.apply(edit)
            XCTAssertEqual(result.touchedVertices.count, result.report.changed)
            XCTAssertEqual(result.touchedVertices, result.touchedVertices.sorted())
            sessionReports.append(result.report)
        }
        try session.commit(into: incremental)

        XCTAssertEqual(sessionReports, directReports)
        XCTAssertEqual(incremental.bindings["body"], direct.bindings["body"])
        XCTAssertEqual(try incremental.save(), try direct.save())
        XCTAssertEqual(incremental.boundSource("body"), direct.boundSource("body"))

        for row in try incremental.weights(of: "body") {
            XCTAssertLessThanOrEqual(row.joints.count, SkinBinding.maximumInfluences)
            for w in row.weights {
                XCTAssertGreaterThanOrEqual(w, 0)
                XCTAssertLessThanOrEqual(w, 1)
            }
            if !row.weights.isEmpty {
                XCTAssertEqual(row.weights.reduce(0, +), 1, accuracy: 1e-5)
            }
        }
    }

    func testAutoNormalizeFalseAndAtomicRollback() throws {
        let game = try makeSymmetricRig(rings: 9, segments: 8)
        let direct = try makeSymmetricRig(rings: 9, segments: 8)
        let edit = WeightEdit(kind: "add", joint: "side.L", amount: 0.5, point: V3(0.35, 0, 0),
                              radius: 0.2, falloff: "constant", autoNormalize: false)
        _ = try direct.editWeights("body", [edit])
        var session = try game.weightPaintSession(for: "body")
        let res = try session.apply(edit)
        XCTAssertGreaterThan(res.report.changed, 0)
        // With autoNormalize false, root stayed 1 and side.L became 0.5.
        let v = try XCTUnwrap(res.touchedVertices.first)
        XCTAssertEqual(session.weight(of: v, joint: session.jointIndex(of: "root")!), 1, accuracy: 1e-6)
        XCTAssertEqual(session.weight(of: v, joint: session.jointIndex(of: "side.L")!), 0.5, accuracy: 1e-6)
        try session.commit(into: game)
        XCTAssertEqual(game.bindings["body"], direct.bindings["body"])

        // Failed batch leaves session weights untouched.
        let beforeGroups = session.groups
        let beforeRev = session.revision
        XCTAssertThrowsError(try session.apply([
            WeightEdit(kind: "add", joint: "top", amount: 0.2, point: V3(0, 0.5, 0.35), radius: 0.3),
            WeightEdit(kind: "add", joint: "missing", amount: 0.2, point: V3(0, 0.5, 0.35), radius: 0.3)
        ]))
        XCTAssertEqual(session.groups, beforeGroups)
        XCTAssertEqual(session.revision, beforeRev)
    }

    func testDenseMeshDabLatencyBenchmark() throws {
        // ~25,600 triangles (201 rings * 64 segments = 12,864 quads -> ~25,728 tris).
        let game = try makeSymmetricRig(rings: 201, segments: 64)
        let cage = try game.bindingCage("body")
        XCTAssertGreaterThanOrEqual(cage.triangleCount, 24_000)
        let joints = game.skeletons["rig"]!.joints.map(\.name)

        // Build 15 dabs along the torso surface.
        let dabs: [[WeightEdit]] = (0..<15).map { i in
            let y = -0.6 + 1.2 * Float(i) / 14
            return WeightEdit.brushDab(kind: "add", joint: "side.L", amount: 0.25,
                                       point: V3(0.35, y, 0), radius: 0.08,
                                       falloff: "smooth", mirrorAxes: ["x"], joints: joints)
        }

        // Measure "before": Game.editWeights rebuilding the bound model on every dab.
        let beforeGame = try makeSymmetricRig(rings: 201, segments: 64)
        var beforeSamples: [Double] = []
        for batch in dabs.prefix(7) {
            let t0 = DispatchTime.now().uptimeNanoseconds
            _ = try beforeGame.editWeights("body", batch)
            let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
            beforeSamples.append(dt)
        }
        beforeSamples.sort()
        let beforeMedian = beforeSamples[beforeSamples.count / 2]

        // Measure "after": WeightPaintSession.apply per dab + single commit at stroke end.
        var session = try game.weightPaintSession(for: "body")
        var afterSamples: [Double] = []
        for batch in dabs {
            let t0 = DispatchTime.now().uptimeNanoseconds
            _ = try session.apply(batch)
            let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
            afterSamples.append(dt)
        }
        afterSamples.sort()
        let afterMedian = afterSamples[afterSamples.count / 2]
        let tCommit = DispatchTime.now().uptimeNanoseconds
        try session.commit(into: game)
        let commitMs = Double(DispatchTime.now().uptimeNanoseconds - tCommit) / 1_000_000

        print("WEIGHT_PAINT_BENCH tris=\(cage.triangleCount) verts=\(cage.vertexCount) "
              + "before_median_ms=\(String(format: "%.3f", beforeMedian)) "
              + "after_median_ms=\(String(format: "%.4f", afterMedian)) "
              + "commit_ms=\(String(format: "%.3f", commitMs)) "
              + "speedup=\(String(format: "%.1f", beforeMedian / max(1e-6, afterMedian)))x")

        XCTAssertLessThan(afterMedian, beforeMedian)
    }
}
