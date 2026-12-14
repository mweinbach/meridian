import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Rigging.md and checks what the prose claims.
final class RiggingDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Rigging.md"), encoding: .utf8)
        var lines: [String] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            if inBlock { lines.append(String(line)) }
        }
        // The first blocks are the example script, line for line.
        let example = try String(contentsOf: repository.appendingPathComponent("Examples/RiggedArm.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(example.count, 34)
        XCTAssertEqual(Array(lines.prefix(example.count)), example)

        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: workspace) }
        let session = try AgentSession(workspace: workspace)
        let r = try lines.map { line -> JSON in
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, line.prefix(80) + " → " + String(decoding: response.response.prefix(400), as: UTF8.self))
            return try JSONDecoder().decode(JSON.self, from: response.response).at("/result") ?? .null
        }
        XCTAssertEqual(r.count, 46)
        func number(_ i: Int, _ path: String) throws -> Double { try XCTUnwrap(r[i].at(path)?.number, "\(i) \(path)") }
        func posed(_ i: Int) throws -> [Double] { try (0..<3).map { try number(i, "/entries/0/posed/\($0)") } }

        // Binding: 254 cage vertices, nothing hidden, an even elbow.
        XCTAssertEqual(try r[4].at("/vertices"), .integer(254))
        XCTAssertEqual(try r[4].at("/report/method"), .string("heat"))
        XCTAssertEqual(try r[4].at("/report/hidden"), .integer(0))
        XCTAssertEqual(try r[4].at("/report/fallback"), .integer(0))
        XCTAssertEqual(try r[4].at("/skinning"), .string("dualQuaternion"))
        XCTAssertEqual(try number(6, "/entries/0/weights/0"), 0.5, accuracy: 0.01)
        XCTAssertEqual(try number(6, "/entries/0/weights/1"), 0.5, accuracy: 0.01)
        // Three rings from the elbow the far joint still holds a little; five rings away, almost nothing.
        let forearm = try XCTUnwrap(session.game.jointWeights(of: "arm", joint: "forearm"))
        let cage = try session.game.bindingCage("arm")
        func ring(_ y: Float) -> Float { cage.positions.indices.filter { abs(cage.positions[$0].y - y) < 1e-4 }.map { forearm[$0] }.max() ?? -1 }
        XCTAssertGreaterThan(ring(0.5), 0.02)
        XCTAssertLessThan(ring(0.5), 0.1)
        XCTAssertLessThan(ring(0.3), 0.012)
        XCTAssertEqual(try r[8].at("/keys/0/vertices"), .integer(52))
        XCTAssertEqual(try number(8, "/keys/0/reach"), 0.07, accuracy: 1e-5)

        // The hand tip follows the hand joint rigidly: joint at the forearm's end, turned 1.5 + 0.6 rad.
        let hand = (y: 0.8 + 0.8 * cos(1.5), z: 0.8 * sin(1.5))
        XCTAssertEqual(hand.y, 0.857, accuracy: 5e-4)
        XCTAssertEqual(hand.z, 0.798, accuracy: 5e-4)
        let tip = try posed(26)
        XCTAssertEqual(tip[1], hand.y + 0.25 * cos(2.1), accuracy: 1e-4)
        XCTAssertEqual(tip[2], hand.z + 0.25 * sin(2.1), accuracy: 1e-4)
        XCTAssertEqual(tip[1], 0.730, accuracy: 5e-4)
        XCTAssertEqual(tip[2], 1.014, accuracy: 5e-4)
        XCTAssertEqual(try posed(25)[1], 0.744, accuracy: 5e-4)
        XCTAssertEqual(try posed(25)[2], 0.405, accuracy: 5e-4)
        // The key moves the displayed bicep 5.5 cm; at rest the subdivided surface sits inside the cage.
        XCTAssertEqual(try posed(18)[2], 0.125, accuracy: 5e-4)
        XCTAssertEqual(try posed(24)[2], 0.180, accuracy: 5e-4)
        XCTAssertEqual(try number(18, "/entries/0/position/2"), 0.13, accuracy: 1e-6)
        // Playback presents what the sequence query reported.
        for (live, queried) in [(31, 24), (32, 25), (33, 26)] {
            for (a, b) in zip(try posed(live), try posed(queried)) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        }

        // More operations.
        XCTAssertEqual(try r[35].at("/joints"), .array([.string("thigh.R"), .string("shin.R")]))
        let legs = try XCTUnwrap(session.game.skeletons["legs"])
        XCTAssertEqual(legs.joints.map(\.name), ["hips", "thigh.L", "shin.L", "thigh.R", "shin.R"])
        XCTAssertEqual(legs.joints.last?.limit, legs.joints[2].limit)
        XCTAssertEqual(try number(36, "/heads/2/1"), 0.675, accuracy: 1e-5, "inserted halfway between thigh and shin")
        XCTAssertEqual(try r[40].at("/skeletons/0/name") ?? r[40].at("/0/name"), .string("armature"))
        XCTAssertEqual(try r[41].at("/unmatched"), .integer(0))
        XCTAssertEqual(try r[42].at("/keys/0/name"), .string("flex"))
        XCTAssertEqual(try r[42].at("/keys/1/name"), .string("extend"))
        XCTAssertEqual(try r[44].at("/vertices"), .integer(266))
        XCTAssertEqual(try r[44].at("/keys"), .array([.string("flex"), .string("extend")]))
        let exported = try Model(data: Data(contentsOf: workspace.appendingPathComponent("arm.glb")), baseURL: workspace)
        XCTAssertEqual(exported.jointNames, ["upperarm", "forearm", "hand"])
        XCTAssertEqual(exported.shapeKeyNames, ["flex", "extend"])
        XCTAssertEqual(exported.animations, ["Curl"])

        // Saved fields, and the scene rebuilds identically.
        let saved = try session.game.save()
        let scene = try JSONDecoder().decode(JSON.self, from: saved)
        XCTAssertNotNil(try scene.at("/skeletons/armature/joints"))
        XCTAssertEqual(try scene.at("/bindings/arm/vertices"), .integer(266))
        let copy = Game(terrain: false)
        try copy.load(saved)
        XCTAssertEqual(try copy.save(), saved)
        XCTAssertEqual(try copy.posedCage(of: "Arm", sequence: "Flex", tick: 80), try session.game.posedCage(of: "Arm", sequence: "Flex", tick: 80))
        let plain = Game(terrain: false)
        let empty = try JSONDecoder().decode(JSON.self, from: plain.save())
        XCTAssertNil(try empty.at("/skeletons"))
        XCTAssertNil(try empty.at("/bindings"))
    }
}
