import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class AutonomyCommandTests: XCTestCase {
    private func session() throws -> AgentSession {
        try AgentSession(workspace: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent())
    }

    @discardableResult
    private func send(_ command: String, to session: AgentSession, ok: Bool = true,
                      file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(1024), as: UTF8.self), file: file, line: line)
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    func testPierBellAndPlayerScript() throws {
        let session = try session()
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/PierBell.jsonl")
        for command in try String(contentsOf: example, encoding: .utf8).split(separator: "\n") {
            try send(String(command), to: session)
        }
        XCTAssertEqual(session.game.routes.count, 4)
        let result = try send(#"{"op":"inspect","path":"/routes/Ben/agent"}"#, to: session)
        XCTAssertEqual(try result.at("/result/plan/traveler"), .bool(true))
        XCTAssertEqual(try result.at("/result/action"), .string("look"))
        try send(#"{"op":"navigate","name":"Ben","to":null}"#, to: session)
        XCTAssertNil(session.game.routes["Ben"])
    }

    func testInvalidPlansLeaveOldBehaviorAndSignalIntact() throws {
        let session = try session()
        try send(#"{"op":"reset","terrain":false}"#, to: session)
        try send(#"{"op":"put","name":"deck","position":[0,-0.5,0],"scale":[8,1,12],"solid":true}"#, to: session)
        try send(#"{"op":"put","name":"watcher","position":[0,0,0]}"#, to: session)
        try send(#"{"op":"agent","name":"watcher","reaction":"ignore","lookAt":[0,0,4],"patrol":[[1,0,1],[1,0,4]],"waitTicks":12}"#, to: session)
        let cue = try send(#"{"op":"signalAgents","point":[1,0,0],"radius":2}"#, to: session)
        XCTAssertEqual(try cue.at("/result/0"), .string("watcher"))
        let save = try session.game.save()
        for command in [
            #"{"op":"agent","name":"watcher","reaction":"hide"}"#,
            #"{"op":"agent","name":"watcher","target":"watcher"}"#,
            #"{"op":"agent","name":"watcher","fieldOfView":0}"#,
            #"{"op":"agent","name":"watcher","patrol":[[1,2]]}"#,
            #"{"op":"agent","name":"watcher","memoryTicks":-1}"#,
            #"{"op":"signalAgents","point":[0,0,0],"radius":-1}"#
        ] { try send(command, to: session, ok: false) }
        XCTAssertEqual(try session.game.save(), save)
        try send(#"{"op":"step","ticks":1}"#, to: session)
        try send(#"{"op":"assert","path":"/routes/watcher/agent/action","equals":"investigate"}"#, to: session)
    }
}
