import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class FormCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var project: URL { root.appendingPathComponent("Yard") }
    private var folder: URL { project.appendingPathComponent("Art/Models") }
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(#"{"op":"createProject","path":"Yard","folders":{"models":"Art/Models"}}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func refusal(_ json: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        guard case .string(let message) = try send(json, ok: false, file: file, line: line).at("/message") else { return "" }
        return message
    }

    private static let bracket = #"""
    {"kind":"subtract","blend":0.004,"children":[
      {"kind":"union","blend":0.03,"children":[
        {"kind":"box","size":[0.4,0.08,0.3],"part":"plate","color":[0.6,0.1,0.1]},
        {"kind":"cylinder","radius":0.07,"height":0.3,"position":[0,0.15,0],"part":"post","color":[0.7,0.7,0.75],"metallic":1,"roughness":0.3}]},
      {"kind":"cylinder","radius":0.03,"height":1}]}
    """#

    func testBuildsRegistersAndReportsAClosedModelWithAPartPerNamedSlot() throws {
        let report = try send(#"{"op":"generateForm","name":"Bracket","detail":0.006,"form":\#(Self.bracket)}"#)
        let file = folder.appendingPathComponent("Bracket.glb")
        XCTAssertEqual(try report.at("/path"), .string("Art/Models/Bracket.glb"))
        XCTAssertEqual(try report.at("/fileBytes")?.number, Double(try Data(contentsOf: file).count))
        XCTAssertEqual(try report.at("/exact"), .bool(true))
        XCTAssertEqual(try report.at("/parts/0/name"), .string("plate"))
        XCTAssertEqual(try report.at("/parts/1/name"), .string("post"))
        XCTAssertEqual(try report.at("/parts/1/material"), .string("Bracket 2"))
        XCTAssertNil(try report.at("/parts/2"), "the bore takes the part of what it cut, so no untagged slot is left")
        let model = try XCTUnwrap(session.game.model("Bracket"))
        XCTAssertEqual(model.parts.count, 2)
        XCTAssertEqual(model.parts[0].material.color, V3(0.6, 0.1, 0.1))
        XCTAssertEqual(model.parts[1].material.metallic, 1)
        XCTAssertEqual(try report.at("/triangles")?.number, Double(model.parts.reduce(0) { $0 + $1.mesh.indices.count / 3 }))
        // Split by material the parts are open; together they are one closed solid with a hole through it.
        let whole = try send(#"{"op":"inspectMesh","source":"Bracket","merge":true}"#)
        XCTAssertEqual(try whole.at("/parts/0/topology/isClosed"), .bool(true))
        XCTAssertEqual(try whole.at("/parts/0/topology/isOriented"), .bool(true))
        XCTAssertEqual(try whole.at("/parts/0/topology/isManifold"), .bool(true))
        XCTAssertEqual(try whole.at("/parts/0/topology/degenerateTriangles"), .integer(0))
        XCTAssertEqual(try whole.at("/parts/0/topology/shells"), .integer(1))
        XCTAssertEqual(try whole.at("/parts/0/topology/eulerCharacteristic"), .integer(0))
        try send(#"{"op":"put","name":"Fitting","mesh":"Bracket","position":[0,1,0]}"#)
        XCTAssertEqual(session.game.entities["Fitting"]?.mesh, "Bracket")
        // A reload reads the same model back from the file.
        try send(#"{"op":"save"}"#)
        let reopened = try AgentSession(workspace: root, project: "Yard")
        XCTAssertEqual(reopened.game.model("Bracket")?.parts.map(\.mesh.indices), model.parts.map(\.mesh.indices))
    }

    func testTheFileIsTheSameForAnyThreadCount() throws {
        let recipe = #""name":"Rock","resolution":64,"seed":5,"form":{"kind":"displace","amplitude":0.06,"frequency":3,"noise":"ridged","children":[{"kind":"ellipsoid","radii":[0.5,0.35,0.4]}]}"#
        try send(#"{"op":"generateForm","threads":1,\#(recipe)}"#)
        let file = folder.appendingPathComponent("Rock.glb")
        let first = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try send(#"{"op":"generateForm","threads":7,\#(recipe)}"#)
        XCTAssertEqual(try Data(contentsOf: file), first)
        let other = try send(#"{"op":"generateForm","overwrite":true,\#(recipe.replacingOccurrences(of: #""seed":5"#, with: #""seed":6"#))}"#)
        XCTAssertNotEqual(try Data(contentsOf: file), first, "the recipe seed reshuffles the noise")
        XCTAssertEqual(try other.at("/parts/0/name"), .string("form"))
    }

    func testPreviewPredictsWithoutWritingOrRegistering() throws {
        let recipe = #""name":"Knot","triangleBudget":20000,"form":{"kind":"union","blend":0.05,"children":[{"kind":"torus","radius":0.4,"tubeRadius":0.1},{"kind":"torus","radius":0.4,"tubeRadius":0.1,"pitch":1.5708,"position":[0.4,0,0]}]}"#
        let preview = try send(#"{"op":"generateForm","previewOnly":true,\#(recipe)}"#)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Knot.glb").path))
        XCTAssertNil(session.game.model("Knot"))
        XCTAssertNil(try preview.at("/fileBytes"))
        let built = try send(#"{"op":"generateForm",\#(recipe)}"#)
        let predicted = try XCTUnwrap(preview.at("/triangles")?.number), actual = try XCTUnwrap(built.at("/triangles")?.number)
        XCTAssertEqual(predicted, actual, accuracy: actual * 0.15)
        XCTAssertLessThanOrEqual(actual, 20000)
        XCTAssertGreaterThan(actual, 14000, "the budget is used, not merely respected")
        XCTAssertEqual(try preview.at("/detail"), try built.at("/detail"))
        XCTAssertEqual(try preview.at("/cells"), try built.at("/cells"))
        // Work grows with the surface, not the volume of the grid.
        guard case .array(let cells) = try built.at("/cells") else { return XCTFail("Missing cells") }
        let volume = cells.compactMap(\.number).reduce(1, *)
        XCTAssertLessThan(try XCTUnwrap(built.at("/surfaceCells")?.number), volume / 20)
    }

    func testRefusesBadRecipesByNameAndLeavesNothingBehind() throws {
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","form":{"kind":"blob"}}"#).contains("Unknown form kind"))
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","form":{"kind":"sphere","size":[1,1,1]}}"#).contains("size does not apply to a sphere"))
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","form":{"kind":"sphere","raduis":1}}"#).contains("It takes: radius"))
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","form":{"kind":"sphere","radius":"big"}}"#).contains("radius"))
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","form":{"kind":"plane"}}"#).contains("lower and upper"))
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","form":{"kind":"sphere"},"detail":0.01,"resolution":64}"#).contains("not both"))
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","form":{"kind":"sphere"},"detail":0.002,"triangleBudget":5000}"#).contains("budget"))
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","form":{"kind":"union","children":[]}}"#).contains("children"))
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","form":{"kind":"displace","map":"Missing/height","children":[{"kind":"sphere"}]}}"#).contains("Missing/height"))
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","form":{"kind":"sphere"},"path":"@models/Bad.obj"}"#).contains(".glb"))
        XCTAssertNil(session.game.model("Bad"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Bad.glb").path))
        try send(#"{"op":"generateForm","name":"Good","resolution":24,"form":{"kind":"sphere"}}"#)
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Good","resolution":32,"form":{"kind":"sphere"}}"#).contains("overwrite"))
    }

    func testDisplacesFromARegisteredHeightMapAndUnwraps() throws {
        try send(#"{"op":"generateMaterial","name":"Stone","pattern":"granite","size":128,"heightMap":true}"#)
        let slab = #"{"kind":"box","size":[1,0.2,1]}"#
        let flat = try send(#"{"op":"generateForm","name":"Flat","resolution":48,"form":\#(slab)}"#)
        let rough = try send(#"{"op":"generateForm","name":"Rough","resolution":48,"unwrap":true,"form":{"kind":"displace","map":"Stone/height","amplitude":0.05,"size":[0.5,0.5],"children":[\#(slab)]}}"#)
        XCTAssertEqual(try flat.at("/upper/1")?.number ?? 0, 0.1, accuracy: 1e-4)
        XCTAssertGreaterThan(try XCTUnwrap(rough.at("/upper/1")?.number), 0.103)
        XCTAssertEqual(try rough.at("/unwrapped"), .bool(true))
        let mesh = try XCTUnwrap(session.game.model("Rough")?.parts.first?.mesh)
        XCTAssertTrue(mesh.vertices.contains { $0.uv != .zero })
        XCTAssertTrue(mesh.vertices.allSatisfy { (0...1).contains($0.uv.x) && (0...1).contains($0.uv.y) })
        let layout = try send(#"{"op":"inspectMesh","source":"Rough"}"#)
        XCTAssertEqual(try layout.at("/parts/0/uv/overlap")?.number ?? 1, 0, accuracy: 0.01)
        XCTAssertEqual(try layout.at("/parts/0/topology/isClosed"), .bool(true))
    }

    func testEveryNodeKindAndFieldIsDescribed() throws {
        let reference = try send(#"{"op":"formNodes"}"#)
        guard case .array(let kinds) = try reference.at("/kinds") else { return XCTFail("Missing kinds") }
        XCTAssertEqual(kinds.compactMap { try? $0.at("/kind") }, FormNode.kinds.map(JSON.string))
        let one = try send(#"{"op":"formNodes","kind":"tube"}"#)
        XCTAssertEqual(try one.at("/kinds/0/fields/radii"), .string("or one radius per point"))
        try send(#"{"op":"formNodes","kind":"blob"}"#, ok: false)
        let catalog = try send(#"{"op":"schema"}"#)
        XCTAssertNotNil(try catalog.at("/operations/generateForm/fields/form"))
    }

    func testToolSchemaSpellsOutTheNodeTree() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string("generateForm") })
        let form = try XCTUnwrap(tool.at("/inputSchema/properties/form"))
        XCTAssertEqual(try form.at("/required/0"), .string("kind"))
        XCTAssertEqual(try form.at("/properties/kind/enum"), .array(FormNode.kinds.map(JSON.string)))
        XCTAssertNotNil(try form.at("/properties/tubeRadius/description"))
        XCTAssertEqual(try form.at("/properties/children/items/properties/children/type"), .string("array"))
        XCTAssertEqual(try tool.at("/inputSchema/properties/triangleBudget/maximum")?.number, 8_388_608)
        XCTAssertEqual(try tool.at("/inputSchema/properties/previewOnly/type"), .string("boolean"))
    }

    func testAWorkerDraftMayGenerateAFormAndMergingPublishesIt() throws {
        try send(#"{"op":"planWork","tasks":[{"task":"prop","title":"Model a prop","scopes":["/assets/Crate","/entities/Box"]}]}"#)
        try send(#"{"op":"claimWork","worker":"modeler","task":"prop"}"#)
        try send(#"{"op":"stageWork","task":"prop","worker":"modeler","revision":1,"submit":true,"commands":[{"op":"generateForm","name":"Crate","resolution":32,"form":{"kind":"box","size":[1,1,1],"round":0.05}},{"op":"put","name":"Box","mesh":"Crate"}]}"#)
        let path = folder.appendingPathComponent("Crate.glb").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertNil(session.game.model("Crate"))
        try send(#"{"op":"mergeWork","task":"prop","revision":2}"#)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        let reopened = try AgentSession(workspace: root, project: "Yard")
        XCTAssertEqual(reopened.game.entities["Box"]?.mesh, "Crate")
    }

    func testReportsSeparatePiecesAndLeavesSmallOnesOutWhenAsked() throws {
        let form = #"{"kind":"union","children":[{"kind":"sphere","radius":0.5},{"kind":"sphere","radius":0.03,"position":[0.8,0,0]}]}"#
        let all = try send(#"{"op":"generateForm","name":"Speckled","detail":0.02,"form":\#(form)}"#)
        XCTAssertEqual(try all.at("/shells")?.number, 2)
        XCTAssertEqual(try all.at("/droppedShells")?.number, 0)
        let clean = try send(#"{"op":"generateForm","name":"Clean","detail":0.02,"minimumShell":200,"form":\#(form)}"#)
        XCTAssertEqual(try clean.at("/shells")?.number, 1)
        XCTAssertEqual(try clean.at("/droppedShells")?.number, 1)
        let inspected = try send(#"{"op":"inspectMesh","source":"Clean"}"#)
        XCTAssertEqual(try inspected.at("/parts/0/topology/shells")?.number, 1)
        XCTAssertTrue(try refusal(#"{"op":"generateForm","name":"Bad","detail":0.02,"minimumShell":-3,"form":\#(form)}"#).contains("minimumShell"))
    }
}
