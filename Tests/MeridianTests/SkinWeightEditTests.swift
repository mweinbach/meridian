import XCTest
@testable import Meridian

final class SkinWeightEditTests: XCTestCase {
    private func lower(_ game: Game, _ key: String = "arm") throws -> [Float] { try game.jointWeights(of: key, joint: "lower") }

    private func assertValid(_ game: Game, _ key: String = "arm", file: StaticString = #filePath, line: UInt = #line) throws {
        for row in try game.weights(of: key) {
            XCTAssertEqual(row.weights.reduce(0, +), 1, accuracy: 1e-5, file: file, line: line)
            XCTAssertLessThanOrEqual(row.joints.count, 4, file: file, line: line)
            XCTAssertEqual(row.weights, row.weights.sorted(by: >), file: file, line: line)
        }
    }

    func testSetAddAndSubtractOverSelectionsAndBrushes() throws {
        let game = try RigFixture.game()
        let cage = try game.bindingCage("arm")
        let top = PolySelector(kind: "box", element: .vertex, low: V3(-1, 1.4, -1), high: V3(1, 3, 1))
        let before = try lower(game)
        let report = try game.editWeights("arm", [WeightEdit(kind: "set", joint: "upper", select: top, amount: 1)])
        let after = try lower(game)
        for (v, p) in cage.positions.enumerated() {
            XCTAssertEqual(after[v], p.y >= 1.4 ? 0 : before[v], accuracy: 1e-6)
        }
        XCTAssertEqual(report[0].changed, cage.positions.filter { $0.y >= 1.4 }.count)

        // A brush adds most at its centre and nothing at its rim.
        let centre = V3(0.2, 1.75, 0)
        try game.editWeights("arm", [WeightEdit(kind: "add", joint: "lower", amount: 0.6, point: centre, radius: 0.3, falloff: "linear")])
        let brushed = try lower(game)
        for (v, p) in cage.positions.enumerated() {
            let expected = p.y >= 1.4 ? 0.6 * max(0, 1 - length(p - centre) / 0.3) : before[v]
            XCTAssertEqual(brushed[v], expected, accuracy: 1e-5, "\(p)")
        }
        try assertValid(game)
        try game.editWeights("arm", [WeightEdit(kind: "subtract", joint: "lower", amount: 1, point: centre, radius: 0.3, falloff: "constant")])
        XCTAssertEqual(try lower(game).enumerated().filter { cage.positions[$0.offset].y >= 1.4 }.map(\.element).max(), 0)
        try assertValid(game)

        // Failed edits change nothing and say which one failed.
        let kept = game.bindings["arm"]
        XCTAssertThrowsError(try game.editWeights("arm", [WeightEdit(kind: "set", joint: "lower", amount: 1),
                                                         WeightEdit(kind: "set", joint: "nope", amount: 1)])) {
            XCTAssertTrue("\($0)".hasPrefix("Weight edit 1 (set)"), "\($0)")
        }
        XCTAssertThrowsError(try game.editWeights("arm", [WeightEdit(kind: "set", joint: "lower", amount: 2)]))
        XCTAssertThrowsError(try game.editWeights("arm", [WeightEdit(kind: "paint")]))
        XCTAssertThrowsError(try game.editWeights("arm", [WeightEdit(kind: "limit", count: 5)]))
        XCTAssertThrowsError(try game.editWeights("nope", []))
        XCTAssertEqual(game.bindings["arm"], kept)
    }

    func testSmoothNormalizePruneAndLimit() throws {
        let game = try RigFixture.game()
        let cage = try game.bindingCage("arm")
        // A hard split at the elbow, then smoothed.
        try game.editWeights("arm", [
            WeightEdit(kind: "set", joint: "lower", amount: 0),
            WeightEdit(kind: "set", joint: "lower", select: PolySelector(kind: "box", element: .vertex, low: V3(-1, 1.01, -1), high: V3(1, 3, 1)), amount: 1)])
        func step(_ weights: [Float]) -> Float {
            (0..<cage.vertexCount).reduce(0) { worst, v in cage.neighbors(v).reduce(worst) { max($0, abs(weights[v] - weights[$1])) } }
        }
        XCTAssertEqual(step(try lower(game)), 1)
        try game.editWeights("arm", [WeightEdit(kind: "smooth", amount: 1, count: 3)])
        XCTAssertLessThan(step(try lower(game)), 0.45)
        try assertValid(game)

        try game.editWeights("arm", [WeightEdit(kind: "prune", amount: 0.2)])
        XCTAssertFalse(try lower(game).contains { $0 > 0 && $0 < 0.2 })
        try assertValid(game)
        try game.editWeights("arm", [WeightEdit(kind: "limit", count: 1)])
        XCTAssertTrue(try game.weights(of: "arm").allSatisfy { $0.joints.count == 1 && $0.weights == [1] })

        // Hand-written weights that do not sum to one are normalised on request.
        var binding = try XCTUnwrap(game.bindings["arm"])
        binding.weights = [JointWeights(joint: "lower", vertices: [0, 1], weights: [0.1, 0.3]),
                           JointWeights(joint: "upper", vertices: [0], weights: [0.3])]
        try game.setBinding(binding, named: "arm")
        try game.editWeights("arm", [WeightEdit(kind: "normalize")])
        let rows = try game.weights(of: "arm", select: PolySelector(kind: "index", element: .vertex, indices: [0, 1, 2]))
        XCTAssertEqual(rows[0].joints, ["upper", "lower"])
        XCTAssertEqual(rows[0].weights[0], 0.75, accuracy: 1e-6)
        XCTAssertEqual(rows[1].weights, [1])
        XCTAssertEqual(rows[2].joints, [])
    }

    func testMirrorCopiesOneSideToTheOtherWithSwappedJoints() throws {
        let (recipe, rig) = try SkinAutoWeightTests.trousers()
        let game = Game(terrain: false)
        try game.modelShape(recipe, as: "shape")
        try game.setSkeleton(rig, named: "rig")
        try game.bind(shape: "shape", to: "rig", as: "body")
        let symmetric = try XCTUnwrap(game.bindings["body"])
        // Spoil the right side (+x), then restore it from the left.
        let right = PolySelector(kind: "box", element: .vertex, low: V3(0.05, -1, -1), high: V3(2, 0.9, 1))
        try game.editWeights("body", [WeightEdit(kind: "set", joint: "hips", select: right, amount: 1)])
        XCTAssertNotEqual(game.bindings["body"], symmetric)
        let report = try game.editWeights("body", [WeightEdit(kind: "mirror", side: "negative")])
        XCTAssertEqual(report[0].unmatched, 0)
        XCTAssertGreaterThan(report[0].changed, 0)
        let restored = WeightTable(try XCTUnwrap(game.bindings["body"]).weights, skeleton: rig, count: symmetric.vertices)
        let original = WeightTable(symmetric.weights, skeleton: rig, count: symmetric.vertices)
        for v in 0..<original.count { for j in rig.joints.indices { XCTAssertEqual(restored[v, j], original[v, j], accuracy: 2e-4) } }

        // One joint pair alone, and a joint whose counterpart is missing.
        try game.editWeights("body", [WeightEdit(kind: "mirror", joint: "shin.L", side: "negative")])
        var lonely = rig
        try lonely.rename("shin.R", to: "shin")
        try game.setSkeleton(lonely, named: "other")
        try game.bind(shape: "shape", to: "other", as: "odd")
        XCTAssertThrowsError(try game.editWeights("odd", [WeightEdit(kind: "mirror", joint: "shin.L")]))
    }

    func testWeightsFollowSubdivisionAndStackEdits() throws {
        let game = try RigFixture.game(edits: [PolyEdit(kind: "subdivide", count: 1)])
        let binding = try XCTUnwrap(game.bindings["arm"]), rig = try XCTUnwrap(game.skeletons["rig"])
        let (cage, trailing, smoothing) = try game.assets.cage(of: "tube")
        XCTAssertEqual(trailing.count, 1)
        XCTAssertEqual(binding.vertices, cage.vertexCount)
        let skinned = try SkinnedSurface(binding, cage: cage, trailing: trailing, smoothing: smoothing, skeleton: rig)
        XCTAssertGreaterThan(skinned.surface.vertexCount, cage.vertexCount)
        // Each new face point takes the mean of its face's cage weights.
        let weights = try lower(game)
        var byVertex = [Float](repeating: -1, count: skinned.surface.vertexCount)
        for (i, s) in skinned.source.enumerated() {
            let packed = (0..<4).reduce(Float(0)) { $0 + (skinned.joints[i][$1] == 1 ? skinned.weights[i][$1] : 0) }
            XCTAssertEqual(skinned.weights[i].sum(), 1, accuracy: 1e-5)
            byVertex[s] = packed
        }
        for f in 0..<cage.faceCount {
            let corners = cage.corners[cage.faceStart[f]..<cage.faceStart[f + 1]]
            let mean = corners.reduce(Float(0)) { $0 + weights[$1] } / Float(corners.count)
            XCTAssertEqual(byVertex[cage.vertexCount + cage.edgeCount + f], mean, accuracy: 1e-5)
        }

        // Moving the cage keeps weights by index.
        let stretch = PolyEdit(kind: "transform", select: .all(.vertex), scale: V3(1.5, 1, 1))
        try game.modelShape(RigFixture.tube(edits: [stretch, PolyEdit(kind: "subdivide", count: 1)]), as: "tube")
        XCTAssertEqual(game.bindings["arm"], binding)
        XCTAssertEqual(try XCTUnwrap(game.model("arm")).parts[0].mesh.vertices.map(\.position.x).max()!, 0.3, accuracy: 0.02)

        // Changing its topology re-derives them from the old cage.
        try game.modelShape(RigFixture.tube(rings: 33, segments: 16), as: "tube")
        let dense = try game.bindingCage("arm"), moved = try lower(game)
        XCTAssertEqual(game.bindings["arm"]?.vertices, dense.vertexCount)
        XCTAssertNotEqual(dense.vertexCount, cage.vertexCount)
        for (v, p) in dense.positions.enumerated() { XCTAssertEqual(moved[v], RigFixture.lowerWeight(p), accuracy: 0.05, "\(p)") }
        try assertValid(game)
        // A shape that bindings use cannot be removed from under them.
        XCTAssertThrowsError(try game.removeShape("tube"))
    }
}
