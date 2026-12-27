import Foundation
import Meridian
@testable import MeridianAgent
import XCTest

final class GeometryGraphCommandTests: XCTestCase {
    func testCreatePutInspectEditRollbackSaveAndBake() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        @discardableResult func send(_ text: String, ok: Bool = true, line: UInt = #line) throws -> JSON {
            let reply = try session.execute(Data(text.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response, as: UTF8.self), line: line)
            let body = try JSONDecoder().decode(JSON.self, from: reply.response)
            return try XCTUnwrap(body.at(ok ? "/result" : "/error"), line: line)
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"shape","name":"grove","kind":"geometry","geometry":{"nodes":{"tree":{"kind":"cone","values":{"segments":16}},"sites":{"kind":"grid","values":{"columns":64,"rows":64}},"trees":{"kind":"instance","inputs":{"mesh":"tree","points":"sites"}}},"output":"trees"}}"#)
        let forest = try send(#"{"op":"geometryInfo","name":"grove"}"#)
        XCTAssertEqual(try forest.at("/storage/instances"), .integer(4096))
        XCTAssertEqual(try forest.at("/storage/prototypes"), .integer(1))
        try send(#"{"op":"geometryEdit","name":"grove","nodes":{"freeze":{"kind":"realize","inputs":{"mesh":"trees"}}},"output":"freeze"}"#, ok: false)
        XCTAssertEqual(session.game.geometryStorage("grove")?.instances, 4096)
        try send(#"{"op":"geometryEdit","name":"grove","nodes":{"sites":{"kind":"curvePoints","values":{"count":9}},"turn":{"kind":"ramp"},"trees":{"kind":"instance","inputs":{"mesh":"tree","points":"sites","rotation":"turn"}}}}"#)
        XCTAssertEqual(session.game.geometryStorage("grove")?.instances, 9)
        try send(#"{"op":"geometryEdit","name":"grove","nodes":{"freeze":{"kind":"realize","inputs":{"mesh":"trees"}}},"output":"freeze"}"#)
        XCTAssertNil(session.game.geometryStorage("grove"))
        try send(#"{"op":"shape","name":"tower","kind":"geometry","geometry":{"nodes":{"body":{"kind":"box"},"length":{"kind":"number","values":{"value":1}},"raise":{"kind":"transform","inputs":{"mesh":"body","y":"length"}}},"output":"raise"}}"#)
        try send(#"{"op":"put","name":"A","mesh":"tower","position":[0,0,-4]}"#)
        let report = try send(#"{"op":"geometryInfo","name":"tower"}"#)
        XCTAssertEqual(try report.at("/geometry/output"), .string("raise"))
        XCTAssertEqual(try report.at("/users/0"), .string("A"))
        XCTAssertEqual(try report.at("/topology/triangles"), .integer(12))
        try send(#"{"op":"geometryEdit","name":"tower","nodes":{"length":{"kind":"number","values":{"value":2}}}}"#)
        XCTAssertEqual(try session.game.shapePolygons("tower").bounds.high.y, 2.5)
        try send(#"{"op":"geometryEdit","name":"tower","nodes":{"body":null}}"#, ok: false)
        try send(#"{"op":"geometryEdit","name":"tower","nodes":{"raise":{"kind":"transform","inputs":{"mesh":"raise"}}}}"#, ok: false)
        XCTAssertEqual(try session.game.shapePolygons("tower").bounds.high.y, 2.5)
        try send(#"{"op":"geometryEdit","name":"tower","nodes":{"length":null,"raise":null},"output":"body"}"#)
        XCTAssertEqual(session.game.shapes["tower"]?.geometry?.nodes.count, 1)
        XCTAssertEqual(try session.game.shapePolygons("tower").bounds.high.y, 0.5)
        try send(#"{"op":"save","path":"tiny.scene.json"}"#)
        try send(#"{"op":"shapeEdits","name":"tower","action":"apply","upTo":0}"#)
        XCTAssertEqual(session.game.shapes["tower"]?.kind, "polygons")
        try send(#"{"op":"geometryInfo","name":"tower"}"#, ok: false)
        try send(#"{"op":"load","path":"tiny.scene.json","details":false}"#)
        XCTAssertEqual(session.game.entities["A"]?.mesh, "tower")
        XCTAssertEqual(session.game.shapes["tower"]?.geometry?.output, "body")
    }

    func testDocumentedRecipesThroughJSONLines() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try String(contentsOf: repo.appendingPathComponent("Examples/GeometryNodes.jsonl"), encoding: .utf8)
        for line in fixture.split(separator: "\n") {
            let reply = try session.execute(Data(line.utf8))
            XCTAssertTrue(reply.ok, String(decoding: reply.response, as: UTF8.self))
        }
        XCTAssertEqual(session.game.entities["Orchard"]?.mesh, "Grove")
        XCTAssertEqual(session.game.entities["Monument"]?.mesh, "Plinth")
        XCTAssertNotNil(session.game.shapes["Plinth"]?.geometry)
        XCTAssertNotNil(session.game.shapes["Grove"]?.geometry)
        XCTAssertEqual(Set(try session.game.shapePolygons("Grove").shells()).count, 13)
    }
}
