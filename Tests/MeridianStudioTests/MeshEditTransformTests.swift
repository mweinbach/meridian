#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

/// The view the test editor's camera sees: the crate's center lands on (600, 400).
@MainActor func meshRays(_ editor: Editor) -> ViewRays { ViewRays(camera: editor.game.camera, size: V2(1200, 800)) }

private func world(_ p: V3, _ pose: Pose) -> D3 { pose.position + pose.rotation(D3(p) * pose.scale) }
private func distance(_ a: D3, _ b: D3) -> Double { ((a - b) * (a - b)).sum().squareRoot() }

final class MeshEditTransformTests: XCTestCase {
    func testElementTransformsMatchTheWorldSpaceResult() throws {
        let pose = Pose(position: D3(1, 2, -3), rotation: Mat3(pitch: 0.3, yaw: 0.8, roll: -0.4), scale: D3(repeating: 1.5))
        let mesh = try ShapeRecipe(kind: "box").polygons()
        let select = PolySelector.faces(facing: V3(0, 1, 0))
        let chosen = mesh.converting(try mesh.select(select), to: .vertex).mask
        let pivot = D3(0.7, 2.4, -2.5)
        func check(_ delta: TransformDelta, _ expected: (D3) -> D3, line: UInt = #line) throws {
            let edit = try XCTUnwrap(ElementTransform.edit(delta, pivot: pivot, pose: pose, select: select), line: line)
            let result = try mesh.applying(edit)
            for v in 0..<mesh.vertexCount {
                let before = world(mesh.positions[v], pose), after = world(result.positions[v], pose)
                XCTAssertLessThan(distance(after, chosen[v] ? expected(before) : before), 2e-5, "vertex \(v)", line: line)
            }
        }
        let offset = D3(0.3, -0.2, 0.5)
        try check(.move(offset)) { $0 + offset }
        let axis = D3(0.2, 1, -0.3) / (0.04 + 1 + 0.09).squareRoot()
        for angle in [1.1, -2.6, 3.0] {
            try check(.rotate(axis: axis, angle: angle)) { pivot + Mat3(axis: axis, angle: angle)($0 - pivot) }
        }
        try check(.rotate(axis: D3(0, 1, 0), angle: .pi / 2)) { pivot + Mat3(axis: D3(0, 1, 0), angle: .pi / 2)($0 - pivot) }
        // Scale runs along the object's own axes.
        let factors = D3(2, 0.5, 1.5), frame = pose.rotation
        try check(.scale(factors)) { pivot + frame(frame.transposed($0 - pivot) * factors) }
        XCTAssertNil(ElementTransform.edit(.move(.zero), pivot: pivot, pose: pose, select: select))
        XCTAssertNil(ElementTransform.edit(.rotate(axis: axis, angle: 0), pivot: pivot, pose: pose, select: select))
        XCTAssertNil(ElementTransform.edit(.scale(D3(repeating: 1)), pivot: pivot, pose: pose, select: select))
        XCTAssertEqual(ElementTransform.edit(.scale(D3(0, 1, 1)), pivot: pivot, pose: pose, select: nil)?.scale?.x, 1e-4)
    }

    @MainActor func testMovingElementsIsOneGestureWithALivePreview() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        let mode = try session(editor), view = meshRays(editor)
        let grip = try XCTUnwrap(view.project(D3(0, 1.5, -5)))
        XCTAssertTrue(editor.beginMeshOperation(.move, at: grip))
        XCTAssertEqual(mode.operation?.transform?.pivot, D3(0, 1.5, -5))
        editor.driveMeshOperation(to: grip + V2(100, 0), view: view)
        // The shaded mesh follows while the gesture is still open.
        let live = try XCTUnwrap(editor.game.shapes["crate"]?.edits)
        XCTAssertEqual(live.count, 1)
        XCTAssertEqual(Double(try XCTUnwrap(live[0].offset).x), 100 * view.metres(at: D3(0, 1.5, -5)), accuracy: 1e-3)
        XCTAssertEqual(mode.mesh.bounds.high.x, 0.5 + live[0].offset!.x, accuracy: 1e-5)
        XCTAssertEqual(mode.selection.count, 1, "the selection stays on show during the drag")
        XCTAssertFalse(editor.canUndo, "nothing is recorded until the gesture ends")
        editor.driveMeshOperation(to: grip + V2(100, -50), view: view)
        XCTAssertEqual(editor.game.shapes["crate"]?.edits?.count, 1, "each update replaces the preview")
        editor.confirmMeshOperation()
        XCTAssertNil(mode.operation)
        XCTAssertEqual(editor.history.undo.count, 1)
        XCTAssertTrue(try XCTUnwrap(editor.history.undo.last?.label).hasPrefix("Move by"))
        let saved = try XCTUnwrap(mode.edits.first)
        XCTAssertEqual(saved.kind, "transform")
        XCTAssertEqual(saved.select, .faces(facing: V3(0, 1, 0)))
        XCTAssertGreaterThan(saved.offset!.y, 0.3)
        XCTAssertNotNil(editor.meshAdjustable)
        editor.undo()
        XCTAssertTrue(try session(editor).edits.isEmpty)
        XCTAssertEqual(try session(editor).mesh.bounds.high.x, 0.5)
    }

    @MainActor func testCancellingRestoresTheSceneAndTheSelection() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        editor.meshSelect([2], mode: .replace)
        editor.meshSelect([3], mode: .extend)
        let mode = try session(editor), view = meshRays(editor), bytes = try editor.game.save()
        XCTAssertTrue(editor.beginMeshOperation(.move, at: V2(600, 330)))
        editor.driveMeshOperation(to: V2(640, 300), view: view)
        XCTAssertNotNil(editor.game.shapes["crate"]?.edits)
        XCTAssertEqual(editor.meshOperationKey("\u{1b}", shift: false), .cancel)
        XCTAssertNil(mode.operation)
        XCTAssertEqual(try editor.game.save(), bytes)
        XCTAssertFalse(editor.canUndo)
        XCTAssertEqual(mode.selection.indices, [2, 3])
        XCTAssertEqual(mode.active, 3)
        XCTAssertEqual(mode.mesh, try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons())
        // Nothing selected: no gesture starts.
        editor.meshSelectNone()
        XCTAssertFalse(editor.beginMeshOperation(.move))
        XCTAssertNil(editor.pending)
    }

    @MainActor func testAxisLocksAndTypedValuesUseTheModalGrammar() throws {
        let editor = try meshEditor(yaw: 0.6, scale: V3(repeating: 2))
        editor.enterMeshEdit()
        try selectFaces(editor, facing: V3(0, 1, 0))
        let mode = try session(editor), pose = try XCTUnwrap(editor.meshPose)
        let before = mode.mesh
        let top = before.converting(mode.selection, to: .vertex).indices
        XCTAssertTrue(editor.beginMeshOperation(.move))
        XCTAssertEqual(editor.meshOperationKey("x", shift: false), .handled)
        XCTAssertEqual(mode.operation?.transform?.constraint, .axis(0))
        for key in ["1", ".", "5"] { XCTAssertEqual(editor.meshOperationKey(key, shift: false), .handled) }
        XCTAssertEqual(mode.operation?.summary, "Move  ·  World X  ·  Δ 1.500  0.000  0.000 m  ·  [1.5]")
        XCTAssertEqual(editor.meshOperationKey("\r", shift: false), .confirm)
        for v in top {
            XCTAssertLessThan(distance(world(mode.mesh.positions[v], pose), world(before.positions[v], pose) + D3(1.5, 0, 0)), 1e-5)
        }
        // Rotate 90° about world Y through the selection's center.
        XCTAssertTrue(editor.beginMeshOperation(.rotate))
        let pivot = try XCTUnwrap(mode.operation?.transform?.pivot), turned = mode.mesh
        _ = editor.meshOperationKey("y", shift: false)
        for key in ["9", "0"] { _ = editor.meshOperationKey(key, shift: false) }
        _ = editor.meshOperationKey(" ", shift: false)
        for v in top {
            let expected = pivot + Mat3(axis: D3(0, 1, 0), angle: .pi / 2)(world(turned.positions[v], pose) - pivot)
            XCTAssertLessThan(distance(world(mode.mesh.positions[v], pose), expected), 2e-5)
        }
        // Scale by 2 along the object's X, and a plane lock for the other two.
        XCTAssertTrue(editor.beginMeshOperation(.scale))
        _ = editor.meshOperationKey("x", shift: false)
        _ = editor.meshOperationKey("2", shift: false)
        XCTAssertEqual(mode.operation?.edit?.scale, V3(2, 1, 1))
        _ = editor.meshOperationKey("\u{7f}", shift: false)
        XCTAssertNil(mode.operation?.edit, "clearing the typed value returns to the pointer")
        _ = editor.meshOperationKey("x", shift: true)
        _ = editor.meshOperationKey("3", shift: false)
        XCTAssertEqual(mode.operation?.edit?.scale, V3(1, 3, 3))
        editor.confirmMeshOperation()
        XCTAssertEqual(mode.edits.map(\.title), ["Move", "Rotate", "Scale"])
        XCTAssertEqual(editor.history.undo.count, 3)
    }

    @MainActor func testIncrementSnappingAndPivotModes() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        let mode = try session(editor), view = meshRays(editor)
        try selectFaces(editor, facing: V3(0, 1, 0))
        editor.snapping.increments = true
        editor.snapping.move = 0.25
        XCTAssertTrue(editor.beginMeshOperation(.move, at: V2(600, 331)))
        _ = editor.meshOperationKey("y", shift: false)
        editor.driveMeshOperation(to: V2(600, 331 - 60), view: view)
        XCTAssertEqual(mode.operation?.edit?.offset, V3(0, 0.5, 0), "60 points is 0.43 m, rounded to the 0.25 m step")
        // Shift inverts the setting for the drag.
        editor.driveMeshOperation(to: V2(600, 331 - 60), view: view, invertIncrements: true)
        XCTAssertEqual(Double(mode.operation!.edit!.offset!.y), 60 * view.metres(at: D3(0, 1.5, -5)), accuracy: 0.01)
        editor.cancelMeshOperation()
        editor.snapping.increments = false
        // Pivot modes: median, bounding box, active element and the 3D cursor.
        editor.setMeshElement(.vertex)
        let corner = try XCTUnwrap(mode.mesh.positions.firstIndex(of: V3(0.5, 0.5, 0.5)))
        let far = try XCTUnwrap(mode.mesh.positions.firstIndex(of: V3(-0.5, -0.5, -0.5)))
        let low = try XCTUnwrap(mode.mesh.positions.firstIndex(of: V3(-0.5, -0.5, 0.5)))
        editor.meshSelect([far, low], mode: .replace, region: true)
        editor.meshSelect([corner], mode: .extend)
        let pose = try XCTUnwrap(editor.meshPose)
        editor.pivot = .median
        XCTAssertLessThan(distance(try XCTUnwrap(editor.meshPivot(mode, pose: pose)), D3(-1.0 / 6, 1 - 1.0 / 6, -5 + 1.0 / 6)), 1e-6)
        editor.pivot = .bounds
        XCTAssertEqual(editor.meshPivot(mode, pose: pose), D3(0, 1, -5))
        editor.pivot = .active
        XCTAssertEqual(editor.meshPivot(mode, pose: pose), D3(0.5, 1.5, -4.5))
        editor.pivot = .cursor
        editor.cursor3D = D3(4, 5, 6)
        XCTAssertEqual(editor.meshPivot(mode, pose: pose), D3(4, 5, 6))
    }

    @MainActor func testPressingGAgainSlidesEdges() throws {
        let editor = try meshEditor(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4))
        editor.enterMeshEdit()
        let mode = try session(editor), view = meshRays(editor)
        editor.setMeshElement(.edge)
        let seed = try XCTUnwrap(try mode.mesh.select(.nearest(.edge, to: V3(0.25, 0, 0))).indices.first)
        editor.meshSelectLoop(through: seed, ring: false, mode: .replace)
        XCTAssertTrue(editor.beginMeshOperation(.move, at: V2(600, 400)))
        XCTAssertEqual(editor.meshOperationKey("g", shift: false), .handled)
        XCTAssertEqual(mode.operation?.tool, .slide)
        editor.driveMeshOperation(to: V2(680, 400), view: view)
        XCTAssertEqual(mode.operation?.edit?.amount, 0.5)
        editor.confirmMeshOperation()
        let saved = try XCTUnwrap(mode.edits.first)
        XCTAssertEqual(saved.kind, "edgeSlide")
        XCTAssertEqual(saved.amount, 0.5)
        XCTAssertFalse(try XCTUnwrap(saved.select).isIndexed, "the loop is saved as a loop: \(saved.select!.summary)")
        XCTAssertEqual(editor.history.undo.count, 1)
        XCTAssertEqual(mode.selection.count, 4, "the slid loop stays selected")
    }
}
#endif
