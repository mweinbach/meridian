import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// The rolling and spin coefficients of a physical material, set and
/// cleared through the agent, and what they do to a ball.
final class TurningFrictionCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        session = try AgentSession(workspace: root)
        try call(#"{"op":"createProject","path":"Table","remember":false}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult private func call(_ command: String, ok: Bool = true,
                                        file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(command.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response.prefix(768), as: UTF8.self), file: file, line: line)
        let body = try JSONDecoder().decode(JSON.self, from: response.response)
        return try body.at(ok ? "/result" : "/error") ?? .null
    }

    func testAMaterialTakesKeepsAndClearsItsCoefficients() throws {
        let plain = try call(#"{"op":"physicalMaterial","name":"Slate","base":"stone"}"#)
        XCTAssertNil(try plain.at("/rolling"), "absent until set")
        XCTAssertNil(try plain.at("/spin"))
        let felt = try call(#"{"op":"physicalMaterial","name":"Felt","base":"stone","rolling":0.05,"spin":0.02}"#)
        XCTAssertEqual(try felt.at("/rolling")?.number, 0.05)
        XCTAssertEqual(try felt.at("/spin")?.number, 0.02)
        // Another field leaves them alone; null clears one of them.
        XCTAssertEqual(try call(#"{"op":"physicalMaterial","name":"Felt","friction":0.5}"#).at("/rolling")?.number, 0.05)
        let cleared = try call(#"{"op":"physicalMaterial","name":"Felt","spin":null}"#)
        XCTAssertNil(try cleared.at("/spin"))
        XCTAssertEqual(try cleared.at("/rolling")?.number, 0.05)
        try call(#"{"op":"physicalMaterial","name":"Felt","rolling":1.5}"#, ok: false)
        try call(#"{"op":"physicalMaterial","name":"Felt","spin":-0.1}"#, ok: false)
        XCTAssertEqual(session.game.physicalMaterials["Felt"]?.rolling, 0.05, "a refused value changes nothing")
    }

    func testABallOnTheMaterialStopsInTheDistanceTheCoefficientGives() throws {
        try call(#"{"op":"physicalMaterial","name":"Felt","base":"stone","rolling":0.05}"#)
        try call(#"{"op":"put","name":"Table","position":[0,-0.5,0],"scale":[60,1,10],"solid":true,"physicalMaterial":"Felt"}"#)
        try call(#"{"op":"put","name":"Ball","mesh":"sphere","position":[0,0.25,0],"scale":[0.5,0.5,0.5],"body":"dynamic","collider":"sphere","mass":20,"restitution":0,"velocity":[2,0,0],"angularVelocity":[0,0,-8]}"#)
        try call(#"{"op":"step","ticks":600}"#)
        let report = try call(#"{"op":"bodyReport","name":"Ball"}"#)
        XCTAssertEqual(try XCTUnwrap(report.at("/position/0")?.number), 7 * 4 / (10 * 0.05 * 9.81), accuracy: 0.15)
        XCTAssertEqual(try report.at("/sleeping"), .bool(true))
        // What stopped it is in the report: the coefficient of the cloth, on a ball of that radius.
        XCTAssertEqual(try report.at("/turning/0/on"), .string("Table"))
        XCTAssertEqual(try XCTUnwrap(report.at("/turning/0/rolling")?.number), 0.05, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(report.at("/turning/0/radius")?.number), 0.25, accuracy: 1e-12)
        XCTAssertGreaterThan(try XCTUnwrap(report.at("/turning/0/spin")?.number), 0, "derived, since the cloth sets none")
        XCTAssertNil(try report.at("/driven"))
        XCTAssertNil(try report.at("/turning/1"))
    }

    func testABoxReportsNothingToRollOnAndABladeOnAMotorReportsItIsDriven() throws {
        try call(#"{"op":"put","name":"Floor","position":[0,-0.5,0],"scale":[20,1,20],"solid":true}"#)
        try call(#"{"op":"put","name":"Crate","position":[4,0.5,0],"scale":[1,1,1],"body":"dynamic","mass":5}"#)
        try call(#"{"op":"put","name":"Blade","position":[0,1,0],"scale":[2,0.2,0.01],"body":"dynamic","mass":2}"#)
        try call(#"{"op":"put","name":"Flag","position":[0,1.3,0],"scale":[0.2,0.2,0.2],"body":"dynamic","mass":1}"#)
        try call(#"{"op":"bodyJoint","name":"hub","kind":"hinge","a":"Blade","anchor":[0,1,0],"axis":[0,1,0],"angular":{"twist":{"motor":{"velocity":2,"maxForce":50}}}}"#)
        try call(#"{"op":"bodyJoint","name":"weld","kind":"fixed","a":"Flag","b":"Blade","anchor":[0,1.2,0]}"#)
        try call(#"{"op":"step","ticks":30}"#)
        let crate = try call(#"{"op":"bodyReport","name":"Crate"}"#)
        XCTAssertNil(try crate.at("/turning"), "flat sides roll on nothing")
        XCTAssertNil(try crate.at("/driven"))
        XCTAssertEqual(try call(#"{"op":"bodyReport","name":"Blade"}"#).at("/driven"), .bool(true))
        XCTAssertEqual(try call(#"{"op":"bodyReport","name":"Flag"}"#).at("/driven"), .bool(true), "fixed to what the motor turns")
        let text = try call(#"{"op":"schema"}"#).at("/operations/bodyReport/description")
        guard case .string(let description) = text else { return XCTFail("No description") }
        XCTAssertTrue(description.contains("turning") && description.contains("driven"))
    }

    func testTheSchemaNamesBothCoefficientsAsNumbersOrNull() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        let material = try XCTUnwrap(tools.first { try $0.at("/name") == .string("physicalMaterial") })
        for key in ["rolling", "spin"] {
            XCTAssertEqual(try material.at("/inputSchema/properties/\(key)/type"), .array([.string("number"), .string("null")]), key)
            XCTAssertEqual(try material.at("/inputSchema/properties/\(key)/maximum")?.number, 1, key)
        }
    }
}
