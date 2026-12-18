import XCTest
@testable import Meridian

final class PolyDecimateQuadTests: XCTestCase {
    private func decimate(_ ratio: Float, quads: Bool?) -> PolyEdit {
        var edit = PolyEdit(kind: "decimate")
        edit.modifier.ratio = ratio
        edit.modifier.quads = quads
        return edit
    }

    private func quadShare(_ mesh: PolyMesh) -> Double {
        Double((0..<mesh.faceCount).filter { mesh.face($0).count == 4 }.count) / Double(max(1, mesh.faceCount))
    }

    /// A Catmull-Clark sphere and a quad grid bent both ways. The bent grid's
    /// quads are planar trapezoids on a torus patch, so clean symmetric collapses
    /// already keep most of them as quads after coplanar dissolve.
    private var surfaces: [(String, ShapeRecipe, Double)] {
        func bend(_ axis: String) -> PolyEdit {
            var edit = PolyEdit(kind: "deform", normal: V3(0, 1, 0), axis: axis, mode: "bend")
            edit.modifier.sweep = 1.5
            return edit
        }
        return [("subdivided sphere", ShapeRecipe(kind: "sphere", segments: 24, edits: [PolyEdit(kind: "subdivide")]), 0.3),
                ("curved quad patch", ShapeRecipe(kind: "plane", radius: 2, height: 4, segments: 24, edits: [bend("x"), bend("z")]), 0.1)]
    }

    func testQuadRecoveryRaisesTheQuadShareWithinTrisToQuadsLimits() throws {
        for (name, base, minimumGain) in surfaces {
            let start = try base.polygons()
            XCTAssertEqual(quadShare(start), 1, name)
            var plain = base, recovered = base
            plain.edits! += [decimate(0.5, quads: nil)]
            recovered.edits! += [decimate(0.5, quads: true)]
            let before = try plain.polygons(), after = try recovered.polygons()
            print("\(name): quad share \(String(format: "%.3f", quadShare(start))) → decimate \(String(format: "%.3f", quadShare(before))) → with quads \(String(format: "%.3f", quadShare(after)))")
            XCTAssertGreaterThan(quadShare(after), quadShare(before) + minimumGain, name)
            XCTAssertLessThan(1 - quadShare(after), (1 - quadShare(before)) * 0.6, name)
            XCTAssertEqual(after.triangleCount, before.triangleCount, "\(name): pairing only removes diagonals")
            XCTAssertEqual(after.positions, before.positions, name)
            // A bent quad's area is measured across its own diagonal-free outline, so it moves slightly.
            XCTAssertEqual(after.area, before.area, accuracy: before.area * 2e-3, name)
            // Every new quad is one trisToQuads would make from the same triangles.
            XCTAssertEqual(after, try before.applying(PolyEdit(kind: "trisToQuads")), name)
        }
    }

    func testDefaultDecimateIsUnchangedAndTheFlagSavesOnlyWhenSet() throws {
        let sphere = try ShapeRecipe(kind: "sphere", segments: 24, edits: [PolyEdit(kind: "subdivide")]).polygons()
        let plain = try sphere.applying(decimate(0.5, quads: nil))
        XCTAssertEqual(try sphere.applying(decimate(0.5, quads: false)), plain)
        XCTAssertEqual(plain.triangleCount, sphere.triangleCount / 2)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(decimate(0.5, quads: nil)), as: UTF8.self).contains("quads"))
        XCTAssertThrowsError(try sphere.applying({ var edit = PolyEdit(kind: "bevel", amount: 0.1); edit.modifier.quads = true; return edit }()),
                             "only decimate reads quads")
    }
}
