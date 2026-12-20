import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of the "Sculpting through the agent" section of Docs/Sculpting.md and checks what the prose claims.
final class SculptAgentDocTests: XCTestCase {
    func testWorkedExampleRunsAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Sculpting.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var r: [JSON] = [], inBlock = false, inSection = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") { inSection = line == "## Sculpting through the agent"; continue }
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock, inSection else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            let result = try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result"))
            r.append(result)
        }
        XCTAssertEqual(r.count, 12)
        func number(_ i: Int, _ path: String) throws -> Double { try XCTUnwrap(r[i].at(path)?.number, "\(i) \(path)") }
        // Body, then the head as a form in a group of its own.
        XCTAssertEqual(try number(1, "/faces"), 11856)
        XCTAssertEqual(try number(2, "/faces"), 15992)
        XCTAssertEqual(try number(2, "/formFaces"), 4440)
        XCTAssertEqual(try number(2, "/formGroup"), 1)
        XCTAssertEqual(try r[2].at("/preview/pictures/0/name"), .string("front"))
        // The face read from a pixel of the front picture, the belly from a ray.
        XCTAssertEqual(try number(3, "/landmarks/face/0"), 0, accuracy: 1e-4)
        XCTAssertEqual(try number(3, "/landmarks/face/1"), 0.139, accuracy: 5e-4)
        XCTAssertEqual(try number(3, "/landmarks/face/2"), 0.065, accuracy: 5e-4)
        XCTAssertEqual(try number(3, "/landmarks/belly/2"), 0.1, accuracy: 1e-3)
        // The dressing, the subdivision and the smile at three mean edges.
        XCTAssertEqual(try number(4, "/formGroup"), 2)
        XCTAssertEqual(try number(5, "/faces"), 4 * (try number(4, "/faces")))
        XCTAssertEqual(try number(6, "/strokes/0/radiusInEdges"), 3, accuracy: 0.2)
        XCTAssertNil(try r[6].at("/strokes/0/hint"))
        XCTAssertGreaterThan(try number(6, "/strokes/0/moved"), 0)
        XCTAssertGreaterThan(try number(6, "/preview/difference/inward"), 0)
        // The probe: face to belly, and the ray at the carrot's root about 3 cm in front of the face.
        XCTAssertEqual(try number(7, "/pairs/0/distance"), 0.148, accuracy: 5e-4)
        XCTAssertEqual(try number(7, "/pairs/1/distance"), 0.03, accuracy: 1e-3)
        XCTAssertEqual(try number(7, "/points/2/group"), 2)
        // Smooth, then back to the checkpoint.
        XCTAssertEqual(try number(9, "/moved"), try number(9, "/vertices"))
        XCTAssertEqual(try number(10, "/undone"), 1)
        XCTAssertEqual(try r[10].at("/high"), try r[8].at("/high"))
        // The last look.
        XCTAssertEqual(try r[11].at("/closed"), .bool(true))
        XCTAssertEqual(try r[11].at("/symmetry/x/symmetric"), .bool(true))
        XCTAssertEqual(try number(11, "/groups/2/group"), 2)
        XCTAssertNil(try r[11].at("/groups/3"))
    }

    func testAgentClothBrushAndFlattenFacetsFilter() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        @discardableResult func call(_ cmd: String) throws -> JSON {
            let r = try session.execute(Data(cmd.utf8))
            XCTAssertTrue(r.ok, String(decoding: r.response.prefix(512), as: UTF8.self))
            return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: r.response).at("/result"))
        }
        try call(#"{"op":"createProject","path":"Clay","remember":false}"#)
        try call(#"{"op":"shape","name":"ball","kind":"sphere","radius":0.5,"segments":16}"#)
        try call(#"{"op":"sculptCreate","name":"clay","form":{"kind":"sphere","radius":0.5},"resolution":24}"#)
        let stroke = try call(#"{"op":"sculptStrokes","name":"clay","strokes":[{"brush":"cloth","pinch":0.5,"stroke":{"radius":0.28,"strength":0.8,"samples":[{"position":[-0.1,0,0.49],"normal":[0,0,1]},{"position":[0.1,0,0.49],"normal":[0,0,1]}]}}]}"#)
        XCTAssertGreaterThan(try XCTUnwrap(stroke.at("/strokes/0/moved")?.number), 0)
        try call(#"{"op":"sculptFilter","name":"clay","filter":{"kind":"noise","distance":0.02,"size":0.15}}"#)
        let filt = try call(#"{"op":"sculptFilter","name":"clay","filter":{"kind":"flattenFacets","strength":1,"count":4}}"#)
        XCTAssertGreaterThan(try XCTUnwrap(filt.at("/moved")?.number), 0)
    }
}
