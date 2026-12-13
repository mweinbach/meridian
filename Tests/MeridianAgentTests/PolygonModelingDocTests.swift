import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/PolygonModeling.md and checks what the prose claims.
final class PolygonModelingDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/PolygonModeling.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var results: [JSON] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(results.count, 11)
        let crate = results[2]
        XCTAssertEqual(try crate.at("/topology/vertices"), .integer(96))
        XCTAssertEqual(try crate.at("/topology/edges"), .integer(224))
        XCTAssertEqual(try crate.at("/topology/faces"), .integer(130))
        for (i, euler) in [(2, 2), (5, 2), (8, 0), (9, 0)] {
            XCTAssertEqual(try results[i].at("/topology/closed"), .bool(true), "result \(i)")
            XCTAssertEqual(try results[i].at("/topology/euler"), .integer(euler), "result \(i)")
            XCTAssertEqual(try results[i].at("/topology/shells"), .integer(1), "result \(i)")
        }
        let chair = results[5]
        XCTAssertEqual(try chair.at("/selection/count"), .integer(25))
        XCTAssertEqual(try chair.at("/topology/bounds/0/1")?.number ?? 0, -0.44, accuracy: 1e-5)
        XCTAssertEqual(try chair.at("/topology/bounds/1/1")?.number ?? 0, 0.47, accuracy: 1e-5)
        XCTAssertEqual(try results[9].at("/topology/faces"), .integer(2224))
        let obj = try String(contentsOf: root.appendingPathComponent("mug.obj"), encoding: .utf8)
        XCTAssertEqual(obj.split(separator: "\n").filter { $0.hasPrefix("f ") }.count, 2224)
        // Creases hold the rim and base heights through subdivision.
        XCTAssertEqual(try results[9].at("/topology/bounds/1/1")?.number ?? 0, 0.05, accuracy: 1e-5)
        XCTAssertEqual(try results[9].at("/topology/bounds/0/1")?.number ?? 0, -0.05, accuracy: 1e-5)
    }
}
