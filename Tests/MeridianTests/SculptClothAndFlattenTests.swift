import XCTest
@testable import Meridian

final class SculptClothAndFlattenTests: XCTestCase {
    private func line(_ a: V3, _ b: V3, normal: V3 = V3(0, 1, 0), count: Int = 9) -> [BrushSample] {
        (0..<count).map { BrushSample(a + (b - a) * (Float($0) / Float(max(1, count - 1))), normal: normal) }
    }

    private func allFinite(_ s: Sculpt) -> Bool {
        s.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
    }

    // MARK: flattenFacets

    func testFlattenFacetsPreservesCubeAndCalmsNoiseDeterministically() throws {
        // A sharp cube stays crisp (vertices unchanged up to tiny rounding).
        let cube = try Sculpt(SculptFixtures.ball(4, round: false))
        var flatCube = cube
        try flatCube.apply(SculptFilter(.flattenFacets, strength: 1, count: 6))
        XCTAssertTrue(allFinite(flatCube))
        for v in 0..<cube.vertexCount {
            XCTAssertLessThan(length(flatCube.position(v) - cube.position(v)), 0.01)
        }

        // A noisy sphere drops high-frequency roughness, respects strength/mask/symmetry/undo.
        var noisy = try Sculpt(SculptFixtures.ball(20))
        try noisy.apply(SculptFilter(.noise, distance: 0.04, size: 0.2, octaves: 2, seed: 3))
        var faceted = noisy
        let change = try faceted.apply(SculptFilter(.flattenFacets, strength: 1, count: 8))
        XCTAssertTrue(change.update.moved)
        XCTAssertTrue(allFinite(faceted))
        SculptFixtures.assertSound(faceted)
        XCTAssertLessThan(SculptFixtures.roughness(faceted), 0.75 * SculptFixtures.roughness(noisy))

        // Undo exact round-trip.
        var undone = faceted
        try undone.undo(change)
        XCTAssertEqual(undone, noisy)

        // Determinism across repeated runs and thread limits.
        var single = noisy, again = noisy
        try SculptThreads.$limit.withValue(1) { _ = try single.apply(SculptFilter(.flattenFacets, strength: 1, count: 8)) }
        try again.apply(SculptFilter(.flattenFacets, strength: 1, count: 8))
        XCTAssertEqual(single, faceted)
        XCTAssertEqual(again, faceted)

        // Respects mask (masked vertices do not move).
        var masked = noisy
        try masked.apply(SculptMask(.fill, value: 1))
        let beforeMask = masked.positions
        try masked.apply(SculptFilter(.flattenFacets, strength: 1, count: 4))
        XCTAssertEqual(masked.positions, beforeMask)

        // Half strength moves less than full strength.
        var half = noisy
        try half.apply(SculptFilter(.flattenFacets, strength: 0.4, count: 8))
        let dFull = zip(noisy.positions, faceted.positions).map { length($1 - $0) }.reduce(0, +)
        let dHalf = zip(noisy.positions, half.positions).map { length($1 - $0) }.reduce(0, +)
        XCTAssertLessThan(dHalf, dFull)

        // Symmetry preserved on a symmetric ball.
        let symBall = try Sculpt(SculptFixtures.ball(12))
        let pairs = SculptFixtures.mirrorPairs(symBall)
        var symOut = symBall
        try symOut.apply(SculptFilter(.flattenFacets, strength: 1, count: 4))
        for (v, m) in pairs.enumerated() where m >= 0 {
            let p = symOut.position(v), q = symOut.position(m)
            XCTAssertEqual(p.x, -q.x, accuracy: 1e-5)
            XCTAssertEqual(p.y, q.y, accuracy: 1e-5)
            XCTAssertEqual(p.z, q.z, accuracy: 1e-5)
        }
    }

    // MARK: cloth brush

    func testClothBrushDeterminismPinningMaskSymmetryAndDynamic() throws {
        let flat = try Sculpt(SculptFixtures.sheet(32))
        let path = line(V3(-0.3, 0, 0), V3(0.3, 0, 0), count: 7)
        let stroke = SculptStroke(.cloth, BrushStroke(samples: path, radius: 0.25, strength: 0.8))

        // Batch apply moves vertices inside radius, stays pinned well outside radius, and is sound.
        var batch = flat
        try batch.apply(stroke)
        XCTAssertTrue(allFinite(batch))
        SculptFixtures.assertSound(batch)
        let maxMove = zip(flat.positions, batch.positions).map { length($1 - $0) }.max() ?? 0
        XCTAssertGreaterThan(maxMove, 0.005, "cloth brush must displace the surface")
        for v in 0..<flat.vertexCount {
            let p = flat.position(v)
            let dx = max(0, abs(p.x) - 0.3)
            let dist = sqrtf(dx * dx + p.z * p.z)
            if dist > 0.251 {
                XCTAssertEqual(batch.position(v), p, "vertex outside brush radius must stay pinned")
            }
        }

        // Bit-identical determinism: live SculptSession vs batch, and single-threaded vs default.
        let session = try SculptSession(flat, stroke: SculptStroke(.cloth, BrushStroke(samples: [], radius: 0.25, strength: 0.8)))
        for s in path { _ = try session.add(s) }
        _ = session.end()
        XCTAssertEqual(session.sculpt.fileData(), batch.fileData())

        var single = flat
        try SculptThreads.$limit.withValue(1) { _ = try single.apply(stroke) }
        XCTAssertEqual(single.fileData(), batch.fileData())

        // Strength == 0 is a no-op.
        var zero = flat
        try zero.apply(SculptStroke(.cloth, BrushStroke(samples: path, radius: 0.25, strength: 0)))
        XCTAssertEqual(zero.positions, flat.positions)

        // Fully masked surface is untouched.
        var masked = flat
        try masked.apply(SculptMask(.fill, value: 1))
        try masked.apply(stroke)
        XCTAssertEqual(masked.positions, flat.positions)

        // Extreme inverted drag at maximum valid strength stays finite (strength > 1 is rejected).
        var extreme = flat
        var wild = SculptStroke(.cloth, BrushStroke(samples: line(V3(-0.8, 0, 0), V3(0.8, 0, 0), count: 3), radius: 0.6, strength: 1.0))
        wild.invert = true
        wild.pinch = 1.0
        try extreme.apply(wild)
        XCTAssertTrue(allFinite(extreme))
        SculptFixtures.assertSound(extreme)

        // Mirror symmetry across X produces mirrored output.
        let symSheet = try Sculpt(SculptFixtures.sheet(24))
        let pairs = SculptFixtures.mirrorPairs(symSheet)
        var symStroke = SculptStroke(.cloth, BrushStroke(samples: line(V3(0.35, 0, -0.1), V3(0.35, 0, 0.2), count: 5),
                                                         radius: 0.25, strength: 0.8, symmetry: BrushSymmetry(mirror: ["x"])))
        symStroke.pinch = 0.5
        var sym = symSheet
        try sym.apply(symStroke)
        for (v, m) in pairs.enumerated() where m >= 0 {
            let p = sym.position(v), q = sym.position(m)
            XCTAssertEqual(p.x, -q.x, accuracy: 1e-4)
            XCTAssertEqual(p.y, q.y, accuracy: 1e-4)
            XCTAssertEqual(p.z, q.z, accuracy: 1e-4)
        }

        // Works under dynamic topology without crashing or producing NaNs.
        var dyn = try Sculpt(SculptFixtures.sheet(16))
        _ = try dyn.enableDynamicTopology()
        var dynStroke = stroke
        dynStroke.detail = SculptDetail(size: 0.08)
        try dyn.apply(dynStroke)
        XCTAssertTrue(allFinite(dyn))
        SculptFixtures.assertSound(dyn)
    }
}
