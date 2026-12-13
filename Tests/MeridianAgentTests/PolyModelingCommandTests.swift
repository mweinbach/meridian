import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class PolyModelingCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    func testShapeCarriesAnEditStackAndReportsTopology() throws {
        let crate = #"{"op":"shape","name":"crate","kind":"box","edits":[{"kind":"bevel","select":{"kind":"sharp"},"amount":0.05},"#
            + #"{"kind":"inset","select":{"kind":"normal","direction":[0,1,0]},"amount":0.1},"#
            + #"{"kind":"extrude","select":{"kind":"normal","direction":[0,1,0]},"amount":-0.05}]}"#
        try send(crate)
        try send(#"{"op":"put","name":"Crate","mesh":"crate"}"#)
        let report = try send(#"{"op":"shapeTopology","name":"crate","select":{"kind":"normal","direction":[0,1,0]}}"#)
        XCTAssertEqual(try report.at("/edits"), .integer(3))
        XCTAssertEqual(try report.at("/topology/euler"), .integer(2))
        XCTAssertEqual(try report.at("/topology/closed"), .bool(true))
        XCTAssertEqual(try report.at("/selection/element"), .string("face"))
        XCTAssertEqual(try report.at("/selection/count"), .integer(5), "recessed panel, its ring and the bevel top")
        let bevelOnly = try send(#"{"op":"shapeTopology","name":"crate","upTo":1}"#)
        XCTAssertEqual(try bevelOnly.at("/topology/faces"), .integer(26))
        XCTAssertEqual(try bevelOnly.at("/applied"), .integer(1))
        let limited = try send(#"{"op":"shapeTopology","name":"crate","select":{"kind":"all","element":"vertex"},"limit":2}"#)
        XCTAssertEqual(try limited.at("/selection/indices"), .array([.integer(0), .integer(1)]))
        try send(#"{"op":"shapeTopology","name":"crate","upTo":4}"#, ok: false)
        try send(#"{"op":"shapeTopology","name":"crate","select":{"kind":"lasso"}}"#, ok: false)
        try send(#"{"op":"shape","name":"bad","kind":"box","edits":[{"kind":"bevel","width":1}]}"#, ok: false)
        try send(#"{"op":"shape","name":"bad","kind":"box","edits":[{"kind":"bevel","amount":-1}]}"#, ok: false)
        XCTAssertNil(session.game.shapes["bad"])
        try send(#"{"op":"shape","name":"pebble","kind":"mesh","source":"cube","edits":[{"kind":"subdivide","count":2}]}"#)
        let pebble = try send(#"{"op":"shapeTopology","name":"pebble"}"#)
        XCTAssertEqual(try pebble.at("/topology/faces"), .integer(96))
        try send(#"{"op":"shape","name":"orphan","kind":"mesh","source":"nothing"}"#, ok: false)
    }

    func testShapeEditsChangeTheStackInPlace() throws {
        try send(#"{"op":"shape","name":"block","kind":"box"}"#)
        let extrude = #"{"kind":"extrude","select":{"kind":"normal","direction":[0,1,0]},"amount":0.5}"#
        var result = try send(#"{"op":"shapeEdits","name":"block","action":"append","edits":["# + extrude + "]}")
        XCTAssertEqual(try result.at("/edits"), .integer(1))
        XCTAssertEqual(try result.at("/topology/volume")?.number ?? 0, 1.5, accuracy: 1e-5)
        result = try send(#"{"op":"shapeEdits","name":"block","action":"insert","index":0,"edits":[{"kind":"transform","scale":[2,1,1]}]}"#)
        XCTAssertEqual(try result.at("/topology/volume")?.number ?? 0, 3, accuracy: 1e-5)
        result = try send(#"{"op":"shapeEdits","name":"block","action":"replace","index":1,"edits":[{"kind":"subdivide"}]}"#)
        XCTAssertEqual(try result.at("/topology/faces"), .integer(24))
        XCTAssertEqual(session.game.shapes["block"]?.edits?.map(\.kind), ["transform", "subdivide"])
        result = try send(#"{"op":"shapeEdits","name":"block","action":"remove","index":0}"#)
        XCTAssertEqual(try result.at("/edits"), .integer(1))
        try send(#"{"op":"shapeEdits","name":"block","action":"remove","index":3}"#, ok: false)
        try send(#"{"op":"shapeEdits","name":"block","action":"append"}"#, ok: false)
        try send(#"{"op":"shapeEdits","name":"block","action":"append","edits":[{"kind":"mirror"}]}"#, ok: false)
        XCTAssertEqual(session.game.shapes["block"]?.edits?.count, 1, "a failed edit leaves the shape untouched")
        try send(#"{"op":"shapeEdits","name":"missing","action":"clear"}"#, ok: false)
        try send(#"{"op":"shapeEdits","name":"block","action":"clear"}"#)
        XCTAssertNil(session.game.shapes["block"]?.edits)
        XCTAssertEqual(session.game.mesh("block")?.indices.count, Mesh.cube().indices.count)
    }

    func testPolygonExportKeepsQuads() throws {
        try send(#"{"op":"shape","name":"slab","kind":"box","edits":[{"kind":"part","select":{"kind":"normal","direction":[0,1,0]},"part":1}]}"#)
        try send(#"{"op":"exportOBJ","name":"slab","path":"slab.obj","polygons":true}"#)
        let text = try String(contentsOf: root.appendingPathComponent("slab.obj"), encoding: .utf8)
        let faces = text.split(separator: "\n").filter { $0.hasPrefix("f ") }
        XCTAssertEqual(faces.count, 6)
        XCTAssertTrue(faces.allSatisfy { $0.split(separator: " ").count == 5 })
        XCTAssertTrue(text.contains("g part1"))
        try send(#"{"op":"exportOBJ","name":"slab","path":"tris.obj"}"#)
        let triangles = try String(contentsOf: root.appendingPathComponent("tris.obj"), encoding: .utf8)
        XCTAssertEqual(triangles.split(separator: "\n").filter { $0.hasPrefix("f ") }.count, 12)
        try send(#"{"op":"exportOBJ","name":"cube","path":"cube.obj","polygons":true}"#, ok: false)
    }
}

extension PolyModelingCommandTests {
    func testToolSchemasDescribeModelingInputs() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func fields(_ name: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) })
            return try XCTUnwrap(tool.at("/inputSchema/properties"))
        }
        XCTAssertEqual(try fields("shape").at("/edits/items/required"), .array([.string("kind")]))
        guard case .array(let kinds) = try fields("shape").at("/kind/enum") else { return XCTFail("Missing kinds") }
        XCTAssertTrue(kinds.contains(.string("mesh")))
        XCTAssertEqual(try fields("shape").at("/smoothing/type"), .string("number"))
        XCTAssertEqual(try fields("shapeEdits").at("/action/enum/0"), .string("set"))
        XCTAssertEqual(try fields("shapeTopology").at("/limit/maximum"), .integer(4096))
        XCTAssertEqual(try fields("exportOBJ").at("/polygons/type"), .string("boolean"))
    }
}
