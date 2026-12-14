import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// generateGrowth as an agent operation: the models it registers and writes,
/// its refusals, its schema, and a worker's draft using it.
final class GrowthCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    static let shrub = #""seed":4,"triangleBudget":20000,"trunk":{"length":1,"radius":0.05,"randomness":0.2},"levels":[{"count":4,"angle":0.9},{"count":3}],"leaves":{"count":5}"#

    func testAGrowthRegistersItsModelAndLighterCopies() throws {
        try send(#"{"op":"generateMaterial","name":"Bark","pattern":"granite","size":256}"#)
        let built = try send(#"{"op":"generateGrowth","name":"Shrub",\#(Self.shrub),"bark":{"material":"Bark"},"lod":[0.3]}"#)
        XCTAssertEqual(try built.at("/models/0/name"), .string("Shrub"))
        XCTAssertEqual(try built.at("/models/1/name"), .string("Shrub LOD1"))
        XCTAssertEqual(try built.at("/models/1/path"), .string("@models/Shrub-LOD1.glb"))
        XCTAssertEqual(try built.at("/models/0/parts/1/name"), .string("leaves"))
        XCTAssertEqual(try built.at("/models/0/branches/0")?.number, 1)
        let wood = try XCTUnwrap(built.at("/models/0/woodTriangles")?.number), light = try XCTUnwrap(built.at("/models/1/woodTriangles")?.number)
        XCTAssertLessThanOrEqual(wood, 20_000)
        XCTAssertLessThan(light, wood)
        XCTAssertNotNil(session.game.model("Shrub LOD1"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("@models/Shrub.glb").path))
        let topology = try XCTUnwrap(send(#"{"op":"inspectMesh","source":"Shrub"}"#).at("/parts/0/topology"))
        for key in ["isClosed", "isOriented", "isManifold"] { XCTAssertEqual(try topology.at("/" + key), .bool(true), key) }
        XCTAssertEqual(try topology.at("/shells")?.number, 1)
        // The bark part carries the texture set's maps into the file.
        let model = try XCTUnwrap(session.game.model("Shrub"))
        XCTAssertNotNil(model.parts[0].material.albedo)
        XCTAssertEqual(model.parts[1].material.kind, .foliage)
        try send(#"{"op":"put","name":"Bush","mesh":"Shrub"}"#)
    }

    func testMistakesAreRefusedWithTheirReason() throws {
        func refusal(_ json: String) throws -> String {
            guard case .string(let message)? = try send(json, ok: false).at("/message") else { XCTFail("no message"); return "" }
            return message
        }
        XCTAssertTrue(try refusal(#"{"op":"generateGrowth","name":"A","trunk":{"lenght":2}}"#).contains("lenght"))
        XCTAssertTrue(try refusal(#"{"op":"generateGrowth","name":"A","levels":[{"arrangement":"zigzag"}]}"#).contains("arrangement"))
        XCTAssertTrue(try refusal(#"{"op":"generateGrowth","name":"A","bark":{"material":"Missing"}}"#).contains("Missing"))
        XCTAssertTrue(try refusal(#"{"op":"generateGrowth","name":"A","lod":[2]}"#).contains("lod"))
        XCTAssertNil(session.game.model("A"))
    }

    func testToolSchemaAndWorkerDraftsCoverGrowth() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else { return XCTFail("Missing tools") }
        let growth = try XCTUnwrap(tools.first { try $0.at("/name") == .string("generateGrowth") })
        XCTAssertEqual(try growth.at("/inputSchema/properties/levels/maxItems")?.number, 6)
        XCTAssertEqual(try growth.at("/inputSchema/properties/levels/items/properties/arrangement/enum/3"), .string("whorl"))
        XCTAssertEqual(try growth.at("/inputSchema/properties/leaves/properties/shape/enum/1"), .string("card"))
        XCTAssertEqual(try growth.at("/inputSchema/properties/trunk/properties/direction/minItems")?.number, 3)

        try send(#"{"op":"createProject","path":"Garden"}"#)
        try send(#"{"op":"planWork","tasks":[{"task":"plant","title":"Plant a shrub","scopes":["/assets/Shrub","/entities/Bush"]}]}"#)
        try send(#"{"op":"claimWork","worker":"gardener","task":"plant"}"#)
        try send(#"{"op":"stageWork","task":"plant","worker":"gardener","revision":1,"submit":true,"commands":[{"op":"generateGrowth","name":"Shrub",\#(Self.shrub)},{"op":"put","name":"Bush","mesh":"Shrub"}]}"#)
        XCTAssertNil(session.game.entities["Bush"])
        try send(#"{"op":"mergeWork","task":"plant","revision":2}"#)
        XCTAssertEqual(session.game.entities["Bush"]?.mesh, "Shrub")
    }
}
