import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class MeshToolCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var project: URL { root.appendingPathComponent("Dock") }
    private var folder: URL { project.appendingPathComponent("Art/Models") }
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

    /// Reopen the saved project in a fresh session.
    private func reopen() throws {
        try send(#"{"op":"save"}"#)
        session = try AgentSession(workspace: root, project: "Dock")
    }

    func testEditableObjectsRoundTripAndRejectPartialChanges() throws {
        try send(#"{"op":"put","name":"Port","mesh":"cube","position":[-2,0,0]}"#)
        try send(#"{"op":"put","name":"Starboard","mesh":"sphere","position":[2,0,0]}"#)
        let ids = try send(#"{"op":"editMeshes","objects":["Port","Starboard"],"edits":[{"kind":"transform","offset":[0,1,0]}]}"#)
        XCTAssertNotEqual(try ids.at("/Port"), try ids.at("/Starboard"))
        for id in ["Port", "Starboard"] {
            let key = try XCTUnwrap(session.game.entities[id]?.mesh)
            XCTAssertEqual(try ids.at("/" + id), .string(key))
            XCTAssertEqual(session.game.shapes[key]?.edits?.count, 1)
        }
        let original = session.game.shapes
        // Face 10 exists on the sphere, but not on the six-sided cube.
        try send(#"{"op":"editMeshes","objects":["Starboard","Port"],"edits":[{"kind":"transform","offset":[1,0,0],"select":{"kind":"index","element":"face","indices":[10]}}]}"#, ok: false)
        XCTAssertEqual(session.game.shapes, original)
        try reopen()
        XCTAssertEqual(session.game.shapes, original)
        XCTAssertTrue(try session.game.shapePolygons(try XCTUnwrap(session.game.entities["Port"]?.mesh)).bounds.low.y > 0)
    }

    func testBooleanRegistersAClosedModelThatSurvivesSaveAndReload() throws {
        try send(#"{"op":"shape","kind":"cylinder","name":"Drill","radius":0.25,"height":2,"segments":24}"#)
        let report = try send(#"{"op":"booleanMesh","name":"Block","operation":"difference","a":"cube","b":"Drill"}"#)
        // A unit cube less a 24-sided prism of circumradius 0.25 through its full height.
        let expected = 1 - 12 * sin(2 * Double.pi / 24) * 0.0625
        XCTAssertEqual(try report.at("/path"), .string("Art/Models/Block.glb"))
        XCTAssertEqual(try report.at("/operation"), .string("difference"))
        XCTAssertEqual(try report.at("/boolean/topology/isClosed"), .bool(true))
        XCTAssertEqual(try report.at("/boolean/topology/isOriented"), .bool(true))
        XCTAssertEqual(try report.at("/boolean/topology/eulerCharacteristic"), .integer(0))
        XCTAssertEqual(try number(report, "/boolean/topology/volume"), expected, accuracy: 1e-5)
        XCTAssertGreaterThan(try number(report, "/boolean/intersectionEdges"), 0)
        guard case .array(let parts) = try report.at("/parts") else { return XCTFail("Expected parts") }
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(try number(report, "/triangles"),
                       try number(report, "/boolean/trianglesFromFirst") + number(report, "/boolean/trianglesFromSecond"))
        XCTAssertEqual(try number(report, "/fileBytes"), Double(try Data(contentsOf: folder.appendingPathComponent("Block.glb")).count))
        XCTAssertTrue(try session.projectOverview().unsavedChanges)

        // Each part alone is an open sheet. Together they are the solid.
        let apart = try send(#"{"op":"inspectMesh","source":"Block"}"#)
        XCTAssertEqual(try apart.at("/parts/0/topology/isClosed"), .bool(false))
        let whole = try send(#"{"op":"inspectMesh","source":"Block","merge":true}"#)
        XCTAssertEqual(try whole.at("/parts/0/topology/isClosed"), .bool(true))
        XCTAssertEqual(try number(whole, "/parts/0/topology/volume"), expected, accuracy: 1e-5)

        try send(#"{"op":"put","name":"Bracket","mesh":"Block","position":[0,1,-3]}"#)
        let bytes = try Data(contentsOf: folder.appendingPathComponent("Block.glb"))
        try reopen()
        XCTAssertEqual(session.game.model("Block")?.parts.count, 2)
        XCTAssertEqual(try send(#"{"op":"inspectMesh","source":"Block","merge":true}"#), whole)
        XCTAssertEqual(try send(#"{"op":"assetInfo","name":"Block"}"#).at("/parts/0/triangles"), try report.at("/parts/0/triangles"))
        // The same request is the same file, bit for bit, and needs no overwrite.
        try send(#"{"op":"shape","kind":"cylinder","name":"Drill","radius":0.25,"height":2,"segments":24}"#)
        try send(#"{"op":"booleanMesh","name":"Block","operation":"difference","a":"cube","b":"Drill"}"#)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("Block.glb")), bytes)

        // Results feed later operations, with the second solid placed by a transform.
        let union = try send(#"{"op":"booleanMesh","name":"Capped","operation":"union","a":"Block","b":"sphere","position":[0,0.5,0],"scale":[0.5,0.5,0.5],"merge":true}"#)
        XCTAssertEqual(try union.at("/boolean/topology/isClosed"), .bool(true))
        XCTAssertGreaterThan(try number(union, "/boolean/topology/volume"), expected)
        XCTAssertEqual(session.game.model("Capped")?.parts.count, 1)
        let both = try send(#"{"op":"booleanMesh","name":"Core","operation":"intersection","a":"cube","b":"cube","position":[0.5,0.5,0.5]}"#)
        XCTAssertEqual(try number(both, "/boolean/topology/volume"), 0.125, accuracy: 1e-6)
    }

    func testRepairClosesOrientsAndReportsWhatItChanged() throws {
        // A tetrahedron with one face missing, one wound backwards and one repeated.
        try send(#"{"op":"writeMesh","name":"Broken","positions":[[0,0,0],[1,0,0],[0,1,0],[0,0,1]],"indices":[0,2,1, 0,3,1, 0,3,2, 0,2,1]}"#)
        let before = try send(#"{"op":"inspectMesh","source":"Broken"}"#)
        XCTAssertEqual(try before.at("/parts/0/topology/isClosed"), .bool(false))
        let report = try send(#"{"op":"repairMesh","name":"Mended","source":"Broken"}"#)
        XCTAssertEqual(try report.at("/parts/0/before/isClosed"), .bool(false))
        XCTAssertEqual(try report.at("/parts/0/before/isOriented"), .bool(false))
        XCTAssertEqual(try report.at("/parts/0/removedDuplicates"), .integer(1))
        XCTAssertEqual(try report.at("/parts/0/filledHoles"), .integer(1))
        XCTAssertEqual(try report.at("/parts/0/addedTriangles"), .integer(1))
        XCTAssertGreaterThanOrEqual(try number(report, "/parts/0/flippedTriangles"), 1)
        XCTAssertEqual(try report.at("/parts/0/topology/isClosed"), .bool(true))
        XCTAssertEqual(try report.at("/parts/0/topology/isOriented"), .bool(true))
        XCTAssertEqual(try report.at("/parts/0/topology/nonManifoldEdges"), .integer(0))
        XCTAssertEqual(try number(report, "/parts/0/topology/volume"), 1.0 / 6, accuracy: 1e-6)
        XCTAssertEqual(try report.at("/triangles"), .integer(4))
        // Holes can be left open, and a repaired solid is a valid boolean operand.
        let open = try send(#"{"op":"repairMesh","name":"Open","source":"Broken","fillHoles":0}"#)
        XCTAssertEqual(try open.at("/parts/0/topology/isClosed"), .bool(false))
        XCTAssertEqual(try open.at("/parts/0/topology/boundaryLoops"), .integer(1))
        try send(#"{"op":"booleanMesh","name":"Cut","operation":"difference","a":"Broken","b":"cube"}"#, ok: false)
        try send(#"{"op":"booleanMesh","name":"Cut","operation":"difference","a":"Mended","b":"cube","position":[0.75,0,0]}"#)
        try reopen()
        let after = try send(#"{"op":"inspectMesh","source":"Mended"}"#)
        XCTAssertEqual(try after.at("/parts/0/topology"), try report.at("/parts/0/topology"))
    }

    func testDecimateReachesATargetOrAnErrorBound() throws {
        try send(#"{"op":"generateMesh","form":"sphere","name":"Float","segments":48,"rings":24}"#)
        let quarter = try send(#"{"op":"decimateMesh","name":"Low","source":"Float","ratio":0.25}"#)
        XCTAssertEqual(try quarter.at("/parts/0/trianglesBefore"), .integer(2208))
        XCTAssertEqual(try quarter.at("/parts/0/reachedTarget"), .bool(true))
        XCTAssertLessThanOrEqual(try number(quarter, "/triangles"), 552)
        XCTAssertGreaterThan(try number(quarter, "/triangles"), 500)
        XCTAssertEqual(try quarter.at("/parts/0/topology/isClosed"), .bool(true))
        XCTAssertEqual(try quarter.at("/parts/0/topology/isManifold"), .bool(true))
        XCTAssertLessThan(try number(quarter, "/parts/0/error"), 0.02)
        let counted = try send(#"{"op":"decimateMesh","name":"Lower","source":"Float","triangles":200,"lockBoundaries":true}"#)
        XCTAssertLessThanOrEqual(try number(counted, "/triangles"), 200)
        let bounded = try send(#"{"op":"decimateMesh","name":"Near","source":"Float","maximumError":0.002}"#)
        XCTAssertLessThan(try number(bounded, "/triangles"), 2208)
        XCTAssertLessThanOrEqual(try number(bounded, "/parts/0/error"), 0.002)
        XCTAssertNil(try bounded.at("/parts/0/reachedTarget"))
        // A hard-edged solid keeps its corners however far it is asked to go.
        let box = try send(#"{"op":"decimateMesh","name":"Box","source":"cube","triangles":4,"sharpAngle":30}"#)
        XCTAssertEqual(try box.at("/triangles"), .integer(12))
        XCTAssertEqual(try box.at("/parts/0/reachedTarget"), .bool(false))
        for fields in [#""ratio":0.5,"triangles":10"#, #""ratio":0"#, #""ratio":1.5"#, #""triangles":-1"#, #""maximumError":-1"#,
                       #""sharpAngle":200,"ratio":0.5"#, #""lockBoundaries":true"#] {
            try send(#"{"op":"decimateMesh","name":"Bad","source":"Float",\#(fields)}"#, ok: false)
        }
        XCTAssertNil(session.game.model("Bad"))
        try reopen()
        XCTAssertEqual(session.game.model("Low")?.parts.first.map { $0.mesh.indices.count / 3 }, Int(try number(quarter, "/triangles")))
    }

    func testUnwrapPacksChartsAndTheLayoutReloads() throws {
        let cube = try send(#"{"op":"unwrapMesh","name":"Crate","source":"cube","method":"angle","resolution":256,"margin":2}"#)
        XCTAssertEqual(try cube.at("/parts/0/uv/charts"), .integer(6))
        XCTAssertEqual(try cube.at("/parts/0/uv/flippedTriangles"), .integer(0))
        XCTAssertEqual(try cube.at("/parts/0/uv/overlap"), .integer(0))
        XCTAssertEqual(try number(cube, "/parts/0/uv/angleDistortion"), 1, accuracy: 1e-4)
        XCTAssertEqual(try number(cube, "/parts/0/uv/areaDistortion"), 1, accuracy: 1e-4)
        XCTAssertGreaterThan(try number(cube, "/parts/0/uv/coverage"), 0.5)
        XCTAssertEqual(try cube.at("/triangles"), .integer(12))

        try send(#"{"op":"shape","kind":"torus","name":"Ring","radius":1,"thickness":0.3,"segments":24}"#)
        let ring = try send(#"{"op":"unwrapMesh","name":"RingUV","source":"Ring","relax":4}"#)
        XCTAssertEqual(try ring.at("/parts/0/uv/overlap"), .integer(0))
        XCTAssertEqual(try ring.at("/parts/0/uv/flippedTriangles"), .integer(0))
        XCTAssertGreaterThan(try number(ring, "/parts/0/uv/charts"), 1)
        XCTAssertLessThan(try number(ring, "/parts/0/uv/stretch"), 1.3)
        XCTAssertGreaterThan(try number(ring, "/parts/0/uv/texelsPerMeter"), 0)

        // Listed seams are cut on top of whatever the method finds.
        let plain = try send(#"{"op":"unwrapMesh","name":"Cut","source":"cube","method":"seams","seams":[[0,1]]}"#)
        XCTAssertGreaterThan(try number(plain, "/parts/0/uv/seamEdges"), 0)
        XCTAssertEqual(try plain.at("/parts/0/uv/overlap"), .integer(0))
        for fields in [#""method":"planar""#, #""seams":[[0,7]]"#, #""seams":[[0]]"#, #""seams":[[0,99]]"#, #""angle":181"#, #""maximumStretch":0.5"#,
                       #""resolution":8"#, #""margin":-1"#, #""relax":-1"#] {
            try send(#"{"op":"unwrapMesh","name":"Bad","source":"cube",\#(fields)}"#, ok: false)
        }
        // Vertex indices only mean something inside one part.
        try send(#"{"op":"booleanMesh","name":"Pair","operation":"union","a":"cube","b":"sphere","position":[0.5,0,0]}"#)
        try send(#"{"op":"unwrapMesh","name":"Bad","source":"Pair","seams":[[0,1]]}"#, ok: false)
        let pair = try send(#"{"op":"unwrapMesh","name":"PairUV","source":"Pair","resolution":512}"#)
        guard case .array(let parts) = try pair.at("/parts") else { return XCTFail("Expected parts") }
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(try pair.at("/parts/1/uv/overlap"), .integer(0))

        try reopen()
        let again = try send(#"{"op":"inspectMesh","source":"Crate","resolution":256}"#)
        XCTAssertEqual(try again.at("/parts/0/uv"), try cube.at("/parts/0/uv"))
        XCTAssertEqual(try again.at("/parts/0/topology/isClosed"), .bool(true))
    }

    func testRejectsBadSourcesNamesAndPaths() throws {
        try send(#"{"op":"shape","kind":"plane","name":"Sheet"}"#)
        XCTAssertEqual(try send(#"{"op":"inspectMesh","source":"Missing"}"#, ok: false).at("/code"), .string("notFound"))
        try send(#"{"op":"inspectMesh","source":"cube","part":0}"#, ok: false)
        try send(#"{"op":"inspectMesh","source":"cube","resolution":4}"#, ok: false)
        let sheet = try send(#"{"op":"inspectMesh","source":"Sheet"}"#)
        XCTAssertEqual(try sheet.at("/parts/0/topology/isClosed"), .bool(false))
        XCTAssertEqual(try sheet.at("/parts/0/topology/boundaryLoops"), .integer(1))

        guard case .string(let message) = try send(#"{"op":"booleanMesh","name":"Cut","operation":"difference","a":"cube","b":"Sheet"}"#, ok: false).at("/message") else {
            return XCTFail("Expected a message")
        }
        XCTAssertTrue(message.contains("closed"), message)
        guard case .string(let empty) = try send(#"{"op":"booleanMesh","name":"Cut","operation":"intersection","a":"cube","b":"cube","position":[5,0,0]}"#, ok: false).at("/message") else {
            return XCTFail("Expected a message")
        }
        XCTAssertTrue(empty.contains("do not overlap"), empty)
        try send(#"{"op":"booleanMesh","name":"Cut","operation":"difference","a":"cube","b":"cube","scale":[2,2,2]}"#, ok: false)
        for fields in [#""name":"Cut","operation":"xor","a":"cube","b":"sphere""#, #""name":"cube","operation":"union","a":"cube","b":"sphere""#,
                       #""name":"Sheet","operation":"union","a":"cube","b":"sphere""#, #""name":"Cut","operation":"union","a":"cube","b":"Nothing""#,
                       #""name":"Cut","operation":"union","a":"cube","b":"sphere","path":"@models/Cut.obj""#,
                       #""name":"Cut","operation":"union","a":"cube","b":"sphere","aPart":0"#,
                       #""name":"Cut","operation":"union","a":"cube","b":"sphere","scale":[0,1,1]"#,
                       #""name":"Cut","operation":"union","a":"cube""#, #""name":"Cut","operation":"union","a":"cube","b":"sphere","size":2"#] {
            try send("{\"op\":\"booleanMesh\",\(fields)}", ok: false)
        }
        XCTAssertNil(session.game.model("Cut"))
        XCTAssertTrue(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty)

        try send(#"{"op":"booleanMesh","name":"Cut","operation":"union","a":"cube","b":"sphere","position":[0.5,0.5,0.5]}"#)
        try send(#"{"op":"inspectMesh","source":"Cut","part":2}"#, ok: false)
        // A different result will not replace a file unless asked, and one file serves one asset.
        let clash = try send(#"{"op":"booleanMesh","name":"Cut","operation":"difference","a":"cube","b":"sphere","position":[0.5,0.5,0.5]}"#, ok: false)
        XCTAssertEqual(try clash.at("/code"), .string("fileExists"))
        try send(#"{"op":"booleanMesh","name":"Other","path":"@models/Cut.glb","operation":"difference","a":"cube","b":"sphere","position":[0.5,0.5,0.5],"overwrite":true}"#, ok: false)
        try send(#"{"op":"booleanMesh","name":"Cut","operation":"difference","a":"cube","b":"sphere","position":[0.5,0.5,0.5],"overwrite":true}"#)
        try send(#"{"op":"editScene","commands":[{"op":"repairMesh","name":"Part","source":"cube"}]}"#, ok: false)
    }

    func testMCPDescribesEveryParameterAndRunsATool() throws {
        let server = MCPServer(session: session)
        func rpc(_ method: String, _ params: String = "{}") throws -> JSON {
            let line = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(params)}"#
            let reply = try XCTUnwrap(server.execute(Data(line.utf8)))
            return try JSONDecoder().decode(JSON.self, from: reply)
        }
        _ = try rpc("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try rpc("tools/list").at("/result/tools") else { return XCTFail("Expected a tool list") }
        func properties(_ name: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, name)
            return try XCTUnwrap(tool.at("/inputSchema/properties"))
        }
        let boolean = try properties("booleanMesh")
        XCTAssertEqual(try boolean.at("/operation/enum"), .array([.string("union"), .string("difference"), .string("intersection")]))
        XCTAssertEqual(try boolean.at("/position/minItems"), .integer(3))
        XCTAssertEqual(try boolean.at("/bPart/type"), .string("integer"))
        XCTAssertEqual(try boolean.at("/merge/type"), .string("boolean"))
        XCTAssertEqual(try boolean.at("/yaw/type"), .string("number"))
        XCTAssertEqual(try boolean.at("/a/type"), .string("string"))
        let unwrap = try properties("unwrapMesh")
        XCTAssertEqual(try unwrap.at("/method/enum"), .array([.string("seams"), .string("angle"), .string("charts")]))
        XCTAssertEqual(try unwrap.at("/seams/items/items/type"), .string("integer"))
        XCTAssertEqual(try unwrap.at("/seams/items/maxItems"), .integer(2))
        XCTAssertEqual(try unwrap.at("/resolution/maximum"), .integer(16_384))
        XCTAssertEqual(try unwrap.at("/overwrite/type"), .string("boolean"))
        let decimate = try properties("decimateMesh")
        XCTAssertEqual(try decimate.at("/triangles/type"), .string("integer"))
        XCTAssertEqual(try decimate.at("/ratio/exclusiveMinimum"), .integer(0))
        XCTAssertEqual(try decimate.at("/lockBoundaries/type"), .string("boolean"))
        XCTAssertEqual(try properties("repairMesh").at("/weldDistance/type"), .string("number"))
        XCTAssertEqual(try properties("repairMesh").at("/fillHoles/type"), .string("integer"))
        XCTAssertEqual(try properties("inspectMesh").at("/part/minimum"), .integer(0))
        // Names shared with other tools keep their own meaning there.
        XCTAssertEqual(try properties("shape").at("/segments/maximum"), .integer(512))

        let response = try rpc("tools/call", #"{"name":"booleanMesh","arguments":{"name":"Lens","operation":"intersection","a":"sphere","b":"sphere","position":[0.5,0,0]}}"#)
        guard case .string(let result) = try response.at("/result/content/0/text") else { return XCTFail("Missing report") }
        let receipt = try JSONDecoder().decode(JSON.self, from: Data(result.utf8))
        XCTAssertEqual(try receipt.at("/result/boolean/topology/isClosed"), .bool(true))
        XCTAssertEqual(try receipt.at("/result/path"), .string("Art/Models/Lens.glb"))
        XCTAssertNotNil(session.game.model("Lens"))
    }

    func testAWorkerDraftCanOwnAToolResult() throws {
        try send(#"{"op":"save"}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"cut","title":"Cut the block","scopes":["/assets/Notch","/entities/Notch"]}]}"#)
        try send(#"{"op":"claimWork","worker":"cutter"}"#)
        let commands = #"[{"op":"booleanMesh","name":"Notch","operation":"difference","a":"cube","b":"sphere","position":[0.5,0.5,0.5]},{"op":"put","name":"Notch","mesh":"Notch"}]"#
        try send(#"{"op":"stageWork","task":"cut","worker":"cutter","revision":1,"submit":true,"commands":\#(commands)}"#)
        let file = folder.appendingPathComponent("Notch.glb")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(session.game.model("Notch"))
        try send(#"{"op":"mergeWork","task":"cut","revision":2}"#)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        session = try AgentSession(workspace: root, project: "Dock")
        let whole = try send(#"{"op":"inspectMesh","source":"Notch","merge":true}"#)
        XCTAssertEqual(try whole.at("/parts/0/topology/isClosed"), .bool(true))
        XCTAssertEqual(session.game.entities.count, 1)
    }
}
