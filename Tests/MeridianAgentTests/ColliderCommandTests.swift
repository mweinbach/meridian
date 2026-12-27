import Foundation
import XCTest
@testable import MeridianAgent

final class ColliderCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
        try send(#"{"op":"reset","terrain":false}"#)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func send(_ line: String, succeeds: Bool = true, file: StaticString = #filePath, lineNumber: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(line.utf8))
        XCTAssertEqual(reply.ok, succeeds, String(decoding: reply.response, as: UTF8.self), file: file, line: lineNumber)
        let json = try JSONDecoder().decode(JSON.self, from: reply.response)
        return try XCTUnwrap(json.at(succeeds ? "/result" : "/error"), file: file, line: lineNumber)
    }

    private func refusal(_ line: String, file: StaticString = #filePath, lineNumber: UInt = #line) throws -> String {
        let error = try send(line, succeeds: false, file: file, lineNumber: lineNumber)
        return String(decoding: try JSONEncoder().encode(error), as: UTF8.self)
    }

    private func number(_ json: JSON?, file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        switch json {
        case .real(let value): return value
        case .integer(let value): return Double(value)
        default: XCTFail("Expected a number, found \(String(describing: json))", file: file, line: line); return .nan
        }
    }

    func testPutChoosesAColliderAndRefusesOptionsItDoesNotTake() throws {
        try send(#"{"op":"put","name":"can","body":"dynamic","collider":"cylinder","colliderAxis":"x","scale":[2,0.5,0.5]}"#)
        try send(#"{"op":"assert","path":"/entities/can/body/shape","equals":"cylinder"}"#)
        try send(#"{"op":"assert","path":"/entities/can/body/collider/axis","equals":"x"}"#)
        XCTAssertTrue(try refusal(#"{"op":"put","name":"can","collider":"blob"}"#).contains("capsule, cylinder, hull"))
        XCTAssertTrue(try refusal(#"{"op":"put","name":"can","colliderAxis":"w"}"#).contains("x, y or z"))
        XCTAssertTrue(try refusal(#"{"op":"put","name":"can","hullVertices":16}"#).contains("hull or decomposed"))
        XCTAssertTrue(try refusal(#"{"op":"put","name":"can","colliderParts":4}"#).contains("decomposed"))
        XCTAssertTrue(try refusal(#"{"op":"put","name":"can","twoSided":true}"#).contains("mesh collider"))
        XCTAssertTrue(try refusal(#"{"op":"put","name":"can","collider":"mesh"}"#).contains("kinematic"))
        try send(#"{"op":"assert","path":"/entities/can/body/shape","equals":"cylinder"}"#)

        // The axis goes with the shape that used it.
        try send(#"{"op":"put","name":"can","collider":"capsule"}"#)
        try send(#"{"op":"assert","path":"/entities/can/body/collider/axis","equals":"x"}"#)
        try send(#"{"op":"put","name":"can","colliderAxis":null}"#)
        try send(#"{"op":"assert","path":"/entities/can/body/collider","exists":false}"#)
        try send(#"{"op":"put","name":"can","colliderAxis":"z"}"#)
        try send(#"{"op":"put","name":"can","collider":"box"}"#)
        try send(#"{"op":"assert","path":"/entities/can/body/collider","exists":false}"#)
        XCTAssertTrue(try refusal(#"{"op":"put","name":"can","colliderAxis":"z"}"#).contains("capsule or cylinder"))

        try send(#"{"op":"put","name":"crate","body":"dynamic","collider":"hull","hullVertices":12}"#)
        XCTAssertTrue(try refusal(#"{"op":"put","name":"crate","hullVertices":3}"#).contains("4...64"))
        XCTAssertTrue(try refusal(#"{"op":"put","name":"crate","hullVertices":65}"#).contains("4...64"))
        XCTAssertTrue(try refusal(#"{"op":"put","name":"crate","colliderParts":2}"#).contains("decomposed"))
        try send(#"{"op":"put","name":"crate","collider":"decomposed","colliderParts":2}"#)
        try send(#"{"op":"assert","path":"/entities/crate/body/collider/vertices","equals":12}"#)
        try send(#"{"op":"assert","path":"/entities/crate/body/collider/parts","equals":2}"#)
        XCTAssertTrue(try refusal(#"{"op":"put","name":"crate","colliderParts":0}"#).contains("1...32"))
        XCTAssertTrue(try refusal(#"{"op":"put","name":"crate","colliderParts":33}"#).contains("1...32"))

        try send(#"{"op":"put","name":"deck","body":"kinematic","collider":"mesh","twoSided":true}"#)
        try send(#"{"op":"assert","path":"/entities/deck/body/collider/twoSided","equals":true}"#)
        XCTAssertTrue(try refusal(#"{"op":"put","name":"deck","body":"dynamic"}"#).contains("kinematic"))
        try send(#"{"op":"assert","path":"/entities/deck/body/kind","equals":"kinematic"}"#)
    }

    func testCollidersSurviveSaveAndLoadAndLeavePlainBodiesUnmarked() throws {
        try send(#"{"op":"put","name":"plain","body":"dynamic","position":[4,1,0]}"#)
        try send(#"{"op":"put","name":"ball","body":"dynamic","collider":"sphere","position":[6,1,0]}"#)
        try send(#"{"op":"put","name":"pill","body":"dynamic","collider":"capsule","colliderAxis":"z","scale":[0.4,0.4,1.2]}"#)
        try send(#"{"op":"save","path":"shapes.scene.json"}"#)
        let saved = try String(contentsOf: root.appendingPathComponent("shapes.scene.json"), encoding: .utf8)
        XCTAssertEqual(saved.components(separatedBy: "\"collider\"").count, 2, "only the capsule keeps collider settings")
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"load","path":"shapes.scene.json"}"#)
        try send(#"{"op":"assert","path":"/entities/pill/body/shape","equals":"capsule"}"#)
        try send(#"{"op":"assert","path":"/entities/pill/body/collider/axis","equals":"z"}"#)
        try send(#"{"op":"assert","path":"/entities/plain/body/shape","exists":false}"#)
        try send(#"{"op":"save","path":"again.scene.json"}"#)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("again.scene.json"), encoding: .utf8), saved)
    }

    func testConcaveBudgetFailureIsAtomicAndFitSurvivesReload() throws {
        try send(#"{"op":"shape","name":"rim","kind":"torus","radius":1,"thickness":0.25,"segments":12}"#)
        try send(#"{"op":"put","name":"ring","mesh":"rim","body":"dynamic","collider":"concave","colliderQuality":"fine","colliderParts":12,"hullVertices":32}"#)
        let report = try send(#"{"op":"colliderReport","name":"ring"}"#)
        XCTAssertEqual(try report.at("/shape"), .string("concave"))
        XCTAssertEqual(try report.at("/fit/quality"), .string("fine"))
        XCTAssertEqual(try report.at("/fit/partBudget"), .integer(12))
        XCTAssertEqual(try report.at("/fit/vertexBudget"), .integer(32))
        XCTAssertLessThanOrEqual(abs(try number(report.at("/excess"))), 0.02)
        XCTAssertTrue(try refusal(#"{"op":"put","name":"ring","colliderParts":1}"#).contains("colliderParts"))
        XCTAssertTrue(try refusal(#"{"op":"put","name":"ring","colliderQuality":"unlimited"}"#).contains("balanced"))
        try send(#"{"op":"save","path":"ring.scene.json"}"#)
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"load","path":"ring.scene.json"}"#)
        XCTAssertEqual(try send(#"{"op":"colliderReport","name":"ring"}"#), report)
        XCTAssertEqual(try send(#"{"op":"castRay","from":[0,2,0],"to":[0,-2,0]}"#), .null)
        let rim = try send(#"{"op":"castRay","from":[0.25,2,0.94],"to":[0.25,-2,0.94]}"#)
        XCTAssertNotNil(try rim.at("/part"))
        try send(#"{"op":"put","name":"ring","collider":"sphere"}"#)
        try send(#"{"op":"assert","path":"/entities/ring/body/collider","exists":false}"#)
        XCTAssertTrue(try refusal(#"{"op":"put","name":"ring","colliderQuality":"fine"}"#).contains("concave"))
    }

    func testColliderReportDescribesHullsDecompositionsAndMeshes() throws {
        try send(#"{"op":"shape","name":"ring","kind":"torus","radius":1,"thickness":0.25,"segments":12}"#)
        try send(#"{"op":"put","name":"hoop","mesh":"ring","body":"dynamic","collider":"hull","hullVertices":24,"position":[0,3,0]}"#)
        let hull = try send(#"{"op":"colliderReport","name":"hoop"}"#)
        XCTAssertEqual(try hull.at("/shape"), .string("hull"))
        XCTAssertLessThanOrEqual(try number(hull.at("/parts/0/vertices")), 24)
        XCTAssertGreaterThan(try number(hull.at("/sourceVertices")), 24)
        // A hull fills the hole of a ring, so it holds more than the ring does.
        XCTAssertGreaterThan(try number(hull.at("/volume")), try number(hull.at("/sourceVolume")) * 1.5)
        XCTAssertGreaterThan(try number(hull.at("/excess")), 0.5)

        try send(#"{"op":"put","name":"hoop","collider":"decomposed","colliderParts":8,"hullVertices":16}"#)
        let parts = try send(#"{"op":"colliderReport","name":"hoop"}"#)
        XCTAssertEqual(try parts.at("/shape"), .string("decomposed"))
        guard case .array(let list) = try parts.at("/parts") else { return XCTFail("Missing parts") }
        XCTAssertGreaterThan(list.count, 1)
        XCTAssertLessThanOrEqual(list.count, 8)
        XCTAssertLessThan(try number(parts.at("/volume")), try number(hull.at("/volume")))
        // Cut into arcs, the ring no longer fills its own hole.
        XCTAssertLessThan(try number(parts.at("/excess")), 0.2)
        for part in list { XCTAssertLessThanOrEqual(try number(part.at("/vertices")), 16) }

        try send(#"{"op":"shape","name":"sheet","kind":"plane","segments":4}"#)
        try send(#"{"op":"put","name":"floor","mesh":"sheet","body":"kinematic","collider":"mesh","scale":[8,1,8]}"#)
        let mesh = try send(#"{"op":"colliderReport","name":"floor"}"#)
        XCTAssertEqual(try mesh.at("/shape"), .string("mesh"))
        XCTAssertEqual(try mesh.at("/triangles"), .integer(32))
        // Only the border of a flat sheet can be struck: no body catches on the edges inside it.
        XCTAssertEqual(try mesh.at("/activeEdges"), .integer(16))

        // A sheet encloses nothing to wrap a hull round, and the entity keeps the collider it had.
        XCTAssertTrue(try refusal(#"{"op":"put","name":"floor","collider":"hull","body":"kinematic"}"#).contains("encloses no volume"))
        try send(#"{"op":"assert","path":"/entities/floor/body/shape","equals":"mesh"}"#)

        try send(#"{"op":"put","name":"crate","body":"dynamic","position":[9,1,0]}"#)
        XCTAssertEqual(try send(#"{"op":"colliderReport","name":"crate"}"#), .null)
        XCTAssertTrue(try refusal(#"{"op":"colliderReport","name":"nobody"}"#).contains("nobody"))
    }

    func testBodiesComeToRestOnAMeshFloorAndReportTheirShape() throws {
        try send(#"{"op":"shape","name":"sheet","kind":"plane","segments":6}"#)
        try send(#"{"op":"put","name":"floor","mesh":"sheet","body":"kinematic","collider":"mesh","scale":[12,1,12]}"#)
        try send(#"{"op":"put","name":"log","body":"dynamic","collider":"cylinder","colliderAxis":"x","mass":2,"scale":[1.6,0.6,0.6],"position":[-2,1,0]}"#)
        try send(#"{"op":"put","name":"pill","body":"dynamic","collider":"capsule","scale":[0.5,1.4,0.5],"position":[0,1.2,0]}"#)
        try send(#"{"op":"put","name":"rock","mesh":"sphere","body":"dynamic","collider":"hull","hullVertices":20,"scale":[0.4,0.3,0.5],"position":[2,1,0]}"#)
        try send(#"{"op":"step","ticks":240}"#)
        try send(#"{"op":"assert","path":"/entities/log/position/1","min":0.29,"max":0.31}"#)
        try send(#"{"op":"assert","path":"/entities/pill/position/1","min":0.69,"max":0.71}"#)
        try send(#"{"op":"assert","path":"/entities/rock/position/1","min":0.2,"max":0.5}"#)
        let report = try send(#"{"op":"bodyReport","name":"log"}"#)
        XCTAssertLessThan(try number(report.at("/kineticEnergy")), 1e-4)
        // A 2 kg cylinder of radius 0.3 m and length 1.6 m: m r² / 2 about its axis, m (3 r² + h²) / 12 across it.
        XCTAssertEqual(try number(report.at("/principalInertia/0")), 0.09, accuracy: 1e-6)
        XCTAssertEqual(try number(report.at("/principalInertia/1")), 2 * (0.27 + 2.56) / 12, accuracy: 1e-6)
    }

    func testRaysSweepsAndOverlapsNameTheColliderAndItsTriangleOrPart() throws {
        try send(#"{"op":"shape","name":"sheet","kind":"plane","segments":4}"#)
        try send(#"{"op":"put","name":"floor","mesh":"sheet","body":"kinematic","collider":"mesh","scale":[8,1,8]}"#)
        try send(#"{"op":"put","name":"post","body":"kinematic","collider":"cylinder","scale":[1,3,1],"position":[3,1.5,0]}"#)
        try send(#"{"op":"shape","name":"ring","kind":"torus","radius":1,"thickness":0.25,"segments":12}"#)
        try send(#"{"op":"put","name":"hoop","mesh":"ring","body":"kinematic","collider":"decomposed","position":[-3,0.25,0]}"#)

        let down = try send(#"{"op":"castRay","from":[1,5,1],"to":[1,-5,1]}"#)
        XCTAssertEqual(try down.at("/id"), .string("floor"))
        XCTAssertEqual(try number(down.at("/distance")), 5, accuracy: 1e-6)
        XCTAssertEqual(try number(down.at("/normal/1")), 1, accuracy: 1e-6)
        XCTAssertNotNil(try down.at("/triangle"))
        XCTAssertEqual(try send(#"{"op":"castRay","from":[1,5,1],"to":[1,-5,1],"excluding":"floor"}"#), .null)

        // A ray through the hole of the ring misses it; one through the tube names the part it struck.
        XCTAssertEqual(try send(#"{"op":"castRay","from":[-3,5,0],"to":[-3,-5,0]}"#).at("/id"), .string("floor"))
        let tube = try send(#"{"op":"castRay","from":[-2,5,0],"to":[-2,-5,0]}"#)
        XCTAssertEqual(try tube.at("/id"), .string("hoop"))
        XCTAssertNotNil(try tube.at("/part"))
        XCTAssertEqual(try number(tube.at("/point/1")), 0.5, accuracy: 0.05)

        let side = try send(#"{"op":"castRay","from":[0,1,0],"to":[6,1,0]}"#)
        XCTAssertEqual(try side.at("/id"), .string("post"))
        XCTAssertEqual(try number(side.at("/distance")), 2.5, accuracy: 1e-3)
        XCTAssertEqual(try number(side.at("/normal/0")), -1, accuracy: 1e-3)

        let ball = try send(#"{"op":"castShape","shape":"sphere","size":[1,1,1],"from":[0,1,0],"to":[6,1,0]}"#)
        XCTAssertEqual(try ball.at("/id"), .string("post"))
        XCTAssertEqual(try number(ball.at("/distance")), 2, accuracy: 2e-3)
        let pill = try send(#"{"op":"castShape","shape":"capsule","axis":"x","size":[2,0.5,0.5],"from":[1,4,1],"to":[1,-4,1]}"#)
        XCTAssertEqual(try pill.at("/id"), .string("floor"))
        XCTAssertEqual(try number(pill.at("/distance")), 3.75, accuracy: 2e-3)
        XCTAssertEqual(try send(#"{"op":"castShape","shape":"box","size":[1,1,1],"from":[0,6,0],"to":[0,8,0]}"#), .null)

        let overlaps = try send(#"{"op":"overlapShape","shape":"box","size":[1,1,1],"at":[2.4,0.3,0]}"#)
        guard case .array(let found) = overlaps else { return XCTFail("Expected a list") }
        XCTAssertEqual(try found.map { try $0.at("/id") }, [.string("floor"), .string("post")])
        XCTAssertEqual(try number(found[0].at("/depth")), 0.2, accuracy: 1e-3)
        XCTAssertNotNil(try found[0].at("/triangle"))
        XCTAssertEqual(try number(found[1].at("/depth")), 0.4, accuracy: 2e-3)
        XCTAssertEqual(try send(#"{"op":"overlapShape","shape":"sphere","size":[1,1,1],"at":[0,4,0]}"#), .array([]))

        XCTAssertTrue(try refusal(#"{"op":"castRay","from":[0,1,0],"to":[0,1,0]}"#).contains("differ"))
        XCTAssertTrue(try refusal(#"{"op":"castRay","from":[0,1,0]}"#).contains("to"))
        XCTAssertTrue(try refusal(#"{"op":"castShape","shape":"sphere","size":[1,1,1],"from":[0,1,0],"to":[0,1,0]}"#).contains("overlapShape"))
        XCTAssertTrue(try refusal(#"{"op":"castShape","shape":"mesh","size":[1,1,1],"from":[0,1,0],"to":[0,2,0]}"#).contains("box, sphere"))
        XCTAssertTrue(try refusal(#"{"op":"overlapShape","shape":"box","axis":"x","size":[1,1,1],"at":[0,0,0]}"#).contains("capsule or a cylinder"))
        XCTAssertTrue(try refusal(#"{"op":"overlapShape","shape":"box","size":[1,0,1],"at":[0,0,0]}"#).contains("positive"))
        XCTAssertTrue(try refusal(#"{"op":"overlapShape","shape":"box","size":[1,1,1],"orientation":[0,0,0,0],"at":[0,0,0]}"#).contains("quaternion"))
        XCTAssertTrue(try refusal(#"{"op":"overlapShape","shape":"box","size":[1,1,1]}"#).contains("at"))
    }

    func testToolSchemasDescribeColliderInputs() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func tool(_ name: String) throws -> JSON { try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }) }
        let put = try XCTUnwrap(tool("put").at("/inputSchema/properties"))
        XCTAssertEqual(try put.at("/collider/enum"), .array(["box", "sphere", "capsule", "cylinder", "hull", "mesh", "decomposed", "concave"].map(JSON.string)))
        XCTAssertEqual(try put.at("/colliderQuality/enum"), .array([.string("coarse"), .string("balanced"), .string("fine"), .null]))
        XCTAssertEqual(try put.at("/colliderAxis/enum"), .array([.string("x"), .string("y"), .string("z"), .null]))
        XCTAssertEqual(try put.at("/hullVertices/minimum"), .integer(4))
        XCTAssertEqual(try put.at("/hullVertices/maximum"), .integer(64))
        XCTAssertEqual(try put.at("/colliderParts/maximum"), .integer(32))
        XCTAssertEqual(try put.at("/twoSided/type"), .array([.string("boolean"), .string("null")]))
        let sweep = try tool("castShape")
        XCTAssertEqual(try sweep.at("/inputSchema/properties/shape/enum"), .array(["box", "sphere", "capsule", "cylinder"].map(JSON.string)))
        XCTAssertEqual(try sweep.at("/inputSchema/properties/size/items/exclusiveMinimum"), .integer(0))
        XCTAssertEqual(try sweep.at("/inputSchema/properties/orientation/minItems"), .integer(4))
        XCTAssertEqual(try tool("castRay").at("/inputSchema/properties/from/maxItems"), .integer(3))
        XCTAssertEqual(try tool("overlapShape").at("/inputSchema/properties/includeTriggers/type"), .string("boolean"))
        for name in ["castRay", "castShape", "overlapShape", "colliderReport"] {
            guard case .array(let required) = try tool(name).at("/inputSchema/required") else { return XCTFail("\(name) names no required field") }
            XCTAssertFalse(required.isEmpty, name)
        }
    }
}
