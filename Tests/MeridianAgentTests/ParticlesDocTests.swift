import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Particles.md and verifies zero em/en dashes.
final class ParticlesDocTests: XCTestCase {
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
        let text = try String(contentsOf: Self.repository.appendingPathComponent("Docs/Particles.md"), encoding: .utf8)
        XCTAssertFalse(text.contains("\u{2014}"), "Docs/Particles.md must not contain em dashes")
        XCTAssertFalse(text.contains("\u{2013}"), "Docs/Particles.md must not contain en dashes")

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
        XCTAssertGreaterThanOrEqual(blocks.count, 3, "Expected at least 3 jsonl example blocks")
    }
}
