import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Grooming.md and checks the resulting groom.
final class GroomingDocTests: XCTestCase {
    func testWorkedExampleRunsAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Grooming.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var results: [JSON] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock, !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, "Line failed: \(line)\n\(String(decoding: response.response, as: UTF8.self))")
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(results.count, 6)
        let groom = try XCTUnwrap(session.game.groom("Hair"))
        try groom.validate()
        XCTAssertGreaterThan(try results[5].at("/moved")?.number ?? 0, 0)
    }
}
