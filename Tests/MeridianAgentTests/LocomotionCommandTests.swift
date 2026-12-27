import XCTest
import Meridian
@testable import MeridianAgent

final class LocomotionCommandTests: XCTestCase {
    func testAuthorReadPreviewRejectAndClear() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let asset = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models/Courier.gltf")
        try FileManager.default.copyItem(at: asset, to: workspace.appendingPathComponent("Courier.gltf"))
        let session = try AgentSession(workspace: workspace)
        @discardableResult func request(_ json: String, ok: Bool = true) throws -> JSON {
            let reply = try session.execute(Data(json.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response, as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: reply.response)
        }
        try request(#"{"op":"reset","terrain":false}"#)
        try request(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        try request(#"{"op":"put","name":"hero","mesh":"courier","position":[0,0,0]}"#)
        try request(#"{"op":"avatar","entity":"hero","idle":"Wave","walk":"Stride"}"#)
        let graph = #"""
        {"root":"mixamorig:Hips","initial":"Rest","states":[
          {"name":"Rest","motions":[{"clip":"Wave"}]},
          {"name":"Start","mode":"match","motions":[{"clip":"Stride","forward":1.5}]}
        ],"transitions":[{"from":"Rest","to":"Start","fadeTicks":4,"conditions":[{"parameter":"speed","minimum":0.25}]}]}
        """#
        let bind = #"{"op":"locomotion","graph":\#(graph)}"#
        let installed = try request(bind)
        XCTAssertEqual(try installed.at("/result/report/state"), .string("Rest"))
        let before = try session.game.save()
        let query = #"{"op":"locomotionPreview","restart":true,"inputs":[{"forward":1.5,"ticks":2},{"forward":1.5,"ticks":8}]}"#
        let sample = try request(query)
        XCTAssertEqual(try sample.at("/result/0/state"), .string("Start"))
        XCTAssertEqual(try sample.at("/result/0/fadeWeight")?.number, 0.5)
        XCTAssertEqual(try sample.at("/result/1/match/clip"), .string("Stride"))
        XCTAssertEqual(try request(query), sample)
        try request(bind.replacingOccurrences(of: "Stride", with: "NotHere"), ok: false)
        try request(bind.replacingOccurrences(of: "minimum", with: "minimumm"), ok: false)
        try request(#"{"op":"locomotionPreview","inputs":[{"forward":1,"ticks":3600},{"forward":1}]}"#, ok: false)
        let status = try request(#"{"op":"locomotion"}"#)
        XCTAssertEqual(try status.at("/result/report/state"), .string("Rest"))
        XCTAssertEqual(try session.game.save(), before, "No authoring or clock change from preview or a rejected graph")
        try request(#"{"op":"locomotion","graph":null}"#)
        XCTAssertNil(session.game.avatar?.locomotion)
    }
}
