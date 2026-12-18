import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of the voxel remeshing and transfer sections of Docs/Remeshing.md and checks what the prose claims.
final class RemeshingDocTests: XCTestCase {
    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Remeshing.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        // The "Quad retopology" and "Drawing a cage by hand" sections have tests of their own.
        var r: [JSON] = [], inBlock = false, inQuads = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            if !inBlock, line.hasPrefix("## ") { inQuads = line == "## Quad retopology" || line == "## Drawing a cage by hand"; continue }
            guard inBlock, !inQuads else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            r.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(r.count, 11)
        func number(_ i: Int, _ path: String) throws -> Double { try XCTUnwrap(r[i].at(path)?.number, "\(i) \(path)") }
        // The bollard: preview, then the build it predicted.
        XCTAssertEqual(try r[2].at("/previewOnly"), .bool(true))
        XCTAssertEqual(try number(2, "/voxel"), 0.0189, accuracy: 5e-5)
        XCTAssertEqual(try r[2].at("/cells"), .array([.integer(63), .integer(87), .integer(63)]))
        XCTAssertEqual(try number(2, "/faces"), 6000)
        XCTAssertEqual(try number(2, "/vertices"), 6002)
        XCTAssertEqual(try number(2, "/polygonBytes") / 1e6, 1.36, accuracy: 0.005)
        XCTAssertEqual(try number(3, "/faces"), 6000)
        XCTAssertEqual(try r[3].at("/closed"), .bool(true))
        XCTAssertEqual(try r[3].at("/eulerCharacteristic"), .integer(2))
        XCTAssertEqual(try number(3, "/sharpEdges"), 380)
        XCTAssertEqual(try [0, 1, 2].map { try number(3, "/parts/\($0)/faces") }, [2432, 1696, 1872])
        // The awning: a shell raised to one and a half voxels.
        XCTAssertEqual(try number(6, "/voxel"), 0.03125)
        XCTAssertEqual(try number(6, "/shell"), 0.046875)
        XCTAssertEqual(try number(6, "/faces"), 6332)
        XCTAssertEqual(try r[6].at("/eulerCharacteristic"), .integer(2))
        XCTAssertEqual(try number(6, "/unfacing") / (try number(6, "/vertices")), 0.5, accuracy: 0.05)
        // Transfer onto a bare remesh.
        XCTAssertEqual(try number(7, "/faces"), 4824)
        XCTAssertEqual(try number(7, "/vertices"), 4826)
        XCTAssertEqual(try number(8, "/triangles"), 9648)
        XCTAssertEqual(try number(8, "/parts/0/vertices"), 4977)
        XCTAssertEqual(try number(8, "/unmatched"), 0)
        XCTAssertEqual(try number(8, "/unfacing"), 0)
        // The stack entry.
        XCTAssertEqual(try r[10].at("/topology/faces"), .integer(4653))
        XCTAssertEqual(try r[10].at("/topology/closed"), .bool(true))
        XCTAssertEqual(try r[10].at("/topology/euler"), .integer(2))
        XCTAssertEqual(try r[10].at("/topology/shells"), .integer(1))
        XCTAssertEqual(try number(10, "/topology/volume"), 0.14375, accuracy: 5e-6)
        XCTAssertEqual(try r[10].at("/topology/sharpEdges"), .integer(101))
    }
}
