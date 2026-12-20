import Foundation
import XCTest
@testable import Meridian

final class PolySpinAndPartTests: XCTestCase {
    private func edit(_ kind: String, _ configure: (inout PolyEdit) -> Void) -> PolyEdit {
        var e = PolyEdit(kind: kind)
        configure(&e)
        return e
    }

    func testSpinFullTurnAutoMergeDuplicateAndVertices() throws {
        let profile = try PolyMesh(
            positions: [V3(1, 0, 0), V3(1.5, 0, 0), V3(1.5, 0.5, 0), V3(1, 0.5, 0)],
            faces: [[0, 1, 2, 3]]
        )
        // Full 2*pi spin defaults autoMerge = true, producing a watertight torus with no internal caps.
        let closed = try profile.applying(edit("spin") {
            $0.modifier.steps = 24
            $0.angle = 2 * .pi
        })
        assertManifold(closed, closed: true, euler: 0)
        XCTAssertEqual(closed.faceCount, 24 * 4)
        let expectedVol = 12 * sinf(2 * .pi / 24) * (1.5 * 1.5 - 1) * 0.5
        XCTAssertEqual(closed.volume, expectedVol, accuracy: 1e-4)
        XCTAssertEqual(closed, try profile.applying(edit("spin") {
            $0.modifier.steps = 24
            $0.angle = 2 * .pi
        }), "spin must be deterministic")

        // autoMerge: false keeps coincident start/end rings unwelded with start and end caps.
        let open = try profile.applying(edit("spin") {
            $0.modifier.steps = 12
            $0.angle = 2 * .pi
            $0.modifier.autoMerge = false
        })
        XCTAssertEqual(open.vertexCount, 13 * 4)
        XCTAssertEqual(open.faceCount, 12 * 4 + 2)

        // duplicate: true emits detached rotated copies instead of bridging walls.
        let dupPartial = try profile.applying(edit("spin") {
            $0.modifier.steps = 4
            $0.angle = .pi
            $0.modifier.duplicate = true
        })
        XCTAssertEqual(dupPartial.faceCount, 5, "original + 4 copies")

        let dupFull = try profile.applying(edit("spin") {
            $0.modifier.steps = 6
            $0.angle = 2 * .pi
            $0.modifier.duplicate = true
        })
        XCTAssertEqual(dupFull.faceCount, 6, "full-turn duplicate skips overlapping end copy")

        // axis shorthand + pivot.
        let aroundX = try PolyMesh(
            positions: [V3(0, 1, 0), V3(0, 1.4, 0), V3(0.4, 1.4, 0), V3(0.4, 1, 0)],
            faces: [[0, 1, 2, 3]]
        ).applying(edit("spin") {
            $0.axis = "x"
            $0.pivot = .zero
            $0.modifier.steps = 16
            $0.angle = 2 * .pi
        })
        assertManifold(aroundX, closed: true, euler: 0)

        // Vertex selection spins the edges connecting those vertices.
        let strip = try PolyMesh(
            positions: [V3(0, 0, 0), V3(1, 0, 0), V3(1, 0, 1), V3(0, 0, 1)],
            faces: [[0, 1, 2, 3]]
        )
        let swept = try strip.applying(edit("spin") {
            $0.select = PolySelector(kind: "box", element: .vertex, low: V3(0.9, -1, -1), high: V3(1.1, 1, 2))
            $0.normal = V3(0, 0, 1)
            $0.modifier.steps = 4
            $0.angle = .pi / 2
        })
        XCTAssertEqual(swept.faceCount, 5)

        // Reject invalid parameters.
        XCTAssertThrowsError(try profile.applying(edit("spin") { $0.modifier.steps = 0 }))
        XCTAssertThrowsError(try profile.applying(edit("spin") { $0.modifier.steps = 300 }))
        XCTAssertThrowsError(try profile.applying(edit("spin") { $0.angle = 0 }))
        XCTAssertThrowsError(try profile.applying(edit("spin") { $0.angle = 3 * .pi }))
        XCTAssertThrowsError(try profile.applying(edit("spin") { $0.normal = .zero; $0.modifier.steps = 4 }))
        XCTAssertThrowsError(try profile.applying(edit("spin") { $0.modifier.mergeDistance = -0.1 }))
    }

    func testExtrudeAlongPathTwistTaperFlipNormalsAndDependencies() throws {
        let curve = CurveShape(
            splines: [Spline(points: [
                SplinePoint(V3(0, 0, 0)),
                SplinePoint(V3(0, 1, 0)),
                SplinePoint(V3(1, 2, 0.4)),
                SplinePoint(V3(2, 2.5, -0.3)),
            ])],
            bevel: CurveBevel(radius: 0.01)
        )
        let cube = try ShapeRecipe(kind: "box", radius: 0.25, height: 0.5).polygons()
        let top = PolySelector.faces(facing: V3(0, 1, 0))
        var inputs = PolyModifierInputs()
        inputs.curves = ["guide": curve]

        let extruded = try cube.applying(edit("extrudeAlongPath") {
            $0.select = top
            $0.modifier.curve = "guide"
            $0.modifier.steps = 20
            $0.modifier.twist = .pi * 0.5
            $0.modifier.taper = 0.5
        }, inputs: inputs)
        assertManifold(extruded, closed: true, euler: 2)
        XCTAssertEqual(extruded.faceCount, 6 + 20 * 4)
        XCTAssertGreaterThan(extruded.volume, cube.volume)

        // End cap reaches the curve end (~(2, 2.5, -0.3)) offset from the face center (0, 0.25, 0) and shrinks to 0.25x area.
        let endCap = try XCTUnwrap((0..<extruded.faceCount).max { extruded.faceCenter($0).x < extruded.faceCenter($1).x })
        XCTAssertEqual(extruded.faceArea(endCap), 0.25 * 0.25, accuracy: 0.02)

        // Determinism.
        let again = try cube.applying(edit("extrudeAlongPath") {
            $0.select = top
            $0.modifier.curve = "guide"
            $0.modifier.steps = 20
            $0.modifier.twist = .pi * 0.5
            $0.modifier.taper = 0.5
        }, inputs: inputs)
        XCTAssertEqual(extruded, again)

        // flipNormals on a loose sheet flips winding (negative signed volume).
        let cap = try PolyMesh(
            positions: [V3(-0.2, 0, -0.2), V3(0.2, 0, -0.2), V3(0.2, 0, 0.2), V3(-0.2, 0, 0.2)],
            faces: [[0, 1, 2, 3]]
        )
        let normalTube = try cap.applying(edit("extrudeAlongPath") {
            $0.modifier.curve = "guide"
            $0.modifier.steps = 8
        }, inputs: inputs)
        let flippedTube = try cap.applying(edit("extrudeAlongPath") {
            $0.modifier.curve = "guide"
            $0.modifier.steps = 8
            $0.modifier.flipNormals = true
        }, inputs: inputs)
        XCTAssertEqual(normalTube.faceCount, flippedTube.faceCount)
        XCTAssertEqual(normalTube.positions, flippedTube.positions)
        XCTAssertGreaterThan(normalTube.volume, 0)
        XCTAssertLessThan(flippedTube.volume, 0)
        // Reversing non-planar quads swaps their fan-triangulation diagonal slightly; straight curve matches exactly.
        let straight = CurveShape(
            splines: [Spline(.poly, points: [SplinePoint(.zero), SplinePoint(V3(0, 1, 0))])],
            bevel: CurveBevel(radius: 0.01)
        )
        var sInputs = PolyModifierInputs()
        sInputs.curves = ["line": straight]
        let sNorm = try cap.applying(edit("extrudeAlongPath") { $0.modifier.curve = "line"; $0.modifier.steps = 4 }, inputs: sInputs)
        let sFlip = try cap.applying(edit("extrudeAlongPath") { $0.modifier.curve = "line"; $0.modifier.steps = 4; $0.modifier.flipNormals = true }, inputs: sInputs)
        XCTAssertEqual(sFlip.volume, -sNorm.volume, accuracy: 1e-6)

        // Dependency tracking, rename, remove protection, and missing curve error in Game.
        let game = Game(terrain: false)
        var curveRecipe = ShapeRecipe(kind: "curve")
        curveRecipe.curve = curve
        try game.modelShape(curveRecipe, as: "guide")
        let pipeEdit = edit("extrudeAlongPath") {
            $0.select = top
            $0.modifier.curve = "guide"
            $0.modifier.steps = 10
        }
        try game.modelShape(ShapeRecipe(kind: "box", radius: 0.2, height: 0.4, edits: [pipeEdit]), as: "pipe")
        XCTAssertThrowsError(try game.removeShape("guide"))
        try game.renameShape("guide", to: "rail")
        XCTAssertEqual(game.shapes["pipe"]?.edits?.first?.modifier.curve, "rail")
        XCTAssertThrowsError(try cube.applying(pipeEdit)) { err in
            XCTAssertTrue("\(err)".contains("guide"), "\(err)")
        }

        // Validation bounds.
        XCTAssertThrowsError(try cube.applying(edit("extrudeAlongPath") { $0.modifier.curve = "guide"; $0.modifier.steps = 0 }, inputs: inputs))
        XCTAssertThrowsError(try cube.applying(edit("extrudeAlongPath") { $0.modifier.curve = "guide"; $0.modifier.taper = 0 }, inputs: inputs))
        XCTAssertThrowsError(try cube.applying(edit("extrudeAlongPath") { $0.modifier.curve = "guide"; $0.modifier.taper = 20 }, inputs: inputs))
    }

    func testShapeMeshExtractsGLTFPartByNodeMaterialAndIndex() throws {
        // Build a two-node glTF where both nodes share a single material, plus one node with two primitives.
        var bin = Data()
        var views: [[String: Any]] = []
        var accessors: [[String: Any]] = []
        func addFloats(_ vals: [Float], _ type: String) -> Int {
            while !bin.count.isMultiple(of: 4) { bin.append(0) }
            let d = vals.withUnsafeBytes { Data($0) }
            views.append(["buffer": 0, "byteOffset": bin.count, "byteLength": d.count])
            bin.append(d)
            accessors.append(["bufferView": views.count - 1, "componentType": 5126, "count": vals.count / 3, "type": type])
            return accessors.count - 1
        }
        // Tetra A at x=0 (two primitives sharing node "MultiNode") and Tetra B at x=5 (node "SingleNode").
        let p0 = addFloats([0, 0, 0, 1, 0, 0, 0, 1, 0,  0, 0, 0, 0, 1, 0, 0, 0, 1], "VEC3")
        let p1 = addFloats([0, 0, 0, 0, 0, 1, 1, 0, 0,  1, 0, 0, 0, 0, 1, 0, 1, 0], "VEC3")
        let p2 = addFloats([
            5, 0, 0, 6, 0, 0, 5, 1, 0,
            5, 0, 0, 5, 1, 0, 5, 0, 1,
            5, 0, 0, 5, 0, 1, 6, 0, 0,
            6, 0, 0, 5, 0, 1, 5, 1, 0,
        ], "VEC3")
        let doc: [String: Any] = [
            "asset": ["version": "2.0"],
            "scene": 0,
            "scenes": [["nodes": [0, 1]]],
            "nodes": [
                ["name": "MultiNode", "mesh": 0],
                ["name": "SingleNode", "mesh": 1],
            ],
            "buffers": [["byteLength": bin.count, "uri": "data:application/octet-stream;base64," + bin.base64EncodedString()]],
            "bufferViews": views,
            "accessors": accessors,
            "materials": [["name": "SharedSteel"], ["name": "Brass"]],
            "meshes": [
                ["primitives": [
                    ["attributes": ["POSITION": p0], "material": 0],
                    ["attributes": ["POSITION": p1], "material": 1],
                ]],
                ["primitives": [
                    ["attributes": ["POSITION": p2], "material": 0],
                ]],
            ],
        ]
        let model = try Model(data: try JSONSerialization.data(withJSONObject: doc),
                              baseURL: FileManager.default.temporaryDirectory)
        let game = Game(terrain: false)
        game.register(model: model, as: "rig")

        // By nodeName spanning two primitives: merges into one closed tetrahedron.
        var byNode = ShapeRecipe(kind: "mesh", source: "rig")
        byNode.sourcePart = .name("MultiNode")
        try game.modelShape(byNode, as: "multi")
        let multi = try game.shapePolygons("multi")
        XCTAssertTrue(multi.isClosed)
        XCTAssertEqual(multi.faceCount, 4)

        // By single nodeName.
        var bySingle = ShapeRecipe(kind: "mesh", source: "rig")
        bySingle.sourcePart = .name("SingleNode")
        try game.modelShape(bySingle, as: "single")
        XCTAssertEqual(try game.shapePolygons("single").bounds.low.x, 5, accuracy: 1e-5)

        // By materialName.
        var byMat = ShapeRecipe(kind: "mesh", source: "rig")
        byMat.sourcePart = .name("Brass")
        try game.modelShape(byMat, as: "brass")
        XCTAssertEqual(try game.shapePolygons("brass").faceCount, 2)

        // By numeric index.
        var byIdx = ShapeRecipe(kind: "mesh", source: "rig")
        byIdx.sourcePart = .index(2)
        try game.modelShape(byIdx, as: "third")
        XCTAssertEqual(try game.shapePolygons("third").bounds.low.x, 5, accuracy: 1e-5)

        // Missing part fails atomically and lists available part names.
        var bad = ShapeRecipe(kind: "mesh", source: "rig")
        bad.sourcePart = .name("MissingPart")
        XCTAssertThrowsError(try game.modelShape(bad, as: "nope")) { err in
            let msg = "\(err)"
            XCTAssertTrue(msg.contains("MissingPart"), msg)
            XCTAssertTrue(msg.contains("MultiNode") || msg.contains("SingleNode"), msg)
        }
        XCTAssertNil(game.shapes["nope"])
    }
}
