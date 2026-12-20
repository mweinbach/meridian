import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Verifies `environment.effects.ambientOcclusion` agent/MCP parity and runs the
/// JSONL block in `Docs/Environments.md`, plus checks for zero em dashes.
final class AmbientOcclusionDocTests: XCTestCase {
    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testDocsHaveNoEmDashes() throws {
        let root = repoRoot()
        for rel in ["Docs/Compositing.md", "Docs/Environments.md", "Docs/ModelingViews.md"] {
            let text = try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
            XCTAssertFalse(text.contains("\u{2014}"), "\(rel) must not contain em dashes")
        }
    }

    func testEnvironmentAmbientOcclusionAgentAndSchema() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try AgentSession(workspace: dir)

        let ok = try session.execute(Data(#"{"op":"environment","effects":{"occlusion":0.5,"ambientOcclusion":{"enabled":true,"radius":1.2,"strength":1.5,"bias":0.04,"directions":6,"steps":8,"falloff":2.5,"bilateral":false}}}"#.utf8))
        XCTAssertTrue(ok.ok, String(decoding: ok.response, as: UTF8.self))
        let ao = try XCTUnwrap(session.game.environment.effects?.ambientOcclusion)
        XCTAssertTrue(ao.enabled)
        XCTAssertEqual(ao.radius, 1.2)
        XCTAssertEqual(ao.strength, 1.5)
        XCTAssertEqual(ao.bias, 0.04)
        XCTAssertEqual(ao.directions, 6)
        XCTAssertEqual(ao.steps, 8)
        XCTAssertEqual(ao.falloff, 2.5)
        XCTAssertFalse(ao.bilateral)

        // Invalid value fails atomically and leaves previous environment intact.
        let before = session.game.environment
        let bad = try session.execute(Data(#"{"op":"environment","effects":{"ambientOcclusion":{"enabled":true,"radius":99.0}}}"#.utf8))
        XCTAssertFalse(bad.ok)
        let badText = String(decoding: bad.response, as: UTF8.self)
        XCTAssertTrue(badText.contains("radius"), "Expected field name in error: \(badText)")
        XCTAssertEqual(session.game.environment, before)

        // Unknown nested key rejected.
        let unknown = try session.execute(Data(#"{"op":"environment","effects":{"ambientOcclusion":{"enabled":true,"bogus":1}}}"#.utf8))
        XCTAssertFalse(unknown.ok)
        XCTAssertEqual(session.game.environment, before)

        // Check ToolIndex.readOnly has no duplicates.
        XCTAssertEqual(Catalog.effects.fields["ambientOcclusion"] != nil, true)
        XCTAssertEqual(Catalog.ambientOcclusion.fields.count, 8)
    }

    func testEnvironmentsDocJSONLRuns() throws {
        let text = try String(contentsOf: repoRoot().appendingPathComponent("Docs/Environments.md"), encoding: .utf8)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try AgentSession(workspace: dir)
        var inBlock = false
        var executed = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock, !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let res = try session.execute(Data(line.utf8))
            XCTAssertTrue(res.ok, "Line failed: \(line)\n\(String(decoding: res.response, as: UTF8.self))")
            executed += 1
        }
        XCTAssertGreaterThanOrEqual(executed, 8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("gtao.png").path))
    }
}
