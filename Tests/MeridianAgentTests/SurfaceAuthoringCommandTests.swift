import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class SurfaceAuthoringCommandTests: XCTestCase {
    func testPaintBakeClusterAndReimportWithRejectedReplacements() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        func send(_ request: String, ok: Bool = true, line: UInt = #line) throws {
            let reply = try session.execute(Data(request.utf8))
            XCTAssertEqual(reply.ok, ok, String(decoding: reply.response.prefix(512), as: UTF8.self), line: line)
        }

        try send(#"{"op":"createProject","path":"Studio","remember":false}"#)
        try send(#"{"op":"shape","name":"sheet","kind":"plane","segments":8}"#)
        let paint = #"""
        {"op":"paintTexture","name":"Print","width":4,"height":4,
         "layers":[{"shape":"rectangle","points":[[0,0],[1,1]],"color":[0.25,0,0]}]}
        """#
        try send(paint)
        try send(paint)
        try send(#"""
        {"op":"bakeORM","name":"sheet","size":64,"amount":0,"roughness":0.9,"floorRoughness":0.1,
         "roughnessPath":"@textures/Print.png","path":"@textures/Finish.png","registerAs":"Finish",
         "oilBase":0.1,"oilZones":[{"center":[0.5,0.5],"spread":[0.12,0.12],"weight":0.6}]}
        """#)
        let path = root.appendingPathComponent("Studio/Textures/Finish.png")
        let before = try Data(contentsOf: path)
        let finish = try XCTUnwrap(session.game.texture("Finish"))
        let center = finish.levels[0].pixels[32 * 64 + 32]
        // The paint file contains 137/255 in red. A roughness path reads the
        // channel as data, whereas the albedo loader decodes it as sRGB.
        XCTAssertEqual(center.y, 0.1 + 0.8 * (137.0 / 255), accuracy: 0.002)
        XCTAssertEqual(center.z, 0.698, accuracy: 0.003)
        try send(#"""
        {"op":"bakeORM","name":"sheet","size":64,"metallic":0.5,"oilBase":0.2,
         "path":"@textures/Finish.png","registerAs":"Finish","overwrite":true}
        """#, ok: false)
        XCTAssertEqual(try Data(contentsOf: path), before)
        XCTAssertTrue(session.game.texture("Finish") === finish)
        try send(#"{"op":"generateHairAtlas","name":"Fibers","size":512,"seed":-1}"#, ok: false)
        XCTAssertNil(session.game.texture("Fibers"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Studio/Textures/Fibers.png").path))

        try send(#"{"op":"put","name":"Card","mesh":"sheet","texture":"Print","orm":"Finish","shading":"skin"}"#)
        try send(#"{"op":"exportModel","name":"Card","cellSize":0.25,"registerAs":"Reduced"}"#)
        let part = try XCTUnwrap(session.game.model("Reduced")?.parts.first)
        XCTAssertLessThan(part.mesh.indices.count, try XCTUnwrap(session.game.mesh("sheet")).indices.count)
        XCTAssertEqual(part.material.kind, .skin)
        XCTAssertEqual(try XCTUnwrap(part.material.albedo?.levels.first?.pixels.first?.x), 0.25, accuracy: 0.003)
        XCTAssertEqual(part.material.orm?.levels.first?.pixels, finish.levels[0].pixels)
    }
}
