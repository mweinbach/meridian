import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Compositing.md and checks the generated outputs.
final class CompositingDocTests: XCTestCase {
    func testWorkedExampleRunsAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Compositing.md"), encoding: .utf8)
        XCTAssertFalse(text.contains("\u{2014}"), "Docs/Compositing.md must not contain em dashes")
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
        XCTAssertGreaterThanOrEqual(results.count, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("graded.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("before.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("graded.exr").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("masked.png").path))
        XCTAssertNil(session.game.environment.grade)
    }
}
