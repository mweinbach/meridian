import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class HUDAgentTests: XCTestCase {
    func testAuthorInspectOperateAndClearWithoutLeakingInvalidReplacements() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        @discardableResult func send(_ request: String, ok: Bool = true) throws -> JSON {
            let reply = try session.execute(Data(request.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(500), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: reply.response)
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"setHUD","layout":{"widgets":[{"id":"pick","kind":"menu","size":[250,125],"choices":[{"title":"Close","action":"dismiss"},{"title":"Walk","action":"firstPerson"}]}]}}"#)
        let path = #"{"op":"inspect","path":"/hud/widgets/0/choices/1/title"}"#
        XCTAssertEqual(try send(path).at("/result"), .string("Walk"))
        try send(#"{"op":"setHUD","layout":{"widgets":[{"kind":"panel","id":"oops","size":[180,10],"scalee":1}]}}"#, ok: false)
        try send(#"{"op":"setHUD","layout":{"widgets":[{"id":"bad","kind":"image","size":[20,20],"texture":"ghost"}]}}"#, ok: false)
        XCTAssertEqual(try send(path).at("/result"), .string("Walk"))
        XCTAssertEqual(try send(#"{"op":"hudInput","command":"next"}"#).at("/result"), .integer(1))
        try send(#"{"op":"hudInput","command":"accept"}"#)
        XCTAssertEqual(session.game.viewMode, .firstPerson)
        XCTAssertEqual(session.game.tick, 0)
        try send(#"{"op":"hudInput","command":"accept"}"#, ok: false)
        try send(#"{"op":"setHUD","layout":null}"#)
        XCTAssertNil(session.game.hud)
    }
}
