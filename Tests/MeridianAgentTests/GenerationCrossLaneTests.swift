import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// A script that makes its own surface, light and motion in one project, with nothing imported.
final class GenerationCrossLaneTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var project: URL { root.appendingPathComponent("Works") }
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

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: project.appendingPathComponent(path).path)
    }

    func testAGeneratedSurfaceLightAndMoveRenderSaveAndReopenTogether() throws {
        try call(#"{"op":"reset","terrain":false}"#)
        // A surface from a graph, with a height map that displaces a generated mesh.
        try call(#"""
        {"op":"generateTexture","name":"Pebble","size":128,"seed":5,"nodes":{
          "cells":{"kind":"cellular","scale":6,"output":"f1"},
          "tone":{"kind":"ramp","input":"cells","stops":[[0,"#5a5148"],[1,"#b9ad9c"]]}},
         "outputs":{"color":"tone","height":"cells","roughness":0.8}}
        """#)
        XCTAssertTrue(exists("Textures/Pebble/height.png"))
        try call(#"{"op":"generateMesh","name":"PebbleTile","form":"plane","span":[4,4],"segments":48,"rings":48,"heightMap":"Pebble/height","displacement":0.08}"#)
        try call(#"{"op":"put","name":"Floor","mesh":"PebbleTile","material":"Pebble","position":[0,0,-4]}"#)
        try call(#"{"op":"put","name":"Ball","mesh":"sphere","position":[0,1,-4],"scale":[0.4,0.4,0.4]}"#)

        // Light from a generated environment.
        let sky = try call(#"{"op":"generateEnvironment","name":"Dusk","width":256,"sky":{"turbidity":3},"sun":{"elevation":12,"azimuth":40}}"#)
        XCTAssertEqual(try sky.at("/skyLight/map"), .string("Dusk"))
        try call(#"{"op":"environment","skyLight":{"map":"Dusk"},"sunColor":[0,0,0],"fogDensity":0}"#)

        // Motion from a recipe.
        try call(#"{"op":"cutscene","name":"Bounce","timeline":{"duration":120,"cameras":[{"tick":0,"position":[0,1.2,2],"target":"Ball","fovY":0.8}]}}"#)
        let keys = try call(#"{"op":"generateTrack","sequence":"Bounce","target":"entity:Ball","path":"position","recipe":{"kind":"bounce","from":[0,2,-4],"floor":0.4,"restitution":0.6}}"#)
        XCTAssertNotEqual(keys, .null)

        // The set, seen from the ball's place, becomes a second environment.
        let hall = try call(#"{"op":"captureEnvironment","name":"Set","position":[0,1,-4],"width":256,"samples":4,"exclude":["Ball"]}"#)
        XCTAssertEqual(try hall.at("/skyLight/map"), .string("Set"))
        try call(#"{"op":"environment","skyLight":{"map":"Set"},"sunColor":[0,0,0],"fogDensity":0}"#)
        try call(#"{"op":"render","width":96,"height":54,"samples":4,"bounces":2,"png":"Renders/all.png"}"#)
        XCTAssertTrue(exists("Renders/all.png"))

        // Everything survives a save and a reopen.
        try call(#"{"op":"save"}"#)
        let path = try XCTUnwrap(session.link?.scene)
        try call(#"{"op":"reset"}"#)
        try call(#"{"op":"load","path":"\#(path)"}"#)
        XCTAssertNotNil(session.game.meridianAssets["Dusk"]?.recipe)
        XCTAssertNotNil(session.game.meridianAssets["Set"])
        XCTAssertNotNil(session.game.meridianAssets["Pebble/color"])
        XCTAssertNotNil(session.game.entities["Ball"])
        try call(#"{"op":"render","width":96,"height":54,"samples":2,"bounces":2,"png":"Renders/again.png"}"#)
    }

    func testEveryGeneratorIsInTheToolList() throws {
        let server = MCPServer(session: session)
        func request(_ method: String, _ parameters: String = "{}") throws -> JSON {
            let json = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(parameters)}"#
            return try JSONDecoder().decode(JSON.self, from: XCTUnwrap(server.execute(Data(json.utf8))))
        }
        _ = try request("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try request("tools/list").at("/result/tools") else { return XCTFail("MCP tools missing") }
        for name in ["generateTexture", "generateEnvironment", "captureEnvironment", "generateTrack", "generateClip", "bakeMotion"] {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, "\(name) is missing")
            XCTAssertEqual(try tool.at("/inputSchema/type"), .string("object"), name)
        }
    }
}
