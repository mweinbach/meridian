import Foundation
import XCTest
@testable import MeridianAgent

final class CompoundCommandTests: XCTestCase {
    func testImpulseToHiddenFixtureReportsTheActualOwnerAndPointTorque() throws {
        let session = try AgentSession(workspace: FileManager.default.temporaryDirectory)
        func command(_ line: String) throws -> JSON {
            let reply = try session.execute(Data(line.utf8))
            XCTAssertTrue(reply.ok, String(decoding: reply.response.prefix(200), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: reply.response).at("/result") ?? .null
        }
        _ = try command(#"{"op":"reset","terrain":false}"#)
        _ = try command(#"{"op":"put","name":"Root","body":"dynamic","mass":4,"gravity":0}"#)
        _ = try command(#"{"op":"put","name":"Pad","parent":"Root","solid":true,"hidden":true,"position":[0,1,0],"scale":[0.3,0.2,0.4]}"#)
        let hit = try command(#"{"op":"impulse","name":"Pad","impulse":[2,0,0]}"#)
        XCTAssertEqual(try hit.at("/id"), .string("Root"))
        XCTAssertEqual(try hit.at("/body/mass"), .integer(4))
        XCTAssertEqual(try hit.at("/velocity/0"), .real(0.5))
        XCTAssertEqual(try hit.at("/body/angularVelocity/2"), .integer(-3))
        let report = try command(#"{"op":"bodyReport","name":"Pad"}"#)
        XCTAssertEqual(try report.at("/mass"), .integer(4))
        XCTAssertEqual(try report.at("/momentum/0"), .integer(2))
        XCTAssertEqual(try report.at("/angularMomentum/2"), .integer(-2))
        let child = try command(#"{"op":"inspect","path":"/entities/Pad/velocity"}"#)
        XCTAssertEqual(child, .array([.integer(0), .integer(0), .integer(0)]))
    }
}
