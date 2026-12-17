import Foundation
import XCTest
@testable import MeridianAgent

final class ToolIndexTests: XCTestCase {
    private final class Client {
        let server: MCPServer
        init(_ listing: ToolListing) throws {
            let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
            server = MCPServer(session: session, listing: listing)
            _ = try send(["method": .string("initialize"), "params": .object(["protocolVersion": .string("2025-06-18")])])
        }
        func send(_ fields: [String: JSON]) throws -> JSON {
            let request = fields.merging(["jsonrpc": .string("2.0"), "id": .integer(1)]) { a, _ in a }
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(JSONEncoder().encode(request))))
        }
        func tools() throws -> [JSON] {
            guard case .array(let tools) = try send(["method": .string("tools/list")]).at("/result/tools") else { return [] }
            return tools
        }
        func call(_ name: String, _ arguments: [String: JSON]) throws -> (text: String, failed: Bool) {
            let reply = try send(["method": .string("tools/call"), "params": .object(["name": .string(name), "arguments": .object(arguments)])])
            guard case .string(let text) = try reply.at("/result/content/0/text"), case .bool(let failed) = try reply.at("/result/isError")
            else { throw Fault("Unexpected reply") }
            return (text, failed)
        }
    }

    private func index() throws -> ToolIndex {
        ToolIndex(operations: try AgentSession(workspace: FileManager.default.temporaryDirectory).catalog.operations)
    }

    func testCompactListStaysSmallAndNamesRealOperations() throws {
        let compact = try Client(.compact), operations = try index().operations
        let tools = try compact.tools()
        let names = try tools.map { tool -> String in
            guard case .string(let name) = try tool.at("/name") else { throw Fault("Missing name") }
            return name
        }
        XCTAssertEqual(names, [ToolIndex.find, ToolIndex.run] + ToolIndex.common)
        XCTAssertTrue(Set(ToolIndex.common).isSubset(of: operations.keys))
        XCTAssertTrue(ToolIndex.readOnly.subtracting([ToolIndex.find]).isSubset(of: operations.keys),
                      "\(ToolIndex.readOnly.subtracting(operations.keys))")
        XCTAssertNil(operations[ToolIndex.find])
        XCTAssertNil(operations[ToolIndex.run])
        // An agent reads this before its first message. The full list is 400 KB.
        XCTAssertLessThan(try JSONEncoder().encode(JSON.array(tools)).count, 40_000)
        // `build` and `test` need a SwiftPM workspace.
        XCTAssertEqual(try Client(.all).tools().count, operations.count - 2)
    }

    func testFindToolsReturnsTheSameSchemaAsTheFullList() throws {
        let full = try XCTUnwrap(Client(.all).tools().first { try $0.at("/name") == .string("rope") })
        let found = try lookUp("rope")
        XCTAssertEqual(try found.at("/tools/0/inputSchema"), try full.at("/inputSchema"))
        XCTAssertNil(try? found.at("/tools/0/note"))
        XCTAssertNil(try? found.at("/unknown"))
    }

    private func lookUp(_ names: String...) throws -> JSON {
        let reply = try Client(.compact).call(ToolIndex.find, ["names": .array(names.map(JSON.string))])
        XCTAssertFalse(reply.failed, reply.text)
        return try JSONDecoder().decode(JSON.self, from: Data(reply.text.utf8))
    }

    func testFindToolsShortensLongRepliesAndReturnsOneFieldInFull() throws {
        let put = try XCTUnwrap(Client(.all).tools().first { try $0.at("/name") == .string("put") })
        let found = try lookUp("generateForm", "put", "rope", "generateTrack", "bodyJoint", "cutscene", "renderJob")
        // An agent harness cut a 53 KB reply to these names.
        XCTAssertLessThan(ToolIndex.size(found), 32_000)
        XCTAssertNil(try? found.at("/tools/2/note"))
        guard case .string(let note) = try found.at("/tools/1/note") else { return XCTFail("Missing note") }
        let field = try XCTUnwrap(note.split(separator: " ").last.map(String.init))
        let one = try lookUp(field)
        XCTAssertEqual(try one.at("/tools/0/inputSchema"),
                       try put.at("/inputSchema/properties/" + XCTUnwrap(field.split(separator: ".").last)))
        XCTAssertNotNil(try lookUp("put.light").at("/tools/0/inputSchema/properties"))
    }

    func testFindToolsKeepsTheKnownNamesWhenOneIsWrong() throws {
        let found = try lookUp("rope", "generatClip", "rope.colour")
        XCTAssertNotNil(try found.at("/tools/0/inputSchema"))
        guard case .array(let unknown) = try found.at("/unknown"), case .string(let name) = unknown[0],
              case .string(let field) = unknown[1] else { return XCTFail("Missing names") }
        XCTAssertTrue(name.contains("generateClip"), name)
        XCTAssertTrue(field.contains("rope has no field colour. It takes "), field)
    }

    func testCompactSchemasKeepTheShapeOfListItems() throws {
        let script = try XCTUnwrap(Client(.compact).tools().first { try $0.at("/name") == .string("writeScript") })
        XCTAssertEqual(try script.at("/inputSchema/properties/commands/items/type"), .string("object"))
    }

    func testRunToolMatchesADirectCallAndExplainsMistakes() throws {
        let client = try Client(.compact)
        let put: [String: JSON] = ["name": .string("Box"), "scale": .array([.integer(1), .integer(2), .integer(3)])]
        XCTAssertFalse(try client.call(ToolIndex.run, ["name": .string("put"), "arguments": .object(put)]).failed)
        XCTAssertEqual(try client.call(ToolIndex.run, ["name": .string("world"), "arguments": .object(["name": .string("Box")])]).text,
                       try client.call("world", ["name": .string("Box")]).text)
        func mistake(_ arguments: [String: JSON], _ expected: String, line: UInt = #line) throws {
            let reply = try client.call(ToolIndex.run, arguments)
            XCTAssertTrue(reply.failed, line: line)
            XCTAssertTrue(reply.text.contains(expected), reply.text, line: line)
        }
        try mistake(["name": .string("generatClip")], "generateClip")
        try mistake(["name": .string("rope"), "points": .array([])], "inside arguments")
        try mistake(["name": .string("rope"), "arguments": .object(["op": .string("rope")])], "Leave op")
        try mistake([:], "Pass name")
        XCTAssertTrue(try client.call(ToolIndex.find, [:]).failed)
        XCTAssertTrue(try client.call(ToolIndex.find, ["names": .array([.string("nothing")])]).failed)
        XCTAssertTrue(try client.call(ToolIndex.find, ["query": .string("rope"), "limit": .integer(0)]).failed)
    }

    func testSearchFindsOperationsByTheWordsPeopleUse() throws {
        let index = try index()
        for (query, wanted) in [
            ("rope", "rope"), ("walk cycle", "generateClip"), ("hdri sky", "generateEnvironment"), ("ragdolls", "ragdoll"),
            ("hinge motor", "bodyJoint"), ("make a tree", "generateGrowth"), ("boolean cut a hole", "booleanMesh"),
            ("depth of field", "camera"), ("export video", "renderMovie"), ("armature", "skeleton"), ("uv unwrap", "unwrapMesh"),
            ("camera shake", "generateTrack"), ("ray cast", "castRay"), ("generateForm", "generateForm"),
        ] {
            XCTAssertTrue(index.search(query).prefix(5).contains(wanted), "\(query): \(index.search(query).prefix(5))")
        }
        XCTAssertTrue(index.search("zzz").isEmpty)
        guard case .array(let all)? = try? index.listing(query: "zzz", limit: 5).at("/operations") else { return XCTFail("Missing names") }
        XCTAssertEqual(all.count, index.operations.count)
    }

    func testAnnotationsDoNotCallAWriteReadOnly() throws {
        for tool in try Client(.all).tools() {
            guard case .string(let name) = try tool.at("/name"), case .bool(let readOnly) = try tool.at("/annotations/readOnlyHint")
            else { return XCTFail("Missing annotation") }
            for verb in ["put", "save", "write", "generate", "bake", "export", "render", "remove", "run", "edit"] where name.hasPrefix(verb) {
                XCTAssertFalse(readOnly, name)
            }
        }
    }
}
