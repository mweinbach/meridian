import XCTest
@testable import Meridian

final class PolyDeformerTests: XCTestCase {
    private let cube = try! ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()

    private func edit(_ kind: String, _ configure: (inout PolyEdit) -> Void) -> PolyEdit {
        var edit = PolyEdit(kind: kind)
        configure(&edit)
        return edit
    }

    /// A unit cube cut into 4×4 quads on every side.
    private func gridBox() throws -> PolyMesh {
        try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [V3(0.1, 0.5, 0.5), V3(0.5, 0.1, 0.5), V3(0.5, 0.5, 0.1)].map {
            PolyEdit(kind: "loopCut", select: .nearest(.edge, to: $0), count: 3)
        }).polygons()
    }

    private func sphere(_ radius: Float, _ segments: Int = 24) throws -> PolyMesh {
        try ShapeRecipe(kind: "sphere", radius: radius, segments: segments).polygons()
    }

    func testShrinkwrapNearestSurfaceAndProject() throws {
        let ball = try sphere(1, 48), inputs = PolyModifierInputs(operands: ["Ball": ball])
        let big = try sphere(2)
        let wrapped = try big.applying(edit("shrinkwrap") { $0.modifier.operand = "Ball" }, inputs: inputs)
        assertManifold(wrapped, closed: true, euler: 2)
        // Every vertex lands on a facet of the 48-segment ball: within cos(π/48) of the radius.
        XCTAssertTrue(wrapped.positions.allSatisfy { (0.997...1.00001).contains(length($0)) }, "\(wrapped.positions.map(length).min()!)")
        let kept = try big.applying(edit("shrinkwrap") { $0.modifier.operand = "Ball"; $0.modifier.gap = 0.1 }, inputs: inputs)
        XCTAssertTrue(kept.positions.allSatisfy { abs(length($0) - 1.1) < 0.004 })
        let half = try big.applying(edit("shrinkwrap") { $0.modifier.operand = "Ball"; $0.amount = 0.5 }, inputs: inputs)
        XCTAssertTrue(half.positions.allSatisfy { abs(length($0) - 1.5) < 0.003 })
        // Every vertex is a full meter from the ball, so a half-meter limit keeps them all.
        let limited = try big.applying(edit("shrinkwrap") { $0.modifier.operand = "Ball"; $0.modifier.limit = 0.5 }, inputs: inputs)
        XCTAssertEqual(limited.positions, big.positions)
        // The operand can be placed: a ball moved 5 m along x pulls the sphere over there.
        let moved = try big.applying(edit("shrinkwrap") { $0.modifier.operand = "Ball"; $0.offset = V3(5, 0, 0) }, inputs: inputs)
        XCTAssertEqual(moved.bounds.low.x, 4, accuracy: 0.01)
        // A floor below a sheet: projecting straight down drops it there, and `forward` along +y finds nothing.
        let floor = try ShapeRecipe(kind: "box", radius: 3, height: 0.2).polygons()
        let sheet = try ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4).polygons()
        let floorInputs = PolyModifierInputs(operands: ["Floor": floor])
        let dropped = try sheet.applying(edit("shrinkwrap") {
            $0.mode = "project"; $0.modifier.operand = "Floor"; $0.offset = V3(0, -2, 0); $0.normal = V3(0, -1, 0)
        }, inputs: floorInputs)
        XCTAssertTrue(dropped.positions.allSatisfy { abs($0.y + 1.9) < 1e-4 }, "\(dropped.positions.map(\.y))")
        let up = try sheet.applying(edit("shrinkwrap") {
            $0.mode = "project"; $0.modifier.operand = "Floor"; $0.offset = V3(0, -2, 0); $0.normal = V3(0, 1, 0); $0.modifier.sides = "forward"
        }, inputs: floorInputs)
        XCTAssertEqual(up.positions, sheet.positions)
        XCTAssertThrowsError(try big.applying(edit("shrinkwrap") { $0.modifier.operand = "Nope" })) { XCTAssertTrue("\($0)".contains("Nope"), "\($0)") }
        XCTAssertThrowsError(try big.applying(edit("shrinkwrap") { _ in }))
        XCTAssertThrowsError(try big.applying(edit("shrinkwrap") { $0.modifier.operand = "Ball"; $0.modifier.sides = "forward" }, inputs: inputs))
        XCTAssertThrowsError(try big.applying(edit("shrinkwrap") { $0.modifier.operand = "Ball"; $0.modifier.limit = 0 }, inputs: inputs))
    }

    func testSmoothShrinksUnlessTaubinAndHonoursBorders() throws {
        let rough = try sphere(1, 32).applying(edit("displace") { $0.mode = "noise"; $0.amount = 0.2; $0.modifier.size = 0.2; $0.modifier.seed = 3 })
        func spread(_ m: PolyMesh) -> Float { let r = m.positions.map(length); return r.max()! - r.min()! }
        let plain = try rough.applying(edit("smooth") { $0.count = 20 })
        let taubin = try rough.applying(edit("smooth") { $0.count = 20; $0.modifier.preserve = true })
        for m in [plain, taubin] { XCTAssertLessThan(spread(m), spread(rough) * 0.5) }
        // On a flat grid with uneven columns, cotangent weights see nothing to smooth; uniform ones even the columns out.
        let uneven = try ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 4).polygons().applying(PolyEdit(kind: "transform",
            select: PolySelector(kind: "box", element: .vertex, low: V3(-0.6, -1, -0.6), high: V3(-0.4, 1, 0.6)), offset: V3(-0.3, 0, 0)))
        let cotan = try uneven.applying(edit("smooth") { $0.count = 10; $0.mode = "cotangent"; $0.modifier.border = "fixed" })
        let even = try uneven.applying(edit("smooth") { $0.count = 10; $0.modifier.border = "fixed" })
        for (a, b) in zip(cotan.positions, uneven.positions) { XCTAssertEqual(length(a - b), 0, accuracy: 2e-3) }
        XCTAssertGreaterThan(zip(even.positions, uneven.positions).map { length($0 - $1) }.max()!, 0.1)
        XCTAssertLessThan(plain.volume, rough.volume * 0.9, "plain Laplacian steps shrink the shape")
        XCTAssertEqual(taubin.volume, rough.volume, accuracy: rough.volume * 0.03)
        XCTAssertEqual(plain, try rough.applying(edit("smooth") { $0.count = 20 }))
        // A wavy sheet: fixed borders stay put; along borders slide but stay on the square's outline.
        let sheet = try ShapeRecipe(kind: "plane", radius: 1, height: 2, segments: 8).polygons()
            .applying(edit("displace") { $0.mode = "noise"; $0.amount = 0.3; $0.modifier.size = 0.4; $0.normal = V3(0.3, 1, 0.2) })
        let fixed = try sheet.applying(edit("smooth") { $0.count = 10; $0.modifier.border = "fixed" })
        let along = try sheet.applying(edit("smooth") { $0.count = 10 })
        let free = try sheet.applying(edit("smooth") { $0.count = 10; $0.modifier.border = "free" })
        for v in 0..<sheet.vertexCount where sheet.isBoundary(vertex: v) {
            XCTAssertEqual(fixed.positions[v], sheet.positions[v])
        }
        XCTAssertNotEqual(along.positions, fixed.positions)
        XCTAssertLessThan(free.bounds.high.x - free.bounds.low.x, along.bounds.high.x - along.bounds.low.x)
        // Only the selection moves, and a gradient fades it out.
        let top = try rough.applying(edit("smooth") { $0.count = 5; $0.select = PolySelector(kind: "box", element: .vertex, low: V3(-2, 0, -2), high: V3(2, 2, 2)) })
        XCTAssertTrue(rough.positions.indices.allSatisfy { rough.positions[$0].y >= 0 || top.positions[$0] == rough.positions[$0] })
        let faded = try rough.applying(edit("smooth") { $0.count = 5; $0.modifier.gradient = PolyGradient(from: V3(0, 0, 0), to: V3(0, 1, 0)) })
        XCTAssertTrue(rough.positions.indices.allSatisfy { rough.positions[$0].y > 0 || faded.positions[$0] == rough.positions[$0] })
        XCTAssertThrowsError(try rough.applying(edit("smooth") { $0.count = 0 }))
        XCTAssertThrowsError(try rough.applying(edit("smooth") { $0.amount = 2 }))
        XCTAssertThrowsError(try rough.applying(edit("smooth") { $0.modifier.border = "loose" }))
    }

    func testLatticeBasesAndBox() throws {
        let block = try gridBox()
        for mode in ["linear", "bezier", "bspline"] {
            let still = try block.applying(edit("lattice") { $0.mode = mode; $0.modifier.grid = [4, 3, 2] })
            for (a, b) in zip(still.positions, block.positions) { XCTAssertEqual(length(a - b), 0, accuracy: 1e-5, mode) }
        }
        // Raise the top four points of a 2×2×2 lattice: the top lifts a meter and the middle half that.
        var lift = [V3](repeating: .zero, count: 8)
        for i in [2, 3, 6, 7] { lift[i] = V3(0, 1, 0) }
        let raised = try block.applying(edit("lattice") { $0.modifier.grid = [2, 2, 2]; $0.modifier.offsets = lift })
        for (a, b) in zip(raised.positions, block.positions) { XCTAssertEqual(a.y - b.y, b.y + 0.5, accuracy: 1e-5) }
        // The middle control point of the front face of a 3×3×3 Bézier lattice weighs B²₁(½)² = ¼ at that face's centre.
        var middle = [V3](repeating: .zero, count: 27)
        middle[1 + 3 * 1 + 9 * 2] = V3(0, 0, 1)
        let pushed = try block.applying(edit("lattice") { $0.modifier.grid = [3, 3, 3]; $0.modifier.offsets = middle })
        let center = block.positions.indices.first { length(block.positions[$0] - V3(0, 0, 0.5)) < 1e-5 }!
        XCTAssertEqual(pushed.positions[center].z, 0.75, accuracy: 1e-5)
        let corner = block.positions.indices.first { length(block.positions[$0] - V3(0.5, 0.5, 0.5)) < 1e-5 }!
        XCTAssertEqual(pushed.positions[corner], block.positions[corner], "corners follow only the corner points")
        // A given box smaller than the shape clamps what lies outside to the box faces' motion.
        let boxed = try block.applying(edit("lattice") {
            $0.modifier.grid = [2, 2, 2]; $0.modifier.offsets = lift; $0.modifier.low = V3(-1, -1, -1); $0.modifier.high = V3(1, 1, 1)
        })
        for (a, b) in zip(boxed.positions, block.positions) { XCTAssertEqual(a.y - b.y, (b.y + 1) / 2, accuracy: 1e-5) }
        XCTAssertThrowsError(try block.applying(edit("lattice") { $0.modifier.grid = [2, 2] }))
        XCTAssertThrowsError(try block.applying(edit("lattice") { $0.modifier.grid = [2, 2, 17] }))
        XCTAssertThrowsError(try block.applying(edit("lattice") { $0.modifier.grid = [2, 2, 2]; $0.modifier.offsets = [.zero] })) {
            XCTAssertTrue("\($0)".contains("8 points"), "\($0)")
        }
        XCTAssertThrowsError(try block.applying(edit("lattice") { $0.modifier.grid = [2, 2, 2]; $0.modifier.low = V3(1, 1, 1); $0.modifier.high = V3(0, 2, 2) }))
    }

    func testCurveDeformKeepsLengthsOrStretches() throws {
        let bar = try ShapeRecipe(kind: "box", radius: 0.1, height: 2, edits: [
            PolyEdit(kind: "transform", rotation: V3(0, 0, .pi / 2)),
            PolyEdit(kind: "loopCut", select: .nearest(.edge, to: V3(0, 0.1, 0.1)), count: 31),
        ]).polygons()
        XCTAssertEqual(bar.bounds.high.x - bar.bounds.low.x, 2, accuracy: 1e-5)
        // A half circle of radius 2 is 2π long; the 2 m bar starts at its first point and keeps its length.
        let arc = (0...16).map { i -> V3 in let a = Float(i) / 16 * .pi; return V3(2 * cos(a), 0, 2 * sin(a)) }
        let laid = try bar.applying(edit("curveDeform") { $0.modifier.path = arc })
        assertManifold(laid, closed: true, euler: 2)
        let centerline = laid.positions.map { length(V3($0.x, 0, $0.z)) }
        XCTAssertEqual(centerline.max()!, 2.1, accuracy: 0.01)
        XCTAssertEqual(centerline.min()!, 1.9, accuracy: 0.01)
        func angle(_ p: V3) -> Double { atan2(Double(p.z), Double(p.x)) }
        let far = laid.positions.max { angle($0) < angle($1) }!
        XCTAssertEqual(angle(far), 1, accuracy: 0.02, "2 m along a 2 m radius is one radian")
        XCTAssertEqual(laid.volume, bar.volume, accuracy: bar.volume * 0.01)
        let stretched = try bar.applying(edit("curveDeform") { $0.modifier.path = arc; $0.mode = "stretch" })
        XCTAssertEqual(stretched.bounds.low.x, -2.1, accuracy: 0.01, "stretched over the whole half circle")
        // Radii taper the far end to nothing and a twist turns the cross section.
        let thin = try bar.applying(edit("curveDeform") { $0.modifier.path = [V3(-1, 0, 0), V3(1, 0, 0)]; $0.modifier.radii = [1, 0] })
        XCTAssertLessThan(thin.positions.filter { $0.x > 0.99 }.map { abs($0.y) }.max()!, 1e-4)
        let turned = try bar.applying(edit("curveDeform") { $0.modifier.path = [V3(-1, 0, 0), V3(1, 0, 0)]; $0.modifier.sweep = .pi / 4 })
        let end = turned.positions.filter { $0.x > 0.99 }
        XCTAssertEqual(end.map { abs($0.y) }.max()!, 0.1 * Float(2).squareRoot(), accuracy: 1e-4)
        XCTAssertThrowsError(try bar.applying(edit("curveDeform") { $0.modifier.path = [V3(0, 0, 0)] }))
        XCTAssertThrowsError(try bar.applying(edit("curveDeform") { $0.modifier.path = arc; $0.modifier.radii = [1] }))
    }

    func testArrayFitPathAndCaps() throws {
        let fit = try cube.applying(edit("array") { $0.mode = "fit"; $0.modifier.length = 6.2; $0.offset = V3(1.5, 0, 0) })
        XCTAssertEqual(fit.faceCount, 4 * 6)
        XCTAssertEqual(fit.bounds.high.x, 0.5 + 4.5, accuracy: 1e-5)
        let cap = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 8).polygons()
        let inputs = PolyModifierInputs(operands: ["Knob": cap])
        let capped = try cube.applying(edit("array") {
            $0.count = 3; $0.offset = V3(1, 0, 0); $0.modifier.startCap = "Knob"; $0.modifier.endCap = "Knob"
        }, inputs: inputs)
        XCTAssertEqual(capped.bounds.low.x, -1.5, accuracy: 1e-4)
        XCTAssertEqual(capped.bounds.high.x, 3.5, accuracy: 1e-4)
        XCTAssertEqual(capped.faceCount, 6 * 3 + cap.faceCount * 2)
        XCTAssertThrowsError(try cube.applying(edit("array") { $0.count = 2; $0.modifier.startCap = "Knob" })) { XCTAssertTrue("\($0)".contains("Knob"), "\($0)") }
        let ring = (0...32).map { i -> V3 in let a = Float(i) / 32 * 2 * .pi; return V3(4 * cos(a), 0, 4 * sin(a)) }
        let chain = try cube.applying(edit("array") { $0.mode = "path"; $0.modifier.path = ring; $0.offset = V3(2, 0, 0) })
        XCTAssertEqual(chain.faceCount / 6, Int((8 * Float.pi / 2).rounded(.down)), "one copy per 2 m of a 25 m circle")
        XCTAssertTrue(chain.positions.allSatisfy { abs(length(V3($0.x, 0, $0.z)) - 4) < 0.6 })
        XCTAssertThrowsError(try cube.applying(edit("array") { $0.mode = "fit"; $0.offset = V3(1, 0, 0) }))
        XCTAssertThrowsError(try cube.applying(edit("array") { $0.mode = "fit"; $0.modifier.length = 3; $0.offset = V3(1, 0, 0); $0.count = 2 }))
        XCTAssertThrowsError(try cube.applying(edit("array") { $0.count = 2; $0.modifier.length = 3 }))
    }

    func testCastWireframeWeldScrew() throws {
        let block = try gridBox()
        let round = try block.applying(edit("cast") { $0.mode = "sphere"; $0.radius = 1 })
        XCTAssertTrue(round.positions.allSatisfy { abs(length($0) - 1) < 1e-5 })
        let tube = try block.applying(edit("cast") { $0.mode = "cylinder"; $0.radius = 1 })
        XCTAssertTrue(tube.positions.allSatisfy { length(V3($0.x, 0, $0.z)) < 1e-6 || abs(length(V3($0.x, 0, $0.z)) - 1) < 1e-5 },
                      "points on the axis stay")
        XCTAssertEqual(tube.bounds.high.y, 0.5, accuracy: 1e-6)
        let boxy = try round.applying(edit("cast") { $0.mode = "box"; $0.radius = 0.5 })
        XCTAssertTrue(boxy.positions.allSatisfy { abs(max(abs($0.x), abs($0.y), abs($0.z)) - 0.5) < 1e-5 })
        XCTAssertThrowsError(try block.applying(edit("cast") { _ in }))

        let wire = try cube.applying(edit("wireframe") { $0.amount = 0.1 })
        assertManifold(wire, closed: true)
        // A cube's struts form a genus-5 frame: Euler characteristic 2 − 2·5.
        XCTAssertEqual(wire.vertexCount - wire.edgeCount + wire.faceCount, -8)
        XCTAssertEqual(wire.bounds.high.x, 0.55, accuracy: 1e-4, "centred on the surface by default")
        XCTAssertLessThan(wire.volume, cube.volume * 0.5)

        let apart = try cube.applying(edit("edgeSplit") { _ in })
        XCTAssertEqual(apart.vertexCount, 24)
        XCTAssertEqual(Set(apart.shells()).count, 6)
        let joined = try apart.applying(edit("weld") { _ in })
        XCTAssertEqual(joined.vertexCount, 8)
        assertManifold(joined, closed: true, euler: 2)
        XCTAssertEqual(try apart.applying(edit("weld") { $0.mode = "boundary" }).vertexCount, 8)
        // The box comes with every edge sharp; keep only the lid's four: the lid comes off with four vertices of its own.
        let flagged = try cube.applying(PolyEdit(kind: "sharp", select: .all(.edge), mode: "clear"))
            .applying(PolyEdit(kind: "sharp", select: PolySelector(kind: "box", element: .edge, low: V3(-1, 0.49, -1), high: V3(1, 0.51, 1))))
        XCTAssertEqual(try flagged.applying(edit("edgeSplit") { $0.mode = "sharp" }).vertexCount, 12)
        XCTAssertEqual(try flagged.applying(edit("edgeSplit") { $0.angle = 2 }).vertexCount, 12)
        XCTAssertEqual(try cube.applying(edit("edgeSplit") { $0.mode = "angle"; $0.angle = 2 }).vertexCount, 8)

        // A short open edge at radius 1 screwed twice round with a rise of 0.5 per turn climbs a meter.
        let strip = try ShapeRecipe(kind: "plane", radius: 0.1, height: 0.2, segments: 3).polygons()
            .applying(PolyEdit(kind: "transform", offset: V3(1, 0, 0)))
        let coil = try strip.applying(edit("screw") {
            $0.select = .nearest(.edge, to: V3(1.1, 0, 0)); $0.amount = 0.5; $0.modifier.sweep = 4 * .pi; $0.count = 64
        })
        XCTAssertEqual(coil.bounds.high.y - coil.bounds.low.y, 1, accuracy: 1e-4)
        XCTAssertThrowsError(try strip.applying(edit("screw") { $0.select = .nearest(.edge, to: V3(1.1, 0, 0)) }))
    }

    func testWeightedNormalsReachTheRenderMesh() throws {
        // A long flat slab with a thin chamfer: area weighting keeps the big faces flat.
        let slab = try ShapeRecipe(kind: "box", radius: 1, height: 0.2, edits: [
            PolyEdit(kind: "bevel", amount: 0.02), PolyEdit(kind: "sharp", select: .all(.edge), mode: "clear"),
        ]).polygons()
        let weighted = try slab.applying(edit("weightedNormals") { _ in })
        XCTAssertNotNil(weighted.normalWeighting)
        func topBend(_ m: PolyMesh) throws -> Float {
            let mesh = try m.mesh()
            return mesh.vertices.filter { $0.position.y > 0.0999 }.map { $0.normal.y }.min()!
        }
        XCTAssertGreaterThan(try topBend(weighted), 0.99)
        XCTAssertLessThan(try topBend(slab), 0.95)
        // The choice survives saving and later edits that keep the mesh.
        let moved = try weighted.applying(PolyEdit(kind: "transform", offset: V3(0, 1, 0)))
        XCTAssertEqual(moved.normalWeighting, weighted.normalWeighting)
        let saved = try JSONDecoder().decode(PolyMesh.self, from: JSONEncoder().encode(weighted))
        XCTAssertEqual(saved.normalWeighting, weighted.normalWeighting)
        XCTAssertThrowsError(try slab.applying(edit("weightedNormals") { $0.amount = 0 }))
    }

    func testMaskAndNamedSelectionsFollowLaterEdits() throws {
        let top = PolySelector.faces(facing: V3(0, 1, 0))
        XCTAssertEqual(try cube.applying(edit("mask") { $0.select = top }).faceCount, 1)
        XCTAssertEqual(try cube.applying(edit("mask") { $0.select = top; $0.mode = "remove" }).faceCount, 5)
        XCTAssertThrowsError(try cube.applying(edit("mask") { $0.select = PolySelector(kind: "box", element: .face, low: V3(5, 5, 5), high: V3(6, 6, 6)) }))
        // Save the top, extrude it, subdivide everything, then move only what was the top.
        var recall = PolySelector(kind: "named")
        recall.name = "lid"
        let stack = try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [
            edit("selection") { $0.select = top; $0.modifier.name = "lid" },
            PolyEdit(kind: "extrude", select: top, amount: 0.5),
            PolyEdit(kind: "transform", select: recall, offset: V3(0, 1, 0)),
        ]).polygons()
        XCTAssertEqual(stack.bounds.high.y, 2, accuracy: 1e-5)
        XCTAssertEqual(stack.groups.map(\.name), ["lid"])
        // Catmull-Clark carries the saved faces to their four children each: the lid's 4 quads, removed, leave an open cup.
        let cup = try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [
            edit("selection") { $0.select = top; $0.modifier.name = "lid" }, PolyEdit(kind: "subdivide", count: 1),
            edit("mask") { $0.select = recall; $0.mode = "remove" },
        ]).polygons()
        XCTAssertEqual(cup.faceCount, 20)
        XCTAssertEqual((0..<cup.edgeCount).filter { cup.isBoundary(edge: $0) }.count, 8)
        XCTAssertEqual(cup.groups.first?.faces?.filter { $0 }.count, 0, "the removed faces are gone from the group")
        let saved = try JSONDecoder().decode(PolyMesh.self, from: JSONEncoder().encode(stack))
        XCTAssertEqual(saved.groups, stack.groups)
        XCTAssertThrowsError(try cube.applying(PolyEdit(kind: "transform", select: recall, offset: V3(0, 1, 0)))) {
            XCTAssertTrue("\($0)".contains("lid"), "\($0)")
        }
        XCTAssertThrowsError(try cube.applying(edit("selection") { $0.select = top }))
    }

    func testGradientFadesEveryDeformingKind() throws {
        let block = try gridBox()
        let ramp = PolyGradient(from: V3(0, -0.5, 0), to: V3(0, 0.5, 0), curve: "linear")
        let lifted = try block.applying(edit("transform") { $0.offset = V3(0, 1, 0); $0.modifier.gradient = ramp })
        for (a, b) in zip(lifted.positions, block.positions) { XCTAssertEqual(a.y - b.y, b.y + 0.5, accuracy: 1e-5) }
        let ball = PolyGradient(point: V3(0.5, 0.5, 0.5), radius: 0.5)
        let dented = try block.applying(edit("cast") { $0.mode = "sphere"; $0.radius = 0.1; $0.modifier.gradient = ball })
        XCTAssertEqual(dented.positions.filter { length($0 - V3(-0.5, -0.5, -0.5)) < 1e-4 }.count, 1, "the far corner stays")
        XCTAssertLessThan(length(dented.positions.max { $0.x + $0.y + $0.z < $1.x + $1.y + $1.z }!), 0.866)
        for kind in ["deform", "displace", "smooth", "lattice"] {
            var e = PolyEdit(kind: kind)
            e.modifier.gradient = PolyGradient(from: V3(0, 0, 0), to: V3(0, 0, 0))
            XCTAssertThrowsError(try block.applying(e), kind)
        }
        XCTAssertThrowsError(try block.applying(edit("smooth") { $0.modifier.gradient = PolyGradient(point: .zero) }))
        XCTAssertThrowsError(try block.applying(edit("smooth") { $0.modifier.gradient = PolyGradient(point: .zero, radius: 1, curve: "wavy") }))
        XCTAssertThrowsError(try block.applying(edit("bevel") { $0.modifier.gradient = ramp })) { XCTAssertTrue("\($0)".contains("gradient"), "\($0)") }
    }

    func testDeformStretchShearAndNewNoises() throws {
        let bar = try ShapeRecipe(kind: "box", radius: 0.1, height: 2, edits: [PolyEdit(kind: "loopCut", select: .nearest(.edge, to: V3(0.1, 0, 0.1)), count: 7)]).polygons()
        let long = try bar.applying(edit("deform") { $0.mode = "stretch"; $0.axis = "y"; $0.amount = 2 })
        XCTAssertEqual(long.bounds.high.y - long.bounds.low.y, 4, accuracy: 1e-4)
        XCTAssertEqual(long.volume, bar.volume, accuracy: bar.volume * 1e-4, "stretching keeps the volume")
        let leaned = try bar.applying(edit("deform") { $0.mode = "shear"; $0.axis = "y"; $0.normal = V3(1, 0, 0); $0.amount = 0.5 })
        XCTAssertEqual(leaned.bounds.high.x - leaned.bounds.low.x, 0.2 + 1, accuracy: 1e-4)
        XCTAssertEqual(leaned.volume, bar.volume, accuracy: bar.volume * 1e-4)
        XCTAssertThrowsError(try bar.applying(edit("deform") { $0.mode = "stretch"; $0.axis = "y" }))

        let ball = try sphere(1, 32)
        var lifts: [String: [Float]] = [:]
        for mode in ["cell", "ridged", "billow"] {
            let a = try ball.applying(edit("displace") { $0.mode = mode; $0.amount = 0.1; $0.modifier.size = 0.3 })
            XCTAssertEqual(a, try ball.applying(edit("displace") { $0.mode = mode; $0.amount = 0.1; $0.modifier.size = 0.3 }))
            lifts[mode] = a.positions.map(length)
            XCTAssertTrue(lifts[mode]!.allSatisfy { (0.9 - 1e-5...1.1 + 1e-5).contains($0) }, mode)
            XCTAssertGreaterThan(lifts[mode]!.max()! - lifts[mode]!.min()!, 0.02, mode)
        }
        XCTAssertNotEqual(lifts["cell"], lifts["ridged"])
        let sideways = try ball.applying(edit("displace") { $0.mode = "billow"; $0.amount = 0.1; $0.normal = V3(1, 0, 0) })
        for (a, b) in zip(sideways.positions, ball.positions) {
            XCTAssertEqual(a.y, b.y, accuracy: 1e-6)
            XCTAssertEqual(a.z, b.z, accuracy: 1e-6)
        }
    }

    func testTriangulateModes() throws {
        // A flat twelve-sided ellipse: a fan from its pointed end makes slivers, beauty flips its diagonals to fatter triangles.
        var builder = PolyBuilder(positions: (0..<12).map { i in let a = Float(i) / 12 * 2 * .pi; return V3(3 * cos(a), 0, -sin(a)) })
        builder.face(Array(0..<12), (0..<12).map { _ in V2(0, 0) }, part: 0)
        let disc = try builder.build()
        func leastAngle(_ m: PolyMesh) -> Float {
            var least = Float.pi
            for f in 0..<m.faceCount {
                let r = m.face(f)
                for k in 0..<3 {
                    let p = m.positions[m.corners[r.lowerBound + k]]
                    let a = m.positions[m.corners[r.lowerBound + (k + 1) % 3]] - p, b = m.positions[m.corners[r.lowerBound + (k + 2) % 3]] - p
                    least = min(least, atan2f(length(cross(a, b)), dot(a, b)))
                }
            }
            return least
        }
        let fan = try disc.applying(edit("triangulate") { $0.mode = "fan" })
        let beauty = try disc.applying(edit("triangulate") { $0.mode = "beauty" })
        for m in [fan, beauty] {
            assertManifold(m, closed: false)
            XCTAssertEqual(m.faceCount, 10)
            XCTAssertEqual((0..<m.faceCount).map(m.faceArea).reduce(0, +), disc.faceArea(0), accuracy: 1e-4)
        }
        XCTAssertLessThan(leastAngle(fan), 0.1)
        XCTAssertGreaterThan(leastAngle(beauty), 0.55)
        // A long thin quad: shortest splits along the short diagonal.
        let plank = try cube.applying(edit("mask") { $0.select = .faces(facing: V3(0, 1, 0)) })
            .applying(PolyEdit(kind: "transform", select: .nearest(.vertex, to: V3(0.5, 0.5, 0.5)), offset: V3(2, 0, 2)))
        let short = try plank.applying(edit("triangulate") { $0.mode = "shortest" })
        let longer = try plank.applying(edit("triangulate") { $0.mode = "longest" })
        func diagonal(_ m: PolyMesh) -> Float {
            let pairs = (0..<m.edgeCount).map { e -> Float in
                let h = m.edgeCorners[e]
                return length(m.positions[m.corners[h]] - m.positions[m.corners[m.next(h)]])
            }
            return pairs.max()!
        }
        XCTAssertLessThan(diagonal(short), diagonal(longer))
        XCTAssertThrowsError(try plank.applying(edit("triangulate") { $0.mode = "random" }))
    }

    func testNewFieldsRoundTripAndStayAbsentWhenUnused() throws {
        var e = edit("lattice") { $0.modifier.grid = [2, 3, 4]; $0.modifier.gradient = PolyGradient(point: V3(1, 2, 3), radius: 2, invert: true) }
        e.modifier.low = V3(-1, -1, -1)
        e.modifier.high = V3(1, 1, 1)
        let data = try JSONEncoder().encode(e)
        XCTAssertEqual(try JSONDecoder().decode(PolyEdit.self, from: data), e)
        let plain = String(decoding: try JSONEncoder().encode(PolyEdit(kind: "smooth")), as: UTF8.self)
        for key in ["gradient", "grid", "border", "preserve", "radii", "startCap", "limit", "gap", "sides"] {
            XCTAssertFalse(plain.contains(key), key)
        }
        XCTAssertThrowsError(try JSONDecoder().decode(PolyEdit.self, from: Data(#"{"kind":"smooth","gradient":{"point":[0,0,0],"radius":1,"spin":2}}"#.utf8)))
        XCTAssertThrowsError(try cube.applying(edit("bevel") { $0.modifier.grid = [2, 2, 2] }))
    }
}
