#if os(macOS)
@testable import Meridian
import XCTest
@testable import MeridianStudio

final class MeshModifierStackTests: XCTestCase {
    /// A crate to edit beside a cutter shape and a texture it may read.
    @MainActor private func modifierEditor() throws -> Editor {
        let editor = try meshEditor()
        try editor.game.modelShape(ShapeRecipe(kind: "box", radius: 0.3, height: 0.6), as: "cutter")
        let rail = CurveShape(splines: [Spline(.poly, points: [SplinePoint(.zero), SplinePoint(V3(0, 1, 0)), SplinePoint(V3(1, 2, 0))])],
                              bevel: CurveBevel(radius: 0.02))
        var railRecipe = ShapeRecipe(kind: "curve")
        railRecipe.curve = rail
        try editor.game.modelShape(railRecipe, as: "rail")
        editor.game.register(texture: try Texture2D(width: 2, height: 2, pixels: [V4(1, 1, 1, 1), .zero, .zero, V4(1, 1, 1, 1)]), as: "bumps")
        return editor
    }

    @MainActor func testEveryModifierToolAppendsAnEditThatValidatesAndChangesTheBox() throws {
        let top = PolySelector.faces(facing: V3(0, 1, 0))
        // A multires entry needs a sculpt with stored levels, so Sculpt mode adds it, not the mesh tool row.
        for id in PolyEdit.modifierKinds where !PolyEdit.retopologyKinds.contains(id) && id != "multires" {
            let editor = try modifierEditor()
            if id == "repair" { try editor.game.modelShape(ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [PolyEdit(kind: "delete", select: top)]), as: "crate") }
            // Every corner of a cube is as far from its centre as the others; a subdivided one casts.
            if id == "cast" { try editor.game.modelShape(ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [PolyEdit(kind: "subdivide")]), as: "crate") }
            if id == "limitedDissolve" { try editor.game.modelShape(ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4), as: "crate") }
            editor.enterMeshEdit()
            editor.setMeshElement(.face)
            if ["spin", "extrudeAlong", "extrudeAlongPath", "screw", "mask", "selection"].contains(id) { XCTAssertTrue(editor.meshSelect(top), id) }
            if id == "weld" { try editor.game.modelShape(ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [PolyEdit(kind: "split", select: top)]), as: "crate") }
            let mode = try session(editor), before = mode.mesh, count = mode.edits.count
            editor.runMeshTool(id)
            XCTAssertNil(editor.message, "\(id): \(editor.message ?? "")")
            let edit = try XCTUnwrap(mode.edits.last, id)
            XCTAssertEqual(mode.edits.count, count + 1, id)
            XCTAssertEqual(edit.kind, id)
            XCTAssertNoThrow(try edit.validate(), id)
            XCTAssertNotEqual(mode.mesh, before, "\(id) changes the mesh")
            XCTAssertEqual(mode.mesh, try editor.game.shapePolygons("crate"), id)
            XCTAssertEqual(editor.history.undo.last?.label, edit.label, id)
            XCTAssertFalse(edit.values.isEmpty, id)
            XCTAssertEqual(PolyEdit.whole.contains(id), edit.select == nil
                           && ["boolean", "decimate", "repair", "voxelRemesh", "wireframe", "weld", "weightedNormals", "edgeSplit"].contains(id), id)
        }
    }

    func testModifierFieldWritesStayInTheRangesTheCoreValidates() throws {
        var cut = PolyEdit(kind: "boolean")
        cut.modifier.operand = "cube"
        var path = PolyEdit(kind: "extrudeAlong")
        path.modifier.path = [.zero, V3(0, 1, 0)]
        let starts = [cut, PolyEdit(kind: "decimate"), PolyEdit(kind: "repair"), PolyEdit(kind: "unwrap"), PolyEdit(kind: "limitedDissolve"),
                      PolyEdit(kind: "spin"), path, PolyEdit(kind: "deform", axis: "y", mode: "twist"), PolyEdit(kind: "displace", amount: 0.1),
                      PolyEdit(kind: "mirror", axis: "x"), PolyEdit(kind: "array", count: 2), PolyEdit(kind: "solidify", amount: 0.1),
                      PolyEdit(kind: "voxelRemesh")]
            + PolyEdit.deformerKinds.map { kind in
                var edit = PolyEdit(kind: kind)
                edit.modifier.operand = kind == "shrinkwrap" ? "cube" : nil
                edit.modifier.grid = kind == "lattice" ? [2, 2, 2] : nil
                edit.modifier.offsets = kind == "lattice" ? Array(repeating: .zero, count: 8) : nil
                edit.modifier.path = kind == "curveDeform" ? [.zero, V3(1, 0, 0)] : nil
                edit.modifier.name = kind == "selection" ? "lid" : nil
                edit.mode = kind == "cast" ? "sphere" : nil
                edit.select = ["mask", "selection", "screw"].contains(kind) ? .all(.face) : nil
                edit.amount = kind == "screw" ? 0.1 : nil
                return edit
            }
        // Deform and decimate are not valid until a field is set; every other start is.
        for var start in starts {
            if start.kind == "decimate" { start.modifier.ratio = 0.5 }
            if start.kind == "deform" { start.modifier.sweep = 0.5 }
            XCTAssertNoThrow(try start.validate(), start.kind)
            // Each choice option opens its own fields; push every one of them past its limits.
            var variants = [start]
            for field in start.fields {
                if case .choice(let options, _, let set) = field.control {
                    for option in options { var next = start; set(&next, option); variants.append(next) }
                }
            }
            for variant in variants {
                XCTAssertNoThrow(try variant.validate(), "\(variant.kind) \(variant.mode ?? "")")
                for field in variant.fields {
                    for extreme in [-1e12, -1, 0, 0.5, 1e12] {
                        var edit = variant
                        switch field.control {
                        case .number(_, let set): set(&edit, extreme)
                        case .integer(let range, _, let set): set(&edit, extreme < 0 ? range.lowerBound - 7 : extreme > 1 ? range.upperBound + 7 : Int(extreme))
                        case .vector(_, let set): set(&edit, D3(repeating: extreme))
                        case .toggle(_, let set): set(&edit, extreme > 0)
                        case .seed(_, let set): set(&edit, Int(min(1e9, max(-1e9, extreme))))
                        case .points(let range, _, let set):
                            set(&edit, (0..<range.lowerBound + 1).map { V3(repeating: Float(min(1e12, max(-1e12, extreme))) * Float($0 + 1)) })
                        default: continue
                        }
                        XCTAssertNoThrow(try edit.validate(), "\(edit.kind) \(field.id) = \(extreme)")
                    }
                }
            }
        }
        XCTAssertEqual(PolyEdit(kind: "unwrap").fields.map(\.id).last, "Seams")
        XCTAssertTrue(cut.fields.contains { if case .asset(.operand, nil, _, _) = $0.control { true } else { false } })
        XCTAssertTrue(PolyEdit(kind: "displace").fields.contains { if case .asset(.texture, "Noise", _, _) = $0.control { true } else { false } })
    }

    @MainActor func testOperandChoicesLeaveOutTheShapeAndEveryShapeThatReadsIt() throws {
        let editor = try modifierEditor()
        var carve = PolyEdit(kind: "boolean")
        carve.modifier.operand = "crate"
        try editor.game.modelShape(ShapeRecipe(kind: "box", radius: 1, height: 2, edits: [carve]), as: "carved")
        carve.modifier.operand = "carved"
        carve.offset = V3(0.5, 0, 0)
        try editor.game.modelShape(ShapeRecipe(kind: "box", radius: 1, height: 2, edits: [carve]), as: "outer")
        let choices = editor.meshOperands(for: "crate")
        XCTAssertTrue(choices.contains("cutter"))
        XCTAssertTrue(choices.contains("cube"), "primitive meshes can cut too")
        for excluded in ["crate", "carved", "outer"] { XCTAssertFalse(choices.contains(excluded), excluded) }
        // From the cutter's side, everything else is fair game.
        XCTAssertTrue(Set(["crate", "carved", "outer"]).isSubset(of: editor.meshOperands(for: "cutter")))
    }

    @MainActor func testABooleanAddedAdjustedAndUndoneRestoresTheStack() throws {
        let editor = try modifierEditor()
        editor.enterMeshEdit()
        let mode = try session(editor), plain = mode.mesh, saved = editor.game.shapes["crate"]
        editor.runMeshTool("boolean")
        let cut = try XCTUnwrap(mode.edits.first)
        XCTAssertEqual(cut.modifier.operand, "cutter", "a shape is the first choice")
        XCTAssertEqual(cut.values, "difference with cutter")
        XCTAssertGreaterThan(mode.mesh.faceCount, plain.faceCount, "a corner is notched")
        editor.changeMeshEdit(0) { $0.mode = "union" }
        XCTAssertEqual(mode.edits.first?.mode, "union")
        XCTAssertEqual(editor.history.undo.count, 1, "adjusting the new boolean stays one step")
        // Behind a later edit the boolean changes as a step of its own.
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "triangulate")))
        editor.changeMeshEdit(0) { $0.modifier.operand = "sphere" }
        XCTAssertEqual(mode.edits.first?.modifier.operand, "sphere")
        XCTAssertEqual(editor.history.undo.count, 3)
        for _ in 0..<3 { editor.undo() }
        let back = try session(editor)
        XCTAssertEqual(editor.game.shapes["crate"], saved)
        XCTAssertTrue(back.edits.isEmpty)
        XCTAssertEqual(back.mesh, plain)
    }

    @MainActor func testABrokenEntryReportsOnItsRowWhileTheRestOfTheStackShows() throws {
        let editor = try modifierEditor()
        let rough = PolyEdit(kind: "displace", amount: 0.2, mode: "texture"), lift = PolyEdit(kind: "transform", offset: V3(0, 1, 0))
        var textured = rough
        textured.modifier.texture = "bumps"
        try editor.game.modelShape(ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [textured, lift]), as: "crate")
        editor.game.assets.textures["bumps"] = nil
        editor.enterMeshEdit()
        let mode = try session(editor)
        XCTAssertEqual(mode.problems.keys.sorted(), [0])
        XCTAssertEqual(mode.problem(0), "no texture named bumps")
        XCTAssertEqual(mode.mesh, try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [lift]).polygons(), "the lift still shows")
        // A change the core refuses keeps its message on that row and leaves the stack alone.
        editor.changeMeshEdit(1) { $0.offset = V3(0, 2, 0) }
        XCTAssertEqual(mode.edits[1], lift)
        XCTAssertNotNil(mode.problem(1))
        // Removing the broken entry repairs the stack.
        editor.deleteMeshEdit(0)
        XCTAssertTrue(mode.problems.isEmpty)
        XCTAssertNil(mode.problem(0))
        XCTAssertEqual(mode.edits, [lift])
    }

    @MainActor func testEditingAnOperandRebuildsTheShapesThatReadIt() throws {
        let editor = try modifierEditor()
        var carve = PolyEdit(kind: "boolean", offset: V3(1, 0, 0))
        carve.modifier.operand = "crate"
        try editor.game.modelShape(ShapeRecipe(kind: "box", radius: 1, height: 2, edits: [carve]), as: "carved")
        try editor.game.upsert(Entity(id: "carved", mesh: "carved", position: D3(0, 1, -9)))
        let before = try XCTUnwrap(editor.game.mesh("carved")), shape = try editor.game.shapePolygons("carved")
        editor.enterMeshEdit()
        XCTAssertTrue(editor.applyMeshEdit(PolyEdit(kind: "transform", scale: V3(1, 2, 1))))
        let after = try XCTUnwrap(editor.game.mesh("carved"))
        XCTAssertFalse(after === before, "the renderer uploads the dependant again")
        XCTAssertNotEqual(try editor.game.shapePolygons("carved"), shape)
        editor.undo()
        XCTAssertEqual(try editor.game.shapePolygons("carved"), shape)
    }
}
#endif
