import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class DeformableV2AgentTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private lazy var session = try! AgentSession(workspace: workspace)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try send(#"{"op":"reset","terrain":false}"#)
        try send(#"{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[20,1,20]}"#)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    @discardableResult private func send(_ command: String, error: String? = nil, file: StaticString = #filePath,
                                         line: UInt = #line) throws -> JSON {
        let reply = try session.execute(Data(command.utf8))
        let text = String(decoding: reply.response.prefix(900), as: UTF8.self)
        XCTAssertEqual(reply.ok, error == nil, text, file: file, line: line)
        let response = try JSONDecoder().decode(JSON.self, from: reply.response)
        if let error, case .string(let message) = try response.at("/error/message") {
            XCTAssertTrue(message.contains(error), "\(message) does not mention \(error)", file: file, line: line)
        }
        return try XCTUnwrap(response.at(reply.ok ? "/result" : "/error"), file: file, line: line)
    }

    func testNewFieldsValidateRoundTripAndClearToNull() throws {
        try send(#"{"op":"shape","name":"sheet","kind":"plane","radius":1,"height":2,"segments":8}"#)
        try send(#"{"op":"put","name":"cloth","mesh":"sheet","position":[0,2,0]}"#)
        let cloth = try send(#"{"op":"clothBody","name":"cloth","collideOthers":true,"plasticYield":0.05,"plasticRate":0.3,"plasticLimit":0.8,"tearStrain":0.4}"#)
        XCTAssertEqual(try cloth.at("/settings/collideOthers"), .bool(true))
        XCTAssertEqual(try cloth.at("/settings/plasticYield")?.number, 0.05)
        XCTAssertEqual(try cloth.at("/settings/plasticRate")?.number, 0.3)
        XCTAssertEqual(try cloth.at("/settings/plasticLimit")?.number, 0.8)
        XCTAssertEqual(try cloth.at("/settings/tearStrain")?.number, 0.4)
        XCTAssertEqual(try cloth.at("/state/tornCount")?.number, 0)
        XCTAssertEqual(try cloth.at("/state/maxPlasticStrain")?.number, 0)
        let cleared = try send(#"{"op":"clothBody","name":"cloth","collideOthers":null,"tearStrain":null,"plasticYield":null}"#)
        XCTAssertNil(try cleared.at("/settings/collideOthers"))
        XCTAssertNil(try cleared.at("/settings/tearStrain"))
        XCTAssertNil(try cleared.at("/settings/plasticYield"))

        // Refused fields leave existing cloth untouched.
        try send(#"{"op":"clothBody","name":"cloth","tearStrain":0.001}"#, error: "tearStrain")
        try send(#"{"op":"clothBody","name":"cloth","plasticYield":5}"#, error: "plasticYield")
        try send(#"{"op":"clothBody","name":"cloth","shapeCompliance":0.001}"#, error: "shapeCompliance")
        XCTAssertEqual(try send(#"{"op":"deformableReport","name":"cloth"}"#).at("/settings/plasticRate")?.number, 0.3)

        // Soft body fields.
        try send(#"{"op":"put","name":"jelly","mesh":"sphere","position":[3,2,0]}"#)
        let soft = try send(#"{"op":"softBody","name":"jelly","shapeCompliance":0.0005,"wobbleDamping":1.5,"rollResistance":0.01,"slideGrip":0.02,"collideOthers":true,"plasticYield":0.04,"plasticRate":0.4,"plasticLimit":0.5}"#)
        XCTAssertEqual(try soft.at("/settings/shapeCompliance")?.number, 0.0005)
        XCTAssertEqual(try soft.at("/settings/wobbleDamping")?.number, 1.5)
        XCTAssertEqual(try soft.at("/settings/rollResistance")?.number, 0.01)
        XCTAssertEqual(try soft.at("/settings/slideGrip")?.number, 0.02)
        try send(#"{"op":"softBody","name":"jelly","shapeCompliance":-1}"#, error: "shapeCompliance")
        try send(#"{"op":"softBody","name":"jelly","wobbleDamping":200}"#, error: "wobbleDamping")
        try send(#"{"op":"softBody","name":"jelly","rollResistance":5}"#, error: "rollResistance")
        try send(#"{"op":"softBody","name":"jelly","slideGrip":5}"#, error: "slideGrip")
        try send(#"{"op":"softBody","name":"jelly","tearStrain":0.5}"#, error: "tearStrain")
        XCTAssertEqual(try send(#"{"op":"deformableReport","name":"jelly"}"#).at("/settings/shapeCompliance")?.number, 0.0005)

        // Rope fields.
        let rope = try send(#"{"op":"rope","name":"line","points":[[-2,3,0],[-2,1,0]],"segments":10,"collideOthers":true,"tearStrain":0.2}"#)
        XCTAssertEqual(try rope.at("/settings/collideOthers"), .bool(true))
        XCTAssertEqual(try rope.at("/settings/tearStrain")?.number, 0.2)
        try send(#"{"op":"rope","name":"line","plasticYield":0.1}"#, error: "plasticYield")
        try send(#"{"op":"rope","name":"line","tearStrain":99}"#, error: "tearStrain")
    }

    func testMCPSchemaExposesAllV2Properties() throws {
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        guard case .array(let tools) = try JSONDecoder().decode(JSON.self, from: response).at("/result/tools") else {
            return XCTFail("Missing tools")
        }
        func props(_ name: String) throws -> JSON {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, name)
            return try XCTUnwrap(tool.at("/inputSchema/properties"))
        }
        let soft = try props("softBody")
        for key in ["shapeCompliance", "wobbleDamping", "rollResistance", "slideGrip", "collideOthers",
                    "plasticYield", "plasticRate", "plasticLimit"] {
            XCTAssertNotNil(try soft.at("/\(key)"), "softBody missing \(key)")
        }
        XCTAssertNil(try soft.at("/tearStrain"))
        let cloth = try props("clothBody")
        for key in ["collideOthers", "plasticYield", "plasticRate", "plasticLimit", "tearStrain"] {
            XCTAssertNotNil(try cloth.at("/\(key)"), "clothBody missing \(key)")
        }
        XCTAssertNil(try cloth.at("/shapeCompliance"))
        let rope = try props("rope")
        XCTAssertNotNil(try rope.at("/collideOthers"))
        XCTAssertNotNil(try rope.at("/tearStrain"))
        XCTAssertNil(try rope.at("/plasticYield"))
    }
}
