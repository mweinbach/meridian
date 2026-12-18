import Foundation
import Meridian
@testable import MeridianAgent
import XCTest

final class QuadRetopologyDocTests: XCTestCase {
    /// Runs every `jsonl` block of the "Quad retopology" section and checks the numbers the page states.
    func testWorkedExampleRunsAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Remeshing.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        // The page's shell lines create the project the same way before running the script.
        XCTAssertTrue(try session.execute(Data(#"{"op":"createProject","path":"Grove","folders":{"models":"Art/Models"}}"#.utf8)).ok)
        var results: [JSON] = [], inSection = false, inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            if !inBlock, line.hasPrefix("## ") { inSection = line == "## Quad retopology"; continue }
            guard inSection, inBlock else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(results.count, 11)
        XCTAssertEqual(try results[0].at("/triangles"), .integer(107_940))
        XCTAssertEqual(try results[0].at("/shells"), .integer(1))

        let cage = results[1]
        XCTAssertEqual(try cage.at("/quads"), .integer(1444))
        XCTAssertEqual(try cage.at("/triangles"), .integer(0))
        XCTAssertEqual(try cage.at("/vertices"), .integer(1446))
        XCTAssertEqual(try cage.at("/irregularVertices"), .integer(40))
        XCTAssertEqual(try cage.at("/flippedFaces"), .integer(0))
        XCTAssertEqual(try cage.at("/angleErrorMean")?.number ?? 0, 5.8, accuracy: 0.05)
        XCTAssertEqual(try cage.at("/angleError95")?.number ?? 0, 15.9, accuracy: 0.05)
        XCTAssertEqual(try cage.at("/distance")?.number ?? 0, 0.014, accuracy: 0.0005)
        XCTAssertEqual(try cage.at("/edgeLengthMean")?.number ?? 0, 0.040, accuracy: 0.0005)
        // The two sides are exact mirrors: the bounds across the plane are negations of each other.
        XCTAssertEqual(try cage.at("/lower/0")?.number ?? 1, -(try cage.at("/upper/0")?.number ?? 0))

        let shape = results[2]
        XCTAssertEqual(try shape.at("/topology/faces"), .integer(1444))
        XCTAssertEqual(try shape.at("/topology/triangles"), .integer(2888))
        XCTAssertEqual(try shape.at("/topology/closed"), .bool(true))
        XCTAssertEqual(try shape.at("/topology/euler"), .integer(2))
        let obj = try String(contentsOf: root.appendingPathComponent("Grove/idol.obj"), encoding: .utf8)
        let faces = obj.split(separator: "\n").filter { $0.hasPrefix("f ") }
        XCTAssertEqual(faces.count, 1444)
        XCTAssertTrue(faces.allSatisfy { $0.split(separator: " ").count == 5 }, "every face of the exported cage is a quad")

        let low = results[4]
        XCTAssertEqual(try low.at("/quads"), .integer(1502))
        XCTAssertEqual(try low.at("/uv/0/charts"), .integer(40))
        XCTAssertEqual(try low.at("/uv/0/overlap")?.number ?? 1, 0)
        XCTAssertEqual(try results[5].at("/triangles"), .integer(3004))
        XCTAssertEqual(try results[5].at("/parts/0/topology/isClosed"), .bool(true))
        XCTAssertEqual(try results[5].at("/parts/0/topology/isOriented"), .bool(true))

        XCTAssertEqual(try results[7].at("/topology/faces"), .integer(294))
        XCTAssertEqual(try results[7].at("/topology/vertices"), .integer(296))
        XCTAssertEqual(try results[7].at("/applied"), .integer(1))

        // Both halves counted, and the result is still an exact mirror.
        let even = results[8]
        XCTAssertEqual(try even.at("/repairedFaces"), .integer(0))
        XCTAssertEqual(try even.at("/lower/0")?.number ?? 1, -(try even.at("/upper/0")?.number ?? 0))
        XCTAssertLessThan(try even.at("/distance")?.number ?? 1, try even.at("/edgeLengthMean")?.number ?? 0)
    }
}
