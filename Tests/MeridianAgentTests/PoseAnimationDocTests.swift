import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/PoseAnimation.md and verifies the documented results.
final class PoseAnimationDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/PoseAnimation.md"), encoding: .utf8)
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Examples/Models"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.copyItem(
            at: repository.appendingPathComponent("Examples/Models/Courier.gltf"),
            to: workspace.appendingPathComponent("Examples/Models/Courier.gltf")
        )
        let session = try AgentSession(workspace: workspace)
        var blocks: [[JSON]] = []
        var current: [JSON] = []
        var inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                if inBlock {
                    blocks.append(current)
                    current = []
                }
                inBlock = line == "```jsonl"
                continue
            }
            guard inBlock else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let reply = try session.execute(Data(trimmed.utf8))
            XCTAssertTrue(reply.ok, "\(trimmed) -> \(String(decoding: reply.response, as: UTF8.self))")
            current.append(try JSONDecoder().decode(JSON.self, from: reply.response).at("/result") ?? .null)
        }
        XCTAssertEqual(blocks.count, 2)
        let ext = blocks[1]
        XCTAssertEqual(ext.count, 15)
        XCTAssertEqual(try XCTUnwrap(ext[13].at("/position/0")?.number), 2.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(ext[14].at("/position/1")?.number), 0.5, accuracy: 1e-6)
        let bx = try XCTUnwrap(ext[7].at("/worldBefore/offset/0")?.number)
        let ax = try XCTUnwrap(ext[7].at("/worldAfter/offset/0")?.number)
        XCTAssertEqual(bx, ax, accuracy: 1e-5)
    }
}
