import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/GeneratedAnimation.md in one session and checks what the prose claims.
final class GeneratedAnimationDocTests: XCTestCase {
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

    func testDocumentRunsAndKeepsItsPromises() throws {
        let text = try String(contentsOf: Self.repository.appendingPathComponent("Docs/GeneratedAnimation.md"), encoding: .utf8)
        let session = try AgentSession(workspace: workspace)
        var results: [String: JSON] = [:], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, "\(line)\n" + String(decoding: response.response.prefix(600), as: UTF8.self))
            let result = try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result"))
            if line.contains(#""path":"position","recipe":{"kind":"bounce""#) { results["bounce"] = result }
            if line.contains(#""op":"generateClip""#) { results["walk"] = result }
            if line.contains(#""ragdoll":"Faller""#), line.contains("bakeMotion") { results["ragdoll"] = result }
        }
        let game = session.game
        // "about fifty Bézier keys for 181 samples, each within 1 mm"
        let bounce = try XCTUnwrap(results["bounce"])
        let keys = try XCTUnwrap(bounce.at("/0/keys/1")?.number)
        XCTAssertTrue((35...70).contains(keys), "\(keys) keys")
        XCTAssertEqual(try bounce.at("/0/samples")?.number, 181)
        XCTAssertLessThanOrEqual(try XCTUnwrap(bounce.at("/0/maxError/1")?.number), 0.001 + 1e-9)
        // "Under 3 mm on the example rigs."
        let walk = try XCTUnwrap(results["walk"])
        XCTAssertLessThan(try XCTUnwrap(walk.at("/footSlide")?.number), 0.003)
        XCTAssertEqual(try XCTUnwrap(walk.at("/rootSpeed")?.number), 1.3, accuracy: 0.01)
        // Staggered flags each got a rotation track; the camera got framed tracks.
        let bounceTracks = try XCTUnwrap(game.cutscenes["Bounce"]?.tracks)
        for i in 0..<3 { XCTAssertTrue(bounceTracks.contains { $0.target == .entity("Pole\(i)") && $0.path == "rotation" }) }
        XCTAssertTrue(bounceTracks.contains { $0.target == .camera && $0.path == "aim" })
        // Released bodies replay from keys: the crate stopped simulating, the ragdoll became a keyed clip.
        XCTAssertNil(game.entities["Crate"]?.body)
        XCTAssertNil(game.ragdolls["Faller"])
        XCTAssertEqual(game.cutscenes["Fall"]?.clips?["Faller"]?.first?.clip, "Fall")
        XCTAssertEqual(game.poseClips["Fall"]?.loop, false)
        XCTAssertEqual(try results["ragdoll"]?.at("/clip"), .string("Fall"))
        // Every preset the table names exists.
        for name in ["WalkCycle", "RunCycle", "Idle", "FlagRow", "BouncingBall", "VehiclePath", "RagdollFall", "HandheldFollow"] {
            XCTAssertTrue(text.contains("`\(name).jsonl`"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: Self.repository.appendingPathComponent("Examples/Animation/\(name).jsonl").path))
        }
    }
}
