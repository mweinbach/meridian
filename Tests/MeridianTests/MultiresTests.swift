import Foundation
import XCTest
@testable import Meridian

final class MultiresTests: XCTestCase {
    // MARK: - Helpers

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-multires-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func draw(at point: V3, _ normal: V3, radius: Float = 0.25, strength: Float = 0.8, invert: Bool = false) -> SculptStroke {
        SculptStroke(.draw, BrushStroke(samples: [BrushSample(point, normal: normal)], radius: radius, strength: strength), invert: invert)
    }

    /// Closed all-quad cylinder along +Y with UVs.
    private func cylinder(radius: Float = 0.2, height: Float = 2.0, rings: Int = 17, segments: Int = 12) throws -> PolyMesh {
        var recipe = RigFixture.tube(length: height, radius: radius, rings: rings, segments: segments)
        recipe.edits = [PolyEdit(kind: "unwrap")]
        return try recipe.polygons()
    }

    /// Five-fingered hand from `SkinGraph` with narrow gaps between adjacent fingers.
    private func handCage() throws -> PolyMesh {
        let points: [V3] = [
            V3(0.00, 0.00, 0.0),   // 0 wrist
            V3(0.00, 0.06, 0.0),   // 1 palm center
            // thumb
            V3(-0.045, 0.075, 0.0), // 2
            V3(-0.075, 0.115, 0.0), // 3
            // index
            V3(-0.033, 0.105, 0.0), // 4
            V3(-0.035, 0.185, 0.0), // 5
            // middle
            V3(-0.011, 0.110, 0.0), // 6
            V3(-0.011, 0.200, 0.0), // 7
            // ring
            V3(0.011, 0.108, 0.0),  // 8
            V3(0.012, 0.190, 0.0),  // 9
            // pinky
            V3(0.033, 0.100, 0.0),  // 10
            V3(0.036, 0.165, 0.0),  // 11
        ]
        let radii: [Float] = [
            0.028, 0.032,
            0.013, 0.010,
            0.008, 0.0065,
            0.008, 0.0065,
            0.008, 0.0065,
            0.007, 0.0055,
        ]
        let links: [[Int]] = [
            [0, 1],
            [1, 2], [2, 3],
            [1, 4], [4, 5],
            [1, 6], [6, 7],
            [1, 8], [8, 9],
            [1, 10], [10, 11],
        ]
        var recipe = ShapeRecipe(kind: "skin")
        recipe.skin = SkinGraph(points: points, radii: radii, links: links)
        return try recipe.polygons()
    }

    private func multiresEdit(_ name: String, level: Int? = nil, renderLevel: Int? = nil, disabled: Bool = false) -> PolyEdit {
        var edit = PolyEdit(kind: "multires")
        edit.modifier.sculpt = name
        edit.modifier.level = level
        edit.modifier.renderLevel = renderLevel
        edit.disabled = disabled
        return edit
    }

    /// Count faces whose triangle normal flipped more than 120 degrees relative to vertex smooth normal.
    private func invertedFaceCount(_ sculpt: Sculpt) -> Int {
        let top = sculpt.topology
        var flipped = 0
        for f in 0..<top.faceCount {
            let c = top.faces[f]
            let a = sculpt.position(Int(c.x)), b = sculpt.position(Int(c.y)), d = sculpt.position(Int(c.z))
            let fn = cross(b - a, d - a)
            let len = length(fn)
            if len <= 1e-18 { continue }
            let vn = sculpt.normal(Int(c.x)) + sculpt.normal(Int(c.y)) + sculpt.normal(Int(c.z))
            if length(vn) > 1e-9 && dot(fn / len, normalized(vn)) < -0.5 { flipped += 1 }
        }
        return flipped
    }

    // MARK: - Tangent frames and propagation

    func testTangentFramesAreOrthonormalRightHandedAndDeterministic() throws {
        let cage = try SculptFixtures.ball(2)
        let mr = try MultiresSculpt(cage: cage, levels: 2)
        let lvl = try mr.hierarchy.level(2)
        let smooth = try mr.sculpt(at: 2).vertices
        for v in 0..<lvl.topology.vertexCount {
            let f = multiresTangentFrame(at: v, in: smooth, topology: lvl.topology)
            XCTAssertEqual(multiresDot(f.tangent, f.tangent).squareRoot(), 1.0, accuracy: 1e-12)
            XCTAssertEqual(multiresDot(f.bitangent, f.bitangent).squareRoot(), 1.0, accuracy: 1e-12)
            XCTAssertEqual(multiresDot(f.normal, f.normal).squareRoot(), 1.0, accuracy: 1e-12)
            XCTAssertEqual(multiresDot(f.tangent, f.bitangent), 0.0, accuracy: 1e-12)
            XCTAssertEqual(multiresDot(f.tangent, f.normal), 0.0, accuracy: 1e-12)
            XCTAssertEqual(multiresDot(f.bitangent, f.normal), 0.0, accuracy: 1e-12)
            XCTAssertGreaterThan(multiresDot(multiresCross(f.tangent, f.bitangent), f.normal), 1.0 - 1e-12)
            let f2 = multiresTangentFrame(at: v, in: smooth, topology: lvl.topology)
            XCTAssertEqual(f.tangent, f2.tangent)
            XCTAssertEqual(f.bitangent, f2.bitangent)
            XCTAssertEqual(f.normal, f2.normal)
        }
        // Degenerate zero-collapsed positions still produce a valid orthonormal frame.
        let collapsed = SculptPages<V4>(count: lvl.topology.vertexCount, repeating: .zero)
        let df = multiresTangentFrame(at: 0, in: collapsed, topology: lvl.topology)
        XCTAssertEqual(multiresDot(df.tangent, df.tangent).squareRoot(), 1.0, accuracy: 1e-12)
        XCTAssertGreaterThan(multiresDot(multiresCross(df.tangent, df.bitangent), df.normal), 1.0 - 1e-12)
    }

    func testRoundTripDownAndUpPreservesVertices() throws {
        var mr = try MultiresSculpt(cage: SculptFixtures.ball(2), levels: 4)
        var s4 = try mr.sculpt(at: 4)
        try s4.apply(draw(at: V3(0, 1, 0), V3(0, 1, 0), radius: 0.3, strength: 0.9))
        try s4.apply(draw(at: V3(1, 0, 0), V3(1, 0, 0), radius: 0.2, strength: 0.6, invert: true))
        try mr.commit(s4, at: 4)
        let before = try mr.sculpt(at: 4)
        SculptFixtures.assertSound(before, "level 4 sculpted")

        for level in [2, 0, 1, 3, 4] {
            try mr.setLevel(level)
            _ = try mr.sculpt()
        }
        let after = try mr.sculpt(at: 4)
        XCTAssertLessThan(SculptFixtures.largestMove(before, after), 1e-6)
    }

    func testCoarseEditAndCageEditCarryFineDetail() throws {
        var mr = try MultiresSculpt(cage: SculptFixtures.ball(2), levels: 3)
        // Fine bump at +Y pole on level 3.
        var s3 = try mr.sculpt(at: 3)
        try s3.apply(draw(at: V3(0, 1, 0), V3(0, 1, 0), radius: 0.2, strength: 0.9))
        try mr.commit(s3, at: 3)
        let poleBefore = try mr.sculpt(at: 3).positions.max(by: { $0.y < $1.y })!.y
        let smoothPoleBefore = try MultiresSculpt(cage: SculptFixtures.ball(2), levels: 3).sculpt(at: 3).positions.max(by: { $0.y < $1.y })!.y
        let bumpBefore = poleBefore - smoothPoleBefore
        XCTAssertGreaterThan(bumpBefore, 0.01)

        // Translate entire cage up by +2 m and rotate 90 deg around Z (+Y -> -X).
        let moved = mr.cage.positions.map { V3(-$0.y, $0.x, $0.z) + V3(0, 2, 0) }
        try mr.setCagePositions(moved)
        let after = try mr.sculpt(at: 3)
        var undisplaced = try MultiresSculpt(cage: mr.cage, levels: 3)
        let smoothAfter = try undisplaced.sculpt(at: 3)
        let minX = after.positions.min(by: { $0.x < $1.x })!.x
        let smoothMinX = smoothAfter.positions.min(by: { $0.x < $1.x })!.x
        let bumpAfter = smoothMinX - minX
        XCTAssertEqual(bumpAfter, bumpBefore, accuracy: 2e-5)

        // Edit at level 1 and check detail moves with it.
        try mr.setLevel(1)
        var s1 = try mr.sculpt(at: 1)
        try s1.apply(SculptTransform(move: V3(0, 0.5, 0)))
        try mr.commit(s1, at: 1)
        try undisplaced.setLevel(1)
        var u1 = try undisplaced.sculpt(at: 1)
        try u1.apply(SculptTransform(move: V3(0, 0.5, 0)))
        try undisplaced.commit(u1, at: 1)
        let movedTip = try mr.sculpt(at: 3).positions.min(by: { $0.x < $1.x })!.x
        let movedSmoothTip = try undisplaced.sculpt(at: 3).positions.min(by: { $0.x < $1.x })!.x
        XCTAssertEqual(movedSmoothTip - movedTip, bumpBefore, accuracy: 5e-5)
    }

    func testBentArmPreservesSculptedRingsWithoutShear() throws {
        let cage = try cylinder(radius: 0.2, height: 2.0, rings: 17, segments: 12)
        var copy = try MultiresSculpt(cage: cage, levels: 3)
        let baseSmooth = try copy.sculpt(at: 3)
        // Add three narrow sculpted rings along the upper arm (y = 1.45, 1.60, 1.75) strictly along the normal.
        let ringYs: [Float] = [1.45, 1.60, 1.75]
        let ringAmp: Float = 0.015
        let ringSigma: Float = 0.025
        var moved = baseSmooth.positions
        var heightsBefore: [Int: Float] = [:]
        for v in 0..<baseSmooth.vertexCount {
            let p = baseSmooth.position(v)
            var h: Float = 0
            for ry in ringYs {
                let dy = p.y - ry
                h += ringAmp * expf(-(dy * dy) / (2 * ringSigma * ringSigma))
            }
            if h > 1e-4 {
                moved[v] = p + baseSmooth.normal(v) * h
                if h > ringAmp * 0.5 { heightsBefore[v] = h }
            }
        }
        let ringPositions = moved
        var target = baseSmooth
        target.vertices = SculptPages<V4>(count: ringPositions.count, padding: .zero) { V4(ringPositions[$0], 0) }
        try copy.commit(target, at: 3)
        let restRef = try copy.sculpt(at: 3)

        // Bend cage 60 degrees around Z above y = 1.0 using smooth blend in [0.75, 1.25].
        let angle: Float = 60 * .pi / 180
        let bentPositions = cage.positions.map { p -> V3 in
            let w = RigFixture.lowerWeight(p, blend: 0.5)
            let a = angle * w
            let ca = cosf(a), sa = sinf(a)
            let rel = p - V3(0, 1, 0)
            return V3(0, 1, 0) + V3(rel.x * ca - rel.y * sa, rel.x * sa + rel.y * ca, rel.z)
        }
        var bent = copy
        try bent.setCagePositions(bentPositions)
        let bentSculpt = try bent.sculpt(at: 3)
        let bentSmooth = try MultiresSculpt(cage: bent.cage, levels: 3).sculpt(at: 3)

        // Measure ring height and tangential deviation on the rigidly rotated forearm rings (y >= 1.45).
        var maxHeightErr: Float = 0
        var maxShear: Float = 0
        for (v, h0) in heightsBefore {
            let delta = bentSculpt.position(v) - bentSmooth.position(v)
            let n = bentSmooth.normal(v)
            let h1 = dot(delta, n)
            let tang = length(delta - n * h1)
            maxHeightErr = max(maxHeightErr, abs(h1 - h0))
            maxShear = max(maxShear, tang)
        }
        XCTAssertLessThan(maxHeightErr, 5e-4, "ring height must hold across 60 deg bend")
        XCTAssertLessThan(maxShear, 5e-4, "ring must stay orthogonal to bent surface without shear")
        XCTAssertLessThan(abs(length(restRef.bounds.high - restRef.bounds.low) - length(baseSmooth.bounds.high - baseSmooth.bounds.low)), 0.05)
    }

    // MARK: - Level operations

    func testSubdivideDeleteHigherDeleteLowerAndApplyBase() throws {
        var mr = try MultiresSculpt(cage: SculptFixtures.ball(1, round: false), levels: 1)
        XCTAssertEqual(mr.maxLevel, 1)
        XCTAssertEqual(try mr.vertexCount(at: 0), 8)
        XCTAssertEqual(try mr.vertexCount(at: 1), 26)

        try mr.subdivide(levels: 2)
        XCTAssertEqual(mr.maxLevel, 3)
        XCTAssertEqual(mr.activeLevel, 3)
        XCTAssertEqual(try mr.vertexCount(at: 3), 386)

        // Apply base with zero displacements is a no-op.
        let cageBeforeZero = mr.cage.positions
        try mr.applyBase()
        XCTAssertEqual(mr.cage.positions, cageBeforeZero)

        // Sculpt a broad inflate on level 3 and check applyBase shrinks displacements while preserving level 3.
        var s3 = try mr.sculpt(at: 3)
        try s3.apply(SculptFilter(.inflate, strength: 1, count: 1, distance: 0.25))
        try s3.apply(draw(at: V3(0, 1.2, 0), V3(0, 1, 0), radius: 0.4, strength: 0.6))
        try mr.commit(s3, at: 3)
        let finestBefore = try mr.sculpt(at: 3)
        let dispBefore = mr.levelInfos().map(\.meanDisplacement).reduce(0, +)
        XCTAssertGreaterThan(dispBefore, 0.1)

        try mr.applyBase()
        let finestAfter = try mr.sculpt(at: 3)
        let dispAfter = mr.levelInfos().map(\.meanDisplacement).reduce(0, +)
        XCTAssertLessThan(SculptFixtures.largestMove(finestBefore, finestAfter), 1e-5)
        XCTAssertLessThan(dispAfter, dispBefore * 0.5, "applyBase should shrink stored displacements significantly")

        // Delete lower at level 1 preserves finest surface (now level 2).
        try mr.setLevel(1)
        try mr.deleteLower()
        XCTAssertEqual(mr.activeLevel, 0)
        XCTAssertEqual(mr.maxLevel, 2)
        XCTAssertEqual(mr.cage.vertexCount, 26)
        let finestAfterDrop = try mr.sculpt(at: 2)
        // Same vertex set (up to BFS ordering of new cage); check surface bounds and nearest distance.
        let tree = SurfaceTree(finestBefore.mesh())
        var maxDist: Float = 0
        for p in finestAfterDrop.positions {
            if let hit = tree.closest(to: p) { maxDist = max(maxDist, hit.distance) }
        }
        XCTAssertLessThan(maxDist, 1e-5)

        // Delete higher at level 1 removes level 2.
        try mr.setLevel(1)
        try mr.deleteHigher()
        XCTAssertEqual(mr.maxLevel, 1)
        XCTAssertEqual(mr.activeLevel, 1)
    }

    func testUnsubdivideMatchesSubdividedCubeSheetAndMixedCage() throws {
        // Subdivided cube (2 levels: 6 -> 24 -> 96 quads) returns to 6 quads.
        let cube = try SculptFixtures.ball(1, round: false)
        let sub2 = try cube.subdivided(levels: 2)
        XCTAssertEqual(sub2.faceCount, 96)
        let u1 = try sub2.unsubdivided()
        XCTAssertEqual(u1.faceCount, 24)
        let u2 = try u1.unsubdivided()
        XCTAssertEqual(u2.faceCount, 6)
        XCTAssertEqual(u2.vertexCount, 8)

        // Open quad sheet.
        let sheet = try SculptFixtures.sheet(2)
        let sheetSub = try sheet.subdivided(levels: 1)
        let sheetBack = try sheetSub.unsubdivided()
        XCTAssertEqual(sheetBack.faceCount, sheet.faceCount)

        // Mixed triangle/pentagon cage subdivided once becomes all-quads and unsubdivides back.
        let prismPos = [V3(0, 0, 1), V3(1, 0, -1), V3(-1, 0, -1), V3(0, 1, 1), V3(1, 1, -1), V3(-1, 1, -1)]
        let prismFaces = [[0, 2, 1], [3, 4, 5], [0, 1, 4, 3], [1, 2, 5, 4], [2, 0, 3, 5]]
        let prism = try PolyMesh(positions: prismPos, faces: prismFaces)
        let prismSub = try prism.subdivided(levels: 1)
        let prismBack = try prismSub.unsubdivided()
        XCTAssertEqual(prismBack.faceCount, prism.faceCount)

        // MultiresSculpt.unsubdivided preserves sculpted detail on a dense mesh.
        var dense = try Sculpt(try cube.subdivided(levels: 3))
        try dense.apply(draw(at: V3(0, 1, 0), V3(0, 1, 0), radius: 0.35, strength: 0.7))
        let unsub = try MultiresSculpt.unsubdivided(dense, levels: 2)
        XCTAssertEqual(unsub.maxLevel, 2)
        XCTAssertEqual(unsub.activeLevel, 2)
        XCTAssertEqual(unsub.cage.faceCount, 24)
        let tree = SurfaceTree(dense.mesh())
        let top = try unsub.sculpt(at: 2)
        var maxErr: Float = 0
        for p in top.positions { if let h = tree.closest(to: p) { maxErr = max(maxErr, h.distance) } }
        XCTAssertLessThan(maxErr, 1e-4)

        // Refuses non-quad mesh (raw triangles) and odd-grid cube.
        XCTAssertThrowsError(try prism.unsubdivided())
        XCTAssertThrowsError(try SculptFixtures.ball(3, round: false).unsubdivided())
    }

    // MARK: - Masks and face groups

    func testMasksAndGroupsPersistAcrossLevelChanges() throws {
        var mr = try MultiresSculpt(cage: SculptFixtures.ball(1), levels: 3)
        var s3 = try mr.sculpt(at: 3)
        try s3.apply(SculptMask(.gradient, from: V3(0, -1, 0), to: V3(0, 1, 0)))
        try s3.apply(SculptGroups(.mask, group: 2))
        try mr.commit(s3, at: 3)
        let masksBefore = try mr.sculpt(at: 3).masks
        let groupsBefore = try mr.sculpt(at: 3).faceGroups
        XCTAssertEqual(mr.maskLevel, 3)
        XCTAssertEqual(mr.groupLevel, 3)

        // Step down to 1, edit only positions (not masks or groups), return to 3.
        try mr.setLevel(1)
        var s1 = try mr.sculpt(at: 1)
        try s1.apply(SculptTransform(move: V3(0.2, 0, 0)))
        try mr.commit(s1, at: 1)
        XCTAssertEqual(mr.maskLevel, 3, "position edit at coarse level must not clobber fine mask level")
        XCTAssertEqual(mr.groupLevel, 3, "position edit at coarse level must not clobber fine group level")
        XCTAssertEqual(try mr.sculpt(at: 3).masks, masksBefore)
        XCTAssertEqual(try mr.sculpt(at: 3).faceGroups, groupsBefore)
    }

    // MARK: - Reprojection (head and hand)

    func testReprojectHeadFixtureWithEars() throws {
        let head = try SculptHead.load().sculpt()
        let extent = (head.bounds.high - head.bounds.low).max()
        // Retopologize or unsubdivide into a lightweight cage (~1,000 quads) and reproject 3 levels (~64k quads).
        let retopo = try head.retopologized(QuadRemeshOptions(quads: 1200)).mesh
        var mr = try MultiresSculpt(cage: retopo, levels: 3)
        var opts = MultiresReprojectOptions()
        opts.includeBase = true
        let report = try mr.reproject(from: head, options: opts)
        XCTAssertGreaterThan(report.projected, 0)
        XCTAssertLessThan(report.meanError / extent, 0.004, "mean reprojection error too high: \(report.meanError)")
        let finest = try mr.sculpt(at: 3)
        SculptFixtures.assertSound(finest, "reprojected head")
        XCTAssertEqual(invertedFaceCount(finest), 0, "reprojected head must not invert faces")
    }

    func testReprojectHandDoesNotCrossBetweenFingers() throws {
        let cage = try handCage()
        // Dense target is level-3 subdivision of the hand with knuckle bumps.
        var dense = try Sculpt(try cage.subdivided(levels: 3))
        try dense.apply(SculptFilter(.noise, strength: 0.4, count: 1, distance: 0.0008, size: 0.012, seed: 42))
        var mr = try MultiresSculpt(cage: cage, levels: 3)
        let report = try mr.reproject(from: dense)
        XCTAssertEqual(report.missed, 0)
        XCTAssertLessThan(report.maxError, 0.001, "hand reprojection error should stay well below finger gap")
        let finest = try mr.sculpt(at: 3)
        SculptFixtures.assertSound(finest, "reprojected hand")
        XCTAssertEqual(invertedFaceCount(finest), 0)
    }

    // MARK: - File format, determinism and corruption

    func testFileRoundTripDeterminismAndCorruptRejection() throws {
        let positions = [V3(-1, 0, -1), V3(1, 0, -1), V3(1, 0, 1), V3(-1, 0, 1), V3(-1, 2, -1), V3(1, 2, -1), V3(1, 2, 1), V3(-1, 2, 1), V3(0, 2.5, 1.5)]
        let faces = [[0, 1, 2, 3], [4, 5, 1, 0], [5, 6, 2, 1], [6, 8, 7, 3, 2], [7, 4, 0, 3], [7, 8, 6, 5, 4]]
        let cage = try PolyMesh(positions: positions, faces: faces)
        var mr = try MultiresSculpt(cage: cage, levels: 3)
        var s3 = try mr.sculpt(at: 3)
        try s3.apply(draw(at: V3(1, 1, 0), V3(1, 0, 0), radius: 0.4))
        try s3.apply(SculptMask(.gradient, from: V3(0, 0, 0), to: V3(0, 2, 0)))
        try mr.commit(s3, at: 3)
        try mr.setLevel(1)

        let data1 = mr.fileData()
        XCTAssertEqual(data1.count, mr.fileByteCount)
        XCTAssertTrue(MultiresSculpt.isMultiresFile(data1))
        XCTAssertEqual(MultiresSculpt.fileKey(data1), mr.key)

        // Single-threaded build yields identical bytes.
        let singleData: Data = try SculptThreads.$limit.withValue(1) {
            var mr1 = try MultiresSculpt(cage: cage, levels: 3)
            var t3 = try mr1.sculpt(at: 3)
            try t3.apply(draw(at: V3(1, 1, 0), V3(1, 0, 0), radius: 0.4))
            try t3.apply(SculptMask(.gradient, from: V3(0, 0, 0), to: V3(0, 2, 0)))
            try mr1.commit(t3, at: 3)
            try mr1.setLevel(1)
            return mr1.fileData()
        }
        XCTAssertEqual(singleData, data1)

        // Plain Sculpt(file:) rejects MRDNMRES with a clear message.
        XCTAssertThrowsError(try Sculpt(file: data1)) { err in
            XCTAssertTrue("\(err)".lowercased().contains("multires"), "\(err)")
        }

        // Round trip.
        let back = try MultiresSculpt(file: data1)
        XCTAssertEqual(back, mr)
        XCTAssertEqual(back.activeLevel, 1)
        XCTAssertEqual(back.maxLevel, 3)
        XCTAssertEqual(back.fileData(), data1)
        XCTAssertEqual(try back.sculpt(at: 3).positions, try mr.sculpt(at: 3).positions)

        // Corrupt files rejected.
        var badMagic = data1; badMagic[0] ^= 0xFF
        XCTAssertThrowsError(try MultiresSculpt(file: badMagic))
        var badVersion = data1; badVersion[8] = 2
        XCTAssertThrowsError(try MultiresSculpt(file: badVersion))
        var badFlags = data1; badFlags[15] = 0x80
        XCTAssertThrowsError(try MultiresSculpt(file: badFlags))
        XCTAssertThrowsError(try MultiresSculpt(file: data1.prefix(20)))
        XCTAssertThrowsError(try MultiresSculpt(file: data1.dropLast(1)))
        var trailing = data1; trailing.append(0)
        XCTAssertThrowsError(try MultiresSculpt(file: trailing))
        var badKey = data1; badKey[40] ^= 1
        XCTAssertThrowsError(try MultiresSculpt(file: badKey))
        var badBody = data1; badBody[data1.count - 5] ^= 1
        XCTAssertThrowsError(try MultiresSculpt(file: badBody))
    }

    // MARK: - Scene, shape stack, skinning and baking

    func testSculptCheckpointPreservesDetailAcrossTopologyChangeAndDiskLoad() throws {
        let root = try folder(), game = Game(terrain: false)
        try game.createMultires("head", from: .polygons(SculptFixtures.ball(1)), levels: 2, path: "Models/head.sculpt")
        try game.editMultires("head") { mr in
            var fine = try mr.sculpt(at: 2)
            try fine.apply(draw(at: V3(0, 1, 0), V3(0, 1, 0), radius: 0.5))
            try fine.apply(SculptMask(.gradient, from: V3(0, -1, 0), to: V3(0, 1, 0)))
            try fine.apply(SculptGroups(.mask, group: 4))
            try mr.commit(fine, at: 2)
            try mr.setLevel(0)
        }
        let full = try XCTUnwrap(game.multires("head"))
        let fine = try full.sculpt(at: 2)
        XCTAssertTrue(fine.masks.contains { $0 > 0 && $0 < 1 })
        XCTAssertTrue(fine.faceGroups.contains(4))
        var notes = game.sculptNotes("head")
        notes.hiddenGroups = [4]
        try game.setSculptNotes(notes, for: "head")
        let active = try XCTUnwrap(game.sculpt("head"))
        let other = try active.subdivided(levels: 1)
        XCTAssertThrowsError(try game.setSculpt(other, named: "head"))
        XCTAssertEqual(game.multires("head")?.key, full.key)
        try game.saveSculptCheckpoint("existing", for: "head")
        XCTAssertThrowsError(try game.setTopologyEdit(other, named: "head", checkpoint: "existing"))
        XCTAssertEqual(game.multires("head")?.key, full.key)
        try game.setTopologyEdit(other, named: "head", checkpoint: "unmodified")
        XCTAssertNil(game.multires("head"))
        try game.setSculptNotes(SculptNotes(), for: "head")
        _ = try game.writeSculpts(assetRoot: root)
        let saved = try game.save()
        let reopened = Game(terrain: false)
        try reopened.load(saved, assetRoot: root)
        XCTAssertTrue(reopened.sculptNotes("head").hiddenGroups.isEmpty)
        XCTAssertEqual(reopened.sculptCheckpointNames("head"), ["existing", "unmodified"])
        try reopened.restoreSculptCheckpoint("unmodified", for: "head")
        let restored = try XCTUnwrap(reopened.multires("head"))
        XCTAssertEqual(restored.key, full.key)
        XCTAssertEqual(restored.activeLevel, 0)
        let recovered = try restored.sculpt(at: 2)
        XCTAssertEqual(recovered.positions, fine.positions)
        XCTAssertEqual(recovered.masks, fine.masks)
        XCTAssertEqual(recovered.faceGroups, fine.faceGroups)
        XCTAssertEqual(reopened.sculptNotes("head"), notes)
        reopened.removeSculptCheckpoint("existing", for: "head")
        XCTAssertThrowsError(try reopened.restoreSculptCheckpoint("existing", for: "head"))
        XCTAssertEqual(reopened.multires("head")?.key, full.key)
    }

    func testGameLibrarySaveLoadAndDirtyWrite() throws {
        let root = try folder()
        let game = Game(terrain: false)
        try game.createMultires("head", from: .polygons(SculptFixtures.ball(1)), levels: 2, path: "Models/head.sculpt")
        XCTAssertEqual(try game.writeSculpts(assetRoot: root), ["Models/head.sculpt"])
        XCTAssertEqual(try game.writeSculpts(assetRoot: root), [])

        try game.editMultires("head") { mr in
            var s = try mr.sculpt(at: 2)
            try s.apply(draw(at: V3(0, 1, 0), V3(0, 1, 0), radius: 0.4))
            try mr.commit(s, at: 2)
        }
        XCTAssertEqual(try game.writeSculpts(assetRoot: root), ["Models/head.sculpt"])
        XCTAssertEqual(try game.writeSculpts(assetRoot: root), [])

        let saved = try game.save()
        let loaded = Game(terrain: false)
        try loaded.load(saved, assetRoot: root)
        XCTAssertEqual(loaded.multires("head"), game.multires("head"))
        XCTAssertEqual(try loaded.writeSculpts(assetRoot: root), [])

        // Memory-only restore via MultiresShelf (reloading an earlier snapshot onto the same game).
        let earlierSaved = saved
        let earlierMR = try XCTUnwrap(game.multires("head"))
        try game.editMultires("head") { mr in
            var s = try mr.sculpt(at: 2)
            try s.apply(draw(at: V3(0, -1, 0), V3(0, -1, 0), radius: 0.4))
            try mr.commit(s, at: 2)
        }
        XCTAssertNotEqual(game.multires("head"), earlierMR)
        Game.keep(multires: ["head": earlierMR])
        try game.load(earlierSaved)
        XCTAssertEqual(game.multires("head"), earlierMR)
    }

    func testShapeStackViewportVsRenderLevelAndSkinnedEvaluation() throws {
        let game = Game(terrain: false)
        try game.modelShape(RigFixture.tube(), as: "tube")
        let cage = try game.shapePolygons("tube")
        try game.createMultires("armMR", from: .polygons(cage), levels: 3, path: "Models/arm.sculpt")
        try game.editMultires("armMR") { mr in
            var s3 = try mr.sculpt(at: 3)
            try s3.apply(draw(at: V3(0.2, 1.5, 0), V3(1, 0, 0), radius: 0.12, strength: 0.9))
            try mr.commit(s3, at: 3)
        }
        // Attach multires edit with viewport level 1 and render level 3.
        try game.modelShape(RigFixture.tube(edits: [multiresEdit("armMR", level: 1, renderLevel: 3)]), as: "tubeMR")
        try game.upsert(Entity(id: "statue", mesh: "tubeMR", position: .zero))
        let viewTris = try XCTUnwrap(game.scene(forRender: false).draws.first { $0.mesh.indices.count > 0 }).mesh.indices.count / 3
        let renderTris = try XCTUnwrap(game.scene(forRender: true).draws.first { $0.mesh.indices.count > 0 }).mesh.indices.count / 3
        XCTAssertEqual(viewTris, try game.multires("armMR")!.triangleCount(at: 1))
        XCTAssertEqual(renderTris, try game.multires("armMR")!.triangleCount(at: 3))

        // Remove sculpt is refused while referenced by a shape.
        XCTAssertThrowsError(try game.removeSculpt("armMR"))

        // Skinning: bind tubeMR; cageEditCount strips multires so weights match cage.
        try game.setSkeleton(RigFixture.arm(), named: "rig")
        try game.setBinding(SkinBinding(shape: "tubeMR", skeleton: "rig", vertices: cage.vertexCount,
                                        weights: RigFixture.blended(cage)), named: "arm")
        try game.upsert(Entity(id: "hero", mesh: "arm", position: .zero))
        try game.setPoseClip(RigFixture.bend(), named: "Bend")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Bend"
        try game.upsert(hero)
        let restVerts = try RigFixture.posed(game, "hero").map(\.position)
        XCTAssertGreaterThan(restVerts.count, cage.vertexCount)
        for _ in 0..<30 { game.step() }
        let posedVerts = try RigFixture.posed(game, "hero").map(\.position)
        XCTAssertEqual(posedVerts.count, restVerts.count)
        let maxShift = zip(restVerts, posedVerts).map { length($0 - $1) }.max() ?? 0
        XCTAssertGreaterThan(maxShift, 0.2, "skinned multires must deform with posed skeleton")
    }

    func testDetailBakeBetweenLevels() throws {
        var boxRecipe = ShapeRecipe(kind: "box")
        boxRecipe.edits = [PolyEdit(kind: "subdivide", count: 1), PolyEdit(kind: "unwrap")]
        let cage = try boxRecipe.polygons()
        var mr = try MultiresSculpt(cage: cage, levels: 3)
        var s3 = try mr.sculpt(at: 3)
        try s3.apply(SculptFilter(.noise, strength: 1, count: 2, distance: 0.06, size: 0.25, seed: 7))
        try mr.commit(s3, at: 3)
        try mr.applyBase()
        let options = DetailBakeOptions(maps: [.normal, .height], width: 128, height: 128, samples: 1, margin: 4)
        let result = try mr.bakeMaps(from: 3, to: 0, options: options)
        XCTAssertGreaterThan(result.report.coverage, 0.5)
        XCTAssertLessThan(result.report.missed, 0.05)
        XCTAssertGreaterThan(result.report.heightAmount ?? 0, 0.01)
        // Verify normal map is not uniformly flat (0.5, 0.5, 1.0).
        var varied = 0
        for y in stride(from: 0, to: 128, by: 4) {
            for x in stride(from: 0, to: 128, by: 4) {
                let n = result.texel(.normal, x: x, y: y)
                if abs(n.x - 0.5) > 0.05 || abs(n.y - 0.5) > 0.05 { varied += 1 }
            }
        }
        XCTAssertGreaterThan(varied, 20)
        // Also verify baking between non-zero levels (3 -> 1).
        let mid = try mr.bakeMaps(from: 3, to: 1, options: options)
        XCTAssertGreaterThan(mid.report.coverage, 0.5)
    }

    func testEdgeCasesAndLimits() throws {
        // Level 9 refused.
        XCTAssertThrowsError(try MultiresSculpt(cage: SculptFixtures.ball(1), levels: 9))
        var mr = try MultiresSculpt(cage: SculptFixtures.ball(1), levels: 0)
        XCTAssertThrowsError(try mr.subdivide(levels: 9))

        // 6,000-quad cage (6 * 32^2 = 6,144 quads) fits level 5, refuses level 6 (25M vertices > 16,777,216).
        let q6k = try SculptFixtures.ball(32)
        let s5 = try MultiresSculpt.predictedSize(of: q6k, levels: 5)
        XCTAssertEqual(s5.faces, q6k.faceCount * 1024)
        XCTAssertLessThanOrEqual(s5.vertices, MultiresSculpt.maximumVertices)
        XCTAssertThrowsError(try MultiresSculpt.predictedSize(of: q6k, levels: 6))

        // 10,000-quad cage (6 * 41^2 = 10,086 quads) refuses level 6.
        let q10k = try SculptFixtures.ball(41)
        XCTAssertThrowsError(try MultiresSculpt.predictedSize(of: q10k, levels: 6))

        // recommendedMaxQuads matches closed genus-0 formula.
        XCTAssertEqual(MultiresSculpt.recommendedMaxQuads(for: 6), 4095)

        // 1 mm and 10 km cages preserve relative round-trip precision without absolute-scale threshold bugs.
        for scale: Float in [0.001, 10_000] {
            var scaled = try MultiresSculpt(cage: SculptFixtures.ball(1, radius: scale), levels: 2)
            var s2 = try scaled.sculpt(at: 2)
            try s2.apply(draw(at: V3(0, scale, 0), V3(0, 1, 0), radius: 0.4 * scale, strength: 0.8))
            try scaled.commit(s2, at: 2)
            let before = try scaled.sculpt(at: 2)
            try scaled.setLevel(0)
            try scaled.setLevel(2)
            let err = SculptFixtures.largestMove(before, try scaled.sculpt(at: 2))
            XCTAssertLessThan(err / scale, 2e-5, "scale \(scale) round-trip error \(err)")
        }

        // Open sheet and multi-shell cage work cleanly.
        let open = try MultiresSculpt(cage: SculptFixtures.sheet(2), levels: 2)
        SculptFixtures.assertSound(try open.sculpt(at: 2), "open sheet")
        let a = try SculptFixtures.ball(1, radius: 0.5, center: V3(-2, 0, 0), round: false)
        let b = try SculptFixtures.ball(1, radius: 0.5, center: V3(2, 0, 0), round: false)
        let combined = try PolyMesh(positions: a.positions + b.positions,
                                    faces: (0..<a.faceCount).map { a.faceVertices($0) }
                                        + (0..<b.faceCount).map { b.faceVertices($0).map { $0 + a.vertexCount } })
        let shells = try MultiresSculpt(cage: combined, levels: 2)
        SculptFixtures.assertSound(try shells.sculpt(at: 2), "two shells")
    }
}
