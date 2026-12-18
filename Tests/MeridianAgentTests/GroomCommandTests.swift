import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class GroomCommandTests: XCTestCase {
    private var root: URL!
    private var session: AgentSession!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func run(_ op: String, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(op.utf8))
        XCTAssertTrue(reply.ok, String(decoding: reply.response, as: UTF8.self), file: file, line: line)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: reply.response).at("/result"), file: file, line: line)
    }

    func testGrowStrokesPreviewAndPictureAiming() throws {
        _ = try run(#"{"op":"shape","name":"Head","kind":"sphere","radius":0.14,"segments":24}"#)
        _ = try run(#"{"op":"generateHairAtlas","name":"HairMap","size":512,"seed":3,"color":[0.18,0.09,0.03]}"#)

        // Grow on top of head with facing and symmetry.
        let grown = try run(#"{"op":"growGroom","name":"Mane","surface":"Head","count":80,"length":0.09,"points":8,"width":0.014,"facing":[0,1,0],"facingMin":0.35,"symmetry":{"mirror":["x"]},"seed":7}"#)
        XCTAssertGreaterThanOrEqual(try grown.at("/guides")?.number ?? 0, 60)
        XCTAssertEqual(try grown.at("/surface"), .string("Head"))

        // Render preview sheet and verify PNG file exists + pictures returned.
        let preview = try run(#"{"op":"groomPreview","name":"Mane","hairTexture":"HairMap","views":["front","right","top","threeQuarter"],"width":512,"height":512,"grid":true,"png":"mane-0.png"}"#)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("mane-0.png").path))
        let pictures = try XCTUnwrap(preview.at("/pictures"))
        guard case .array(let picList) = pictures else { return XCTFail("Expected pictures array") }
        XCTAssertEqual(picList.count, 4)

        let beforeGuides = try XCTUnwrap(session.game.groom("Mane"))

        // Picture-aimed comb stroke using uv + preview name + pictureRadius, with before & after PNGs.
        let comb = try run(#"{"op":"groomStrokes","name":"Mane","strokes":[{"tool":"comb","brush":{"pictureRadius":0.22,"strength":0.9},"path":{"uv":[[0.5,0.28],[0.38,0.32],[0.26,0.42]],"preview":"right"}}],"preview":{"views":["front","right"],"width":512,"height":256,"beforePng":"before.png","png":"after.png"}}"#)
        XCTAssertGreaterThan(try comb.at("/moved")?.number ?? 0, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("before.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("after.png").path))
        XCTAssertNotNil(try? comb.at("/beforePreview/png"))
        XCTAssertNotNil(try? comb.at("/preview/png"))

        let afterComb = try XCTUnwrap(session.game.groom("Mane"))
        XCTAssertNotEqual(try beforeGuides.encoded(), try afterComb.encoded())

        // Picture-aimed cut using imagePixels + sheet from groomPreview reply.
        let sheetJSON = String(decoding: try JSONEncoder().encode(pictures), as: UTF8.self)
        let cut = try run(#"{"op":"groomStrokes","name":"Mane","sheet":\#(sheetJSON),"strokes":[{"tool":"cut","brush":{"radius":0.06,"strength":1},"path":{"imagePixels":[[360,90],[360,120]],"picture":"right"}}]}"#)
        XCTAssertGreaterThanOrEqual(try cut.at("/guides")?.number ?? 0, 1)

        // previewOnly leaves groom unchanged.
        let snapshot = try XCTUnwrap(session.game.groom("Mane")).encoded()
        let dry = try run(#"{"op":"groomStrokes","name":"Mane","previewOnly":true,"strokes":[{"tool":"part","brush":{"radius":0.1,"strength":1},"path":{"points":[[0,0.14,0.08],[0,0.14,-0.08]]}}]}"#)
        XCTAssertEqual(try dry.at("/previewOnly"), .bool(true))
        XCTAssertEqual(try XCTUnwrap(session.game.groom("Mane")).encoded(), snapshot)

        // Failed stroke (deleting everything) leaves groom and disk unchanged.
        let failReply = try session.execute(Data(#"{"op":"groomStrokes","name":"Mane","strokes":[{"tool":"delete","brush":{"radius":5,"strength":1},"path":{"points":[[0,0,0]]}}]}"#.utf8))
        XCTAssertFalse(failReply.ok)
        XCTAssertEqual(try XCTUnwrap(session.game.groom("Mane")).encoded(), snapshot)
    }

    func testGrowWithSculptMaskAndShapeSelection() throws {
        _ = try run(#"{"op":"shape","name":"Ball","kind":"sphere","radius":0.2,"segments":16}"#)
        _ = try run(#"{"op":"sculptCreate","name":"HeadSculpt","shape":"Ball","subdivide":1}"#)
        _ = try run(#"{"op":"sculptMask","name":"HeadSculpt","mask":{"kind":"normal","direction":[0,1,0],"angle":0.6}}"#)
        let grown = try run(#"{"op":"growGroom","name":"Cap","surface":"HeadSculpt","count":32,"length":0.08,"mask":true,"seed":2}"#)
        XCTAssertEqual(try grown.at("/guides"), .integer(32))

        // Named selection on a shape.
        _ = try run(#"{"op":"shape","name":"Box","kind":"box","radius":0.2,"height":0.4,"edits":[{"kind":"selection","name":"top","select":{"kind":"normal","direction":[0,1,0]}}]}"#)
        let boxHair = try run(#"{"op":"growGroom","name":"BoxTuft","surface":"Box","selection":"top","count":16,"length":0.05,"seed":3}"#)
        XCTAssertEqual(try boxHair.at("/guides"), .integer(16))
        let groom = try XCTUnwrap(session.game.groom("BoxTuft"))
        XCTAssertTrue(groom.guides.allSatisfy { abs($0.points[0].y - 0.2) < 1e-4 })
    }

    func testMCPSchemaAndMediaTools() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let list = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: list)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }
        for name in ["growGroom", "groomStrokes", "groomPreview"] {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, "Missing \(name)")
            XCTAssertEqual(try tool.at("/inputSchema/properties/includeMedia/type"), .string("boolean"), "\(name) must support includeMedia")
        }
    }
}
