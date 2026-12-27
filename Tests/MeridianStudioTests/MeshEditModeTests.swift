#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

/// A blank scene with one shape entity, selected and ready for Tab.
@MainActor func meshEditor(_ recipe: ShapeRecipe = ShapeRecipe(kind: "box", radius: 0.5, height: 1),
                           yaw: Float = 0, scale: V3 = V3(repeating: 1)) throws -> Editor {
    let editor = try Editor(url: nil, audioEnabled: false)
    try editor.newScene(.blank)
    try editor.game.modelShape(recipe, as: "crate")
    try editor.game.upsert(Entity(id: "crate", mesh: "crate", position: D3(0, 1, -5), scale: scale, yaw: yaw))
    try editor.game.upsert(Entity(id: "plain", position: D3(3, 1, -5)))
    editor.game.camera = Camera(position: D3(0, 1, 0), yaw: 0, pitch: 0)
    editor.choose(.entity("crate"))
    return editor
}

@MainActor func session(_ editor: Editor, file: StaticString = #filePath, line: UInt = #line) throws -> MeshEdit {
    try XCTUnwrap(editor.meshSession, "not in edit mode", file: file, line: line)
}

/// Select the faces whose normal points along `direction`.
@MainActor func selectFaces(_ editor: Editor, facing direction: V3) throws {
    editor.setMeshElement(.face)
    XCTAssertTrue(editor.meshSelect(.faces(facing: direction)))
}

final class MeshEditModeTests: XCTestCase {
    @MainActor func testMultiObjectStacksAreIndependentAndUndoTogether() throws {
        let editor = try meshEditor()
        try editor.game.modelShape(ShapeRecipe(kind: "plane", segments: 3), as: "sheet")
        try editor.game.upsert(Entity(id: "sheet", mesh: "sheet", position: D3(3, 1, -5)))
        editor.setSelection([.entity("crate"), .entity("sheet")], active: .entity("crate"))
        XCTAssertTrue(editor.canEnterMeshEdit)
        editor.enterMeshEdit()
        let active = try session(editor)
        XCTAssertEqual(active.targets.count, 2)
        let peer = try XCTUnwrap(active.peers.first)
        XCTAssertNotEqual(active.mesh.vertexCount, peer.mesh.vertexCount)
        editor.setMeshElement(.vertex)
        editor.meshSelectAll()
        let a = active.mesh.positions, b = peer.mesh.positions
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "transform", select: active.selector, offset: V3(0,1,0))))
        XCTAssertEqual(editor.history.undo.count, 1)
        XCTAssertEqual(active.mesh.positions, a.map { $0 + V3(0,1,0) })
        XCTAssertEqual(peer.mesh.positions, b.map { $0 + V3(0,1,0) })
        editor.undo()
        XCTAssertEqual(try session(editor).mesh.positions, a)
        XCTAssertEqual(peer.mesh.positions, b)
        editor.redo()
        XCTAssertEqual(try session(editor).edits.count, 1)
        XCTAssertEqual(peer.edits.count, 1)
        editor.activateMeshTarget(peer)
        XCTAssertTrue(try session(editor) === peer)
        XCTAssertEqual(peer.peers.first?.key, active.key)
    }

    @MainActor func testSharedShapeIsEditedOnceAndCanBeIsolated() throws {
        let editor = try meshEditor()
        try editor.game.clone("crate", as: "twin", offset: D3(3,0,0))
        editor.setSelection([.entity("crate"), .entity("twin")], active: .entity("crate"))
        editor.enterMeshEdit()
        let shared = try session(editor)
        XCTAssertEqual(shared.targets.count, 1)
        XCTAssertEqual(editor.meshInstances(of: shared.key), 2)
        editor.meshSelectAll()
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "transform", select: shared.selector, offset: V3(0,1,0))))
        XCTAssertEqual(editor.game.shapes[shared.key]?.edits?.count, 1)
        editor.leaveMeshEdit()
        editor.choose(.entity("twin"))
        editor.enterMeshEdit(part: nil, singleUser: true)
        let isolated = try session(editor)
        XCTAssertNotEqual(isolated.key, shared.key)
        XCTAssertEqual(isolated.recipe, shared.recipe)
        editor.undo()
        XCTAssertEqual(editor.game.entities["twin"]?.mesh, shared.key)
        XCTAssertNil(editor.game.shapes[isolated.key])
    }

    @MainActor func testTabEntersAndLeavesWithoutTouchingTheShape() throws {
        let editor = try meshEditor()
        let recipe = editor.game.shapes["crate"]
        XCTAssertTrue(editor.canEnterMeshEdit)
        editor.toggleMeshEdit()
        let mode = try session(editor)
        XCTAssertEqual(mode.entity, "crate")
        XCTAssertEqual(mode.mesh.faceCount, 6)
        XCTAssertEqual(mode.mesh.vertexCount, 8)
        XCTAssertEqual(editor.game.shapes["crate"], recipe, "entering alone must not add a stack")
        XCTAssertFalse(editor.canUndo)
        XCTAssertFalse(editor.dirty)
        editor.toggleMeshEdit()
        XCTAssertNil(editor.meshEdit)
    }

    @MainActor func testAPlainMeshBecomesAnEditableShapeAsOneUndoStep() throws {
        let editor = try meshEditor()
        editor.choose(.entity("plain"))
        editor.enterMeshEdit()
        let mode = try session(editor)
        XCTAssertEqual(mode.key, "cube edit")
        XCTAssertEqual(editor.game.entities["plain"]?.mesh, "cube edit")
        XCTAssertEqual(editor.game.shapes["cube edit"]?.kind, "mesh")
        XCTAssertEqual(editor.game.shapes["cube edit"]?.source, "cube")
        XCTAssertEqual(mode.mesh.faceCount, 6, "the cube's triangles come back as quads")
        XCTAssertEqual(editor.history.undo.count, 1)
        editor.undo()
        XCTAssertNil(editor.meshSession, "undoing past the conversion ends the mode")
        XCTAssertEqual(editor.game.entities["plain"]?.mesh, "cube")
        XCTAssertNil(editor.game.shapes["cube edit"])
    }

    @MainActor func testSharedShapesAndUneditableGeometryAreReported() throws {
        let editor = try meshEditor()
        try editor.game.upsert(Entity(id: "twin", mesh: "crate", position: D3(-3, 1, -5)))
        XCTAssertEqual(editor.meshInstances(of: "crate"), 2)
        try editor.game.modelShape(ShapeRecipe(kind: "hair", segments: 8), as: "locks")
        try editor.game.upsert(Entity(id: "wig", mesh: "locks", position: D3(0, 3, -5)))
        editor.choose(.entity("wig"))
        XCTAssertFalse(editor.canEnterMeshEdit)
        editor.enterMeshEdit()
        XCTAssertNil(editor.meshEdit)
        XCTAssertEqual(editor.message, "Hair is groomed with its curve controls, not polygon edits.")
        editor.message = nil
        editor.choose(.world)
        editor.enterMeshEdit()
        XCTAssertNil(editor.meshEdit)
        XCTAssertEqual(editor.message, "Select one object to edit its mesh.")
    }

    @MainActor func testSelectingAnotherObjectOrPlayingEndsTheMode() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        editor.choose(.entity("plain"))
        XCTAssertNil(editor.meshSession)
        editor.choose(.entity("crate"))
        editor.enterMeshEdit()
        XCTAssertNotNil(editor.meshSession)
        editor.togglePlay()
        XCTAssertTrue(editor.playing)
        XCTAssertNil(editor.meshEdit, "play sees the authored scene, never the editing session")
        editor.togglePlay()
        XCTAssertFalse(editor.playing)
        editor.choose(.entity("crate"))
        editor.tool = .sculpt
        editor.enterMeshEdit()
        XCTAssertEqual(editor.tool, .move, "entering puts the sculpt brush away")
        XCTAssertNotNil(editor.meshSession)
        editor.tool = .sculpt
        XCTAssertNil(editor.meshSession, "the terrain brush and element picks cannot share the pointer")
    }

    @MainActor func testLeavingAndReenteringKeepsTheStack() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "extrude", select: try session(editor).selector, amount: 0.4)))
        editor.leaveMeshEdit()
        XCTAssertEqual(editor.game.shapes["crate"]?.edits?.count, 1)
        editor.enterMeshEdit()
        let mode = try session(editor)
        XCTAssertEqual(mode.edits.count, 1)
        XCTAssertEqual(mode.mesh.faceCount, 10)
        XCTAssertEqual(mode.mesh.bounds.high.y, 0.9, accuracy: 1e-5)
    }

    @MainActor func testUndoAndRedoStepThroughEditsInsideTheMode() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "extrude", select: try session(editor).selector, amount: 0.4)))
        let lifted = try session(editor).selection
        XCTAssertEqual(lifted.indices.count, 1, "the lifted cap stays selected")
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "inset", select: try session(editor).selector, amount: 0.1)))
        XCTAssertEqual(try session(editor).edits.map(\.kind), ["extrude", "inset"])
        XCTAssertEqual(editor.history.undo.map(\.label), ["Extrude 0.4 m", "Inset 0.1 m"])
        editor.undo()
        var mode = try session(editor)
        XCTAssertEqual(mode.edits.map(\.kind), ["extrude"])
        XCTAssertEqual(mode.mesh.faceCount, 10)
        XCTAssertEqual(mode.selection, lifted, "each history state keeps its own element selection")
        editor.undo()
        mode = try session(editor)
        XCTAssertTrue(mode.edits.isEmpty)
        XCTAssertEqual(mode.mesh.faceCount, 6)
        XCTAssertNil(editor.game.shapes["crate"]?.edits)
        editor.redo()
        editor.redo()
        mode = try session(editor)
        XCTAssertEqual(mode.edits.map(\.kind), ["extrude", "inset"])
        XCTAssertEqual(mode.mesh.faceCount, 14)
        XCTAssertEqual(editor.game.mesh("crate")?.indices.count, mode.mesh.triangleCount * 3)
    }

    @MainActor func testAFailedEditReportsTheCoreMessageAndChangesNothing() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        let before = try session(editor).geometry.mesh, recipe = editor.game.shapes["crate"], bytes = try editor.game.save()
        // A closed box has no open loop to bridge.
        XCTAssertFalse(editor.applyMeshEdit(PolyEdit(kind: "bridge", select: try session(editor).selector)))
        let message = try XCTUnwrap(editor.message)
        XCTAssertFalse(message.isEmpty)
        XCTAssertThrowsError(try before.applying(PolyEdit(kind: "bridge", select: .faces(facing: V3(0, 1, 0))))) {
            XCTAssertEqual(message, ($0 as? LocalizedError)?.errorDescription ?? String(describing: $0))
        }
        XCTAssertEqual(try session(editor).mesh, before)
        XCTAssertEqual(editor.game.shapes["crate"], recipe)
        XCTAssertEqual(try editor.game.save(), bytes)
        XCTAssertFalse(editor.canUndo)
        XCTAssertEqual(try session(editor).selection.indices.count, 1)
    }

    @MainActor func testAnEditThatBreaksLaterEditsIsRefused() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "extrude", select: try session(editor).selector, amount: 0.4)))
        // The second edit names a face by number, the one form that depends on earlier topology.
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "delete", select: PolySelector(kind: "index", element: .face, indices: [9]))))
        editor.rollBackMesh(to: 0)
        XCTAssertEqual(try session(editor).mesh.faceCount, 6)
        let saved = editor.game.shapes["crate"], steps = editor.history.undo.count
        editor.setMeshElement(.face)
        editor.meshSelectAll()
        XCTAssertFalse(editor.applyMeshEdit(PolyEdit(kind: "delete", select: .all(.face))))
        XCTAssertTrue(try XCTUnwrap(editor.message).hasPrefix("Edit 2 (delete)"), "the core names the step that failed: \(editor.message ?? "")")
        XCTAssertEqual(editor.game.shapes["crate"], saved)
        XCTAssertEqual(editor.history.undo.count, steps)
        XCTAssertEqual(try session(editor).rollback, 0)
    }

    @MainActor func testAdjustingTheLastEditRewritesTheSameUndoStep() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "extrude", select: try session(editor).selector, amount: 0.4)))
        XCTAssertNotNil(editor.meshAdjustable)
        XCTAssertTrue(editor.adjustMeshEdit { $0.amount = 0.75 })
        XCTAssertTrue(editor.adjustMeshEdit { $0.mode = "individual" })
        var mode = try session(editor)
        XCTAssertEqual(editor.history.undo.count, 1)
        XCTAssertEqual(editor.history.undo.last?.label, "Extrude 0.75 m · each face")
        XCTAssertEqual(mode.edits, [PolyEdit(kind: "extrude", select: .faces(facing: V3(0, 1, 0)), amount: 0.75, mode: "individual")])
        XCTAssertEqual(mode.mesh.bounds.high.y, 1.25, accuracy: 1e-5)
        XCTAssertEqual(mode.selection.indices.count, 1)
        XCTAssertEqual(editor.game.shapes["crate"]?.edits, mode.edits)
        // A value the core rejects reports and keeps the last good one.
        XCTAssertFalse(editor.adjustMeshEdit { $0.mode = "sideways" })
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(try session(editor).edits.first?.mode, "individual")
        XCTAssertEqual(editor.history.undo.count, 1)
        // Undo returns to before the edit, not to the first value.
        editor.undo()
        mode = try session(editor)
        XCTAssertTrue(mode.edits.isEmpty)
        XCTAssertNil(editor.meshAdjustable)
        editor.redo()
        XCTAssertEqual(try session(editor).edits.first?.amount, 0.75)
        XCTAssertNotNil(editor.meshAdjustable, "redoing the edit makes it adjustable again")
        XCTAssertTrue(editor.adjustMeshEdit { $0.amount = 0.2 })
        XCTAssertEqual(editor.history.undo.count, 1)
        XCTAssertTrue(editor.history.redo.isEmpty)
        // A newer step of another kind ends the adjustment.
        editor.modify { $0.position.x += 1 }
        XCTAssertNil(editor.meshAdjustable)
    }

    @MainActor func testEditsAreSavedWithSelectorsThatSurviveEarlierChanges() throws {
        let editor = try meshEditor(ShapeRecipe(kind: "cylinder", radius: 0.5, height: 1, segments: 12))
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        let picked = try session(editor).selection.indices
        editor.meshSelect(picked, mode: .replace, region: true)
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "inset", select: try session(editor).selector, amount: 0.1)))
        let saved = try XCTUnwrap(try session(editor).edits.first?.select)
        XCTAssertFalse(saved.isIndexed, "a cap picked by hand is saved by its direction, not by number: \(saved.summary)")
        // More segments on the base recipe: the same edit still finds the cap.
        var recipe = try XCTUnwrap(editor.game.shapes["crate"])
        recipe.segments = 24
        let base = try recipe.polygons(upTo: 0)
        XCTAssertEqual(try base.select(saved), try base.select(.faces(facing: V3(0, 1, 0))))
        XCTAssertNoThrow(try editor.game.modelShape(recipe, as: "crate"))
        // The mode follows a recipe changed behind it, as the Inspector's shape fields do.
        XCTAssertEqual(try session(editor).mesh, try recipe.polygons())
    }

    @MainActor func testSmoothingAngleBelongsToTheRecipe() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        editor.setMeshSmoothing(0.9)
        XCTAssertEqual(editor.game.shapes["crate"]?.smoothing, 0.9)
        XCTAssertEqual(try session(editor).recipe.smoothing, 0.9)
        XCTAssertEqual(editor.history.undo.count, 1)
        editor.undo()
        XCTAssertNil(try session(editor).recipe.smoothing)
    }
}
#endif
