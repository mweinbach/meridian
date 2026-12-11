import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class ClothHemCommandTests: XCTestCase {
    func testClothHemIsAnOptionalBooleanOnTheSheet() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let data = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let response = try JSONDecoder().decode(JSON.self, from: data)
        guard case .array(let tools) = try response.at("/result/tools") else { return XCTFail("Missing tools") }
        let put = try XCTUnwrap(tools.first { try $0.at("/name") == .string("put") })
        XCTAssertEqual(try put.at("/inputSchema/properties/cloth/properties/closedHem/type"), .string("boolean"))
        func send(_ command: String, ok: Bool = true) throws {
            let reply = try session.execute(Data(command.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(400), as: UTF8.self))
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"shape","name":"strip","kind":"plane","segments":6}"#)
        try send(#"{"op":"put","name":"scarf","mesh":"strip","cloth":{"closedHem":true,"fabric":{"preset":"wool","thickness":0.004}}}"#)
        XCTAssertEqual(session.game.clothReport("scarf")?.particles, 49)
        XCTAssertEqual(session.game.entities["scarf"]?.cloth?.closedHem, true)
        XCTAssertEqual(session.game.scene().allDraws.first?.mesh.vertices.count, 170)
        try send(#"{"op":"put","name":"scarf","cloth":{"closedHem":1}}"#, ok: false)
        XCTAssertEqual(session.game.entities["scarf"]?.cloth?.closedHem, true)
        try send(#"{"op":"put","name":"scarf","cloth":{"closedHem":false}}"#)
        XCTAssertEqual(session.game.scene().allDraws.first?.mesh.vertices.count, 49)
    }
}
