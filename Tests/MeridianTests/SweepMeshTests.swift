import XCTest
@testable import Meridian

final class SweepMeshTests: XCTestCase {
    private func recipe(_ json: String) throws -> SweepRecipe {
        try JSONDecoder().decode(SweepRecipe.self, from: Data(json.utf8))
    }

    /// Build, and require a closed, outward, manifold solid.
    private func solid(_ json: String, file: StaticString = #filePath, line: UInt = #line) throws -> (SweepBuild, MeshRepairReport) {
        let build = try recipe(json).build()
        let report = try build.mesh.topologyReport()
        XCTAssertTrue(report.isClosed, "open: \(report.boundaryEdges) boundary edges", file: file, line: line)
        XCTAssertTrue(report.isOriented, "\(report.misorientedEdges) misoriented edges", file: file, line: line)
        XCTAssertEqual(report.nonManifoldEdges, 0, file: file, line: line)
        XCTAssertEqual(report.nonManifoldVertices, 0, file: file, line: line)
        XCTAssertEqual(report.degenerateTriangles, 0, file: file, line: line)
        XCTAssertGreaterThan(report.volume, 0, file: file, line: line)
        return (build, report)
    }

    func testAStraightSweepIsThePrismOfItsProfile() throws {
        let (build, report) = try solid(#"{"profiles":[{"size":[0.4,0.2]}],"spine":[[0,0,0],[0,0,2]]}"#)
        XCTAssertEqual(report.volume, 0.4 * 0.2 * 2, accuracy: 1e-5)
        XCTAssertEqual(report.shells, 1)
        XCTAssertEqual(report.eulerCharacteristic, 2)
        XCTAssertEqual(build.mesh.indices.count / 3, 2 * 4 + 2 * 2)
        XCTAssertEqual(build.length, 2, accuracy: 1e-6)
        for vertex in build.mesh.vertices {
            // x of the profile lies to the side and y up; every normal belongs to one face.
            XCTAssertEqual(abs(vertex.position.x), 0.2, accuracy: 1e-6)
            XCTAssertEqual(abs(vertex.position.y), 0.1, accuracy: 1e-6)
            let n = abs(vertex.normal)
            XCTAssertEqual(max(n.x, n.y, n.z), 1, accuracy: 1e-5)
        }
    }

    func testACornerIsMitredSoTheSectionKeepsItsSize() throws {
        let (build, report) = try solid(#"{"profiles":[{"size":[0.2,0.2]}],"spine":[[0,0,0],[0,0,1],[1,0,1]]}"#)
        // Two unit legs of a 0.2 square: the mitre neither pinches nor swells the corner.
        XCTAssertEqual(report.volume, 0.04 * 2, accuracy: 1e-5)
        let upper = build.mesh.vertices.map(\.position).reduce(V3(repeating: -.infinity)) { pointwiseMax($0, $1) }
        XCTAssertEqual(upper.z, 1.1, accuracy: 1e-5)
        XCTAssertEqual(upper.y, 0.1, accuracy: 1e-5)
    }

    func testTwistScaleSmoothingAndLoftsStaySolid() throws {
        let cases = [
            #"{"profiles":[{"sides":5,"radius":0.3}],"spine":[[0,0,0],[0,1,0],[0.5,2,0.2]],"twist":3,"scales":[1,0.4],"smooth":6}"#,
            #"{"profiles":[{"size":[0.4,0.4]},{"sides":4,"radius":0.1,"angle":-0.7853982},{"size":[0.5,0.2]}],"spine":[[0,0,0],[0,0,1],[0.3,0.4,2]],"smooth":4,"at":[0,0.3,1]}"#,
            #"{"profiles":[[[0.2,-0.1],[0.2,0.1],[0,0.05],[-0.2,0.1],[-0.2,-0.1]]],"spine":[[0,0,0],[1,0,0],[1,1,0],[0,1,1]],"scales":[1,1.5,0.5,1],"smooth":3,"up":[0,0,1]}"#,
            #"{"profiles":[{"size":[0.3,0.1],"round":0.03}],"spine":[[0,0,0],[2,0,0]],"twist":6.2831853,"smooth":40,"caps":true}"#,
        ]
        for json in cases {
            let (_, report) = try solid(json)
            XCTAssertEqual(report.shells, 1, json)
            XCTAssertEqual(report.eulerCharacteristic, 2, json)
        }
    }

    func testAClosedSpineMakesARingWithoutCaps() throws {
        let (build, report) = try solid(#"{"profiles":[{"sides":16,"radius":0.1}],"spine":[[1,0,0],[0,0,1],[-1,0,0],[0,0.4,-1],[1,0,0]],"smooth":12}"#)
        XCTAssertTrue(build.closed)
        XCTAssertFalse(build.capped)
        XCTAssertEqual(report.eulerCharacteristic, 0)
        XCTAssertEqual(report.shells, 1)
        // A round tube: volume is the section's area times the path's length.
        let solid = Double(0.5 * 16 * 0.01 * sinf(2 * .pi / 16) * build.length)
        XCTAssertEqual(Double(report.volume), solid, accuracy: solid * 0.03)
        // The seam is invisible: both copies of each seam vertex share a normal.
        let vertices = build.mesh.vertices, width = vertices.count / build.rings
        for j in 0..<width {
            XCTAssertLessThan(length(vertices[j].position - vertices[vertices.count - width + j].position), 1e-5)
            XCTAssertGreaterThan(dot(vertices[j].normal, vertices[vertices.count - width + j].normal), 0.9999)
        }
    }

    func testASmoothProfileShadesSmoothAndOpenEndsMayBeLeftOpen() throws {
        let build = try recipe(#"{"profiles":[{"sides":32,"radius":0.5}],"spine":[[0,0,0],[0,2,0]],"caps":false}"#).build()
        XCTAssertFalse(build.capped)
        XCTAssertEqual(try build.mesh.topologyReport().boundaryLoops, 2)
        for vertex in build.mesh.vertices {
            let radial = normalized(V3(vertex.position.x, 0, vertex.position.z))
            XCTAssertGreaterThan(dot(vertex.normal, radial), 0.9999)
        }
    }

    func testRefusesWhatItCannotBuild() throws {
        func refused(_ json: String, _ words: String, line: UInt = #line) {
            XCTAssertThrowsError(try recipe(json).build(), line: line) {
                XCTAssertTrue("\($0)".contains(words), "\($0)", line: line)
            }
        }
        refused(#"{"profiles":[{"sides":4},{"sides":5}],"spine":[[0,0,0],[0,0,1]]}"#, "same number")
        refused(#"{"profiles":[[[0,0],[1,1],[1,0],[0,1]]],"spine":[[0,0,0],[0,0,1]]}"#, "not a simple outline")
        refused(#"{"profiles":[{"sides":4}],"spine":[[0,0,0],[0,0,1],[0,0,0.2]]}"#, "turns back")
        refused(#"{"profiles":[{"sides":4}],"spine":[[0,0,0],[0,1,0]],"up":[0,2,0]}"#, "up must not")
        refused(#"{"profiles":[{"sides":4}],"spine":[[1,0,0],[0,0,1],[-1,0,0],[1,0,0]],"twist":1}"#, "whole turns")
        refused(#"{"profiles":[{"sides":4,"size":[1,1]}],"spine":[[0,0,0],[0,0,1]]}"#, "either size or sides")
        refused(#"{"profiles":[{"sides":4,"radios":1}],"spine":[[0,0,0],[0,0,1]]}"#, "Unknown profile field")
    }
}
