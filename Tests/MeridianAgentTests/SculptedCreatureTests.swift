import Foundation
import XCTest
@testable import MeridianAgent

/// Verifies `Examples/Models/SculptedCreature.jsonl`, the end-to-end sculpted
/// character proof (skin graph, sculpt, quad retopology, UVs, bake, paint,
/// skeleton, binding, pose, lit film shot and save).
final class SculptedCreatureTests: XCTestCase {
    private static let scriptURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Examples/Models/SculptedCreature.jsonl")

    private func loadLines() throws -> [(number: Int, text: String)] {
        let raw = try String(contentsOf: Self.scriptURL, encoding: .utf8)
        var result: [(Int, String)] = []
        for (i, line) in raw.components(separatedBy: "\n").enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            result.append((i + 1, line.hasSuffix("\r") ? String(line.dropLast()) : line))
        }
        return result
    }

    private func makeProjectSession() throws -> (root: URL, session: AgentSession) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let session = try AgentSession(workspace: root)
        let created = try session.execute(Data(#"{"op":"createProject","path":"Fenling"}"#.utf8))
        XCTAssertTrue(created.ok, String(decoding: created.response, as: UTF8.self))
        return (root, session)
    }

    private func number(_ value: JSON, _ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        try XCTUnwrap(try value.at(path)?.number, "missing number at \(path)", file: file, line: line)
    }

    /// Validates every command against the catalog schema and runs the sculpt
    /// block-out and detail steps through `sculptProbe`.
    func testSchemaAndSculptBlockout() throws {
        let lines = try loadLines()
        XCTAssertGreaterThanOrEqual(lines.count, 50)
        let (root, session) = try makeProjectSession()
        defer { try? FileManager.default.removeItem(at: root) }

        let decoder = JSONDecoder()
        let operations = session.catalog.operations
        for (number, line) in lines {
            let decoded = try decoder.decode(JSON.self, from: Data(line.utf8))
            guard case .object(let fields) = decoded else { return XCTFail("line \(number): not a JSON object") }
            guard case .string(let name)? = fields["op"], let operation = operations[name] else {
                return XCTFail("line \(number): unknown op")
            }
            XCTAssertNoThrow(try operation.validate(Arguments(fields: fields)), "line \(number): \(name)")
        }

        var sculptInfo: JSON?
        var ran = 0
        for (number, line) in lines {
            let response = try session.execute(Data(line.utf8))
            let text = String(decoding: response.response, as: UTF8.self)
            XCTAssertTrue(response.ok, "line \(number) failed: \(text)")
            let result = try XCTUnwrap(try decoder.decode(JSON.self, from: response.response).at("/result"))
            ran += 1
            if line.contains(#""op":"sculptInfo""#) { sculptInfo = result }
            if line.contains(#""op":"sculptProbe""#) { break }
        }
        XCTAssertGreaterThanOrEqual(ran, 18)

        let info = try XCTUnwrap(sculptInfo)
        XCTAssertEqual(try info.at("/closed"), .bool(true))
        XCTAssertEqual(try info.at("/symmetry/x/symmetric"), .bool(true))
        XCTAssertLessThan(try number(info, "/symmetry/x/largest"), 1e-4)
        XCTAssertGreaterThan(try number(info, "/faces"), 80_000)
        XCTAssertLessThan(try number(info, "/meanEdge"), 0.003)
        // Belly landmark is placed from a normalized pixel of the front contact sheet.
        XCTAssertEqual(try number(info, "/landmarks/belly/0"), 0, accuracy: 1e-3)
        XCTAssertGreaterThan(try number(info, "/landmarks/belly/1"), 0.24)
        XCTAssertLessThan(try number(info, "/landmarks/belly/1"), 0.34)
        XCTAssertGreaterThan(try number(info, "/landmarks/belly/2"), 0.08)
    }

    /// Runs the full 66-command pipeline, verifies topology, UVs, bake, binding,
    /// focus, rendered PNGs and reload round-trip. Gate with `MERIDIAN_SCULPTED_CREATURE=1`.
    func testFullPipeline() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_SCULPTED_CREATURE"] == "1",
                          "Set MERIDIAN_SCULPTED_CREATURE=1 to run the full end-to-end character pipeline.")
        let lines = try loadLines()
        let (root, session) = try makeProjectSession()
        defer { try? FileManager.default.removeItem(at: root) }

        let decoder = JSONDecoder()
        var retopoInfo: JSON?
        var uvLayout: JSON?
        var bakeReply: JSON?
        var bindReply: JSON?
        var shotReply: JSON?
        var saved = false

        for (number, raw) in lines {
            var line = raw
            #if !canImport(MetalKit)
            if line.contains(#""op":"render""#),
               var object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] {
                object["backend"] = "software"
                object["samples"] = nil
                object["bounces"] = nil
                object["denoise"] = nil
                line = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
            }
            #endif
            let response = try session.execute(Data(line.utf8))
            let text = String(decoding: response.response, as: UTF8.self)
            XCTAssertTrue(response.ok, "line \(number) failed: \(text)")
            let result = try XCTUnwrap(try decoder.decode(JSON.self, from: response.response).at("/result"))
            if line.contains(#""op":"retopologyInfo""#) { retopoInfo = result }
            else if line.contains(#""op":"uvLayout""#) { uvLayout = result }
            else if line.contains(#""op":"bakeDetail""#) { bakeReply = result }
            else if line.contains(#""op":"bind""#) { bindReply = result }
            else if line.contains(#""op":"shotReport""#) { shotReply = result }
            else if line.contains(#""op":"save""#), case .string? = try result.at("/path") { saved = true }
        }

        let retopo = try XCTUnwrap(retopoInfo)
        XCTAssertEqual(try retopo.at("/allQuads"), .bool(true))
        XCTAssertEqual(try number(retopo, "/openEdges"), 0)
        XCTAssertEqual(try number(retopo, "/flippedCount"), 0)
        XCTAssertEqual(try retopo.at("/symmetric"), .bool(true))
        XCTAssertGreaterThan(try number(retopo, "/quads"), 2_000)
        XCTAssertLessThan(try number(retopo, "/meanDistance"), 0.001)

        let uv = try XCTUnwrap(uvLayout)
        XCTAssertLessThanOrEqual(try number(uv, "/layout/islands"), 30)
        XCTAssertLessThan(try number(uv, "/layout/stretch"), 1.1)
        XCTAssertEqual(try number(uv, "/layout/overlap"), 0, accuracy: 1e-6)
        XCTAssertEqual(try number(uv, "/layout/flipped"), 0)
        XCTAssertEqual(try number(uv, "/layout/mirrored"), 0)
        XCTAssertEqual(try number(uv, "/layout/outside"), 0)
        XCTAssertGreaterThan(try number(uv, "/layout/coverage"), 0.5)

        let bake = try XCTUnwrap(bakeReply)
        XCTAssertEqual(try number(bake, "/report/overlap"), 0, accuracy: 1e-6)
        XCTAssertLessThan(try number(bake, "/report/missed"), 0.005)
        XCTAssertGreaterThan(try number(bake, "/report/coverage"), 0.5)

        let bind = try XCTUnwrap(bindReply)
        XCTAssertEqual(try number(bind, "/report/fallback"), 0)
        XCTAssertEqual(try number(bind, "/report/joints"), 20)
        guard case .array(let weightedJoints)? = try bind.at("/joints") else { return XCTFail("missing bind joints") }
        XCTAssertEqual(weightedJoints.count, 20)

        let shot = try XCTUnwrap(shotReply)
        XCTAssertEqual(try shot.at("/focus/0/subject"), .string("Fenling"))
        XCTAssertEqual(try shot.at("/focus/0/inFocus"), .bool(true))
        XCTAssertTrue(saved)

        let renders = root.appendingPathComponent("Fenling/Renders", isDirectory: true)
        for file in ["01-base-skin.png", "02-sculpt-forms.png", "03-sculpt-detail.png", "03b-head-closeup.png",
                     "04-cage-wire.png", "05-uv-layout.png", "05b-uv-check.png", "06-bake-preview.png",
                     "06b-bake-normal.png", "06c-bake-occlusion.png", "07-paint-sheet.png", "07b-paint-head.png",
                     "08-pose-sheet.png", "09-final-shot.png"] {
            let data = try Data(contentsOf: renders.appendingPathComponent(file))
            XCTAssertGreaterThan(data.count, 1_000, file)
        }

        // Reload the saved project in a fresh session and check the rigged cage stays intact.
        let reloaded = try AgentSession(workspace: root, project: "Fenling")
        let meshResp = try reloaded.execute(Data(#"{"op":"inspect","path":"/entities/Fenling/mesh"}"#.utf8))
        XCTAssertTrue(meshResp.ok)
        XCTAssertEqual(try decoder.decode(JSON.self, from: meshResp.response).at("/result"), .string("fenlingRig"))
        let cageResp = try reloaded.execute(Data(#"{"op":"retopologyInfo","name":"fenlingCage"}"#.utf8))
        XCTAssertTrue(cageResp.ok, String(decoding: cageResp.response, as: UTF8.self))
        let cageResult = try XCTUnwrap(try decoder.decode(JSON.self, from: cageResp.response).at("/result"))
        XCTAssertEqual(try cageResult.at("/allQuads"), .bool(true))
        XCTAssertEqual(try number(cageResult, "/openEdges"), 0)
        XCTAssertEqual(try cageResult.at("/symmetric"), .bool(true))
    }
}
