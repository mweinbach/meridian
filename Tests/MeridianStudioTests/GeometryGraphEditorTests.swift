#if os(macOS)
import Meridian
import XCTest
@testable import MeridianStudio

final class GeometryGraphEditorTests: XCTestCase {
    @MainActor func testForestStaysEditableAfterBakeRefusal() throws {
        let editor = try meshEditor(ShapeRecipe(geometry: .evergreenField))
        let live = try XCTUnwrap(editor.game.geometryStorage("crate"))
        XCTAssertEqual(live.prototypes, 1)
        XCTAssertEqual(live.instances, 4096)
        XCTAssertGreaterThan(live.drawnTriangles, GeometryGraph.maximumTriangles)
        XCTAssertFalse(editor.bakeGeometry("crate"))
        XCTAssertEqual(editor.game.geometryStorage("crate"), live)
        let state = GeometryGraphEditing(editor: editor, key: "crate")
        state.update("Sites") { $0.values["rows"] = 4 }
        XCTAssertEqual(editor.game.geometryStorage("crate")?.instances, 256)
        XCTAssertTrue(editor.bakeGeometry("crate"))
        XCTAssertNil(editor.game.geometryStorage("crate"))
        editor.undo()
        XCTAssertEqual(editor.game.geometryStorage("crate")?.instances, 256)
        editor.undo()
        XCTAssertEqual(editor.game.geometryStorage("crate"), live)
    }

    @MainActor func testUndoRestoresSharedOutputAndPointFields() throws {
        let graph = GeometryGraph(nodes: [
            "post": GeometryNode(.box),
            "curve": GeometryNode(.curvePoints, values: ["count": 5]),
            "angle": GeometryNode(.ramp),
            "rail": GeometryNode(.instance, inputs: ["mesh": "post", "points": "curve", "rotation": "angle"])
        ], output: "rail")
        let editor = try meshEditor(ShapeRecipe(geometry: graph))
        let state = GeometryGraphEditing(editor: editor, key: "crate")
        state.update("curve") { $0.values["count"] = 7 }
        XCTAssertEqual(editor.game.geometryStorage("crate")?.instances, 7)
        editor.undo()
        XCTAssertEqual(editor.game.geometryStorage("crate")?.instances, 5)
        editor.redo()
        XCTAssertEqual(editor.game.geometryStorage("crate")?.instances, 7)
        XCTAssertTrue(editor.bakeGeometry("crate"))
        XCTAssertNil(editor.game.geometryStorage("crate"))
        editor.undo()
        XCTAssertEqual(editor.game.geometryStorage("crate")?.instances, 7)
        XCTAssertEqual(editor.game.shapes["crate"]?.geometry?.nodes["rail"]?.inputs["rotation"], "angle")
    }

    @MainActor func testEditRebuildUndoRedoAndBakeUseShapeHistory() throws {
        let editor = try meshEditor(ShapeRecipe(geometry: .raisedBlock))
        let state = GeometryGraphEditing(editor: editor, key: "crate")
        let before = try editor.game.shapePolygons("crate")
        state.update("Lift") { $0.values["amount"] = 0.9 }
        XCTAssertNil(state.problem)
        let after = try editor.game.shapePolygons("crate")
        XCTAssertNotEqual(after, before)
        XCTAssertEqual(editor.game.entities["crate"]?.mesh, "crate")
        editor.undo()
        XCTAssertEqual(try editor.game.shapePolygons("crate"), before)
        editor.redo()
        XCTAssertEqual(try editor.game.shapePolygons("crate"), after)
        XCTAssertTrue(editor.bakeGeometry("crate"))
        XCTAssertEqual(editor.game.shapes["crate"]?.base, after)
        XCTAssertNil(state.live)
        editor.undo()
        XCTAssertEqual(state.live?.nodes["Lift"]?.values["amount"], 0.9)
        XCTAssertEqual(try editor.game.shapePolygons("crate"), after)
    }

    @MainActor func testBrokenWiresAreDraftsUntilFixed() throws {
        let editor = try meshEditor(ShapeRecipe(geometry: .raisedBlock))
        let state = GeometryGraphEditing(editor: editor, key: "crate")
        let original = editor.game.shapes["crate"], undo = editor.history.undo.count
        state.connect("Top", to: "Lift", port: "mesh")
        XCTAssertNotNil(state.problem)
        XCTAssertEqual(editor.game.shapes["crate"], original)
        state.connect(nil, to: "Lift", port: "mesh")
        XCTAssertNotNil(state.draft)
        XCTAssertEqual(editor.history.undo.count, undo)
        state.connect("Block", to: "Lift", port: "mesh")
        XCTAssertNil(state.draft)
        state.rename("Lift", to: "Rise")
        XCTAssertEqual(state.live?.nodes["Cap"]?.inputs["mesh"], "Rise")
        state.output("Block")
        XCTAssertEqual(try editor.game.shapePolygons("crate").faceCount, 6)
        state.remove("Block")
        XCTAssertNotNil(state.draft)
        state.discard()
        XCTAssertNotNil(state.live?.nodes["Block"])
        XCTAssertEqual(editor.history.undo.count, undo + 2)
    }

    @MainActor func testGroupEditingAndSavedLayoutChangeAllCalls() throws {
        let editor = try meshEditor(ShapeRecipe(geometry: .orchard))
        let state = GeometryGraphEditing(editor: editor, key: "crate")
        let original = try editor.game.shapePolygons("crate")
        XCTAssertEqual(Set(original.shells()).count, 13)
        state.enter("Sapling")
        state.update("Crown") { $0.values["radius"] = 0.31 }
        XCTAssertNil(state.problem)
        let changed = try editor.game.shapePolygons("crate")
        XCTAssertNotEqual(original, changed)
        state.update("Crown") { $0.position = V2(280, 160) }
        XCTAssertEqual(GeometryGraphLayout(try XCTUnwrap(state.network)).origins["Crown"], CGPoint(x: 280, y: 160))
        XCTAssertEqual(changed, try editor.game.shapePolygons("crate"))
        state.enter("")
        state.makeGroup()
        let definition = state.scope
        XCTAssertFalse(definition.isEmpty)
        state.enter("")
        state.add(.group, group: definition)
        XCTAssertNil(state.problem)
        XCTAssertEqual(try editor.game.shapePolygons("crate").bounds.high.y, changed.bounds.high.y + 1, accuracy: 1e-5)
    }
}
#endif
