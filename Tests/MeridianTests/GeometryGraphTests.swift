import Foundation
import Meridian
import XCTest

final class GeometryGraphTests: XCTestCase {
    private var tower: GeometryGraph {
        GeometryGraph(nodes: [
            "base": GeometryNode(.box),
            "height": GeometryNode(.number, values: ["value": 0.25]),
            "up": GeometryNode(.normal),
            "lift": GeometryNode(.extrude, inputs: ["mesh": "base", "selection": "up", "amount": "height"]),
            "cap": GeometryNode(.setPart, inputs: ["mesh": "lift", "selection": "up"], values: ["part": 7]),
            "paint": GeometryNode(.partSelection, values: ["part": 7]),
            "crown": GeometryNode(.transform, inputs: ["mesh": "cap", "selection": "paint"], values: ["y": 0.25])
        ], output: "crown")
    }

    func testSelectionAndParametersDriveRealTopology() throws {
        var graph = tower
        let original = try graph.evaluate()
        XCTAssertTrue(original.isClosed)
        XCTAssertEqual(original.faceCount, 10)
        XCTAssertEqual(original.parts.filter { $0 == 7 }.count, 1)
        XCTAssertEqual(original.bounds.high.y, 1, accuracy: 0.00001)
        graph.nodes["height"]?.values["value"] = 1
        let raised = try graph.evaluate()
        XCTAssertEqual(raised.bounds.high.y, 1.75, accuracy: 0.00001)
        XCTAssertEqual(raised.bounds.low, original.bounds.low)
        XCTAssertEqual(original.bounds.high.y, 1, accuracy: 0.00001)
        graph.output = "base"
        XCTAssertEqual(try graph.evaluate().faceCount, 6)
    }

    func testSharedGroupRebuildsBothCallsWithSeparateParameters() throws {
        let lift = GeometryGraph(nodes: [
            "in": GeometryNode(.input), "by": GeometryNode(.parameter),
            "move": GeometryNode(.transform, inputs: ["mesh": "in", "y": "by"])
        ], output: "move")
        var graph = GeometryGraph(nodes: [
            "unit": GeometryNode(.box),
            "first": GeometryNode(.group, inputs: ["mesh": "unit"], values: ["value": 2], group: "lift"),
            "second": GeometryNode(.group, inputs: ["mesh": "unit"], values: ["value": -2], group: "lift"),
            "both": GeometryNode(.join, inputs: ["a": "first", "b": "second"])
        ], output: "both", groups: ["lift": lift])
        let result = try graph.evaluate()
        XCTAssertEqual(result.bounds.low.y, -2.5)
        XCTAssertEqual(result.bounds.high.y, 2.5)
        XCTAssertEqual(Set(result.shells()).count, 2)
        graph.groups?["lift"]?.nodes["move"]?.values["x"] = 3
        XCTAssertEqual(try graph.evaluate().bounds.low.x, 2.5)
        graph.nodes["first"]?.inputs["mesh"] = nil
        XCTAssertThrowsError(try graph.evaluate())
    }

    func testGridAndDeterministicSurfaceScatter() throws {
        var graph = GeometryGraph(nodes: [
            "pad": GeometryNode(.box, values: ["radius": 2]),
            "up": GeometryNode(.normal),
            "sites": GeometryNode(.scatter, inputs: ["mesh": "pad", "selection": "up"], values: ["seed": 3, "count": 8]),
            "marker": GeometryNode(.box, values: ["radius": 0.05, "height": 0.2]),
            "copies": GeometryNode(.instance, inputs: ["mesh": "marker", "points": "sites"])
        ], output: "copies")
        let first = try graph.evaluate()
        XCTAssertEqual(first, try graph.evaluate())
        XCTAssertEqual(first.faceCount, 8 * 6)
        XCTAssertEqual(first.bounds.low.y, 0.4, accuracy: 0.00001)
        XCTAssertEqual(first.bounds.high.y, 0.6, accuracy: 0.00001)
        graph.nodes["sites"]?.values["seed"] = 4
        XCTAssertNotEqual(first.positions, try graph.evaluate().positions)
        graph.nodes["sites"] = GeometryNode(.grid, values: ["columns": 4, "rows": 2, "spacing": 2])
        let grid = try graph.evaluate()
        XCTAssertEqual(grid.vertexCount, 8 * 8)
        XCTAssertEqual(grid.bounds.high.x, 3.05, accuracy: 0.0001)
        XCTAssertEqual(grid.bounds.low.z, -1.05, accuracy: 0.0001)
    }

    func testPersistenceLiveEntityDependantsFailureAndBake() throws {
        let game = Game(terrain: false)
        let smooth = PolyEdit(kind: "subdivide", count: 1)
        var recipe = ShapeRecipe(geometry: tower, edits: [smooth])
        try game.modelShape(recipe, as: "tower")
        try game.modelShape(ShapeRecipe(kind: "mesh", source: "tower"), as: "copy")
        try game.upsert(Entity(id: "left", mesh: "tower", position: .zero))
        try game.upsert(Entity(id: "right", mesh: "tower", position: D3(3, 0, 0)))
        let previous = try game.shapePolygons("copy")
        recipe.geometry?.nodes["height"]?.values["value"] = 1
        try game.modelShape(recipe, as: "tower")
        let now = try game.shapePolygons("tower")
        XCTAssertNotEqual(now, previous)
        XCTAssertEqual(now, try game.shapePolygons("copy"))
        XCTAssertEqual(game.meshUsers(of: "tower"), ["left", "right"])
        XCTAssertEqual(game.mesh("tower")?.indices.count, now.triangleCount * 3)
        var invalid = recipe
        invalid.geometry?.nodes["lift"]?.inputs["mesh"] = "crown"
        XCTAssertThrowsError(try game.modelShape(invalid, as: "tower"))
        XCTAssertEqual(game.shapes["tower"], recipe)
        XCTAssertEqual(try game.shapePolygons("copy"), now)

        let loaded = Game(terrain: false)
        try loaded.load(game.save())
        XCTAssertEqual(loaded.shapes["tower"]?.geometry, recipe.geometry)
        XCTAssertEqual(try loaded.shapePolygons("copy"), now)
        let base = try loaded.shapePolygons("tower", upTo: 0)
        try loaded.applyShapeEdits("tower", upTo: 0)
        XCTAssertEqual(loaded.shapes["tower"]?.kind, "polygons")
        XCTAssertNil(loaded.shapes["tower"]?.geometry)
        XCTAssertEqual(loaded.shapes["tower"]?.base, base)
        XCTAssertEqual(loaded.shapes["tower"]?.edits, [smooth])
        XCTAssertEqual(try loaded.shapePolygons("tower"), now)
        XCTAssertEqual(try loaded.shapePolygons("copy"), now)
        XCTAssertEqual(loaded.entities["left"]?.mesh, "tower")
    }

    func testOldRecipesAndGraphRoundTrip() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(ShapeRecipe.self, from: Data(#"{"kind":"box"}"#.utf8))
        XCTAssertNil(old.geometry)
        XCTAssertEqual(try old.build().indices.count, 36)
        var recipe = ShapeRecipe(geometry: tower)
        recipe.geometry?.nodes["base"]?.position = V2(30, 40)
        let data = try JSONEncoder().encode(recipe)
        XCTAssertEqual(try decoder.decode(ShapeRecipe.self, from: data), recipe)
        recipe.kind = "box"
        XCTAssertThrowsError(try recipe.build())
        XCTAssertThrowsError(try ShapeRecipe(kind: "geometry").build())
        let typo = #"{"nodes":{"base":{"kind":"box","raduis":1}},"output":"base"}"#
        XCTAssertThrowsError(try decoder.decode(GeometryGraph.self, from: Data(typo.utf8)))
    }

    func testBadConnectionsCyclesAndUnknownParameters() throws {
        func reject(_ modify: (inout GeometryGraph) -> Void, _ text: String, line: UInt = #line) {
            var graph = tower
            modify(&graph)
            XCTAssertThrowsError(try graph.evaluate(), line: line) { error in
                XCTAssertTrue(String(describing: error).localizedCaseInsensitiveContains(text), "\(error)", line: line)
            }
        }
        reject({ $0.output = "up" }, "mesh")
        reject({ $0.nodes["lift"]?.inputs["mesh"] = "missing" }, "missing")
        reject({ $0.nodes["lift"]?.inputs["mesh"] = "height" }, "mesh")
        reject({ $0.nodes["lift"]?.inputs["mesh"] = nil }, "mesh")
        reject({ $0.nodes["lift"]?.inputs["mesh"] = "crown" }, "cycle")
        reject({ $0.nodes["height"]?.values["typo"] = 1 }, "typo")
        reject({ $0.nodes["base"]?.values["radius"] = .nan }, "radius")
        reject({ $0.nodes["lost"] = GeometryNode(.multiply, inputs: ["a": "lost"]) }, "cycle")
        reject({ $0.nodes["base"] = GeometryNode(.group, group: "unknown") }, "group")
        reject({ $0.groups = ["loop": GeometryGraph(nodes: ["call": GeometryNode(.group, group: "loop")], output: "call")] }, "cycle")
        reject({ $0.nodes["base"] = GeometryNode(.plane, inputs: ["segments": "height"]) }, "segments")
    }

    func testBudgetsStopGrowthBeforeRealisingCopiesOrSubdivisions() throws {
        var graph = GeometryGraph(nodes: [
            "tile": GeometryNode(.box),
            "sites": GeometryNode(.grid, values: ["columns": 4096, "rows": 4096]),
            "batch": GeometryNode(.instance, inputs: ["mesh": "tile", "points": "sites"])
        ], output: "batch")
        XCTAssertThrowsError(try graph.evaluate()) { XCTAssertTrue("\($0)".contains("point budget")) }
        graph.nodes["sites"] = GeometryNode(.grid, values: ["columns": 64, "rows": 64])
        graph.nodes["tile"] = GeometryNode(.plane, values: ["segments": 5])
        XCTAssertThrowsError(try graph.evaluate()) { XCTAssertTrue("\($0)".contains("triangle budget")) }
        graph.nodes["smooth"] = GeometryNode(.subdivide, inputs: ["mesh": "tile"], values: ["levels": 4])
        graph.nodes["tile"] = GeometryNode(.plane, values: ["segments": 14])
        graph.output = "smooth"
        XCTAssertThrowsError(try graph.evaluate()) { XCTAssertTrue("\($0)".contains("triangle budget")) }
        let nodes = Dictionary(uniqueKeysWithValues: (0...GeometryGraph.maximumNodes).map { ("n\($0)", GeometryNode(.box)) })
        XCTAssertThrowsError(try GeometryGraph(nodes: nodes, output: "n0").validate())
    }
}
