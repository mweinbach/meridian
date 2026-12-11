import XCTest
@testable import Meridian

final class PolygonSurfaceTests: XCTestCase {
    func testClosedQuadAvoidsSliverAndPreservesIndependentCorners() throws {
        let source = """
        v 0 0 0
        v 3 0 0
        v 1 1 0
        v 0 1 0
        vt 0 0
        vt 1 0
        """
        let mesh = try Mesh(obj: source + "\nf 1/1 2/2 3/2 4/1 -4/1")
        let corners = mesh.indices.map { mesh.vertices[Int($0)] }
        XCTAssertEqual(corners.count, 6)
        // The 1-3 diagonal yields a minimum altitude/edge of 1/3; the 2-4
        // diagonal leaves a skinny triangle with a ratio of only 1/10.
        XCTAssertEqual(corners.filter { $0.position == .zero }.count, 2)
        XCTAssertEqual(corners.filter { $0.position == V3(1, 1, 0) }.count, 2)
        XCTAssertThrowsError(try Mesh(obj: source + "\nf 1/1 2/2 3/2 4/1 1/2"))
    }

    func testUShapedOBJRetainsCollinearUVCornerAndNotchInEitherWinding() throws {
        let points = [V2(0, 0), V2(2, 0), V2(4, 0), V2(4, 4), V2(3, 4),
                      V2(3, 1), V2(1, 1), V2(1, 4), V2(0, 4)]
        let source = points.map { "v \($0.x) \($0.y) 2" }.joined(separator: "\n") + "\nvt 0.75 0.2\n"
        for sign: Float in [-1, 1] {
            let corners = sign > 0 ? "1 2/1 3 4 5 6 7 8 9" : "9 8 7 6 5 4 3 2/1 1"
            let mesh = try Mesh(obj: source + "f " + corners)
            var area: Float = 0, found = false
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
                let c = mesh.vertices[Int(mesh.indices[i + 2])]
                let signed = cross(b.position - a.position, c.position - a.position).z * 0.5
                XCTAssertGreaterThan(signed * sign, 0)
                area += signed
                let centroid = (a.position + b.position + c.position) / 3
                XCTAssertFalse(centroid.y > 1 && centroid.x > 1 && centroid.x < 3)
                for v in [a, b, c] where v.position == V3(2, 0, 2) {
                    XCTAssertEqual(v.uv, V2(0.75, 0.8))
                    found = true
                }
            }
            XCTAssertEqual(area, 10 * sign)
            XCTAssertTrue(found, "A collinear corner still carries texture data")
        }
    }
}
