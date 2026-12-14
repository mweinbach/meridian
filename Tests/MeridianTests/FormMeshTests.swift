import XCTest
@testable import Meridian

/// Shared by the form tests: recipes are written as the JSON a script sends.
enum FormTesting {
    static func recipe(_ json: String) throws -> FormRecipe {
        try JSONDecoder().decode(FormRecipe.self, from: Data(json.utf8))
    }

    static func whole(_ build: FormBuild) throws -> Mesh {
        build.parts.count == 1 ? build.parts[0].mesh : try Mesh.merged(build.parts.map(\.mesh))
    }

    /// Build, and require what every form promises: closed, wound outward, manifold, no slivers of nothing.
    static func solid(_ json: String, threads: Int = 4, file: StaticString = #filePath, line: UInt = #line) throws -> (FormBuild, MeshRepairReport) {
        let build = try recipe(json).build(threads: threads)
        let report = try whole(build).topologyReport()
        XCTAssertTrue(report.isClosed, "open: \(report.boundaryEdges) boundary edges", file: file, line: line)
        XCTAssertTrue(report.isOriented, "\(report.misorientedEdges) misoriented edges", file: file, line: line)
        XCTAssertEqual(report.nonManifoldEdges, 0, file: file, line: line)
        XCTAssertEqual(report.nonManifoldVertices, 0, file: file, line: line)
        XCTAssertEqual(report.degenerateTriangles, 0, file: file, line: line)
        XCTAssertEqual(report.duplicateTriangles, 0, file: file, line: line)
        XCTAssertGreaterThan(report.volume, 0, file: file, line: line)
        return (build, report)
    }
}

final class FormMeshTests: XCTestCase {
    func testASphereIsClosedOutwardAndTheRightSize() throws {
        let (build, report) = try FormTesting.solid(#"{"form":{"kind":"sphere","radius":0.5},"resolution":48}"#)
        XCTAssertEqual(report.shells, 1)
        XCTAssertEqual(report.eulerCharacteristic, 2)
        XCTAssertEqual(report.volume, 4 / 3 * .pi * 0.125, accuracy: 0.004)
        for vertex in build.parts[0].mesh.vertices {
            XCTAssertEqual(length(vertex.position), 0.5, accuracy: 0.002)
            XCTAssertGreaterThan(dot(vertex.normal, normalized(vertex.position)), 0.999)
        }
    }

    func testABoxKeepsItsEdgesAndCorners() throws {
        let (build, report) = try FormTesting.solid(#"{"form":{"kind":"box","size":[1,0.6,0.8]},"detail":0.043}"#)
        XCTAssertEqual(report.volume, 0.48, accuracy: 0.0005)
        let mesh = build.parts[0].mesh, half = V3(0.5, 0.3, 0.4)
        var corners = 0
        for vertex in mesh.vertices {
            let q = abs(vertex.position) - half
            XCTAssertEqual(max(q.x, q.y, q.z), 0, accuracy: 1e-4, "vertex off the box")
            if length(q) < 1e-4 { corners += 1 }
            // Every normal is one face's, never an average across an edge.
            let n = abs(vertex.normal)
            XCTAssertEqual(max(n.x, n.y, n.z), 1, accuracy: 1e-4)
        }
        XCTAssertEqual(corners, 8 * 3, "each corner once for each face that meets there")
    }

    func testTheSameRecipeGivesTheSameMeshForAnyThreadCount() throws {
        let json = #"""
        {"form":{"kind":"displace","amplitude":0.04,"frequency":5,"seed":7,"children":[
          {"kind":"union","blend":0.08,"children":[
            {"kind":"sphere","radius":0.4},
            {"kind":"box","size":[0.5,0.2,0.9],"position":[0.3,0.1,0],"yaw":0.4},
            {"kind":"torus","radius":0.45,"tubeRadius":0.07,"pitch":0.6}]}]},"resolution":72}
        """#
        let one = try FormTesting.recipe(json).build(threads: 1), many = try FormTesting.recipe(json).build(threads: 7)
        let a = one.parts[0].mesh, b = many.parts[0].mesh
        XCTAssertEqual(a.indices, b.indices)
        XCTAssertEqual(a.vertices.count, b.vertices.count)
        XCTAssertTrue(zip(a.vertices, b.vertices).allSatisfy { $0.position == $1.position && $0.normal == $1.normal })
        _ = try FormTesting.solid(json)
    }
}
