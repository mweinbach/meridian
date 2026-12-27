import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class PropHandoffAgentTests: XCTestCase {
    func testOneOperationAuthorsRetimesAndRemovesAPropHandoff() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let session = try AgentSession(workspace: dir)
        let model = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models/Courier.gltf")
        try FileManager.default.copyItem(at: model, to: dir.appendingPathComponent("Courier.gltf"))
        func send(_ op: String, ok: Bool = true) throws {
            let reply = try session.execute(Data(op.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(900), as: UTF8.self))
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        try send(#"{"op":"put","name":"A","mesh":"courier","position":[0,0,0]}"#)
        try send(#"{"op":"put","name":"B","mesh":"courier","position":[0.1,0,0]}"#)
        try send(#"{"op":"put","name":"tea","mesh":"cube","position":[0,1,0],"body":"dynamic","mass":1}"#)
        try send(#"{"op":"cutscene","name":"pass","timeline":{"duration":90,"cameras":[{"tick":0,"position":[0,2,5]}]}}"#)
        let request = #"{"op":"propHandoff","prop":"tea","sequence":"pass","giver":{"actor":"A","joint":"mixamorig:RightHand","offset":[-0.05,0,0]},"receiver":{"actor":"B","joint":"mixamorig:RightHand","offset":[0.05,0,0]},"pickUp":{"tick":10,"lead":6,"trail":5},"handOff":{"tick":30,"lead":6,"trail":5},"letGo":{"tick":60,"lead":6,"trail":5}}"#
        let before = session.game.cutscenes["pass"]
        try send(request.replacingOccurrences(of: "trail", with: "trale"), ok: false)
        XCTAssertEqual(session.game.cutscenes["pass"], before)
        try send(request)
        XCTAssertEqual(session.game.cutscenes["pass"]?.handoffs?["tea"]?.handOff.tick, 30)
        XCTAssertEqual(session.game.cutscenes["pass"]?.tracks?.count, 3)
        try send(request.replacingOccurrences(of: #""tick":30"#, with: #""tick":36"#))
        try send(#"{"op":"cutscene","name":"pass","timeline":{"duration":100,"cameras":[{"tick":0,"position":[0,2,6]}]}}"#)
        XCTAssertEqual(session.game.cutscenes["pass"]?.handoffs?["tea"]?.handOff.tick, 36)
        XCTAssertEqual(session.game.cutscenes["pass"]?.tracks?.count, 3)
        try send(#"{"op":"removePropHandoff","prop":"tea","sequence":"pass","keepKeys":true}"#)
        XCTAssertNil(session.game.cutscenes["pass"]?.handoffs)
        XCTAssertEqual(session.game.cutscenes["pass"]?.tracks?.count, 3)
        // Competing rigid tracks are never silently replaced.
        try send(request, ok: false)
    }
}
