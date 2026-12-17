import XCTest
@testable import Meridian

final class PolySubdivisionTests: XCTestCase {
    private let cube = try! PolyMesh(Mesh.cube())

    func testCubeLevelOneMatchesCatmullClark() throws {
        let smooth = try cube.subdivided(levels: 1)
        assertManifold(smooth, closed: true, euler: 2)
        XCTAssertEqual(smooth.faceCount, 24)
        XCTAssertEqual(smooth.vertexCount, 26)
        // Original corners move to (Q + 2R + (n - 3)S) / n with n = 3: 5/9 of the way out.
        XCTAssertTrue(smooth.positions.contains { length($0 - V3(repeating: 5 / 18)) < 1e-6 })
        // Edge points average the two ends with the two face points.
        XCTAssertTrue(smooth.positions.contains { length($0 - V3(0.375, 0.375, 0)) < 1e-6 })
        let twice = try cube.subdivided(levels: 2)
        XCTAssertEqual(twice.faceCount, 96)
        XCTAssertLessThan(twice.volume, smooth.volume)
        assertRenderable(try twice.mesh())
    }

    func testCreasesBoundariesAndCorners() throws {
        let creased = try cube.applying(PolyEdit(kind: "crease", select: .all(.edge), amount: 1)).subdivided(levels: 2)
        XCTAssertEqual(creased.volume, 1, accuracy: 1e-5, "fully creased cube keeps its shape")
        let soft = try cube.applying(PolyEdit(kind: "crease", select: .all(.edge), amount: 0.15)).subdivided(levels: 2)
        let smooth = try cube.subdivided(levels: 2)
        XCTAssertGreaterThan(soft.volume, smooth.volume)
        XCTAssertLessThan(soft.volume, 1)
        let plane = try PolyMesh(try ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4).build())
        let flat = try plane.subdivided(levels: 2)
        assertManifold(flat, closed: false, euler: 1)
        XCTAssertEqual(flat.bounds.low, plane.bounds.low, "corners of single faces stay put")
        XCTAssertEqual(flat.bounds.high, plane.bounds.high)
        XCTAssertEqual(flat.area, plane.area, accuracy: 1e-4)
        XCTAssertTrue(flat.positions.allSatisfy { abs($0.y) < 1e-6 })
    }

    func testUVsAndPartsSurvive() throws {
        let parted = try cube.applying(PolyEdit(kind: "part", select: .faces(facing: V3(0, 1, 0)), part: 2))
        let smooth = try parted.subdivided(levels: 1)
        XCTAssertEqual(smooth.parts.filter { $0 == 2 }.count, 4)
        XCTAssertTrue(smooth.uvs.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.x >= -1e-5 && $0.x <= 1 + 1e-5 })
        let before = Set(cube.uvs.map { [$0.x, $0.y] }), after = Set(smooth.uvs.map { [$0.x, $0.y] })
        XCTAssertTrue(before.isSubset(of: after), "chart corners keep their texture coordinates")
        XCTAssertEqual(try cube.subdivided(levels: 2), try cube.subdivided(levels: 2))
        XCTAssertEqual(try cube.subdivided(levels: 0), cube)
        XCTAssertThrowsError(try cube.subdivided(levels: -1))
        XCTAssertThrowsError(try cube.subdivided(levels: 7))
    }
}
