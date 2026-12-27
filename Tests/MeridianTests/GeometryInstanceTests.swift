import Foundation
@testable import Meridian
import XCTest
#if canImport(MetalKit)
import MetalKit
#endif

final class GeometryInstanceTests: XCTestCase {
    private func railing() -> GeometryGraph {
        GeometryGraph(nodes: [
            "post": GeometryNode(.box),
            "path": GeometryNode(.curvePoints, values: ["count": 5, "bz": 0, "cz": 0]),
            "size": GeometryNode(.ramp, values: ["start": 1, "end": 3]),
            "turn": GeometryNode(.ramp, values: ["end": .pi / 2]),
            "paint": GeometryNode(.tint, values: ["g": 0, "b": 0, "endR": 0, "endG": 0]),
            "bob": GeometryNode(.wave, values: ["amplitude": 0.5, "cycles": 0]),
            "row": GeometryNode(.instance, inputs: [
                "mesh": "post", "points": "path", "size": "size", "rotation": "turn", "color": "paint", "motion": "bob"
            ])
        ], output: "row")
    }

    private func batch(_ graph: GeometryGraph) throws -> GeometryBatch {
        guard case .instances(let groups) = try graph.evaluateOutput() else {
            throw ModelingError("Expected live instances")
        }
        XCTAssertEqual(groups.count, 1)
        return try XCTUnwrap(groups.first)
    }

    func testCurveFieldInterpolationAndClock() throws {
        let graph = railing()
        let row = try batch(graph).placements
        XCTAssertEqual(row.count, 5)
        for (i, point) in row.enumerated() {
            let t = Float(i) / 4
            XCTAssertEqual(point.position.x, -3 + 6 * t, accuracy: 0.0001)
            XCTAssertEqual(point.scale, 1 + 2 * t, accuracy: 0.0001)
            XCTAssertEqual(point.rotation, t * Float.pi / 2, accuracy: 0.0001)
            XCTAssertEqual(point.color, V3(1 - t, 0, t))
            XCTAssertEqual(point.offset(atTick: 15).y, 0.5, accuracy: 0.0001)
            XCTAssertEqual(point.offset(atTick: 60).y, 0, accuracy: 0.0001)
        }
        var bent = graph
        bent.nodes["path"]?.values["bz"] = 2
        bent.nodes["path"]?.values["cz"] = 2
        XCTAssertEqual(try batch(bent).placements[2].position.z, 1.5, accuracy: 0.001)
        XCTAssertEqual(row, try batch(graph).placements)
    }

    func testMaskDoesNotReseedSurvivorsAndTypesAreChecked() throws {
        var graph = railing()
        graph.nodes["turn"] = GeometryNode(.randomField, values: ["seed": 930])
        graph.nodes["row"]?.values = ["seed": 9, "variation": 0.4, "yaw": 1]
        let all = try batch(graph).placements
        graph.nodes["range"] = GeometryNode(.interval, values: ["low": 0.25, "high": 0.75])
        graph.nodes["row"]?.inputs["mask"] = "range"
        XCTAssertEqual(try batch(graph).placements, Array(all[1...3]))
        graph.nodes["turn"]?.values["seed"] = 931
        let changed = try batch(graph).placements
        XCTAssertNotEqual(changed[0].rotation, all[1].rotation)
        XCTAssertEqual(changed.map(\.scale), Array(all[1...3]).map(\.scale))
        graph.nodes["row"]?.inputs["size"] = "paint"
        XCTAssertThrowsError(try graph.validate()) { XCTAssertTrue("\($0)".contains("field")) }
        graph.nodes["row"]?.inputs["size"] = "size"
        graph.nodes["range"]?.values["high"] = 0
        XCTAssertThrowsError(try graph.evaluateOutput())
    }

    func testRealizeBeforeTopologyAndOldSnapshots() throws {
        var graph = railing()
        let live = try graph.evaluateOutput()
        graph.nodes["edit"] = GeometryNode(.setPart, inputs: ["mesh": "row"], values: ["part": 7])
        graph.output = "edit"
        XCTAssertThrowsError(try graph.evaluateOutput()) { XCTAssertTrue("\($0)".contains("realize")) }
        graph.nodes["freeze"] = GeometryNode(.realize, inputs: ["mesh": "row"], values: ["tick": 15])
        graph.nodes["edit"]?.inputs["mesh"] = "freeze"
        XCTAssertTrue(try graph.evaluate().parts.allSatisfy { $0 == 7 })
        graph.output = "freeze"
        XCTAssertEqual(try graph.evaluate(), try live.realized(atTick: 15))
        XCTAssertNotEqual(try graph.evaluate(), try live.realized())
        graph.nodes["row"] = GeometryNode(.instance, inputs: ["mesh": "post", "points": "path"])
        graph.nodes["edit"]?.inputs["mesh"] = "row"
        graph.output = "edit"
        XCTAssertEqual(try graph.evaluate().faceCount, 30)
    }

    func testGroupsAndJoinPreservePlacementsAcrossSaveRenameAndBake() throws {
        let passthrough = GeometryGraph(nodes: ["source": GeometryNode(.input)], output: "source")
        var graph = railing()
        graph.groups = ["rail": passthrough]
        graph.nodes["group"] = GeometryNode(.group, inputs: ["mesh": "row"], group: "rail")
        graph.nodes["both"] = GeometryNode(.join, inputs: ["a": "post", "b": "group"])
        graph.output = "both"
        guard case .instances(let result) = try graph.evaluateOutput() else { return XCTFail("Group realized a live mesh") }
        XCTAssertEqual(result.map { $0.placements.count }, [1, 5])
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(geometry: graph), as: "rail")
        try game.upsert(Entity(id: "fence", mesh: "rail", position: D3(0, 0, -9)))
        let initial = try XCTUnwrap(game.geometryStorage("rail"))
        XCTAssertEqual(initial.prototypes, 1, "The source and every placement read the same node")
        let saved = try game.save()
        let opened = Game(terrain: false)
        try opened.load(saved)
        XCTAssertEqual(opened.geometryStorage("rail"), initial)
        XCTAssertEqual(opened.shapes["rail"]?.geometry, graph)
        XCTAssertEqual(try opened.shapePolygons("rail"), try graph.evaluate())
        try opened.renameShape("rail", to: "walk")
        XCTAssertNil(opened.geometryStorage("rail"))
        XCTAssertEqual(opened.geometryStorage("walk"), initial)
        XCTAssertEqual(opened.entities["fence"]?.mesh, "walk")
        try opened.applyShapeEdits("walk", upTo: 0)
        XCTAssertNil(opened.geometryStorage("walk"))
        XCTAssertEqual(opened.shapes["walk"]?.base, try graph.evaluate())
        XCTAssertEqual(opened.mesh("walk")?.indexCount, initial.drawnTriangles * 3)
    }

    func testDrawsShareSourceAndMatchRealizedVerticesAtWorldScale() throws {
        let graph = railing()
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(geometry: graph), as: "rail")
        let eye = D3(1e10, 0, -1e10)
        let entity = Entity(id: "fence", mesh: "rail", position: eye + D3(0, 0, -8), yaw: 0.5)
        try game.upsert(entity)
        let draws = game.draws(for: entity, eye: eye)
        XCTAssertEqual(draws.count, 5)
        let source = try XCTUnwrap(draws.first?.mesh)
        XCTAssertTrue(draws.allSatisfy { $0.mesh === source })
        let product = try graph.evaluateOutput()
        let realized = try product.realized()
        let parent = Draw(mesh: source, material: Material(), offset: V3(0, 0, -8), yaw: 0.5)
        let prototype = try batch(graph).source
        for (index, draw) in draws.enumerated() {
            for (j, vertex) in prototype.positions.enumerated() {
                let expected = parent.transform(realized.positions[index * prototype.vertexCount + j])
                let difference = draw.transform(vertex) - expected
                XCTAssertLessThan((difference * difference).sum(), 1e-8)
            }
        }
        XCTAssertEqual(draws[0].material.color, entity.color * V3(1, 0, 0))
        XCTAssertEqual(Draw.geometryRun(in: draws, from: 0), 0..<5)
        game.step(ticks: 15)
        XCTAssertEqual(try game.shapePolygons("rail"), try product.realized(atTick: 15))
        let moved = game.draws(for: entity, eye: eye)
        XCTAssertEqual(moved[0].offset.y - draws[0].offset.y, 0.5, accuracy: 0.0001)
        XCTAssertTrue(moved[0].mesh === source)
    }

    func testWorldStreamingPreservesLiveInstanceTransformsAcrossTicks() throws {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(geometry: railing()), as: "rail")
        var fence = Entity(id: "fence", mesh: "rail", position: D3(1, 0, -8), yaw: 0.5)
        fence.streamed = true
        try game.upsert(fence)
        try game.setWorldStreaming(WorldStreaming())

        for (ticks, height) in [(0, Float(0)), (15, 0.5)] {
            if ticks > 0 { game.step(ticks: ticks) }
            let scene = game.scene(indirect: false, aspect: 1)
            let reference = game.scene(indirect: false, aspect: 1, forRender: true)
            XCTAssertEqual(scene.worldFrame?.directObjects, 1)
            XCTAssertEqual(scene.allDraws.map(\.offset), reference.allDraws.map(\.offset))
            XCTAssertEqual(scene.allDraws.map(\.scale), reference.allDraws.map(\.scale))
            XCTAssertEqual(scene.allDraws.map(\.yaw), reference.allDraws.map(\.yaw))
            XCTAssertEqual(scene.allDraws.map(\.material.color), reference.allDraws.map(\.material.color))
            XCTAssertEqual(scene.draws.count, reference.draws.count)
            XCTAssertEqual(try XCTUnwrap(scene.allDraws.first).offset.y, height, accuracy: 0.0001)
            XCTAssertEqual(Draw.geometryRun(in: scene.allDraws, from: 0), 0..<5)
        }

        try game.applyShapeEdits("rail", upTo: 0)
        XCTAssertEqual(game.scene(indirect: false).worldFrame?.manifestCount, 1)
    }

    func testPortableRasterMatchesSnapshotAndMetalRunBoundaries() throws {
        let graph = GeometryGraph(nodes: [
            "post": GeometryNode(.box, values: ["radius": 0.18]),
            "sites": GeometryNode(.grid, values: ["columns": 4, "rows": 4, "spacing": 1]),
            "field": GeometryNode(.instance, inputs: ["mesh": "post", "points": "sites"])
        ], output: "field")
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(geometry: graph), as: "rail")
        let fence = Entity(id: "fence", mesh: "rail", position: D3(0, 0, -6))
        let draws = game.draws(for: fence, eye: .zero)
        XCTAssertEqual(Draw.geometryRun(in: draws, from: 0), 0..<15)
        XCTAssertEqual(Draw.geometryRun(in: draws, from: 15), 15..<16)
        let another = game.draws(for: fence, eye: .zero)
        XCTAssertEqual(Draw.geometryRun(in: draws + another, from: 15), 15..<16)
        var linked = draws
        linked[3].lightMask = 0
        XCTAssertEqual(Draw.geometryRun(in: linked, from: 0), 0..<3)
        let settings = try RenderSettings(width: 96, height: 64)
        let paint = Material(color: .zero, emission: V3(4, 0, 0))
        func coverage(_ records: [Draw]) -> [Bool] {
            let scene = RenderScene(camera: Camera(), draws: records, sunColor: .zero, fogDensity: 0)
            return SoftwareRenderer().render(scene, settings: settings).pixels.map { $0.x > 2 }
        }
        var red = fence
        red.color = .zero
        red.emission = V3(4, 0, 0)
        let raster = coverage(game.draws(for: red, eye: .zero))
        XCTAssertTrue(raster.contains(true))
        let snapshot = try graph.evaluate().mesh()
        XCTAssertEqual(raster, coverage([Draw(mesh: snapshot, material: paint, offset: V3(0, 0, -6))]))
    }

    func testLargeGroveStorageCullingAndAtomicBudgetFailures() throws {
        var graph = GeometryGraph(nodes: [
            "tree": GeometryNode(.cone, values: ["segments": 16]),
            "sites": GeometryNode(.grid, values: ["columns": 64, "rows": 64, "spacing": 3]),
            "trees": GeometryNode(.instance, inputs: ["mesh": "tree", "points": "sites"])
        ], output: "trees")
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(geometry: graph), as: "grove")
        let stats = try XCTUnwrap(game.geometryStorage("grove"))
        XCTAssertEqual(stats.prototypes, 1)
        XCTAssertEqual(stats.instances, 4096)
        XCTAssertGreaterThan(stats.drawnTriangles, GeometryGraph.maximumTriangles)
        XCTAssertEqual(stats.drawnTriangles, stats.storedTriangles * stats.instances)
        XCTAssertEqual(stats.placementBytes, MemoryLayout<GeometryPlacement>.stride * stats.instances)
        XCTAssertLessThan(stats.meshBytes + stats.placementBytes, stats.meshBytes * stats.instances)
        XCTAssertNil(game.mesh("grove"))
        XCTAssertThrowsError(try game.shapePolygons("grove"))
        try game.upsert(Entity(id: "forest", mesh: "grove", position: .zero))
        let frame = game.scene(indirect: false)
        XCTAssertEqual(frame.allDraws.count, 4096)
        XCTAssertTrue(frame.allDraws.allSatisfy { $0.mesh === frame.allDraws.first?.mesh })
        XCTAssertLessThan(frame.visibleDraws(aspect: 1).count, 4096)
        graph.nodes["bake"] = GeometryNode(.realize, inputs: ["mesh": "trees"])
        graph.output = "bake"
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(geometry: graph), as: "grove")) {
            XCTAssertTrue("\($0)".contains("triangle budget"))
        }
        XCTAssertEqual(game.geometryStorage("grove"), stats)
        graph.nodes["twice"] = GeometryNode(.join, inputs: ["a": "trees", "b": "trees"])
        graph.output = "twice"
        XCTAssertThrowsError(try graph.evaluateOutput()) { XCTAssertTrue("\($0)".contains("instance budget")) }
        graph.nodes["tree"] = GeometryNode(.plane, values: ["segments": 32])
        graph.output = "trees"
        XCTAssertThrowsError(try graph.evaluateOutput()) { XCTAssertTrue("\($0)".contains("triangle budget")) }
    }

    func testSceneBudgetCountsOwnersAndFailedTopologyChangesRollBack() throws {
        var graph = GeometryGraph(nodes: [
            "post": GeometryNode(.box),
            "sites": GeometryNode(.grid, values: ["columns": 64, "rows": 64]),
            "row": GeometryNode(.instance, inputs: ["mesh": "post", "points": "sites"])
        ], output: "row")
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(geometry: graph), as: "row")
        for i in 0..<4 {
            try game.upsert(Entity(id: "row\(i)", mesh: "row", position: D3(Double(i) * 100, 0, 0)))
        }
        let original = try XCTUnwrap(game.entities["row0"])
        try game.upsert(original)
        XCTAssertThrowsError(try game.upsert(Entity(id: "overflow", mesh: "row", position: .zero)))
        XCTAssertNil(game.entities["overflow"])
        var tilted = original
        tilted.pitch = 0.25
        try game.upsert(tilted)
        graph.nodes["row"]?.values["yaw"] = 1
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(geometry: graph), as: "row")) {
            XCTAssertTrue("\($0)".localizedCaseInsensitiveContains("realize"))
        }
        XCTAssertEqual(game.geometryStorage("row")?.instances, 4096)
        XCTAssertEqual(game.entities["row0"], tilted)
        XCTAssertNil(game.shapes["row"]?.geometry?.nodes["row"]?.values["yaw"])
    }

    #if canImport(MetalKit)
    func testMetalInstanceTransformsAndTintMatchSeparateSubmissions() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(geometry: railing()), as: "fence")
        let entity = Entity(id: "rail", mesh: "fence", position: D3(0, 0, -9))
        let live = game.draws(for: entity, eye: .zero)
        XCTAssertEqual(Draw.geometryRun(in: live, from: 0).count, 5)
        // Drop only the submission identity. Keep the exact same mesh, tint,
        // lighting, transforms and order so GPU coverage and shading must agree.
        var separate = live
        for i in separate.indices { separate[i].geometryGroup = nil }
        let camera = Camera(), settings = try RenderSettings(width: 144, height: 96)
        let grouped = RenderScene(camera: camera, draws: live, fogDensity: 0)
        let reference = RenderScene(camera: camera, draws: separate, fogDensity: 0)
        func compare(_ render: (RenderScene) throws -> HDRFrame) throws {
            let expected = try render(reference).pixels
            let actual = try render(grouped).pixels
            XCTAssertEqual(actual.count, expected.count)
            let error = zip(actual, expected).reduce(Float.zero) { sum, pair in
                let delta = pair.0 - pair.1
                return sum + (delta * delta).sum()
            }
            XCTAssertLessThan(error / Float(expected.count), 0.000001)
        }
        let classic = try MetalRenderer()
        try compare { try classic.render($0, settings: settings) }
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let direct = try DirectMetalRenderer()
            try compare { try direct.render($0, settings: settings) }
        }
        #endif
    }
    #endif
}
