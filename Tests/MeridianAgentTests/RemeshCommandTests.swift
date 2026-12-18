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

    func testTurnedBrickKeepsItsEdgesAndCorners() throws {
        try send(#"{"op":"shape","name":"Brick","kind":"box","radius":0.5,"height":0.4,"edits":[{"kind":"transform","select":{"kind":"all"},"rotation":[0.3,0.5,0.2],"pivot":[0,0,0]}]}"#)
        let brick = try XCTUnwrap(session.game.model("Brick")?.parts.first?.mesh ?? session.game.mesh("Brick"))
        let report = try send(#"{"op":"remeshMesh","name":"BrickSharp","source":"Brick","resolution":64,"sharpAngle":30}"#)
        let voxel = Float(try number(report, "/voxel"))
        let out = SurfaceTree(try XCTUnwrap(session.game.model("BrickSharp")?.parts.first?.mesh))
        var corners: [V3] = []
        for v in brick.vertices where !corners.contains(where: { length($0 - v.position) < 1e-5 }) { corners.append(v.position) }
        XCTAssertEqual(corners.count, 8)
        var cornerMiss: Float = 0, edgeMiss: Float = 0
        for c in corners { cornerMiss = max(cornerMiss, out.closest(to: c)!.distance) }
        for a in 0..<corners.count {
            for b in (a + 1)..<corners.count {
                let d = length(corners[a] - corners[b])
                guard abs(d - 1) < 1e-3 || abs(d - 0.4) < 1e-3 else { continue }
                for k in 1..<40 { edgeMiss = max(edgeMiss, out.closest(to: corners[a] + (corners[b] - corners[a]) * (Float(k) / 40))!.distance) }
            }
        }
        XCTAssertLessThan(edgeMiss / voxel, 0.1)
        XCTAssertLessThan(cornerMiss / voxel, 0.15)
        XCTAssertEqual(try report.at("/eulerCharacteristic"), .integer(2))
        XCTAssertNil(try? report.at("/joinedPieces"))
    }

    func testCubeWithHairlineGapsComesOutSolidAndSaysSo() throws {
        // Six loose faces, each shrunk to 0.998 of its size about its middle, as scans and bad exports leave them.
        let faces: [[[Float]]] = [
            [[-0.5, -0.5, 0.5], [0.5, -0.5, 0.5], [0.5, 0.5, 0.5], [-0.5, 0.5, 0.5]],
            [[0.5, -0.5, -0.5], [-0.5, -0.5, -0.5], [-0.5, 0.5, -0.5], [0.5, 0.5, -0.5]],
            [[0.5, -0.5, 0.5], [0.5, -0.5, -0.5], [0.5, 0.5, -0.5], [0.5, 0.5, 0.5]],
            [[-0.5, -0.5, -0.5], [-0.5, -0.5, 0.5], [-0.5, 0.5, 0.5], [-0.5, 0.5, -0.5]],
            [[-0.5, 0.5, 0.5], [0.5, 0.5, 0.5], [0.5, 0.5, -0.5], [-0.5, 0.5, -0.5]],
            [[-0.5, -0.5, -0.5], [0.5, -0.5, -0.5], [0.5, -0.5, 0.5], [-0.5, -0.5, 0.5]],
        ]
        var positions: [String] = [], indices: [String] = []
        for (f, quad) in faces.enumerated() {
            let centre = (0..<3).map { k in quad.map { $0[k] }.reduce(0, +) / 4 }
            for p in quad { positions.append("[\((0..<3).map { String(centre[$0] + (p[$0] - centre[$0]) * 0.998) }.joined(separator: ","))]") }
            indices.append("\(4 * f),\(4 * f + 1),\(4 * f + 2),\(4 * f),\(4 * f + 2),\(4 * f + 3)")
        }
        try send(#"{"op":"writeMesh","name":"Gappy","positions":[\#(positions.joined(separator: ","))],"indices":[\#(indices.joined(separator: ","))]}"#)
        let report = try send(#"{"op":"remeshMesh","name":"GappySolid","source":"Gappy","resolution":32}"#)
        XCTAssertEqual(try number(report, "/joinedPieces"), 6)
        XCTAssertNil(try? report.at("/shell"))
        XCTAssertEqual(try report.at("/eulerCharacteristic"), .integer(2))
        let mesh = try XCTUnwrap(session.game.model("GappySolid")?.parts.first?.mesh)
        var volume: Float = 0
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[t])].position, b = mesh.vertices[Int(mesh.indices[t + 1])].position
            volume += dot(a, cross(b, mesh.vertices[Int(mesh.indices[t + 2])].position)) / 6
        }
        XCTAssertEqual(volume, 1, accuracy: 0.02)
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
