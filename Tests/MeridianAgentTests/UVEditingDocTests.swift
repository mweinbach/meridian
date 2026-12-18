import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/UVEditing.md and checks what the prose claims.
final class UVEditingDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/UVEditing.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var pictures = 0
        session.onPicture = { _ in pictures += 1 }
        var results: [JSON] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(results.count, 10)
        XCTAssertEqual(pictures, 4)
        func number(_ i: Int, _ path: String) throws -> Double { try XCTUnwrap(results[i].at(path)?.number, "\(i) \(path)") }

        // The pipe: four sleeves and two caps, unrolled without distortion.
        XCTAssertEqual(try results[2].at("/layout/islands"), .integer(6))
        XCTAssertEqual(try results[2].at("/layout/seams"), .integer(88))
        XCTAssertEqual(try results[2].at("/layout/flipped"), .integer(0))
        XCTAssertEqual(try number(2, "/layout/overlap"), 0)
        XCTAssertEqual(try number(2, "/layout/coverage"), 0.703, accuracy: 0.001)
        for key in ["stretch", "angleDistortion", "areaDistortion"] { XCTAssertEqual(try number(2, "/layout/\(key)"), 1, accuracy: 1e-5, key) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("pipe-layout.png").path))

        // The crate: six sides, the top 1.5 times as dense, the locked bottom where it was.
        XCTAssertEqual(try results[5].at("/layout/islands"), .integer(6))
        XCTAssertEqual(try results[5].at("/layout/faces"), .integer(78))
        XCTAssertEqual(try number(5, "/layout/overlap"), 0)
        XCTAssertEqual(try number(5, "/layout/coverage"), 0.754, accuracy: 0.001)
        XCTAssertEqual(try number(5, "/layout/densitySpread"), 1.5, accuracy: 1e-4)
        let densities = try (0..<6).map { try number(5, "/layout/perIsland/\($0)/texelsPerMeter") }.sorted()
        XCTAssertEqual(densities[0], 338.6, accuracy: 0.1)
        XCTAssertEqual(densities[3], 338.6, accuracy: 0.1)
        XCTAssertEqual(densities[4], 347.2, accuracy: 0.1)
        XCTAssertEqual(densities[5], 508.0, accuracy: 0.1)
        XCTAssertEqual(try results[5].at("/listed"), .integer(6))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("crate-layout.png").path))

        // Density set in place: no overlap, nothing outside, one density.
        XCTAssertEqual(try number(7, "/layout/texelsPerMeter"), 300, accuracy: 0.01)
        XCTAssertEqual(try number(7, "/layout/densitySpread"), 1, accuracy: 1e-4)
        XCTAssertEqual(try number(7, "/layout/coverage"), 0.485, accuracy: 0.001)
        XCTAssertEqual(try number(7, "/layout/overlap"), 0)
        XCTAssertEqual(try results[7].at("/layout/outside"), .integer(0))
        XCTAssertEqual(try results[7].at("/listed"), .integer(0))

        // The beveled and decimated cross-seam box: 1 island kept through both edits.
        XCTAssertEqual(try results[9].at("/layout/islands"), .integer(1))
        XCTAssertEqual(try results[9].at("/layout/faces"), .integer(54))
        XCTAssertEqual(try results[9].at("/layout/seams"), .integer(11))
        XCTAssertEqual(try results[9].at("/layout/flipped"), .integer(0))
        XCTAssertEqual(try number(9, "/layout/stretch"), 1.0114, accuracy: 0.001)
        XCTAssertEqual(try number(9, "/layout/coverage"), 0.3777, accuracy: 0.002)
    }

    func testModelAssetsAskForAShapeFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        XCTAssertTrue(session.game.register(mesh: Mesh.cube(), as: "rock"))
        for line in [#"{"op":"uvLayout","name":"rock"}"#,
                     #"{"op":"shapeEdits","name":"rock","action":"append","edits":[{"kind":"uvUnwrap"}]}"#] {
            let response = try session.execute(Data(line.utf8))
            XCTAssertFalse(response.ok)
            let message = String(decoding: response.response, as: UTF8.self)
            XCTAssertTrue(message.contains(#"\"kind\":\"mesh\",\"source\":\"rock\""#), message)
        }
    }
}
