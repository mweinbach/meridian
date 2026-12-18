import Foundation
import XCTest
@testable import Meridian
@testable import MeridianAgent

final class RetopologyCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var folder: URL { root.appendingPathComponent("Clay/Art/Models") }
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(#"{"op":"createProject","path":"Clay","folders":{"models":"Art/Models"}}"#)
        try send(#"{"op":"shape","kind":"sphere","name":"Ball","radius":1,"segments":48}"#)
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

    func testAModelOfQuadsIsRegisteredWithItsMeasurements() throws {
        let reply = try send(#"{"op":"retopologizeMesh","name":"Cage","source":"Ball","quads":400}"#)
        XCTAssertEqual(try reply.at("/as"), .string("model"))
        XCTAssertEqual(try reply.at("/path"), .string("Art/Models/Cage.glb"))
        XCTAssertEqual(try number(reply, "/quads"), 400, accuracy: 40)
        XCTAssertEqual(try reply.at("/triangles"), .integer(0))
        XCTAssertLessThanOrEqual(try number(reply, "/irregularVertices"), 24)
        XCTAssertLessThan(try number(reply, "/angleErrorMean"), 8)
        XCTAssertLessThan(try number(reply, "/angleError95"), 25)
        XCTAssertLessThan(try number(reply, "/distance"), 0.09, "half an edge of a 400-quad unit sphere")
        XCTAssertEqual(try number(reply, "/edgeLengthMean"), 0.177, accuracy: 0.02)
        XCTAssertEqual(try reply.at("/shells"), .integer(1))
        XCTAssertEqual(try number(reply, "/upper/1"), 1, accuracy: 0.01)
        XCTAssertEqual(try number(reply, "/fileBytes"), Double(try Data(contentsOf: folder.appendingPathComponent("Cage.glb")).count))
        XCTAssertNil(try? reply.at("/uv"))
        // The model holds each quad as two triangles and is closed.
        let model = try send(#"{"op":"inspectMesh","source":"Cage"}"#)
        XCTAssertEqual(try number(model, "/triangles"), try 2 * number(reply, "/quads"))
        XCTAssertEqual(try model.at("/parts/0/topology/isClosed"), .bool(true))
        XCTAssertEqual(try model.at("/parts/0/topology/isOriented"), .bool(true))
        // The same request writes the same bytes.
        let first = try Data(contentsOf: folder.appendingPathComponent("Cage.glb"))
        try send(#"{"op":"retopologizeMesh","name":"Cage","source":"Ball","quads":400}"#)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("Cage.glb")), first)
        // It survives save and reload, and the tool runs inside a worker draft like its neighbours.
        try send(#"{"op":"save"}"#)
        session = try AgentSession(workspace: root, project: "Clay")
        XCTAssertEqual(session.game.model("Cage")?.parts.first?.mesh.indices.count, Int(try number(reply, "/quads")) * 6)
        XCTAssertNotNil(session.catalog.operations["retopologizeMesh"])
    }

    func testAsShapeKeepsTheQuadsExactlyAndStaysEditable() throws {
        let reply = try send(#"{"op":"retopologizeMesh","name":"CageShape","source":"Ball","quads":400,"as":"shape","symmetry":"x"}"#)
        XCTAssertEqual(try reply.at("/as"), .string("shape"))
        XCTAssertNil(try? reply.at("/path"))
        let quads = Int(try number(reply, "/quads"))
        XCTAssertEqual(quads % 2, 0, "two mirrored halves")
        let recipe = try XCTUnwrap(session.game.shapes["CageShape"])
        XCTAssertEqual(recipe.kind, "polygons")
        let polygons = try session.game.shapePolygons("CageShape")
        XCTAssertEqual(polygons.faceCount, quads)
        XCTAssertTrue((0..<polygons.faceCount).allSatisfy { polygons.face($0).count == 4 })
        let topology = try send(#"{"op":"shapeTopology","name":"CageShape"}"#)
        XCTAssertEqual(try topology.at("/topology/faces"), .integer(quads))
        XCTAssertEqual(try topology.at("/topology/closed"), .bool(true))
        // An edit goes on top of it like on any shape.
        try send(#"{"op":"shapeEdits","name":"CageShape","action":"append","edits":[{"kind":"subdivide"}]}"#)
        XCTAssertEqual(try session.game.shapePolygons("CageShape").faceCount, 4 * quads)
        // A name in use is refused unless asked, and nothing changes on refusal.
        let before = session.game.shapes["CageShape"]
        let refusal = try send(#"{"op":"retopologizeMesh","name":"CageShape","source":"Ball","quads":200,"as":"shape"}"#, ok: false)
        XCTAssertTrue("\(refusal)".contains("already exists"), "\(refusal)")
        XCTAssertEqual(session.game.shapes["CageShape"], before)
        try send(#"{"op":"retopologizeMesh","name":"CageShape","source":"Ball","quads":200,"as":"shape","overwrite":true}"#)
        XCTAssertEqual(Double(try session.game.shapePolygons("CageShape").faceCount), 200, accuracy: 20)
        // Saved in the scene, it reloads as the same polygons.
        let kept = try session.game.shapePolygons("CageShape")
        try send(#"{"op":"save"}"#)
        session = try AgentSession(workspace: root, project: "Clay")
        XCTAssertEqual(try session.game.shapePolygons("CageShape"), kept)
    }

    func testUnwrapGuidesDensityAndEdgeLengthReachTheRemesher() throws {
        let flat = try send(#"{"op":"retopologizeMesh","name":"Flat","source":"Ball","edgeLength":0.2,"unwrap":true}"#)
        XCTAssertEqual(try number(flat, "/edgeLengthMean"), 0.2, accuracy: 0.03)
        XCTAssertGreaterThan(try number(flat, "/uv/0/charts"), 0)
        let laid = try send(#"{"op":"retopologizeMesh","name":"FlatShape","source":"Ball","quads":300,"as":"shape","unwrap":true}"#)
        XCTAssertGreaterThan(try number(laid, "/uv/0/charts"), 0)
        XCTAssertEqual(session.game.shapes["FlatShape"]?.edits?.map(\.kind), ["unwrap"])
        // A guide and a density change the result; both are checked by the engine.
        let plain = try send(#"{"op":"retopologizeMesh","name":"A","source":"Ball","quads":600,"as":"shape"}"#)
        let guide = #"[{"points":[[1,0,0],[0.7,0.5,0.5],[0,0.7,0.7],[-0.7,0.5,0.5],[-1,0,0]],"strength":1}]"#
        try send(#"{"op":"retopologizeMesh","name":"B","source":"Ball","quads":600,"as":"shape","guides":\#(guide)}"#)
        XCTAssertNotEqual(try session.game.shapePolygons("A"), try session.game.shapePolygons("B"))
        let count = try session.game.shapePolygons("Ball").vertexCount
        let density = "[" + (0..<count).map { $0 < count / 2 ? "3" : "1" }.joined(separator: ",") + "]"
        let dense = try send(#"{"op":"retopologizeMesh","name":"C","source":"Ball","quads":600,"as":"shape","density":\#(density)}"#)
        XCTAssertEqual(try number(dense, "/quads"), try number(plain, "/quads"), accuracy: 90)
        XCTAssertNotEqual(try session.game.shapePolygons("A"), try session.game.shapePolygons("C"))
    }

    func testModelPartsKeepTheirMaterialsAndTheirBorderIsAnEdgeLine() throws {
        try send(#"{"op":"shape","kind":"cylinder","name":"Drill","radius":0.25,"height":2,"segments":24}"#)
        try send(#"{"op":"booleanMesh","name":"Block","operation":"difference","a":"cube","b":"Drill"}"#)
        XCTAssertEqual(session.game.model("Block")?.parts.count, 2)
        let reply = try send(#"{"op":"retopologizeMesh","name":"BlockCage","source":"Block","quads":900}"#)
        XCTAssertEqual(session.game.model("BlockCage")?.parts.count, 2, "the faces of the bore are still their own part")
        XCTAssertEqual(try number(reply, "/quads"), 900, accuracy: 90)
        XCTAssertLessThan(try number(reply, "/distance"), 0.02)
        let whole = try send(#"{"op":"inspectMesh","source":"BlockCage","merge":true}"#)
        XCTAssertEqual(try whole.at("/parts/0/topology/isClosed"), .bool(true))
        XCTAssertEqual(try whole.at("/parts/0/topology/eulerCharacteristic"), .integer(0), "one hole through it")
        // One part alone is an open sheet with its border kept.
        let bore = try send(#"{"op":"retopologizeMesh","name":"Bore","source":"Block","part":1,"quads":200}"#)
        XCTAssertEqual(try bore.at("/triangles"), .integer(0))
        XCTAssertEqual(session.game.model("Bore")?.parts.count, 1)
    }

    func testSideTransferAndQuadEdgesReachTheModel() throws {
        let left = try send(#"{"op":"retopologizeMesh","name":"Left","source":"Ball","quads":400,"symmetry":"x","symmetrySide":"negative"}"#)
        XCTAssertEqual(try number(left, "/quads"), 400, accuracy: 40)
        XCTAssertEqual(try left.at("/repairedFaces"), .integer(0))
        // The model keeps which triangle sides are quad sides, so a wireframe preview draws the quads.
        let part = try XCTUnwrap(session.game.model("Left")?.parts.first?.mesh)
        let sides = try XCTUnwrap(part.topology.polygonEdges)
        XCTAssertEqual(sides.count * 3, part.indices.count)
        XCTAssertTrue(sides.allSatisfy { $0.nonzeroBitCount == 2 }, "every triangle is half a quad")
        let picture = folder.appendingPathComponent("Left.png")
        try send(#"{"op":"previewAsset","name":"Left","width":480,"height":360,"shading":"clay","wireframe":true,"png":"@models/Left.png"}"#)
        XCTAssertGreaterThan(try Data(contentsOf: picture).count, 1000)
        if let keep = ProcessInfo.processInfo.environment["MERIDIAN_QUAD_PICTURES"] {
            try? FileManager.default.copyItem(at: picture, to: URL(fileURLWithPath: keep).appendingPathComponent("model-wireframe.png"))
        }
        // UVs come over from the source with transfer, and a request for both layouts is refused.
        let carried = try send(#"{"op":"retopologizeMesh","name":"Carried","source":"Ball","quads":300,"transfer":true}"#)
        XCTAssertNil(try? carried.at("/uv"))
        let uvs = try XCTUnwrap(session.game.model("Carried")?.parts.first?.mesh.vertices.map(\.uv))
        XCTAssertTrue(uvs.contains { $0 != .zero })
        let refused = try send(#"{"op":"retopologizeMesh","name":"Both","source":"Ball","quads":300,"transfer":true,"unwrap":true}"#, ok: false)
        XCTAssertTrue("\(refused)".contains("unwrap or transfer"))
        let lone = try send(#"{"op":"retopologizeMesh","name":"Lone","source":"Ball","quads":300,"symmetrySide":"average"}"#, ok: false)
        XCTAssertTrue("\(lone)".contains("symmetrySide goes with symmetry"))
        XCTAssertNil(session.game.model("Both"))
        XCTAssertNil(session.game.model("Lone"))
    }

    func testBadRequestsAreRefusedAndLeaveNothingBehind() throws {
        func refused(_ fields: String, _ words: String, line: UInt = #line) throws {
            let error = try send(#"{"op":"retopologizeMesh","name":"Bad","source":"Ball",\#(fields)}"#, ok: false, line: line)
            XCTAssertTrue("\(error)".contains(words), "\(error)", line: line)
        }
        try refused(#""as":"model""#, "quads or edgeLength")
        try refused(#""quads":100,"edgeLength":0.1"#, "quads or edgeLength")
        try refused(#""quads":3"#, "6...120000")
        try refused(#""quads":100,"as":"blob""#, "model or shape")
        try refused(#""quads":100,"sharpAngle":1"#, "3...180")
        try refused(#""quads":100,"adaptive":2"#, "adaptive must be 0...1")
        try refused(#""quads":100,"symmetry":"w""#, "x, y or z")
        try refused(#""quads":100,"density":[1,2,3]"#, "one value per vertex")
        try refused(#""quads":100,"guides":[{"points":[[0,0,0]]}]"#, "Guide 0 needs")
        try refused(#""quads":100,"guides":[{"points":[[0,0,0],[1,0,0]],"pull":1}]"#, "pull")
        try refused(#""quads":100,"part":0"#, "only valid for model assets")
        try refused(#""quads":100,"as":"shape","path":"@models/x.glb""#, "path goes with a model")
        try refused(#""quads":100,"smooth":true"#, "smooth")
        let missing = try send(#"{"op":"retopologizeMesh","name":"Bad","source":"Nothing","quads":100}"#, ok: false)
        XCTAssertTrue("\(missing)".contains("Nothing"), "\(missing)")
        XCTAssertNil(session.game.model("Bad"))
        XCTAssertNil(session.game.shapes["Bad"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Bad.glb").path))
        // The schema an MCP client sees types every field.
        guard case .object(let guides)? = Catalog.retopologyParameter("guides", "", operation: "retopologizeMesh") else { return XCTFail("no schema") }
        XCTAssertEqual(guides["type"], .string("array"))
        XCTAssertNil(Catalog.retopologyParameter("guides", "", operation: "decimateMesh"))
        for field in try XCTUnwrap(Catalog.retopologyCommands["retopologizeMesh"]).fields.keys {
            XCTAssertNotNil(Catalog.retopologyParameter(field, "", operation: "retopologizeMesh"), field)
        }
    }
}
