import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class ParticleAgentTests: XCTestCase {
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workspace)
    }

    private func run(_ session: AgentSession, _ json: String) throws -> (ok: Bool, body: JSON) {
        let reply = try session.execute(Data(json.utf8))
        let decoded = try JSONDecoder().decode(JSON.self, from: reply.response)
        return (reply.ok, decoded)
    }

    func testParticleCommandsAndQueries() throws {
        let session = try AgentSession(workspace: workspace)
        XCTAssertTrue(try run(session, #"{"op":"reset","terrain":false}"#).ok)
        XCTAssertTrue(try run(session, #"{"op":"put","name":"fx","mesh":"cube","position":[0,1,0],"hidden":true}"#).ok)

        let setReply = try run(session, #"""
            {"op":"setParticleSystem","name":"fx","maxParticles":2048,"shape":{"kind":"cone","angle":0.4,"radius":0.2},"rate":120,"bursts":[{"tick":0,"count":15}],"lifetimeMin":0.6,"lifetimeMax":1.2,"speedMin":2,"speedMax":5,"rotationSpeedMin":-3,"rotationSpeedMax":3,"drag":0.1,"gravityScale":0.8,"space":"world","collision":{"kind":"bounce","restitution":0.5,"friction":0.2},"renderMode":{"kind":"stretchedBillboard","speedScale":0.06,"lengthScale":1.1},"blend":"additive","sizeRamp":[{"t":0,"value":0.1},{"t":1,"value":0.02}],"colorRamp":[{"t":0,"color":[4,2,1,1]},{"t":1,"color":[1,0,0,0]}],"seed":42,"prewarmTicks":10}
            """#)
        XCTAssertTrue(setReply.ok, String(describing: setReply.body))
        let ps = try XCTUnwrap(session.game.entities["fx"]?.particles)
        XCTAssertEqual(ps.maxParticles, 2048)
        XCTAssertEqual(ps.blend, .additive)
        XCTAssertEqual(ps.seed, 42)
        XCTAssertEqual(ps.prewarmTicks, 10)

        // Shorthand strings & nullable texture clear.
        XCTAssertTrue(try run(session, #"{"op":"setParticleSystem","name":"fx","shape":"point","collision":"kill","renderMode":"billboard","texture":null}"#).ok)
        XCTAssertEqual(session.game.entities["fx"]?.particles?.shape, .point)
        XCTAssertEqual(session.game.entities["fx"]?.particles?.collision, .kill)
        XCTAssertEqual(session.game.entities["fx"]?.particles?.renderMode, .billboard)

        // Validation refusal leaves existing config untouched.
        let snapshot = session.game.entities["fx"]?.particles
        XCTAssertFalse(try run(session, #"{"op":"setParticleSystem","name":"fx","maxParticles":0}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"setParticleSystem","name":"fx","renderMode":{"kind":"mesh","shape":"nope"}}"#).ok)
        XCTAssertFalse(try run(session, #"{"op":"setParticleSystem","name":"fx","texture":"nope"}"#).ok)
        XCTAssertEqual(session.game.entities["fx"]?.particles, snapshot)

        // Immediate burst & single report.
        let burst = try run(session, #"{"op":"burstParticles","name":"fx","count":25}"#)
        XCTAssertTrue(burst.ok)
        XCTAssertFalse(try run(session, #"{"op":"burstParticles","name":"fx","count":0}"#).ok)

        // Preview ticks on fork without mutating live tick.
        let preview = try run(session, #"{"op":"particleReport","name":"fx","ticks":12}"#)
        XCTAssertTrue(preview.ok)
        XCTAssertEqual(try preview.body.at("/result/stepTick"), .integer(22))
        XCTAssertEqual(session.game.tick, 0)

        // List all particle reports when name is omitted.
        let all = try run(session, #"{"op":"particleReport"}"#)
        XCTAssertTrue(all.ok)
        guard case .array(let items) = try all.body.at("/result") else { return XCTFail("Expected report array") }
        XCTAssertEqual(items.count, 1)

        // Clear component.
        XCTAssertTrue(try run(session, #"{"op":"clearParticleSystem","name":"fx"}"#).ok)
        XCTAssertNil(session.game.entities["fx"]?.particles)
        XCTAssertFalse(try run(session, #"{"op":"particleReport","name":"fx"}"#).ok)
    }

    func testMCPSchemasAndReadOnlyAnnotations() throws {
        let session = try AgentSession(workspace: workspace)
        let server = MCPServer(session: session)
        _ = try server.execute(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#.utf8))
        let response = try XCTUnwrap(server.execute(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)))
        let json = try JSONDecoder().decode(JSON.self, from: response)
        guard case .array(let tools) = try json.at("/result/tools") else { return XCTFail("Missing tools") }

        for name in ["setParticleSystem", "clearParticleSystem", "burstParticles", "particleReport"] {
            let tool = try XCTUnwrap(tools.first { try $0.at("/name") == .string(name) }, "Missing MCP tool \(name)")
            let expectedRO = (name == "particleReport")
            XCTAssertEqual(try tool.at("/annotations/readOnlyHint"), .bool(expectedRO))
        }
        XCTAssertTrue(ToolIndex.readOnly.contains("particleReport"))
    }
}
