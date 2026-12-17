import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/GeneratedTravel.md in one session and checks what the prose claims.
final class GeneratedTravelDocTests: XCTestCase {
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
        let text = try String(contentsOf: Self.repository.appendingPathComponent("Docs/GeneratedTravel.md"), encoding: .utf8)
        let session = try AgentSession(workspace: workspace)
        var takes: [String: JSON] = [:], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, "\(line)\n" + String(decoding: response.response.prefix(600), as: UTF8.self))
            let result = try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result"))
            if line.contains(#""op":"generateTravel""#), case .string(let name)? = try result.at("/name") { takes[name] = result }
        }
        func number(_ take: String, _ path: String) throws -> Double { try XCTUnwrap(takes[take]?.at(path)?.number, "\(take) \(path)") }
        func steps(_ take: String) throws -> [JSON] {
            guard case .array(let list)? = try takes[take]?.at("/footsteps") else { XCTFail("\(take) footsteps"); return [] }
            return list
        }
        // "Each foot slides under 1 mm while planted, and no sole goes more than 0.3 mm into the ground" (and the others stay planted).
        for take in ["Walker.travel", "Climber.travel", "Runner.travel"] {
            guard case .array(let slides)? = try takes[take]?.at("/footSlide") else { XCTFail(take); continue }
            for s in slides { XCTAssertLessThan(s.number ?? 1, 0.001, take) }
            XCTAssertLessThan(try number(take, "/penetration"), take == "Walker.travel" ? 0.0003 : 0.001, take)
            XCTAssertEqual(try number(take, "/kneeBackwards"), 0, take)
        }
        // "7.74 m in 474 ticks and 16 footsteps"
        XCTAssertEqual(try number("Walker.travel", "/distance"), 7.74, accuracy: 0.005)
        XCTAssertEqual(try number("Walker.travel", "/duration"), 474)
        XCTAssertEqual(try steps("Walker.travel").count, 16)
        // "Floor, then Step1 and Step3 … the last footsteps stand 0.51 m up"
        let climb = try steps("Climber.travel")
        let supports = climb.compactMap { step -> String? in if case .string(let s)? = try? step.at("/support") { return s } else { return nil } }
        XCTAssertEqual(supports.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }, ["Floor", "Step1", "Step3"])
        XCTAssertEqual(try XCTUnwrap(climb.last?.at("/position/1")?.number), 0.51, accuracy: 0.002)
        // "walk, jog, run, then jog and walk", slowing for the corner on the way.
        guard case .array(let changes)? = try takes["Runner.travel"]?.at("/gaits") else { return XCTFail("gaits") }
        let names = changes.compactMap { change -> String? in if case .string(let s)? = try? change.at("/gait") { return s } else { return nil } }
        XCTAssertEqual(names.first, "walk")
        XCTAssertEqual(Array(names.suffix(3)), ["run", "jog", "walk"])
        XCTAssertTrue(names.contains("jog"))
        XCTAssertGreaterThan(try number("Runner.travel", "/distance"), 14.2, "Goes around the crate")
        // The take is ordinary keys in the sequence.
        XCTAssertEqual(session.game.cutscenes["Dash"]?.clips?["Runner"]?.first?.clip, "Runner.travel")
        // The presets the prose names exist.
        let animation = try String(contentsOf: Self.repository.appendingPathComponent("Docs/GeneratedAnimation.md"), encoding: .utf8)
        for name in ["TravelCurveStop", "TravelStairsRamp", "TravelWalkRunWalk", "HoundFigureEight", "HoundGallop", "TravelNavigateHandheld"] {
            XCTAssertTrue(animation.contains("`\(name).jsonl`"), name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: Self.repository.appendingPathComponent("Examples/Animation/\(name).jsonl").path))
        }
    }
}
