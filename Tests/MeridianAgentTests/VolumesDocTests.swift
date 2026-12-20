import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Volumes.md and verifies each command succeeds.
final class VolumesDocTests: XCTestCase {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workspace)
    }

    func testDocExamplesRunCleanly() throws {
        let text = try String(contentsOf: Self.repository.appendingPathComponent("Docs/Volumes.md"), encoding: .utf8)
        XCTAssertFalse(text.contains("\u{2014}"), "Docs/Volumes.md must not contain em dashes")
        XCTAssertFalse(text.contains("\u{2013}"), "Docs/Volumes.md must not contain en dashes")
        let cacheText = try String(contentsOf: Self.repository.appendingPathComponent("Docs/SimulationCache.md"), encoding: .utf8)
        XCTAssertFalse(cacheText.contains("\u{2014}"), "Docs/SimulationCache.md must not contain em dashes")
        XCTAssertFalse(cacheText.contains("\u{2013}"), "Docs/SimulationCache.md must not contain en dashes")

        let session = try AgentSession(workspace: workspace)
        var blocks: [[JSON]] = []
        var inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                inBlock = line == "```jsonl"
                if inBlock { blocks.append([]) }
                continue
            }
            guard inBlock else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let reply = try session.execute(Data(trimmed.utf8))
            XCTAssertTrue(reply.ok, "\(trimmed)\n" + String(decoding: reply.response.prefix(600), as: UTF8.self))
            let decoded = try JSONDecoder().decode(JSON.self, from: reply.response)
            blocks[blocks.count - 1].append((try decoded.at("/result")) ?? .null)
        }
        XCTAssertGreaterThanOrEqual(blocks.count, 4, "Expected at least 4 jsonl example blocks")
    }
}
