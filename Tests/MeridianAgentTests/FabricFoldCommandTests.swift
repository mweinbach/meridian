import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class FabricFoldCommandTests: XCTestCase {
    func testFoldProfileSchemaAndAtomicAuthoring() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let data = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let response = try JSONDecoder().decode(JSON.self, from: data)
        guard case .array(let tools) = try response.at("/result/tools") else { return XCTFail("Missing tools") }
        let put = try XCTUnwrap(tools.first { try $0.at("/name") == .string("put") })
        let path = "/inputSchema/properties/cloth/properties/fabric/properties/foldProfile"
        XCTAssertEqual(try put.at(path + "/items/type"), .string("number"))
        XCTAssertEqual(try put.at(path + "/minItems"), .integer(1))
        XCTAssertEqual(try put.at(path + "/maxItems"), .integer(4))
        let dropPath = path.replacingOccurrences(of: "foldProfile", with: "dropProfile")
        XCTAssertEqual(try put.at(dropPath + "/items/type"), .string("number"))
        func send(_ command: String, ok: Bool = true) throws {
            let reply = try session.execute(Data(command.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(400), as: UTF8.self))
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"shape","name":"strip","kind":"plane","segments":10}"#)
        let edit = #"{"op":"put","name":"scarf","mesh":"strip","cloth":{"closedHem":true,"fabric":{"preset":"wool","foldProfile":[-0.7,1.2,-0.6],"dropProfile":[0.4,-0.9]}}}"#
        try send(edit)
        for invalid in ["[]", "[99]", "[1,2,3,2,1]", "false"] {
            try send(edit.replacingOccurrences(of: "[-0.7,1.2,-0.6]", with: invalid), ok: false)
            try send(edit.replacingOccurrences(of: "[0.4,-0.9]", with: invalid), ok: false)
        }
        XCTAssertEqual(session.game.entities["scarf"]?.cloth?.fabric?.foldProfile, [-0.7, 1.2, -0.6])
        XCTAssertEqual(session.game.entities["scarf"]?.cloth?.fabric?.dropProfile, [0.4, -0.9])
        XCTAssertEqual(session.game.entities["scarf"]?.cloth?.closedHem, true)
    }
}
