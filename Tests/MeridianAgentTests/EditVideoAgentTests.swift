import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class EditVideoAgentTests: XCTestCase {
    func testIndependentVideoClipThroughSessionAndSample() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        @discardableResult func send(_ line: String, ok: Bool = true) throws -> JSON {
            let reply = try session.execute(Data(line.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(500), as: UTF8.self))
            let json = try JSONDecoder().decode(JSON.self, from: reply.response)
            return try XCTUnwrap(json.at(ok ? "/result" : "/error"))
        }
        try send(#"{"op":"createProject","path":"Studio"}"#)
        try send(#"{"op":"reset","terrain":false,"seed":1}"#)
        try send(#"{"op":"cutscene","name":"shot","timeline":{"duration":90,"cameras":[{"tick":0,"position":[0,1,4]}]}}"#)
        try send(#"{"op":"edit","name":"cut","edit":{"clips":[{"sequence":"shot","end":20}],"videoTracks":[{"at":5,"track":2,"opacity":0.5,"position":[0.7,0.3],"scale":0.4,"clip":{"sequence":"shot","start":4,"end":44,"gain":0.25,"speed":2}}]}}"#)
        let sample = try send(#"{"op":"sampleEdit","name":"cut","tick":9}"#)
        XCTAssertEqual(try sample.at("/duration"), .integer(25))
        XCTAssertEqual(try sample.at("/clips/1/placement/track"), .integer(2))
        XCTAssertEqual(try sample.at("/pictures/1/sourceTick")?.number, 12)
        XCTAssertEqual(try sample.at("/pictures/1/weight")?.number, 0.5)
        XCTAssertEqual(try sample.at("/sound/1/gain/0")?.number, 0.25)
        let before = session.game.edits
        try send(#"{"op":"edit","name":"cut","edit":{"clips":[{"video":"offline"}]}}"#, ok: false)
        try send(#"{"op":"edit","name":"cut","edit":{"clips":[{"sequence":"shot"}],"videoTracks":[{"at":2,"track":2,"clip":{"sequence":"shot","speeed":3}}]}}"#, ok: false)
        XCTAssertEqual(session.game.edits, before)
        try send(#"{"op":"asset","name":"missing","kind":"video","path":"absent.mov"}"#, ok: false)
        XCTAssertTrue(session.game.videos.isEmpty)
    }
}
