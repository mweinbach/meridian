import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class AdaptiveAndLightLinkAgentTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        session = try AgentSession(workspace: workspace)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: workspace)
    }

    @discardableResult
    private func run(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(json.utf8))
        let text = String(decoding: reply.response, as: UTF8.self)
        XCTAssertEqual(reply.ok, ok, "\(json)\n\(text.prefix(800))", file: file, line: line)
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    func testAdaptiveRenderPreviewAndJobAndMetricsOmission() throws {
        try run(#"{"op":"createProject","path":"Proj"}"#)
        try run(#"{"op":"reset","terrain":false}"#)
        try run(#"{"op":"put","name":"box","mesh":"cube","position":[0,0.5,-3],"color":[0.7,0.3,0.2]}"#)

        // Non-adaptive omits averageSamples and convergedFraction.
        let plain = try run(#"{"op":"render","backend":"software","width":32,"height":24,"samples":4}"#)
        XCTAssertNil(try plain.at("/result/averageSamples"))
        XCTAssertNil(try plain.at("/result/convergedFraction"))

        // Raster rejects noiseThreshold.
        try run(#"{"op":"render","backend":"software","width":32,"height":24,"noiseThreshold":0.05}"#, ok: false)
        // minSamples without noiseThreshold is rejected.
        try run(#"{"op":"render","backend":"software","width":32,"height":24,"samples":16,"minSamples":4}"#, ok: false)
        // Out of range rejected.
        try run(#"{"op":"render","backend":"software","width":32,"height":24,"samples":16,"noiseThreshold":2.0}"#, ok: false)
        try run(#"{"op":"render","backend":"software","width":32,"height":24,"samples":16,"noiseThreshold":0.05,"minSamples":32}"#, ok: false)

        // Adaptive populates averageSamples and convergedFraction and is deterministic.
        let a1 = try run(#"{"op":"render","backend":"software","width":32,"height":24,"samples":32,"noiseThreshold":0.02,"minSamples":4}"#)
        let a2 = try run(#"{"op":"render","backend":"software","width":32,"height":24,"samples":32,"noiseThreshold":0.02,"minSamples":4}"#)
        XCTAssertEqual(try a1.at("/result/fingerprint"), try a2.at("/result/fingerprint"))
        guard case .real(let avg) = try a1.at("/result/averageSamples"),
              case .real(let conv) = try a1.at("/result/convergedFraction") else {
            return XCTFail("Expected averageSamples and convergedFraction in adaptive render reply")
        }
        XCTAssertGreaterThanOrEqual(avg, 4.0)
        XCTAssertLessThan(avg, 32.0)
        XCTAssertGreaterThan(conv, 0.0)

        // previewAsset supports noiseThreshold and minSamples.
        let prev = try run(#"{"op":"previewAsset","name":"cube","width":32,"height":32,"samples":16,"noiseThreshold":0.03,"minSamples":4}"#)
        XCTAssertNotNil(try prev.at("/result/averageSamples"))
        try run(#"{"op":"previewAsset","name":"cube","width":32,"height":32,"noiseThreshold":0.03}"#, ok: false)

        // renderJob accepts all 14 passes and adaptive sampling.
        let allPasses = RenderPass.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        let jobRes = try run(#"{"op":"renderJob","job":{"items":[{"output":"Renders/all.####.exr","renderer":"cpuPath","width":32,"height":24,"samples":8,"noiseThreshold":0.05,"minSamples":4,"ticks":2,"fps":30,"passes":["# + allPasses + #"]}]}}"#)
        XCTAssertEqual(try jobRes.at("/result/written"), .integer(1))
        let exrURL = workspace.appendingPathComponent("Proj/Renders/all.0001.exr")
        let layers = try ImageLayers(exr: Data(contentsOf: exrURL))
        for pass in RenderPass.allCases {
            for ch in pass.channels {
                XCTAssertNotNil(layers.channels[ch], "Missing EXR channel \(ch)")
            }
        }
    }

    func testLightLinkingCommandsAndMCPSchemas() throws {
        try run(#"{"op":"reset","terrain":false}"#)
        try run(#"{"op":"put","name":"hero","mesh":"cube","position":[-1,0.5,0]}"#)
        try run(#"{"op":"put","name":"prop","mesh":"cube","position":[1,0.5,0]}"#)
        try run(#"{"op":"setCollection","name":"heroes","entities":["hero"]}"#)
        try run(#"{"op":"put","name":"key","mesh":"cube","position":[0,3,2],"hidden":true}"#)

        try run(#"{"op":"setAreaLight","name":"key","includeCollections":["heroes"]}"#)
        XCTAssertEqual(session.game.entities["key"]?.areaLight?.includeCollections, ["heroes"])
        // Overlap rejected.
        try run(#"{"op":"setAreaLight","name":"key","includeCollections":["heroes"],"excludeCollections":["heroes"]}"#, ok: false)
        // Duplicate rejected.
        try run(#"{"op":"setAreaLight","name":"key","includeCollections":["heroes","heroes"]}"#, ok: false)
        // Reset via null.
        try run(#"{"op":"setAreaLight","name":"key","includeCollections":null}"#)
        XCTAssertNil(session.game.entities["key"]?.areaLight?.includeCollections)

        // PointLight include/exclude on environment and entity fixture.
        try run(#"{"op":"environment","lights":[{"position":[0,3,2],"intensity":20,"excludeCollections":["heroes"]}]}"#)
        XCTAssertEqual(session.game.environment.lights.first?.excludeCollections, ["heroes"])
        try run(#"{"op":"environment","lights":[{"position":[0,3,2],"intensity":20,"includeCollections":[" "]}]}"#, ok: false)
        try run(#"{"op":"put","name":"lamp","mesh":"cube","position":[0,2,0],"light":{"position":[0,0,0],"intensity":10,"includeCollections":["heroes"]}}"#)
        XCTAssertEqual(session.game.entities["lamp"]?.light?.includeCollections, ["heroes"])

        // 33rd linked light rejected atomically via environment.
        let lights33 = (0..<33).map { i in
            #"{"position":[\#(i),2,0],"intensity":10,"includeCollections":["heroes"]}"#
        }.joined(separator: ",")
        try run(#"{"op":"environment","lights":["# + lights33 + #"]}"#, ok: false)
        XCTAssertEqual(session.game.environment.lights.count, 1)

        // MCP schema checks.
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let req = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
        let respData = try XCTUnwrap(server.execute(Data(req.utf8)))
        let resp = try JSONDecoder().decode(JSON.self, from: respData)
        guard case .array(let tools) = try resp.at("/result/tools") else {
            return XCTFail("Expected tools array")
        }
        func toolSchema(_ name: String) -> JSON? {
            tools.first { (try? $0.at("/name")) == .string(name) }
        }
        let renderTool = try XCTUnwrap(toolSchema("render"))
        XCTAssertNotNil(try renderTool.at("/inputSchema/properties/noiseThreshold"))
        XCTAssertNotNil(try renderTool.at("/inputSchema/properties/minSamples"))

        let previewTool = try XCTUnwrap(toolSchema("previewAsset"))
        XCTAssertNotNil(try previewTool.at("/inputSchema/properties/noiseThreshold"))
        XCTAssertNotNil(try previewTool.at("/inputSchema/properties/minSamples"))

        let areaTool = try XCTUnwrap(toolSchema("setAreaLight"))
        XCTAssertNotNil(try areaTool.at("/inputSchema/properties/includeCollections"))
        XCTAssertNotNil(try areaTool.at("/inputSchema/properties/excludeCollections"))

        let jobTool = try XCTUnwrap(toolSchema("renderJob"))
        let itemProps = try XCTUnwrap(jobTool.at("/inputSchema/properties/job/properties/items/items/properties"))
        XCTAssertNotNil(try itemProps.at("/noiseThreshold"))
        XCTAssertNotNil(try itemProps.at("/minSamples"))
        guard case .array(let passEnum) = try itemProps.at("/passes/items/enum") else {
            return XCTFail("Expected passes enum")
        }
        XCTAssertEqual(passEnum.count, RenderPass.allCases.count)
    }
}
