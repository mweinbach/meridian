import XCTest
@testable import Meridian

final class PolyApplyTests: XCTestCase {
    /// Lifted cap, an n-gon from a dissolve, creases, sharp edges, a second part and unwrapped UVs.
    private let stack: [PolyEdit] = {
        var unwrap = PolyEdit(kind: "unwrap", mode: "angle")
        unwrap.modifier.resolution = 256
        return [
            PolyEdit(kind: "extrude", select: .faces(facing: V3(0, 1, 0)), amount: 0.4),
            PolyEdit(kind: "subdivideEdges", select: PolySelector(kind: "normal", element: .edge, direction: V3(0, 1, 0)), count: 2),
            PolyEdit(kind: "crease", select: PolySelector(kind: "sharp", angle: 1), amount: 0.6),
            PolyEdit(kind: "sharp", select: PolySelector(kind: "sharp", angle: 1), mode: "mark"),
            PolyEdit(kind: "part", select: .faces(facing: V3(0, -1, 0)), part: 3),
            unwrap,
            PolyEdit(kind: "subdivide", count: 1),
        ]
    }()

    private func scene() throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "box", edits: stack, smoothing: 0.4), as: "crate")
        try game.upsert(Entity(id: "Crate", mesh: "crate", position: .zero))
        return game
    }

    func testApplyingKeepsEveryAttributeAndTheBuiltMesh() throws {
        for count in [stack.count, 6, 0] {
            let game = try scene()
            let full = try game.shapePolygons("crate"), prefix = try game.shapePolygons("crate", upTo: count)
            let built = StackDigest(try XCTUnwrap(game.mesh("crate")))
            try game.applyShapeEdits("crate", upTo: count)
            let recipe = try XCTUnwrap(game.shapes["crate"])
            XCTAssertEqual(recipe.kind, "polygons")
            XCTAssertEqual(recipe.base, prefix, "\(count): the base is the prefix exactly")
            XCTAssertEqual(recipe.edits?.count ?? 0, stack.count - count)
            XCTAssertEqual(recipe.smoothing, 0.4)
            XCTAssertEqual(try game.shapePolygons("crate"), full)
            XCTAssertEqual(StackDigest(try XCTUnwrap(game.mesh("crate"))), built, "\(count): the render mesh is unchanged")
        }
        let base = try XCTUnwrap(try scene().shapePolygons("crate", upTo: 6))
        XCTAssertTrue((0..<base.faceCount).contains { base.face($0).count > 4 }, "an n-gon is kept")
        XCTAssertTrue(base.creases.contains(0.6))
        XCTAssertTrue(base.sharp.contains(true))
        XCTAssertTrue(base.parts.contains(3))
        XCTAssertTrue(base.uvs.contains { $0 != .zero })
    }

    func testAppliedShapeSavesCompactlyAndLoadsBitForBit() throws {
        let game = try scene()
        let before = StackDigest(try XCTUnwrap(game.mesh("crate")))
        try game.applyShapeEdits("crate", upTo: 6)
        let saved = try game.save()
        let copy = Game(terrain: false)
        PolyStackCache.shared.removeAll()
        try copy.load(saved)
        XCTAssertEqual(copy.shapes["crate"], game.shapes["crate"])
        XCTAssertEqual(StackDigest(try XCTUnwrap(copy.mesh("crate"))), before)
        XCTAssertEqual(try copy.save(), saved)
        // On curved geometry every coordinate needs its full digits as text.
        let base = try ShapeRecipe(kind: "sphere", segments: 24, edits: [PolyEdit(kind: "subdivide")]).polygons()
        let encoded = try JSONEncoder().encode(base)
        let numbers = try JSONEncoder().encode([base.positions.flatMap { [$0.x, $0.y, $0.z] }, base.uvs.flatMap { [$0.x, $0.y] }])
        XCTAssertLessThan(encoded.count, numbers.count, "binary arrays, smaller than the positions and UVs alone as JSON numbers")
        // A mesh without UVs, parts, creases or sharp edges writes only three arrays.
        let quad = try PolyMesh(positions: [V3(0, 0, 0), V3(1, 0, 0), V3(1, 0, 1), V3(0, 0, 1)], faces: [[0, 3, 2, 1]])
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(quad)) as? [String: Any]
        XCTAssertEqual(plain?.keys.sorted(), ["corners", "faces", "positions"])
    }

    func testDamagedBasePolygonsAreRefused() throws {
        let good = try JSONSerialization.jsonObject(with: JSONEncoder().encode(try scene().shapePolygons("crate", upTo: 6))) as! [String: Any]
        func decode(_ change: (inout [String: Any]) -> Void) throws -> PolyMesh {
            var json = good
            change(&json)
            return try JSONDecoder().decode(PolyMesh.self, from: JSONSerialization.data(withJSONObject: json))
        }
        XCTAssertNoThrow(try decode { _ in })
        XCTAssertThrowsError(try decode { $0["faces"] = PolyMesh.pack([UInt32(3)]) })
        XCTAssertThrowsError(try decode { $0["corners"] = "not base64" })
        XCTAssertThrowsError(try decode { $0["sharp"] = PolyMesh.pack([UInt32(0), UInt32(0)]) })
        XCTAssertThrowsError(try decode { $0["creases"] = PolyMesh.pack([UInt32(0), UInt32(1), Float(2).bitPattern]) })
        XCTAssertThrowsError(try decode { $0["positions"] = PolyMesh.pack([Float.nan.bitPattern, 0, 0]) })
        XCTAssertThrowsError(try ShapeRecipe(kind: "polygons").polygons(), "the kind needs its base")
        var stray = ShapeRecipe(kind: "box")
        stray.base = try PolyMesh(Mesh.cube())
        XCTAssertThrowsError(try stray.polygons(), "and only it carries one")
    }

    func testAPlainPrimitiveHasNoStackToApply() throws {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "sphere"), as: "ball")
        XCTAssertThrowsError(try game.applyShapeEdits("ball"))
        XCTAssertThrowsError(try game.applyShapeEdits("ghost"))
        XCTAssertThrowsError(try game.applyShapeEdits("ball", upTo: 3))
        XCTAssertEqual(game.shapes["ball"], ShapeRecipe(kind: "sphere"))
    }

    func testAppliedShapeExportsItsPolygonsToUSD() throws {
        let game = try scene()
        try game.applyShapeEdits("crate", upTo: 6)
        var options = USDExportOptions()
        options.polygons = true
        let stage = try USDParser.parse(Data(try game.exportUSD(options).layer.utf8))
        let mesh = try XCTUnwrap(stage.index["/World/Crate"]?.children.first { $0.type == "Mesh" })
        XCTAssertEqual(mesh.attributes["faceVertexCounts"]?.value?.integers.count, try game.shapePolygons("crate").faceCount)
        XCTAssertNotNil(mesh.attributes["creaseIndices"])
    }
}
