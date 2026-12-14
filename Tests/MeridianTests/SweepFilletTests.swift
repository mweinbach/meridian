import XCTest
@testable import Meridian

/// Spine corners rounded with circular arcs.
final class SweepFilletTests: XCTestCase {
    private func build(_ json: String, file: StaticString = #filePath, line: UInt = #line) throws -> (SweepBuild, MeshRepairReport) {
        let build = try JSONDecoder().decode(SweepRecipe.self, from: Data(json.utf8)).build()
        let report = try build.mesh.topologyReport()
        XCTAssertTrue(report.isClosed && report.isOriented, file: file, line: line)
        XCTAssertEqual(report.nonManifoldEdges, 0, file: file, line: line)
        XCTAssertEqual(report.degenerateTriangles, 0, file: file, line: line)
        return (build, report)
    }

    func testACornerBecomesAnArcOfTheRadius() throws {
        let (pipe, report) = try build(#"{"profiles":[{"size":[0.1,0.1]}],"spine":[[0,0,0],[0,0,2],[2,0,2]],"fillet":0.5}"#)
        // Two straight legs of 1.5 m and a quarter circle of 0.5 m radius.
        let length = 3 + Double.pi / 4
        XCTAssertEqual(Double(pipe.length), length, accuracy: 2e-3)
        XCTAssertEqual(report.volume, 0.01 * length, accuracy: 0.01 * length * 0.01)
        XCTAssertEqual(pipe.rings, 3 + 8, "eight arc steps of 11.25 degrees, plus the two ends")
        // Every vertex on the bend lies 0.45 to 0.55 m from the arc's centre, within the square's half-diagonal.
        let bend = pipe.mesh.vertices.filter { $0.position.x < 0.45 && $0.position.z > 1.55 }
        XCTAssertGreaterThan(bend.count, 16)
        for v in bend {
            let dx = v.position.x - 0.5, dz = v.position.z - 1.5, d = (dx * dx + dz * dz).squareRoot()
            XCTAssertTrue((0.5 - 0.0708)...(0.5 + 0.0708) ~= d, "\(v.position)")
        }
    }

    func testAFilletShrinksToFitShortSpansAndClosesALoop() throws {
        let (tight, _) = try build(#"{"profiles":[{"sides":12,"radius":0.05}],"spine":[[0,0,0],[0,0,1],[1,0,1]],"fillet":10}"#)
        // The reach is held to half of each 1 m leg, so the radius is 0.5.
        XCTAssertEqual(Double(tight.length), 1 + Double.pi / 4, accuracy: 2e-3)
        let (loop, report) = try build(#"{"profiles":[{"sides":12,"radius":0.05}],"spine":[[0,0,0],[2,0,0],[2,0,2],[0,0,2],[0,0,0]],"fillet":0.4}"#)
        XCTAssertTrue(loop.closed)
        XCTAssertEqual(report.shells, 1)
        XCTAssertEqual(Double(loop.length), 8 - 8 * 0.4 + 2 * Double.pi * 0.4, accuracy: 5e-3)
    }

    func testFilletRefusesSmoothAndNonsense() throws {
        for json in [#"{"profiles":[{"size":[0.1,0.1]}],"spine":[[0,0,0],[0,0,2],[2,0,2]],"fillet":0.5,"smooth":4}"#,
                     #"{"profiles":[{"size":[0.1,0.1]}],"spine":[[0,0,0],[0,0,2],[2,0,2]],"fillet":-1}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(SweepRecipe.self, from: Data(json.utf8)).build(), json)
        }
    }
}
