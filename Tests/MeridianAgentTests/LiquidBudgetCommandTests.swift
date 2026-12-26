import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class LiquidBudgetCommandTests: XCTestCase {
    func testBudgetSchemaReportAndEditsPreserveLiveWater() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let data = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let response = try JSONDecoder().decode(JSON.self, from: data)
        guard case .array(let tools) = try response.at("/result/tools") else { return XCTFail("Missing tools") }
        let put = try XCTUnwrap(tools.first { try $0.at("/name") == .string("put") })
        XCTAssertEqual(try put.at("/inputSchema/properties/liquid/properties/budget/enum"),
                       .array([.string("realTime"), .string("offline")]))

        func send(_ command: String, ok: Bool = true) throws {
            let result = try session.execute(Data(command.utf8))
            XCTAssertEqual(result.ok, ok, String(decoding: result.response.prefix(360), as: UTF8.self))
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"water","liquid":{"size":[4,2,2],"spacing":0.125,"fillMax":[1,1,1]}}"#)
        try send(#"{"op":"stirLiquid","name":"water","point":[0,0,0],"velocity":[1,0,0],"radius":0.3}"#)
        let original = try XCTUnwrap(session.game.liquidState("water"))
        XCTAssertEqual(original.positions.count, 8_192)
        try send(#"{"op":"put","name":"water","liquid":{"size":[4,2,3]}}"#, ok: false)
        try send(#"{"op":"put","name":"water","liquid":{"budget":"unbounded"}}"#, ok: false)
        try send(#"{"op":"put","name":"water","liquid":{"budget":"offline"}}"#)
        XCTAssertEqual(session.game.liquidState("water"), original)
        try send(#"{"op":"put","name":"water","liquid":{"size":[4,2,3],"substeps":1,"iterations":1}}"#)
        try send(#"{"op":"put","name":"water","liquid":{"budget":"realTime"}}"#, ok: false)
        try send(#"{"op":"liquidReport","name":"water","ticks":1}"#)
        let live = try XCTUnwrap(session.game.liquidReport("water"))
        XCTAssertEqual(live.particles, 12_288)
        XCTAssertEqual(live.budget, .offline)
        XCTAssertEqual(live.tick, 0)
    }
}
