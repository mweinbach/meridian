import XCTest
import Meridian
@testable import MeridianAgent

final class FaceCommandTests: XCTestCase {
    func testFixturePreviewDraftAndPortableReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.copyItem(at: examples.appendingPathComponent("Models/Courier.gltf"),
                                         to: root.appendingPathComponent("Courier.gltf"))
        try FileManager.default.copyItem(at: examples.appendingPathComponent("FaceDialogue.json"),
                                         to: root.appendingPathComponent("lines.json"))
        let session = try AgentSession(workspace: root)
        @discardableResult func send(_ text: String, ok: Bool = true) throws -> JSON {
            let reply = try session.execute(Data(text.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(600), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: reply.response)
        }
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"asset","name":"courier","kind":"model","path":"Courier.gltf"}"#)
        try send(#"{"op":"put","name":"hero","mesh":"courier","position":[0,0,0]}"#)
        try send(#"{"op":"poseClip","name":"Line","clip":{"model":"courier","duration":150,"loop":false,"joints":[]}}"#)
        try send(#"{"op":"faceMap","entity":"hero","bindings":[{"control":"AA","joint":"mixamorig:Head","gain":0.15},{"control":"look","joint":"mixamorig:Head","axis":"yaw","gain":0.1}]}"#)
        let query = #"{"op":"faceMap","entity":"hero"}"#
        let map = try send(query).at("/result/bindings")
        XCTAssertEqual(try send(query).at("/result/bindings/0/control"), .string("AA"))
        try send(#"{"op":"faceMap","entity":"hero","bindings":[{"control":"AA","shape":"absent"}]}"#, ok: false)
        try send(#"{"op":"faceTake","entity":"hero","clip":"Line","take":{"cues":[{"start":0,"end":0.1,"control":"AA","strenth":0.2}]}}"#, ok: false)
        let before = try session.game.save()
        let preview = try send(#"{"op":"faceTake","entity":"hero","clip":"Line","path":"lines.json","preview":true}"#)
        XCTAssertEqual(try preview.at("/result/from")?.number, 6)
        XCTAssertEqual(try preview.at("/result/through")?.number, 126)
        XCTAssertEqual(try preview.at("/result/unmapped"), .array([.string("M"), .string("OO"), .string("blink"), .string("smile")]))
        XCTAssertEqual(try session.game.save(), before)
        try send(#"{"op":"faceTake","entity":"hero","clip":"Line","path":"lines.json"}"#)
        let clip = try XCTUnwrap(session.game.poseClips["Line"])
        XCTAssertEqual(clip.joints.first?.joint, "mixamorig:Head")
        try send(#"{"op":"save","path":"shot.scene.json"}"#)
        try FileManager.default.removeItem(at: root.appendingPathComponent("lines.json"))
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"load","path":"shot.scene.json"}"#)
        XCTAssertEqual(try send(query).at("/result/bindings"), map)
        XCTAssertEqual(session.game.poseClips["Line"], clip)
        try send(#"{"op":"faceTake","entity":"hero","clip":"Line","offset":12,"take":{"samples":[{"time":0,"weights":{"look":0.8}}]}}"#)
        XCTAssertNotEqual(session.game.poseClips["Line"], clip)
        try send(#"{"op":"faceMap","entity":"hero","bindings":[]}"#)
        XCTAssertNil(session.game.entities["hero"]?.faceMap)
    }
}
