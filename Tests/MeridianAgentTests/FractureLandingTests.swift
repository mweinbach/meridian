import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class FractureLandingTests: XCTestCase {
    func testAuthoredLandingCanLoadCrackCutAndRepairThroughCommands() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        @discardableResult func send(_ command: String) throws -> JSON {
            let reply = try session.execute(Data(command.utf8))
            let message = String(decoding: reply.response.prefix(500), as: UTF8.self)
            XCTAssertTrue(reply.ok, "\(command)\n\(message)")
            let json = try JSONDecoder().decode(JSON.self, from: reply.response)
            return try XCTUnwrap(json.at("/result"))
        }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/BreakableLanding.jsonl")
        for command in try String(contentsOf: source, encoding: .utf8).split(separator: "\n") {
            try send(String(command))
        }
        let saved = try session.game.save()
        try send(#"{"op":"step","ticks":90}"#)
        XCTAssertTrue(session.game.unsupportedFragments.isEmpty)
        XCTAssertEqual(try XCTUnwrap(session.game.entities["Parcel"]).position.y, 3.25, accuracy: 0.1)
        XCTAssertEqual(session.game.bodyJoints["Amber seam"]?.bondDamage?.damage, 0)
        let pulse = #"{"op":"damage","position":[-1.5,2.85,-3],"radius":0.4,"energy":2}"#
        try send(pulse)
        try send(#"{"op":"step","ticks":1}"#)
        let first = try send(#"{"op":"jointReport","name":"Amber seam"}"#)
        XCTAssertGreaterThan(try XCTUnwrap(first.at("/joints/Amber seam/bond/fatigue")?.number), 0)
        XCTAssertTrue(session.game.unsupportedFragments.isEmpty)
        for _ in 0..<8 {
            try send(pulse)
            try send(#"{"op":"step","ticks":2}"#)
        }
        let failed = try send(#"{"op":"jointReport","name":"Amber seam"}"#)
        XCTAssertGreaterThan(try XCTUnwrap(failed.at("/joints/Amber seam/bond/failedTick")?.number), 90)
        XCTAssertEqual(session.game.unsupportedFragments, ["Amber nose"])
        try send(#"{"op":"bodyJoint","name":"Amber seam","resetBond":true}"#)
        XCTAssertNil(session.game.bodyJoints["Amber seam"]?.bondDamage)
        try session.game.load(saved)
        try send(#"{"op":"bodyJoint","name":"West pier","cutBond":true}"#)
        try send(#"{"op":"step","ticks":32}"#)
        let report = try send(#"{"op":"jointReport"}"#)
        XCTAssertEqual(try report.at("/joints/West pier/bond/cause"), .string("cut"))
        XCTAssertEqual(try report.at("/unsupportedFragments"), .array([.string("Amber nose"), .string("Amber sill")]))
        XCTAssertLessThan(try XCTUnwrap(session.game.entities["Amber nose"]).position.y, 2.2)
        XCTAssertEqual(try XCTUnwrap(session.game.entities["Blue deck"]).position.y, 2.85, accuracy: 0.01)
    }
}
