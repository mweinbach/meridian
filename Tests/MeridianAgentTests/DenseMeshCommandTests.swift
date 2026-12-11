import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class DenseMeshCommandTests: XCTestCase {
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

    func testRefineModelPreflightsAndPreservesTheSource() throws {
        let info = try send(#"{"op":"generateMesh","form":"sphere","name":"Float","segments":18,"rings":9}"#)
        let source = folder.appendingPathComponent("Float.glb")
        let result = folder.appendingPathComponent("Smooth.glb")
        let original = try Data(contentsOf: source)
        let request = #""op":"refineModel","source":"@models/Float.glb","path":"@models/Smooth.glb","parts":[0],"registerAs":"Smooth""#
        let estimate = try send("{" + request + #","previewOnly":true}"#)
        let count = try XCTUnwrap(info.at("/triangles")?.number)
        XCTAssertEqual(try estimate.at("/triangles")?.number, count * 4)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path))
        XCTAssertNil(session.game.model("Smooth"))
        try send("{" + request + #","triangleBudget":4}"#, ok:false)
        try send(#"{"op":"refineModel","source":"@models/Float.glb","path":"@models/Float.glb","parts":[0],"overwrite":true}"#, ok:false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path))
        let report = try send("{" + request + "}")
        XCTAssertEqual(report,estimate)
        XCTAssertEqual(try Data(contentsOf:source), original)
        XCTAssertEqual(try XCTUnwrap(session.game.model("Smooth")).parts.first?.mesh.indices.count, Int(count)*12)
    }

    func testRefinementSwapsOneEmbeddedMapWithoutLosingSiblingBindings() throws {
        try send(#"{"op":"generateMaterial","name":"Stone","pattern":"granite","size":64}"#)
        try send(#"{"op":"put","name":"Sample","mesh":"cube","material":"Stone"}"#)
        try send(#"{"op":"exportModel","name":"Sample"}"#)
        let src = folder.appendingPathComponent("Sample.glb")
        let result = folder.appendingPathComponent("Finish.glb")
        let original = try Data(contentsOf: src)
        let before = try GLBRefinement(data: original)
        let request = #""op":"refineModel","source":"@models/Sample.glb","path":"@models/Finish.glb","parts":[0],"registerAs":"Finish""#
        let report = try send("{" + request + #","previewOnly":true}"#)
        XCTAssertEqual(try report.at("/sourceImages/1/width"),.integer(64))
        XCTAssertEqual(try report.at("/sourceImages/1/replaceable"),.bool(true))
        XCTAssertEqual(try report.at("/sourceImages/1/bindings/0"),.string("Sample 1 / normal"))
        XCTAssertEqual(try report.at("/sourceImages/2/bindings/1"),.string("Sample 1 / metallicRoughness"))
        try send(#"{"op":"generateMaterial","name":"Fine","pattern":"granite","size":128}"#)
        let replacement = #"{"index":1,"path":"@textures/Fine/normal.png"}"#
        let bad = project.appendingPathComponent("bad.png")
        try Data([137,80,78,71,13,10,26,10]).write(to: bad)
        for input in [replacement + "," + replacement, #"{"index":8,"path":"@textures/Fine/normal.png"}"#,
                      #"{"index":1,"path":"../bad.png"}"#, #"{"index":1,"path":"bad.png"}"#] {
            try send("{" + request + #","replaceImages":[\#(input)]}"#, ok:false)
            XCTAssertFalse(FileManager.default.fileExists(atPath:result.path))
            XCTAssertNil(session.game.model("Finish"))
        }
        let operation = "{" + request + #","replaceImages":[\#(replacement)]"#
        try send(operation + #","previewOnly":true}"#)
        XCTAssertFalse(FileManager.default.fileExists(atPath:result.path))
        try send(operation + "}")
        let after = try GLBRefinement(data: Data(contentsOf: result))
        XCTAssertEqual(try Data(contentsOf:src),original)
        XCTAssertEqual(try after.image(at:0),try before.image(at:0))
        XCTAssertEqual(try after.image(at:2),try before.image(at:2))
        XCTAssertNotEqual(try after.image(at:1),try before.image(at:1))
        let m = try XCTUnwrap(session.game.model("Finish")?.parts.first?.material)
        XCTAssertEqual(m.normalMap?.levels.first?.width,128)
        XCTAssertEqual(m.albedo?.levels.first?.width,64)
    }

    func testMCPGeneratesACompactParametricModelAndReportsExactCounts() throws {
        let server = MCPServer(session: session)
        func rpc(_ method: String, _ params: String = "{}") throws -> JSON {
            let line = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(params)}"#
            let reply = try XCTUnwrap(server.execute(Data(line.utf8)))
            return try JSONDecoder().decode(JSON.self, from: reply)
        }
        _ = try rpc("initialize", #"{"protocolVersion":"2025-11-25"}"#)
        guard case .array(let tools) = try rpc("tools/list").at("/result/tools") else {
            return XCTFail("Expected a tool list")
        }
        let mesh = try XCTUnwrap(tools.first { try $0.at("/name") == .string("generateMesh") })
        let refine = try XCTUnwrap(tools.first { try $0.at("/name") == .string("refineModel") })
        let item = try XCTUnwrap(refine.at("/inputSchema/properties/replaceImages/items"))
        XCTAssertEqual(try item.at("/properties/index/type"),.string("integer"))
        XCTAssertEqual(try item.at("/properties/path/type"),.string("string"))
        let props = try XCTUnwrap(mesh.at("/inputSchema/properties"))
        XCTAssertEqual(try props.at("/segments/maximum"), .integer(16_384))
        XCTAssertEqual(try props.at("/profile/items/maxItems"), .integer(2))
        XCTAssertEqual(try props.at("/heightMap/type"), .string("string"))
        XCTAssertEqual(try props.at("/previewOnly/type"), .string("boolean"))
        XCTAssertEqual(try props.at("/triangleBudget/maximum"), .integer(8_388_608))
        XCTAssertEqual(try props.at("/levels/maximum"), .integer(11))

        let estimate = try send(#"{"op":"generateMesh","form":"sphere","name":"Fender","segments":2048,"rings":1024,"previewOnly":true}"#)
        XCTAssertEqual(try estimate.at("/triangles"), .integer(4_190_208))
        XCTAssertEqual(try estimate.at("/vertices"), .integer(2_100_223))
        XCTAssertFalse(try session.projectOverview().unsavedChanges)
        XCTAssertNil(session.game.model("Fender"))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)

        let response = try rpc("tools/call", #"{"name":"generateMesh","arguments":{"name":"Fender","form":"sphere","segments":48,"rings":24}}"#)
        guard case .string(let result) = try response.at("/result/content/0/text") else { return XCTFail("Missing report") }
        let receipt = try JSONDecoder().decode(JSON.self, from: Data(result.utf8))
        XCTAssertEqual(try receipt.at("/result/triangles"), .integer(2208))
        XCTAssertEqual(try receipt.at("/result/path"), .string("Art/Models/Fender.glb"))
        XCTAssertTrue(try session.projectOverview().unsavedChanges)
        XCTAssertEqual(try send(#"{"op":"assetInfo","name":"Fender"}"#).at("/parts/0/triangles"), .integer(2208))
    }

    func testRegisteredLinearHeightAndPBRMapsSurviveBinarySceneRoundTrip() throws {
        try send(#"{"op":"generateMaterial","name":"Stone","pattern":"granite","size":64,"heightMap":true}"#)
        let height = try XCTUnwrap(session.game.texture("Stone/height"))
        let request = #"{"op":"generateMesh","form":"plane","name":"Shelf","span":[4,2],"segments":128,"rings":64,"heightMap":"Stone/height","uvScale":[2,1],"displacement":0.08}"#
        let report = try send(request)
        let glb = folder.appendingPathComponent("Shelf.glb")
        let data = try Data(contentsOf: glb)
        XCTAssertTrue(data.starts(with: [0x67, 0x6c, 0x54, 0x46]))
        XCTAssertEqual(try report.at("/fileBytes"), .integer(data.count))
        XCTAssertEqual(try report.at("/heightLOD"), .integer(0))
        XCTAssertEqual(try send(request), report)
        let original = try XCTUnwrap(session.game.model("Shelf")?.parts.first)
        let sample = original.mesh.vertices[179]
        XCTAssertEqual(sample.position.y, (height.sample(sample.uv, lod: 0).x - 0.5) * 0.08, accuracy: 0.000001)
        XCTAssertTrue(original.mesh.vertices.contains { abs($0.position.y) > 0.00001 })
        try send(#"{"op":"put","name":"Breakwater","mesh":"Shelf","position":[0,0,-3],"material":"Stone"}"#)
        try send(#"{"op":"save"}"#)
        session = try AgentSession(workspace: root, project: "Dock")
        let loaded = try XCTUnwrap(session.game.model("Shelf")?.parts.first)
        XCTAssertEqual(loaded.materialName, original.materialName)
        XCTAssertEqual(loaded.material.roughness, original.material.roughness)
        XCTAssertEqual(loaded.material.metallic, original.material.metallic)
        XCTAssertEqual(loaded.mesh.indices, original.mesh.indices)
        XCTAssertEqual(loaded.mesh.vertices.count, original.mesh.vertices.count)
        for (a, b) in zip(original.mesh.vertices, loaded.mesh.vertices) {
            XCTAssertEqual(a.position, b.position)
            XCTAssertEqual(a.uv, b.uv)
            XCTAssertEqual(a.normal, b.normal)
        }
        let draw = try XCTUnwrap(session.game.scene(indirect: false).allDraws.first { $0.mesh === loaded.mesh })
        XCTAssertNotNil(draw.material.albedo)
        XCTAssertNotNil(draw.material.normalMap)
        XCTAssertNotNil(draw.material.orm)
    }

    func testInvalidOrConflictingCommandsLeaveFilesAndLiveAssetsIntact() throws {
        for fields in [#""form":"plane","segments":2048,"rings":2048,"triangleBudget":1000"#,
                       #""form":"sphere","span":[2,2]"#, #""form":"torus","radius":0.1,"tubeRadius":0.1"#,
                       #""form":"lathe","profile":[[0.2,1],[0.4,-1]]"#, #""form":"plane","heightMap":"missing""#,
                       #""form":"plane","channel":"red""#, #""form":"plane","path":"../escape.glb""#,
                       #""form":"plane","path":"wrong.obj""#] {
            try send(#"{"op":"generateMesh","name":"Part",\#(fields)}"#, ok: false)
        }
        try send(#"{"op":"editScene","commands":[{"op":"generateMesh","name":"Part","form":"plane"}]}"#, ok: false)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        try send(#"{"op":"generateMesh","name":"Part","form":"torus","segments":24,"rings":12}"#)
        let url = folder.appendingPathComponent("Part.glb")
        let data = try Data(contentsOf: url)
        let live = try XCTUnwrap(session.game.model("Part")?.parts.first?.mesh)
        try send(#"{"op":"generateMesh","name":"Part","form":"plane","segments":2}"#, ok: false)
        try send(#"{"op":"generateMesh","name":"Other","path":"@models/Part.glb","form":"plane","overwrite":true}"#, ok: false)
        XCTAssertTrue(session.game.model("Part")?.parts.first?.mesh === live)
        XCTAssertEqual(try Data(contentsOf: url), data)
        try send(#"{"op":"generateMesh","name":"Part","form":"plane","segments":2,"overwrite":true}"#)
        XCTAssertEqual(session.game.model("Part")?.parts.first?.mesh.indices.count, 24)
        XCTAssertNotEqual(try Data(contentsOf: url), data)
    }

    func testCannotReplaceAnActiveRigWithAStaticModel() throws {
        let courier = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models/Courier.gltf")
        try FileManager.default.copyItem(at: courier, to: folder.appendingPathComponent("Courier.gltf"))
        try send(#"{"op":"asset","kind":"model","name":"Courier","path":"@models/Courier.gltf"}"#)
        try send(#"{"op":"put","name":"Walker","mesh":"Courier","animation":"Wave"}"#)
        try send(#"{"op":"generateMesh","name":"Solid","form":"plane","segments":4}"#)
        let protected = folder.appendingPathComponent("Replacement.glb")
        let marker = Data("preserve existing output".utf8)
        try marker.write(to: protected)
        try send(#"{"op":"refineModel","source":"@models/Solid.glb","path":"@models/Replacement.glb","parts":[0],"registerAs":"Courier","overwrite":true}"#, ok:false)
        XCTAssertEqual(try Data(contentsOf:protected),marker)
        try send(#"{"op":"generateMesh","name":"Courier","form":"plane","segments":4,"overwrite":true}"#, ok: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Courier.glb").path))
        XCTAssertEqual(session.game.entities["Walker"]?.animation, "Wave")
        XCTAssertEqual(session.game.meridianAssets["Courier"]?.path, "Art/Models/Courier.gltf")
    }

    func testWorkerBuildsIntoPrivateDraftAndMergesTheRegisteredGLB() throws {
        try send(#"{"op":"planWork","tasks":[{"task":"mill","title":"Turn a bollard","scopes":["/assets/Bollard","/entities/Post"]}]}"#)
        try send(#"{"op":"claimWork","worker":"modeler","task":"mill"}"#)
        try send(#"{"op":"stageWork","task":"mill","worker":"modeler","revision":1,"submit":true,"commands":[{"op":"generateMesh","name":"Bollard","form":"lathe","profile":[[0.2,-0.5],[0.15,0.3],[0.22,0.4]],"segments":20,"rings":10},{"op":"put","name":"Post","mesh":"Bollard"}]}"#)
        let path = folder.appendingPathComponent("Bollard.glb").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertNil(session.game.model("Bollard"))
        try send(#"{"op":"mergeWork","task":"mill","revision":2}"#)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        let reopened = try AgentSession(workspace: root, project: "Dock")
        XCTAssertEqual(reopened.game.entities["Post"]?.mesh, "Bollard")
        XCTAssertEqual(reopened.game.model("Bollard")?.parts.first?.mesh.indices.count, 20 * 9 * 6)
    }

    func testRefinesASourceModelPartAndShapeWithoutChangingEither() throws {
        try send(#"{"op":"shape","name":"Trim","kind":"cylinder","segments":8}"#)
        try send(#"{"op":"put","name":"Hull","mesh":"cube"}"#)
        try send(#"{"op":"put","name":"Edge","parent":"Hull","mesh":"Trim"}"#)
        try send(#"{"op":"exportModel","name":"Hull","registerAs":"HullSource"}"#)
        let source = try XCTUnwrap(session.game.model("HullSource")?.parts[1].mesh)
        let base = try XCTUnwrap(session.game.mesh("Trim"))
        try send(#"{"op":"generateMesh","name":"Fine","form":"refine","source":"HullSource"}"#, ok: false)
        try send(#"{"op":"generateMesh","name":"Fine","form":"refine","source":"HullSource","part":2}"#, ok: false)
        try send(#"{"op":"generateMesh","name":"HullSource","form":"refine","source":"HullSource","part":0}"#, ok: false)
        try send(#"{"op":"generateMesh","name":"Fine","form":"refine","source":"Trim","part":0}"#, ok: false)
        let estimate = try send(#"{"op":"generateMesh","name":"Fine","form":"refine","source":"HullSource","part":1,"levels":3,"previewOnly":true}"#)
        XCTAssertNil(try estimate.at("/segments"))
        XCTAssertEqual(try estimate.at("/levels"), .integer(3))
        let result = try send(#"{"op":"generateMesh","name":"Fine","form":"refine","source":"HullSource","part":1,"levels":3}"#)
        XCTAssertEqual(try estimate.at("/vertices"), try result.at("/vertices"))
        XCTAssertEqual(try result.at("/triangles"), .integer(source.indices.count / 3 * 64))
        let fine = try XCTUnwrap(session.game.model("Fine")?.parts[0].mesh)
        XCTAssertEqual(fine.indices.count, source.indices.count * 64)
        try send(#"{"op":"generateMesh","name":"Copy","form":"refine","source":"Trim","levels":0}"#)
        XCTAssertEqual(session.game.model("Copy")?.parts[0].mesh.indices, base.indices)
        XCTAssertTrue(session.game.mesh("Trim") === base)
        XCTAssertTrue(session.game.model("HullSource")?.parts[1].mesh === source)
    }
}
