import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class TextureGraphCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var session: AgentSession!
    private var project: URL { root.appendingPathComponent("Works") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
        try call(#"{"op":"createProject","path":"Works","remember":false}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult private func call(_ command: String, ok: Bool = true,
                                        file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(command.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(768), as: UTF8.self), file: file, line: line)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try body.at(ok ? "/result" : "/error") ?? .null
    }

    private let tiles = ##"""
    "nodes":{"edge":{"kind":"tiles","count":4,"output":"bevel"},"id":{"kind":"tiles","count":4,"output":"id"},
    "paint":{"kind":"variation","input":"#b04020","id":"id"},"grout":{"kind":"mix","a":"#808080","b":"paint","t":"edge"}},
    "outputs":{"color":"grout","height":"edge","roughness":0.6}
    """##

    func testSchemaDescribesNodesAndOutputs() throws {
        let server = MCPServer(session: session)
        func request(_ method: String, _ parameters: String = "{}") throws -> JSON {
            let json = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(parameters)}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(json.utf8))))
        }
        _ = try request("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try request("tools/list").at("/result/tools") else { return XCTFail("MCP tools missing") }
        let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string("generateTexture") })
        XCTAssertEqual(try tool.at("/inputSchema/properties/size/maximum"), .integer(8192))
        XCTAssertEqual(try tool.at("/inputSchema/required"), .array([.string("name"), .string("nodes"), .string("outputs")]))
        guard case .array(let kinds)? = try tool.at("/inputSchema/properties/nodes/additionalProperties/properties/kind/enum") else {
            return XCTFail("node kinds missing")
        }
        XCTAssertTrue(kinds.contains(.string("cellular")) && kinds.contains(.string("occlusion")) && kinds.count >= 45)
        guard case .string(let text)? = try tool.at("/inputSchema/properties/nodes/description") else { return XCTFail() }
        XCTAssertTrue(text.contains("bricks: brick courses with mortar. count [4,8] ([columns, rows]); bond running|stack|third"), text)
        XCTAssertEqual(try tool.at("/inputSchema/properties/outputs/additionalProperties"), .bool(false))
    }

    func testPreviewGenerateRegisterAndReuse() throws {
        let preview = try call(#"{"op":"generateTexture","name":"Wall","size":8192,"previewOnly":true,\#(tiles)}"#)
        XCTAssertEqual(try preview.at("/maps"), .array(["color", "height", "normal", "orm"].map(JSON.string)))
        XCTAssertEqual(try preview.at("/pixelBytes"), .integer(357_913_940 * 3 + 178_956_970))
        XCTAssertEqual(try preview.at("/seams"), .array([]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("Textures/Wall").path))
        XCTAssertNil(session.game.texture("Wall/color"))

        let made = try call(#"{"op":"generateTexture","name":"Wall","size":64,"seed":5,"surface":"stone",\#(tiles)}"#)
        XCTAssertEqual(try made.at("/assets/Wall~1color/kind"), .string("texture"))
        XCTAssertEqual(try made.at("/assets/Wall~1color/surface"), .string("stone"))
        XCTAssertEqual(try call(#"{"op":"assetInfo","name":"Wall/height"}"#).at("/pixelFormat"), .string("r16_unorm"))
        XCTAssertEqual(try call(#"{"op":"assetInfo","name":"Wall/orm"}"#).at("/asset/kind"), .string("orm"))
        let recipe = try JSONDecoder().decode(TextureGraph.self, from: Data(contentsOf: project.appendingPathComponent("Textures/Wall/material.json")))
        XCTAssertEqual(recipe.seed, 5)
        XCTAssertEqual(recipe.nodes["id"]?.kind, "tiles")
        try call(#"{"op":"put","name":"Slab","material":"Wall"}"#)
        XCTAssertEqual(try call(#"{"op":"assetInfo","name":"Wall/normal"}"#).at("/entities"), .array([.string("Slab")]))
        try call(#"{"op":"generateMesh","name":"Relief","form":"plane","segments":16,"rings":16,"heightMap":"Wall/height","displacement":0.03125}"#)

        // The same recipe reuses the files; a different one needs overwrite.
        let color = project.appendingPathComponent("Textures/Wall/color.png")
        let first = try Data(contentsOf: color)
        try call(#"{"op":"generateTexture","name":"Wall","size":64,"seed":5,"surface":"stone",\#(tiles)}"#)
        let changed = try call(#"{"op":"generateTexture","name":"Wall","size":64,"seed":6,\#(tiles)}"#, ok: false)
        XCTAssertEqual(try changed.at("/code"), .string("fileExists"))
        XCTAssertEqual(try Data(contentsOf: color), first)
        try call(#"{"op":"generateTexture","name":"Wall","size":64,"seed":6,"overwrite":true,\#(tiles)}"#)
        XCTAssertNotEqual(try Data(contentsOf: color), first)
        try call(#"{"op":"save"}"#)
        let reopened = try AgentSession(workspace: root, project: "Works")
        XCTAssertNotNil(reopened.game.texture("Wall/height"))
    }

    func testRejectsBadGraphsWithoutWritingAndWritesSingleMaps() throws {
        let cycle = try call(#"{"op":"generateTexture","name":"Bad","nodes":{"a":{"kind":"invert","input":"b"},"b":{"kind":"blur","input":"a"}},"outputs":{"height":"a"}}"#, ok: false)
        XCTAssertEqual(try cycle.at("/code"), .string("invalidGraph"))
        guard case .string(let message)? = try cycle.at("/message") else { return XCTFail() }
        XCTAssertTrue(message.contains("cycle"), message)
        let nested = try call(#"{"op":"generateTexture","name":"Bad","nodes":{"a":{"kind":"abs","input":{"kind":"noise"}}},"outputs":{"height":"a"}}"#, ok: false)
        guard case .string(let hint)? = try nested.at("/message") else { return XCTFail() }
        XCTAssertTrue(hint.contains(#"node "a" input "input""#), hint)
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("Textures/Bad").path))

        let made = try call(#"{"op":"generateTexture","name":"Ground","width":128,"height":64,"exr":["height"],"nodes":{"n":{"kind":"fractal","scale":[4,2]}},"outputs":{"height":"n"}}"#)
        XCTAssertEqual(try made.at("/files"), .array(["material.json", "height.png", "normal.png", "height.exr"].map { .string("Textures/Ground/" + $0) }))
        XCTAssertNil(session.game.texture("Ground/color"))
        XCTAssertEqual(session.game.texture("Ground/height")?.levels[0].width, 128)
        let layers = try ImageLayers(exr: Data(contentsOf: project.appendingPathComponent("Textures/Ground/height.exr")))
        XCTAssertEqual(layers.width, 128)
        XCTAssertEqual(layers.height, 64)
    }

    func testWorkerDraftsMayGenerateTextures() throws {
        try call(#"{"op":"planWork","tasks":[{"task":"paint","title":"Surface","scopes":["/assets/Brick*","/entities/Wall"]}]}"#)
        try call(#"{"op":"claimWork","worker":"brush"}"#)
        try call(#"{"op":"stageWork","task":"paint","worker":"brush","revision":1,"commands":[{"op":"generateTexture","name":"Brick","size":64,\#(tiles)},{"op":"put","name":"Wall","material":"Brick"}]}"#)
        try call(#"{"op":"stageWork","task":"paint","worker":"brush","revision":2,"submit":true}"#)
        try call(#"{"op":"mergeWork","task":"paint","revision":3}"#)
        XCTAssertNotNil(session.game.texture("Brick/color"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent("Textures/Brick/material.json").path))
    }
}
