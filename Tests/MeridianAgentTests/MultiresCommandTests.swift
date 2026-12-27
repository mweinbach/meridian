import Foundation
import XCTest
@testable import Meridian
@testable import MeridianAgent

final class MultiresCommandTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-mr-agent-\(UUID().uuidString)", isDirectory: true)
    private var session: AgentSession!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        session = try AgentSession(workspace: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func send(_ json: String, ok: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(json.utf8))
        XCTAssertEqual(response.ok, ok, String(decoding: response.response, as: UTF8.self), file: file, line: line)
        let decoded = try JSONDecoder().decode(JSON.self, from: response.response)
        return try XCTUnwrap(decoded.at(ok ? "/result" : "/error"), file: file, line: line)
    }

    private func number(_ value: JSON, _ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        try XCTUnwrap(value.at(path)?.number, path, file: file, line: line)
    }

    func testTopologyConversionReopensFullHierarchyAndVisibility() throws {
        try send(#"{"op":"shape","name":"cage","kind":"box","edits":[{"kind":"unwrap"}]}"#)
        try send(#"{"op":"multiresCreate","name":"clay","shape":"cage","levels":2}"#)
        try send(#"{"op":"sculptMask","name":"clay","level":2,"mask":{"kind":"select","selector":{"kind":"normal","direction":[0,1,0],"angle":0.9}}}"#)
        try send(#"{"op":"sculptGroups","name":"clay","groups":{"kind":"mask","group":9}}"#)
        try send(#"{"op":"sculptGroups","name":"clay","hide":[9],"previewOnly":true}"#)
        XCTAssertTrue(session.game.sculptNotes("clay").hiddenGroups.isEmpty)
        try send(#"{"op":"sculptGroups","name":"clay","hide":[9]}"#)
        try send(#"{"op":"sculptFilter","name":"clay","level":1,"filter":{"kind":"inflate","distance":0.01}}"#)
        let original = try XCTUnwrap(session.game.multires("clay"))
        XCTAssertEqual(original.activeLevel, 1)
        XCTAssertEqual(original.maskLevel, 2)
        let fine = try original.sculpt(at: 2)
        XCTAssertTrue(fine.masks.contains { $0 > 0 })
        XCTAssertTrue(fine.faceGroups.contains(9))

        // Building on a temporary value cannot leak a conversion, even after a successful preview.
        try send(#"{"op":"sculptDynamicTopology","name":"clay","enabled":true,"topologyCheckpoint":"levels","previewOnly":true}"#)
        try send(#"{"op":"sculptRemesh","name":"clay","size":-1,"topologyCheckpoint":"levels"}"#, ok: false)
        XCTAssertTrue(session.game.sculptCheckpointNames("clay").isEmpty)
        XCTAssertEqual(session.game.multires("clay")?.key, original.key)
        try send(#"{"op":"sculptDynamicTopology","name":"clay","enabled":true,"topologyCheckpoint":"levels"}"#)
        XCTAssertNil(session.game.multires("clay"))
        XCTAssertTrue(try XCTUnwrap(session.game.sculpt("clay")).isDynamicTopology)
        try send(#"{"op":"sculptUndo","name":"clay"}"#)
        XCTAssertEqual(session.game.multires("clay")?.key, original.key)
        try send(#"{"op":"sculptRedo","name":"clay"}"#)
        XCTAssertNil(session.game.multires("clay"))
        try send(#"{"op":"sculptDynamicTopology","name":"clay","enabled":false}"#)
        let live = try XCTUnwrap(session.game.sculpt("clay")).key
        _ = try session.game.writeSculpts(assetRoot: root)
        let bytes = try session.game.save()
        session = try AgentSession(workspace: root)
        try session.game.load(bytes, assetRoot: root)
        let info = try send(#"{"op":"sculptInfo","name":"clay"}"#)
        XCTAssertEqual(try info.at("/hiddenGroups"), .array([.integer(9)]))
        XCTAssertEqual(try number(info, "/checkpoints/levels"), -1)
        try send(#"{"op":"sculptRestore","name":"clay","checkpoint":"levels","previewOnly":true}"#)
        XCTAssertNil(session.game.multires("clay"))
        try send(#"{"op":"sculptUndo","name":"clay","to":"levels"}"#)
        XCTAssertEqual(session.game.multires("clay")?.key, original.key)
        XCTAssertEqual(try session.game.multires("clay")?.sculpt(at: 2).masks, fine.masks)
        try send(#"{"op":"sculptUndo","name":"clay"}"#)
        XCTAssertNil(session.game.multires("clay"))
        XCTAssertEqual(session.game.sculpt("clay")?.key, live)
        try send(#"{"op":"sculptRedo","name":"clay"}"#)
        XCTAssertEqual(session.game.multires("clay")?.key, original.key)
        try send(#"{"op":"sculptForm","name":"clay","topologyCheckpoint":"levels","form":{"kind":"sphere","radius":0.2}}"#, ok: false)
        XCTAssertEqual(session.game.multires("clay")?.key, original.key)
    }

    func testMultiresRecoveryPreviewUndoAndLegacyCheckpointAfterReopen() throws {
        try send(#"{"op":"shape","name":"retopo","kind":"box"}"#)
        try send(#"{"op":"multiresCreate","name":"clay","shape":"retopo","levels":2}"#)
        try send(#"{"op":"multiresLevel","name":"clay","level":1}"#)
        let saved = try XCTUnwrap(session.game.multires("clay")).key
        try send(#"{"op":"sculptDynamicTopology","name":"clay","enabled":true,"topologyCheckpoint":"before"}"#)
        try send(#"{"op":"multiresRecover","name":"clay","checkpoint":"before"}"#, ok: false)
        try send(#"{"op":"sculptDynamicTopology","name":"clay","enabled":false}"#)
        try send(#"{"op":"sculptCheckpoint","name":"clay","checkpoint":"plain"}"#)
        _ = try session.game.writeSculpts(assetRoot: root)
        let converted = try session.game.save()
        session = try AgentSession(workspace: root)
        try session.game.load(converted, assetRoot: root)
        let edited = try XCTUnwrap(session.game.sculpt("clay")).key
        try send(#"{"op":"multiresRecover","name":"clay","checkpoint":"plain"}"#, ok: false)
        try send(#"{"op":"multiresRecover","name":"clay","checkpoint":"before","levels":0}"#, ok: false)
        try send(#"{"op":"multiresRecover","name":"clay","checkpoint":"before","shape":"missing"}"#, ok: false)
        let trial = try send(#"{"op":"multiresRecover","name":"clay","checkpoint":"before","shape":"retopo","levels":2,"maxDistance":0.4,"previewOnly":true}"#)
        XCTAssertEqual(try trial.at("/previewOnly"), .bool(true))
        XCTAssertEqual(try number(trial, "/recovery/sourceLevel"), 2)
        XCTAssertGreaterThan(try number(trial, "/recovery/projected"), 0)
        XCTAssertNotNil(try trial.at("/recovery/sourceMaxError"))
        XCTAssertNil(session.game.multires("clay"))
        XCTAssertEqual(session.game.sculpt("clay")?.key, edited)
        let applied = try send(#"{"op":"multiresRecover","name":"clay","checkpoint":"before","shape":"retopo","levels":2,"maxDistance":0.4}"#)
        XCTAssertEqual(try applied.at("/recovery"), try trial.at("/recovery"))
        XCTAssertEqual(try number(applied, "/undoable"), 1)
        let key = try XCTUnwrap(session.game.multires("clay")).key
        try send(#"{"op":"sculptUndo","name":"clay"}"#)
        XCTAssertEqual(session.game.sculpt("clay")?.key, edited)
        XCTAssertNil(session.game.multires("clay"))
        try send(#"{"op":"sculptRedo","name":"clay"}"#)
        XCTAssertEqual(session.game.multires("clay")?.key, key)
        _ = try session.game.writeSculpts(assetRoot: root)
        let rebuilt = try session.game.save()
        session = try AgentSession(workspace: root)
        try session.game.load(rebuilt, assetRoot: root)
        XCTAssertEqual(session.game.multires("clay")?.key, key)
        XCTAssertEqual(session.game.sculptCheckpointNames("clay"), ["before", "plain"])
        try send(#"{"op":"sculptRestore","name":"clay","checkpoint":"before"}"#)
        XCTAssertEqual(session.game.multires("clay")?.key, saved)
        XCTAssertEqual(session.game.multires("clay")?.activeLevel, 1)
    }

    func testTopologyCommandsAtDifferentActiveLevels() throws {
        try send(#"{"op":"shape","name":"cage","kind":"box","edits":[{"kind":"unwrap"}]}"#)
        try send(#"{"op":"multiresCreate","name":"clay","shape":"cage","levels":2}"#)
        try send(#"{"op":"multiresLevel","name":"clay","level":0}"#)
        let coarse = session.game.multires("clay")?.key
        try send(#"{"op":"sculptRemesh","name":"clay","topologyCheckpoint":"base","size":0.15}"#)
        XCTAssertNil(session.game.multires("clay"))
        try send(#"{"op":"sculptRestore","name":"clay","checkpoint":"base"}"#)
        XCTAssertEqual(session.game.multires("clay")?.key, coarse)
        try send(#"{"op":"multiresLevel","name":"clay","level":2}"#)
        let high = session.game.multires("clay")?.key
        try send(#"{"op":"sculptForm","name":"clay","topologyCheckpoint":"form","size":0.09,"form":{"kind":"sphere","radius":0.3,"position":[0.4,0,0]}}"#)
        XCTAssertNil(session.game.multires("clay"))
        try send(#"{"op":"sculptUndo","name":"clay"}"#)
        XCTAssertEqual(session.game.multires("clay")?.key, high)
        try send(#"{"op":"sculptTrim","name":"clay","topologyCheckpoint":"trim","box":[[0,0.7],[1,1]],"view":"front","orthographic":true}"#)
        XCTAssertNil(session.game.multires("clay"))
        try send(#"{"op":"sculptUndo","name":"clay"}"#)
        XCTAssertEqual(session.game.multires("clay")?.key, high)
    }

    func testLifecycleLevelStrokesUndoAndRefusals() throws {
        try send(#"{"op":"shape","name":"cage","kind":"box","edits":[{"kind":"unwrap"}]}"#)

        // previewOnly creates nothing.
        let dry = try send(#"{"op":"multiresCreate","name":"clay","shape":"cage","levels":2,"previewOnly":true}"#)
        XCTAssertEqual(try dry.at("/previewOnly"), .bool(true))
        XCTAssertEqual(try number(dry, "/vertices"), 98)
        XCTAssertNil(session.game.multires("clay"))

        let created = try send(#"{"op":"multiresCreate","name":"clay","shape":"cage","levels":2}"#)
        XCTAssertEqual(try number(created, "/level"), 2)
        XCTAssertEqual(try number(created, "/maxLevel"), 2)
        XCTAssertEqual(try number(created, "/vertices"), 98)

        // Stroke addressing level 2.
        let stroked = try send(#"{"op":"sculptStrokes","name":"clay","level":2,"strokes":[{"brush":"draw","stroke":{"radius":0.3,"strength":0.8},"path":{"points":[[0,0.5,0]]}}]}"#)
        XCTAssertEqual(try number(stroked, "/level"), 2)
        XCTAssertGreaterThan(try number(stroked, "/strokes/0/moved"), 0)

        // Step down to 0, then back up to 2 via undo/redo.
        let down = try send(#"{"op":"multiresLevel","name":"clay","level":0}"#)
        XCTAssertEqual(try number(down, "/level"), 0)
        XCTAssertEqual(try number(down, "/vertices"), 8)
        let undone = try send(#"{"op":"sculptUndo","name":"clay"}"#)
        XCTAssertEqual(try number(undone, "/level"), 2)
        let redone = try send(#"{"op":"sculptRedo","name":"clay"}"#)
        XCTAssertEqual(try number(redone, "/level"), 0)
        try send(#"{"op":"multiresLevel","name":"clay","level":2}"#)

        // Subdivide, apply base, delete lower, delete higher.
        let sub = try send(#"{"op":"multiresSubdivide","name":"clay"}"#)
        XCTAssertEqual(try number(sub, "/maxLevel"), 3)
        XCTAssertEqual(try number(sub, "/vertices"), 386)
        try send(#"{"op":"multiresApplyBase","name":"clay"}"#)
        try send(#"{"op":"multiresLevel","name":"clay","level":1}"#)
        let lower = try send(#"{"op":"multiresDeleteLower","name":"clay"}"#)
        XCTAssertEqual(try number(lower, "/level"), 0)
        XCTAssertEqual(try number(lower, "/maxLevel"), 2)
        let higher = try send(#"{"op":"multiresDeleteHigher","name":"clay"}"#)
        XCTAssertEqual(try number(higher, "/maxLevel"), 0)

        // Unsubdivide back to 6 quads.
        let unsub = try send(#"{"op":"multiresUnsubdivide","name":"clay"}"#)
        XCTAssertEqual(try number(unsub, "/maxLevel"), 1)
        XCTAssertEqual(try number(unsub, "/level"), 1)
        XCTAssertEqual(session.game.multires("clay")?.cage.faceCount, 6)

        // Info reports level and maxLevel.
        let info = try send(#"{"op":"sculptInfo","name":"clay"}"#)
        XCTAssertEqual(try number(info, "/level"), 1)
        XCTAssertEqual(try number(info, "/maxLevel"), 1)

        // Refusals: sculptRemesh, sculptForm on multires; level on plain sculpt.
        try send(#"{"op":"sculptRemesh","name":"clay","subdivide":1}"#, ok: false)
        try send(#"{"op":"sculptForm","name":"clay","form":{"kind":"sphere","radius":0.2}}"#, ok: false)
        try send(#"{"op":"sculptCreate","name":"plain","mesh":"cube","subdivide":1}"#)
        try send(#"{"op":"sculptStrokes","name":"plain","level":0,"strokes":[{"brush":"draw","stroke":{"radius":0.3},"path":{"points":[[0,0.5,0]]}}]}"#, ok: false)
        try send(#"{"op":"multiresLevel","name":"plain","level":0}"#, ok: false)
        try send(#"{"op":"multiresLevel","name":"clay","level":5}"#, ok: false)
    }

    func testReprojectBakeExportAndDraftStaging() throws {
        try send(#"{"op":"shape","name":"cage","kind":"box","edits":[{"kind":"unwrap"}]}"#)
        try send(#"{"op":"sculptCreate","name":"target","shape":"cage","subdivide":3}"#)
        try send(#"{"op":"sculptFilter","name":"target","filter":{"kind":"inflate","distance":0.1}}"#)

        let created = try send(#"{"op":"multiresCreate","name":"hero","shape":"cage","levels":3,"source":"target","includeBase":true}"#)
        XCTAssertEqual(try number(created, "/maxLevel"), 3)
        XCTAssertLessThan(try number(created, "/reproject/meanError"), 0.005)

        // Reproject standalone command.
        try send(#"{"op":"multiresReproject","name":"hero","source":"target","normalAngle":85}"#)

        // Export as shape and as OBJ mesh.
        let expShape = try send(#"{"op":"multiresExport","name":"hero","as":"heroShape","level":1,"kind":"shape"}"#)
        XCTAssertEqual(try number(expShape, "/vertices"), 26)
        XCTAssertNotNil(session.game.shapes["heroShape"])
        let expMesh = try send(#"{"op":"multiresExport","name":"hero","as":"heroMesh","level":2,"kind":"mesh"}"#)
        XCTAssertEqual(try number(expMesh, "/vertices"), 98)
        XCTAssertNotNil(session.game.mesh("heroMesh"))

        // Bake normal and height from level 3 to level 0.
        let baked = try send(#"{"op":"multiresBake","name":"hero","as":"heroMaps","from":3,"to":0,"size":128,"samples":1}"#)
        XCTAssertGreaterThan(try number(baked, "/report/coverage"), 0.5)
        XCTAssertNotNil(session.game.meridianAssets["heroMaps/normal"])
        XCTAssertNotNil(session.game.meridianAssets["heroMaps/height"])

        // Create from unsubdivide directly.
        let u = try send(#"{"op":"multiresCreate","name":"fromDense","sculpt":"target","unsubdivide":2}"#)
        XCTAssertEqual(try number(u, "/maxLevel"), 2)
        XCTAssertEqual(session.game.multires("fromDense")?.cage.faceCount, 24)

        // Draft staging writes MRDNMRES bytes and skips unchanged.
        let draft = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-mr-draft-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: draft) }
        try session.stageSculpts(in: draft, project: root)
        let heroAsset = try XCTUnwrap(session.game.meridianAssets["hero"])
        let staged = try SceneAsset.resolve(heroAsset.path, root: draft)
        let bytes = try Data(contentsOf: staged)
        XCTAssertTrue(MultiresSculpt.isMultiresFile(bytes))
        XCTAssertEqual(MultiresSculpt.fileKey(bytes), session.game.multires("hero")?.key)
    }
}

/// Runs every `jsonl` line in Docs/Multires.md and verifies the counts claimed in prose.
final class MultiresDocTests: XCTestCase {
    func testWorkedExampleRunsAsDocumented() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repository.appendingPathComponent("Docs/Multires.md"), encoding: .utf8)
        XCTAssertFalse(text.contains("\u{2014}"), "Docs/Multires.md must not contain em dashes")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-mr-doc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)

        var results: [JSON] = []
        var inBlock = false, inSection = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") { inSection = line == "## A worked example"; continue }
            if line.hasPrefix("```") { inBlock = line == "```jsonl"; continue }
            guard inBlock, inSection, !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let response = try session.execute(Data(line.utf8))
            XCTAssertTrue(response.ok, "Failed line: \(line)\n\(String(decoding: response.response, as: UTF8.self))")
            results.append(try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result")))
        }
        XCTAssertEqual(results.count, 13)
        func num(_ i: Int, _ path: String) throws -> Double { try XCTUnwrap(results[i].at(path)?.number, "\(i) \(path)") }
        // 1: multiresCreate levels 3 -> 386 vertices, 384 faces.
        XCTAssertEqual(try num(1, "/vertices"), 386)
        XCTAssertEqual(try num(1, "/faces"), 384)
        // 3: multiresLevel 1 -> 26 vertices, 24 faces.
        XCTAssertEqual(try num(3, "/vertices"), 26)
        XCTAssertEqual(try num(3, "/faces"), 24)
        // 6: multiresSubdivide -> level 4, 1538 vertices, 1536 faces.
        XCTAssertEqual(try num(6, "/level"), 4)
        XCTAssertEqual(try num(6, "/vertices"), 1538)
        XCTAssertEqual(try num(6, "/faces"), 1536)
        // 8: multiresInfo -> 5 level entries (0...4).
        if case .array(let levels)? = try results[8].at("/levels") { XCTAssertEqual(levels.count, 5) }
        else { XCTFail("expected levels array") }
        // 9: display shape viewport level 1 vs render level 4 (default camera looks away from origin, so inspect allDraws).
        let beforeCount = session.game.scene(indirect: false, forRender: false).allDraws.count
        let d = Entity(id: "multiresDisplay", mesh: "display", position: .zero)
        try session.game.upsert(d)
        XCTAssertEqual(try XCTUnwrap(session.game.draws(for: d, forRender: false).first).mesh.indices.count / 3, 48)
        XCTAssertEqual(try XCTUnwrap(session.game.draws(for: d, forRender: true).first).mesh.indices.count / 3, 3072)
        let renderScene = session.game.scene(indirect: false, forRender: true)
        XCTAssertEqual(renderScene.allDraws.count, beforeCount + 1)
        XCTAssertTrue(renderScene.allDraws.contains { $0.mesh.indices.count / 3 == 3072 })
        // 10: multiresBake produced normal and height.
        XCTAssertNotNil(session.game.meridianAssets["clayMaps/normal"])
        XCTAssertNotNil(session.game.meridianAssets["clayMaps/height"])
        // 11: multiresExport -> clayLow shape.
        XCTAssertEqual(try num(11, "/vertices"), 26)
        // 12: sculptUndo.
        XCTAssertEqual(try num(12, "/undone"), 1)
    }
}
