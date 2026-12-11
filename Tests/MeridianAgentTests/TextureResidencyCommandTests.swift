import Foundation
import XCTest
import Meridian
@testable import MeridianAgent
#if canImport(MetalKit)
import MetalKit
#endif

final class TextureResidencyCommandTests: XCTestCase {
    func testBudgetSchemaRoundTripAndAtomicRejection() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let listing = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: listing).at("/result/tools") else {
            return XCTFail("Missing MCP tool list")
        }
        let environment = try XCTUnwrap(tools.first { try $0.at("/name") == .string("environment") })
        let field = try XCTUnwrap(environment.at("/inputSchema/properties/textureBudgetMiB"))
        XCTAssertEqual(try field.at("/type"), .array([.string("integer"), .string("null")]))
        XCTAssertEqual(try field.at("/minimum"), .integer(1))
        XCTAssertEqual(try field.at("/maximum"), .integer(16_384))
        let set = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"environment","arguments":{"textureBudgetMiB":64}}}"#
        _ = try server.execute(Data(set.utf8))
        XCTAssertEqual(session.game.environment.textureBudgetMiB, 64)
        let saved = try session.game.save()
        for invalid in [0, -1, 16_385] {
            let request = #"{"op":"environment","textureBudgetMiB":\#(invalid),"fogDensity":0.5}"#
            XCTAssertFalse(try session.execute(Data(request.utf8)).ok)
            XCTAssertEqual(try session.game.save(), saved)
        }
        XCTAssertTrue(try session.execute(Data(#"{"op":"environment","textureBudgetMiB":null}"#.utf8)).ok)
        XCTAssertNil(session.game.environment.textureBudgetMiB)
        try session.game.load(saved)
        XCTAssertEqual(session.game.currentEnvironment.textureBudgetMiB, 64)
    }

    #if canImport(MetalKit)
    func testRendererReportsAreNotCarriedAcrossBackends() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        func run(_ command: String) throws -> JSON {
            let output = try session.execute(Data(command.utf8))
            XCTAssertTrue(output.ok, String(decoding: output.response.prefix(512), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: output.response)
        }
        _ = try run(#"{"op":"reset","terrain":false}"#)
        _ = try run(#"{"op":"environment","textureBudgetMiB":1}"#)
        let metal = try run(#"{"op":"render","backend":"metal","width":32,"height":32}"#)
        XCTAssertEqual(try metal.at("/result/textureResidency/budgetBytes"), .integer(1_048_576))
        XCTAssertEqual(try metal.at("/result/textureResidency/entries"), .integer(0))
        let software = try run(#"{"op":"render","backend":"software","width":32,"height":32}"#)
        XCTAssertNil(try software.at("/result/textureResidency"))
    }
    #endif
}
