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

    @MainActor func testCollapsingBakesTheStackIntoAMeshSource() throws {
        let editor = try stacked()
        let mode = try session(editor), before = mode.mesh
        XCTAssertTrue(editor.collapseMeshStack())
        let baked = try XCTUnwrap(editor.game.shapes["crate"])
        XCTAssertEqual(baked.kind, "mesh")
        XCTAssertEqual(baked.edits, [])
        let source = try XCTUnwrap(baked.source)
        XCTAssertEqual(source, "crate mesh")
        let asset = try XCTUnwrap(editor.game.meridianAssets[source])
        XCTAssertEqual(asset.kind, "mesh")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try SceneAsset.resolve(asset.path, root: editor.root).path))
        XCTAssertEqual(mode.mesh.vertexCount, before.vertexCount)
        // An OBJ source stores triangles; the core pairs back the quads it can tell apart.
        XCTAssertEqual(mode.mesh.triangleCount, before.triangleCount)
        XCTAssertGreaterThanOrEqual(mode.mesh.faceCount, before.faceCount)
        XCTAssertLessThan(mode.mesh.faceCount, before.triangleCount)
        XCTAssertEqual(mode.mesh.bounds.high, before.bounds.high)
        XCTAssertEqual(Set(mode.mesh.positions.map { [$0.x, $0.y, $0.z] }), Set(before.positions.map { [$0.x, $0.y, $0.z] }))
        XCTAssertTrue(mode.edits.isEmpty)
        XCTAssertEqual(editor.history.undo.last?.label, "Collapse crate edits")
        // The collapsed shape keeps editing, and saving and loading keeps it.
        try selectFaces(editor, facing: V3(0, -1, 0))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "inset", select: mode.selector, amount: 0.1)))
        let reloaded = Game(terrain: false)
        try reloaded.load(try editor.game.save(), assetRoot: editor.root)
        XCTAssertEqual(reloaded.shapes["crate"], editor.game.shapes["crate"])
        XCTAssertEqual(reloaded.mesh("crate")?.indices.count, editor.game.mesh("crate")?.indices.count)
        editor.undo()
        editor.undo()
        XCTAssertEqual(try session(editor).edits.count, 3)
        XCTAssertEqual(try session(editor).mesh, before)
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
