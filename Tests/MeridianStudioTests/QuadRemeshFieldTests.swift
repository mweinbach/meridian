#if os(macOS)
@testable import Meridian
import XCTest
@testable import MeridianStudio

/// The Quad remesh entry of Studio's modifier list writes the same stack entry an agent would.
final class QuadRemeshFieldTests: XCTestCase {
    @MainActor func testTheToolAddsAnEntryThatRebuildsTheShapeInQuads() throws {
        let editor = try meshEditor(ShapeRecipe(kind: "sphere", radius: 0.5, segments: 32))
        editor.enterMeshEdit()
        editor.setMeshElement(.face)
        XCTAssertTrue(MeshTool.modifiers.contains { $0.id == "quadRemesh" })
        editor.runMeshTool("quadRemesh")
        XCTAssertNil(editor.message, editor.message ?? "")
        let mode = try session(editor), edit = try XCTUnwrap(mode.edits.last)
        XCTAssertEqual(edit, PolyEdit(kind: "quadRemesh", count: 600))
        XCTAssertEqual(edit.title, "Quad remesh")
        XCTAssertEqual(edit.values, "600 quads")
        XCTAssertTrue((0..<mode.mesh.faceCount).allSatisfy { mode.mesh.face($0).count == 4 })
        XCTAssertEqual(Double(mode.mesh.faceCount), 600, accuracy: 60)
        // What Studio built is what the engine function gives for the same options.
        let source = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 32).polygons()
        XCTAssertEqual(mode.mesh, try source.quadRemeshed(QuadRemeshOptions(quads: 600)))
        XCTAssertEqual(mode.mesh, try editor.game.shapePolygons("crate"))
    }

    @MainActor func testASelectionBecomesGuidesOrAFinerRegion() throws {
        // Faces: the selected top gets quads twice as fine, and the factor shows as a field.
        let editor = try meshEditor(ShapeRecipe(kind: "sphere", radius: 0.5, segments: 32))
        editor.enterMeshEdit()
        editor.setMeshElement(.face)
        XCTAssertTrue(editor.meshSelect(PolySelector(kind: "box", element: .face, low: V3(-1, 0.2, -1), high: V3(1, 1, 1))))
        let picked = try XCTUnwrap(try session(editor).selector)
        editor.runMeshTool("quadRemesh")
        XCTAssertNil(editor.message, editor.message ?? "")
        let region = try XCTUnwrap(try session(editor).edits.last)
        XCTAssertEqual(region, PolyEdit(kind: "quadRemesh", select: picked, amount: 2, count: 600))
        XCTAssertTrue(region.fields.contains { $0.id == "Finer in selection ×" })
        XCTAssertTrue(region.values.contains("2× finer"), region.values)
        // Edges: the selection is followed as guide lines, with no factor.
        let other = try meshEditor(ShapeRecipe(kind: "sphere", radius: 0.5, segments: 32))
        other.enterMeshEdit()
        other.setMeshElement(.edge)
        XCTAssertTrue(other.meshSelect(PolySelector(kind: "loop", of: [.nearest(.edge, to: V3(0.5, 0, 0))])))
        other.runMeshTool("quadRemesh")
        XCTAssertNil(other.message, other.message ?? "")
        let guided = try XCTUnwrap(try session(other).edits.last)
        XCTAssertNotNil(guided.select)
        XCTAssertNil(guided.amount)
        XCTAssertFalse(guided.fields.contains { $0.id == "Finer in selection ×" })
    }

    func testFieldWritesStayInTheRangesTheCoreValidates() throws {
        var region = PolyEdit(kind: "quadRemesh", select: .all(.face), amount: 2, count: 600)
        region.modifier.guides = [QuadRemeshGuide(points: [.zero, V3(0, 1, 0)])]
        var variants = [PolyEdit(kind: "quadRemesh", count: 600), region]
        for start in variants {
            for field in start.fields {
                if case .choice(let options, _, let set) = field.control {
                    for option in options { var next = start; set(&next, option); variants.append(next) }
                }
            }
        }
        XCTAssertGreaterThan(variants.count, 8)
        for variant in variants {
            XCTAssertNoThrow(try variant.validate(), variant.values)
            XCTAssertFalse(variant.values.isEmpty)
            for field in variant.fields {
                for extreme in [-1e12, -1, 0, 0.5, 1e12] {
                    var edit = variant
                    switch field.control {
                    case .number(_, let set): set(&edit, extreme)
                    case .integer(let range, _, let set): set(&edit, extreme < 0 ? range.lowerBound - 7 : extreme > 1 ? range.upperBound + 7 : Int(extreme))
                    case .toggle(_, let set): set(&edit, extreme > 0)
                    default: continue
                    }
                    XCTAssertNoThrow(try edit.validate(), "\(field.id) = \(extreme)")
                }
            }
        }
        // Size by edge length swaps the count for a size and back.
        var edit = PolyEdit(kind: "quadRemesh", count: 600)
        guard case .choice(_, let get, let set)? = edit.fields.first?.control else { return XCTFail("no size choice") }
        set(&edit, "edge length")
        XCTAssertNil(edit.count)
        XCTAssertEqual(edit.modifier.size, 0.1)
        XCTAssertEqual(get(edit), "edge length")
        XCTAssertEqual(edit.fields.map(\.id), ["Size by", "Edge · m", "Adaptive", "Keep sharp edges", "Sharp past · °", "Symmetry", "Carry UVs, parts and edges"])
        guard case .toggle(let getTransfer, let setTransfer)? = edit.fields.last?.control else { return XCTFail("no transfer toggle") }
        XCTAssertFalse(getTransfer(edit))
        setTransfer(&edit, true)
        XCTAssertEqual(edit.modifier.transfer, true)
        XCTAssertTrue(edit.values.contains("UVs, parts and edges carried"), edit.values)
        setTransfer(&edit, false)
        XCTAssertNil(edit.modifier.transfer)
        set(&edit, "quads")
        XCTAssertEqual(edit, PolyEdit(kind: "quadRemesh", count: 600))
        // With a mirror plane the side kept can be chosen; clearing the plane clears the side.
        var mirrored = PolyEdit(kind: "quadRemesh", count: 600)
        mirrored.axis = "x"
        guard case .choice(_, let side, let choose)? = mirrored.fields.first(where: { $0.id == "Side kept" })?.control else {
            return XCTFail("no side choice")
        }
        XCTAssertEqual(side(mirrored), "positive")
        choose(&mirrored, "average")
        XCTAssertEqual(mirrored.modifier.sides, "average")
        XCTAssertNoThrow(try mirrored.validate())
    }
}
#endif
