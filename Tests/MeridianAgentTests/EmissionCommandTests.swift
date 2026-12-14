import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class EmissionCommandTests: XCTestCase {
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

    /// Stripes that glow at eight times white, and nothing between them.
    private func glow(_ name: String, exr: Bool) -> String {
        ##"{"op":"generateTexture","name":"\##(name)","size":64,\##(exr ? #""exr":["emission"],"# : "")"nodes":{"bars":{"kind":"stripes","count":4},"hot":{"kind":"multiply","a":"bars","b":[8,4,1]}},"outputs":{"color":"#101010","emission":"hot"}}"##
    }

    private func brightest(_ key: String, in game: Game) -> Float {
        game.texture(key)?.levels[0].pixels.reduce(Float(0)) { max($0, $1.x) } ?? -1
    }

    func testSchemaListsEmissionMapAndStrengthOnPutAndMaterial() throws {
        let server = MCPServer(session: session)
        func request(_ method: String, _ parameters: String = "{}") throws -> JSON {
            let json = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(parameters)}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(json.utf8))))
        }
        _ = try request("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try request("tools/list").at("/result/tools") else { return XCTFail("MCP tools missing") }
        for name in ["put", "material"] {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) })
            XCTAssertEqual(try tool.at("/inputSchema/properties/emissionStrength/maximum"), .integer(65504), name)
            XCTAssertNotNil(try tool.at("/inputSchema/properties/emissionMap"), name)
        }
    }

    func testMaterialSetBindsItsEmissionMapAndPutAndMaterialEditIt() throws {
        try call(glow("Neon", exr: false))
        try call(#"{"op":"put","name":"Sign","material":"Neon"}"#)
        try call(#"{"op":"assert","path":"/entities/Sign/emissionMap","equals":"Neon/emission"}"#)
        XCTAssertEqual(try call(#"{"op":"assetInfo","name":"Neon/emission"}"#).at("/entities"), .array([.string("Sign")]))
        let lit = try XCTUnwrap(session.game.scene().draws.first?.material)
        XCTAssertNotNil(lit.emissionMap)
        XCTAssertEqual(lit.emission, V3(repeating: 1))

        try call(#"{"op":"put","name":"Sign","emissionStrength":6,"emission":[1,0.5,0]}"#)
        XCTAssertEqual(try XCTUnwrap(session.game.scene().draws.first?.material).emission, V3(6, 3, 0))
        try call(#"{"op":"put","name":"Sign","emissionStrength":-1}"#, ok: false)
        try call(#"{"op":"put","name":"Sign","emissionStrength":70000}"#, ok: false)
        try call(#"{"op":"put","name":"Sign","emissionMap":"Missing/emission"}"#, ok: false)
        try call(#"{"op":"put","name":"Sign","emissionMap":"Neon/normal"}"#, ok: false)

        try call(#"{"op":"material","action":"set","name":"Tube","emissionMap":"Neon/emission","emissionStrength":3}"#)
        try call(#"{"op":"assert","path":"/visualMaterials/Tube/emissionStrength","equals":3}"#)
        try call(#"{"op":"material","action":"set","name":"Tube","emissionStrength":-2}"#, ok: false)
        try call(#"{"op":"material","action":"set","name":"Tube","emissionMap":"Nope"}"#, ok: false)
        try call(#"{"op":"put","name":"Lamp","position":[3,0,0],"visualMaterial":"Tube"}"#)
        let lamp = try XCTUnwrap(Model(data: session.game.exportGLB(entity: "Lamp"), baseURL: root).parts.first?.material)
        XCTAssertNotNil(lamp.emissionMap)
        XCTAssertEqual(lamp.emission, V3(repeating: 3))

        // Cleared fields leave the saved scene, as for a scene that never used them.
        try call(#"{"op":"put","name":"Sign","emissionMap":null,"emissionStrength":null,"emission":[0,0,0]}"#)
        try call(#"{"op":"material","action":"set","name":"Tube","emissionMap":null,"emissionStrength":null}"#)
        let saved = String(decoding: try session.game.save(), as: UTF8.self)
        XCTAssertFalse(saved.contains("emissionMap") || saved.contains("emissionStrength"), saved)
    }

    func testFloatEmissionMapSurvivesSaveAndReopenAndOutshinesItsPNG() throws {
        let made = try call(glow("Hot", exr: true))
        guard case .array(let files)? = try made.at("/files") else { return XCTFail("files missing") }
        XCTAssertTrue(files.contains(.string("Textures/Hot/emission.exr")) && files.contains(.string("Textures/Hot/emission.png")))
        XCTAssertEqual(brightest("Hot/emission", in: session.game), 8, accuracy: 0.01)
        // The panel fills the view, so the frame's mean is the map's own brightness.
        try call(#"{"op":"put","name":"Panel","position":[0,0,-2],"scale":[8,8,0.1],"material":"Hot"}"#)
        try call(#"{"op":"environment","sunColor":[0,0,0],"fogDensity":0}"#)
        try call(#"{"op":"camera","position":[0,0,0],"yaw":0,"pitch":0}"#)
        let render = #"{"op":"render","width":48,"height":32,"samples":4,"bounces":1}"#
        func luminance(_ result: JSON) throws -> Double {
            switch try result.at("/meanLuminance") {
            case .real(let value)?: return value
            case .integer(let value)?: return Double(value)
            default: XCTFail("no luminance in \(result)"); return 0
            }
        }
        let bright = try luminance(call(render))
        try call(#"{"op":"save"}"#)
        let path = try XCTUnwrap(session.link?.scene)

        let reopened = try AgentSession(workspace: root)
        XCTAssertTrue(try reopened.execute(Data(#"{"op":"linkProject","path":"Works","remember":false}"#.utf8)).ok)
        XCTAssertEqual(brightest("Hot/emission", in: reopened.game), 8, accuracy: 0.01, path)
        XCTAssertEqual(reopened.game.entities["Panel"]?.emissionMap, "Hot/emission")

        // The same set from its PNG stops at one, so the room is far darker.
        try call(#"{"op":"asset","name":"Clamped","kind":"texture","path":"Textures/Hot/emission.png"}"#)
        XCTAssertLessThanOrEqual(brightest("Clamped", in: session.game), 1)
        try call(#"{"op":"put","name":"Panel","emissionMap":"Clamped"}"#)
        let clamped = try luminance(call(render))
        XCTAssertGreaterThan(bright, clamped * 3)
    }

    func testWorkerDraftCarriesAFloatEmissionMap() throws {
        try call(#"{"op":"planWork","tasks":[{"task":"sign","title":"Sign","scopes":["/assets/Tube*","/entities/Sign"]}]}"#)
        try call(#"{"op":"claimWork","worker":"spark"}"#)
        try call(#"{"op":"stageWork","task":"sign","worker":"spark","revision":1,"commands":[\#(glow("Tube", exr: true)),{"op":"put","name":"Sign","material":"Tube"}]}"#)
        try call(#"{"op":"stageWork","task":"sign","worker":"spark","revision":2,"submit":true}"#)
        try call(#"{"op":"mergeWork","task":"sign","revision":3}"#)
        XCTAssertEqual(brightest("Tube/emission", in: session.game), 8, accuracy: 0.01)
        XCTAssertEqual(session.game.entities["Sign"]?.emissionMap, "Tube/emission")
        for file in ["emission.exr", "emission.png", "material.json"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent("Textures/Tube/" + file).path), file)
        }
    }
}
