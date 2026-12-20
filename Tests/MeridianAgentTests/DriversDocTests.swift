import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Drivers.md and checks the documented claims.
final class DriversDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Drivers.md"), encoding: .utf8)
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("Examples/Models"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.copyItem(
            at: repository.appendingPathComponent("Examples/Models/Courier.gltf"),
            to: workspace.appendingPathComponent("Examples/Models/Courier.gltf")
        )
        let session = try AgentSession(workspace: workspace)
        var blocks: [[JSON]] = [], current: [JSON] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                if inBlock { blocks.append(current); current = [] }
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
        let results = blocks[0]
        XCTAssertEqual(results.count, 15)
        XCTAssertEqual(try XCTUnwrap(results[6].at("/value")?.number), -4, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(results[7].at("/value")?.number), 4, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(results[8].at("/value")?.number), 3, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(results[11].at("/emissionStrength")?.number), 4, accuracy: 1e-6)
        XCTAssertEqual(try results[14].at("/removed"), .bool(false))
        let jointBlock = blocks[1]
        XCTAssertEqual(jointBlock.count, 8)
        XCTAssertEqual(try XCTUnwrap(jointBlock[6].at("/0/value")?.number), 0.6, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(jointBlock[6].at("/1/value")?.number), 0.3, accuracy: 1e-5)
    }
}
