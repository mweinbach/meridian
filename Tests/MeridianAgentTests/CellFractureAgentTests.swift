import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class CellFractureAgentTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: workspace)
    }

    @discardableResult
    private func run(_ session: AgentSession, _ json: String, expectOK: Bool = true,
                     file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(json.utf8))
        let text = String(decoding: reply.response, as: UTF8.self)
        XCTAssertEqual(reply.ok, expectOK, "\(json)\n\(text.prefix(800))", file: file, line: line)
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    func testAllOperationsCatalogAndReadOnlyHints() throws {
        let session = try AgentSession(workspace: workspace)
        let operations = session.catalog.operations
        let ops = ["fractureMesh", "fractureEntity", "setCellFracture", "clearCellFracture",
                   "setForceField", "clearForceField", "sampleForceField"]
        for op in ops {
            XCTAssertNotNil(operations[op], "Missing operation \(op)")
        }
        XCTAssertTrue(ToolIndex.readOnly.contains("sampleForceField"))
        for mutating in ops where mutating != "sampleForceField" {
            XCTAssertFalse(ToolIndex.readOnly.contains(mutating), "\(mutating) must not be readOnly")
        }

        let index = ToolIndex(operations: operations)
        XCTAssertTrue(index.search("voronoi shatter").contains("fractureEntity"))
        XCTAssertTrue(index.search("force field wind").contains("setForceField"))
    }

    func testFractureMeshAndEntityOperations() throws {
        let session = try AgentSession(workspace: workspace)
        try run(session, #"{"op":"reset","terrain":false}"#)
        let previewPath = workspace.appendingPathComponent("preview.png").path
        let meshReply = try run(session, """
        {"op":"fractureMesh","source":"cube","count":10,"seed":5,"relaxIterations":1,"registerPrefix":"boxPart","previewPng":"preview.png","width":256,"height":256,"interiorMaterial":"gold"}
        """)
        XCTAssertEqual(try XCTUnwrap(meshReply.at("/result/shardCount")?.number), 10)
        XCTAssertEqual(try XCTUnwrap(meshReply.at("/result/sourceVolume")?.number), 1.0, accuracy: 1e-4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: previewPath))
        XCTAssertNotNil(session.game.shapes["boxPart_shard_000"])

        // Invalid fractureMesh leaves scene untouched.
        try run(session, #"{"op":"shape","name":"flat","kind":"plane","radius":1,"height":1,"segments":3}"#)
        let beforeCount = session.game.shapes.count
        try run(session, #"{"op":"fractureMesh","source":"flat","count":4}"#, expectOK: false)
        try run(session, #"{"op":"fractureMesh","source":"cube","count":1}"#, expectOK: false)
        XCTAssertEqual(session.game.shapes.count, beforeCount)

        // fractureEntity with glue bonds.
        try run(session, #"{"op":"put","name":"block","mesh":"cube","position":[0,1,0],"solid":true,"visualMaterial":"stone"}"#)
        let entReply = try run(session, """
        {"op":"fractureEntity","name":"block","count":6,"seed":2,"bondStrength":10000,"interiorMaterial":"gold","prefix":"blk"}
        """)
        XCTAssertNil(session.game.entities["block"])
        XCTAssertEqual(try XCTUnwrap(entReply.at("/result/shards/0")), .string("blk_shard_000"))
        XCTAssertGreaterThan(session.game.bodyJoints.count, 4)

        // setCellFracture / clearCellFracture.
        try run(session, #"{"op":"put","name":"vase","mesh":"sphere","position":[3,1,0],"body":"dynamic","mass":2}"#)
        try run(session, #"{"op":"setCellFracture","name":"vase","count":8,"threshold":12,"distribution":"clustered"}"#)
        XCTAssertEqual(session.game.entities["vase"]?.cellFracture?.threshold, 12)
        try run(session, #"{"op":"clearCellFracture","name":"vase"}"#)
        XCTAssertNil(session.game.entities["vase"]?.cellFracture)
    }

    func testForceFieldOperationsAndSampling() throws {
        let session = try AgentSession(workspace: workspace)
        try run(session, #"{"op":"reset","terrain":false}"#)
        try run(session, #"{"op":"put","name":"fan","mesh":"cube","position":[0,0,0],"hidden":true}"#)
        try run(session, #"{"op":"setForceField","name":"fan","kind":"wind","strength":8,"falloff":"linear","minDistance":1,"maxDistance":5,"shape":"sphere"}"#)
        XCTAssertEqual(session.game.entities["fan"]?.forceField?.kind, .wind)

        let sample = try run(session, #"{"op":"sampleForceField","points":[[0,0,0],[3,0,0],[10,0,0]],"mass":2}"#)
        XCTAssertEqual(try XCTUnwrap(sample.at("/result/0/force/2")?.number), -16.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(sample.at("/result/0/acceleration/2")?.number), -8.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(sample.at("/result/1/force/2")?.number), -8.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(sample.at("/result/2/force/2")?.number), 0.0, accuracy: 1e-6)

        // Negative drag rejected, existing field untouched.
        try run(session, #"{"op":"setForceField","name":"fan","kind":"drag","strength":-2}"#, expectOK: false)
        XCTAssertEqual(session.game.entities["fan"]?.forceField?.kind, .wind)

        try run(session, #"{"op":"clearForceField","name":"fan"}"#)
        XCTAssertNil(session.game.entities["fan"]?.forceField)
    }

    func testMCPSchemaBuildsForAllNewOperations() throws {
        let session = try AgentSession(workspace: workspace)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: response)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }
        let names = Set(tools.compactMap { tool -> String? in
            guard case .string(let s) = try? tool.at("/name") else { return nil }
            return s
        })
        for op in ["fractureMesh", "fractureEntity", "setCellFracture", "clearCellFracture",
                   "setForceField", "clearForceField", "sampleForceField"] {
            XCTAssertTrue(names.contains(op), "MCP tools/list missing \(op)")
        }
    }
}
