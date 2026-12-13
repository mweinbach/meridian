import XCTest
@testable import Meridian

/// Every bit of a mesh's vertices and indices, for exact comparisons.
private func bits(_ mesh: Mesh?) -> [UInt32] {
    guard let mesh else { return [] }
    return mesh.vertices.flatMap { v in [v.position.x, v.position.y, v.position.z, v.normal.x, v.normal.y, v.normal.z,
                                         v.uv.x, v.uv.y].map(\.bitPattern) } + mesh.indices
}

final class PolyRecipeTests: XCTestCase {
    private let crate = ShapeRecipe(kind: "box", edits: [
        PolyEdit(kind: "bevel", select: PolySelector(kind: "sharp"), amount: 0.05, count: 2),
        PolyEdit(kind: "inset", select: .faces(facing: V3(0, 1, 0)), amount: 0.1),
        PolyEdit(kind: "extrude", select: .faces(facing: V3(0, 1, 0)), amount: -0.05)])

    func testPlainRecipesAreUnchanged() throws {
        let box = ShapeRecipe(kind: "box")
        XCTAssertEqual(bits(try box.build()), bits(Mesh.cube()))
        let json = String(decoding: try JSONEncoder().encode(box), as: UTF8.self)
        XCTAssertFalse(json.contains("edits") || json.contains("source") || json.contains("smoothing"), json)
        XCTAssertEqual(try JSONDecoder().decode(ShapeRecipe.self, from: Data(#"{"kind":"box"}"#.utf8)), box)
    }

    func testEditedRecipeBuildsDeterministicallyAndRoundTrips() throws {
        let a = try crate.build(), b = try crate.build()
        XCTAssertEqual(bits(a), bits(b))
        assertRenderable(a)
        let poly = try PolyMesh(Mesh.cube()).applying(crate.edits!)
        assertManifold(poly, closed: true, euler: 2)
        XCTAssertEqual(renderedVolume(a), poly.volume, accuracy: 1e-4)
        let decoded = try JSONDecoder().decode(ShapeRecipe.self, from: JSONEncoder().encode(crate))
        XCTAssertEqual(decoded, crate)
        XCTAssertEqual(bits(try decoded.build()), bits(a))
        // An empty stack still converts, so it only changes shading, not shape.
        let empty = try ShapeRecipe(kind: "box", edits: []).build()
        XCTAssertEqual(renderedVolume(empty), 1, accuracy: 1e-5)
    }

    func testRecipeErrors() throws {
        XCTAssertThrowsError(try ShapeRecipe(kind: "hair", edits: []).build())
        XCTAssertThrowsError(try ShapeRecipe(kind: "box", source: "cube").build(source: Mesh.cube()))
        XCTAssertThrowsError(try ShapeRecipe(kind: "mesh", edits: []).build(source: Mesh.cube()))
        XCTAssertThrowsError(try ShapeRecipe(kind: "mesh", source: "cube").build())
        XCTAssertThrowsError(try ShapeRecipe(kind: "box", smoothing: 4).build())
        XCTAssertThrowsError(try ShapeRecipe(kind: "box", edits: [PolyEdit](repeating: PolyEdit(kind: "flip"), count: 257)).build())
        XCTAssertThrowsError(try ShapeRecipe(kind: "box", edits: [PolyEdit(kind: "bevel", amount: -1)]).build()) {
            XCTAssertTrue("\($0)".hasPrefix("Edit 0 (bevel)"), "\($0)")
        }
        XCTAssertThrowsError(try ShapeRecipe(kind: "plane", segments: 64, edits: [PolyEdit(kind: "subdivide", count: 6)]).build())
    }

    func testEditedShapesSaveAndReloadInScenes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let tent = "v -1 0 -1\nv 1 0 -1\nv 1 0 1\nv -1 0 1\nv 0 1 0\nf 1 2 5\nf 2 3 5\nf 3 4 5\nf 4 1 5\nf 1 4 3 2\n"
        try Data(tent.utf8).write(to: root.appendingPathComponent("tent.obj"))
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "mesh", path: "tent.obj"), as: "tent", assetRoot: root)
        try game.modelShape(crate, as: "crate")
        let pole = ShapeRecipe(kind: "mesh", edits: [PolyEdit(kind: "subdivide", count: 2)], source: "cube")
        try game.modelShape(pole, as: "pebble")
        let camp = ShapeRecipe(kind: "mesh", edits: [PolyEdit(kind: "solidify", amount: 0.05)], source: "tent")
        try game.modelShape(camp, as: "camp")
        // Another shape is a source too: its polygons start the stack as they are.
        try game.modelShape(ShapeRecipe(kind: "mesh", edits: [], source: "crate"), as: "nested")
        XCTAssertEqual(try game.shapePolygons("nested"), try game.shapePolygons("crate"))
        try game.removeShape("nested")
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "mesh", edits: [], source: "missing"), as: "nothing"))
        for (i, key) in ["crate", "pebble", "camp"].enumerated() {
            try game.upsert(Entity(id: key, mesh: key, position: D3(Double(i) * 3, 1, 0)))
        }
        let data = try game.save()
        let replay = Game(terrain: false)
        try replay.load(data, assetRoot: root)
        for key in ["crate", "pebble", "camp"] {
            XCTAssertEqual(replay.shapes[key], game.shapes[key])
            XCTAssertEqual(bits(replay.mesh(key)), bits(game.mesh(key)), key)
            XCTAssertFalse(bits(game.mesh(key)).isEmpty)
        }
        XCTAssertEqual(try replay.save(), data)
        // Replacing the source file rebuilds the shapes made from it.
        try Data("v -1 0 -1\nv 1 0 -1\nv 0 0 1\nv 0 2 0\nf 1 2 4\nf 2 3 4\nf 3 1 4\nf 1 3 2\n".utf8)
            .write(to: root.appendingPathComponent("tent.obj"))
        try replay.register(SceneAsset(kind: "mesh", path: "tent.obj"), as: "tent", assetRoot: root)
        XCTAssertNotEqual(bits(replay.mesh("camp")), bits(game.mesh("camp")))
    }
}
