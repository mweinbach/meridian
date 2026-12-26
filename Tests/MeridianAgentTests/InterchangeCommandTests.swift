import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class InterchangeCommandTests: XCTestCase {
    func testSceneFileCommandsPersistAndValidatePaths() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try AgentSession(workspace: folder)
        @discardableResult func call(_ line: String, ok: Bool = true) throws -> JSON {
            let response = try session.execute(Data(line.utf8))
            XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(512), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: response.response)
        }
        try call(#"{"op":"createProject","path":"Studio","remember":false}"#)
        try call(#"{"op":"put","name":"Plate","position":[0,1,0]}"#)
        let abc = try call(#"{"op":"exportAlembic","path":"plate.abc","root":"Plate","ticks":7,"stride":3}"#)
        XCTAssertEqual(try abc.at("/result/samples"), .integer(4))
        try call(#"{"op":"exportFBX","path":"pose.fbx","root":"Plate"}"#)
        try call(#"{"op":"importFBX","name":"Prop","source":"Studio/pose.fbx"}"#)
        try call(#"{"op":"importAlembic","name":"Take","source":"Studio/plate.abc","parent":"Prop"}"#)
        try call(#"{"op":"importAlembic","name":"Take","source":"Studio/plate.abc"}"#, ok: false)
        try call(#"{"op":"importFBX","name":"Other","source":"../pose.fbx"}"#, ok: false)
        try call(#"{"op":"exportFBX","path":"wrong.glb"}"#, ok: false)
        try call(#"{"op":"exportAlembic","path":"bad.abc","stride":0}"#, ok: false)
        try call(#"{"op":"save"}"#)
        let scene = try XCTUnwrap(session.link?.scene)
        try call(#"{"op":"reset"}"#)
        try call(#"{"op":"load","path":"\#(scene)"}"#)
        XCTAssertEqual(session.game.entities["Take"]?.parent, "Prop")
        XCTAssertNotNil(session.game.model("Prop/Model"))
        XCTAssertEqual(session.game.model("Take/Model")?.parts.count, 1)
    }
}
