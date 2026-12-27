import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class MaterialCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var session: AgentSession!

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

    /// The rendered material, read back through the public GLB exporter.
    private func look(_ id: String) throws -> Material {
        try XCTUnwrap(Model(data: session.game.exportGLB(entity: id), baseURL: root).parts.first?.material)
    }

    func testCreateAssignEditRenameAndDeleteThroughOperations() throws {
        try call(#"{"op":"generateMaterial","name":"Rust","pattern":"paintedSteel","size":64}"#)
        let made = try call(#"{"op":"material","action":"set","name":"Hull","base":"steel","color":[0.2,0.3,0.4],"texture":"Rust/color"}"#)
        XCTAssertEqual(try made.at("/metallic"), .integer(1))
        XCTAssertEqual(try made.at("/physicalMaterial"), .string("metal"))
        try call(#"{"op":"material","action":"set","name":"steel","color":[1,1,1]}"#, ok: false)
        try call(#"{"op":"material","action":"set","name":"Bad","texture":"Missing"}"#, ok: false)
        try call(#"{"op":"material","action":"set","name":"Bad","roughness":3}"#, ok: false)
        try call(#"{"op":"put","name":"A","visualMaterial":"Hull"}"#)
        try call(#"{"op":"put","name":"B","position":[2,0,0]}"#)
        try call(#"{"op":"put","name":"C","visualMaterial":"Nope"}"#, ok: false)
        try call(#"{"op":"material","action":"assign","name":"Hull","entities":["B"],"keepOverrides":false}"#)
        XCTAssertEqual(try call(#"{"op":"material","action":"users","name":"Hull"}"#), .array([.string("A"), .string("B")]))
        try call(#"{"op":"material","action":"set","name":"Hull","roughness":0.15}"#)
        try call(#"{"op":"assert","path":"/visualMaterials/Hull/roughness","equals":0.15}"#)
        XCTAssertEqual(try look("B").roughness, 0.15)
        try call(#"{"op":"material","action":"remove","name":"Hull"}"#, ok: false)
        try call(#"{"op":"material","action":"rename","name":"Hull","to":"Shell"}"#)
        try call(#"{"op":"assert","path":"/entities/A/visualMaterial","equals":"Shell"}"#)
        let listing = try call(#"{"op":"material","action":"list"}"#)
        XCTAssertEqual(try listing.at("/users/Shell"), .array([.string("A"), .string("B")]))
        XCTAssertNotNil(try listing.at("/presets/0"))
        try call(#"{"op":"material","action":"assign","name":null,"entities":["A","B"]}"#)
        try call(#"{"op":"material","action":"remove","name":"Shell"}"#)
        try call(#"{"op":"material","action":"get","name":"Shell"}"#, ok: false)
        try call(#"{"op":"material","action":"rename","name":"Shell","to":"X","color":[1,1,1]}"#, ok: false)
    }

    func testBoxProjectionsTakeABlendOnObjectsAndMaterials() throws {
        try call(#"{"op":"generateMaterial","name":"Stone","pattern":"granite","size":64}"#)
        let uv = #""uv":{"projection":"box","scale":[2,2],"blend":0.25}"#
        try call(#"{"op":"put","name":"A","texture":"Stone/color",\#(uv)}"#)
        try call(#"{"op":"assert","path":"/entities/A/uv/blend","equals":0.25}"#)
        try call(#"{"op":"material","action":"set","name":"Rock","texture":"Stone/color",\#(uv)}"#)
        try call(#"{"op":"assert","path":"/visualMaterials/Rock/uv/blend","equals":0.25}"#)
        for field in [#"{"projection":"planar","blend":0.2}"#, #"{"blend":0.2}"#, #"{"projection":"box","blend":0.6}"#,
                      #"{"projection":"box","blend":-0.1}"#] {
            try call(#"{"op":"put","name":"A","uv":\#(field)}"#, ok: false)
            try call(#"{"op":"material","action":"set","name":"Rock","uv":\#(field)}"#, ok: false)
        }
        try call(#"{"op":"put","name":"A","uv":{"projection":"box"}}"#)
        XCTAssertEqual(session.game.entities["A"]?.uv, UVMapping(projection: .box))

        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let listed = try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8))))
        guard case .array(let tools) = try listed.at("/result/tools") else { return XCTFail("Missing tools") }
        for name in ["put", "material"] {
            let blend = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }?.at("/inputSchema/properties/uv/properties/blend"))
            XCTAssertEqual(try JSONDecoder().decode(Double.self, from: JSONEncoder().encode(XCTUnwrap(blend.at("/minimum")))), 0)
            XCTAssertEqual(try JSONDecoder().decode(Double.self, from: JSONEncoder().encode(XCTUnwrap(blend.at("/maximum")))), 0.5)
        }
    }

    func testExtractPersistsWithTheProjectAndReloads() throws {
        try call(#"{"op":"put","name":"Lamp","color":[0.9,0.8,0.1],"emission":[3,2,1],"roughness":0.25,"shading":"glass"}"#)
        let extracted = try call(#"{"op":"material","action":"extract","name":"Amber","entity":"Lamp"}"#)
        XCTAssertEqual(try extracted.at("/shading"), .string("glass"))
        try call(#"{"op":"assert","path":"/entities/Lamp/visualMaterial","equals":"Amber"}"#)
        try call(#"{"op":"assert","path":"/entities/Lamp/roughness","equals":0.7}"#)
        try call(#"{"op":"save"}"#)
        let path = try XCTUnwrap(session.link?.scene)
        try call(#"{"op":"reset"}"#)
        try call(#"{"op":"load","path":"\#(path)"}"#)
        try call(#"{"op":"assert","path":"/visualMaterials/Amber/emission/0","equals":3}"#)
        XCTAssertEqual(try look("Lamp").kind, .glass)
        XCTAssertEqual(try look("Lamp").roughness, 0.25)
    }

    func testAdvancedShaderGraphPortableGLBAndAtomicEdits() throws {
        try call(#"{"op":"material","action":"set","name":"Wet","shaderGraph":{"bakeSize":64,"nodes":{"light":{"kind":"color","value":[1,0.25,0.125]},"wet":{"kind":"scalar","value":0.5},"angle":{"kind":"facing"},"drops":{"kind":"noise","frequency":5}},"outputs":{"color":"light","emission":"light","bump":"drops","opacity":"wet","transmission":"wet","roughness":"angle"}}}"#)
        try call(#"{"op":"put","name":"Lamp","mesh":"sphere","visualMaterial":"Wet"}"#)
        let report = try call(#"{"op":"material","action":"shaderInfo","name":"Wet"}"#)
        guard case .array(let notes) = report else { return XCTFail("Expected capability diagnostics") }
        XCTAssertGreaterThan(notes.count, 1)
        try call(#"{"op":"material","action":"set","name":"Wet","shaderInputs":{"wet":{"value":0.75},"drops":{"uv":"light"}}}"#, ok: false)
        let old = try call(#"{"op":"material","action":"get","name":"Wet"}"#)
        XCTAssertEqual(try old.at("/shaderGraph/nodes/wet/value"), .real(0.5))
        try call(#"{"op":"material","action":"set","name":"Wet","shaderInputs":{"drops":{"frequency":3}}}"#)
        let updated = try call(#"{"op":"material","action":"get","name":"Wet"}"#)
        XCTAssertEqual(try updated.at("/shaderGraph/bakeSize"), .integer(64))
        let portable = try look("Lamp")
        XCTAssertNotNil(portable.albedo)
        XCTAssertNotNil(portable.normalMap)
        XCTAssertNotNil(portable.emissionMap)
        XCTAssertNotNil(portable.orm)
        XCTAssertNotNil(portable.opacityMap)
        XCTAssertNotNil(portable.transmissionMap)
        XCTAssertGreaterThan(portable.emission.x, 0)
        XCTAssertNil(portable.shader)
    }

    func testShaderGraphAgentRoundTripAndAtomicInputEdits() throws {
        try call(#"{"op":"material","action":"set","name":"Panel","shaderGraph":{"nodes":{"bands":{"kind":"wave","frequency":6},"r":{"kind":"scalar","value":0.1},"finish":{"kind":"add","a":"bands","b":"r"}},"outputs":{"roughness":"finish"}}}"#)
        try call(#"{"op":"put","name":"Part","visualMaterial":"Panel"}"#)
        let initial = try call(#"{"op":"material","action":"get","name":"Panel"}"#)
        XCTAssertEqual(try initial.at("/shaderGraph/nodes/bands/frequency"), .integer(6))
        try call(#"{"op":"material","action":"set","name":"Panel","shaderInputs":{"bands":{"frequency":3},"finish":{"a":"finish"}}}"#, ok: false)
        try call(#"{"op":"material","action":"set","name":"Panel","shaderInputs":{"r":{"unknown":null}}}"#, ok: false)
        try call(#"{"op":"material","action":"set","name":"Panel","shaderGraph":{"nodes":{"im":{"kind":"image","texture":"Missing"}},"outputs":{"color":"im"}}}"#, ok: false)
        XCTAssertEqual(try call(#"{"op":"material","action":"get","name":"Panel"}"#), initial)
        try call(#"{"op":"material","action":"set","name":"Panel","shaderInputs":{"bands":{"frequency":3},"finish":{"b":null}}}"#)
        try call(#"{"op":"material","action":"set","name":"Panel","color":[0.8,0.9,1]}"#)
        try call(#"{"op":"save"}"#)
        let path = try XCTUnwrap(session.link?.scene)
        try call(#"{"op":"reset"}"#)
        try call(#"{"op":"load","path":"\#(path)"}"#)
        let edited = try call(#"{"op":"material","action":"get","name":"Panel"}"#)
        XCTAssertEqual(try edited.at("/shaderGraph/nodes/bands/frequency"), .integer(3))
        XCTAssertNil(try edited.at("/shaderGraph/nodes/finish/b"))
        XCTAssertEqual(try edited.at("/shaderGraph/outputs/roughness"), .string("finish"))
        try call(#"{"op":"material","action":"set","name":"Panel","shaderGraph":null}"#)
        XCTAssertNil(session.game.visualMaterials["Panel"]?.shaderGraph)
    }

    func testMCPDescribesMaterialFields() throws {
        let server = MCPServer(session: session)
        func request(_ method: String, _ parameters: String = "{}") throws -> JSON {
            let json = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(parameters)}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(json.utf8))))
        }
        _ = try request("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try request("tools/list").at("/result/tools") else { return XCTFail("No tools") }
        let tool = try XCTUnwrap(tools.first { (try? $0.at("/name")) == .string("material") })
        XCTAssertEqual(try tool.at("/inputSchema/properties/keepOverrides/type"), .string("boolean"))
        XCTAssertEqual(try tool.at("/inputSchema/properties/entities/type"), .string("array"))
    }
}
