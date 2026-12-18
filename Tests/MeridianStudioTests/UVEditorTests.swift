#if os(macOS)
import Meridian
import SwiftUI
import XCTest
@testable import MeridianStudio

final class UVEditorTests: XCTestCase {
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: UVEditorPanel.key)
        super.tearDown()
    }

    /// Edit mode on the test box, unwrapped by the panel's button.
    @MainActor private func unwrapped() throws -> (Editor, MeshEdit) {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        let mode = try session(editor)
        editor.uvUnwrap()
        XCTAssertEqual(mode.edits.map(\.kind), ["uvUnwrap"])
        return (editor, mode)
    }

    @MainActor private func centroid(_ mode: MeshEdit, _ f: Int) -> V2 {
        mode.mesh.face(f).reduce(V2.zero) { $0 + mode.mesh.uvs[$1] } / Float(mode.mesh.face(f).count)
    }

    @MainActor func testSeamToolsAndButtonsAreOneStackEntryAndOneUndoStepEach() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        let mode = try session(editor)
        editor.uvSeams("mark")
        XCTAssertEqual(editor.message, "Select edges to mark or clear as seams.")
        editor.setMeshElement(.edge)
        XCTAssertTrue(editor.meshSelect(PolySelector(kind: "sharp")))
        editor.runMeshTool("seam")
        XCTAssertEqual(mode.mesh.seams.filter { $0 }.count, 12)
        editor.meshSelectNone()
        editor.uvUnwrap()
        editor.uvPack()
        XCTAssertEqual(mode.edits.map(\.kind), ["seam", "uvUnwrap", "uvPack"])
        XCTAssertEqual(mode.edits[2].uv.rotate, "any")
        XCTAssertEqual(editor.history.undo.map(\.label).suffix(3), ["Mark seam", "Unwrap UVs", "Pack UVs equal density · turn any · margin 4"])
        let layout = try mode.mesh.uvLayout()
        XCTAssertEqual(layout.islands, 6)
        XCTAssertEqual(layout.overlap, 0)
        // The adjust panel changes the pack in place, as the same undo step.
        let steps = editor.history.undo.count
        XCTAssertTrue(try XCTUnwrap(editor.meshAdjustable).edit.fields.contains { $0.id == "Margin · texels" })
        XCTAssertTrue(editor.adjustMeshEdit { $0.modifier.margin = 32 })
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertEqual(mode.edits.last?.modifier.margin, 32)
        editor.undo()
        XCTAssertEqual(try session(editor).edits.map(\.kind), ["seam", "uvUnwrap"])
    }

    @MainActor func testClickBoxAndIslandSelectionShareTheMeshSelection() throws {
        let (editor, mode) = try unwrapped()
        editor.setMeshElement(.face)
        editor.uvPick(at: centroid(mode, 2), reach: 0.01, mode: .replace)
        XCTAssertEqual(mode.selection.indices, [2])
        editor.uvPick(at: centroid(mode, 4), reach: 0.01, mode: .extend)
        XCTAssertEqual(mode.selection.indices, [2, 4])
        editor.uvPick(at: V2(5, 5), reach: 0.01, mode: .replace)
        XCTAssertTrue(mode.selection.isEmpty, "a click on empty space clears")
        editor.uvBoxSelect(V2(-1, -1), V2(2, 2), mode: .replace)
        XCTAssertEqual(mode.selection.count, 6)
        // A selection made in the viewport is what the panel moves.
        try selectFaces(editor, facing: V3(0, 1, 0))
        XCTAssertEqual(mode.uvPoints(of: mode.selection).count, 4)
        // Vertices: the nearest corner within reach; an island from any of its points.
        editor.setMeshElement(.vertex)
        let corner = mode.mesh.face(0).first!
        editor.uvPick(at: mode.mesh.uvs[corner] + V2(0.002, 0), reach: 0.01, mode: .replace)
        XCTAssertEqual(mode.selection.indices, [mode.mesh.corners[corner]])
        editor.setMeshElement(.face)
        editor.uvPick(at: centroid(mode, 3), reach: 0.01, mode: .replace, island: true)
        XCTAssertEqual(mode.selection.indices, [3], "each box side is its own island")
    }

    @MainActor func testMoveTurnAndScaleTakeThePointerOrTypedValuesAsOneEntry() throws {
        let (editor, mode) = try unwrapped()
        editor.setMeshElement(.face)
        editor.uvPick(at: centroid(mode, 1), reach: 0.01, mode: .replace)
        let before = mode.mesh.uvs, start = centroid(mode, 1), steps = editor.history.undo.count
        XCTAssertTrue(editor.beginUVDrag(.move, at: start))
        editor.driveUVDrag(to: start + V2(0.1, 0.05))
        let corner = mode.mesh.face(1).first!
        XCTAssertEqual(mode.mesh.uvs[corner].x, before[corner].x + 0.1, accuracy: 1e-5, "the preview follows the pointer")
        XCTAssertEqual(mode.edits.count, 1, "nothing is saved while dragging")
        for key in ["x", "0", ".", "2", "5"] { XCTAssertEqual(editor.uvDragKey(key), .handled) }
        XCTAssertEqual(mode.uv.drag?.summary, "Move  ·  0.25, 0  ·  along u  ·  [0.25]")
        editor.driveUVDrag(to: start + V2(0.4, 0.4))
        XCTAssertEqual(mode.mesh.uvs[corner], before[corner] + V2(0.25, 0), "a typed value holds against the pointer")
        XCTAssertEqual(editor.uvDragKey("\r"), .confirm)
        XCTAssertNil(mode.uv.drag)
        XCTAssertEqual(mode.edits.last?.kind, "uvTransform")
        XCTAssertEqual(mode.edits.last?.uv.uvOffset, V2(0.25, 0))
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(mode.mesh.uvs[corner], before[corner] + V2(0.25, 0))
        // Esc puts the layout back and saves nothing.
        let moved = mode.mesh.uvs
        XCTAssertTrue(editor.beginUVDrag(.rotate, at: start))
        editor.driveUVDrag(to: start + V2(0.3, 0.2))
        XCTAssertNotEqual(mode.mesh.uvs, moved)
        XCTAssertEqual(editor.uvDragKey("\u{1b}"), .cancel)
        XCTAssertEqual(mode.mesh.uvs, moved)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        // Typed turns are degrees; typed scales keep one direction with Y.
        XCTAssertTrue(editor.beginUVDrag(.rotate, at: start))
        for key in ["9", "0", "\r"] { editor.uvDragKey(key) }
        XCTAssertEqual(try XCTUnwrap(mode.edits.last?.uv.uvRotation), .pi / 2, accuracy: 1e-6)
        XCTAssertTrue(editor.beginUVDrag(.scale, at: start))
        for key in ["y", "2", "\r"] { editor.uvDragKey(key) }
        XCTAssertEqual(mode.edits.last?.uv.uvScale, V2(1, 2))
        XCTAssertEqual(mode.edits.count, 4)
        editor.meshSelectNone()
        XCTAssertFalse(editor.beginUVDrag(.move, at: start))
        XCTAssertEqual(editor.message, "Select part of the layout to move.")
    }

    @MainActor func testProjectFromViewLooksAlongTheCameraInTheObjectsOwnAxes() throws {
        let editor = try meshEditor(yaw: .pi / 2)
        editor.enterMeshEdit()
        let mode = try session(editor)
        editor.uvProjectFromView()
        let edit = try XCTUnwrap(mode.edits.last)
        XCTAssertEqual(edit.kind, "uvProject")
        XCTAssertEqual(edit.mode, "planar")
        // The camera looks along −Z; the object is turned a quarter about Y, so that is along one of its own sides.
        let normal = try XCTUnwrap(edit.normal), up = try XCTUnwrap(edit.uv.up)
        XCTAssertEqual(abs(normal.x), 1, accuracy: 1e-5)
        XCTAssertEqual(normal.z, 0, accuracy: 1e-5)
        XCTAssertEqual(up.y, 1, accuracy: 1e-5)
    }

    @MainActor func testPinsHoldDuringUnwrapAndRelax() throws {
        let (editor, mode) = try unwrapped()
        editor.setMeshElement(.vertex)
        editor.meshSelect([0, 1], mode: .replace)
        editor.uvSetPins()
        XCTAssertNotNil(mode.uv.pins)
        XCTAssertEqual(editor.uvPinned(mode).enumerated().filter(\.element).map(\.offset), [0, 1])
        editor.setMeshElement(.face)
        editor.uvBoxSelect(V2(-1, -1), V2(2, 2), mode: .replace)
        editor.uvRelax()
        XCTAssertEqual(mode.edits.last?.kind, "uvRelax")
        XCTAssertEqual(mode.edits.last?.uv.pins, mode.uv.pins)
        editor.meshSelectNone()
        editor.uvSetPins()
        XCTAssertNil(mode.uv.pins, "with nothing selected, pins clear")
    }

    @MainActor func testTheCheckerIsOnACopyAndFollowsTheDrag() throws {
        UserDefaults.standard.set(true, forKey: UVEditorPanel.key)
        let (editor, mode) = try unwrapped()
        let shown = editor.presented.game
        XCTAssertFalse(shown === editor.game)
        XCTAssertEqual(shown.entities["crate"]?.texture, Editor.uvCheckerKey)
        XCTAssertNil(editor.game.entities["crate"]?.texture, "the scene itself never wears the checker")
        XCTAssertTrue(editor.presented.game === shown, "the copy is kept until the scene changes")
        editor.setMeshElement(.face)
        editor.uvPick(at: centroid(mode, 0), reach: 0.01, mode: .replace)
        XCTAssertTrue(editor.beginUVDrag(.move, at: .zero))
        editor.driveUVDrag(to: V2(0.2, 0))
        _ = editor.presented
        XCTAssertEqual(shown.shapes["crate"]?.edits?.last?.kind, "uvTransform", "the drag shows on the model")
        XCTAssertEqual(editor.game.shapes["crate"]?.edits?.count, 1)
        editor.cancelUVDrag()
        mode.uv.checker = false
        XCTAssertTrue(editor.presented.game === editor.game)
    }

    @MainActor func testOrganicUnwrapToolAndInspectorChoice() throws {
        let editor = try meshEditor(ShapeRecipe(kind: "sphere", segments: 12))
        editor.enterMeshEdit()
        let mode = try session(editor)
        let beforeFaces = mode.mesh.faceCount
        editor.runMeshTool("uvUnwrapOrganic")
        XCTAssertEqual(mode.edits.map(\.kind), ["uvUnwrap"])
        XCTAssertEqual(mode.edits.first?.mode, "organic")
        let cutField = try XCTUnwrap(mode.edits.first?.fields.first { $0.id == "Cut" })
        if case .choice(let options, let get, _) = cutField.control {
            XCTAssertTrue(options.contains("organic"))
            XCTAssertEqual(get(mode.edits[0]), "organic")
        } else {
            XCTFail("Expected Cut choice field on uvUnwrap")
        }
        let layout = try mode.mesh.uvLayout()
        XCTAssertEqual(layout.overlap, 0)
        XCTAssertEqual(layout.flipped, 0)
        XCTAssertLessThan(layout.stretch, 1.15)
        XCTAssertEqual(mode.mesh.faceCount, beforeFaces, "organic unwrap keeps polygons intact")
    }

    @MainActor func testPanelDrawsBesideTheViewport() throws {
        UserDefaults.standard.set(true, forKey: UVEditorPanel.key)
        let editor = try meshEditor(ShapeRecipe(kind: "cylinder", segments: 12))
        editor.enterMeshEdit()
        let mode = try session(editor)
        editor.uvUnwrap()
        editor.setMeshElement(.face)
        editor.uvPick(at: centroid(mode, 3), reach: 0.01, mode: .replace, island: true)
        XCTAssertFalse(mode.selection.indices.isEmpty)
        let view = NSHostingView(rootView: UVEditorPanel(editor: editor).frame(height: 640).font(.system(size: 12)))
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        XCTAssertEqual(view.fittingSize.width, 381, accuracy: 1, "the panel and its divider")
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let folder = ProcessInfo.processInfo.environment["MERIDIAN_CAPTURE_DIR"] {
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("uv-editor.png"))
        }
    }
}
#endif
