import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class WeatherShelterCommandTests: XCTestCase {
    func testPutSchemaAndLocalWeatherReport() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let data = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let reply = try JSONDecoder().decode(JSON.self, from: data)
        guard case .array(let tools) = try reply.at("/result/tools") else { return XCTFail("Missing tools") }
        let put = try XCTUnwrap(tools.first { try $0.at("/name") == .string("put") })
        XCTAssertEqual(try put.at("/inputSchema/properties/reverb/properties/shelter/type"), .string("boolean"))
        @discardableResult func send(_ request: String, ok: Bool = true) throws -> JSON {
            let response = try session.execute(Data(request.utf8))
            XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(400), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: response.response)
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"environment","weather":{"wind":[2,0,1],"rain":1,"wetness":0.8}}"#)
        try send(#"{"op":"put","name":"cabin","hidden":true,"scale":[5,4,6],"reverb":{"shelter":true,"blend":1.8}}"#)
        let inside = try send(#"{"op":"weatherReport"}"#)
        XCTAssertEqual(try inside.at("/result/sheltered"), .bool(true))
        XCTAssertEqual(try inside.at("/result/rain"), .integer(0))
        try send(#"{"op":"put","name":"cabin","reverb":{"shelter":"yes"}}"#, ok: false)
        XCTAssertTrue(session.game.isWeatherSheltered(at: .zero))
        try send(#"{"op":"put","name":"cabin","reverb":{"shelter":false}}"#)
        XCTAssertEqual(try send(#"{"op":"weatherReport"}"#).at("/result/rain"), .integer(1))
    }
}
