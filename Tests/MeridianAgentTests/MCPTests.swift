import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class MCPTests: XCTestCase {
    func testToolSchemasDistinguishPixelsFromMetersAndDescribeNestedInputs() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: response)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }
        func fields(_ name: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) })
            return try XCTUnwrap(tool.at("/inputSchema/properties"))
        }
        XCTAssertEqual(try fields("render").at("/height/type"), .string("integer"))
        for name in ["render", "previewAsset", "reviewWork", "sound"] {
            XCTAssertEqual(try fields(name).at("/includeMedia/type"), .string("boolean"))
            XCTAssertEqual(try fields(name).at("/includeMedia/default"), .bool(true))
        }
        XCTAssertEqual(try fields("load").at("/details/type"), .string("boolean"))
        let survey = try fields("oceanSurvey")
        XCTAssertEqual(try survey.at("/probes/minItems"),.integer(1))
        XCTAssertEqual(try survey.at("/probes/maxItems"),.integer(Catalog.maximumOceanProbes))
        XCTAssertEqual(try survey.at("/probes/items/required"),.array([.string("xz")]))
        XCTAssertEqual(try survey.at("/probes/items/additionalProperties"),.bool(false))
        XCTAssertEqual(try survey.at("/probes/items/properties/ticks/minimum"),.integer(0))
        XCTAssertEqual(try survey.at("/probes/items/properties/xz/maxItems"),.integer(2))
        XCTAssertNil(try fields("put").at("/includeMedia"))
        let graph = try fields("sceneGraph")
        XCTAssertEqual(try graph.at("/offset/type"), .string("integer"))
        XCTAssertEqual(try graph.at("/limit/maximum"), .integer(500))
        guard case .array(let components) = try graph.at("/component/enum") else { return XCTFail("Missing component choices") }
        XCTAssertTrue(components.contains(.string("cloth")))
        XCTAssertEqual(try fields("shape").at("/height/type"), .string("number"))
        XCTAssertEqual(try fields("shape").at("/profile/items/maxItems"), .integer(2))
        XCTAssertEqual(try fields("environment").at("/lights/items/properties/position/minItems"), .integer(3))
        XCTAssertEqual(try fields("environment").at("/lights/items/required"), .array([.string("position")]))
        let formation = try XCTUnwrap(fields("environment").at("/ocean/properties/breakers/items/properties/formation"))
        XCTAssertEqual(try formation.at("/minimum"),.real(0.25))
        XCTAssertEqual(try formation.at("/maximum"),.real(2.25))
        XCTAssertEqual(try fields("put").at("/orm/type"), .array([.string("string"), .string("null")]))
        XCTAssertEqual(try fields("put").at("/solid/type"), .string("boolean"))
        XCTAssertEqual(try fields("put").at("/ballast/type"), .array([.string("number"), .string("null")]))
        XCTAssertEqual(try fields("put").at("/ballast/minimum"), .integer(0))
        XCTAssertEqual(try fields("put").at("/ballast/maximum"), .integer(1))
        XCTAssertEqual(try fields("put").at("/buoyancy/maximum"), .integer(20))
        XCTAssertEqual(try fields("put").at("/waveDamping/maximum"), .integer(4))
        XCTAssertEqual(try fields("put").at("/radiusOfGyration/maxItems"), .integer(3))
        XCTAssertEqual(try fields("put").at("/vibration/properties/modes/maximum"), .integer(24))
        XCTAssertEqual(try fields("constraint").at("/link/properties/swingDamping/minimum"), .integer(0))
        XCTAssertEqual(try fields("sound").at("/oceanContacts/items/type"), .string("string"))
        XCTAssertEqual(try fields("pick").at("/uv/items/maximum"), .integer(1))
        let steps = try fields("mission")
        XCTAssertEqual(try steps.at("/steps/items/required"), .array([.string("target"), .string("title")]))
        XCTAssertEqual(try steps.at("/steps/items/additionalProperties"), .bool(false))
        XCTAssertEqual(try steps.at("/steps/items/properties/radius/minimum"), .real(0.05))
        XCTAssertEqual(try steps.at("/steps/items/properties/automatic/type"), .string("boolean"))
        XCTAssertEqual(try steps.at("/steps/items/properties/reveal/type"), .array([.string("string"), .string("null")]))
        XCTAssertEqual(try fields("sound").at("/seconds/maximum"), .integer(30))
        XCTAssertEqual(try fields("sound").at("/waterOnly/type"), .string("boolean"))
        XCTAssertEqual(try fields("renderMovie").at("/shutter/type"), .string("number"))
        XCTAssertEqual(try fields("renderMovie").at("/shutter/maximum"), .integer(360))
        let reach = try XCTUnwrap(fields("cutscene").at("/timeline/properties/reaches/additionalProperties/items"))
        XCTAssertEqual(try reach.at("/properties/joint/type"), .string("string"))
        XCTAssertEqual(try reach.at("/properties/end/type"), .string("string"))
        XCTAssertEqual(try reach.at("/properties/target/minItems"), .integer(3))
        XCTAssertEqual(try reach.at("/properties/pole/maxItems"), .integer(3))
        XCTAssertEqual(try reach.at("/properties/keys/items/properties/weight/maximum"), .integer(1))
        XCTAssertEqual(try reach.at("/properties/keys/items/additionalProperties"), .bool(false))
    }

    func testMissionToolErrorsRecoverAndAudioMatchesWorkspacePreview() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var server = MCPServer(session: session)
        func call(_ name: String, _ args: String = "{}") throws -> JSON {
            let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(args)}}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(request.utf8))))
        }
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        _ = try call("reset", #"{"terrain":false}"#)
        _ = try call("put", #"{"name":"post"}"#)
        _ = try call("view", #"{"mode":"firstPerson","feet":[0,0,0]}"#)
        let edit = try call("mission", #"{"title":"Test","steps":[{"target":"post","title":"Read","reveal":null}]}"#)
        XCTAssertEqual(try edit.at("/result/isError"), .bool(false))
        let bad = try call("mission", #"{"title":"Bad","steps":[{"target":"post","title":"Read","op":"reset"}]}"#)
        XCTAssertEqual(try bad.at("/result/isError"), .bool(true))
        let finish = try call("interact")
        guard case .string(let text) = try finish.at("/result/content/0/text") else { return XCTFail("Missing mission status") }
        XCTAssertEqual(try JSONDecoder().decode(JSON.self, from: Data(text.utf8)).at("/result/finished"), .bool(true))
        let audio = try call("sound", #"{"path":"audio.wav","seconds":0.05}"#)
        XCTAssertEqual(try audio.at("/result/content/1/type"), .string("audio"))
        XCTAssertEqual(try audio.at("/result/content/1/mimeType"), .string("audio/wav"))
        guard case .string(let base64) = try audio.at("/result/content/1/data") else { return XCTFail("Missing audio") }
        XCTAssertEqual(Data(base64Encoded: base64), try Data(contentsOf: root.appendingPathComponent("audio.wav")))
        let small = try call("sound", #"{"path":"batch.wav","includeMedia":false,"seconds":0.05}"#)
        XCTAssertEqual(try small.at("/result/isError"), .bool(false))
        XCTAssertNil(try small.at("/result/content/1"))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("batch.wav")), Data(base64Encoded: base64))

        let failed = try call("render", #"{"includeMedia":"no","png":"invalid.png"}"#)
        XCTAssertEqual(try failed.at("/error/code"), .integer(-32602))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("invalid.png").path))
        let batch = try call("render", #"{"includeMedia":false,"width":40,"height":40,"png":"first.png"}"#)
        XCTAssertEqual(try batch.at("/result/isError"), .bool(false))
        XCTAssertNil(try batch.at("/result/content/1"))
        let visual = try call("render", #"{"width":40,"height":40}"#)
        guard case .string(let image) = try visual.at("/result/content/1/data") else { return XCTFail("Missing image") }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("first.png")), Data(base64Encoded: image))
        let invalid = try call("sound", #"{"path":"audio.wav","seconds":-1}"#)
        XCTAssertEqual(try invalid.at("/result/isError"), .bool(true))
        XCTAssertNil(try invalid.at("/result/content/1"))

        server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}"#.utf8))
        let legacy = try call("sound", #"{"path":"legacy.wav","seconds":0.05}"#)
        XCTAssertEqual(try legacy.at("/result/isError"), .bool(false))
        XCTAssertNil(try legacy.at("/result/content/1"), "Legacy MCP clients only support text and images")
    }

    func testPreviewReflectsEditedWorldAndErrorsRecover() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        let server = MCPServer(session: session)
        func send(_ method: String, _ params: String) throws -> JSON {
            let line = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(params)}"#
            let reply = try XCTUnwrap(server.execute(Data(line.utf8)))
            return try JSONDecoder().decode(JSON.self, from: reply)
        }
        let initResponse = try send("initialize", #"{"protocolVersion":"2025-06-18"}"#)
        XCTAssertEqual(try initResponse.at("/result/protocolVersion"), .string("2025-06-18"))
        XCTAssertNil(try server.execute(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)))
        let denied = try send("tools/call", #"{"name":"build"}"#)
        XCTAssertEqual(try denied.at("/result/isError"), .bool(true))
        _ = try send("tools/call", #"{"name":"reset","arguments":{"terrain":false}}"#)
        _ = try send("tools/call", #"{"name":"put","arguments":{"name":"light","position":[0,0,-2],"color":[0,0,0],"emission":[9,0,0]}}"#)
        let tree = try send("tools/call", #"{"name":"sceneGraph","arguments":{"query":"LIGHT","offset":0,"limit":1}}"#)
        guard case .string(let body) = try tree.at("/result/content/0/text") else { return XCTFail("Missing scene graph") }
        XCTAssertEqual(try JSONDecoder().decode(JSON.self, from: Data(body.utf8)).at("/result/nodes/0/id"), .string("light"))
        let render = try send("tools/call", #"{"name":"render","arguments":{"width":65,"height":33}}"#)
        guard case .string(let base64) = try render.at("/result/content/1/data") else { return XCTFail("Expected PNG image") }
        let image = try Texture2D(data: XCTUnwrap(Data(base64Encoded: base64)))
        let center = image.sample(V2(repeating: 0.5), lod: 0)
        XCTAssertGreaterThan(center.x, 0.95)
        XCTAssertLessThan(center.z, 0.1)
    }
}
