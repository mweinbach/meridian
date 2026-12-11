import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class TextureAuthoringCommandTests: XCTestCase {
    func testSchemaHeightChannelAndStorageReports() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        let server = MCPServer(session: session)
        func request(_ method: String, _ parameters: String = "{}") throws -> JSON {
            let json = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(parameters)}"#
            let bytes = try XCTUnwrap(server.execute(Data(json.utf8)))
            return try JSONDecoder().decode(JSON.self, from: bytes)
        }
        func command(_ line: String, ok: Bool = true) throws -> JSON {
            let result = try session.execute(Data(line.utf8))
            XCTAssertEqual(result.ok, ok, String(decoding: result.response, as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: result.response)
        }
        _ = try request("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try request("tools/list").at("/result/tools") else {
            return XCTFail("MCP tools missing")
        }
        func property(_ name: String, _ key: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) })
            return try XCTUnwrap(tool.at("/inputSchema/properties/" + key))
        }
        XCTAssertEqual(try property("generateMaterial", "size/maximum"), .integer(8192))
        XCTAssertEqual(try property("generateMaterial", "heightMap/type"), .string("boolean"))
        XCTAssertEqual(try property("generateMaterial", "previewOnly/type"), .string("boolean"))
        XCTAssertEqual(try property("paintTexture", "width/maximum"), .integer(8192))
        XCTAssertEqual(try property("paintTexture", "height/maximum"), .integer(8192))
        XCTAssertEqual(try property("bakeORM", "size/maximum"), .integer(8192))
        _ = try command(#"{"op":"createProject","path":"Rocks","remember":false}"#)
        let estimate = try command(#"{"op":"generateMaterial","name":"Slate","pattern":"granite","size":8192,"heightMap":true,"previewOnly":true}"#)
        XCTAssertEqual(try estimate.at("/result/bytesByMap/height"), .integer(178_956_970))
        XCTAssertEqual(try estimate.at("/result/bytesByMap/color"), .integer(357_913_940))
        XCTAssertEqual(try estimate.at("/result/pixelBytes"), .integer(1_252_698_790))
        XCTAssertEqual(try estimate.at("/result/mipLevels"), .integer(14))
        XCTAssertFalse(try session.projectOverview().unsavedChanges)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Rocks/Textures/Slate").path))
        _ = try command(#"{"op":"generateMaterial","name":"Slate","pattern":"granite","previewOnly":true,"path":"../outside"}"#, ok: false)
        _ = try command(#"{"op":"generateMaterial","name":"Slate","pattern":"granite","previewOnly":true,"relief":-1}"#, ok: false)
        _ = try command(#"{"op":"generateMaterial","name":"Slate","pattern":"granite","size":8193,"heightMap":true}"#, ok: false)
        XCTAssertNil(session.game.texture("Slate/height"))
        _ = try command(#"{"op":"generateMaterial","name":"Slate","pattern":"granite","size":64,"heightMap":true}"#)
        let report = try command(#"{"op":"assetInfo","name":"Slate/height"}"#)
        XCTAssertEqual(try report.at("/result/asset/kind"), .string("height"))
        XCTAssertEqual(try report.at("/result/pixelFormat"), .string("r16_unorm"))
        XCTAssertEqual(try report.at("/result/mipLevels"), .integer(7))
        XCTAssertEqual(try report.at("/result/pixelBytes"), .integer(10_922))
        let height = try XCTUnwrap(session.game.texture("Slate/height"))
        let file = root.appendingPathComponent("Rocks/Textures/Slate/height.png")
        let original = try Data(contentsOf: file)
        _ = try command(#"{"op":"generateMaterial","name":"Other","pattern":"granite","path":"@textures/Slate","size":64,"overwrite":true}"#, ok: false)
        _ = try command(#"{"op":"paintTexture","name":"Other","path":"@textures/Slate/height.png","overwrite":true,"layers":[{"shape":"line","points":[[0,0],[1,1]]}]}"#, ok: false)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertTrue(session.game.texture("Slate/height") === height)
        _ = try command(#"{"op":"generateMaterial","name":"Slate","pattern":"granite","size":64,"seed":32,"overwrite":true}"#)
        let updated = try XCTUnwrap(session.game.texture("Slate/height"))
        XCTAssertNotEqual(height.levels[0][0], updated.levels[0][0])
        _ = try command(#"{"op":"save"}"#)
        let reopened = try AgentSession(workspace: root, project: "Rocks")
        XCTAssertEqual(reopened.game.texture("Slate/height")?.levels[0][0], updated.levels[0][0])
        _ = try command(#"{"op":"packageScene","path":"@builds/Small","maxTexture":16}"#)
        let packed = try Data(contentsOf: root.appendingPathComponent("Rocks/Builds/Small/Textures/Slate/height.png"))
        XCTAssertEqual(Array(packed[24...25]), [16, 0])
        let cooked = try Texture2D(data: packed, sRGB: false)
        XCTAssertEqual(cooked.levels[0].width, 16)
        XCTAssertEqual(cooked.levels[0].pixels, updated.levels[2].pixels)
    }
}
