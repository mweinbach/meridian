import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class CollectionAgentTests: XCTestCase {
    private var workspace: URL!
    private var session: AgentSession!

    override func setUpWithError() throws {
        workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        session = try AgentSession(workspace: workspace)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workspace)
    }

    @discardableResult
    private func send(_ command: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(1000), as: UTF8.self), file: file, line: line)
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    func testCRUDIncrementalEditsRenameAndAtomicity() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"hero","mesh":"cube","position":[0,0,0]}"#)
        try send(#"{"op":"put","name":"lamp","mesh":"sphere","position":[2,1,0]}"#)
        try send(#"{"op":"put","name":"crate","mesh":"cube","position":[-2,0,0]}"#)

        let created = try send(#"{"op":"setCollection","name":"Props","entities":["crate","lamp","crate"],"color":"orange"}"#)
        XCTAssertEqual(try created.at("/result/count"), .integer(2))
        XCTAssertEqual(try created.at("/result/entities"), .array([.string("crate"), .string("lamp")]))
        XCTAssertEqual(try created.at("/result/color"), .string("orange"))
        XCTAssertEqual(try created.at("/result/hidden"), .bool(false))

        // Incremental add/remove and flag updates preserve unspecified fields.
        let updated = try send(#"{"op":"setCollection","name":"Props","add":["hero"],"remove":["crate"],"hidden":true,"locked":true}"#)
        XCTAssertEqual(try updated.at("/result/entities"), .array([.string("hero"), .string("lamp")]))
        XCTAssertEqual(try updated.at("/result/color"), .string("orange"))
        XCTAssertEqual(try updated.at("/result/hidden"), .bool(true))
        XCTAssertEqual(try updated.at("/result/renderHidden"), .bool(false))
        XCTAssertEqual(try updated.at("/result/locked"), .bool(true))

        // Clear color with null and rename.
        let renamed = try send(#"{"op":"setCollection","name":"Props","rename":"SetPieces","color":null}"#)
        XCTAssertEqual(try renamed.at("/result/name"), .string("SetPieces"))
        XCTAssertNil(try renamed.at("/result/color"))

        // Second collection + list filter.
        try send(#"{"op":"setCollection","name":"Cast","entities":["hero"],"color":"blue"}"#)
        let all = try send(#"{"op":"listCollections"}"#)
        XCTAssertEqual(try all.at("/result/0/name"), .string("Cast"))
        XCTAssertEqual(try all.at("/result/1/name"), .string("SetPieces"))

        let filtered = try send(#"{"op":"listCollections","entity":"lamp"}"#)
        guard case .array(let items) = try filtered.at("/result") else { return XCTFail("Expected array") }
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(try items[0].at("/name"), .string("SetPieces"))

        // Error atomicity: entities + add, unknown color, missing entity, rename collision, missing rename source.
        let snapshot = try session.game.save()
        try send(#"{"op":"setCollection","name":"SetPieces","entities":["hero"],"add":["crate"]}"#, ok: false)
        try send(#"{"op":"setCollection","name":"SetPieces","color":"chartreuse"}"#, ok: false)
        try send(#"{"op":"setCollection","name":"SetPieces","add":["ghost"]}"#, ok: false)
        try send(#"{"op":"setCollection","name":"SetPieces","rename":"Cast"}"#, ok: false)
        try send(#"{"op":"setCollection","name":"Missing","rename":"Fresh"}"#, ok: false)
        try send(#"{"op":"setCollection","name":"   "}"#, ok: false)
        try send(#"{"op":"removeCollection","name":"Missing"}"#, ok: false)
        XCTAssertEqual(try session.game.save(), snapshot, "Failed calls must leave scene untouched")

        let noop = try send(#"{"op":"removeCollection","name":"Missing","ifExists":true}"#)
        XCTAssertEqual(try noop.at("/result/removed"), .bool(false))

        let removed = try send(#"{"op":"removeCollection","name":"SetPieces"}"#)
        XCTAssertEqual(try removed.at("/result/removed"), .bool(true))
        XCTAssertNotNil(session.game.entities["lamp"], "Entities remain after removeCollection")
    }

    func testWorkDraftStagingAndMerge() throws {
        try send(#"{"op":"createProject","path":"StageProj"}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"organize","title":"Organize props","scopes":["/entities/Prop*","/collections"]}]}"#)
        try send(#"{"op":"claimWork","task":"organize","worker":"agent-1"}"#)
        try send(#"{"op":"stageWork","worker":"agent-1","task":"organize","revision":1,"commands":[{"op":"put","name":"PropCrate","mesh":"cube","position":[1,0,0]},{"op":"setCollection","name":"Props","entities":["PropCrate"],"color":"green"}],"submit":true}"#)
        try send(#"{"op":"mergeWork","task":"organize","revision":2}"#)
        XCTAssertEqual(session.game.collections?.map(\.name), ["Props"])
        XCTAssertEqual(session.game.collections?.first?.entities, ["PropCrate"])
        XCTAssertEqual(session.game.collections?.first?.color, .green)
    }

    func testToolIndexAndMCPSchema() throws {
        XCTAssertTrue(ToolIndex.readOnly.contains("listCollections"))
        XCTAssertFalse(ToolIndex.readOnly.contains("setCollection"))
        XCTAssertFalse(ToolIndex.readOnly.contains("removeCollection"))

        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func props(_ name: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) })
            return try XCTUnwrap(tool.at("/inputSchema/properties"))
        }
        let setProps = try props("setCollection")
        XCTAssertEqual(try setProps.at("/hidden/type"), .string("boolean"))
        XCTAssertEqual(try setProps.at("/renderHidden/type"), .string("boolean"))
        XCTAssertEqual(try setProps.at("/locked/type"), .string("boolean"))
        XCTAssertEqual(try setProps.at("/parent/type"), .array([.string("string"), .string("null")]))
        XCTAssertEqual(try setProps.at("/entities/items/type"), .string("string"))
        XCTAssertEqual(try props("removeCollection").at("/ifExists/type"), .string("boolean"))
        XCTAssertEqual(try props("listCollections").at("/entity/type"), .string("string"))
    }

    func testAuthoringDocCollectionsSectionRunsCleanly() throws {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let doc = try String(contentsOf: repo.appendingPathComponent("Docs/Authoring.md"), encoding: .utf8)
        guard let start = doc.range(of: "## Collections") else {
            return XCTFail("Missing ## Collections in Docs/Authoring.md")
        }
        let tail = String(doc[start.lowerBound...])
        let end = tail.range(of: "\n## Mesh edit mode")?.lowerBound ?? tail.endIndex
        let section = String(tail[..<end])
        XCTAssertTrue(section.contains("## Asset Browser"), "Expected ## Asset Browser section")
        XCTAssertTrue(section.contains("## Command Palette, Workspace Presets, and Quad-View"), "Expected Command Palette section")
        XCTAssertFalse(section.contains("\u{2014}"), "Added Authoring.md sections must not contain em dashes")
        XCTAssertFalse(section.contains("\u{2013}"), "Added Authoring.md sections must not contain en dashes")

        var inBlock = false
        var executed = 0
        for line in section.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            try send(trimmed)
            executed += 1
        }
        XCTAssertGreaterThanOrEqual(executed, 5, "Expected runnable jsonl block in ## Collections")
    }

    func testNestedCollectionsAgentParentCycleUnparentAndRenameAtomicity() throws {
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"hero","mesh":"cube","position":[0,0,0]}"#)
        try send(#"{"op":"put","name":"crate","mesh":"cube","position":[2,0,0]}"#)

        try send(#"{"op":"setCollection","name":"Root","entities":["hero"]}"#)
        let child = try send(#"{"op":"setCollection","name":"Child","entities":["crate"],"parent":"Root"}"#)
        XCTAssertEqual(try child.at("/result/parent"), .string("Root"))

        let listed = try send(#"{"op":"listCollections"}"#)
        XCTAssertEqual(try listed.at("/result/0/name"), .string("Child"))
        XCTAssertEqual(try listed.at("/result/0/parent"), .string("Root"))
        XCTAssertNil(try listed.at("/result/1/parent"))

        // Cycle, missing parent, and atomic rename + bad parent all leave scene unchanged.
        let snapshot = try session.game.save()
        try send(#"{"op":"setCollection","name":"Root","parent":"Child"}"#, ok: false)
        try send(#"{"op":"setCollection","name":"Root","parent":"Missing"}"#, ok: false)
        try send(#"{"op":"setCollection","name":"Root","rename":"RenamedRoot","parent":"Child"}"#, ok: false)
        try send(#"{"op":"setCollection","name":"Root","rename":"RenamedRoot","parent":"Missing"}"#, ok: false)
        XCTAssertEqual(try session.game.save(), snapshot, "Failed nested rename+parent must stay atomic")

        // Rename parent updates child reference.
        try send(#"{"op":"setCollection","name":"Root","rename":"Top"}"#)
        XCTAssertEqual(session.game.collections?.first(where: { $0.name == "Child" })?.parent, "Top")

        // Unparent via parent: null.
        let unparented = try send(#"{"op":"setCollection","name":"Child","parent":null}"#)
        XCTAssertNil(try unparented.at("/result/parent"))
        XCTAssertNil(session.game.collections?.first(where: { $0.name == "Child" })?.parent)
    }
}
