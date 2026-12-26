import Foundation
import XCTest
import Meridian
@testable import MeridianAgent

/// Cross-platform tests for sculpt enum decoding errors, `sculptSymmetrize`,
/// session face-group hiding/isolating, view-aimed masks, pressure curves,
/// asset `sculptForm`, `sculptExtract` negative thickness, and `retopologizeMesh` on sculpts.
final class SculptParityAgentTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let result = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(result.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func message(_ json: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        guard case .string(let text)? = try send(json, ok: false, file: file, line: line).at("/message") else { return "" }
        return text
    }

    private func number(_ value: JSON, _ pointer: String, file: StaticString = #filePath, line: UInt = #line) throws -> Float {
        Float(try XCTUnwrap(value.at(pointer)?.number, pointer, file: file, line: line))
    }

    private func key(_ name: String = "ball") throws -> String {
        var sculpt = try XCTUnwrap(session.game.sculpt(name))
        return sculpt.contentKey()
    }

    private func ball(_ name: String = "ball", subdivide: Int = 2) throws {
        try send(#"{"op":"sculptCreate","name":"\#(name)","mesh":"sphere","subdivide":\#(subdivide)}"#)
    }

    func testUnknownEnumsSayUnknownAndListAllowedValues() throws {
        try ball(subdivide: 1)
        let before = try key()
        let cases: [(String, String, [String])] = [
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"bogus","stroke":{"radius":0.2},"path":{"points":[[0,0,1]]}}]}"#,
             "brush", ["draw", "clay", "crease", "restore"]),
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.2,"falloff":"bogus"},"path":{"points":[[0,0,1]]}}]}"#,
             "falloff", ["smooth", "sphere", "linear", "constant"]),
            (#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.2},"alpha":{"texture":"x","rotation":"bogus"},"path":{"points":[[0,0,1]]}}]}"#,
             "alpha rotation", ["travel", "fixed", "random"]),
            (#"{"op":"sculptFilter","name":"ball","filter":{"kind":"bogus"}}"#,
             "filter kind", ["smooth", "volumeSmooth", "noise", "sphere"]),
            (#"{"op":"sculptMask","name":"ball","mask":{"kind":"bogus"}}"#,
             "mask kind", ["fill", "clear", "normal", "lasso"]),
            (#"{"op":"sculptMask","name":"ball","mask":{"kind":"fill","combine":"bogus"}}"#,
             "mask combine", ["replace", "add", "subtract", "multiply"]),
            (#"{"op":"sculptGroups","name":"ball","groups":{"kind":"bogus"}}"#,
             "group kind", ["parts", "shells", "flood", "set"]),
            (#"{"op":"sculptSymmetrize","name":"ball","keep":"bogus"}"#,
             "symmetrize side", ["positive", "negative"]),
        ]
        for (request, label, expected) in cases {
            let text = try message(request)
            XCTAssertFalse(text.contains("Cannot initialize"), text)
            XCTAssertTrue(text.contains("Unknown \(label) bogus"), text)
            for option in expected { XCTAssertTrue(text.contains(option), "\(label) missing \(option) in: \(text)") }
        }
        XCTAssertEqual(try key(), before, "failed requests leave the sculpt unchanged")
    }

    func testSymmetrizeMirrorsHalfAndUndoes() throws {
        // A quad box shape subdivided keeps exact mirror pairs across X.
        try send(#"{"op":"shape","name":"box","kind":"box","radius":0.5,"height":1}"#)
        try send(#"{"op":"sculptCreate","name":"ball","shape":"box","subdivide":4}"#)
        try send(#"{"op":"sculptStrokes","name":"ball","strokes":[{"brush":"draw","stroke":{"radius":0.25,"strength":1},"path":{"points":[[0.35,0,0.45],[0.4,0.1,0.4]]}}]}"#)
        let asymmetric = try key()
        let beforeInfo = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try beforeInfo.at("/symmetry/x/symmetric"), .bool(false))
        let directBefore = try XCTUnwrap(session.game.sculpt("ball"))
        // Preview only leaves it unchanged.
        try send(#"{"op":"sculptSymmetrize","name":"ball","axis":"x","keep":"positive","previewOnly":true}"#)
        XCTAssertEqual(try key(), asymmetric)
        // Applying copies +X onto -X and matches Sculpt.apply(SculptSymmetrize) byte for byte.
        try send(#"{"op":"sculptSymmetrize","name":"ball","axis":"x","keep":"positive"}"#)
        var directAfter = directBefore
        try directAfter.apply(SculptSymmetrize(axis: "x", keep: .positive))
        XCTAssertEqual(try key(), directAfter.contentKey())
        let afterInfo = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try afterInfo.at("/symmetry/x/symmetric"), .bool(true), "after symmetry: \(afterInfo)")
        let mirrored = try key()
        XCTAssertNotEqual(mirrored, asymmetric)
        // Undo restores the asymmetric surface; negative keep copies the untouched -X side onto +X.
        try send(#"{"op":"sculptUndo","name":"ball"}"#)
        XCTAssertEqual(try key(), asymmetric)
        try send(#"{"op":"sculptSymmetrize","name":"ball","axis":"x","keep":"negative"}"#)
        XCTAssertEqual(try send(#"{"op":"sculptInfo","name":"ball"}"#).at("/symmetry/x/symmetric"), .bool(true))
        XCTAssertNotEqual(try key(), mirrored)
        // Invalid axis is refused.
        XCTAssertTrue(try message(#"{"op":"sculptSymmetrize","name":"ball","axis":"w"}"#).contains("x, y, z"))
    }

    func testHiddenGroupsProtectFromEditsAndAreSaved() throws {
        try ball()
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","direction":[0,1,0],"angle":0.8}}"#)
        try send(#"{"op":"sculptGroups","name":"ball","groups":{"kind":"mask","group":1}}"#)
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"clear"}}"#)
        let before = try XCTUnwrap(session.game.sculpt("ball"))
        // Hide group 1.
        let hid = try send(#"{"op":"sculptGroups","name":"ball","hide":[1]}"#)
        XCTAssertEqual(try hid.at("/hiddenGroups"), .array([.integer(1)]))
        let info = try send(#"{"op":"sculptInfo","name":"ball"}"#)
        XCTAssertEqual(try info.at("/hiddenGroups"), .array([.integer(1)]))
        // Inflate filter skips vertices whose faces are all in group 1.
        try send(#"{"op":"sculptFilter","name":"ball","filter":{"kind":"inflate","distance":0.1}}"#)
        let after = try XCTUnwrap(session.game.sculpt("ball"))
        let top = try XCTUnwrap((0..<before.vertexCount).first { before.position($0).y > 0.99 })
        let bottom = try XCTUnwrap((0..<before.vertexCount).first { before.position($0).y < -0.99 })
        XCTAssertEqual(after.position(top), before.position(top), "hidden group is untouched by filter")
        XCTAssertLessThan(after.position(bottom).y, before.position(bottom).y - 0.05)
        // Isolate 1 hides 0; showAll clears hiddenGroups.
        let iso = try send(#"{"op":"sculptGroups","name":"ball","isolate":1}"#)
        XCTAssertEqual(try iso.at("/hiddenGroups"), .array([.integer(0)]))
        // Hiding all groups makes edits a safe no-op.
        try send(#"{"op":"sculptGroups","name":"ball","hide":[0,1]}"#)
        let allHiddenKey = try key()
        try send(#"{"op":"sculptFilter","name":"ball","filter":{"kind":"smooth"}}"#)
        XCTAssertEqual(try key(), allHiddenKey)
        // Preview still succeeds when hiding a group.
        try send(#"{"op":"sculptGroups","name":"ball","showAll":true}"#)
        try send(#"{"op":"sculptGroups","name":"ball","hide":[1],"preview":{"views":["front"],"width":128,"height":128}}"#)
        let saved = try session.game.save()
        let reopened = try session.game.fork()
        try reopened.load(saved)
        XCTAssertEqual(reopened.sculptNotes("ball").hiddenGroups, [1])
        // Missing both groups and visibility fields is refused.
        XCTAssertTrue(try message(#"{"op":"sculptGroups","name":"ball"}"#).contains("hide"))
    }

    func testMaskAcceptsPreviewForNormalAndLasso() throws {
        try ball(subdivide: 1)
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","preview":"front","angle":0.8}}"#)
        let byPreview = try key()
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"clear"}}"#)
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","direction":[0,0,1],"angle":0.8}}"#)
        XCTAssertEqual(try key(), byPreview, "normal mask with preview front matches direction [0,0,1]")
        // Lasso with preview name.
        try send(#"{"op":"sculptMask","name":"ball","mask":{"kind":"lasso","outline":[[0.3,0.3],[0.7,0.3],[0.7,0.7],[0.3,0.7]],"preview":"front","frontOnly":true}}"#)
        let coverage = try number(try send(#"{"op":"sculptInfo","name":"ball"}"#), "/maskCoverage")
        XCTAssertGreaterThan(coverage, 0.02)
        XCTAssertLessThan(coverage, 0.1)
        // Direction and preview together are refused.
        XCTAssertTrue(try message(#"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","direction":[0,0,1],"preview":"front"}}"#).contains("one of them"))
    }

    func testPressureCurveAndNegativeExtractAndAssetForm() throws {
        try ball("a", subdivide: 1)
        try ball("b", subdivide: 1)
        let raw: Float = 0.5, curve: Float = 2
        let curved = BrushSample.curvedPressure(raw, curve: curve)
        try send(#"{"op":"sculptStrokes","name":"a","strokes":[{"brush":"draw","pressureCurve":2,"stroke":{"radius":0.3,"strength":1,"pressureStrength":1},"path":{"points":[[0,0,1]],"pressure":[0.5]}}]}"#)
        try send(#"{"op":"sculptStrokes","name":"b","strokes":[{"brush":"draw","stroke":{"radius":0.3,"strength":1,"pressureStrength":1},"path":{"points":[[0,0,1]],"pressure":[\#(curved)]}}]}"#)
        XCTAssertEqual(try key("a"), try key("b"))
        XCTAssertTrue(try message(#"{"op":"sculptStrokes","name":"a","strokes":[{"brush":"draw","pressureCurve":10,"stroke":{"radius":0.2},"path":{"points":[[0,0,1]]}}]}"#).contains("0.25...4"))

        // Negative thickness extraction creates an inward closed shell.
        try send(#"{"op":"sculptMask","name":"b","mask":{"kind":"normal","direction":[0,1,0],"angle":0.6}}"#)
        let inward = try send(#"{"op":"sculptExtract","name":"b","as":"liner","thickness":-0.05,"subdivide":1}"#)
        XCTAssertGreaterThan(try number(inward, "/faces"), 0)
        XCTAssertEqual(try send(#"{"op":"sculptInfo","name":"liner"}"#).at("/closed"), .bool(true))

        // sculptForm combining an existing shape asset with pose.
        try send(#"{"op":"shape","name":"peg","kind":"box","radius":0.2,"height":0.4}"#)
        let combined = try send(#"{"op":"sculptForm","name":"b","source":"peg","position":[0,0.9,0],"yaw":0.3,"scale":[0.8,1,0.8],"size":0.06,"mode":"add"}"#)
        XCTAssertEqual(try combined.at("/rebuilt"), .bool(true))
        XCTAssertGreaterThan(try number(combined, "/high/1"), 1.05)
        XCTAssertTrue(try message(#"{"op":"sculptForm","name":"b"}"#).contains("one of them"))
        XCTAssertTrue(try message(#"{"op":"sculptForm","name":"b","source":"peg","form":{"kind":"sphere","radius":0.1}}"#).contains("one of them"))
        XCTAssertTrue(try message(#"{"op":"sculptForm","name":"b","source":"peg","resolution":16}"#).contains("form node"))
    }

    func testRetopologizeMeshOnSculptUsesSculptRetopologized() throws {
        try ball(subdivide: 1)
        let sculpt = try XCTUnwrap(session.game.sculpt("ball"))
        let expected = try sculpt.retopologized(QuadRemeshOptions(quads: 120, symmetry: "x"))
        try send(#"{"op":"retopologizeMesh","name":"cage","source":"ball","as":"shape","quads":120,"symmetry":"x"}"#)
        let actual = try session.game.shapePolygons("cage")
        XCTAssertEqual(actual.positions, expected.mesh.positions)
        XCTAssertEqual(actual.corners, expected.mesh.corners)
    }

    func testParityDocExampleRuns() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Sculpting.md"), encoding: .utf8)
        var inSection = false, inBlock = false, ran = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") { inSection = line == "## Studio and the agent"; continue }
            guard inSection else { continue }
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock else { continue }
            try send(String(line))
            ran += 1
        }
        XCTAssertEqual(ran, 11)
        XCTAssertNotNil(session.game.sculpt("puckLiner"))
        XCTAssertNotNil(session.game.shapes["puckCage"])
    }
}
