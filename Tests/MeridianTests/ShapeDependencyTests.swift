import XCTest
@testable import Meridian

final class ShapeDependencyTests: XCTestCase {
    private func box(_ size: Float = 1, edits: [PolyEdit]? = nil) -> ShapeRecipe {
        ShapeRecipe(kind: "box", radius: size / 2, height: size, edits: edits)
    }

    private func cut(_ operand: String, offset: V3 = V3(0.5, 0.5, 0.5)) -> PolyEdit {
        var edit = PolyEdit(kind: "boolean", offset: offset, mode: "difference")
        edit.modifier.operand = operand
        return edit
    }

    /// cutter → block → slab, each read as a boolean operand; slab is drawn by an entity.
    private func scene() throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(box(), as: "cutter")
        try game.modelShape(box(edits: [cut("cutter")]), as: "block")
        try game.modelShape(box(3, edits: [cut("block", offset: .zero)]), as: "slab")
        try game.upsert(Entity(id: "prop", mesh: "slab", position: .zero))
        return game
    }

    func testOperandChangesRebuildReadersInOrder() throws {
        let game = try scene()
        XCTAssertEqual(try game.shapePolygons("block").volume, 0.875, accuracy: 1e-5)
        XCTAssertEqual(game.shapeDependants(of: "cutter"), ["block", "slab"])
        try game.modelShape(box(1.5), as: "cutter")
        XCTAssertEqual(try game.shapePolygons("block").volume, 1 - 0.75 * 0.75 * 0.75, accuracy: 1e-5)
        XCTAssertEqual(try game.shapePolygons("slab").volume, 27 - (1 - 0.421875), accuracy: 1e-4)
        XCTAssertEqual(game.assets.meshes["slab"]?.indices.count, try game.shapePolygons("slab").triangleCount * 3)
        // A cutter that would swallow the block is refused, and nothing changes.
        XCTAssertThrowsError(try game.modelShape(box(4), as: "cutter")) { error in
            XCTAssertTrue("\(error)".contains("Shape block, which reads cutter, no longer builds"), "\(error)")
        }
        XCTAssertEqual(try game.shapePolygons("cutter").volume, 1.5 * 1.5 * 1.5, accuracy: 1e-4)
    }

    func testCyclesAndMissingOperandsAreRefusedByName() throws {
        let game = try scene()
        XCTAssertThrowsError(try game.modelShape(box(edits: [cut("slab")]), as: "cutter")) { error in
            XCTAssertTrue("\(error)".contains("cutter → slab → block → cutter"), "\(error)")
        }
        XCTAssertThrowsError(try game.modelShape(box(edits: [cut("loop")]), as: "loop")) { error in
            XCTAssertTrue("\(error)".contains("Shape loop reads itself"), "\(error)")
        }
        XCTAssertThrowsError(try game.modelShape(box(edits: [cut("nothing")]), as: "lonely")) { error in
            XCTAssertTrue("\(error)".contains("nothing"), "\(error)")
        }
        XCTAssertNil(game.assets.shapes["lonely"])
        XCTAssertEqual(game.assets.shapes["cutter"], box())
        // A saved scene with a cycle fails to load, naming it.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: try game.save()) as? [String: Any])
        var shapes = try XCTUnwrap(json["shapes"] as? [String: Any])
        var cutter = try XCTUnwrap(shapes["cutter"] as? [String: Any])
        cutter["edits"] = [["kind": "boolean", "operand": "block", "offset": [0.5, 0.5, 0.5]]]
        shapes["cutter"] = cutter
        json["shapes"] = shapes
        let broken = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try Game(terrain: false).load(broken)) { error in
            XCTAssertTrue("\(error)".contains("block → cutter → block"), "\(error)")
        }
    }

    func testSaveReloadRebuildsTheSameMeshes() throws {
        let game = try scene()
        let saved = try game.save()
        let copy = Game(terrain: false)
        PolyStackCache.shared.removeAll()
        try copy.load(saved)
        for key in ["cutter", "block", "slab"] { XCTAssertEqual(copy.assets.meshes[key].map(StackDigest.init), game.assets.meshes[key].map(StackDigest.init), key) }
        XCTAssertEqual(try copy.save(), saved)
        // Scenes that use none of this save without any of the new fields.
        let plain = Game(terrain: false)
        try plain.modelShape(box(edits: [PolyEdit(kind: "bevel", amount: 0.1)]), as: "plain")
        let text = String(decoding: try plain.save(), as: UTF8.self)
        for field in ["operand", "sourcePart", "sweep", "seams"] { XCTAssertFalse(text.contains(field), field) }
    }

    func testRenameUpdatesReadersAndEntities() throws {
        let game = try scene()
        let before = game.assets.meshes["slab"].map(StackDigest.init)
        try game.renameShape("block", to: "carved")
        XCTAssertNil(game.assets.shapes["block"])
        XCTAssertNil(game.assets.meshes["block"])
        XCTAssertEqual(game.assets.shapes["slab"]?.edits?.first?.modifier.operand, "carved")
        XCTAssertEqual(game.assets.meshes["slab"].map(StackDigest.init), before)
        try game.renameShape("slab", to: "plinth")
        XCTAssertEqual(game.entities["prop"]?.mesh, "plinth")
        try game.renameShape("cutter", to: "knife")
        XCTAssertEqual(game.assets.shapes["carved"]?.edits?.first?.modifier.operand, "knife")
        XCTAssertEqual(game.shapeDependants(of: "knife"), ["carved", "plinth"])
        XCTAssertThrowsError(try game.renameShape("knife", to: "carved")) { error in
            XCTAssertTrue("\(error)".contains("already exists"), "\(error)")
        }
        XCTAssertThrowsError(try game.renameShape("ghost", to: "spirit"))
    }

    func testRemoveRefusesWhileReadAndNamesTheReaders() throws {
        let game = try scene()
        XCTAssertThrowsError(try game.removeShape("cutter")) { error in
            XCTAssertTrue("\(error)".contains("shapes block"), "\(error)")
        }
        XCTAssertThrowsError(try game.removeShape("slab")) { error in
            XCTAssertTrue("\(error)".contains("entities prop"), "\(error)")
        }
        _ = game.remove("prop")
        try game.removeShape("slab")
        try game.removeShape("block")
        try game.removeShape("cutter")
        XCTAssertTrue(game.assets.shapes.isEmpty)
    }

    func testModelPartSourceAndOperand() throws {
        let game = Game(terrain: false)
        let cube = try box().build(), small = try box(0.5).build()
        game.register(model: Model(parts: [.init(mesh: cube, material: Material(), materialName: "Body"),
                                           .init(mesh: small, material: Material(), materialName: "Knob")]), as: "kit")
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "mesh", source: "kit"), as: "whole")) { error in
            XCTAssertTrue("\(error)".contains("Body") && "\(error)".contains("Knob"), "\(error)")
        }
        var knob = ShapeRecipe(kind: "mesh", source: "kit")
        knob.sourcePart = .name("Knob")
        try game.modelShape(knob, as: "knob")
        XCTAssertEqual(try game.shapePolygons("knob").volume, 0.125, accuracy: 1e-6)
        knob.sourcePart = .index(0)
        try game.modelShape(knob, as: "body")
        XCTAssertEqual(try game.shapePolygons("body").volume, 1, accuracy: 1e-6)
        knob.sourcePart = .name("Lid")
        XCTAssertThrowsError(try game.modelShape(knob, as: "lid")) { error in
            XCTAssertTrue("\(error)".contains("Lid"), "\(error)")
        }
        var edit = cut("kit", offset: V3(0.5, 0.5, 0.5))
        edit.modifier.operandPart = .name("Body")
        try game.modelShape(box(edits: [edit]), as: "notched")
        XCTAssertEqual(try game.shapePolygons("notched").volume, 0.875, accuracy: 1e-5)
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "box", source: nil) .withPart(.index(0)), as: "bad"))
    }
}

private extension ShapeRecipe {
    func withPart(_ part: ModelPartReference) -> ShapeRecipe {
        var copy = self
        copy.sourcePart = part
        return copy
    }
}
