import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

final class SculptDynamicCommandTests: XCTestCase {
    private func run(_ session: AgentSession, _ op: [String: Any], file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let data = try JSONSerialization.data(withJSONObject: op)
        let res = try session.execute(data)
        XCTAssertTrue(res.ok, String(decoding: res.response, as: UTF8.self), file: file, line: line)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: res.response).at("/result"), file: file, line: line)
    }

    func testCommandsAndUndo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)

        _ = try run(session, ["op": "sculptCreate", "name": "ball", "mesh": "cube", "subdivide": 3])
        // Enable dynamic topology and verify quad split count.
        let entered = try run(session, ["op": "sculptDynamicTopology", "name": "ball", "enabled": true, "symmetry": ["mirror": ["x"]]])
        XCTAssertEqual(try entered.at("/dynamicTopology"), .bool(true))
        XCTAssertGreaterThan(try XCTUnwrap(entered.at("/quadsSplit")?.number), 0)

        // Strokes with top-level and per-stroke detail.
        let stroked = try run(session, [
            "op": "sculptStrokes", "name": "ball",
            "symmetry": ["mirror": ["x"]],
            "detail": ["sizing": "constant", "size": 0.05, "mode": "both"],
            "strokes": [
                ["brush": "draw", "stroke": ["radius": 0.25, "strength": 0.7],
                 "path": ["points": [[0.15, 0.35, 0.3], [0.25, 0.2, 0.35]]]],
                ["brush": "simplify", "stroke": ["radius": 0.25, "strength": 0.8],
                 "detail": ["sizing": "relative", "size": 0.25, "mode": "refine"],
                 "path": ["points": [[0, 0.4, 0.25]]]],
            ],
        ])
        XCTAssertEqual(try stroked.at("/dynamicTopology"), .bool(true))
        XCTAssertGreaterThan(try XCTUnwrap(stroked.at("/faces")?.number), try XCTUnwrap(entered.at("/faces")?.number))

        // Invalid detail rejected cleanly with sculpt unchanged.
        let facesBefore = try XCTUnwrap(stroked.at("/faces")?.number)
        let bad = try session.execute(JSONSerialization.data(withJSONObject: [
            "op": "sculptStrokes", "name": "ball",
            "detail": ["sizing": "constant", "size": -0.1],
            "strokes": [["brush": "draw", "stroke": ["radius": 0.2], "path": ["points": [[0, 0.5, 0]]]]],
        ]))
        XCTAssertFalse(bad.ok)

        // detailFlood (previewOnly then real).
        let dry = try run(session, ["op": "sculptDetailFlood", "name": "ball", "size": 0.04, "mode": "refine", "passes": 2, "previewOnly": true])
        XCTAssertEqual(try dry.at("/previewOnly"), .bool(true))
        let info = try run(session, ["op": "sculptInfo", "name": "ball"])
        XCTAssertEqual(try XCTUnwrap(info.at("/faces")?.number), facesBefore)
        XCTAssertEqual(try info.at("/dynamicTopology"), .bool(true))

        let flooded = try run(session, ["op": "sculptDetailFlood", "name": "ball", "size": 0.04, "mode": "refine", "passes": 2])
        XCTAssertGreaterThan(try XCTUnwrap(flooded.at("/faces")?.number), facesBefore)

        // Box trim flat base.
        let trimmed = try run(session, ["op": "sculptTrim", "name": "ball", "box": [[0, 0.72], [1, 1]], "view": "front", "orthographic": true, "detail": 0.05])
        XCTAssertGreaterThan(try XCTUnwrap(trimmed.at("/low/1")?.number), try XCTUnwrap(flooded.at("/low/1")?.number))

        // Undo back to entry.
        _ = try run(session, ["op": "sculptUndo", "name": "ball", "count": 2])
        let afterUndo = try run(session, ["op": "sculptInfo", "name": "ball"])
        XCTAssertEqual(try XCTUnwrap(afterUndo.at("/faces")?.number), facesBefore)

        // Disable dynamic topology compacts back.
        let exited = try run(session, ["op": "sculptDynamicTopology", "name": "ball", "enabled": false])
        XCTAssertEqual(try exited.at("/dynamicTopology"), .bool(false))
    }

    /// Runs every JSONL block of the "## Dynamic topology" section of Docs/Sculpting.md.
    func testDynamicTopologyDocExampleRuns() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repo.appendingPathComponent("Docs/Sculpting.md"), encoding: .utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        var inSection = false, inBlock = false, ran = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") { inSection = line == "## Dynamic topology"; continue }
            guard inSection else { continue }
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let res = try session.execute(Data(trimmed.utf8))
            XCTAssertTrue(res.ok, String(decoding: res.response, as: UTF8.self))
            ran += 1
        }
        XCTAssertGreaterThanOrEqual(ran, 4, "Docs/Sculpting.md ## Dynamic topology should contain a runnable jsonl example")
    }

    /// Renders clay and wireframe images of a horned snout sculpt with trimmed flat base when `MERIDIAN_SCULPT_PICTURES` is set.
    func testRenderHornedCreaturePictures() throws {
        guard let folder = ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_PICTURES"] else {
            throw XCTSkip("Set MERIDIAN_SCULPT_PICTURES to write inspection PNGs")
        }
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let session = try AgentSession(workspace: dir)

        _ = try run(session, ["op": "sculptCreate", "name": "beast", "form": ["kind": "sphere", "radius": 0.12], "resolution": 32])
        _ = try run(session, ["op": "sculptDynamicTopology", "name": "beast", "enabled": true, "symmetry": ["mirror": ["x"]]])
        // Pull two long curved horns symmetrically, a snout forward, and add brow/cheek ridges.
        _ = try run(session, [
            "op": "sculptStrokes", "name": "beast",
            "symmetry": ["mirror": ["x"]],
            "detail": ["sizing": "constant", "size": 0.0045, "mode": "both"],
            "strokes": [
                // Curved horn (left + mirrored right) — chunky solid taper with smooth tip
                ["brush": "snakeHook", "stroke": ["radius": 0.044, "strength": 0.95, "spacing": 0.12], "pinch": 0.05,
                 "path": ["points": [
                     [0.052, 0.095, 0.015],
                     [0.088, 0.148, -0.012],
                     [0.122, 0.198, -0.036],
                     [0.136, 0.242, -0.022],
                     [0.124, 0.275, 0.012],
                 ], "curved": true]],
                // Snout pulled straight forward along +z (centered on mirror plane)
                ["brush": "snakeHook", "stroke": ["radius": 0.052, "strength": 0.9, "spacing": 0.12], "pinch": 0.03,
                 "path": ["points": [
                     [0, -0.005, 0.115],
                     [0, -0.012, 0.165],
                     [0, -0.018, 0.212],
                 ]]],
                // Brow ridges above eyes
                ["brush": "draw", "stroke": ["radius": 0.018, "strength": 0.75],
                 "path": ["points": [
                     [0.015, 0.055, 0.105],
                     [0.048, 0.062, 0.088],
                     [0.075, 0.048, 0.068],
                 ], "curved": true]],
                // Nose bridge ridge
                ["brush": "drawSharp", "stroke": ["radius": 0.014, "strength": 0.65],
                 "path": ["points": [
                     [0, 0.05, 0.108],
                     [0, 0.028, 0.145],
                     [0, 0.012, 0.19],
                 ]]],
                // Cheek crest
                ["brush": "crease", "invert": true, "stroke": ["radius": 0.016, "strength": 0.7],
                 "path": ["points": [
                     [0.042, 0.005, 0.115],
                     [0.072, -0.01, 0.085],
                     [0.092, -0.015, 0.04],
                 ], "curved": true]],
            ],
        ])
        // Smooth lightly over horn roots so they blend organically.
        _ = try run(session, [
            "op": "sculptStrokes", "name": "beast",
            "symmetry": ["mirror": ["x"]],
            "strokes": [
                ["brush": "smooth", "stroke": ["radius": 0.028, "strength": 0.35],
                 "path": ["points": [[0.055, 0.095, 0.015], [0.075, 0.125, -0.002]]]],
            ],
        ])
        // Trim a clean flat base with orthographic front box trim and tessellated cap.
        let trimRes = try run(session, [
            "op": "sculptTrim", "name": "beast",
            "box": [[0, 0.80], [1, 1]], "view": "front", "orthographic": true, "detail": 0.006,
        ])
        print("BEAST trimmed:", try trimRes.at("/vertices") ?? .null, "verts,", try trimRes.at("/faces") ?? .null, "faces")

        // Render four-view clay sheet, three-quarter wireframe, horn-tip wireframe closeup, horn-root wireframe closeup, and trimmed base.
        _ = try run(session, ["op": "sculptInfo", "name": "beast", "preview": [
            "views": ["front", "right", "threeQuarter", "top"], "width": 1024, "height": 1024,
            "shading": "clay", "cavity": 0.9, "png": "beast-clay.png",
        ]])
        _ = try run(session, ["op": "sculptInfo", "name": "beast", "preview": [
            "yaw": 0.65, "pitch": -0.22, "zoom": 0.92, "width": 960, "height": 960,
            "shading": "clay", "cavity": 0.7, "wireframe": true, "png": "beast-wire.png",
        ]])
        _ = try run(session, ["op": "sculptInfo", "name": "beast", "preview": [
            "yaw": 0.35, "pitch": -0.15, "target": [0.124, 0.245, 0.00], "zoom": 3.8, "width": 800, "height": 800,
            "shading": "clay", "cavity": 0.6, "wireframe": true, "png": "beast-horn-tip.png",
        ]])
        _ = try run(session, ["op": "sculptInfo", "name": "beast", "preview": [
            "yaw": 0.5, "pitch": -0.2, "target": [0.06, 0.11, 0.01], "zoom": 4.0, "width": 800, "height": 800,
            "shading": "clay", "cavity": 0.6, "wireframe": true, "png": "beast-horn-root.png",
        ]])
        _ = try run(session, ["op": "sculptInfo", "name": "beast", "preview": [
            "yaw": 0.45, "pitch": 0.85, "zoom": 1.0, "width": 800, "height": 800,
            "shading": "clay", "cavity": 0.6, "wireframe": true, "png": "beast-base.png",
        ]])
        // Print info summary (closedness, symmetry).
        let info = try run(session, ["op": "sculptInfo", "name": "beast"])
        print("BEAST closed:", try info.at("/closed") ?? .null, "symX:", try info.at("/symmetry/x/symmetric") ?? .null)
    }
}
