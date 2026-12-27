import Foundation
import Meridian
@testable import MeridianAgent
import XCTest

final class SketchCommandTests: XCTestCase {
    func testBracketFixtureSnapDrivingDimensionsRollbackAndExport() throws {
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
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try String(contentsOf: repo.appendingPathComponent("Examples/Bracket.jsonl"), encoding: .utf8)
        for line in fixture.split(separator: "\n") {
            let result = try send(String(line))
            if line.contains("sketchInfo") {
                XCTAssertEqual(try result.at("/snap/target"), .string("midpoint"))
                XCTAssertEqual(try result.at("/users/0"), .string("Left"))
                XCTAssertEqual(try result.at("/users/1"), .string("Right"))
                XCTAssertEqual(try result.at("/solved/degreesOfFreedom"), .integer(0))
            }
        }
        let data = try Data(contentsOf: root.appendingPathComponent("Bracket.stl"))
        let bracket = try XCTUnwrap(session.game.mesh("Bracket"))
        XCTAssertEqual(try bracket.exportSTL(), data)
        XCTAssertEqual(try bracket.checkWatertight().upper.x, 0.1016, accuracy: 1e-6)
        XCTAssertEqual(session.game.shapes["Bracket"]?.sketch?.hole?.radius, "0.6 cm")
        try send(#"{"op":"sketchEdit","name":"Bracket","dimension":"radius","value":"15 mm"}"#, ok: false)
        try send(#"{"op":"sketchEdit","name":"Bracket","dimension":"1","value":"0 mm"}"#, ok: false)
        try send(#"{"op":"sketchEdit","name":"Bracket","dimension":"7","value":"90 parsecs"}"#, ok: false)
        XCTAssertEqual(try XCTUnwrap(session.game.mesh("Bracket")).exportSTL(), data)
        try send(#"{"op":"sketchEdit","name":"Bracket","dimension":"size","value":"0.25 in"}"#)
        XCTAssertEqual(try session.game.shapePolygons("Bracket").bounds.high.z, 0.003175, accuracy: 1e-7)
        try send(#"{"op":"editScene","commands":[{"op":"exportSTL","name":"Bracket","path":"forbidden.stl"}]}"#, ok: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("forbidden.stl").path))
        try send(#"{"op":"exportSTL","name":"Bracket","path":"bad.obj"}"#, ok: false)
        try send(#"{"op":"sketchEdit","name":"Bracket","sketch":{"unit":"cm","plane":"xy","feature":"revolve","points":[[1,-1],[1,1]],"constraints":[]}}"#)
        XCTAssertEqual(session.game.shapes["Bracket"]?.sketch?.feature, .revolve)
        XCTAssertEqual(session.game.entities["Left"]?.position, D3(-0.1, 0, -0.4))
    }
}
