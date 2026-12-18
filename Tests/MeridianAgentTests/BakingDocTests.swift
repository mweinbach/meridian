import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Baking.md and checks the numbers its prose gives.
final class BakingDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Baking.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var results: [JSON] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(results.count, 7)
        func number(_ i: Int, _ pointer: String) throws -> Double { try XCTUnwrap(results[i].at(pointer)?.number, pointer) }

        XCTAssertEqual(try number(1, "/triangles"), 261_120)
        XCTAssertEqual(try number(2, "/triangles"), 960)
        // The preview: 48.6 MB, 8.85 million rays, about half a second.
        XCTAssertEqual(try results[3].at("/previewOnly"), .bool(true))
        XCTAssertEqual(try number(3, "/predictedBytes") / 1e6, 48.6, accuracy: 0.05)
        XCTAssertEqual(try number(3, "/predictedRays") / 1e6, 8.85, accuracy: 0.005)
        XCTAssertGreaterThan(try number(3, "/predictedSeconds"), 0)
        // The bake: six maps, 94.1% coverage, nothing missed or overlapping, ±15.5 mm of height, 8.88 million rays.
        guard case .object(let assets)? = try results[4].at("/assets") else { return XCTFail("Expected assets") }
        XCTAssertEqual(assets.keys.sorted(), ["color", "curvature", "height", "normal", "occlusion", "orm"].map { "RockBake/" + $0 })
        XCTAssertEqual(try number(4, "/report/coverage"), 0.941, accuracy: 0.0005)
        XCTAssertEqual(try number(4, "/report/missed"), 0)
        XCTAssertEqual(try number(4, "/report/overlap"), 0)
        XCTAssertEqual(try number(4, "/report/heightAmount"), 0.0311, accuracy: 0.00005)
        XCTAssertEqual(try number(4, "/report/rays") / 1e6, 8.88, accuracy: 0.005)
        for file in ["color.png", "normal.png", "orm.png", "height.png", "occlusion.png", "curvature.png", "bake.json"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("@textures/RockBake/" + file).path), file)
        }
        XCTAssertEqual(try results[5].at("/normalMap"), .string("RockBake/normal"))
        XCTAssertEqual(try results[5].at("/orm"), .string("RockBake/orm"))
        // Files for other tools: float height and normals, 16-bit linear PNGs.
        XCTAssertEqual(try results[6].at("/assets/RockExport~1height/path"), .string("@textures/RockExport/height.exr"))
        XCTAssertEqual(try results[6].at("/assets/RockExport~1normal/path"), .string("@textures/RockExport/normal.exr"))
        let position = try Data(contentsOf: root.appendingPathComponent("@textures/RockExport/position.png"))
        XCTAssertEqual(position[24], 16)
        XCTAssertEqual(try number(6, "/report/samples"), 16)
    }
}
