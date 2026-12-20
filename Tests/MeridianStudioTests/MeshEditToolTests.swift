#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class MeshEditToolTests: XCTestCase {
    @MainActor func testExtrudeFollowsThePointerAlongTheNormalAndTakesTypedValues() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        let mode = try session(editor), view = meshRays(editor)
        XCTAssertTrue(editor.beginMeshOperation(.extrude, at: V2(600, 331)))
        XCTAssertEqual(mode.operation?.axis, D3(0, 1, 0))
        XCTAssertEqual(mode.mesh.faceCount, 10, "the preview starts at zero height")
        editor.driveMeshOperation(to: V2(600, 331 - 80), view: view)
        let lifted = try XCTUnwrap(mode.operation?.edit?.amount)
        XCTAssertEqual(Double(lifted), 80 * view.metres(at: D3(0, 1.5, -5)), accuracy: 0.02)
        XCTAssertEqual(mode.mesh.bounds.high.y, 0.5 + lifted, accuracy: 1e-5)
        XCTAssertEqual(editor.game.shapes["crate"]?.edits?.first?.amount, lifted)
        for key in ["0", ".", "2", "5"] { XCTAssertEqual(editor.meshOperationKey(key, shift: false), .handled) }
        XCTAssertEqual(mode.operation?.summary, "Extrude  ·  0.250 m  ·  [0.25]")
        editor.driveMeshOperation(to: V2(600, 100), view: view)
        XCTAssertEqual(mode.operation?.edit?.amount, 0.25, "a typed value holds against the pointer")
        XCTAssertEqual(editor.meshOperationKey("\r", shift: false), .confirm)
        XCTAssertEqual(mode.edits, [PolyEdit(kind: "extrude", select: .faces(facing: V3(0, 1, 0)), amount: 0.25)])
        XCTAssertEqual(editor.history.undo.map(\.label), ["Extrude 0.25 m"])
        XCTAssertEqual(mode.selection.indices.map { mode.mesh.faceCenter($0).y }, [0.75], "the new cap is selected")
        XCTAssertNotNil(editor.meshAdjustable)
        XCTAssertTrue(editor.adjustMeshEdit { $0.amount = 0.6 })
        XCTAssertEqual(editor.history.undo.count, 1)
        // An object scaled along the normal extrudes in world metres under the pointer.
        let tall = try meshEditor(scale: V3(1, 3, 1))
        tall.enterMeshEdit()
        try selectFaces(tall, facing: V3(0, 1, 0))
        XCTAssertTrue(tall.beginMeshOperation(.extrude, at: V2(600, 200)))
        XCTAssertEqual(try session(tall).operation?.stretch, 3)
        XCTAssertFalse(tall.beginMeshOperation(.inset), "one operation at a time")
        tall.cancelMeshOperation()
        tall.meshSelectNone()
        XCTAssertFalse(tall.beginMeshOperation(.extrude))
        XCTAssertEqual(tall.message, "Select part of the mesh to extrude.")
    }

    @MainActor func testInsetAndBevelMeasureFromThePivotAndStepTheirCounts() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 0, 1))
        let mode = try session(editor), view = meshRays(editor)
        XCTAssertTrue(editor.beginMeshOperation(.inset, at: V2(680, 400)))
        editor.driveMeshOperation(to: V2(640, 400), view: view)
        let inward = try XCTUnwrap(mode.operation?.edit?.amount)
        XCTAssertEqual(Double(inward), 40 * view.metres(at: D3(0, 1, -4.5)), accuracy: 1e-3)
        editor.driveMeshOperation(to: V2(760, 400), view: view)
        XCTAssertEqual(mode.operation?.edit?.amount, 0, "moving away from the pivot cannot inset outward")
        editor.driveMeshOperation(to: V2(640, 400), view: view)
        editor.confirmMeshOperation()
        XCTAssertEqual(mode.edits.first?.kind, "inset")
        XCTAssertEqual(mode.mesh.faceCount, 10)
        editor.setMeshElement(.edge)
        editor.meshSelectAll()
        XCTAssertTrue(editor.beginMeshOperation(.bevel, at: V2(700, 400)))
        editor.stepMeshOperation(2)
        editor.stepMeshOperation(1, fine: true)
        XCTAssertEqual(mode.operation?.count, 3)
        editor.stepMeshOperation(40)
        XCTAssertEqual(mode.operation?.count, 16)
        editor.stepMeshOperation(-13)
        for key in ["0", ".", "0", "5"] { _ = editor.meshOperationKey(key, shift: false) }
        XCTAssertEqual(mode.operation?.summary, "Bevel  ·  0.050 m  ·  3 segments  ·  profile 0.55  ·  [0.05]")
        editor.confirmMeshOperation()
        let bevel = try XCTUnwrap(mode.edits.last)
        XCTAssertEqual(bevel.kind, "bevel")
        XCTAssertEqual(bevel.amount, 0.05)
        XCTAssertEqual(bevel.count, 3)
        XCTAssertEqual(bevel.profile, 0.55)
        XCTAssertEqual(bevel.select, .all(.edge))
        XCTAssertEqual(editor.history.undo.count, 2)
    }

    @MainActor func testLoopCutAimsCountsPlacesAndSlides() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        let mode = try session(editor), view = meshRays(editor), mesh = mode.mesh
        editor.setMeshElement(.edge)
        XCTAssertTrue(editor.beginMeshOperation(.loopCut), "a loop cut needs no selection")
        XCTAssertEqual(mode.operation?.summary, "Loop cut  ·  point at an edge  ·  1 cut")
        XCTAssertEqual(mode.mesh.faceCount, 6)
        let upright = try XCTUnwrap(try mesh.select(.nearest(.edge, to: V3(0.5, 0, 0.5))).indices.first)
        editor.aimMeshLoopCut(at: upright)
        XCTAssertEqual(mode.mesh.faceCount, 10, "one cut round the four sides")
        editor.stepMeshOperation(1)
        XCTAssertEqual(mode.mesh.faceCount, 14)
        editor.aimMeshLoopCut(at: nil)
        XCTAssertEqual(mode.mesh.faceCount, 6, "off the mesh the preview clears")
        XCTAssertNil(editor.game.shapes["crate"]?.edits)
        editor.aimMeshLoopCut(at: upright)
        editor.advanceMeshLoopCut(at: V2(600, 400))
        XCTAssertEqual(mode.operation?.sliding, true)
        XCTAssertFalse(try XCTUnwrap(mode.operation?.select).isIndexed, "the ring's seed is saved by position")
        editor.driveMeshOperation(to: V2(648, 400), view: view)
        XCTAssertEqual(mode.operation?.edit?.amount, 0.3)
        editor.confirmMeshOperation()
        let cut = try XCTUnwrap(mode.edits.first)
        XCTAssertEqual(cut.kind, "loopCut")
        XCTAssertEqual(cut.count, 2)
        XCTAssertEqual(cut.amount, 0.3)
        XCTAssertEqual(editor.history.undo.count, 1)
        XCTAssertEqual(mode.selection.count, 12, "the new loops and the edges between them are selected")
        // Confirming before an edge was aimed at cancels cleanly.
        XCTAssertTrue(editor.beginMeshOperation(.loopCut))
        editor.advanceMeshLoopCut(at: V2(0, 0))
        XCTAssertNil(mode.operation)
        XCTAssertEqual(editor.history.undo.count, 1)
    }

    @MainActor func testKnifeAndBisectCutAlongALineDrawnOnScreen() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        let mode = try session(editor), view = meshRays(editor)
        editor.setMeshElement(.face)
        XCTAssertTrue(editor.beginMeshOperation(.knife))
        editor.driveMeshOperation(to: V2(300, 300), view: view)
        XCTAssertNil(mode.operation?.edit, "nothing happens until the line starts")
        editor.startMeshCut(at: V2(600, 80), view: view)
        editor.driveMeshOperation(to: V2(600, 720), view: view)
        let plane = try XCTUnwrap(mode.operation?.edit)
        XCTAssertEqual(abs(plane.normal!.x), 1, accuracy: 1e-4)
        XCTAssertEqual(plane.point!.x, 0, accuracy: 1e-4)
        XCTAssertEqual(mode.mesh.faceCount, 10, "top, bottom, front and back are split")
        editor.confirmMeshOperation()
        XCTAssertEqual(mode.edits.first?.kind, "knife")
        XCTAssertNil(mode.edits.first?.select, "with nothing selected the whole mesh is cut")
        // Bisect keeps one side and caps it from the adjust panel.
        XCTAssertTrue(editor.beginMeshOperation(.bisect))
        editor.startMeshCut(at: V2(100, 400), view: view)
        editor.driveMeshOperation(to: V2(1100, 400), view: view)
        editor.confirmMeshOperation()
        XCTAssertEqual(mode.edits.last?.kind, "bisect")
        XCTAssertEqual(abs(try XCTUnwrap(mode.edits.last?.normal).y), 1, accuracy: 1e-4)
        let whole = mode.mesh.bounds
        XCTAssertTrue(editor.adjustMeshEdit { $0.mode = "above"; $0.fill = true })
        XCTAssertLessThan(mode.mesh.bounds.high.y - mode.mesh.bounds.low.y, whole.high.y - whole.low.y - 0.4)
        XCTAssertTrue(mode.mesh.isClosed)
        XCTAssertEqual(editor.history.undo.count, 2)
        // The plane follows a rotated, scaled object.
        let pose = Pose(position: D3(0, 1, -5), rotation: Mat3(pitch: 0, yaw: 0.7, roll: 0), scale: D3(2, 1, 1))
        let tilted = try XCTUnwrap(MeshOperation.plane(through: V2(600, 80), V2(600, 720), pose: pose, camera: view))
        let onPlane = pose.position + pose.rotation(D3(tilted.point) * pose.scale)
        XCTAssertEqual(onPlane.x, 0, accuracy: 1e-4)
        let along = pose.rotation(D3(V3(-tilted.normal.z, 0, tilted.normal.x)) * pose.scale)
        XCTAssertEqual(along.x, 0, accuracy: 1e-4, "a direction inside the plane stays in the world plane x = 0")
        XCTAssertNil(MeshOperation.plane(through: V2(600, 80), V2(601, 80), pose: pose, camera: view))
    }

    @MainActor func testAValueTheCoreRejectsKeepsTheLastGoodPreview() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        let mode = try session(editor)
        XCTAssertTrue(editor.beginMeshOperation(.extrude, at: V2(600, 331)))
        _ = editor.meshOperationKey("0", shift: false)
        _ = editor.meshOperationKey(".", shift: false)
        _ = editor.meshOperationKey("3", shift: false)
        let good = mode.mesh
        editor.refreshMeshOperation(.some(PolyEdit(kind: "bridge", select: mode.operation?.select)))
        XCTAssertNotNil(mode.operation?.note)
        XCTAssertEqual(mode.operation?.edit?.amount, 0.3)
        XCTAssertEqual(mode.mesh, good)
        editor.confirmMeshOperation()
        XCTAssertEqual(mode.edits.first?.amount, 0.3)
        // With no good value at all, confirming reports the reason and changes nothing.
        XCTAssertTrue(editor.beginMeshOperation(.knife))
        editor.refreshMeshOperation(.some(PolyEdit(kind: "bridge", select: mode.selector)))
        let note = try XCTUnwrap(mode.operation?.note)
        editor.confirmMeshOperation()
        XCTAssertEqual(editor.message, note)
        XCTAssertEqual(mode.edits.count, 1)
        XCTAssertEqual(editor.history.undo.count, 1)
    }

    @MainActor func testADenseMeshPreviewsInTheOverlayUntilConfirmed() throws {
        let editor = try meshEditor(ShapeRecipe(kind: "plane", radius: 2, height: 4, segments: 150))
        editor.enterMeshEdit()
        let mode = try session(editor)
        XCTAssertGreaterThan(mode.mesh.faceCount, MeshEdit.liveFaces)
        editor.setMeshElement(.face)
        editor.meshSelect([1200, 1201], mode: .replace, region: true)
        XCTAssertTrue(editor.beginMeshOperation(.extrude, at: V2(600, 400)))
        XCTAssertEqual(mode.operation?.live, false)
        for key in ["0", ".", "5"] { _ = editor.meshOperationKey(key, shift: false) }
        XCTAssertEqual(mode.mesh.faceCount, 22_500 + 6, "the overlay shows the extrusion")
        XCTAssertNil(editor.game.shapes["crate"]?.edits, "the shaded mesh waits for the confirm")
        editor.confirmMeshOperation()
        XCTAssertEqual(editor.game.shapes["crate"]?.edits?.count, 1)
        XCTAssertEqual(editor.game.mesh("crate")?.indices.count, mode.mesh.triangleCount * 3)
        XCTAssertEqual(editor.history.undo.count, 1)
    }

    @MainActor func testEveryEditKindIsReachableFromTheToolList() throws {
        var reached: Set<String> = ["transform"]
        for tool in MeshTool.all where ["extrude", "inset", "bevel", "loopCut", "edgeSlide", "knife", "bisect"].contains(tool.id) {
            reached.insert(tool.id)
            XCTAssertFalse(tool.keys.isEmpty)
        }
        XCTAssertEqual(Set(MeshTool.all.map(\.id)).count, MeshTool.all.count, "tool ids are unique")
        let box = ShapeRecipe(kind: "box", radius: 0.5, height: 1), grid = ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4)
        let top = PolySelector.faces(facing: V3(0, 1, 0)), line = PolySelector(kind: "loop", of: [.nearest(.edge, to: V3(0.25, 0, 0))])
        // Tool, starting shape, edits applied first, element kind and selection to run it on.
        let cases: [(String, ShapeRecipe, [PolyEdit], PolyElement, PolySelector?)] = [
            ("subdivideEdges", box, [], .edge, .all(.edge)), ("rip", grid, [], .edge, line), ("split", box, [], .face, top),
            ("fill", box, [PolyEdit(kind: "delete", select: top)], .edge, PolySelector(kind: "boundary")),
            ("gridFill", box, [PolyEdit(kind: "delete", select: top)], .edge, PolySelector(kind: "boundary")),
            ("merge", box, [], .vertex, PolySelector(kind: "index", element: .vertex, indices: [0, 1])),
            ("triangulate", box, [], .face, nil), ("trisToQuads", box, [PolyEdit(kind: "triangulate")], .face, nil),
            ("delete", box, [], .face, top), ("dissolve", grid, [], .edge, .nearest(.edge, to: V3(0.25, 0, 0))),
            ("flip", box, [], .face, nil), ("recalculateNormals", box, [PolyEdit(kind: "flip")], .face, nil),
            ("sharp", grid, [], .edge, line), ("sharpClear", box, [], .edge, .all(.edge)), ("crease", box, [], .edge, .all(.edge)),
            ("autoSmooth", box, [], .face, nil), ("part", box, [], .face, top), ("subdivide", box, [], .face, nil),
            ("mirror", box, [PolyEdit(kind: "transform", offset: V3(1, 0, 0))], .face, nil), ("array", box, [], .face, nil), ("solidify", grid, [], .face, nil),
            ("decimate", box, [], .face, nil), ("repair", box, [PolyEdit(kind: "delete", select: top)], .face, nil),
            ("unwrap", box, [], .face, nil), ("limitedDissolve", grid, [], .face, nil), ("spin", box, [], .face, top),
            ("extrudeAlong", box, [], .face, top), ("deform", box, [], .face, nil), ("displace", box, [], .face, nil),
            ("quadRemesh", box, [], .face, nil),
            ("voxelRemesh", box, [], .face, nil),
            ("smooth", box, [], .face, nil), ("lattice", box, [], .face, nil), ("curveDeform", box, [], .face, nil),
            ("cast", box, [PolyEdit(kind: "subdivide")], .face, nil), ("wireframe", box, [], .face, nil), ("weld", box, [PolyEdit(kind: "split", select: top)], .face, nil),
            ("screw", grid, [], .face, .all(.face)), ("weightedNormals", box, [], .face, nil), ("edgeSplit", box, [], .face, nil),
            ("mask", box, [], .face, top), ("selection", box, [], .face, top),
            ("seam", box, [], .edge, .all(.edge)), ("seamClear", box, [PolyEdit(kind: "seam", select: .all(.edge))], .edge, .all(.edge)),
            ("seamSharp", box, [], .face, nil), ("uvUnwrap", box, [], .face, nil), ("uvPack", box, [], .face, nil),
            ("uvRelax", box, [], .face, nil), ("uvProject", box, [], .face, nil), ("uvStraighten", box, [], .face, top),
            ("uvStitch", box, [PolyEdit(kind: "uvUnwrap")], .edge, .nearest(.edge, to: V3(0.5, 0.5, 0))), ("uvAlign", box, [], .face, top),
            ("uvWeld", box, [], .face, top), ("uvSplit", box, [], .face, top), ("uvTransform", box, [], .face, nil),
            ("uvDensity", box, [PolyEdit(kind: "uvUnwrap")], .face, nil),
        ]
        for (id, recipe, first, element, select) in cases {
            var start = recipe
            start.edits = first.isEmpty ? nil : first
            let editor = try meshEditor(start)
            editor.enterMeshEdit()
            editor.setMeshElement(element)
            if let select { XCTAssertTrue(editor.meshSelect(select), id) }
            let before = try session(editor).mesh
            editor.runMeshTool(id)
            XCTAssertNil(editor.message, "\(id): \(editor.message ?? "")")
            let mode = try session(editor)
            let edit = try XCTUnwrap(mode.edits.last, id)
            XCTAssertEqual(mode.edits.count, first.count + 1, id)
            XCTAssertEqual(mode.mesh, try before.applying(edit), id)
            if PolyEdit.modifierKinds.contains(edit.kind) { XCTAssertNotEqual(mode.mesh, before, "\(id) changes the mesh") }
            XCTAssertEqual(editor.history.undo.count, 1, id)
            XCTAssertEqual(editor.history.undo.last?.label, edit.label, id)
            XCTAssertNotNil(editor.meshAdjustable, id)
            reached.insert(edit.kind)
        }
        // Bridging needs two open loops; on a closed box the tool reports the core's reason.
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        editor.runMeshTool("bridge")
        XCTAssertNotNil(editor.message)
        XCTAssertTrue(try session(editor).edits.isEmpty)
        reached.insert("bridge")
        // A boolean reads another asset; it is checked with one in the modifier tests.
        XCTAssertNotNil(MeshTool.named("boolean"))
        reached.insert("boolean")
        // So does a shrinkwrap.
        XCTAssertNotNil(MeshTool.named("shrinkwrap"))
        reached.insert("shrinkwrap")
        // A multires entry reads a multires sculpt of the mesh; MultiresStudioTests adds one.
        XCTAssertNotNil(MeshTool.named("multires"))
        reached.insert("multires")
        // Extrude along curve reads a curve shape in the scene; covered in its own test.
        XCTAssertNotNil(MeshTool.named("extrudeAlongPath"))
        reached.insert("extrudeAlongPath")
        // The retopology kinds draw on a target; RetopologyStudioTests runs each of their tools on one.
        for kind in PolyEdit.retopologyKinds { XCTAssertNotNil(MeshTool.named(kind), kind); reached.insert(kind) }
        XCTAssertEqual(reached, Set(PolyEdit.kinds))
        // A tool that needs a selection says so instead of acting on the whole mesh.
        editor.message = nil
        editor.meshSelectNone()
        editor.runMeshTool("delete")
        XCTAssertEqual(editor.message, "Select part of the mesh first.")
    }
}
#endif
