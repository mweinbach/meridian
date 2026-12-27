#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class MultiresStudioTests: XCTestCase {
    @MainActor func testMultiresRecoveryPreviewCancelApplyUndoAndRedo() throws {
        let (editor, _, name) = try multiresEditor()
        let original = try XCTUnwrap(editor.game.multires(name)).key
        editor.changeSculptMode(store: false) { $0.multires.topologyCheckpoint = "source" }
        XCTAssertTrue(try editor.applySculpt(name, label: "Convert", .subdivide(1)))
        let plain = try XCTUnwrap(editor.game.sculpt(name))
        let steps = editor.history.undo.count
        var options = MultiresRecoveryOptions()
        options.maxDistance = 0.5
        try editor.previewSculptRecovery(checkpoint: "source", options: options)
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertEqual(editor.game.sculpt(name)?.key, plain.key)
        XCTAssertNil(editor.game.multires(name))
        let bench = try XCTUnwrap(editor.sculptBench)
        XCTAssertNotNil(bench.preview)
        XCTAssertTrue(bench.tints.mask)
        let preview = try XCTUnwrap(bench.detailRecovery)
        XCTAssertTrue(preview.report.canApply)
        XCTAssertEqual(bench.shown.vertexCount, preview.report.projected + preview.report.missed)
        editor.endSculptPreview(apply: false)
        XCTAssertNil(bench.detailRecovery)
        XCTAssertEqual(bench.shown.key, plain.key)
        XCTAssertEqual(editor.history.undo.count, steps)
        try editor.previewSculptRecovery(checkpoint: "source", options: options)
        try editor.applySculptRecovery()
        XCTAssertNil(bench.preview)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.game.multires(name)?.key, preview.multires.key)
        editor.undo()
        XCTAssertNil(editor.game.multires(name))
        XCTAssertEqual(editor.game.sculpt(name)?.key, plain.key)
        editor.redo()
        XCTAssertEqual(editor.game.multires(name)?.key, preview.multires.key)
        editor.restoreSculptCheckpoint("source")
        XCTAssertEqual(editor.game.multires(name)?.key, original)
    }

    @MainActor private func multiresEditor(levels: Int = 2) throws -> (editor: Editor, view: ViewRays, name: String) {
        let editor = try Editor(url: nil, audioEnabled: false)
        try editor.newScene(.blank)
        editor.game.camera = Camera(position: D3(0, 0, 3), yaw: 0, pitch: 0)
        editor.create("box")
        editor.modify { $0.position = .zero }
        editor.sculptThis(subdivide: levels, multires: true)
        let mode = try XCTUnwrap(editor.sculptMode)
        return (editor, ViewRays(camera: editor.game.camera, size: V2(800, 600)), mode.name)
    }

    @MainActor func testTopologyConversionRequiresConsentAndRestoresWithUndo() throws {
        let (editor, _, name) = try multiresEditor()
        let key = try XCTUnwrap(editor.game.multires(name)).key
        let steps = editor.history.undo.count
        XCTAssertThrowsError(try editor.applySculpt(name, label: "Convert", .subdivide(1)))
        editor.changeSculptMode(store: false) { $0.multires.topologyCheckpoint = "levels" }
        editor.changeSculptMode(store: false) { $0.multires.topologyCheckpoint = nil }
        XCTAssertThrowsError(try editor.applySculpt(name, label: "Convert", .subdivide(1)))
        editor.changeSculptMode(store: false) { $0.multires.topologyCheckpoint = "levels" }
        XCTAssertThrowsError(try editor.applySculpt(name, label: "Bad", .subdivide(-1)))
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertTrue(editor.game.sculptCheckpointNames(name).isEmpty)
        XCTAssertEqual(editor.game.multires(name)?.key, key)
        XCTAssertTrue(try editor.applySculpt(name, label: "Convert", .subdivide(1)))
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertNil(editor.game.multires(name))
        XCTAssertEqual(editor.game.sculptCheckpointNames(name), ["levels"])
        editor.undo()
        XCTAssertEqual(editor.game.multires(name)?.key, key)
        editor.redo()
        XCTAssertNil(editor.game.multires(name))
        editor.restoreSculptCheckpoint("levels")
        XCTAssertEqual(editor.game.multires(name)?.key, key)
        editor.undo()
        XCTAssertNil(editor.game.multires(name))
    }

    @MainActor func testStudioTreeAndSelectorPreviewCancelAndCommit() throws {
        let (editor, _, name) = try multiresEditor()
        let original = try XCTUnwrap(editor.game.multires(name))
        let pick = try SculptRecipes.mask(#"{"kind":"normal","direction":[0,1,0],"angle":0.8}"#, combine: .replace, invert: false)
        let steps = editor.history.undo.count
        editor.previewSculpt(pick)
        XCTAssertNotNil(editor.sculptBench?.preview)
        editor.endSculptPreview(apply: false)
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertEqual(editor.game.multires(name)?.key, original.key)
        XCTAssertThrowsError(try SculptRecipes.mask(#"{"kind":"grow","of":[]}"#, combine: .replace, invert: true))
        XCTAssertTrue(try editor.applySculpt(name, label: "Selector", pick))
        let masked = try XCTUnwrap(editor.game.multires(name))
        XCTAssertTrue(try masked.sculpt().masks.contains { $0 > 0 })
        editor.setSculptHidden([9])
        editor.setSculptCheckpoint("working")
        editor.setSculptHidden([])
        editor.restoreSculptCheckpoint("working")
        XCTAssertEqual(editor.sculptMode?.hidden, [9])
        XCTAssertEqual(editor.sculptBench?.hidden, [9])
        editor.setSculptHidden([])

        editor.changeSculptMode(store: false) {
            $0.form.tree = SculptRecipes.union
            $0.form.position = V3(0.4, 0, 0)
            $0.form.scale = V3(repeating: 0.6)
            $0.form.size = 0.08
            $0.multires.topologyCheckpoint = "before form"
        }
        let count = editor.history.undo.count
        editor.applySculptForm(preview: true)
        XCTAssertNotNil(editor.sculptBench?.preview)
        editor.endSculptPreview(apply: false)
        XCTAssertEqual(editor.history.undo.count, count)
        XCTAssertEqual(editor.game.multires(name)?.key, masked.key)
        XCTAssertFalse(editor.game.sculptCheckpointNames(name).contains("before form"))
        editor.applySculptForm()
        XCTAssertNil(editor.game.multires(name))
        XCTAssertEqual(editor.history.undo.count, count + 1)
        editor.undo()
        XCTAssertEqual(editor.game.multires(name)?.key, masked.key)
        XCTAssertEqual(try editor.game.multires(name)?.sculpt().masks, try masked.sculpt().masks)
    }

    /// The mesh tool row adds a multires entry that reads a multires sculpt made from the shape,
    /// so its detail rides on the shape's stack; with no such sculpt it says how to make one.
    @MainActor func testMeshToolAddsAMultiresEntryForAMatchingSculpt() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        editor.message = nil
        editor.runMeshTool("multires")
        XCTAssertNotNil(editor.message)
        XCTAssertTrue(try session(editor).edits.isEmpty)
        editor.leaveMeshEdit()

        _ = try editor.game.createMultires("crate detail", from: .shape("crate"), levels: 1,
                                           path: "Sculpts/crate-detail.\(Sculpt.fileExtension)")
        editor.enterMeshEdit()
        editor.message = nil
        let faces = try session(editor).mesh.faceCount
        editor.runMeshTool("multires")
        XCTAssertNil(editor.message)
        let edits = try session(editor).edits
        XCTAssertEqual(edits.map(\.kind), ["multires"])
        XCTAssertEqual(edits.first?.modifier.sculpt, "crate detail")
        XCTAssertEqual(try session(editor).mesh.faceCount, faces * 4)
        XCTAssertEqual(editor.history.undo.last?.label, edits.first?.label)
        XCTAssertEqual(edits.first?.detail, "crate detail · sculpt level")
        XCTAssertEqual(edits.first?.fields.map(\.id), ["Sculpt", "Viewport level", "Render level"])
    }

    @MainActor func testSculptThisMultiresKeysAndUndoSteps() throws {
        let (editor, view, name) = try multiresEditor(levels: 2)
        XCTAssertEqual(editor.game.multires(name)?.activeLevel, 2)
        XCTAssertEqual(editor.game.multires(name)?.maxLevel, 2)

        // Page Down (121) and Shift-D (2 + shift) step down; Page Up (116) and D (2) step up.
        XCTAssertTrue(editor.sculptKey(code: 121, keys: [], repeating: false, view: view))
        XCTAssertEqual(editor.game.multires(name)?.activeLevel, 1)
        XCTAssertTrue(editor.sculptKey(code: 2, keys: [.shift], repeating: false, view: view))
        XCTAssertEqual(editor.game.multires(name)?.activeLevel, 0)
        XCTAssertTrue(editor.sculptKey(code: 116, keys: [], repeating: false, view: view))
        XCTAssertEqual(editor.game.multires(name)?.activeLevel, 1)
        XCTAssertTrue(editor.sculptKey(code: 2, keys: [], repeating: false, view: view))
        XCTAssertEqual(editor.game.multires(name)?.activeLevel, 2)

        // Ctrl-D subdivides to level 3 in one SculptStep.
        let beforeSub = editor.history.undo.count
        XCTAssertTrue(editor.sculptKey(code: 2, keys: [.control], repeating: false, view: view))
        XCTAssertEqual(editor.game.multires(name)?.maxLevel, 3)
        XCTAssertEqual(editor.history.undo.count, beforeSub + 1)

        // Undo brings back maxLevel 2; redo restores 3.
        editor.undo()
        XCTAssertEqual(editor.game.multires(name)?.maxLevel, 2)
        editor.redo()
        XCTAssertEqual(editor.game.multires(name)?.maxLevel, 3)

        // Live viewport stroke on multires commits to active level and undoes in one step.
        let stroke = SculptModeTests.PenStroke(tool: .brush(.draw),
                                               samples: SculptModeTests.arc(from: V2(380, 300), to: V2(420, 300)))
        let keyBefore = editor.game.multires(name)?.key
        let undoBefore = editor.history.undo.count
        SculptModeTests.draw(stroke, in: editor, view: view)
        XCTAssertEqual(editor.history.undo.count, undoBefore + 1)
        XCTAssertNotEqual(editor.game.multires(name)?.key, keyBefore)
        if case .sculpt(let step) = editor.history.undo.last?.change {
            XCTAssertGreaterThan(step.footprint, 128)
        } else {
            XCTFail("expected SculptStep for multires stroke")
        }
        editor.undo()
        XCTAssertEqual(editor.game.multires(name)?.key, keyBefore)
        editor.redo()
        XCTAssertNotEqual(editor.game.multires(name)?.key, keyBefore)

        // Apply base, delete lower, delete higher, unsubdivide — each one undo step.
        let u0 = editor.history.undo.count
        editor.applyMultiresBase()
        XCTAssertEqual(editor.history.undo.count, u0 + 1)
        editor.setMultiresLevel(1)
        editor.deleteMultiresLower()
        XCTAssertEqual(editor.game.multires(name)?.maxLevel, 2)
        editor.deleteMultiresHigher()
        XCTAssertEqual(editor.game.multires(name)?.maxLevel, 0)
        editor.unsubdivideMultires()
        XCTAssertEqual(editor.game.multires(name)?.maxLevel, 1)
        editor.undo()
        XCTAssertEqual(editor.game.multires(name)?.maxLevel, 0)
        editor.undo()
        XCTAssertEqual(editor.game.multires(name)?.maxLevel, 2)
    }

    @MainActor func testConvertExportAndCheckpointRestore() throws {
        let (editor, _) = try SculptModeTests.sculptEditor(levels: 1)
        let name = try XCTUnwrap(editor.sculptMode?.name)
        XCTAssertNil(editor.game.multires(name))
        editor.convertSculptToMultires(levels: 1)
        XCTAssertNotNil(editor.game.multires(name))
        XCTAssertEqual(editor.game.multires(name)?.maxLevel, 1)

        // Undo reverts back to plain sculpt via Checkpoint.
        editor.undo()
        XCTAssertNil(editor.game.multires(name))
        editor.redo()
        XCTAssertNotNil(editor.game.multires(name))

        // Export level creates a sibling object as one undo step.
        let countBefore = editor.game.entities.count
        editor.exportMultiresLevel(0)
        XCTAssertEqual(editor.game.entities.count, countBefore + 1)
        editor.undo()
        XCTAssertEqual(editor.game.entities.count, countBefore)
    }
}
#endif
