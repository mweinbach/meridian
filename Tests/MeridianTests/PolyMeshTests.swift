import XCTest
@testable import Meridian

/// Topology invariants shared by the polygon modeling tests.
func assertManifold(_ mesh: PolyMesh, closed: Bool? = nil, euler: Int? = nil,
                    file: StaticString = #filePath, line: UInt = #line) {
    for h in mesh.corners.indices {
        let t = mesh.twins[h]
        if t >= 0 {
            XCTAssertEqual(mesh.twins[t], h, file: file, line: line)
            XCTAssertEqual(mesh.corners[t], mesh.target(h), "inconsistent winding", file: file, line: line)
            XCTAssertEqual(mesh.edges[t], mesh.edges[h], file: file, line: line)
        }
    }
    var valence = 0
    for v in 0..<mesh.vertexCount {
        XCTAssertGreaterThanOrEqual(mesh.vertexCorners[v], 0, "isolated vertex \(v)", file: file, line: line)
        valence += mesh.outgoing(v).count
    }
    XCTAssertEqual(valence, mesh.cornerCount, "bowtie vertex", file: file, line: line)
    if let closed { XCTAssertEqual(mesh.isClosed, closed, file: file, line: line) }
    if let euler { XCTAssertEqual(mesh.eulerCharacteristic, euler, file: file, line: line) }
}

/// Every rendered triangle faces the same way as its stored normals.
func assertRenderable(_ mesh: Mesh, file: StaticString = #filePath, line: UInt = #line) {
    for i in stride(from: 0, to: mesh.indices.count, by: 3) {
        let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
        let c = mesh.vertices[Int(mesh.indices[i + 2])]
        let n = cross(b.position - a.position, c.position - a.position)
        XCTAssertGreaterThan(dot(n, a.normal + b.normal + c.normal), -1e-6, file: file, line: line)
        for v in [a, b, c] { XCTAssertEqual(length(v.normal), 1, accuracy: 1e-4, file: file, line: line) }
    }
}

func renderedVolume(_ mesh: Mesh) -> Float {
    var volume: Float = 0
    for i in stride(from: 0, to: mesh.indices.count, by: 3) {
        let a = mesh.vertices[Int(mesh.indices[i])].position, b = mesh.vertices[Int(mesh.indices[i + 1])].position
        let c = mesh.vertices[Int(mesh.indices[i + 2])].position
        volume += dot(a, cross(b, c)) / 6
    }
    return volume
}

final class PolyMeshTests: XCTestCase {
    func testPrimitivesWeldIntoClosedManifoldsWithQuads() throws {
        let genus = ["torus": 0, "tube": 0]
        for kind in ["box", "roundedBox", "sphere", "cylinder", "cone", "capsule", "tube", "torus", "lathe", "extrude", "sweep"] {
            var recipe = ShapeRecipe(kind: kind, height: 2, segments: 12)
            if kind == "lathe" { recipe.profile = [V2(0, -1), V2(0.6, -0.8), V2(0.4, 0.5), V2(0, 1)] }
            if kind == "extrude" { recipe.profile = [V2(-1, -1), V2(1, -1), V2(0.2, 0), V2(1, 1), V2(-1, 1)] }
            if kind == "sweep" { recipe.spine = [V3(0, 0, 0), V3(0, 1, 0), V3(1, 2, 0)]; recipe.radius = 0.2 }
            let source = try recipe.build(), poly = try PolyMesh(source)
            assertManifold(poly, closed: true, euler: genus[kind] ?? 2)
            XCTAssertEqual(poly.volume, renderedVolume(source), accuracy: abs(renderedVolume(source)) * 1e-4, kind)
            let rendered = try poly.mesh()
            assertRenderable(rendered)
            XCTAssertEqual(renderedVolume(rendered), renderedVolume(source), accuracy: abs(renderedVolume(source)) * 1e-4, kind)
            XCTAssertLessThan(poly.faceCount, source.indices.count / 3, "\(kind) recovers quads")
        }
    }

    func testBoxRoundTripKeepsHardEdgesUVsAndQuads() throws {
        let box = Mesh.cube(), poly = try PolyMesh(box)
        XCTAssertEqual(poly.vertexCount, 8)
        XCTAssertEqual(poly.faceCount, 6)
        XCTAssertTrue((0..<6).allSatisfy { poly.face($0).count == 4 })
        XCTAssertEqual(poly.sharp.filter { $0 }.count, 12)
        let back = try poly.mesh()
        XCTAssertEqual(back.vertices.count, 24)
        XCTAssertEqual(back.indices.count, 36)
        func key(_ v: Vertex) -> String { "\(v.position) \(v.normal + V3.zero) \(v.uv)" }
        XCTAssertEqual(Set(back.vertices.map(key)), Set(box.vertices.map(key)))
    }

    func testSmoothSphereKeepsSeamWithoutHardEdges() throws {
        let sphere = try ShapeRecipe(kind: "sphere", segments: 16).build()
        let poly = try PolyMesh(sphere)
        XCTAssertFalse(poly.sharp.contains(true))
        let back = try poly.mesh()
        XCTAssertEqual(back.vertices.count, sphere.vertices.count)
        let byPosition = Dictionary(grouping: back.vertices, by: { $0.position })
        for (_, group) in byPosition { XCTAssertTrue(group.allSatisfy { dot($0.normal, group[0].normal) > 0.9999 }) }
    }

    func testValidationNamesNonManifoldInput() {
        let p = [V3(0, 0, 0), V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1), V3(1, 1, 1)]
        XCTAssertThrowsError(try PolyMesh(positions: p, faces: [[0, 1, 2], [0, 1, 3]])) {
            XCTAssertTrue("\($0)".contains("same direction"), "\($0)")
        }
        XCTAssertThrowsError(try PolyMesh(positions: p, faces: [[0, 1, 2], [1, 0, 3], [0, 1, 4]]))
        let bowtie = [V3(0, 0, 0), V3(1, 0, 0), V3(1, 1, 0), V3(-1, 0, 0), V3(-1, -1, 0)]
        XCTAssertThrowsError(try PolyMesh(positions: bowtie, faces: [[0, 1, 2], [0, 3, 4]])) {
            XCTAssertTrue("\($0)".contains("non-manifold"), "\($0)")
        }
        XCTAssertThrowsError(try PolyMesh(positions: p, faces: [[0, 1, 1]]))
        XCTAssertThrowsError(try PolyMesh(positions: p, faces: [[0, 1, 9]]))
        XCTAssertThrowsError(try PolyMesh(positions: [V3(.nan, 0, 0), V3(1, 0, 0), V3(0, 1, 0)], faces: [[0, 1, 2]]))
        XCTAssertNoThrow(try PolyMesh(positions: p, faces: [[0, 1, 2], [1, 0, 3]]))
    }

    func testNGonAdjacencyAndTriangulation() throws {
        // An L-shaped hexagon: concave, one face, six boundary edges.
        let p = [V3(0, 0, 0), V3(2, 0, 0), V3(2, 0, -1), V3(1, 0, -1), V3(1, 0, -2), V3(0, 0, -2)]
        let poly = try PolyMesh(positions: p, faces: [[0, 1, 2, 3, 4, 5]])
        assertManifold(poly, closed: false, euler: 1)
        XCTAssertEqual(poly.edgeCount, 6)
        XCTAssertEqual(poly.faceNormal(0), V3(0, 1, 0))
        XCTAssertEqual(poly.faceArea(0), 3, accuracy: 1e-6)
        XCTAssertEqual(poly.vertexEdges(3).count, 2)
        XCTAssertTrue(poly.isBoundary(vertex: 3))
        let mesh = try poly.mesh()
        XCTAssertEqual(mesh.indices.count, 12)
        var area: Float = 0
        for i in stride(from: 0, to: 12, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[i])].position, b = mesh.vertices[Int(mesh.indices[i + 1])].position
            let c = mesh.vertices[Int(mesh.indices[i + 2])].position
            let n = cross(b - a, c - a)
            XCTAssertGreaterThan(n.y, 0)
            area += length(n) / 2
        }
        XCTAssertEqual(area, 3, accuracy: 1e-5)
    }

    func testConversionIsDeterministic() throws {
        let source = try ShapeRecipe(kind: "torus", radius: 1, thickness: 0.3, segments: 24).build()
        let a = try PolyMesh(source), b = try PolyMesh(source)
        XCTAssertEqual(a, b)
        let x = try a.mesh(), y = try b.mesh()
        XCTAssertEqual(x.indices, y.indices)
        XCTAssertEqual(x.vertices.map(\.position), y.vertices.map(\.position))
        XCTAssertEqual(x.vertices.map(\.normal), y.vertices.map(\.normal))
    }

    func testSmoothingAngleAndPartsSplitNormals() throws {
        let cylinder = try PolyMesh(try ShapeRecipe(kind: "cylinder", segments: 8).build())
        let cleared = try cylinder.applying(PolyEdit(kind: "sharp", mode: "clear"))
        XCTAssertFalse(cleared.sharp.contains(true))
        XCTAssertEqual(cylinder.sharp.filter { $0 }.count, 16)
        let sphere = try PolyMesh(try ShapeRecipe(kind: "sphere", segments: 8).build())
        let rounded = try sphere.mesh(), faceted = try sphere.mesh(smoothingAngle: 0.1)
        XCTAssertGreaterThan(faceted.vertices.count, rounded.vertices.count)
        let split = try sphere.applying(PolyEdit(kind: "part", select: .faces(facing: V3(0, 1, 0), within: 1.2), part: 1))
        XCTAssertGreaterThan(split.parts.filter { $0 == 1 }.count, 0)
        XCTAssertGreaterThan(try split.mesh().vertices.count, rounded.vertices.count)
        let marked = try sphere.applying(PolyEdit(kind: "autoSmooth", angle: 0.1))
        XCTAssertEqual(try marked.mesh().vertices.count, faceted.vertices.count)
    }
}
