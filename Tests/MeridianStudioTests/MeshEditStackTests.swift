#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class MeshEditStackTests: XCTestCase {
    /// A crate with three edits: lift the top, inset the cap, mark every edge sharp.
    @MainActor private func stacked() throws -> Editor {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "extrude", select: try session(editor).selector, amount: 0.4)))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "inset", select: try session(editor).selector, amount: 0.1)))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "sharp", select: .all(.edge), mode: "mark")))
        return editor
    }

    @MainActor func testRollingBackShowsAnEarlierMeshAndInsertsThere() throws {
        let editor = try stacked()
        let mode = try session(editor), saved = editor.game.shapes["crate"], steps = editor.history.undo.count
        XCTAssertEqual(mode.shown, 3)
        editor.rollBackMesh(to: 1)
        XCTAssertEqual(mode.rollback, 1)
        XCTAssertEqual(mode.mesh.faceCount, 10, "the overlay shows the mesh after the first edit")
        XCTAssertEqual(mode.mesh, try XCTUnwrap(saved).polygons(upTo: 1))
        XCTAssertEqual(editor.game.shapes["crate"], saved, "rolling back is a view, not an edit")
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertEqual(editor.game.mesh("crate")?.indices.count, try XCTUnwrap(saved).polygons().triangleCount * 3)
        // A new edit goes in right after the ones on show.
        editor.setMeshElement(.face)
        XCTAssertTrue(editor.meshSelect(.faces(facing: V3(0, -1, 0))))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "delete", select: mode.selector)))
        XCTAssertEqual(mode.edits.map(\.kind), ["extrude", "delete", "inset", "sharp"])
        XCTAssertEqual(mode.rollback, 2)
        XCTAssertEqual(mode.mesh.faceCount, 9)
        XCTAssertNotNil(editor.meshAdjustable)
        editor.rollBackMesh(to: nil)
        XCTAssertNil(mode.rollback)
        XCTAssertEqual(mode.mesh, try XCTUnwrap(editor.game.shapes["crate"]).polygons())
        XCTAssertNil(editor.meshAdjustable, "the newest edit on show is no longer the one last made")
        editor.rollBackMesh(to: 99)
        XCTAssertNil(mode.rollback)
    }

    @MainActor func testEditModeResolvesBooleanOperandsFromTheScene() throws {
        let editor = try meshEditor()
        try editor.game.modelShape(ShapeRecipe(kind: "box", radius: 0.5, height: 1), as: "cutter")
        var cut = PolyEdit(kind: "boolean", offset: V3(0.4, 0.4, 0.4), mode: "difference")
        cut.modifier.operand = "cutter"
        var recipe = try XCTUnwrap(editor.game.shapes["crate"])
        let plain = try editor.game.shapePolygons("crate").faceCount
        recipe.edits = [cut]
        try editor.game.modelShape(recipe, as: "crate")
        editor.enterMeshEdit()
        let mode = try session(editor)
        XCTAssertEqual(mode.mesh, try editor.game.shapePolygons("crate"))
        XCTAssertGreaterThan(mode.mesh.faceCount, plain, "the notch is there")
        try selectFaces(editor, facing: V3(0, -1, 0))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "inset", select: mode.selector, amount: 0.05)))
        XCTAssertEqual(mode.edits.map(\.kind), ["boolean", "inset"])
        editor.rollBackMesh(to: 1)
        XCTAssertEqual(mode.mesh, try editor.game.shapePolygons("crate", upTo: 1))
    }

    @MainActor func testReorderingDeletingAndChangingEditsAreUndoSteps() throws {
        let editor = try stacked()
        let mode = try session(editor)
        editor.moveMeshEdit(from: 2, to: 0)
        XCTAssertEqual(mode.edits.map(\.kind), ["sharp", "extrude", "inset"])
        XCTAssertEqual(editor.history.undo.last?.label, "Reorder mark sharp")
        XCTAssertEqual(mode.inspected, 0)
        XCTAssertEqual(editor.game.shapes["crate"]?.edits, mode.edits)
        editor.undo()
        XCTAssertEqual(try session(editor).edits.map(\.kind), ["extrude", "inset", "sharp"])
        editor.changeMeshEdit(0) { $0.amount = 0.8 }
        XCTAssertEqual(mode.edits[0].amount, 0.8)
        XCTAssertEqual(mode.mesh.bounds.high.y, 1.3, accuracy: 1e-5)
        XCTAssertEqual(editor.history.undo.last?.label, "Change extrude")
        let steps = editor.history.undo.count
        editor.changeMeshEdit(0) { $0.amount = 0.8 }
        XCTAssertEqual(editor.history.undo.count, steps, "an unchanged value records nothing")
        editor.deleteMeshEdit(1)
        XCTAssertEqual(mode.edits.map(\.kind), ["extrude", "sharp"])
        XCTAssertEqual(mode.mesh.faceCount, 10)
        XCTAssertEqual(editor.history.undo.last?.label, "Remove inset")
        // The newest edit changes through the adjust path: still one step.
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "solidify", amount: 0.05)))
        let after = editor.history.undo.count
        editor.changeMeshEdit(2) { $0.amount = 0.02 }
        editor.changeMeshEdit(2) { $0.amount = 0.03 }
        XCTAssertEqual(editor.history.undo.count, after)
        XCTAssertEqual(mode.edits[2].amount, 0.03)
        editor.clearMeshStack()
        XCTAssertEqual(editor.game.shapes["crate"]?.edits, [])
        XCTAssertEqual(mode.mesh.faceCount, 6)
        editor.undo()
        XCTAssertEqual(try session(editor).edits.count, 3)
    }

    @MainActor func testAStackTheCoreRejectsIsReportedAndLeftAlone() throws {
        let editor = try stacked()
        let mode = try session(editor)
        // Face 9 exists only once the top has been extruded.
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "delete", select: PolySelector(kind: "index", element: .face, indices: [13]))))
        let saved = editor.game.shapes["crate"], steps = editor.history.undo.count, shown = mode.mesh
        editor.moveMeshEdit(from: 3, to: 0)
        XCTAssertEqual(editor.message, "Edit 0 (delete): face 13 does not exist; the mesh has 6")
        XCTAssertEqual(editor.game.shapes["crate"], saved)
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertEqual(mode.mesh, shown)
        editor.message = nil
        editor.deleteMeshEdit(0)
        XCTAssertTrue(try XCTUnwrap(editor.message).hasPrefix("Edit 2 (delete)"))
        XCTAssertEqual(editor.game.shapes["crate"], saved)
        editor.message = nil
        editor.changeMeshEdit(1) { $0.mode = "outward" }
        XCTAssertEqual(editor.message, "Edit 1 (inset): inset does not support mode outward")
        XCTAssertEqual(editor.game.shapes["crate"], saved)
    }

    @MainActor func testApplyingKeepsEveryAttributeAndUndoRestoresTheStack() throws {
        let editor = try stacked()
        let mode = try session(editor), before = mode.mesh, built = try XCTUnwrap(editor.game.mesh("crate"))
        let assets = editor.game.meridianAssets
        XCTAssertTrue(editor.collapseMeshStack())
        let baked = try XCTUnwrap(editor.game.shapes["crate"])
        XCTAssertEqual(baked.kind, "polygons")
        XCTAssertNil(baked.edits)
        XCTAssertEqual(baked.base, before, "n-gons, sharp edges, parts and UVs come through unchanged")
        XCTAssertEqual(mode.mesh, before)
        XCTAssertTrue(same(try XCTUnwrap(editor.game.mesh("crate")), built), "the render mesh is unchanged")
        XCTAssertEqual(editor.game.meridianAssets, assets, "no file is written")
        XCTAssertTrue(mode.edits.isEmpty)
        XCTAssertEqual(editor.history.undo.last?.label, "Apply crate edits")
        // The applied shape keeps editing, and saving and loading keeps it.
        try selectFaces(editor, facing: V3(0, -1, 0))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "inset", select: mode.selector, amount: 0.1)))
        let reloaded = Game(terrain: false)
        try reloaded.load(try editor.game.save(), assetRoot: editor.root)
        XCTAssertEqual(reloaded.shapes["crate"], editor.game.shapes["crate"])
        XCTAssertTrue(same(try XCTUnwrap(reloaded.mesh("crate")), try XCTUnwrap(editor.game.mesh("crate"))))
        editor.undo()
        editor.undo()
        XCTAssertEqual(try session(editor).edits.count, 3)
        XCTAssertEqual(try session(editor).mesh, before)
        // Applying part of the stack keeps the later entries running on the result.
        XCTAssertTrue(editor.collapseMeshStack(upTo: 1))
        XCTAssertEqual(try session(editor).edits.map(\.kind), ["inset", "sharp"])
        XCTAssertEqual(try session(editor).mesh, before)
        XCTAssertEqual(editor.history.undo.last?.label, "Apply 1 crate edit")
    }

    private func same(_ a: Mesh, _ b: Mesh) -> Bool {
        a.indices == b.indices && a.vertices.map(\.position) == b.vertices.map(\.position)
            && a.vertices.map(\.normal) == b.vertices.map(\.normal) && a.vertices.map(\.uv) == b.vertices.map(\.uv)
    }

    @MainActor func testEyeTurnsAnEntryOffAsOneUndoStepAndRefusesWhatALaterEntryNeeds() throws {
        let editor = try stacked()
        let mode = try session(editor), before = mode.mesh, steps = editor.history.undo.count
        editor.setMeshEditEnabled(2, false)
        XCTAssertEqual(mode.edits.map(\.disabled), [false, false, true])
        XCTAssertEqual(mode.edits.count, 3, "turned off, not removed")
        XCTAssertEqual(mode.mesh, try XCTUnwrap(editor.game.shapes["crate"]).polygons(upTo: 2))
        XCTAssertLessThan(mode.mesh.sharp.filter { $0 }.count, before.sharp.filter { $0 }.count)
        XCTAssertEqual(editor.history.undo.count, steps + 1)
        XCTAssertEqual(editor.history.undo.last?.label, "Turn off mark sharp")
        editor.setMeshEditEnabled(2, false)
        XCTAssertEqual(editor.history.undo.count, steps + 1, "already off: nothing to do")
        editor.setMeshEditEnabled(2, true)
        XCTAssertEqual(mode.mesh, before)
        editor.undo()
        XCTAssertEqual(try session(editor).edits[2].disabled, true)
        editor.undo()
        XCTAssertEqual(try session(editor).mesh, before)
        // An inset that picks face 9 by number needs the faces the extrude made.
        editor.changeMeshEdit(1) { $0.select = PolySelector(kind: "index", element: .face, indices: [9]) }
        let saved = editor.game.shapes["crate"]
        XCTAssertEqual(saved?.edits?[1].select?.indices, [9])
        editor.setMeshEditEnabled(0, false)
        XCTAssertEqual(editor.game.shapes["crate"], saved)
        XCTAssertNotNil(try session(editor).problem(1), "the inset's row says why")
        XCTAssertNil(try session(editor).problem(0))
    }

    @MainActor func testTopologyReportsCountsAndConditions() throws {
        let box = try ShapeRecipe(kind: "box").polygons()
        let solid = MeshTopology(box)
        XCTAssertEqual([solid.vertices, solid.edges, solid.faces, solid.triangles, solid.shells, solid.open], [8, 12, 6, 12, 1, 0])
        XCTAssertTrue(solid.closed)
        XCTAssertEqual(solid.volume, 1, accuracy: 1e-5)
        XCTAssertEqual(solid.notes, [])
        let open = MeshTopology(try box.applying(PolyEdit(kind: "delete", select: .faces(facing: V3(0, 1, 0)))))
        XCTAssertEqual(open.open, 4)
        XCTAssertEqual(open.notes, ["4 open edges: the surface is not watertight."])
        let inside = MeshTopology(try box.applying(PolyEdit(kind: "flip")))
        XCTAssertEqual(inside.notes, ["Faces point inward. Recalculate normals to turn them out."])
        let pair = MeshTopology(try box.applying([PolyEdit(kind: "transform", offset: V3(1, 0, 0)), PolyEdit(kind: "mirror", axis: "x")]))
        XCTAssertEqual(pair.notes, ["2 separate shells."])
        let capped = MeshTopology(try ShapeRecipe(kind: "cylinder", segments: 12).polygons()
            .applying(PolyEdit(kind: "dissolve", select: .faces(facing: V3(0, 1, 0)))))
        XCTAssertEqual(capped.notes, ["1 face has more than four sides."])
    }
}
#endif
