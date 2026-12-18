import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// The agent's side of drawing a cage by hand: the target, the drawing edits through shapeEdits, and the checks.
final class RetopologyDrawCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(#"{"op":"createProject","path":"Clay","folders":{"models":"Art/Models"}}"#)
        try send(#"{"op":"shape","kind":"sphere","name":"Ball","radius":1,"segments":48}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func number(_ value: JSON, _ pointer: String, file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        try XCTUnwrap(value.at(pointer)?.number, pointer, file: file, line: line)
    }

    func testAnEmptyCageIsDrawnOnTheTargetAndChecked() throws {
        let made = try send(#"{"op":"retopologyTarget","name":"Cage","target":"Ball","symmetry":"x"}"#)
        XCTAssertEqual(try made.at("/faces"), .integer(0))
        XCTAssertEqual(try made.at("/target"), .string("Ball"))
        XCTAssertEqual(try made.at("/symmetry"), .string("x"))

        try send(#"{"op":"shapeEdits","name":"Cage","action":"append","edits":[{"kind":"drawFace","points":[[0.3,0.1,1.3],[0.5,0.1,1.3],[0.5,0.3,1.3],[0.3,0.3,1.3]]},{"kind":"drawStrip","points":[[-0.45,-0.3,1],[0.45,-0.3,1]],"amount":0.15,"count":6}]}"#)
        let info = try send(#"{"op":"retopologyInfo","name":"Cage"}"#)
        XCTAssertEqual(try info.at("/faces"), .integer(8))
        XCTAssertEqual(try info.at("/allQuads"), .bool(true))
        XCTAssertEqual(try info.at("/symmetric"), .bool(true))
        XCTAssertEqual(try info.at("/flippedCount"), .integer(0))
        XCTAssertLessThan(try number(info, "/vertexDistance"), 1e-4)
        XCTAssertEqual(try info.at("/edits"), .integer(2))
        let first = try send(#"{"op":"retopologyInfo","name":"Cage","upTo":1}"#)
        XCTAssertEqual(try first.at("/faces"), .integer(2))

        // Pictures: pixels of a previewAsset picture with its view.
        let preview = try send(#"{"op":"previewAsset","name":"Ball","views":["front"],"width":256,"height":256}"#)
        let view = try XCTUnwrap(preview.at("/pictures/0/view"))
        let text = String(decoding: try JSONEncoder().encode(view), as: UTF8.self)
        try send(#"{"op":"shapeEdits","name":"Cage","action":"append","edits":[{"kind":"drawFace","pixels":[[0.55,0.55],[0.6,0.55],[0.6,0.6],[0.55,0.6]],"view":\#(text)}]}"#)
        let drawn = try send(#"{"op":"retopologyInfo","name":"Cage"}"#)
        XCTAssertEqual(try drawn.at("/faces"), .integer(10))
        XCTAssertLessThan(try number(drawn, "/vertexDistance"), 1e-4)

        // Clearing keeps the edits; pixels then have nothing to land on, so the clear is refused and nothing changes.
        let refused = try send(#"{"op":"retopologyTarget","name":"Cage","clear":true}"#, ok: false)
        XCTAssertTrue("\(refused)".contains("need a retopology target"), "\(refused)")
        XCTAssertEqual(try send(#"{"op":"retopologyInfo","name":"Cage"}"#).at("/target"), .string("Ball"))
        try send(#"{"op":"shapeEdits","name":"Cage","action":"apply"}"#)
        let cleared = try send(#"{"op":"retopologyTarget","name":"Cage","clear":true}"#)
        XCTAssertEqual(try cleared.at("/faces"), .integer(10))
        XCTAssertNil(try cleared.at("/target"))
    }

    func testAnAutomaticCageCanKeepItsSourceAsItsTarget() throws {
        let reply = try send(#"{"op":"retopologizeMesh","name":"Cage","source":"Ball","quads":300,"as":"shape","symmetry":"x","target":true}"#)
        XCTAssertEqual(try reply.at("/as"), .string("shape"))
        let info = try send(#"{"op":"retopologyInfo","name":"Cage"}"#)
        XCTAssertEqual(try info.at("/target"), .string("Ball"))
        XCTAssertEqual(try info.at("/allQuads"), .bool(true))
        XCTAssertEqual(try info.at("/symmetric"), .bool(true))
        XCTAssertEqual(try info.at("/openEdges"), .integer(0))
        XCTAssertLessThan(try number(info, "/vertexDistance"), 1e-4)

        // The cage follows the ball when it grows.
        try send(#"{"op":"shape","kind":"sphere","name":"Ball","radius":1.5,"segments":48}"#)
        let grown = try send(#"{"op":"shapeTopology","name":"Cage"}"#)
        XCTAssertEqual(try number(grown, "/topology/bounds/1/1"), 1.5, accuracy: 0.01)

        // The shape op takes the same target.
        try send(#"{"op":"shape","kind":"polygons","name":"Other","retopology":{"target":"Ball","offset":0.01}}"#, ok: false)
        try send(#"{"op":"shape","kind":"mesh","name":"Shell","source":"cube","retopology":{"target":"Ball","offset":0.01}}"#)
        let shell = try send(#"{"op":"retopologyInfo","name":"Shell"}"#)
        XCTAssertEqual(try number(shell, "/offset"), 0.01, accuracy: 1e-6)
        XCTAssertEqual(try shell.at("/faces"), .integer(6))

        let refusals = [
            #"{"op":"retopologizeMesh","name":"M","source":"Ball","quads":300,"target":true}"#,
            #"{"op":"retopologizeMesh","name":"M","source":"Ball","quads":300,"as":"shape","offset":0.1}"#,
            #"{"op":"retopologyTarget","name":"Cage","target":"Nothing"}"#,
            #"{"op":"retopologyTarget","name":"Cage","target":"Ball","symmetry":"w"}"#,
            #"{"op":"retopologyTarget","name":"Cage","clear":true,"offset":0.1}"#,
            #"{"op":"retopologyTarget","name":"Ball","clear":true}"#,
            #"{"op":"retopologyInfo","name":"Nothing"}"#,
            #"{"op":"retopologyInfo","name":"Cage","upTo":9}"#,
        ]
        for json in refusals { try send(json, ok: false) }
    }

    func testTheOperationsAreListed() throws {
        XCTAssertNotNil(session.catalog.operations["retopologyTarget"])
        XCTAssertNotNil(session.catalog.operations["retopologyInfo"])
        XCTAssertTrue(ToolIndex.readOnly.contains("retopologyInfo"))
        XCTAssertFalse(ToolIndex.readOnly.contains("retopologyTarget"))
    }
}
