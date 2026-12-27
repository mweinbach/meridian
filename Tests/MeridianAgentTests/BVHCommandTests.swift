import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class BVHCommandTests: XCTestCase {
    func testPreviewImportAndAtomicErrors() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        try FileManager.default.copyItem(at: tests.deletingLastPathComponent().appendingPathComponent("Examples/Models/Courier.gltf"),
                                         to: workspace.appendingPathComponent("Courier.gltf"))
        try FileManager.default.copyItem(at: tests.appendingPathComponent("Fixtures/Interchange/Landing.bvh"),
                                         to: workspace.appendingPathComponent("Landing.bvh"))
        let session = try AgentSession(workspace: workspace)
        @discardableResult func send(_ text: String, ok: Bool = true) throws -> JSON {
            let reply = try session.execute(Data(text.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(800), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: reply.response)
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        let preview = try send(#"{"op":"importBVH","model":"courier","path":"Landing.bvh","preview":true}"#)
        XCTAssertEqual(try preview.at("/result/ticks")?.number, 10)
        XCTAssertEqual(try preview.at("/result/bones/LeftFoot"), .string("mixamorig:LeftFoot"))
        try send(#"{"op":"poseClip","name":"Plant"}"#, ok: false)
        let command = #"{"op":"importBVH","model":"courier","name":"Plant","path":"Landing.bvh","bones":{"Hips":"mixamorig:Hips"},"locks":[{"foot":"mixamorig:LeftFoot","from":2,"through":8}]}"#
        for error in [command.replacingOccurrences(of: "LeftFoot", with: "Absent"),
                      command.replacingOccurrences(of: "through", with: "thru"),
                      command.replacingOccurrences(of: "through\":8", with: "through\":55"),
                      command.replacingOccurrences(of: "Landing.bvh", with: "../Landing.bvh")] {
            try send(error, ok: false)
        }
        try send(#"{"op":"poseClip","name":"Plant"}"#, ok: false)
        let report = try send(command)
        XCTAssertLessThan(try XCTUnwrap(report.at("/result/contacts/0/after")?.number), 0.001)
        try send(command, ok: false)
        let stored = try send(#"{"op":"poseClip","name":"Plant"}"#)
        XCTAssertEqual(try stored.at("/result/duration")?.number, 10)
        try send(#"{"op":"editClip","clip":"Plant","name":"Cut","trimFrom":2,"trimTo":8}"#)
        XCTAssertEqual(try send(#"{"op":"poseClip","name":"Cut"}"#).at("/result/duration")?.number, 6)
    }
}
