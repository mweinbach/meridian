import XCTest
import Meridian
@testable import MeridianAgent

final class LogicCommandTests: XCTestCase {
    func testDoorRecipeStrictFieldsAndAtomicReplacement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        func send(_ command: String, ok: Bool = true) throws -> JSON {
            let reply = try session.execute(Data(command.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(600), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: reply.response)
        }
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/DoorPuzzle.jsonl")
        let lines = try String(contentsOf: path, encoding: .utf8).split(separator: "\n").map(String.init)
        let catalog = try send(#"{"op":"schema"}"#)
        XCTAssertEqual(try catalog.at("/result/operations/logic/required"), .array([.string("name"), .string("graph")]))
        XCTAssertEqual(try catalog.at("/result/logicNode/required"), .array([.string("id"), .string("kind")]))
        for line in lines where line.hasPrefix("{") { _ = try send(line) }
        let command = try XCTUnwrap(lines.first { $0.contains(#""op":"logic""#) })
        for typo in ["otherwise", "target", "duration", "variable", "parameters"] {
            _ = try send(command.replacingOccurrences(of: typo, with: typo + "Oops"), ok: false)
        }
        _ = try send(command.replacingOccurrences(of: #""window":90"#, with: #""window":false"#), ok: false)
        _ = try send(#"{"op":"assert","path":"/logic/pad/locals/solved","equals":true}"#)
        _ = try send(#"{"op":"load","path":"DoorPuzzle.scene.json","details":false}"#)
        _ = try send(#"{"op":"assert","path":"/logic/pad/locals/solved","equals":false}"#)
        _ = try send(#"{"op":"logic","name":"pad","graph":null}"#)
        _ = try send(#"{"op":"assert","path":"/logic/pad","exists":false}"#)
    }
}
