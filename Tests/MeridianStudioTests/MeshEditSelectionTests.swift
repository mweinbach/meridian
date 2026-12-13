#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class MeshEditSelectionTests: XCTestCase {
    @MainActor func testClicksFollowTheObjectSelectionRules() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        var mode = try session(editor)
        XCTAssertEqual(mode.element, .vertex)
        editor.meshSelect([2], mode: .replace)
        XCTAssertEqual(mode.selection.indices, [2])
        XCTAssertEqual(mode.active, 2)
        editor.meshSelect([5], mode: .extend)
        XCTAssertEqual(mode.selection.indices, [2, 5])
        XCTAssertEqual(mode.active, 5)
        // Shift on a selected, inactive element makes it active; again drops it.
        editor.meshSelect([2], mode: .extend)
        XCTAssertEqual(mode.active, 2)
        XCTAssertEqual(mode.selection.indices, [2, 5])
        editor.meshSelect([2], mode: .extend)
        XCTAssertEqual(mode.selection.indices, [5])
        XCTAssertNil(mode.active)
        editor.meshSelect([5], mode: .toggle)
        XCTAssertTrue(mode.selection.isEmpty)
        editor.meshSelect([1, 3, 4], mode: .replace, region: true)
        XCTAssertEqual(mode.selection.indices, [1, 3, 4])
        XCTAssertNil(mode.active, "a region has no single active element")
        editor.meshSelect([0, 1], mode: .extend, region: true)
        XCTAssertEqual(mode.selection.indices, [0, 1, 3, 4])
        editor.meshSelect([3, 7], mode: .toggle, region: true)
        XCTAssertEqual(mode.selection.indices, [0, 1, 4], "Command with a region removes")
        editor.meshSelect([], mode: .replace)
        XCTAssertTrue(mode.selection.isEmpty)
        editor.meshSelect([99], mode: .replace)
        XCTAssertTrue(mode.selection.isEmpty, "an index outside the mesh is ignored")
        XCTAssertFalse(editor.canUndo, "selecting elements is not a scene edit")
        mode = try session(editor)
    }

    @MainActor func testChangingElementKindConvertsTheSelection() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        let mode = try session(editor)
        try selectFaces(editor, facing: V3(0, 1, 0))
        XCTAssertEqual(mode.selection.count, 1)
        editor.setMeshElement(.edge)
        XCTAssertEqual(mode.element, .edge)
        XCTAssertEqual(mode.selection.count, 4)
        editor.setMeshElement(.vertex)
        XCTAssertEqual(mode.selection.count, 4)
        XCTAssertTrue(mode.selection.indices.allSatisfy { mode.mesh.positions[$0].y > 0 })
        editor.meshSelect([mode.selection.indices[0]], mode: .toggle)
        editor.setMeshElement(.face)
        XCTAssertTrue(mode.selection.isEmpty, "a face needs all of its vertices")
    }

    @MainActor func testAllNoneInvertGrowShrinkAndLinked() throws {
        let editor = try meshEditor(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4))
        editor.enterMeshEdit()
        let mode = try session(editor)
        editor.setMeshElement(.face)
        XCTAssertEqual(mode.mesh.faceCount, 16)
        editor.meshSelectAll()
        XCTAssertEqual(mode.selection.count, 16)
        editor.meshSelectNone()
        XCTAssertTrue(mode.selection.isEmpty)
        let corner = try XCTUnwrap(try mode.mesh.select(.nearest(.face, to: V3(-1, 0, -1))).indices.first)
        editor.meshSelect([corner], mode: .replace)
        editor.meshGrow()
        XCTAssertEqual(mode.selection.count, 4, "a corner face grows to its 2 × 2 block")
        editor.meshGrow()
        XCTAssertEqual(mode.selection.count, 9)
        editor.meshShrink()
        XCTAssertEqual(mode.selection.count, 4)
        editor.meshInvertSelection()
        XCTAssertEqual(mode.selection.count, 12)
        editor.meshSelect([corner], mode: .replace)
        editor.meshSelectLinked()
        XCTAssertEqual(mode.selection.count, 16)
        // With nothing selected, linked starts from the element under the pointer.
        editor.meshSelectNone()
        editor.meshSelectLinked()
        XCTAssertTrue(mode.selection.isEmpty)
        mode.hover = corner
        editor.meshSelectLinked()
        XCTAssertEqual(mode.selection.count, 16)
    }

    @MainActor func testLoopsRingsAndFaceStrips() throws {
        // A 4 × 4 grid spanning ±1 on X and Z.
        let editor = try meshEditor(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4))
        editor.enterMeshEdit()
        let mode = try session(editor), mesh = mode.mesh
        editor.setMeshElement(.edge)
        let seed = try XCTUnwrap(try mesh.select(.nearest(.edge, to: V3(0.25, 0, 0))).indices.first)
        editor.meshSelectLoop(through: seed, ring: false, mode: .replace)
        XCTAssertEqual(mode.selection.count, 4, "the loop runs along the line z = 0")
        XCTAssertTrue(mode.selection.indices.allSatisfy { abs(mesh.edgeMidpoint($0).z) < 1e-5 })
        editor.meshSelectLoop(through: seed, ring: true, mode: .replace)
        XCTAssertEqual(mode.selection.count, 5, "the ring is every edge across that column")
        XCTAssertTrue(mode.selection.indices.allSatisfy { abs(mesh.edgeMidpoint($0).x - 0.25) < 1e-5 })
        editor.meshSelectLoop(through: seed, ring: false, mode: .extend)
        XCTAssertEqual(mode.selection.count, 8)
        // In face mode either gesture selects the strip of faces the ring crosses.
        editor.setMeshElement(.face)
        editor.meshSelectLoop(through: seed, ring: false, mode: .replace)
        XCTAssertEqual(mode.selection.count, 4)
        XCTAssertTrue(mode.selection.indices.allSatisfy { abs(mesh.faceCenter($0).x - 0.25) < 1e-5 })
        // The edge a loop starts from, picked off a face near the pointer.
        let face = try XCTUnwrap(try mesh.select(.nearest(.face, to: V3(0.25, 0, 0.25))).indices.first)
        let found = try XCTUnwrap(mode.edge(of: face, near: V3(0.25, 0, 0.02)))
        XCTAssertEqual(found, seed)
        // Loops through the whole selection.
        editor.setMeshElement(.edge)
        editor.meshSelect([seed], mode: .replace)
        editor.meshSelectLoops(ring: true)
        XCTAssertEqual(mode.selection.count, 5)
        editor.setMeshElement(.vertex)
        XCTAssertEqual(mode.selection.count, 10)
    }

    @MainActor func testSimilarSelectionsUseTheCoreSelectors() throws {
        let editor = try meshEditor()
        editor.enterMeshEdit()
        let mode = try session(editor)
        try selectFaces(editor, facing: V3(0, 1, 0))
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "delete", select: mode.selector)))
        editor.setMeshElement(.edge)
        editor.meshSelectSimilar("boundary")
        XCTAssertEqual(mode.selection.count, 4)
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "sharp", select: mode.selector, mode: "mark")))
        editor.meshSelectNone()
        editor.meshSelectSimilar("sharp")
        XCTAssertEqual(mode.selection.mask, mode.mesh.sharp)
        XCTAssertGreaterThanOrEqual(mode.selection.count, 4)
        editor.setMeshElement(.face)
        let front = try XCTUnwrap(try mode.mesh.select(.faces(facing: V3(0, 0, 1))).indices.first)
        editor.meshSelect([front], mode: .replace)
        editor.meshSelectSimilar("coplanar")
        XCTAssertEqual(mode.selection.indices, [front])
        editor.meshSelectSimilar("part")
        XCTAssertEqual(mode.selection.count, 5)
        editor.meshSelect([front], mode: .replace)
        editor.meshSelectSimilar("normal")
        XCTAssertEqual(mode.selection.indices, [front])
        // A selector the core rejects reports and keeps the selection.
        XCTAssertFalse(editor.meshSelect(PolySelector(kind: "index", element: .face, indices: [400])))
        XCTAssertNotNil(editor.message)
        XCTAssertEqual(mode.selection.indices, [front])
    }

    func testSelectorSummariesReadAsWords() {
        XCTAssertEqual(PolySelector.faces(facing: V3(0, 1, 0)).summary, "faces facing +Y")
        XCTAssertEqual(PolySelector(kind: "index", element: .edge, indices: [1, 2, 3]).summary, "3 edges by number")
        XCTAssertEqual(PolySelector(kind: "loop", of: [.nearest(.edge, to: V3(0, 0.5, 0.5))]).summary, "loop through edge nearest (0.00, 0.50, 0.50)")
        XCTAssertEqual(PolySelector(kind: "union", element: .vertex, of: [.faces(facing: V3(0, 0, -1))]).summary, "vertices of faces facing −Z")
        XCTAssertEqual(PolySelector(kind: "boundary").summary, "open edges")
        XCTAssertTrue(PolySelector(kind: "grow", of: [PolySelector(kind: "index", element: .face, indices: [0])]).isIndexed)
        XCTAssertFalse(PolySelector(kind: "linked", of: [.nearest(.vertex, to: .zero)]).isIndexed)
        XCTAssertEqual(PolyEdit(kind: "bevel", select: PolySelector(kind: "sharp"), amount: 0.05, count: 3).detail, "0.05 m · 3 segments · sharp edges")
        XCTAssertEqual(PolyEdit(kind: "transform", offset: V3(0, 0.5, 0)).title, "Move")
        XCTAssertEqual(PolyEdit(kind: "subdivide", count: 2).detail, "2 levels")
        XCTAssertEqual(PolyEdit(kind: "sharp", mode: "clear").title, "Clear sharp")
        for kind in PolyEdit.kinds {
            XCTAssertNotNil(PolyEdit.titles[kind], "no title for \(kind)")
            XCTAssertNotNil(PolyEdit.symbols[kind], "no symbol for \(kind)")
        }
    }
}
#endif
