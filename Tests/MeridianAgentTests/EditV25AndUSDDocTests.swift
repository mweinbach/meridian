import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class EditV25AgentTests: XCTestCase {
    private var root: URL!
    private var session: AgentSession!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meridian-edit-v25-agent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ line: String, ok: Bool = true, file: StaticString = #filePath, number: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(line.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(1000), as: UTF8.self), file: file, line: number)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(body.at(ok ? "/result" : "/error"), file: file, line: number)
    }

    func testSpeedCurveOverlayTrackFrameRangeAndMCPSchemas() throws {
        try send(#"{"op":"createProject","path":"Studio"}"#)
        try send(#"{"op":"reset","terrain":false,"seed":9}"#)
        try send(#"{"op":"put","name":"cube","mesh":"cube","position":[0,0.5,-4]}"#)
        try send(#"{"op":"cutscene","name":"s","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,1,3]}],"shots":[{"name":"a","start":0,"end":60}]}}"#)

        // Strict nested validation and atomic refusals.
        try send(#"{"op":"edit","name":"bad","edit":{"clips":[{"sequence":"s","shot":"a","speedCurve":{"keys":[]}}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"bad","edit":{"clips":[{"sequence":"s","shot":"a","speedCurve":{"keys":[{"tick":0,"value":1,"bogus":true}]}}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"bad","edit":{"clips":[{"sequence":"s","shot":"a","speedCurve":{"keys":[{"tick":0,"value":0.01}]}}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"bad","edit":{"clips":[{"sequence":"s","shot":"a","speed":1,"speedCurve":{"keys":[{"tick":0,"value":1}]}}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"bad","edit":{"clips":[{"sequence":"s","shot":"a"}],"overlays":[{"kind":"text","start":0,"duration":10,"text":"Hi","track":64}]}}"#, ok: false)
        XCTAssertNil(session.game.edits["bad"])

        try send(#"""
        {"op":"edit","name":"v25","edit":{
          "fps":30,
          "clips":[{"sequence":"s","shot":"a","speedCurve":{"keys":[{"tick":0,"value":0.5,"interpolation":"linear"},{"tick":40,"value":2.0,"interpolation":"linear"}]}}],
          "overlays":[
            {"name":"Top","kind":"text","start":0,"duration":30,"text":"TOP","track":2},
            {"name":"Base","kind":"text","start":0,"duration":30,"text":"BASE"}
          ]
        }}
        """#)
        let sample = try send(#"{"op":"sampleEdit","name":"v25","tick":10}"#)
        guard case .array(let overlays) = try sample.at("/overlays") else { return XCTFail("Missing overlays") }
        XCTAssertEqual(overlays.map { try? $0.at("/name") }, [.string("Base"), .string("Top")])
        XCTAssertEqual(try overlays[1].at("/track"), .integer(2))
        XCTAssertNotNil(try? sample.at("/clips/0/speedCurve"))

        // Render edit frameRange via agent renderJob.
        try send(#"{"op":"renderJob","job":{"items":[{"edit":"v25","output":"Renders/e.####.png","renderer":"software","width":32,"height":18,"fps":30,"frameRange":[2,4]}]}}"#)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Studio/Renders").path).filter { $0 != ".meridian-resume" }.sorted()
        XCTAssertEqual(files, ["e.0002.png", "e.0003.png", "e.0004.png"])

        // Out-of-bounds edit frameRange refused.
        try send(#"{"op":"renderJob","job":{"items":[{"edit":"v25","output":"Renders/oob.####.png","renderer":"software","width":32,"height":18,"fps":30,"frameRange":[1,999]}]}}"#, ok: false)

        // MCP schema exposes new fields.
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let list = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#.utf8)))
        let body = try JSONDecoder().decode(JSON.self, from: list)
        guard case .array(let tools) = try body.at("/result/tools") else { return XCTFail("Missing tools") }
        let editTool = try XCTUnwrap(tools.first { (try? $0.at("/name")) == .string("edit") })
        XCTAssertNotNil(try? editTool.at("/inputSchema/properties/edit/properties/clips/items/properties/speedCurve"))
        XCTAssertEqual(try editTool.at("/inputSchema/properties/edit/properties/overlays/items/properties/track/maximum")?.number, 63)
        let importTool = try XCTUnwrap(tools.first { (try? $0.at("/name")) == .string("importUSD") })
        XCTAssertEqual(try importTool.at("/inputSchema/properties/skeletons/type"), .string("boolean"))
        XCTAssertEqual(try importTool.at("/inputSchema/properties/convertBinary/type"), .string("boolean"))
    }
}

/// Runs every JSONL block of Docs/USD.md and checks zero em/en dashes.
final class USDDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repo.appendingPathComponent("Docs/USD.md"), encoding: .utf8)
        XCTAssertFalse(text.contains("\u{2014}"), "Docs/USD.md must not contain em dashes")
        XCTAssertFalse(text.contains("\u{2013}"), "Docs/USD.md must not contain en dashes")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("usd-doc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.copyItem(at: repo.appendingPathComponent("Examples/LayeredUSD"),
                                         to: root.appendingPathComponent("LayeredUSD"))
        let session = try AgentSession(workspace: root)
        var inBlock = false, executed = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock, !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, "Line failed: \(line)\n\(String(decoding: response.response, as: UTF8.self))")
            executed += 1
        }
        XCTAssertGreaterThanOrEqual(executed, 6)
    }
}

/// Runs every JSONL block of Docs/Shots.md and checks zero em/en dashes.
final class ShotsDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repo.appendingPathComponent("Docs/Shots.md"), encoding: .utf8)
        XCTAssertFalse(text.contains("\u{2014}"), "Docs/Shots.md must not contain em dashes")
        XCTAssertFalse(text.contains("\u{2013}"), "Docs/Shots.md must not contain en dashes")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shots-doc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var inBlock = false, executed = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock, !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, "Line failed: \(line)\n\(String(decoding: response.response, as: UTF8.self))")
            executed += 1
        }
        XCTAssertGreaterThanOrEqual(executed, 7)
    }
}
