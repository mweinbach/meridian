import XCTest
@testable import Meridian

final class ModelingTests: XCTestCase {
    private struct Edge: Hashable {
        let a, b: V3
    }

    /// A split UV chart or sharp rim must not open cracks in the actual surface.
    @discardableResult
    private func verifySolid(_ mesh: Mesh, file: StaticString = #filePath, line: UInt = #line) -> Float {
        var edges: [Edge: Int] = [:]
        var volume: Float = 0
        for vertex in mesh.vertices {
            XCTAssertEqual(length(vertex.normal), 1, accuracy: 1e-5, file: file, line: line)
            XCTAssertTrue((0...1).contains(vertex.uv.x) && (0...1).contains(vertex.uv.y), file: file, line: line)
        }
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[i])]
            let b = mesh.vertices[Int(mesh.indices[i + 1])]
            let c = mesh.vertices[Int(mesh.indices[i + 2])]
            let crossProduct = cross(b.position - a.position, c.position - a.position)
            XCTAssertGreaterThan(dot(crossProduct, a.normal + b.normal + c.normal), 0, file: file, line: line)
            volume += dot(crossProduct, a.position) / 6
            edges[Edge(a: a.position, b: b.position), default: 0] += 1
            edges[Edge(a: b.position, b: c.position), default: 0] += 1
            edges[Edge(a: c.position, b: a.position), default: 0] += 1
        }
        for (edge, count) in edges {
            XCTAssertEqual(count, 1, file: file, line: line)
            XCTAssertEqual(edges[Edge(a: edge.b, b: edge.a)], 1, file: file, line: line)
        }
        XCTAssertGreaterThan(volume, 0, file: file, line: line)
        return volume
    }

    func testPrimitiveWindingAndWatertightUVSeams() throws {
        for kind in ["box", "roundedBox", "sphere", "cylinder", "cone", "capsule", "tube", "torus"] {
            let solid = try ShapeRecipe(kind: kind, height: 2, segments: 13).build()
            verifySolid(solid)
            if ["torus", "capsule", "sphere"].contains(kind) {
                let start = solid.vertices.filter { $0.uv.x == 0 }.map(\.position)
                let end = solid.vertices.filter { $0.uv.x == 1 }.map(\.position)
                XCTAssertFalse(start.isEmpty)
                XCTAssertEqual(start, end)
            }
        }
        let capsule = try ShapeRecipe(kind: "capsule", radius: 2, height: 7).build()
        XCTAssertEqual(capsule.vertices.map(\.position.y).max(), 3.5)
        XCTAssertEqual(capsule.vertices.map(\.position.y).min(), -3.5)
        verifySolid(try ShapeRecipe(kind: "capsule", segments: 3).build())
    }

    func testPlaneFacesUpAndSpansDimensions() throws {
        let plane = try ShapeRecipe(kind: "plane", radius: 2, height: 3, segments: 7).build()
        for vertex in plane.vertices {
            XCTAssertEqual(vertex.position.x, vertex.uv.x * 4 - 2, accuracy: 1e-6)
            XCTAssertEqual(vertex.position.z, vertex.uv.y * 3 - 1.5, accuracy: 1e-6)
            XCTAssertEqual(vertex.normal, V3(0, 1, 0))
        }
        var area: Float = 0
        for i in stride(from: 0, to: plane.indices.count, by: 3) {
            let p = plane.indices[i..<(i + 3)].map { plane.vertices[Int($0)].position }
            let face = cross(p[1] - p[0], p[2] - p[0])
            XCTAssertGreaterThan(face.y, 0)
            area += face.y / 2
        }
        XCTAssertEqual(area, 12, accuracy: 1e-4)
    }

    func testConcaveExtrusionAcceptsEitherWindingAndClosedContour() throws {
        let outline = [V2(0, 0), V2(4, 0), V2(4, 1), V2(1, 1), V2(1, 3), V2(0, 3)]
        for points in [outline, Array(outline.reversed()) + [outline.last!]] {
            let mesh = try ShapeRecipe(kind: "extrude", height: 3, profile: points).build()
            XCTAssertEqual(verifySolid(mesh), 18, accuracy: 1e-4)
            XCTAssertTrue(mesh.vertices.allSatisfy { abs($0.position.y) == 1.5 })
            let corner = mesh.vertices.filter { $0.position == V3(1, 1.5, 1) }
            XCTAssertEqual(Set(corner.map(\.normal)), [V3(0, 1, 0), V3(1, 0, 0), V3(0, 0, 1)])
        }
    }

    func testLatheIncludesAxisPoleShoulderAndFlatEndCap() throws {
        let profile = [V2(0, -1), V2(2, -1), V2(2, 1), V2(1, 1), V2(1, 2)]
        let mesh = try ShapeRecipe(kind: "lathe", segments: 9, profile: profile).build()
        let unitArea = 4.5 * sinf(2 * .pi / 9)
        XCTAssertEqual(verifySolid(mesh), 9 * unitArea, accuracy: 1e-4)
        let shoulder = mesh.vertices.filter { $0.position == V3(0, 1, -2) }
        XCTAssertEqual(Set(shoulder.map(\.normal)), [V3(0, 0, -1), V3(0, 1, 0)])
    }

    func testRejectsInvalidContoursAndDimensions() {
        for recipe in [
            ShapeRecipe(kind: "unknown"), ShapeRecipe(kind: "box", radius: .nan),
            ShapeRecipe(kind: "plane", segments: .max), ShapeRecipe(kind: "sphere", segments: 2),
            ShapeRecipe(kind: "capsule", height: 0.8), ShapeRecipe(kind: "torus", thickness: 0.5),
            ShapeRecipe(kind: "tube", thickness: 1), ShapeRecipe(kind: "roundedBox", height: 0.15),
            ShapeRecipe(kind: "extrude", profile: [V2(0, 0), V2(0, 1), V2(1, 1), V2(-2, 0)]),
            ShapeRecipe(kind: "extrude", profile: [.zero, V2(1, 0), V2(1, 0), V2(0, 1)]),
            ShapeRecipe(kind: "lathe", profile: [V2(-1, 0), V2(1, 2)]),
            ShapeRecipe(kind: "lathe", profile: [V2(1, 0), V2(0, 1), V2(1, 2)]),
            ShapeRecipe(kind: "lathe", profile: [V2(2, 0), V2(1, -1), V2(1, 2)])
        ] {
            XCTAssertThrowsError(try recipe.build(), recipe.kind)
        }
    }

    func testMirroringAndNonuniformScalePreserveFaceNormals() throws {
        let cone = try ShapeRecipe(kind: "cone", segments: 7).build().recalculatingNormals(.flat)
        let before = verifySolid(cone)
        let mirrored = try cone.transformed(translation: V3(2, 1, 4), scale: V3(-3, 2, 0.5),
                                            yaw: 0.2, pitch: -0.7, roll: 0.1)
        XCTAssertEqual(verifySolid(mirrored), 3 * before, accuracy: 1e-4)
        let recalculated = try mirrored.recalculatingNormals(.flat)
        for i in mirrored.indices.indices {
            let original = mirrored.vertices[Int(mirrored.indices[i])]
            XCTAssertLessThan(length(original.normal - recalculated.vertices[i].normal), 1e-5)
        }
        XCTAssertThrowsError(try cone.transformed(scale: V3(1, 0, 1)))
    }

    func testNormalModesSubdivisionAndMergePreserveCharts() throws {
        let cube = Mesh.cube()
        let hard = try cube.recalculatingNormals(.perVertex)
        let smooth = try cube.recalculatingNormals(.smooth)
        for i in cube.vertices.indices {
            XCTAssertEqual(hard.vertices[i].normal, cube.vertices[i].normal)
            XCTAssertLessThan(length(smooth.vertices[i].normal - normalized(cube.vertices[i].position)), 1e-6)
            XCTAssertEqual(smooth.vertices[i].uv, cube.vertices[i].uv)
        }
        let split = try cube.subdivided()
        let center = split.vertices.filter { $0.position == V3(0, 0, 0.5) }
        XCTAssertEqual(center.map(\.uv), [V2(0.5, 0.5)])
        XCTAssertEqual(verifySolid(split), 1, accuracy: 1e-5)
        let parts = try Mesh.merged([split, cube.transformed(translation: V3(2, 0, 0))])
        XCTAssertEqual(verifySolid(parts), 2, accuracy: 1e-5)
        XCTAssertThrowsError(try parts.subdivided(levels: .max))
    }

    func testOBJExportRoundTripsSeamsNormalsAndWinding() throws {
        let recipe = try JSONDecoder().decode(ShapeRecipe.self, from: Data(#"{"kind":"tube","segments":7}"#.utf8))
        let original = try recipe.build()
        let imported = try Mesh(obj: original.exportOBJ())
        XCTAssertEqual(verifySolid(imported), verifySolid(original), accuracy: 1e-5)
        XCTAssertEqual(imported.indices.count, original.indices.count)
        for (i, j) in zip(original.indices, imported.indices) {
            let a = original.vertices[Int(i)], b = imported.vertices[Int(j)]
            XCTAssertEqual(a.position, b.position)
            XCTAssertLessThan(length(a.normal - b.normal), 1e-6)
            XCTAssertEqual(a.uv.x, b.uv.x)
            XCTAssertEqual(a.uv.y, b.uv.y, accuracy: 1e-6)
        }
    }
}
