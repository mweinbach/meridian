import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Runs every JSONL block of Docs/Modifiers.md and checks what the prose claims.
final class ModifiersDocTests: XCTestCase {
    private func run(_ lines: [String], in session: AgentSession) throws -> [JSON] {
        try lines.map { line in
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, String(decoding: response.response, as: UTF8.self))
            return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result"))
        }
    }

    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testWorkedExamplesRunAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Modifiers.md"), encoding: .utf8)
        var lines: [String] = [], inBlock = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            if inBlock { lines.append(String(line)) }
        }
        let session = try AgentSession(workspace: try workspace())
        let r = try run(lines, in: session)
        XCTAssertEqual(r.count, 46)
        func number(_ i: Int, _ path: String) throws -> Double { try XCTUnwrap(r[i].at(path)?.number, "\(i) \(path)") }
        // The notch, before and after the cutter grows.
        XCTAssertEqual(try r[3].at("/topology/faces"), .integer(9))
        XCTAssertEqual(try r[3].at("/topology/vertices"), .integer(14))
        XCTAssertEqual(try number(3, "/topology/volume"), 0.875, accuracy: 1e-5)
        XCTAssertEqual(try r[3].at("/topology/sharpEdges"), try r[3].at("/topology/edges"))
        XCTAssertEqual(try number(5, "/topology/volume"), 0.578125, accuracy: 1e-5)
        XCTAssertEqual(try r[5].at("/topology/faces"), .integer(9))
        XCTAssertEqual(try r[6].at("/readBy"), .array([.string("block")]))
        XCTAssertEqual(try r[6].at("/entities"), .array([.string("Block")]))
        XCTAssertEqual(session.game.shapes["block"]?.edits?.first?.modifier.operand, "knife")
        let refused = try session.execute(Data(#"{"op":"shapeRemove","name":"knife"}"#.utf8))
        XCTAssertFalse(refused.ok)
        XCTAssertTrue(String(decoding: refused.response, as: UTF8.self).contains("Shape knife is still used by shapes block"))
        // The ring.
        XCTAssertEqual(try r[9].at("/topology/faces"), .integer(288))
        XCTAssertEqual(try r[9].at("/topology/euler"), .integer(0))
        XCTAssertEqual(try r[9].at("/topology/closed"), .bool(true))
        XCTAssertGreaterThan(try number(9, "/topology/volume"), 0)
        XCTAssertEqual(try r[10].at("/topology/triangles"), .integer(288))
        XCTAssertEqual(try r[10].at("/topology/vertices"), .integer(144))
        XCTAssertEqual(try r[10].at("/topology/shells"), .integer(1))
        XCTAssertEqual(try r[10].at("/topology/closed"), .bool(true))
        // The spokes.
        XCTAssertEqual(try r[12].at("/topology/shells"), .integer(6))
        XCTAssertEqual(try r[12].at("/topology/faces"), .integer(300))
        // The panel.
        XCTAssertEqual(try r[14].at("/topology/triangles"), .integer(60))
        XCTAssertEqual(try r[15].at("/topology/faces"), .integer(6))
        XCTAssertEqual(try r[15].at("/topology/vertices"), .integer(8))
        XCTAssertEqual(try r[16].at("/parts/0/uv/charts"), .integer(2))
        XCTAssertEqual(try number(16, "/parts/0/uv/angleDistortion"), 1, accuracy: 1e-4)
        XCTAssertEqual(try number(16, "/parts/0/uv/areaDistortion"), 1, accuracy: 1e-4)
        XCTAssertEqual(try number(16, "/parts/0/uv/overlap"), 0)
        // The skin figure.
        XCTAssertEqual(try r[18].at("/topology/faces"), .integer(142))
        XCTAssertEqual(try r[18].at("/topology/triangles"), .integer(284), "every face a quad")
        XCTAssertEqual(try r[18].at("/topology/vertices"), .integer(144))
        XCTAssertEqual(try r[18].at("/topology/euler"), .integer(2))
        XCTAssertEqual(try r[18].at("/topology/closed"), .bool(true))
        XCTAssertEqual(try number(18, "/topology/bounds/0/0"), -(try number(18, "/topology/bounds/1/0")), accuracy: 1e-6)
        XCTAssertEqual(try r[20].at("/topology/faces"), .integer(2272))
        // The head, radius 0.15 at y = 1.85, reaches y = 2.0.
        XCTAssertEqual(try number(20, "/topology/bounds/1/1"), 2.0, accuracy: 0.01)
        XCTAssertEqual(try r[21].at("/joints/0/name"), .string("chest"))
        XCTAssertEqual(try r[21].at("/joints/15/name").map { _ in true }, true)
        XCTAssertNil(try r[21].at("/joints/16/name"), "one joint per point")
        // The pebble.
        XCTAssertEqual(try r[24].at("/topology/faces"), .integer(96))
        XCTAssertEqual(try number(24, "/topology/volume"), 0.4848, accuracy: 5e-4)
        XCTAssertEqual(try number(25, "/topology/volume"), 0.4970, accuracy: 5e-4)
        XCTAssertEqual(try number(26, "/topology/volume"), 0.3185, accuracy: 5e-4)
        XCTAssertEqual(try number(26, "/topology/bounds/1/0") - (try number(26, "/topology/bounds/0/0")), 0.8, accuracy: 2e-3)
        // The plank and the fence.
        XCTAssertEqual(try r[29].at("/topology/faces"), .integer(82))
        XCTAssertEqual(try number(28, "/topology/volume"), 0.008, accuracy: 1e-6)
        XCTAssertEqual(try number(29, "/topology/volume"), 0.008, accuracy: 2e-5)
        XCTAssertEqual(try number(29, "/topology/bounds/1/0"), 0.86, accuracy: 0.01)
        XCTAssertEqual(try r[32].at("/topology/shells"), .integer(10))
        XCTAssertEqual(try number(32, "/topology/bounds/0/0"), -0.29, accuracy: 1e-5)
        XCTAssertEqual(try number(32, "/topology/bounds/1/0"), 2.04, accuracy: 1e-5)
        // The cage, the spring, the cup and the crate.
        XCTAssertEqual(try r[34].at("/topology/faces"), .integer(288))
        XCTAssertEqual(try r[34].at("/topology/euler"), .integer(-44))
        XCTAssertEqual(try r[36].at("/topology/closed"), .bool(true))
        XCTAssertEqual(try r[36].at("/topology/shells"), .integer(1))
        XCTAssertEqual(try number(36, "/topology/bounds/1/1") - (try number(36, "/topology/bounds/0/1")), 0.32, accuracy: 1e-4)
        XCTAssertEqual(try r[38].at("/topology/faces"), .integer(20))
        XCTAssertEqual(try r[38].at("/topology/boundaryEdges"), .integer(8))
        XCTAssertEqual(try r[40].at("/topology/vertices"), .integer(24))
        XCTAssertEqual(try r[41].at("/topology/vertices"), .integer(8))
        // The marked box cut by a cylinder.
        XCTAssertEqual(try r[44].at("/topology/closed"), .bool(true))
        XCTAssertEqual(try r[44].at("/topology/euler"), .integer(2))
        XCTAssertEqual(try r[44].at("/topology/creasedEdges"), .integer(2))
        XCTAssertEqual(try r[45].at("/layout/seams"), .integer(8))
        XCTAssertEqual(try r[45].at("/layout/islands"), .integer(2))
        XCTAssertEqual(try r[45].at("/layout/flipped"), .integer(0))
        XCTAssertEqual(try number(45, "/layout/overlap"), 0, accuracy: 1e-5)
        let notched = try session.game.shapePolygons("notched")
        XCTAssertEqual(notched.seams.filter { $0 }.count, 8)
        XCTAssertEqual(notched.creases.filter { abs($0 - 0.8) < 1e-5 }.count, 2)
        // The same scene saved and loaded rebuilds identical meshes.
        let saved = try session.game.save()
        let copy = Game(terrain: false)
        try copy.load(saved)
        XCTAssertEqual(try copy.save(), saved)
        for key in ["block", "ring", "spoke", "panel", "body", "smoothBody", "pebble", "plank", "fence", "cage", "spring", "cup", "crate", "notched"] {
            XCTAssertEqual(copy.mesh(key)?.vertices.map(\.position), session.game.mesh(key)?.vertices.map(\.position), key)
            XCTAssertEqual(copy.mesh(key)?.indices, session.game.mesh(key)?.indices, key)
        }
    }

    func testOperationsValidateAndExplain() throws {
        let session = try AgentSession(workspace: try workspace())
        func fails(_ line: String, _ message: String, file: StaticString = #filePath, line number: UInt = #line) throws {
            let response = try session.execute(Data(line.utf8))
            let text = String(decoding: response.response, as: UTF8.self)
            XCTAssertFalse(response.ok, text, file: file, line: number)
            XCTAssertTrue(text.contains(message), text, file: file, line: number)
        }
        _ = try run([#"{"op":"shape","name":"a","kind":"box"}"#, #"{"op":"shape","name":"b","kind":"box","edits":[{"kind":"boolean","operand":"a","offset":[0.5,0,0]}]}"#], in: session)
        try fails(#"{"op":"shape","name":"a","kind":"box","edits":[{"kind":"boolean","operand":"b"}]}"#, "a → b → a")
        try fails(#"{"op":"shape","name":"c","kind":"box","edits":[{"kind":"boolean","operand":"nothing"}]}"#, "Edit 0 (boolean): no shape, mesh or model named nothing")
        try fails(#"{"op":"shape","name":"c","kind":"box","edits":[{"kind":"boolean","operand":"a","seed":3}]}"#, "seed")
        try fails(#"{"op":"shape","name":"c","kind":"box","edits":[{"kind":"spin","count":0}]}"#, "count")
        try fails(#"{"op":"shape","name":"c","kind":"box","edits":[{"kind":"deform","mode":"bend","axis":"y"}]}"#, "sweep")
        try fails(#"{"op":"shape","name":"c","kind":"box","sourcePart":0}"#, "source part")
        try fails(#"{"op":"shapeRename","name":"a","to":"b"}"#, "already exists")
        try fails(#"{"op":"shapeRemove","name":"a"}"#, "shapes b")
        try fails(#"{"op":"shapeModifiers","kind":"melt"}"#, "Unknown edit kind melt")
        let described = try run([#"{"op":"shapeModifiers","kind":"boolean"}"#], in: session)[0]
        XCTAssertEqual(try described.at("/0/modes"), .array(MeshBooleanOperation.allCases.map { .string($0.rawValue) }))
        XCTAssertNotNil(try described.at("/0/fields/operand"))
        // seamSelect picks edges on the welded polygons and maps them to the part's own vertices.
        let unwrapped = try run([#"{"op":"unwrapMesh","name":"laid","source":"a","method":"seams","seamSelect":{"kind":"union","of":[{"kind":"box","element":"edge","low":[-1,0.49,-1],"high":[1,0.51,1]},{"kind":"box","element":"edge","low":[-1,-0.1,-1],"high":[1,0.1,1]}]}}"#], in: session)[0]
        XCTAssertEqual(try unwrapped.at("/parts/0/uv/charts"), .integer(2))
        XCTAssertEqual(try unwrapped.at("/parts/0/uv/angleDistortion")?.number ?? 0, 1, accuracy: 1e-4)
        try fails(#"{"op":"unwrapMesh","name":"bad","source":"a","seamSelect":{"kind":"all","element":"face"}}"#, "seamSelect must select edges")
        _ = try run([#"{"op":"shapeRename","name":"a","to":"z"}"#], in: session)
        XCTAssertEqual(session.game.shapes["b"]?.edits?.first?.modifier.operand, "z")
        _ = try run([#"{"op":"shapeRemove","name":"b"}"#, #"{"op":"shapeRemove","name":"z"}"#], in: session)
        XCTAssertTrue(session.game.shapes.isEmpty)
    }
}
