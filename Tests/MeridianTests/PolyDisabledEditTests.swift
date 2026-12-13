import XCTest
@testable import Meridian

final class PolyDisabledEditTests: XCTestCase {
    override func tearDown() { PolyStackCache.shared.isEnabled = true }

    private let top = PolySelector.faces(facing: V3(0, 1, 0))

    private func off(_ edit: PolyEdit) -> PolyEdit {
        var edit = edit
        edit.disabled = true
        return edit
    }

    func testDisabledEntryIsSkippedByBuildAndPrefixAndKeepsItsPlace() throws {
        let extrude = PolyEdit(kind: "extrude", select: top, amount: 0.5), bevel = PolyEdit(kind: "bevel", amount: 0.05)
        let skipped = ShapeRecipe(kind: "box", edits: [off(extrude), bevel])
        let plain = try ShapeRecipe(kind: "box", edits: [bevel]).polygons()
        XCTAssertEqual(try skipped.polygons(), plain)
        XCTAssertEqual(try skipped.polygons(upTo: 1), try ShapeRecipe(kind: "box").polygons())
        XCTAssertEqual(StackDigest(try skipped.build()), StackDigest(try ShapeRecipe(kind: "box", edits: [bevel]).build()))
        XCTAssertEqual(try PolyMesh(Mesh.cube()).applying([off(extrude), bevel]), try PolyMesh(Mesh.cube()).applying([bevel]))
        XCTAssertNotEqual(try ShapeRecipe(kind: "box", edits: [extrude, bevel]).polygons(), plain, "enabled, it runs")
        // A disabled entry is still checked, so a broken one cannot hide in the stack.
        XCTAssertThrowsError(try ShapeRecipe(kind: "box", edits: [off(PolyEdit(kind: "bevel", count: 99))]).polygons())
        // A leading repair that is off does not mend the source either.
        let repaired = ShapeRecipe(kind: "mesh", edits: [off(PolyEdit(kind: "repair")), bevel], source: "cube")
        XCTAssertEqual(try repaired.polygons(source: Mesh.cube()), plain)
    }

    func testTurningAnEntryOffReusesTheCachedPrefixAndMatchesAnUncachedBuild() throws {
        let cache = PolyStackCache.shared
        cache.removeAll()
        let subdivide = PolyEdit(kind: "subdivide", count: 2), bevel = PolyEdit(kind: "bevel", amount: 0.05)
        let on = try ShapeRecipe(kind: "box", edits: [subdivide, bevel]).polygons()
        XCTAssertEqual(cache.misses, 3)
        let skipped = try ShapeRecipe(kind: "box", edits: [subdivide, off(bevel)]).polygons()
        XCTAssertEqual(cache.hits, 1, "the subdivided prefix is the whole answer")
        XCTAssertEqual(cache.misses, 3, "nothing ran")
        XCTAssertEqual(skipped, try ShapeRecipe(kind: "box", edits: [subdivide]).polygons())
        cache.isEnabled = false
        XCTAssertEqual(try ShapeRecipe(kind: "box", edits: [subdivide, off(bevel)]).polygons(), skipped)
        XCTAssertEqual(try ShapeRecipe(kind: "box", edits: [subdivide, bevel]).polygons(), on)
    }

    func testSavedOnlyWhenTrueAndOlderScenesEncodeAsBefore() throws {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "box", edits: [PolyEdit(kind: "bevel", amount: 0.05), PolyEdit(kind: "subdivide")]), as: "plain")
        let saved = try game.save(), text = String(decoding: saved, as: UTF8.self)
        for field in ["disabled", "\"base\""] { XCTAssertFalse(text.contains(field), field) }
        let copy = Game(terrain: false)
        try copy.load(saved)
        XCTAssertEqual(try copy.save(), saved)
        let encoded = String(decoding: try JSONEncoder().encode(off(PolyEdit(kind: "flip"))), as: UTF8.self)
        XCTAssertTrue(encoded.contains("\"disabled\":true"), encoded)
        XCTAssertEqual(try JSONDecoder().decode(PolyEdit.self, from: Data(encoded.utf8)), off(PolyEdit(kind: "flip")))
        let explicit = try JSONDecoder().decode(PolyEdit.self, from: Data(#"{"kind":"flip","disabled":false}"#.utf8))
        XCTAssertEqual(explicit, PolyEdit(kind: "flip"))
    }

    func testLaterIndexSelectorThatNoLongerFitsNamesItselfAndTheSceneKeepsItsStack() throws {
        let game = Game(terrain: false)
        let extrude = PolyEdit(kind: "extrude", select: top, amount: 0.5)
        let paint = PolyEdit(kind: "part", select: PolySelector(kind: "index", element: .face, indices: [9]), part: 2)
        let stack = ShapeRecipe(kind: "box", edits: [extrude, paint])
        try game.modelShape(stack, as: "block")
        var turned = stack
        turned.edits![0].disabled = true
        XCTAssertThrowsError(try game.modelShape(turned, as: "block")) { error in
            XCTAssertTrue("\(error)".hasPrefix("Edit 1 (part): "), "\(error)")
        }
        XCTAssertEqual(game.shapes["block"], stack)
        XCTAssertEqual(try game.shapePolygons("block").parts.filter { $0 == 2 }.count, 1)
    }

    func testBooleanThatIsOffStillCountsAsADependency() throws {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "box"), as: "cutter")
        var cut = PolyEdit(kind: "boolean", offset: V3(0.5, 0.5, 0.5))
        cut.modifier.operand = "cutter"
        try game.modelShape(ShapeRecipe(kind: "box", edits: [off(cut)]), as: "block")
        XCTAssertEqual(try game.shapePolygons("block").volume, 1, accuracy: 1e-5)
        XCTAssertEqual(game.shapeDependants(of: "cutter"), ["block"])
        XCTAssertThrowsError(try game.removeShape("cutter"))
    }

    func testUSDCageEndsBeforeTheLastEnabledEntry() throws {
        func layer(_ edits: [PolyEdit]) throws -> USDPrim {
            let game = Game(seed: 1, terrain: false)
            try game.modelShape(ShapeRecipe(kind: "box", edits: edits), as: "Pillow")
            try game.upsert(Entity(id: "Pillow", mesh: "Pillow", position: D3(0, 1, 0)))
            var options = USDExportOptions()
            options.polygons = true; options.subdivision = true
            let stage = try USDParser.parse(Data(try game.exportUSD(options).layer.utf8))
            return try XCTUnwrap(stage.index["/World/Pillow"]?.children.first { $0.type == "Mesh" })
        }
        let crease = PolyEdit(kind: "crease", select: PolySelector(kind: "index", element: .edge, indices: [0]), amount: 1)
        let cage = try layer([crease, PolyEdit(kind: "subdivide", count: 2), off(PolyEdit(kind: "bevel", amount: 0.05))])
        XCTAssertEqual(cage.attributes["subdivisionScheme"]?.value?.text, "catmullClark")
        XCTAssertEqual(cage.attributes["meridian:subdivisionLevels"]?.value?.number, 2)
        XCTAssertEqual(cage.attributes["faceVertexCounts"]?.value?.integers.count, 6)
        let flat = try layer([crease, off(PolyEdit(kind: "subdivide", count: 2))])
        XCTAssertEqual(flat.attributes["subdivisionScheme"]?.value?.text, "none")
        XCTAssertEqual(flat.attributes["faceVertexCounts"]?.value?.integers.count, 6, "the skipped subdivision is not written")
    }
}
