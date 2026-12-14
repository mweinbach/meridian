import Foundation
import XCTest
@testable import MeridianAgent

/// The scripts in Examples/Models must keep working: every recipe in them is
/// read and costed as the engine would, and every sweep is built.
final class ExampleModelTests: XCTestCase {
    private static let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models")
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testEveryExampleRecipeIsAcceptedAndEverySweepBuilds() throws {
        let session = try AgentSession(workspace: root)
        var forms = 0, sweeps = 0
        for name in ["Boulder", "Tree", "Bust", "Mug", "Gear", "Crate", "PipeRun", "RockField"] {
            let script = try String(contentsOf: Self.examples.appendingPathComponent("\(name).jsonl"), encoding: .utf8)
            for line in script.split(separator: "\n") {
                guard var request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let op = request["op"] as? String, op == "generateForm" || op == "sweepMesh" else { continue }
                if op == "generateForm" {
                    // Costed coarsely: this checks the recipe, not the time a fine mesh takes.
                    request["previewOnly"] = true
                    request["triangleBudget"] = nil
                    request["resolution"] = 40
                }
                let response = try session.execute(JSONSerialization.data(withJSONObject: request))
                let text = String(decoding: response.response, as: UTF8.self)
                XCTAssertTrue(response.ok, "\(name): \(text)")
                let result = try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result"))
                let triangles = try XCTUnwrap(result.at("/triangles")?.number)
                XCTAssertGreaterThan(triangles, 20, "\(name) \(request["name"] ?? "")")
                if op == "generateForm" { forms += 1 } else { sweeps += 1 }
            }
        }
        XCTAssertGreaterThanOrEqual(forms, 12)
        XCTAssertGreaterThanOrEqual(sweeps, 4)
    }
}
