import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class AssetLibraryAgentTests: XCTestCase {
    func testSessionUsesActiveSceneAndPersistsOnlyOnSave() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var session = try AgentSession(workspace: root)
        @discardableResult
        func request(_ line: String, ok: Bool = true, lineNumber: UInt = #line) throws -> JSON {
            let reply = try session.execute(Data(line.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response, as: UTF8.self), line: lineNumber)
            let json = try JSONDecoder().decode(JSON.self, from: reply.response)
            return try XCTUnwrap(json.at(ok ? "/result" : "/error"), line: lineNumber)
        }
        try request(#"{"op":"createProject","path":"Marina"}"#)
        let directory = root.appendingPathComponent("Marina")
        let source = directory.appendingPathComponent("Props.scene.json")
        let library = Game(terrain: false)
        try library.upsert(Entity(id: "Block", position: .zero))
        try library.save().write(to: source)
        XCTAssertEqual(try request(#"{"op":"libraryEntities","source":"Props.scene.json"}"#), .array([.string("Block")]))
        try request(#"{"op":"linkAsset","source":"Props.scene.json","entity":"Block","name":"Dock"}"#)
        let initial = try XCTUnwrap(session.game.assetLinks["Dock"])
        try request(#"{"op":"save"}"#)
        session = try AgentSession(workspace: root, project: "Marina")
        XCTAssertEqual(session.game.assetLinks["Dock"]?.id, initial.id)
        try request(#"{"op":"put","name":"Dock","position":[3,4,5]}"#)
        try library.upsert(Entity(id: "Block", mesh: "sphere", position: D3(1, 0, 0)))
        try library.save().write(to: source, options: .atomic)
        let report = try request(#"{"op":"assetLinks","name":"Dock"}"#)
        XCTAssertEqual(try report.at("/0/state"), .string("changed"))
        try request(#"{"op":"refreshAsset","name":"Dock"}"#)
        XCTAssertEqual(session.game.entities["Dock"]?.position, D3(3, 4, 5))
        XCTAssertEqual(session.game.entities["Dock"]?.mesh, "sphere")
        let current = try session.game.save()
        try request(#"{"op":"linkAsset","source":"Props.scene.json","entity":"Block","name":"Dock"}"#, ok: false)
        try request(#"{"op":"relinkAsset","source":"../Outside.scene.json","name":"Dock"}"#, ok: false)
        XCTAssertEqual(try session.game.save(), current)
        try FileManager.default.moveItem(at: source, to: directory.appendingPathComponent("New.scene.json"))
        try request(#"{"op":"relinkAsset","name":"Dock","source":"New.scene.json"}"#)
        XCTAssertEqual(session.game.assetLinks["Dock"]?.id, initial.id)
        try request(#"{"op":"makeAssetUnique","name":"Dock"}"#)
        XCTAssertTrue(session.game.assetLinks.isEmpty)
        try request(#"{"op":"save"}"#)
        session = try AgentSession(workspace: root, project: "Marina")
        XCTAssertEqual(session.game.entities["Dock"]?.mesh, "sphere")
        XCTAssertTrue(session.game.assetLinks.isEmpty)
    }
}
