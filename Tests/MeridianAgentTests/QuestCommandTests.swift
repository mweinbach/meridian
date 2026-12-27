import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class QuestCommandTests: XCTestCase {
    func testFerryExampleAndBothPlayerRoutes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        @discardableResult func send(_ command: String, ok: Bool = true) throws -> JSON {
            let reply = try session.execute(Data(command.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(800), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: reply.response)
        }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/FerryTicket.jsonl")
        let commands = try String(contentsOf: fixture, encoding: .utf8).split(separator: "\n").map(String.init)
        for command in commands { try send(command) }
        let graph = try XCTUnwrap(commands.first { $0.hasPrefix(#"{"op":"quest""#) })
        try send(#"{"op":"interact"}"#)
        let question = try send(#"{"op":"questStatus"}"#)
        XCTAssertEqual(try question.at("/result/state"), .string("offer"))
        XCTAssertEqual(try question.at("/result/choices/1/enabled"), .bool(true))
        XCTAssertEqual(try question.at("/result/inventory/coin"), .integer(1))
        try send(graph.replacingOccurrences(of: "give", with: "giev"), ok: false)
        try send(graph.replacingOccurrences(of: #""next":"gate""#, with: #""next":"nowhere""#), ok: false)
        try send(#"{"op":"choose","state":"offer","choice":"ghost"}"#, ok: false)
        try send(#"{"op":"interact"}"#, ok: false)
        try send(#"{"op":"saveProgress","slot":"ticket"}"#)
        try send(#"{"op":"choose","state":"offer","choice":"pay"}"#)
        try send(#"{"op":"assert","path":"/missionStatus/quest/inventory/coin","exists":false}"#)
        try send(#"{"op":"interact"}"#)
        try send(#"{"op":"assert","path":"/mission/progress/inventory/stamp","equals":1}"#)
        try send(#"{"op":"load","path":"FerryTicket.scene.json","details":false}"#)
        try send(#"{"op":"loadProgress","slot":"ticket"}"#)
        try send(#"{"op":"choose","state":"offer","choice":"work"}"#)
        try send(#"{"op":"interact"}"#)
        try send(#"{"op":"continueQuest","path":"FerryTicket.scene.json"}"#)
        try send(#"{"op":"assert","path":"/mission/progress/inventory/ticket","equals":1}"#)
        try send(#"{"op":"interact"}"#)
        try send(#"{"op":"assert","path":"/mission/progress/inventory/coin","equals":1}"#)
        try send(#"{"op":"assert","path":"/mission/progress/inventory/ticket","exists":false}"#)
        try send(#"{"op":"view","mode":"firstPerson","feet":[0,0,-3.3]}"#)
        try send(#"{"op":"interact"}"#)
        try send(#"{"op":"assert","path":"/missionStatus/finished","equals":true}"#)
        try send(#"{"op":"restartMission"}"#)
        try send(#"{"op":"assert","path":"/mission/progress/inventory","equals":{}}"#)
    }
}
