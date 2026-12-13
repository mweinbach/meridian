import XCTest
@testable import Meridian

final class PolyModifierBooleanTests: XCTestCase {
    private func cube(_ size: Float = 1) throws -> PolyMesh {
        try ShapeRecipe(kind: "box", radius: size / 2, height: size).polygons()
    }

    private func cut(_ mode: String, offset: V3, scale: V3? = nil, merge: Bool? = nil, part: Int? = nil) -> PolyEdit {
        var edit = PolyEdit(kind: "boolean", offset: offset, scale: scale, mode: mode, part: part)
        edit.modifier.operand = "cutter"
        edit.modifier.merge = merge
        return edit
    }

    func testCubeCutByCubeYieldsCleanPolygons() throws {
        let inputs = PolyModifierInputs(operands: ["cutter": try cube()])
        // A corner notch: the cutter overlaps one corner by half a unit on every axis.
        let notched = try cube().applying(cut("difference", offset: V3(0.5, 0.5, 0.5)), inputs: inputs)
        assertManifold(notched, closed: true, euler: 2)
        XCTAssertEqual(notched.volume, 1 - 0.125, accuracy: 1e-5)
        // Three L-shaped hexagons, three untouched squares and three inner squares.
        XCTAssertEqual(notched.faceCount, 9)
        XCTAssertEqual(notched.vertexCount, 14)
        XCTAssertEqual(notched.faceStart.indices.dropLast().map { notched.face($0).count }.sorted(), [4, 4, 4, 4, 4, 4, 6, 6, 6])
        // A slot through the middle: the top and bottom become two rectangles each, no stray points.
        let slot = try cube().applying(cut("difference", offset: .zero, scale: V3(0.4, 2, 0.4)), inputs: inputs)
        assertManifold(slot, closed: true, euler: 0)
        XCTAssertEqual(slot.volume, 1 - 0.16, accuracy: 1e-5)
        XCTAssertEqual(slot.vertexCount, 16)
        XCTAssertTrue((0..<slot.faceCount).allSatisfy { slot.face($0).count >= 4 }, "no triangles left on flat faces")
        let raw = try cube().applying(cut("difference", offset: V3(0.5, 0.5, 0.5), merge: false), inputs: inputs)
        XCTAssertGreaterThan(raw.faceCount, notched.faceCount)
        XCTAssertEqual(raw.volume, notched.volume, accuracy: 1e-6)
    }

    func testUnionIntersectionPartsAndSharpCut() throws {
        let inputs = PolyModifierInputs(operands: ["cutter": try cube()])
        let joined = try cube().applying(cut("union", offset: V3(0.5, 0.5, 0.5), part: 3), inputs: inputs)
        assertManifold(joined, closed: true, euler: 2)
        XCTAssertEqual(joined.volume, 2 - 0.125, accuracy: 1e-5)
        XCTAssertEqual(Set(joined.parts), [0, 3])
        let common = try cube().applying(cut("intersection", offset: V3(0.5, 0.5, 0.5)), inputs: inputs)
        XCTAssertEqual(common.volume, 0.125, accuracy: 1e-6)
        XCTAssertEqual(common.faceCount, 6)
        // Every edge of a box result is a crease of the solid, so all stay sharp.
        XCTAssertTrue(common.sharp.allSatisfy { $0 })
        XCTAssertThrowsError(try cube().applying(cut("intersection", offset: V3(5, 0, 0)), inputs: inputs)) { error in
            XCTAssertTrue("\(error)".contains("do not overlap"), "\(error)")
        }
        XCTAssertThrowsError(try cube().applying(cut("difference", offset: .zero)))
    }
}
