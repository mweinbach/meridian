import XCTest
@testable import Meridian

final class PolyPickingTests: XCTestCase {
    func testTrianglesCoverEveryFaceWithItsWindingAndArea() throws {
        for kind in ["box", "cylinder", "sphere", "torus", "extrude"] {
            var recipe = ShapeRecipe(kind: kind, segments: 12)
            if kind == "extrude" { recipe.profile = [V2(-1, -1), V2(1, -1), V2(0.2, 0), V2(1, 1), V2(-1, 1)] }
            let mesh = try recipe.polygons(), list = mesh.triangles()
            XCTAssertEqual(list.count, mesh.triangleCount, kind)
            XCTAssertEqual(list.vertices.count, 3 * list.count)
            var area = [Float](repeating: 0, count: mesh.faceCount)
            for i in 0..<list.count {
                let p = (0..<3).map { mesh.positions[Int(list.vertices[3 * i + $0])] }, f = Int(list.faces[i])
                let n = cross(p[1] - p[0], p[2] - p[0])
                XCTAssertGreaterThan(dot(n, mesh.faceNormal(f)), 0, "\(kind) face \(f) keeps its winding")
                XCTAssertTrue(mesh.faceVertices(f).contains(Int(list.vertices[3 * i])))
                area[f] += length(n) / 2
            }
            for f in 0..<mesh.faceCount { XCTAssertEqual(area[f], mesh.faceArea(f), accuracy: 1e-4 + mesh.faceArea(f) * 1e-3, kind) }
            XCTAssertEqual(list.faces, list.faces.sorted(), "triangles stay in face order")
        }
    }

    func testRayPicksTheNearestFaceFromEitherSideWithItsClosestElements() throws {
        let box = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons(), list = box.triangles()
        let top = try XCTUnwrap(box.pick(from: V3(0.3, 4, 0.2), along: V3(0, -1, 0), in: list))
        XCTAssertEqual(box.faceNormal(top.face).y, 1, accuracy: 1e-5)
        XCTAssertEqual(top.distance, 3.5, accuracy: 1e-5)
        XCTAssertEqual(top.point.y, 0.5, accuracy: 1e-5)
        XCTAssertEqual(box.positions[top.vertex], V3(0.5, 0.5, 0.5))
        XCTAssertEqual(box.edgeMidpoint(top.edge), V3(0.5, 0.5, 0))
        XCTAssertEqual(top.element(.face), top.face)
        XCTAssertEqual(top.element(.edge), top.edge)
        // From inside, the same face is hit through its back.
        let inside = try XCTUnwrap(box.pick(from: .zero, along: V3(0, 2, 0)))
        XCTAssertEqual(inside.face, top.face)
        XCTAssertEqual(inside.distance, 0.25, accuracy: 1e-6, "distance is in units of the direction")
        XCTAssertNil(box.pick(from: V3(2, 4, 0), along: V3(0, -1, 0), in: list))
        XCTAssertNil(box.pick(from: V3(0, 4, 0), along: V3(0, 1, 0), in: list), "nothing behind the origin")
        XCTAssertEqual(box.distance(V3(0.5, 2, 0.5), toEdge: top.edge), 1.5, accuracy: 1e-5)
    }

    func testConcavePolygonPicksOnlyInsideItsOutline() throws {
        let outline = [V3(-1, 0, 1), V3(1, 0, 1), V3(0.2, 0, 0), V3(1, 0, -1), V3(-1, 0, -1)]
        let mesh = try PolyMesh(positions: outline, faces: [[0, 1, 2, 3, 4]])
        XCTAssertEqual(mesh.triangles().count, 3)
        let solid = try XCTUnwrap(mesh.pick(from: V3(-0.5, 3, 0), along: V3(0, -1, 0)))
        XCTAssertEqual(solid.face, 0)
        XCTAssertEqual(solid.vertex, 2, "the notch corner is nearest")
        XCTAssertNil(mesh.pick(from: V3(0.8, 3, 0), along: V3(0, -1, 0)), "the notch is empty")
    }
}
