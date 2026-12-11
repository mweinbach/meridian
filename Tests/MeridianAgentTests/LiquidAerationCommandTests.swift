import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class LiquidAerationCommandTests: XCTestCase {
    func testAerationSchemaAndAtomicEditsKeepTheCurrentWater() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let data = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let response = try JSONDecoder().decode(JSON.self, from: data)
        guard case .array(let tools) = try response.at("/result/tools") else { return XCTFail("Missing tools") }
        let put = try XCTUnwrap(tools.first { try $0.at("/name") == .string("put") })
        XCTAssertEqual(try put.at("/inputSchema/properties/liquid/properties/aeration/type"), .string("number"))

        func send(_ command: String, ok: Bool = true) throws {
            let result = try session.execute(Data(command.utf8))
            XCTAssertEqual(result.ok, ok, String(decoding: result.response.prefix(360), as: UTF8.self))
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"basin","liquid":{}}"#)
        try send(#"{"op":"stirLiquid","name":"basin","point":[-0.6,0,0],"velocity":[0,-2,0],"radius":0.4}"#)
        let original = try XCTUnwrap(session.game.liquidState("basin"))
        try send(#"{"op":"put","name":"basin","liquid":{"aeration":0.85}}"#)
        for invalid in ["-0.1", "1.1", "true"] {
            try send(#"{"op":"put","name":"basin","liquid":{"aeration":\#(invalid)}}"#, ok: false)
        }
        XCTAssertEqual(session.game.entities["basin"]?.liquid?.aeration, 0.85)
        XCTAssertEqual(session.game.liquidState("basin"), original)
    }
}
