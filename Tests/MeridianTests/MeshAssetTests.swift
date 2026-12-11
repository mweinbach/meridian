import XCTest
@testable import Meridian

final class MeshAssetTests: XCTestCase {
    private func triangles(_ mesh: Mesh, _ check: (Vertex, Vertex, Vertex) -> Void) {
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            check(mesh.vertices[Int(mesh.indices[i])], mesh.vertices[Int(mesh.indices[i + 1])],
                  mesh.vertices[Int(mesh.indices[i + 2])])
        }
    }

    func testCubeHasOutwardHardFacesAndUprightTextures() {
        let cube = Mesh.cube()
        XCTAssertEqual(cube.radius, Float(0.75).squareRoot(), accuracy: 1e-6)
        var faces: [V3: Float] = [:]
        triangles(cube) { a, b, c in
            let area = cross(b.position - a.position, c.position - a.position) * 0.5
            XCTAssertEqual(a.normal, b.normal)
            XCTAssertEqual(b.normal, c.normal)
            XCTAssertEqual(dot(a.normal, a.position), 0.5)
            faces[a.normal, default: 0] += dot(area, a.normal)
            if a.normal.y == 0 {
                for vertex in [a, b, c] {
                    XCTAssertEqual(vertex.uv.y, 0.5 - vertex.position.y)
                }
            }
        }
        XCTAssertEqual(faces.count, 6)
        for area in faces.values { XCTAssertEqual(area, 1) }
    }

    func testSphereSeamAndPolesHaveNoInvertedOrCollapsedTriangles() {
        for segments in [Int.min, 7, 32] {
            let sphere = Mesh.sphere(segments: segments)
            XCTAssertEqual(sphere.radius, 1, accuracy: 1e-6)
            let seam = sphere.vertices.filter { $0.uv.x == 0 }.map(\.position)
            XCTAssertFalse(seam.isEmpty)
            XCTAssertEqual(seam, sphere.vertices.filter { $0.uv.x == 1 }.map(\.position))
            for vertex in sphere.vertices {
                XCTAssertEqual(length(vertex.position), 1, accuracy: 1e-6)
                XCTAssertEqual(vertex.normal, vertex.position)
                if abs(vertex.position.y) == 1 {
                    XCTAssertEqual(vertex.uv.y, vertex.position.y > 0 ? 0 : 1)
                }
            }
            triangles(sphere) { a, b, c in
                let area = cross(b.position - a.position, c.position - a.position)
                XCTAssertGreaterThan(dot(area, a.normal), 0)
                let u = [a.uv.x, b.uv.x, c.uv.x]
                XCTAssertLessThanOrEqual(u.max()! - u.min()!, 0.5)
            }
        }
    }

    func testIndependentRelativeIndicesUVAndAuthoredNormals() throws {
        let obj = """
        v 50 50 50
        v 0 0 0
        v 3 0 0
        v 3 4 0
        v 0 4 0
        vt 0.25 0.125
        vt 0.75 0.375
        vn 0 0 -9
        vn 0 1 0
        f -4/-2/-2 -3/-1/-2 \\
          -2//-2 # normal without UV
        f 2/2/2 4//1 5/1/1
        """
        let mesh = try Mesh(obj: obj.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(mesh.radius, 5, "Unreferenced positions must not enlarge the bounds")
        let corners = mesh.indices.map { mesh.vertices[Int($0)] }
        XCTAssertEqual(corners[0].position, .zero)
        XCTAssertEqual(corners[0].uv, V2(0.25, 0.875))
        XCTAssertEqual(corners[0].normal, V3(0, 0, -1))
        XCTAssertEqual(corners[2].uv, .zero)
        XCTAssertEqual(corners[3].position, .zero)
        XCTAssertEqual(corners[3].uv, V2(0.75, 0.625))
        XCTAssertEqual(corners[3].normal, V3(0, 1, 0))
        XCTAssertEqual(mesh.indices[2], mesh.indices[4])
    }

    func testSmoothingCrossesUVSeamsButNotGroupBoundaries() throws {
        let mesh = try Mesh(obj: """
        v 0 0 0
        v 2 0 0
        v 0 1 0
        v 0 0 3
        vt 0 0
        vt 1 0
        s on
        f 1/1 2 3
        s 1
        f 1/2 4 2
        s 2
        f 1/1 2 3
        s off
        f 1/1 4 2
        f 1/1 2 3
        """)
        let corners = mesh.indices.map { mesh.vertices[Int($0)] }
        let expected = normalized(V3(0, 3, 1))
        for i in [0, 1, 3, 5] {
            XCTAssertLessThan(length(corners[i].normal - expected), 1e-6)
        }
        XCTAssertNotEqual(corners[0].uv, corners[3].uv)
        XCTAssertEqual(corners[6].normal, V3(0, 0, 1))
        XCTAssertEqual(corners[9].normal, V3(0, 1, 0))
        XCTAssertEqual(corners[12].normal, V3(0, 0, 1))
    }

    func testConcavePolygonPreservesSignedAreaAndWindingOnVerticalPlane() throws {
        let positions = """
        v 8 0 0
        v 8 4 0
        v 8 4 4
        v 8 2 1
        v 8 0 4
        """
        for (face, direction) in [("1 2 3 4 5", Float(1)), ("5 4 3 2 1", Float(-1))] {
            let mesh = try Mesh(obj: positions + "\nf " + face)
            var total: Float = 0
            triangles(mesh) { a, b, c in
                let area = cross(b.position - a.position, c.position - a.position).x * 0.5
                XCTAssertGreaterThan(area * direction, 0)
                XCTAssertEqual(a.normal, V3(direction, 0, 0))
                total += area
            }
            XCTAssertEqual(total, 10 * direction)
        }
    }

    func testMalformedGeometryThrowsWithSourceLine() {
        let positions = "v 0 0 0\nv 3 0 0\nv 0 3 0\nv 1 2.5 0\n"
        for record in ["f 1 2", "f 0 2 3", "f 1 2 -5", "f 1 2 \(Int.min)", "f 1 2 5",
                       "f 1/1 2 3", "f 1//1 2 3", "f 1/ 2 3", "f 1// 2 3", "f 1 2 1",
                       "f 1 2 3 4", "s -1", "v nan 0 0", "vn 0 0 0", "vt 0 inf"] {
            XCTAssertThrowsError(try Mesh(obj: positions + record), record) { error in
                XCTAssertEqual((error as? OBJError)?.line, 5, record)
            }
        }
        XCTAssertThrowsError(try Mesh(obj: "# no geometry"))
    }
}
