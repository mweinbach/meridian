import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class SweepScatterCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var folder: URL { root.appendingPathComponent("Yard/Art/Models") }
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

    func testSweepsAProfileIntoARegisteredClosedModel() throws {
        let pipe = #""spine":[[0,0,0],[0,1,0],[1,1,0],[1,1,1]],"profile":{"sides":20,"radius":0.1},"smooth":8,"color":[0.7,0.4,0.2],"metallic":1,"roughness":0.35"#
        let preview = try send(#"{"op":"sweepMesh","name":"Pipe","previewOnly":true,\#(pipe)}"#)
        XCTAssertNil(session.game.model("Pipe"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Pipe.glb").path))
        let report = try send(#"{"op":"sweepMesh","name":"Pipe",\#(pipe)}"#)
        XCTAssertEqual(try report.at("/triangles"), try preview.at("/triangles"))
        XCTAssertEqual(try report.at("/rings")?.number, 28)
        XCTAssertEqual(try report.at("/capped"), .bool(true))
        XCTAssertEqual(try report.at("/path"), .string("Art/Models/Pipe.glb"))
        XCTAssertEqual(try report.at("/fileBytes")?.number, Double(try Data(contentsOf: folder.appendingPathComponent("Pipe.glb")).count))
        // The curve passes through every spine point, so it swings a little wide of each corner.
        XCTAssertEqual(try report.at("/upper/1")?.number ?? 0, 1.1, accuracy: 0.1)
        XCTAssertEqual(try report.at("/length")?.number ?? 0, 3, accuracy: 0.15)
        let model = try XCTUnwrap(session.game.model("Pipe"))
        XCTAssertEqual(model.parts[0].material.color, V3(0.7, 0.4, 0.2))
        XCTAssertEqual(model.parts[0].material.metallic, 1)
        XCTAssertTrue(model.parts[0].mesh.vertices.contains { $0.uv.y > 0.5 })
        let topology = try send(#"{"op":"inspectMesh","source":"Pipe"}"#)
        XCTAssertEqual(try topology.at("/parts/0/topology/isClosed"), .bool(true))
        XCTAssertEqual(try topology.at("/parts/0/topology/isOriented"), .bool(true))
        XCTAssertEqual(try topology.at("/parts/0/topology/isManifold"), .bool(true))
        // The same request under another name writes the same mesh.
        try send(#"{"op":"sweepMesh","name":"Pipe2",\#(pipe)}"#)
        XCTAssertEqual(session.game.model("Pipe2")?.parts[0].mesh.vertices.map(\.position), model.parts[0].mesh.vertices.map(\.position))
        try send(#"{"op":"put","name":"Run","mesh":"Pipe"}"#)
        try send(#"{"op":"save"}"#)
        XCTAssertNotNil(try AgentSession(workspace: root, project: "Yard").game.model("Pipe"))
    }

    func testLoftsThroughProfilesAndRefusesWhatCannotBeBuilt() throws {
        let loft = try send(#"{"op":"sweepMesh","name":"Horn","profiles":[{"size":[0.4,0.4]},{"sides":4,"radius":0.08,"angle":-0.7853982}],"spine":[[0,0,0],[0,0.5,0],[0.3,1,0]],"smooth":6,"twist":1.5}"#)
        XCTAssertEqual(try loft.at("/profilePoints")?.number, 4)
        XCTAssertEqual(try send(#"{"op":"inspectMesh","source":"Horn"}"#).at("/parts/0/topology/isClosed"), .bool(true))
        let spine = #""spine":[[0,0,0],[0,0,1]]"#
        XCTAssertTrue(try refusal(#"{"op":"sweepMesh","name":"Bad",\#(spine)}"#).contains("profile"))
        XCTAssertTrue(try refusal(#"{"op":"sweepMesh","name":"Bad","profile":{"sides":4},"profiles":[{"sides":4},{"sides":4}],\#(spine)}"#).contains("one of them"))
        XCTAssertTrue(try refusal(#"{"op":"sweepMesh","name":"Bad","profiles":[{"sides":4},{"sides":6}],\#(spine)}"#).contains("same number"))
        XCTAssertTrue(try refusal(#"{"op":"sweepMesh","name":"Bad","profile":{"sides":2},\#(spine)}"#).contains("3...1024"))
        XCTAssertTrue(try refusal(#"{"op":"sweepMesh","name":"Bad","profile":{"sides":4},"spine":[[0,0,0]]}"#).contains("2...4096"))
        XCTAssertTrue(try refusal(#"{"op":"sweepMesh","name":"Bad","profile":{"sides":4},"smooth":"lots",\#(spine)}"#).contains("smooth"))
        XCTAssertTrue(try refusal(#"{"op":"sweepMesh","name":"Bad","profile":{"sides":4},"color":[2,0,0],\#(spine)}"#).contains("0...1"))
        XCTAssertNil(session.game.model("Bad"))
    }

    private func makeYard() throws {
        try send(#"{"op":"generateForm","name":"Slab","resolution":24,"form":{"kind":"box","size":[8,0.4,8]}}"#)
        try send(#"{"op":"generateForm","name":"Rock","resolution":10,"form":{"kind":"sphere","radius":0.2}}"#)
        try send(#"{"op":"sweepMesh","name":"Stake","profile":{"sides":5,"radius":0.05},"spine":[[0,0,0],[0,0.5,0]]}"#)
        try send(#"{"op":"put","name":"Ground","mesh":"Slab","position":[20,3,0]}"#)
    }

    func testScattersEntitiesOverAnEntityWhereItStands() throws {
        try makeYard()
        let request = #""op":"scatter","name":"Pebble","sources":["Rock","Stake"],"surface":"Ground","count":60,"slope":[0,10],"spacing":0.4,"scale":[0.5,1.5],"seed":3"#
        let preview = try send("{\(request),\"previewOnly\":true}")
        XCTAssertEqual(try preview.at("/placed")?.number, 60)
        XCTAssertNil(session.game.entities["Pebble 1"])
        let report = try send("{\(request)}")
        XCTAssertEqual(try report.at("/placed")?.number, 60)
        XCTAssertEqual(try report.at("/entities/59"), .string("Pebble 60"))
        XCTAssertEqual((try report.at("/sources/0/copies")?.number ?? 0) + (try report.at("/sources/1/copies")?.number ?? 0), 60)
        let placed = (1...60).compactMap { session.game.entities["Pebble \($0)"] }
        XCTAssertEqual(placed.count, 60)
        // Only the slab's top face is level and it sits at 3.2 around x = 20.
        XCTAssertTrue(placed.allSatisfy { abs($0.position.y - 3.2) < 1e-3 && (16...24).contains($0.position.x) && abs($0.position.z) <= 4 })
        XCTAssertTrue(placed.allSatisfy { ["Rock", "Stake"].contains($0.mesh) && (0.5...1.5).contains($0.scale.x) && $0.orientation != nil })
        XCTAssertTrue(try refusal("{\(request)}").contains("replace"))
        let before = placed.map(\.position)
        try send("{\(request),\"replace\":true}")
        XCTAssertEqual((1...60).compactMap { session.game.entities["Pebble \($0)"]?.position }, before)
        try send(#"{"op":"scatter","name":"Pebble","sources":["Rock"],"surface":"Ground","count":5,"slope":[0,10],"replace":true}"#)
        XCTAssertNil(session.game.entities["Pebble 6"], "a smaller scatter leaves none of the earlier one behind")
        try send(#"{"op":"save"}"#)
        XCTAssertEqual(try AgentSession(workspace: root, project: "Yard").game.entities["Pebble 5"]?.mesh, "Rock")
    }

    func testScattersIntoOneMergedModelAndThroughABox() throws {
        try makeYard()
        let rock = try XCTUnwrap(session.game.model("Rock")?.parts[0].mesh.indices.count), stake = try XCTUnwrap(session.game.model("Stake")?.parts[0].mesh.indices.count)
        let field = try send(#"{"op":"scatter","name":"Field","as":"mesh","sources":["Rock","Stake"],"surface":"Slab","density":3,"slope":[0,10],"seed":11}"#)
        let rocks = try XCTUnwrap(field.at("/sources/0/copies")?.number), stakes = try XCTUnwrap(field.at("/sources/1/copies")?.number)
        // Three to the square metre are tried everywhere; the slope limit keeps those on the 64 square metre top.
        XCTAssertEqual(rocks + stakes, 192, accuracy: 30)
        XCTAssertEqual(try field.at("/placed")?.number, rocks + stakes)
        XCTAssertEqual(try field.at("/area")?.number ?? 0, 2 * 64 + 4 * 3.2, accuracy: 0.01)
        XCTAssertEqual(try field.at("/triangles")?.number, (rocks * Double(rock) + stakes * Double(stake)) / 3)
        XCTAssertEqual(session.game.model("Field")?.parts.count, 2)
        XCTAssertEqual(try field.at("/path"), .string("Art/Models/Field.glb"))
        XCTAssertNil(session.game.entities["Field 1"])
        let cloud = try send(#"{"op":"scatter","name":"Cloud","sources":["Rock"],"count":20,"lower":[-1,5,-1],"upper":[1,7,1]}"#)
        XCTAssertEqual(try cloud.at("/volume")?.number ?? 0, 8, accuracy: 1e-6)
        XCTAssertTrue((1...20).allSatisfy { (5...7).contains(session.game.entities["Cloud \($0)"]?.position.y ?? 0) })
    }

    func testAutoScatterMergesPastTheEntityLimit() throws {
        try makeYard()
        let few = try send(#"{"op":"scatter","name":"Few","as":"auto","sources":["Rock"],"surface":"Ground","count":30,"seed":1}"#)
        XCTAssertEqual(try few.at("/as"), .string("instances"))
        XCTAssertNotNil(session.game.entities["Few 30"])
        let many = try send(#"{"op":"scatter","name":"Many","as":"auto","sources":["Rock"],"surface":"Ground","count":5000,"seed":1,"exact":true}"#)
        XCTAssertEqual(try many.at("/as"), .string("mesh"))
        XCTAssertEqual(try many.at("/placed")?.number, 5000)
        XCTAssertNotNil(session.game.model("Many"))
        XCTAssertNil(session.game.entities["Many 1"])
        XCTAssertTrue(try refusal(#"{"op":"scatter","name":"Packed","sources":["Rock"],"surface":"Ground","count":5000,"spacing":3,"exact":true}"#).contains("of 5000 copies fit"))
    }

    func testScatterReadsAMaskAndRefusesWhatItCannotPlace() throws {
        try makeYard()
        try send(#"{"op":"generateMaterial","name":"Stone","pattern":"granite","size":64}"#)
        let masked = try send(#"{"op":"scatter","name":"Moss","sources":["Rock"],"surface":"Ground","density":4,"mask":"Stone/orm","maskChannel":"g","previewOnly":true}"#)
        // Granite is rough but not perfectly: its roughness channel keeps most places and drops some.
        XCTAssertLessThan(try XCTUnwrap(masked.at("/placed")?.number), try XCTUnwrap(masked.at("/asked")?.number))
        XCTAssertGreaterThan(try XCTUnwrap(masked.at("/placed")?.number), 0)
        let base = #""op":"scatter","name":"Bad","sources":["Rock"]"#
        XCTAssertTrue(try refusal("{\(base),\"surface\":\"Ground\"}").contains("count or density"))
        XCTAssertTrue(try refusal("{\(base),\"count\":5}").contains("lower and upper"))
        XCTAssertTrue(try refusal("{\(base),\"count\":5,\"surface\":\"Nowhere\"}").contains("Nowhere"))
        XCTAssertTrue(try refusal(#"{"op":"scatter","name":"Bad","sources":["Boulder"],"count":5,"surface":"Ground"}"#).contains("Boulder"))
        XCTAssertTrue(try refusal("{\(base),\"count\":5,\"surface\":\"Ground\",\"mask\":\"Missing\"}").contains("Missing"))
        XCTAssertTrue(try refusal("{\(base),\"count\":5,\"surface\":\"Ground\",\"slope\":[100,120],\"height\":[50,60]}").contains("no room"))
        XCTAssertTrue(try refusal("{\(base),\"count\":5000,\"surface\":\"Ground\"}").contains("as: mesh"))
        XCTAssertTrue(try refusal(#"{"op":"scatter","name":"Rock","sources":["Rock"],"count":5,"surface":"Ground","as":"mesh","overwrite":true}"#).contains("not one of its sources"))
        XCTAssertNil(session.game.entities["Bad 1"])
    }

    func testToolSchemasAndWorkerDraftsCoverSweepsAndScatters() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else { return XCTFail("Missing tools") }
        let sweep = try XCTUnwrap(tools.first { try $0.at("/name") == .string("sweepMesh") })
        XCTAssertEqual(try sweep.at("/inputSchema/properties/profile/anyOf/0/items/minItems")?.number, 2)
        XCTAssertNotNil(try sweep.at("/inputSchema/properties/profile/anyOf/1/properties/sides/description"))
        XCTAssertEqual(try sweep.at("/inputSchema/properties/spine/items/minItems")?.number, 3)
        XCTAssertEqual(try sweep.at("/inputSchema/properties/smooth/maximum")?.number, 64)
        let scatter = try XCTUnwrap(tools.first { try $0.at("/name") == .string("scatter") })
        XCTAssertEqual(try scatter.at("/inputSchema/properties/as/enum/1"), .string("mesh"))
        XCTAssertEqual(try scatter.at("/inputSchema/properties/slope/maxItems")?.number, 2)
        XCTAssertEqual(try scatter.at("/inputSchema/properties/sources/items/type"), .string("string"))

        try send(#"{"op":"planWork","tasks":[{"task":"dress","title":"Dress the yard","scopes":["/assets/Post","/entities/Fence 1","/entities/Fence 2","/entities/Fence 3","/entities/Fence 4","/entities/Fence 5","/entities/Fence 6"]}]}"#)
        try send(#"{"op":"claimWork","worker":"dresser","task":"dress"}"#)
        try send(#"{"op":"stageWork","task":"dress","worker":"dresser","revision":1,"submit":true,"commands":[{"op":"sweepMesh","name":"Post","profile":{"size":[0.1,0.1]},"spine":[[0,0,0],[0,1,0]]},{"op":"scatter","name":"Fence","sources":["Post"],"count":6,"lower":[0,0,0],"upper":[6,0.01,0.01],"align":0}]}"#)
        XCTAssertNil(session.game.entities["Fence 1"])
        try send(#"{"op":"mergeWork","task":"dress","revision":2}"#)
        XCTAssertEqual(session.game.entities["Fence 6"]?.mesh, "Post")
    }
}
