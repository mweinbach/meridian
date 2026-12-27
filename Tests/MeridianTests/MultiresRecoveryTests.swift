import Foundation
import XCTest
@testable import Meridian

final class MultiresRecoveryTests: XCTestCase {
    private func patch(painted: Bool = false) throws -> PolyMesh {
        let p = [V3(0, 0, 0), V3(0.45, 0, 0), V3(1.2, 0, 0),
                 V3(0, 1, 0), V3(0.45, 1, 0), V3(1.2, 1, 0)]
        let uv: [[V2]] = [[V2(0, 0), V2(0.4, 0), V2(0.4, 1), V2(0, 1)],
                          [V2(0.5, 0), V2(1, 0), V2(1, 1), V2(0.5, 1)]]
        return try PolyMesh(positions: p, faces: [[0, 1, 4, 3], [1, 2, 5, 4]],
                            uvs: painted ? uv : nil, parts: painted ? [0, 1] : nil)
    }

    /// The active zero level and the right half are both flat. Only the highest
    /// level has the asymmetric bump, gradient brush weight and label.
    private func detailedPatch() throws -> MultiresSculpt {
        var saved = try MultiresSculpt(cage: patch(painted: true), levels: 2)
        var fine = try saved.sculpt()
        let masks = fine.positions.map { p in min(1, max(0, 1 - p.x)) }
        let raised = fine.positions.map { p -> V3 in
            let distance = length(p - V3(0.25, 0.5, 0))
            return p + V3(0, 0, 0.07 * max(0, 1 - distance / 0.23))
        }
        _ = try fine.move(to: raised)
        _ = try fine.setMasks(masks)
        _ = try fine.setGroups((0..<fine.faceCount).map { fine.part($0) == 0 ? Int32(3) : Int32(12) })
        try saved.commit(fine)
        try saved.setLevel(0)
        return saved
    }

    func testAsymmetricDetailAndPaintOverChangedConnectivity() throws {
        let original = try detailedPatch(), fine = try original.sculpt(at: 2)
        let retopo = try PolyMesh(positions: patch().positions, faces: [[0, 1, 4], [0, 4, 3], [1, 2, 5, 4]])
        var request = MultiresRecoveryOptions()
        request.levels = 2
        request.maxDistance = 0.18
        let smooth = try MultiresSculpt(cage: retopo, levels: 2).sculpt()
        let candidate = try original.recoverDetail(onto: retopo, options: request)
        try candidate.validateForApply()
        XCTAssertEqual(candidate.report.sourceLevel, 2)
        XCTAssertEqual(candidate.multires.cage.faceCount, 3)
        let after = try candidate.multires.sculpt()
        let tip = try XCTUnwrap(fine.positions.max { $0.z < $1.z })
        let beforeError = try XCTUnwrap(smooth.closest(to: tip)).distance
        let afterError = try XCTUnwrap(after.closest(to: tip)).distance
        XCTAssertGreaterThan(beforeError, 0.04)
        XCTAssertLessThan(afterError, beforeError * 0.7)
        XCTAssertLessThan(after.positions.filter { $0.x > 0.8 }.map(\.z).max() ?? 1, 0.005)
        XCTAssertLessThan(candidate.report.sourceMeanError, 0.03)
        XCTAssertGreaterThan(candidate.report.sourceSamples, 0)
        XCTAssertTrue(after.hasUVs)
        XCTAssertTrue((0..<after.faceCount).contains { after.part($0) == 1 })
        XCTAssertTrue(after.masks.contains { $0 > 0.1 && $0 < 0.9 })
        XCTAssertEqual(Set(after.faceGroups), [3, 12])
        XCTAssertEqual(candidate.multires.maskLevel, 2)
        XCTAssertEqual(candidate.multires.groupLevel, 2)
        let preview = try candidate.preview()
        XCTAssertEqual(preview.masks.filter { $0 == 1 }.count, candidate.report.missed)
        XCTAssertEqual(try candidate.multires.sculpt().masks, after.masks)

        let again = try original.recoverDetail(onto: retopo, options: request)
        XCTAssertEqual(again.report, candidate.report)
        XCTAssertEqual(again.multires.fileData(), candidate.multires.fileData())
        let loaded = try MultiresSculpt(file: candidate.multires.fileData())
        XCTAssertEqual(loaded.key, candidate.multires.key)
        XCTAssertEqual(try loaded.sculpt().masks, after.masks)
        XCTAssertEqual(try loaded.sculpt().faceGroups, after.faceGroups)
    }

    func testSharpFoldAndBoundaryControls() throws {
        let bent = try PolyMesh(positions: [V3(-1, 0, 0), V3(0, 0, 0), V3(0, 0, -1),
                                           V3(-1, 1, 0), V3(0, 1, 0), V3(0, 1, -1)],
                                faces: [[0, 1, 4, 3], [1, 2, 5, 4]])
        var keep = MultiresRecoveryOptions()
        keep.featureAngle = .pi / 3
        keep.levels = 2
        keep.maxDistance = 0.4
        let raised = try bent.moving(bent.positions.map { $0 + V3(0.04, 0, 0.04) })
        let source = try MultiresSculpt(cage: raised, levels: 2)
        let fixed = try source.recoverDetail(onto: bent, options: keep)
        let ridge = try XCTUnwrap((0..<bent.edgeCount).first { !bent.isBoundary(edge: $0) })
        XCTAssertEqual(fixed.multires.cage.creases[ridge], 1)
        let pinned = try fixed.multires.sculpt()
        let smooth = try MultiresSculpt(cage: fixed.multires.cage, levels: 2).sculpt()
        for i in 0..<smooth.vertexCount where smooth.isBorder(i) {
            XCTAssertLessThan(length(smooth.position(i) - pinned.position(i)), 1e-5)
        }
        let middle = try XCTUnwrap(smooth.positions.firstIndex { length($0 - V3(0, 0.5, 0)) < 1e-5 })
        XCTAssertLessThan(length(pinned.position(middle) - smooth.position(middle)), 1e-5)
        keep.preserveFeatures = false
        keep.featureAngle = nil
        keep.preserveBoundary = false
        let free = try source.recoverDetail(onto: bent, options: keep)
        XCTAssertEqual(free.multires.cage.creases[ridge], 0)
        XCTAssertGreaterThan(free.report.projected, 0)
        let released = try free.multires.sculpt()
        let baseline = try MultiresSculpt(cage: bent, levels: 2).sculpt()
        XCTAssertTrue((0..<baseline.vertexCount).contains {
            baseline.isBorder($0) && length(baseline.position($0) - released.position($0)) > 0.001
        })
    }

    func testMissPreviewIncompatibilityDegenerateAndBudget() throws {
        let source = try detailedPatch(), cage = try patch(), key = source.key
        var request = MultiresRecoveryOptions()
        request.memoryBytes = 128
        XCTAssertThrowsError(try source.recoverDetail(onto: cage, options: request))
        request.memoryBytes = 1 << 30
        request.maxDistance = 0.001
        let distant = try cage.moving(cage.positions.map { $0 + V3(0, 0, 4) })
        let preview = try source.recoverDetail(onto: distant, options: request)
        XCTAssertFalse(preview.report.canApply)
        XCTAssertEqual(preview.report.projected, 0)
        XCTAssertEqual(preview.report.missed, try preview.multires.vertexCount(at: 1))
        XCTAssertEqual(try preview.preview().masks.min(), 1)
        XCTAssertThrowsError(try preview.validateForApply())
        XCTAssertGreaterThan(preview.report.maxError, 3)
        var points = cage.positions
        points[1] = points[0]
        XCTAssertThrowsError(try source.recoverDetail(onto: cage.moving(points)))
        request.levels = 0
        XCTAssertThrowsError(try source.recoverDetail(onto: cage, options: request))
        request.levels = 2
        request.maxDistance = .nan
        XCTAssertThrowsError(try source.recoverDetail(onto: cage, options: request))
        XCTAssertEqual(source.key, key)
    }

    func testSparseTransferAndUnchangedPages() throws {
        let smooth = SculptPages<V4>(count: 3 * Sculpt.pageSize, repeating: .zero)
        let deltas = SculptArray<V3>(count: smooth.count, .zero)
        deltas.base[Sculpt.pageSize + 2] = V3(0, 0, 1)
        let moved = multiresProjectedPositions(smooth, deltas: deltas)
        XCTAssertTrue(moved.pages[0] === smooth.pages[0])
        XCTAssertFalse(moved.pages[1] === smooth.pages[1])
        XCTAssertTrue(moved.pages[2] === smooth.pages[2])
        let cage = try patch()
        var source = try MultiresSculpt(cage: cage, levels: 4)
        var fine = try source.sculpt()
        var masks = fine.masks, groups = fine.faceGroups
        masks[17] = 1
        groups[10] = 7
        _ = try fine.setMasks(masks)
        _ = try fine.setGroups(groups)
        try source.commit(fine)
        var request = MultiresRecoveryOptions()
        request.levels = 4
        let recovered = try source.recoverDetail(onto: cage, options: request).multires
        XCTAssertTrue(recovered.masks.pages.contains { $0 === MultiresSculpt.zeroMaskPage })
        XCTAssertTrue(recovered.groups.pages.contains { $0 === MultiresSculpt.zeroGroupPage })
        XCTAssertTrue(try recovered.sculpt().masks.contains { $0 > 0.9 })
        XCTAssertTrue(try recovered.sculpt().faceGroups.contains(7))
        // A real one-vertex edit on the rebuilt hierarchy must not duplicate
        // the other offset pages, the transferred mask or the group labels.
        var adjusted = recovered
        var active = try adjusted.sculpt()
        var points = active.positions
        points[17].z += 0.002
        _ = try active.move(to: points)
        try adjusted.commit(active)
        let old = recovered.displacements[3], next = adjusted.displacements[3]
        let distinct = old.pages.indices.filter { old.pages[$0] !== next.pages[$0] }
        XCTAssertEqual(distinct, [0])
        XCTAssertTrue(adjusted.masks.pages[0] === recovered.masks.pages[0])
        XCTAssertTrue(adjusted.groups.pages[0] === recovered.groups.pages[0])
        request.transferMasks = false
        request.transferGroups = false
        let blank = try source.recoverDetail(onto: cage, options: request).multires
        XCTAssertTrue(blank.masks.pages.allSatisfy { $0 === MultiresSculpt.zeroMaskPage })
        XCTAssertTrue(blank.groups.pages.allSatisfy { $0 === MultiresSculpt.zeroGroupPage })
    }

    func testPlainLegacyEditUsesSavedFinestLevelAndRejectsStalePreview() throws {
        let game = Game(terrain: false), original = try detailedPatch()
        _ = try game.createMultires("face", multires: original, path: "Models/face.sculpt")
        let edited = try original.sculpt(at: 1)
        try game.setTopologyEdit(edited, named: "face", checkpoint: "detail")
        try game.saveSculptCheckpoint("plain", for: "face")
        XCTAssertEqual(game.multiresRecoveryCheckpoints("face"), ["detail"])
        XCTAssertThrowsError(try game.previewMultiresRecovery("face", checkpoint: "plain"))
        var options = MultiresRecoveryOptions()
        options.memoryBytes = 1
        XCTAssertThrowsError(try game.previewMultiresRecovery("face", checkpoint: "detail", options: options))
        options.memoryBytes = 1 << 30
        let trial = try game.previewMultiresRecovery("face", checkpoint: "detail", options: options)
        XCTAssertEqual(trial.report.sourceLevel, 2)
        options.memoryBytes = trial.report.estimatedBytes - 1
        XCTAssertThrowsError(try game.previewMultiresRecovery("face", checkpoint: "detail", options: options))
        XCTAssertNil(game.multires("face"))
        XCTAssertEqual(game.sculpt("face")?.key, edited.key)
        var changed = edited
        _ = try changed.setMasks([Float](repeating: 0.37, count: edited.vertexCount))
        try game.setSculpt(changed, named: "face")
        XCTAssertThrowsError(try game.applyMultiresRecovery(trial, named: "face"))
        XCTAssertEqual(game.sculpt("face")?.key, changed.key)
        try game.restoreSculptCheckpoint("plain", for: "face")
        try game.applyMultiresRecovery(trial, named: "face")
        XCTAssertEqual(game.multires("face")?.key, trial.multires.key)
        try game.restoreSculptCheckpoint("detail", for: "face")
        XCTAssertEqual(game.multires("face")?.key, original.key)
        XCTAssertEqual(game.multires("face")?.activeLevel, 0)
    }
}
