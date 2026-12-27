import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class SmokeAgentTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workspace)
    }

    private func run(_ session: AgentSession, _ json: String) throws -> (ok: Bool, body: JSON) {
        let reply = try session.execute(Data(json.utf8))
        let decoded = try JSONDecoder().decode(JSON.self, from: reply.response)
        return (reply.ok, decoded)
    }

    func testExtendedSmokeResolutionAndBudgetRefusals() throws {
        let session = try AgentSession(workspace: workspace)
        XCTAssertTrue(try run(session, #"{"op":"reset","terrain":false}"#).ok)
        XCTAssertTrue(try run(session, #"{"op":"put","name":"dom","mesh":"cube","position":[0,0,0]}"#).ok)
        XCTAssertTrue(try run(session, #"{"op":"setSmokeVolume","name":"dom","resolution":[256,128,128],"kind":"fireAndSmoke"}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"setSmokeVolume","name":"dom","pressureIterations":33}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"setSmokeVolume","name":"dom","resolution":[257,8,8]}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"setSmokeVolume","name":"dom","resolution":[256,256,65]}"#).ok)
        XCTAssertEqual(session.game.entities["dom"]?.smokeVolume?.resolution, [256, 128, 128])
        let report = try run(session, #"{"op":"smokeReport","name":"dom"}"#)
        XCTAssertTrue(report.ok)
        XCTAssertEqual(try report.body.at("/result/resolution/0"), .integer(256))
        XCTAssertEqual(try report.body.at("/result/maximumPressureIterations"), .integer(32))
        XCTAssertEqual(try report.body.at("/result/estimatedSolverBytes"),
                       .integer(SmokeVolume(resolution: [256, 128, 128]).solverBytes))
        XCTAssertEqual(try report.body.at("/result/stepTick"), .integer(0))
        XCTAssertFalse(try run(session, #"{"op":"smokeReport","name":"dom","ticks":2}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"smokeSample","points":[[0,0,0]],"ticks":2}"#).ok)
        XCTAssertEqual(session.game.tick, 0)
    }

    func testSmokeCommandsAndQueries() throws {
        let session = try AgentSession(workspace: workspace)
        XCTAssertTrue(try run(session, #"{"op":"reset","terrain":false}"#).ok)
        XCTAssertTrue(try run(session, #"{"op":"put","name":"dom","mesh":"cube","position":[0,2,0],"scale":[3,4,3]}"#).ok)
        XCTAssertTrue(try run(session, #"{"op":"setSmokeVolume","name":"dom","resolution":[16,20,16],"kind":"fireAndSmoke","buoyancy":3.0,"closedFloor":true,"temperatureRange":[900,3400]}"#).ok)
        XCTAssertEqual(session.game.entities["dom"]?.smokeVolume?.resolution, [16, 20, 16])
        XCTAssertEqual(session.game.entities["dom"]?.smokeVolume?.kind, .fireAndSmoke)

        // Clear optional nullable fields.
        XCTAssertTrue(try run(session, #"{"op":"setSmokeVolume","name":"dom","dragStrength":12.5}"#).ok)
        XCTAssertEqual(session.game.entities["dom"]?.smokeVolume?.dragStrength, 12.5)
        XCTAssertFalse(try run(session, #"{"op":"setSmokeVolume","name":"dom","dragStrength":-1}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"setSmokeVolume","name":"dom","dragStrength":150}"#).ok)
        XCTAssertTrue(try run(session, #"{"op":"setSmokeVolume","name":"dom","closedFloor":null,"temperatureRange":null,"dragStrength":null}"#).ok)
        XCTAssertNil(session.game.entities["dom"]?.smokeVolume?.closedFloor)
        XCTAssertNil(session.game.entities["dom"]?.smokeVolume?.temperatureRange)
        XCTAssertNil(session.game.entities["dom"]?.smokeVolume?.dragStrength)

        // Validation refusal.
        XCTAssertFalse(try run(session, #"{"op":"setSmokeVolume","name":"dom","resolution":[4,16,16]}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"setSmokeVolume","name":"dom","anisotropy":0.99}"#).ok)

        XCTAssertTrue(try run(session, #"{"op":"put","name":"em","mesh":"sphere","position":[0,0.8,0],"scale":[0.8,0.8,0.8],"hidden":true}"#).ok)
        XCTAssertTrue(try run(session, #"{"op":"setSmokeEmitter","name":"em","shape":"sphere","density":2.0,"temperature":2.5,"fuel":1.5,"velocity":[0,1.5,0],"rate":18}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"setSmokeEmitter","name":"em","rate":999}"#).ok)

        // Preview ticks on fork without mutating main game tick.
        let preview = try run(session, #"{"op":"smokeReport","name":"dom","ticks":12}"#)
        XCTAssertTrue(preview.ok)
        XCTAssertEqual(try preview.body.at("/result/stepTick"), .integer(12))
        XCTAssertEqual(session.game.tick, 0)

        // Step live and query.
        XCTAssertTrue(try run(session, #"{"op":"step","ticks":15}"#).ok)
        let report = try run(session, #"{"op":"smokeReport","name":"dom"}"#)
        XCTAssertTrue(report.ok)
        XCTAssertEqual(try report.body.at("/result/stepTick"), .integer(15))

        let sample = try run(session, #"{"op":"smokeSample","name":"dom","points":[[0,0.8,0],[0,1.2,0],[10,10,10]]}"#)
        XCTAssertTrue(sample.ok)
        guard case .array(let samples) = try sample.body.at("/result") else { return XCTFail("Expected sample array") }
        XCTAssertEqual(samples.count, 3)

        // Export OpenVDB .vdb atomically and validate rejection of bad paths/entities.
        let vdbRes = try run(session, #"{"op":"exportSmokeVDB","name":"dom","path":"smoke.vdb"}"#)
        XCTAssertTrue(vdbRes.ok)
        XCTAssertEqual(try vdbRes.body.at("/result/path"), .string("smoke.vdb"))
        let vdbURL = workspace.appendingPathComponent("smoke.vdb")
        let vdbData = try Data(contentsOf: vdbURL)
        XCTAssertEqual(Array(vdbData.prefix(8)), [0x20, 0x42, 0x44, 0x56, 0x00, 0x00, 0x00, 0x00])
        XCTAssertFalse(try run(session, #"{"op":"exportSmokeVDB","name":"dom","path":"smoke.txt"}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"exportSmokeVDB","name":"dom","path":"../escape.vdb"}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"exportSmokeVDB","name":"missing","path":"bad.vdb"}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"exportSmokeVDB","name":"em","path":"bad.vdb"}"#).ok)

        // Clear components.
        XCTAssertTrue(try run(session, #"{"op":"clearSmokeEmitter","name":"em"}"#).ok)
        XCTAssertNil(session.game.entities["em"]?.smokeEmitter)
        XCTAssertTrue(try run(session, #"{"op":"clearSmokeVolume","name":"dom"}"#).ok)
        XCTAssertNil(session.game.entities["dom"]?.smokeVolume)
        XCTAssertFalse(try run(session, #"{"op":"smokeReport","name":"dom"}"#).ok)
    }

    func testFireLightingAndVDBSequenceExport() throws {
        let session = try AgentSession(workspace: workspace)
        XCTAssertTrue(try run(session, #"{"op":"reset","terrain":false}"#).ok)
        XCTAssertTrue(try run(session, #"{"op":"put","name":"dom","mesh":"cube","position":[0,0,0]}"#).ok)
        XCTAssertTrue(try run(session, #"{"op":"setSmokeVolume","name":"dom","kind":"fire","fireLighting":"live","resolution":[8,8,8]}"#).ok)
        XCTAssertEqual(session.game.entities["dom"]?.smokeVolume?.fireLighting, .live)
        XCTAssertFalse(try run(session, #"{"op":"setSmokeVolume","name":"dom","fireLighting":"unknown"}"#).ok)
        XCTAssertEqual(session.game.entities["dom"]?.smokeVolume?.fireLighting, .live)
        XCTAssertTrue(try run(session, #"{"op":"setSmokeVolume","name":"dom","fireLighting":"offline"}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"exportSmokeVDBSequence","name":"dom","path":"bad","firstTick":0,"lastTick":1}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"exportSmokeVDBSequence","name":"dom","path":"../outside","firstTick":0,"lastTick":1}"#).ok)

        let cache = workspace.appendingPathComponent("source.mcache")
        try SimulationCache.bake(session.game, source: SimulationCacheSource(), frames: 3, to: cache)
        let export = try run(session, #"{"op":"exportSmokeVDBSequence","name":"dom","path":"fields","cache":"source.mcache","firstTick":0,"lastTick":2,"every":2}"#)
        XCTAssertTrue(export.ok)
        XCTAssertEqual(try export.body.at("/result/frames"), .integer(2))
        XCTAssertEqual(try export.body.at("/result/manifest"), .string("fields/manifest.json"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("fields/manifest.json").path))
        XCTAssertEqual(session.game.tick, 0)
    }

    func testMCPSchemasAndReadOnlyAnnotations() throws {
        let session = try AgentSession(workspace: workspace)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: response)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }

        for name in ["setSmokeVolume", "clearSmokeVolume", "setSmokeEmitter", "clearSmokeEmitter", "smokeReport", "smokeSample", "exportSmokeVDB", "exportSmokeVDBSequence"] {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, "Missing MCP tool \(name)")
            let ro = (name == "smokeReport" || name == "smokeSample")
            if name == "setSmokeVolume" {
                XCTAssertEqual(try tool.at("/inputSchema/properties/resolution/items/maximum"), .integer(256))
            }
            XCTAssertEqual(try tool.at("/annotations/readOnlyHint"), .bool(ro))
        }
        XCTAssertFalse(ToolIndex.readOnly.contains("exportSmokeVDB"))
    }
}
