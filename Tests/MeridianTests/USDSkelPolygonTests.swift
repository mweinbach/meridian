import XCTest
@testable import Meridian

final class USDSkelPolygonTests: XCTestCase {
    private typealias Object = [String: Any]

    /// A quad skinned to two joints with one morph target. "Lift" raises the
    /// second joint one metre and blends the morph in over a second.
    private func rig() throws -> Model {
        var bytes = Data(), views: [Object] = [], accessors: [Object] = []
        func add(_ data: Data, _ type: String, _ component: Int, count: Int, extra: Object = [:]) -> Int {
            while !bytes.count.isMultiple(of: 4) { bytes.append(0) }
            views.append(["buffer": 0, "byteOffset": bytes.count, "byteLength": data.count])
            bytes += data
            accessors.append(["bufferView": views.count - 1, "count": count, "type": type, "componentType": component].merging(extra) { a, _ in a })
            return accessors.count - 1
        }
        func floats(_ v: [Float], _ type: String, _ count: Int, extra: Object = [:]) -> Int {
            add(v.withUnsafeBytes { Data($0) }, type, 5126, count: count, extra: extra)
        }
        let position = floats([0,0,0, 1,0,0, 1,1,0, 0,1,0], "VEC3", 4, extra: ["min": [0, 0, 0], "max": [1, 1, 0]])
        let normal = floats([0,0,1, 0,0,1, 0,0,1, 0,0,1], "VEC3", 4)
        let weights = floats(Array(repeating: [1, 0, 0, 0] as [Float], count: 4).flatMap { $0 }, "VEC4", 4)
        let joints = add(Data([0,0,0,0, 0,0,0,0, 1,0,0,0, 1,0,0,0]), "VEC4", 5121, count: 4)
        let delta = floats([0,0,0.5, 0,0,0.5, 0,0,0, 0,0,0], "VEC3", 4, extra: ["min": [0, 0, 0], "max": [0, 0, 0.5]])
        let indices = add(Data([0,1,2, 0,2,3]), "SCALAR", 5121, count: 6)
        let time = floats([0, 1], "SCALAR", 2, extra: ["min": [0], "max": [1]])
        let lift = floats([0,0,0, 0,1,0], "VEC3", 2)
        let blend = floats([0, 1], "SCALAR", 2)
        let attributes = ["POSITION": position, "NORMAL": normal, "WEIGHTS_0": weights, "JOINTS_0": joints]
        let document: Object = [
            "asset": ["version": "2.0"], "scene": 0, "scenes": [["nodes": [0, 1]]],
            "nodes": [["mesh": 0, "skin": 0, "name": "Body"], ["name": "Hip", "children": [2]], ["name": "Head"]],
            "meshes": [["primitives": [["attributes": attributes, "indices": indices, "targets": [["POSITION": delta]]]], "weights": [0]] as Object],
            "skins": [["joints": [1, 2]]],
            "animations": [["name": "Lift", "samplers": [["input": time, "output": lift], ["input": time, "output": blend]],
                            "channels": [["sampler": 0, "target": ["node": 2, "path": "translation"]],
                                         ["sampler": 1, "target": ["node": 0, "path": "weights"]]]]],
            "buffers": [["byteLength": bytes.count, "uri": "data:application/octet-stream;base64," + bytes.base64EncodedString()]],
            "bufferViews": views, "accessors": accessors
        ]
        return try Model(data: JSONSerialization.data(withJSONObject: document), baseURL: FileManager.default.temporaryDirectory)
    }

    func testSkinnedModelExportsSkeletonAnimationAndBlendShapes() throws {
        let game = Game(seed: 1, terrain: false)
        game.register(model: try rig(), as: "rig")
        try game.upsert(Entity(id: "Actor", mesh: "rig", position: D3(2, 0, 0), animation: "Lift"))
        var options = USDExportOptions()
        options.start = 0; options.end = 60; options.frameRate = 30; options.skeletons = true
        let text = try game.exportUSD(options).layer
        XCTAssertEqual(try game.exportUSD(options).layer, text)
        let stage = try USDParser.parse(Data(text.utf8))
        let root = try XCTUnwrap(stage.index["/World/Actor"])
        XCTAssertEqual(root.type, "SkelRoot")
        let skeleton = try XCTUnwrap(root.children.first { $0.type == "Skeleton" })
        let joints = skeleton.attributes["joints"]?.value?.items.compactMap(\.text) ?? []
        XCTAssertEqual(joints.count, 2)
        XCTAssertEqual(skeleton.attributes["bindTransforms"]?.value?.items.count, 2)
        XCTAssertEqual(skeleton.attributes["restTransforms"]?.value?.items.count, 2)
        let motion = try XCTUnwrap(skeleton.children.first { $0.type == "SkelAnimation" })
        let lifted = try XCTUnwrap(motion.attributes["translations"]?.samples.last?.value.items.last?.numbers)
        // Frame 29 of a one-second linear lift, at tick 58.
        XCTAssertEqual(lifted[1], 58.0 / 60, accuracy: 1e-5)
        let weights = try XCTUnwrap(motion.attributes["blendShapeWeights"]?.samples)
        XCTAssertEqual(weights.last?.value.items.first?.number ?? 0, 58.0 / 60, accuracy: 1e-5)
        let mesh = try XCTUnwrap(stage.prims.flatMap(\.descendants).first { $0.type == "Mesh" && $0.path.hasPrefix(root.path) })
        XCTAssertEqual(mesh.attributes["primvars:skel:jointIndices"]?.metadata["elementSize"]?.number, 4)
        XCTAssertEqual(mesh.attributes["primvars:skel:jointWeights"]?.value?.items.count, 16)
        let shape = try XCTUnwrap(mesh.children.first { $0.type == "BlendShape" })
        XCTAssertEqual(shape.attributes["offsets"]?.value?.items.count, 4)
        XCTAssertEqual(root.relationships["skel:skeleton"]?.count, 1)
        // Without the option the same actor is still baked mesh samples.
        options.skeletons = false
        XCTAssertFalse(try game.exportUSD(options).layer.contains("SkelRoot"))
    }

    private func modelled() throws -> Game {
        let game = Game(seed: 1, terrain: false)
        let recipe = ShapeRecipe(kind: "box", edits: [
            PolyEdit(kind: "crease", select: PolySelector(kind: "index", element: .edge, indices: [0, 1, 2]), amount: 1),
            PolyEdit(kind: "subdivide", count: 2)
        ])
        try game.modelShape(recipe, as: "Pillow")
        try game.upsert(Entity(id: "Pillow", mesh: "Pillow", position: D3(0, 1, 0), scale: V3(2, 1, 1)))
        return game
    }

    func testModelledShapeExportsCageWithCreasesAndReimports() throws {
        let game = try modelled()
        var options = USDExportOptions()
        options.polygons = true; options.subdivision = true
        let text = try game.exportUSD(options).layer
        let stage = try USDParser.parse(Data(text.utf8))
        let mesh = try XCTUnwrap(stage.index["/World/Pillow"]?.children.first { $0.type == "Mesh" })
        XCTAssertEqual(mesh.attributes["faceVertexCounts"]?.value?.integers, [4, 4, 4, 4, 4, 4])
        XCTAssertEqual(mesh.attributes["subdivisionScheme"]?.value?.text, "catmullClark")
        XCTAssertEqual(mesh.attributes["meridian:subdivisionLevels"]?.value?.number, 2)
        XCTAssertEqual(mesh.attributes["creaseIndices"]?.value?.items.count, 6)
        XCTAssertEqual(mesh.attributes["creaseSharpnesses"]?.value?.numbers, [10, 10, 10])

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-usd-poly-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("pillow.usda")
        try game.exportUSD(options).write(to: url)
        let fresh = Game(seed: 2, terrain: false)
        var load = USDImportOptions(name: "P")
        load.polygons = true
        let report = try fresh.importUSD(from: url, assetRoot: folder, options: load)
        let key = try XCTUnwrap(report.shapes?.first)
        XCTAssertEqual(fresh.entities["Pillow"]?.mesh, key)
        let recipe = try XCTUnwrap(fresh.shapes[key])
        XCTAssertEqual(recipe.edits?.map(\.kind), ["crease", "subdivide"])
        XCTAssertEqual(recipe.edits?.first?.select?.indices?.count, 3)
        XCTAssertEqual(recipe.edits?.last?.count, 2)
        let original = try XCTUnwrap(game.mesh("Pillow")), imported = try XCTUnwrap(fresh.mesh(key))
        XCTAssertEqual(imported.indices.count, original.indices.count)
        XCTAssertLessThan(abs(imported.bounds.1.y - original.bounds.1.y), 1e-4)

        // Without subdivision the subdivided surface goes out as quads with face-varying normals.
        options.subdivision = false
        let dense = try USDParser.parse(Data(try game.exportUSD(options).layer.utf8))
        let flat = try XCTUnwrap(dense.index["/World/Pillow"]?.children.first { $0.type == "Mesh" })
        XCTAssertEqual(flat.attributes["faceVertexCounts"]?.value?.integers.count, 96)
        XCTAssertEqual(flat.attributes["subdivisionScheme"]?.value?.text, "none")
        XCTAssertEqual(flat.attributes["normals"]?.metadata["interpolation"]?.text, "faceVarying")
        XCTAssertEqual(try game.exportUSD(options).layer, try game.exportUSD(options).layer)
    }

    func testShapeCutByAnotherShapeExportsItsPolygons() throws {
        let game = Game(seed: 1, terrain: false)
        try game.modelShape(ShapeRecipe(kind: "box"), as: "Cutter")
        var cut = PolyEdit(kind: "boolean", offset: V3(0.5, 0.5, 0.5), mode: "difference")
        cut.modifier.operand = "Cutter"
        try game.modelShape(ShapeRecipe(kind: "box", edits: [cut]), as: "Notched")
        try game.upsert(Entity(id: "Notched", mesh: "Notched", position: D3(0, 1, 0)))
        var options = USDExportOptions()
        options.polygons = true
        let stage = try USDParser.parse(Data(try game.exportUSD(options).layer.utf8))
        let mesh = try XCTUnwrap(stage.index["/World/Notched"]?.children.first { $0.type == "Mesh" })
        let counts = try XCTUnwrap(mesh.attributes["faceVertexCounts"]?.value?.integers)
        XCTAssertEqual(counts.count, try game.shapePolygons("Notched").faceCount)
        XCTAssertTrue(counts.contains(6), "the notched faces go out as hexagons, not triangles")
    }
}

private extension USDPrim {
    var descendants: [USDPrim] { [self] + children.flatMap(\.descendants) }
}
