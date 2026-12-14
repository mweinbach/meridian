import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Joints.md and Docs/Ragdolls.md and checks what the prose claims.
final class JointDocTests: XCTestCase {
    private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    private let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        let models = workspace.appendingPathComponent("Examples/Models", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.repository.appendingPathComponent("Examples/Models/Courier.gltf"),
                                         to: models.appendingPathComponent("Courier.gltf"))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: workspace) }

    /// The results of each `jsonl` block, run in order through one session.
    private func run(_ document: String) throws -> (blocks: [[JSON]], session: AgentSession) {
        let text = try String(contentsOf: Self.repository.appendingPathComponent(document), encoding: .utf8)
        let session = try AgentSession(workspace: workspace)
        var blocks: [[JSON]] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                inBlock = line == "```jsonl"
                if inBlock { blocks.append([]) }
                continue
            }
            guard inBlock else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, "\(line)\n" + String(decoding: response.response.prefix(600), as: UTF8.self))
            blocks[blocks.count - 1].append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        return (blocks, session)
    }

    private func number(_ value: JSON, _ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        try XCTUnwrap(value.at(path)?.number, path, file: file, line: line)
    }

    func testJointExamplesRunAsDocumented() throws {
        let blocks = try run("Docs/Joints.md").blocks
        XCTAssertEqual(blocks.map(\.count), [5, 7, 15, 14, 18])
        // The door: a small shove is held, a large one breaks the latch and the door swings to its stop.
        let made = blocks[0], door = blocks[1]
        XCTAssertEqual(try made[3].at("/joint/angular/twist/motion"), .string("limited"))
        XCTAssertEqual(try made[4].at("/joint/breakForce")?.number, 1500)
        XCTAssertEqual(try number(door[2], "/joints/doorHinge/axes/3/value"), 0, accuracy: 0.002)
        XCTAssertNotNil(try door[2].at("/joints/latch"))
        XCTAssertEqual(try door[4].at("/brokenJoints"), .array([.string("latch")]))
        XCTAssertNil(try door[6].at("/joints/latch"))
        XCTAssertEqual(try number(door[6], "/joints/doorHinge/axes/3/value"), 1.6, accuracy: 0.005)
        XCTAssertEqual(try door[6].at("/joints/doorHinge/axes/3/stop"), .string("upper"))
        XCTAssertLessThan(try number(door[6], "/error"), 0.001)

        // The piston: rises at the motor's speed under the crate, stops, returns, and stalls under the anvil.
        let piston = blocks[2]
        XCTAssertEqual(try number(piston[6], "/joints/ram/axes/0/value"), 1, accuracy: 0.02)
        XCTAssertEqual(try number(piston[6], "/joints/ram/axes/0/rate"), 0.5, accuracy: 0.01)
        XCTAssertEqual(try number(piston[6], "/joints/ram/axes/0/load"), 245, accuracy: 8)
        XCTAssertEqual(try number(piston[8], "/joints/ram/axes/0/value"), 1.5, accuracy: 0.005)
        XCTAssertEqual(try piston[8].at("/joints/ram/axes/0/stop"), .string("upper"))
        XCTAssertEqual(try number(piston[14], "/joints/ram/axes/0/value"), 0, accuracy: 0.005)
        XCTAssertEqual(try number(piston[14], "/joints/ram/axes/0/rate"), 0, accuracy: 0.01)
        XCTAssertEqual(try number(piston[14], "/joints/ram/axes/0/load"), 1030, accuracy: 30)
        XCTAssertEqual(try piston[14].at("/joints/ram/axes/0/stop"), .string("lower"))

        // The gears: 3 to 1, holding speed under a brake the motor can carry and stalling under one it cannot.
        let gears = blocks[3]
        XCTAssertEqual(try number(gears[7], "/joints/pinionAxle/axes/3/rate"), 6, accuracy: 0.02)
        XCTAssertEqual(try number(gears[7], "/joints/wheelAxle/axes/3/rate"), -2, accuracy: 0.01)
        XCTAssertLessThan(abs(try number(gears[7], "/couplings/teeth/error")), 0.001)
        XCTAssertEqual(try number(gears[10], "/joints/pinionAxle/axes/3/rate"), 6, accuracy: 0.02)
        XCTAssertEqual(abs(try number(gears[10], "/joints/pinionAxle/axes/3/load")), 15, accuracy: 0.5)
        XCTAssertEqual(try number(gears[13], "/joints/pinionAxle/axes/3/rate"), 0, accuracy: 0.02)
        XCTAssertEqual(try number(gears[13], "/joints/wheelAxle/axes/3/rate"), 0, accuracy: 0.01)

        // The cart: drives straight over the terrain, then turns when its front springs are retargeted.
        let cart = blocks[4]
        func axes(_ entity: JSON) throws -> (up: Double, forwardX: Double) {
            let q = try (0..<4).map { try number(entity, "/orientation/\($0)") }
            return (1 - 2 * (q[0] * q[0] + q[2] * q[2]), 2 * (q[0] * q[2] + q[3] * q[1]))
        }
        XCTAssertEqual(try number(cart[1], "/height"), 14.61, accuracy: 0.01)
        XCTAssertEqual(try number(cart[12], "/position/2"), 13.5, accuracy: 0.5)
        XCTAssertLessThan(abs(try number(cart[12], "/position/0")), 0.3)
        XCTAssertEqual(try number(cart[12], "/position/1"), 15.31 + 1.4, accuracy: 0.2)
        XCTAssertGreaterThan(try axes(cart[12]).up, 0.95)
        XCTAssertGreaterThan(try axes(cart[17]).up, 0.95)
        XCTAssertGreaterThan(try axes(cart[17]).forwardX, 0.9)
        XCTAssertGreaterThan(try number(cart[17], "/velocity/0"), 2.5)
        XCTAssertEqual(try number(cart[16], "/joints/frontLAxle/axes/4/value"), 0.3, accuracy: 0.02)
        XCTAssertEqual(try number(cart[16], "/joints/frontRAxle/axes/4/value"), 0.3, accuracy: 0.02)
        XCTAssertLessThan(try number(cart[16], "/error"), 0.001)
    }

    func testRagdollExampleRunsAsDocumented() throws {
        let (blocks, session) = try run("Docs/Ragdolls.md")
        XCTAssertEqual(blocks.map(\.count), [13, 3])
        let knock = blocks[0]
        guard case .array(let bones) = try knock[4].at("/ragdoll/bones") else { return XCTFail("No bones") }
        XCTAssertEqual(bones.count, 16)
        XCTAssertEqual(try number(knock[4], "/state/mass"), 70, accuracy: 0.01)
        XCTAssertEqual(try number(knock[4], "/state/bones/0/mass"), 11, accuracy: 0.05)
        XCTAssertEqual(try knock[4].at("/state/bones/6/joint"), .string("mixamorig:RightHand"))
        XCTAssertEqual(try number(knock[4], "/state/bones/6/mass"), 0.59, accuracy: 0.01)
        XCTAssertEqual(try knock[4].at("/state/bones/0/simulated"), .bool(false))

        // Tick 170: on the floor, joints intact, the actor moved under the hips.
        XCTAssertEqual(try knock[9].at("/state/weight")?.number, 1)
        XCTAssertEqual(try knock[9].at("/state/bones/0/simulated"), .bool(true))
        XCTAssertLessThan(try number(knock[9], "/state/bones/0/position/1"), 0.35)
        XCTAssertLessThan(try number(knock[10], "/error"), 0.001)

        // Tick 230: back on the clip where it fell.
        XCTAssertEqual(try knock[12].at("/state/weight")?.number, 0)
        XCTAssertEqual(try knock[12].at("/state/bones/0/simulated"), .bool(false))
        XCTAssertEqual(try number(knock[12], "/state/bones/0/position/1"), 0.9, accuracy: 0.08)
        let actor = try XCTUnwrap(session.game.entities["Courier"]).position
        XCTAssertGreaterThan(hypot(actor.x, actor.z), 0.2)

        // The legs and hips follow the clip while the upper body is simulated.
        let partial = blocks[1][2]
        guard case .array(let states) = try partial.at("/state/bones") else { return XCTFail("No bones") }
        for state in states {
            guard case .string(let joint) = try state.at("/joint") else { return XCTFail("No joint") }
            let lower = joint.hasSuffix("Hips") || joint.contains("Leg") || joint.hasSuffix("Foot")
            XCTAssertEqual(try state.at("/simulated"), .bool(!lower), joint)
        }
    }
}
