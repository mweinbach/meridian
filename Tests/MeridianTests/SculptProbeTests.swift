import XCTest
@testable import Meridian

/// The measurements, landmarks, outlines and rebuilds the agent's sculpt operations stand on.
final class SculptProbeTests: XCTestCase {
    func testProbeAndStatisticsMeasureABall() throws {
        let sculpt = try Sculpt(SculptFixtures.ball(24, radius: 0.5))
        let hit = try XCTUnwrap(sculpt.closest(to: V3(0.3, 0.3, 0.9)))
        let probe = sculpt.probe(hit)
        XCTAssertEqual(probe.curvature, 2, accuracy: 0.08)
        XCTAssertEqual(try XCTUnwrap(probe.thickness), 1, accuracy: 0.01)
        XCTAssertEqual(length(probe.position), 0.5, accuracy: 0.005)
        XCTAssertEqual(probe.mask, 0)
        XCTAssertEqual(sculpt.position(of: probe.landmark).map { length($0 - probe.position) } ?? 1, 0, accuracy: 1e-6)
        let facts = sculpt.statistics()
        XCTAssertEqual(facts.vertices, 6 * 24 * 24 + 2)
        XCTAssertEqual(facts.edges, 2 * facts.faces)
        XCTAssertEqual(facts.borderVertices, 0)
        XCTAssertEqual(facts.groups.map(\.group), [0])
        XCTAssertEqual(length(facts.groups[0].center), 0, accuracy: 1e-5)
        XCTAssertLessThan(facts.shortestEdge, facts.meanEdge)
        XCTAssertGreaterThan(facts.longestEdge, facts.meanEdge)
        var copy = sculpt
        XCTAssertEqual(sculpt.fileByteCount, copy.encodeFile().count)
        // An open sheet: border vertices counted, no thickness under it.
        let sheet = try Sculpt(SculptFixtures.sheet(8))
        XCTAssertEqual(sheet.statistics().borderVertices, 32)
        XCTAssertNil(sheet.probe(try XCTUnwrap(sheet.closest(to: V3(0.1, 1, 0.1)))).thickness)
        XCTAssertEqual(sheet.probe(try XCTUnwrap(sheet.closest(to: V3(0.1, 1, 0.1)))).curvature, 0, accuracy: 1e-5)
    }

    func testSymmetryMotionAndDifference() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(24))
        XCTAssertLessThan(sculpt.symmetry(axis: 0).largest, 1e-5)
        let before = sculpt
        var stroke = SculptStroke(.draw, BrushStroke(samples: SculptFixtures.arc(V3(0, 0, 1), V3(1, 0, 0), from: 0.4, to: 0.8),
                                                              radius: 0.25, strength: 1))
        try sculpt.apply(stroke)
        let mirror = sculpt.symmetry(axis: 0)
        XCTAssertGreaterThan(mirror.largest, 0.05)
        XCTAssertGreaterThan(mirror.worst.x, 0.2)
        XCTAssertLessThan(sculpt.symmetry(axis: 1).largest, 1e-4)
        let motion = try XCTUnwrap(sculpt.motion(since: before))
        XCTAssertGreaterThan(motion.moved, 50)
        XCTAssertEqual(motion.largest, 0.125, accuracy: 0.02)
        XCTAssertGreaterThan(try XCTUnwrap(motion.low).x, 0)
        XCTAssertEqual(motion.masks, 0)
        // Out is warm, and the farthest move is the largest of the motion.
        let difference = sculpt.difference(since: before)
        XCTAssertEqual(difference.outward, motion.largest, accuracy: 1e-6)
        XCTAssertEqual(difference.inward, 0)
        XCTAssertEqual(difference.tints.filter { $0.strength > 0 }.count, motion.moved)
        // Against another surface the distance is measured to its nearest point.
        let other = try Sculpt(SculptFixtures.ball(12, radius: 0.9))
        XCTAssertNil(sculpt.motion(since: other))
        XCTAssertEqual(sculpt.difference(since: other).inward, 0)
        XCTAssertEqual(sculpt.difference(since: other).outward, 0.1 + motion.largest, accuracy: 0.02)
        stroke.invert = true
        try sculpt.apply(stroke)
        XCTAssertEqual(try sculpt.mesh(tints: sculpt.maskTints()).vertices.count, sculpt.mesh().vertices.count)
        XCTAssertThrowsError(try sculpt.mesh(tints: []))
    }

    func testLandmarksFollowEditsAndMoveToARebuiltSurface() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(16))
        var notes = SculptNotes(landmarks: ["tip": try XCTUnwrap(sculpt.landmark(at: V3(0, 0, 2)))], strokes: 2)
        try notes.validate(on: sculpt)
        let samples = [BrushSample(V3(0, 0, 1), normal: V3(0, 0, 1)), BrushSample(V3(0, 0, 1.3), normal: V3(0, 0, 1))]
        try sculpt.apply(SculptStroke(.grab, BrushStroke(samples: samples, radius: 0.4, strength: 1)))
        XCTAssertEqual(try XCTUnwrap(sculpt.position(of: notes.landmarks["tip"]!)).z, 1.3, accuracy: 0.01)
        // Subdividing renumbers the vertices and rounds the peak: the landmark goes to the nearest point of the finer surface.
        let finer = try sculpt.subdivided(levels: 1)
        let moved = notes.moved(from: sculpt, to: finer)
        let was = try XCTUnwrap(sculpt.position(of: notes.landmarks["tip"]!)), now = try XCTUnwrap(finer.position(of: moved.landmarks["tip"]!))
        XCTAssertEqual(length(now - (try XCTUnwrap(finer.closest(to: was)).position)), 0, accuracy: 1e-5)
        XCTAssertEqual(now.z, 1.3, accuracy: 0.05)
        XCTAssertEqual(moved.strokes, 2)
        // A landmark that names vertices the surface does not have is refused.
        notes.landmarks["bad"] = SculptLandmark(vertices: SIMD3(0, 1, Int32(sculpt.vertexCount)), weights: V3(1, 0, 0))
        XCTAssertThrowsError(try notes.validate(on: sculpt))
        notes.landmarks["bad"] = SculptLandmark(vertices: SIMD3(0, 1, 2), weights: V3(0.5, 0.2, 0.2))
        XCTAssertThrowsError(try notes.validate(on: sculpt))
        // Notes are written only when used.
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(SculptNotes()), as: UTF8.self), "{}")
    }

    func testOutlinesCompareAndNameTheirGaps() throws {
        let sculpt = try Sculpt(SculptFixtures.ball(16))
        let view = InspectionView(yaw: 0, pitch: 0, target: .zero, size: 2.4, width: 120, height: 120)
        let mine = sculpt.silhouette(view)
        XCTAssertEqual(try sculpt.compare(to: mine, in: view).overlap, 1)
        // The same outline moved right by ten pixels: the ball must come out on the right and in on the left.
        var shifted = [Bool](repeating: false, count: 120 * 120)
        for y in 0..<120 { for x in 10..<120 where mine.covered[y * 120 + x - 10] { shifted[y * 120 + x] = true } }
        let result = try sculpt.compare(to: Silhouette(width: 120, height: 120, covered: shifted), in: view, most: 4)
        XCTAssertLessThan(result.overlap, 0.9)
        XCTAssertEqual(result.missing, result.extra)
        let out = try XCTUnwrap(result.gaps.first { $0.outward }), into = try XCTUnwrap(result.gaps.first { !$0.outward })
        XCTAssertGreaterThan(out.from.x, 0.5)
        XCTAssertLessThan(into.from.x, 0.5)
        XCTAssertGreaterThan(out.move.x, 0)
        XCTAssertGreaterThan(into.move.x, 0)
        // Ten pixels of a 120-pixel picture, at the depth of the ball's side.
        XCTAssertEqual(out.fraction, 10 / 120, accuracy: 0.02)
        XCTAssertGreaterThan(try XCTUnwrap(out.point).x, 0.5)
        // A picture of the comparison and the reference read back from colours.
        let picture = SculptPictures.picture(of: result)
        XCTAssertEqual(picture.pixels.count, 120 * 120)
        let texture = try Texture2D(width: 4, height: 1, pixels: [V4(1, 1, 1, 1), V4(0, 0, 0, 1), V4(1, 1, 1, 1), V4(0.95, 0.95, 0.95, 1)])
        XCTAssertEqual(Silhouette(picture: texture).covered, [false, true, false, false])
        XCTAssertThrowsError(try sculpt.compare(to: Silhouette(width: 10, height: 10, covered: Array(repeating: true, count: 100)), in: view))
    }

    func testFormsCombineByVolumeAndBlendRoundsTheJoin() throws {
        var sculpt = try Sculpt(SculptFixtures.ball(32, radius: 0.5))
        try sculpt.setMasks(Array(repeating: 1, count: sculpt.vertexCount))
        // A box 0.4 m to a side, centred where the ball's surface crosses +x.
        let mesh = try Sculpt(SculptFixtures.ball(8, radius: 0.2, center: V3(0.5, 0, 0), round: false)).mesh()
        let options = VoxelRemeshOptions(size: 0.02)
        let added = try sculpt.combined(with: [mesh], .add, options)
        let cut = try sculpt.combined(with: [mesh], .carve, options)
        let both = try sculpt.combined(with: [mesh], .intersect, options)
        let ball = sculpt.volume, box = 0.064
        // Volumes add up: the union and the intersection make the ball and the box, the cut and the intersection the ball.
        XCTAssertEqual(added.sculpt.volume + both.sculpt.volume, ball + box, accuracy: 0.01 * ball)
        XCTAssertEqual(cut.sculpt.volume + both.sculpt.volume, ball, accuracy: 0.01 * ball)
        XCTAssertGreaterThan(added.formFaces, 0)
        XCTAssertEqual(added.formGroup, 1)
        XCTAssertEqual(added.sculpt.mask(try XCTUnwrap(added.sculpt.closest(to: V3(-0.6, 0, 0))).vertices.x.toInt), 1, accuracy: 0.01)
        XCTAssertEqual(added.sculpt.mask(try XCTUnwrap(added.sculpt.closest(to: V3(0.8, 0, 0))).vertices.x.toInt), 0, accuracy: 0.01)
        // Blending moves only the band near the join and keeps the masks.
        let blended = try sculpt.combined(with: [mesh], .add, options, blend: 0.08)
        XCTAssertEqual(blended.sculpt.vertexCount, added.sculpt.vertexCount)
        XCTAssertEqual(blended.sculpt.masks, added.sculpt.masks)
        var far: Float = 0, near: Float = 0
        for v in 0..<added.sculpt.vertexCount {
            let move = length(blended.sculpt.position(v) - added.sculpt.position(v)), p = added.sculpt.position(v)
            if abs(length(p) - 0.5) > 0.15 || p.x < 0.1 { far = max(far, move) } else { near = max(near, move) }
        }
        XCTAssertEqual(far, 0)
        XCTAssertGreaterThan(near, 0.01)
        XCTAssertGreaterThan(blended.sculpt.volume, added.sculpt.volume)
        XCTAssertThrowsError(try sculpt.combined(with: [mesh], .add, options, blend: -1))
        XCTAssertThrowsError(try Sculpt(SculptFixtures.sheet(4)).combined(with: [mesh], .add, options))
        // Remeshing keeps masks and groups by transfer.
        try sculpt.apply(SculptGroups(.set, group: 3))
        let remeshed = try sculpt.voxelRemeshed(VoxelRemeshOptions(size: 0.05))
        XCTAssertEqual(Set(remeshed.sculpt.faceGroups), [3])
        XCTAssertEqual(remeshed.sculpt.masks.min() ?? 0, 1, accuracy: 0.01)
        // With no size, rebuilding again and again keeps the mesh as fine as it was.
        let again = try remeshed.sculpt.voxelRemeshed().sculpt, twice = try again.voxelRemeshed().sculpt
        XCTAssertEqual(Float(twice.faceCount) / Float(again.faceCount), 1, accuracy: 0.15)
        XCTAssertEqual(twice.topology.edgeLength / remeshed.sculpt.topology.edgeLength, 1, accuracy: 0.1)
    }
}

private extension Int32 {
    var toInt: Int { Int(self) }
}
