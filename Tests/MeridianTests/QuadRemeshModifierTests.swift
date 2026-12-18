import XCTest
@testable import Meridian

/// The `quadRemesh` stack entry: the same remesher, run as a step of a shape's stack.
final class QuadRemeshModifierTests: XCTestCase {
    private typealias Forms = QuadRemeshForms

    func testTheEntryRunsTheSameFunctionAsTheOptions() throws {
        let torus = try Forms.shape("torus", thickness: 0.35)
        var entry = PolyEdit(kind: "quadRemesh", count: 500, axis: "x", angle: 0.6)
        entry.modifier.adaptive = 0.5
        entry.modifier.sharp = false
        let options = QuadRemeshOptions(quads: 500, adaptive: 0.5, sharp: false, sharpAngle: 0.6, symmetry: "x")
        XCTAssertEqual(entry.quadRemeshOptions, options)
        XCTAssertEqual(try torus.applying(entry), try torus.quadRemeshed(options))
        var bySize = PolyEdit(kind: "quadRemesh")
        bySize.modifier.size = 0.15
        XCTAssertEqual(try torus.applying(bySize), try torus.quadRemeshed(QuadRemeshOptions(edgeLength: 0.15)))
        // In a recipe it is one more step: the shape's polygons are the quads.
        let recipe = ShapeRecipe(kind: "torus", radius: 1, height: 2, thickness: 0.35, segments: 48, edits: [PolyEdit(kind: "quadRemesh", count: 500)])
        let quads = try recipe.polygons()
        XCTAssertTrue((0..<quads.faceCount).allSatisfy { quads.face($0).count == 4 })
        XCTAssertEqual(Double(quads.faceCount), 500, accuracy: 50)
        XCTAssertEqual(quads, try torus.quadRemeshed(QuadRemeshOptions(quads: 500)))
    }

    func testFieldsSaveOnlyWhenSetAndLoadBack() throws {
        var entry = PolyEdit(kind: "quadRemesh", count: 400)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(String(decoding: try encoder.encode(entry), as: UTF8.self), #"{"count":400,"kind":"quadRemesh"}"#)
        entry.modifier.adaptive = 0.25
        entry.modifier.sharp = false
        entry.modifier.guides = [QuadRemeshGuide(points: [V3(0, 1, 0), V3(1, 0, 0)], strength: 0.5)]
        entry.modifier.density = [1, 2, 3]
        let data = try JSONEncoder().encode(entry)
        XCTAssertEqual(try JSONDecoder().decode(PolyEdit.self, from: data), entry)
        // A stack written before the kind existed still loads, and other kinds refuse its fields.
        XCTAssertNoThrow(try JSONDecoder().decode(PolyEdit.self, from: Data(#"{"kind":"decimate","ratio":0.5}"#.utf8)).validate())
        var bevel = PolyEdit(kind: "bevel", amount: 0.1)
        bevel.modifier.adaptive = 0.5
        XCTAssertThrowsError(try bevel.validate()) { XCTAssertTrue("\($0)".contains("bevel does not use adaptive"), "\($0)") }
        XCTAssertThrowsError(try JSONDecoder().decode(PolyEdit.self, from: Data(#"{"kind":"quadRemesh","count":400,"guides":[{"points":[],"bend":1}]}"#.utf8)))
        XCTAssertNotNil(PolyEdit.modifierParameters["quadRemesh"]?["count"])
        XCTAssertTrue(PolyEdit.kinds.contains("quadRemesh"))
    }

    func testEveryFieldIsRangeCheckedWithTheStackNames() throws {
        func refused(_ change: (inout PolyEdit) -> Void, _ words: String, line: UInt = #line) {
            var entry = PolyEdit(kind: "quadRemesh", count: 400)
            change(&entry)
            XCTAssertThrowsError(try entry.validate(), line: line) { XCTAssertTrue("\($0)".contains(words), "\($0)", line: line) }
        }
        refused({ $0.count = nil }, "count or size")
        refused({ $0.modifier.size = 0.1 }, "count or size")
        refused({ $0.count = 5 }, "count is out of range")
        refused({ $0.count = 120_001 }, "count is out of range")
        refused({ $0.count = nil; $0.modifier.size = 0 }, "size must be within")
        refused({ $0.modifier.adaptive = 1.2 }, "adaptive must be 0...1")
        refused({ $0.angle = 0.01 }, "angle must be 0.05...π")
        refused({ $0.axis = "w" }, "out-of-range")
        refused({ $0.modifier.density = [0.01] }, "density values must be 0.1...10")
        refused({ $0.modifier.guides = [QuadRemeshGuide(points: [V3(0, 1, 0)])] }, "Guide 0 needs 2...4096 points")
        refused({ $0.amount = 2 }, "amount needs a select")
        refused({ $0.amount = 20; $0.select = .all(.face) }, "amount must be 0.1...10")
        // What only shows on the mesh: a density of the wrong length, and a factor on an edge selection.
        let sphere = try Forms.shape("sphere", segments: 16)
        var wrong = PolyEdit(kind: "quadRemesh", count: 200)
        wrong.modifier.density = [1, 2]
        XCTAssertThrowsError(try sphere.applying(wrong)) { XCTAssertTrue("\($0)".contains("one value per vertex"), "\($0)") }
        let onEdges = PolyEdit(kind: "quadRemesh", select: .all(.edge), amount: 2, count: 200)
        XCTAssertThrowsError(try sphere.applying(onEdges)) { XCTAssertTrue("\($0)".contains("not edges"), "\($0)") }
    }

    func testSelectedEdgesBecomeGuideLinesAndSelectedFacesGetFinerQuads() throws {
        let sphere = try Forms.shape("sphere")
        // The loop of edges around a tilted box corner is not where the sphere would put a loop by itself.
        let tilted = try Forms.moved(sphere) { _, p in
            let c = Float(cos(0.6)), s = Float(sin(0.6))
            return V3(p.x * c - p.y * s, p.x * s + p.y * c, p.z)
        }
        let equator = (0..<tilted.edgeCount).map { e -> Bool in
            let (a, b) = sphere.edgeVertices(e)
            return abs(sphere.positions[a].y) < 1e-4 && abs(sphere.positions[b].y) < 1e-4
        }
        let lines = try tilted.guideLines(along: equator)
        XCTAssertEqual(lines.count, 1, "one closed loop")
        XCTAssertEqual(lines[0].points.first, lines[0].points.last)
        XCTAssertEqual(lines[0].points.count, equator.filter { $0 }.count + 1)
        let select = PolySelector(kind: "index", element: .edge, indices: equator.indices.filter { equator[$0] })
        let guided = try tilted.applying(PolyEdit(kind: "quadRemesh", select: select, count: 800))
        XCTAssertEqual(guided, try tilted.quadRemeshed(QuadRemeshOptions(quads: 800, guides: lines)))
        XCTAssertNotEqual(guided, try tilted.applying(PolyEdit(kind: "quadRemesh", count: 800)))
        // A branch splits the selection into lines that end at it.
        let cube = try Forms.shape("box")
        let corner = (0..<cube.edgeCount).map { e -> Bool in
            let (a, b) = cube.edgeVertices(e)
            return a == 0 || b == 0
        }
        XCTAssertEqual(try cube.guideLines(along: corner).map(\.points.count), [2, 2, 2])

        // Faces: the top of the sphere gets quads three times finer.
        let top = PolySelector(kind: "box", element: .face, low: V3(-2, 0.2, -2), high: V3(2, 2, 2))
        let finer = try sphere.applying(PolyEdit(kind: "quadRemesh", select: top, amount: 3, count: 1200))
        let chosen = try sphere.converting(sphere.select(top), to: .vertex).mask
        XCTAssertEqual(finer, try sphere.quadRemeshed(QuadRemeshOptions(quads: 1200, density: chosen.map { $0 ? 3 : 1 })))
    }
}
