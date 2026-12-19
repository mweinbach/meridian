import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class AreaLightAgentTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: workspace)
    }

    @discardableResult
    private func run(_ session: AgentSession, _ json: String, expectOK: Bool = true,
                     file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(json.utf8))
        let text = String(decoding: reply.response, as: UTF8.self)
        XCTAssertEqual(reply.ok, expectOK, "\(json)\n\(text.prefix(800))", file: file, line: line)
        return try JSONDecoder().decode(JSON.self, from: reply.response)
    }

    func testCatalogReadOnlySearchAndOperations() throws {
        let session = try AgentSession(workspace: workspace)
        let operations = session.catalog.operations
        for op in ["setAreaLight", "clearAreaLight", "listAreaLights"] {
            XCTAssertNotNil(operations[op], "Missing operation \(op)")
        }
        XCTAssertTrue(ToolIndex.readOnly.contains("listAreaLights"))
        XCTAssertFalse(ToolIndex.readOnly.contains("setAreaLight"))
        XCTAssertFalse(ToolIndex.readOnly.contains("clearAreaLight"))

        let index = ToolIndex(operations: operations)
        XCTAssertTrue(index.search("area light rectangle disk").contains("setAreaLight"))

        try run(session, #"{"op":"reset","terrain":false}"#)
        try run(session, #"{"op":"environment","lights":[{"position":[0,4,0],"intensity":20,"radius":10,"cone":{"direction":[0,-1,0],"inner":0.3,"outer":0.6},"castsShadow":true}]}"#)
        XCTAssertEqual(session.game.environment.lights.first?.castsShadow, true)

        try run(session, #"{"op":"put","name":"zLight","position":[1,2,3],"hidden":true}"#)
        try run(session, #"{"op":"put","name":"aLight","position":[-1,3,0],"hidden":true}"#)
        try run(session, #"{"op":"setAreaLight","name":"zLight","shape":"tube","width":2.5,"radius":0.15,"intensity":18,"castsShadow":false}"#)
        try run(session, #"{"op":"setAreaLight","name":"aLight","shape":"rectangle","color":[1,0.8,0.6],"intensity":25,"width":2,"height":1,"normalize":true,"spread":1.2,"twoSided":true,"visibleInCamera":true,"range":20,"castsShadow":true,"shadowBias":0.005}"#)

        let list = try run(session, #"{"op":"listAreaLights"}"#)
        guard case .array(let items) = try list.at("/result") else {
            return XCTFail("Expected array result from listAreaLights")
        }
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(try items[0].at("/id"), .string("aLight"))
        XCTAssertEqual(try items[1].at("/id"), .string("zLight"))

        // Clear optional fields with null.
        try run(session, #"{"op":"setAreaLight","name":"aLight","spread":null,"range":null,"castsShadow":null}"#)
        let updated = try XCTUnwrap(session.game.entities["aLight"]?.areaLight)
        XCTAssertNil(updated.spread)
        XCTAssertNil(updated.range)
        XCTAssertNil(updated.castsShadow)

        // Validation refusals.
        try run(session, #"{"op":"setAreaLight","name":"missing","intensity":10}"#, expectOK: false)
        try run(session, #"{"op":"setAreaLight","name":"aLight","shape":"triangle"}"#, expectOK: false)
        try run(session, #"{"op":"setAreaLight","name":"aLight","intensity":-5}"#, expectOK: false)
        try run(session, #"{"op":"setAreaLight","name":"aLight","spread":9}"#, expectOK: false)
        try run(session, #"{"op":"setAreaLight","name":"aLight","shadowBias":0.5}"#, expectOK: false)

        try run(session, #"{"op":"clearAreaLight","name":"zLight"}"#)
        XCTAssertNil(session.game.entities["zLight"]?.areaLight)

        // WorkDraft allows setAreaLight and clearAreaLight.
        try run(session, #"{"op":"createProject","path":"AreaProj"}"#)
        try run(session, #"{"op":"save"}"#)
        try run(session, #"{"op":"planWork","tasks":[{"task":"softbox","title":"Softbox","scopes":["/entities/draftKey"]}]}"#)
        try run(session, #"{"op":"claimWork","worker":"lighter","task":"softbox"}"#)
        try run(session, #"{"op":"stageWork","worker":"lighter","task":"softbox","revision":1,"commands":[{"op":"put","name":"draftKey","position":[0,3,0],"hidden":true},{"op":"setAreaLight","name":"draftKey","shape":"disk","radius":0.6,"intensity":12},{"op":"clearAreaLight","name":"draftKey"}]}"#)
    }
}
