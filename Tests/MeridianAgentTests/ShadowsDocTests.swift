import Foundation
import XCTest
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Shadows.md and checks the output files and parity.
final class ShadowsDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Shadows.md"), encoding: .utf8)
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
        XCTAssertEqual(results.count, 16)
        let s1 = try Data(contentsOf: root.appendingPathComponent("shadow-s1.png"))
        let s64 = try Data(contentsOf: root.appendingPathComponent("shadow-s64.png"))
        let explicit = try Data(contentsOf: root.appendingPathComponent("shadow-explicit.png"))
        XCTAssertFalse(s1.isEmpty)
        XCTAssertEqual(s1, s64, "s=1 and s=64 renders in Docs/Shadows.md must match")
        XCTAssertFalse(explicit.isEmpty)
    }
}
