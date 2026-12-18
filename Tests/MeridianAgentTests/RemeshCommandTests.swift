import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class RemeshCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var folder: URL { root.appendingPathComponent("Dock/Art/Models") }
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(#"{"op":"createProject","path":"Dock","folders":{"models":"Art/Models"}}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func number(_ value: JSON, _ pointer: String, file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        try XCTUnwrap(value.at(pointer)?.number, pointer, file: file, line: line)
    }

    func testPreviewPredictsTheBuildAndWritesNothing() throws {
        let preview = try send(#"{"op":"remeshMesh","name":"Ball","source":"sphere","resolution":32,"previewOnly":true}"#)
        XCTAssertEqual(try preview.at("/previewOnly"), .bool(true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Ball.glb").path))
        XCTAssertNil(session.game.model("Ball"))
        let built = try send(#"{"op":"remeshMesh","name":"Ball","source":"sphere","resolution":32}"#)
        XCTAssertEqual(try built.at("/previewOnly"), .bool(false))
        XCTAssertEqual(try built.at("/closed"), .bool(true))
        XCTAssertEqual(try built.at("/eulerCharacteristic"), .integer(2))
        XCTAssertEqual(try built.at("/path"), .string("Art/Models/Ball.glb"))
        XCTAssertEqual(try number(built, "/voxel"), try number(preview, "/voxel"))
        XCTAssertEqual(try built.at("/cells"), try preview.at("/cells"))
        XCTAssertEqual(try number(built, "/faces"), try number(preview, "/faces"), accuracy: 0.1 * (try number(built, "/faces")))
        XCTAssertEqual(try number(built, "/polygonBytes"), try number(preview, "/polygonBytes"), accuracy: 0.15 * (try number(built, "/polygonBytes")))
        XCTAssertEqual(try number(built, "/fileBytes"), Double(try Data(contentsOf: folder.appendingPathComponent("Ball.glb")).count))
        XCTAssertNotNil(session.game.model("Ball"))
        // The same request writes the same bytes and needs no overwrite.
        let bytes = try Data(contentsOf: folder.appendingPathComponent("Ball.glb"))
        try send(#"{"op":"remeshMesh","name":"Ball","source":"sphere","resolution":32,"threads":3}"#)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("Ball.glb")), bytes)
    }

    func testPlacedSourcesFuseAndKeepAPartEach() throws {
        let report = try send(#"{"op":"remeshMesh","name":"Pair","faces":4000,"sharpAngle":40,"sources":[{"source":"sphere"},{"source":"cube","position":[0.5,0,0],"scale":[0.8,0.8,0.8],"yaw":0.3}]}"#)
        XCTAssertEqual(try report.at("/closed"), .bool(true))
        XCTAssertEqual(try report.at("/eulerCharacteristic"), .integer(2))
        XCTAssertEqual(try number(report, "/faces"), 4000, accuracy: 600)
        guard case .array(let parts) = try report.at("/parts") else { return XCTFail("Expected parts") }
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(session.game.model("Pair")?.parts.count, 2)
        XCTAssertGreaterThan(try number(report, "/sharpEdges"), 0)
        // One part when attributes are not carried.
        let plain = try send(#"{"op":"remeshMesh","name":"Plain","resolution":24,"transfer":false,"sources":[{"source":"sphere"},{"source":"cube","position":[0.5,0,0]}]}"#)
        XCTAssertEqual(session.game.model("Plain")?.parts.count, 1)
        XCTAssertNil(try? plain.at("/unmatched"))
    }

    func testTransferCopiesOntoAnotherMesh() throws {
        try send(#"{"op":"remeshMesh","name":"Skin","source":"sphere","resolution":24,"transfer":false}"#)
        let report = try send(#"{"op":"transferAttributes","name":"Dressed","target":"Skin","source":"sphere"}"#)
        XCTAssertEqual(try number(report, "/unmatched"), 0)
        XCTAssertEqual(try number(report, "/triangles"), try number(try send(#"{"op":"inspectMesh","source":"Skin"}"#), "/parts/0/triangles"))
        let model = try XCTUnwrap(session.game.model("Dressed"))
        XCTAssertTrue(model.parts[0].mesh.vertices.contains { $0.uv != .zero })
    }

    func testBadRequestsAreRefused() throws {
        try send(#"{"op":"remeshMesh","name":"A","source":"sphere","resolution":2}"#, ok: false)
        try send(#"{"op":"remeshMesh","name":"A","source":"sphere","resolution":16,"size":0.1}"#, ok: false)
        try send(#"{"op":"remeshMesh","name":"A","source":"sphere","sharpAngle":200}"#, ok: false)
        try send(#"{"op":"remeshMesh","name":"A","source":"sphere","symmetry":"w"}"#, ok: false)
        try send(#"{"op":"remeshMesh","name":"A"}"#, ok: false)
        try send(#"{"op":"remeshMesh","name":"A","source":"sphere","sources":[{"source":"cube"}]}"#, ok: false)
        try send(#"{"op":"remeshMesh","name":"A","sources":[{"source":"cube","spin":1}]}"#, ok: false)
        try send(#"{"op":"remeshMesh","name":"A","sources":[]}"#, ok: false)
        try send(#"{"op":"remeshMesh","name":"A","source":"nothing"}"#, ok: false)
        try send(#"{"op":"transferAttributes","name":"B","target":"cube","source":"sphere","normalAngle":-1}"#, ok: false)
        try send(#"{"op":"transferAttributes","name":"B","target":"cube","source":"sphere","distance":0}"#, ok: false)
        XCTAssertNil(session.game.model("A"))
        XCTAssertNil(session.game.model("B"))
    }

    func testSchemaDescribesBothOperations() throws {
        for op in ["remeshMesh", "transferAttributes"] { XCTAssertNotNil(session.catalog.operations[op], op) }
        XCTAssertEqual(try Catalog.remeshParameter("resolution", "", operation: "remeshMesh")?.at("/maximum"), .real(2048))
        XCTAssertNil(Catalog.remeshParameter("resolution", "", operation: "decimateMesh"))
        let index = ToolIndex(operations: session.catalog.operations)
        for (query, wanted) in [("voxel remesh", "remeshMesh"), ("remesh into quads", "remeshMesh"), ("transfer uvs", "transferAttributes"),
                                ("copy attributes onto a remeshed mesh", "transferAttributes")] {
            XCTAssertTrue(index.search(query).prefix(5).contains(wanted), "\(query): \(index.search(query).prefix(5))")
        }
    }
}
