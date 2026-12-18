import XCTest
@testable import Meridian

/// Drawing a cage by hand over a retopology target: snapping, the drawing kinds,
/// patch patterns, symmetry and a cage that follows its target.
final class RetopologyTests: XCTestCase {
    private func edit(_ json: String) throws -> PolyEdit { try JSONDecoder().decode(PolyEdit.self, from: Data(json.utf8)) }
    private func edits(_ json: [String]) throws -> [PolyEdit] { try json.map(edit) }

    /// A flat target in XZ facing +Y, 8 m across.
    private func floor() throws -> PolyMesh {
        var positions: [V3] = [], faces: [[Int]] = []
        let n = 8
        for i in 0...n { for j in 0...n { positions.append(V3(Float(i) - 4, 0, Float(j) - 4)) } }
        for i in 0..<n { for j in 0..<n {
            let a = i * (n + 1) + j
            faces.append([a, a + 1, a + n + 2, a + n + 1])
        } }
        return try PolyMesh(positions: positions, faces: faces)
    }

    private func ball(_ radius: Float = 1) throws -> PolyMesh {
        try ShapeRecipe(kind: "sphere").with { $0.radius = radius; $0.segments = 64 }.polygons()
    }

    private func inputs(_ target: PolyMesh, _ settings: RetopologyTarget = RetopologyTarget(target: "Target")) -> PolyModifierInputs {
        var inputs = PolyModifierInputs()
        inputs.retopology = RetopologyContext(settings, target: target)
        return inputs
    }

    private let empty = try! PolyMesh(positions: [], faces: [])

    private func largestDistance(_ mesh: PolyMesh, from target: PolyMesh) -> Float {
        let tree = SurfaceTree(target)
        return mesh.positions.map { tree.closest(to: $0)?.distance ?? .infinity }.max() ?? 0
    }

    // MARK: Snapping

    func testDrawnCornersLandOnTheTargetAndJoinOpenVerticesWithinTheLimit() throws {
        let target = try floor(), given = inputs(target)
        var cage = try empty.applying(edit(#"{"kind":"drawFace","points":[[0,0.5,0],[1,0.3,0],[1,0.2,1],[0,0.9,1]]}"#), inputs: given)
        XCTAssertEqual(cage.faceCount, 1)
        XCTAssertTrue(cage.positions.allSatisfy { $0.y == 0 }, "every corner is laid on the floor")
        XCTAssertGreaterThan(cage.faceNormal(0).y, 0.99, "a free face faces the same way as the target")

        // Two corners within 0.01 of open vertices join them; one 0.011 away does not.
        let joined = try cage.applying(edit(#"{"kind":"drawFace","points":[[1.009,0,0],[2,0,0],[2,0,1],[1,0,1.009]],"limit":0.01}"#), inputs: given)
        XCTAssertEqual(joined.vertexCount, 6)
        XCTAssertEqual(joined.faceCount, 2)
        assertManifold(joined)
        let apart = try cage.applying(edit(#"{"kind":"drawFace","points":[[1.011,0,0],[2,0,0],[2,0,1],[1,0,1.011]],"limit":0.01}"#), inputs: given)
        XCTAssertEqual(apart.vertexCount, 8)

        // The default limit is a quarter of the mean side: 0.2 away on 1 m sides joins.
        cage = try cage.applying(edit(#"{"kind":"drawFace","points":[[1.2,0,0.1],[2,0,0],[2,0,1],[1.1,0,1.2]]}"#), inputs: given)
        XCTAssertEqual(cage.vertexCount, 6)
        XCTAssertTrue(cage.faceNormal(1).y > 0.99, "the new face winds with its neighbour")

        // A triangle closes against two open vertices and adds one.
        let triangle = try cage.applying(edit(#"{"kind":"drawFace","points":[[2,0,0],[2,0,1],[3,0,0.5]]}"#), inputs: given)
        XCTAssertEqual(triangle.vertexCount, 7)
        XCTAssertEqual(triangle.retopologyReport().triangles, 1)
    }

    func testMovedAndCreatedVerticesStayOnACurvedTarget() throws {
        let target = try ball(), given = inputs(target)
        let strip = try empty.applying(edit(#"{"kind":"drawStrip","points":[[-0.6,0.2,1.2],[0.6,0.2,1.2]],"amount":0.2,"count":6}"#), inputs: given)
        XCTAssertEqual(strip.faceCount, 6)
        XCTAssertEqual(strip.vertexCount, 14)
        XCTAssertLessThan(largestDistance(strip, from: target), 1e-5)
        assertManifold(strip)
        XCTAssertTrue((0..<strip.faceCount).allSatisfy { dot(strip.faceNormal($0), normalized(strip.faceCenter($0))) > 0.9 }, "faces point out of the ball")

        // A loop cut on the surface puts its new vertices on the sphere, not on the chords between the old ones.
        let cut = try edit(#"{"kind":"loopCut","select":{"kind":"index","element":"edge","indices":[0]},"count":3}"#)
        let plain = try strip.applying(cut)
        let laid = try strip.applying(cut, inputs: given)
        XCTAssertEqual(plain.vertexCount, laid.vertexCount)
        XCTAssertGreaterThan(largestDistance(plain, from: target), 1e-3, "without a target the cut runs through the ball")
        XCTAssertLessThan(largestDistance(laid, from: target), 1e-5)

        // A move lands at the nearest point.
        let moved = try strip.applying(edit(#"{"kind":"transform","select":{"kind":"all","element":"vertex"},"offset":[0,0,0.3]}"#), inputs: given)
        XCTAssertLessThan(largestDistance(moved, from: target), 1e-5)

        // An offset keeps the cage above the surface.
        let raised = try empty.applying(edit(#"{"kind":"drawStrip","points":[[-0.6,0.2,1.2],[0.6,0.2,1.2]],"amount":0.2,"count":6}"#),
                                        inputs: inputs(target, RetopologyTarget(target: "Target", offset: 0.01)))
        for p in raised.positions { XCTAssertEqual(SurfaceTree(target).closest(to: p)!.distance, 0.01, accuracy: 2e-4) }
    }

    func testPixelsOfAPictureLandWhereTheViewSeesTheTarget() throws {
        let target = try ball(), given = inputs(target)
        let view = InspectionView(yaw: 0, pitch: 0, target: .zero, size: 2)
        let json = try String(decoding: JSONEncoder().encode(view), as: UTF8.self)
        let face = try empty.applying(edit(#"{"kind":"drawFace","pixels":[[0.45,0.45],[0.45,0.55],[0.55,0.55],[0.55,0.45]],"view":\#(json)}"#), inputs: given)
        XCTAssertEqual(face.faceCount, 1)
        XCTAssertLessThan(largestDistance(face, from: target), 1e-5)
        let front = view.eye.z > 0
        for p in face.positions {
            XCTAssertEqual(p.z > 0, front, "the corners are on the side facing the eye")
            XCTAssertEqual(view.project(p)!.uv.x, 0.5, accuracy: 0.06)
        }
        XCTAssertGreaterThan(dot(face.faceNormal(0), view.eye), 0, "a face drawn on a picture faces its eye")
        XCTAssertThrowsError(try empty.applying(edit(#"{"kind":"drawFace","pixels":[[0,0],[0.01,0],[0,0.01]],"view":\#(json)}"#), inputs: given)) {
            XCTAssertTrue("\($0)".contains("does not meet the target"), "\($0)")
        }
        XCTAssertThrowsError(try edit(#"{"kind":"drawFace","pixels":[[0.4,0.4],[0.5,0.4],[0.5,0.5]]}"#).validate())
    }

    // MARK: Rows and relaxing

    func testExtendLoopGrowsRowsAlongTheSurface() throws {
        let target = try floor(), given = inputs(target)
        let quad = try empty.applying(edit(#"{"kind":"drawFace","points":[[0,0,0],[1,0,0],[1,0,1],[0,0,1]]}"#), inputs: given)
        let border = try edit(#"{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[0.9,-1,-1],"high":[1.1,1,2]},"amount":0.5,"count":2}"#)
        let grown = try quad.applying(border, inputs: given)
        XCTAssertEqual(grown.faceCount, 3)
        XCTAssertEqual(grown.vertexCount, 8)
        assertManifold(grown)
        XCTAssertEqual(grown.bounds.high.x, 1.5, accuracy: 1e-4, "two rows reaching 0.5 m outward from x = 1")
        XCTAssertTrue(grown.positions.allSatisfy { $0.y == 0 })
        XCTAssertTrue((0..<grown.faceCount).allSatisfy { grown.faceNormal($0).y > 0.99 })

        // The whole border of a quad grows into a ring around it.
        let ring = try quad.applying(edit(#"{"kind":"extendLoop","select":{"kind":"boundary"},"amount":0.25}"#), inputs: given)
        XCTAssertEqual(ring.faceCount, 5)
        XCTAssertEqual(ring.vertexCount, 8)
        XCTAssertEqual(ring.bounds.low.x, -0.25, accuracy: 1e-3)
        XCTAssertEqual(ring.bounds.high.z, 1.25, accuracy: 1e-3)
        assertManifold(ring)
    }

    func testRelaxOnSurfaceEvensTheInsideAndKeepsTheBorder() throws {
        let target = try ball()
        // A 4 × 4 grid of quads on the front of the ball, with nine inner vertices.
        let tree = SurfaceTree(target)
        var points: [V3] = [], faces: [[Int]] = []
        for i in 0...4 { for j in 0...4 { points.append(tree.closest(to: V3(Float(i) * 0.15 - 0.3, Float(j) * 0.15 - 0.3, 1))!.position) } }
        for i in 0..<4 { for j in 0..<4 { faces.append([i * 5 + j, (i + 1) * 5 + j, (i + 1) * 5 + j + 1, i * 5 + j + 1]) } }
        let cage = try PolyMesh(positions: points, faces: faces)
        // Push the inner vertices off centre, then relax them back.
        let inner = (0..<cage.vertexCount).filter { !cage.isBoundary(vertex: $0) }
        XCTAssertFalse(inner.isEmpty)
        var pushed = cage.positions
        for v in inner { pushed[v] += V3(0.08, 0.05, 0) }
        let rough = try cage.moving(pushed)
        let relaxed = try rough.applying(edit(#"{"kind":"relaxOnSurface","count":40}"#), inputs: inputs(target))
        for v in 0..<cage.vertexCount where cage.isBoundary(vertex: v) {
            XCTAssertEqual(relaxed.positions[v], rough.positions[v], "border vertex \(v) is held")
        }
        XCTAssertLessThan(largestDistance(relaxed, from: target), 1e-5)
        func spread(_ m: PolyMesh) -> Float { inner.map { length(m.positions[$0] - cage.positions[$0]) }.max()! }
        XCTAssertLessThan(spread(relaxed), spread(rough) * 0.5)
        // Without a target the cage's own normals give the tangent planes.
        let free = try rough.applying(edit(#"{"kind":"relaxOnSurface","count":40}"#), inputs: PolyModifierInputs())
        XCTAssertLessThan(spread(free), spread(rough) * 0.5)
    }

    func testFacesDrawnInAnyOrderCloseIntoARing() throws {
        // Faces that touch the cage only at a corner keep a vertex of their own there until a face between closes the gap.
        let given = inputs(try floor())
        var cage = empty
        for (i, j) in [(0, 0), (0, 1), (0, 2), (1, 0), (1, 2), (2, 0), (2, 1), (2, 2)] {
            let x = Float(i) - 1.5, z = Float(j) - 1.5
            cage = try cage.applying(edit(#"{"kind":"drawFace","points":[[\#(x),0,\#(z)],[\#(x + 1),0,\#(z)],[\#(x + 1),0,\#(z + 1)],[\#(x),0,\#(z + 1)]]}"#), inputs: given)
        }
        XCTAssertEqual(cage.faceCount, 8)
        XCTAssertEqual(cage.vertexCount, 16, "every corner is shared once the ring is closed")
        assertManifold(cage)
        XCTAssertEqual(cage.boundaryLoops().map(\.count).sorted(), [4, 12])
        let filled = try cage.applying(edit(#"{"kind":"fillPatch","point":[0,0,0]}"#), inputs: given)
        XCTAssertEqual(filled.faceCount, 9)
    }

    // MARK: Patches

    /// A ring of quads around a hole whose border has the given corners and edges per side, on the floor.
    private func ring(corners: [V2], edges: [Int]) throws -> PolyMesh {
        var inner: [V3] = []
        for (k, a) in corners.enumerated() {
            let b = corners[(k + 1) % corners.count]
            for i in 0..<edges[k] {
                let t = Float(i) / Float(edges[k])
                let p = a + (b - a) * t
                inner.append(V3(p.x, 0, p.y))
            }
        }
        let n = inner.count, outer = inner.map { V3($0.x * 1.6, 0, $0.z * 1.6) }
        var faces: [[Int]] = []
        for i in 0..<n { faces.append([i, (i + 1) % n, n + (i + 1) % n, n + i]) }
        var mesh = try PolyMesh(positions: inner + outer, faces: faces)
        if mesh.faceNormal(0).y < 0 { mesh = try PolyMesh(positions: inner + outer, faces: faces.map { $0.reversed() }) }
        return mesh
    }

    private func regular(_ sides: Int, radius: Float = 1) -> [V2] {
        (0..<sides).map { k in
            let a = Float(k) * 2 * .pi / Float(sides) + 0.3
            return V2(cosf(a), sinf(a)) * radius
        }
    }

    private func assertFilled(_ filled: PolyMesh, from ring: PolyMesh, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let report = filled.retopologyReport()
        XCTAssertTrue(report.allQuads, "\(label): not all quads, \(report.notQuads)", file: file, line: line)
        XCTAssertEqual(report.openEdges, ring.retopologyReport().openEdges / 2, "\(label): only the outer border stays open", file: file, line: line)
        XCTAssertTrue(filled.positions.allSatisfy { $0.y == 0 }, "\(label): the patch lies on the floor", file: file, line: line)
        XCTAssertTrue((0..<filled.faceCount).allSatisfy { filled.faceNormal($0).y > 0.2 }, "\(label): every quad faces up", file: file, line: line)
        assertManifold(filled, file: file, line: line)
    }

    func testFillPatchFillsEverySupportedBorderWithQuads() throws {
        let given = inputs(try floor()), point = #"[0.3,0,0]"#
        var cases = 0
        // Four sides: every pair of edge counts.
        for p in 1...5 { for q in 1...5 {
            let border = try ring(corners: [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)], edges: [p, q, p, q])
            let filled = try border.applying(edit(#"{"kind":"fillPatch","point":\#(point),"count":4}"#), inputs: given)
            assertFilled(filled, from: border, "4 sides \(p)×\(q)")
            XCTAssertEqual(filled.faceCount - border.faceCount, p * q)
            cases += 1
        } }
        // Three sides: the edge counts must allow a centre with three spokes, a + b + c even and each below the sum of the others.
        for a in 1...6 { for b in a...6 { for c in b...6 where (a + b + c) % 2 == 0 && c < a + b {
            let border = try ring(corners: regular(3), edges: [a, b, c])
            let filled = try border.applying(edit(#"{"kind":"fillPatch","point":\#(point)}"#), inputs: given)
            assertFilled(filled, from: border, "3 sides \(a),\(b),\(c)")
            cases += 1
        } } }
        // Five sides.
        for edges in [[2, 2, 2, 2, 2], [3, 2, 2, 2, 3], [2, 3, 3, 2, 4], [4, 4, 4, 4, 4], [3, 3, 3, 3, 4], [5, 3, 3, 4, 3]] {
            let border = try ring(corners: regular(5), edges: edges)
            let filled = try border.applying(edit(#"{"kind":"fillPatch","point":\#(point)}"#), inputs: given)
            assertFilled(filled, from: border, "5 sides \(edges)")
            cases += 1
        }
        // Two sides and circles of every even size, with the side count asked for.
        for n in stride(from: 4, through: 40, by: 2) {
            for sides in 2...5 where n >= [2: 4, 3: 6, 4: 4, 5: 10][sides]! {
                let border = try ring(corners: regular(n), edges: [Int](repeating: 1, count: n))
                let filled = try border.applying(edit(#"{"kind":"fillPatch","point":\#(point),"count":\#(sides)}"#), inputs: given)
                assertFilled(filled, from: border, "circle of \(n), \(sides) sides")
                cases += 1
            }
        }
        XCTAssertGreaterThan(cases, 100)
    }

    func testFillPatchFindsTheCornersOfTheBorder() throws {
        let given = inputs(try floor())
        let square = try ring(corners: [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)], edges: [3, 3, 3, 3])
        let grid = try square.applying(edit(#"{"kind":"fillPatch","point":[0,0,0]}"#), inputs: given)
        XCTAssertEqual(grid.faceCount - square.faceCount, 9, "a square of three edges a side is a 3 × 3 grid")
        let inner = (0..<grid.vertexCount).filter { !grid.isBoundary(vertex: $0) && grid.positions[$0].x.magnitude < 1 && grid.positions[$0].z.magnitude < 1 }
        XCTAssertEqual(inner.count, 4)
        XCTAssertTrue(grid.retopologyReport().poles.allSatisfy { abs($0.position.x) >= 0.99 || abs($0.position.z) >= 0.99 }, "no pole inside a grid")

        let triangle = try ring(corners: regular(3), edges: [2, 2, 2])
        let three = try triangle.applying(edit(#"{"kind":"fillPatch","point":[0,0,0]}"#), inputs: given)
        XCTAssertEqual(three.faceCount - triangle.faceCount, 3, "a triangle of two edges a side is three quads around a centre")
        let middle = three.retopologyReport().poles.filter { length($0.position) < 0.5 }
        XCTAssertEqual(middle.map(\.valence), [3], "with one three-pole in the middle")

        // Points choose the corners: a two-sided lens between two points of a circle.
        let circle = try ring(corners: regular(12), edges: [Int](repeating: 1, count: 12))
        let a = circle.positions[0], b = circle.positions[6]
        let lens = try circle.applying(edit(#"{"kind":"fillPatch","point":[0,0,0],"points":[[\#(a.x),0,\#(a.z)],[\#(b.x),0,\#(b.z)]]}"#), inputs: given)
        assertFilled(lens, from: circle, "lens")

        // An odd border cannot be all quads.
        let odd = try ring(corners: regular(7), edges: [Int](repeating: 1, count: 7))
        XCTAssertThrowsError(try odd.applying(edit(#"{"kind":"fillPatch","point":[0,0,0]}"#), inputs: given)) {
            XCTAssertTrue("\($0)".contains("even number of border edges"), "\($0)")
        }
        // A patch also fills without a target, flat between its border.
        let flat = try square.applying(edit(#"{"kind":"fillPatch","point":[0,0,0]}"#))
        XCTAssertEqual(flat.faceCount - square.faceCount, 9)
    }

    // MARK: Symmetry

    func testSymmetryKeepsAnExactMirrorWithAWeldedCentre() throws {
        let target = try ball(), settings = RetopologyTarget(target: "Target", symmetry: "x")
        let given = inputs(target, settings)
        // One face on the right is mirrored onto the left.
        var cage = try empty.applying(edit(#"{"kind":"drawFace","points":[[0.3,0.1,1],[0.5,0.1,1],[0.5,0.3,1],[0.3,0.3,1]]}"#), inputs: given)
        XCTAssertEqual(cage.faceCount, 2)
        XCTAssertEqual(cage.retopologyReport(on: try given.retopologySurface()).symmetric, true)

        // A strip across the middle meets itself on the plane: its centre vertices sit exactly at x = 0 and are shared.
        cage = try cage.applying(edit(#"{"kind":"drawStrip","points":[[-0.45,-0.3,1],[0.45,-0.3,1]],"amount":0.15,"count":6}"#), inputs: given)
        let surface = try XCTUnwrap(try given.retopologySurface())
        XCTAssertTrue(cage.positions.allSatisfy { $0.x == 0 || abs($0.x) > surface.weld }, "nothing is left just off the plane")
        let centre = cage.positions.filter { $0.x == 0 }
        XCTAssertEqual(centre.count, 2)
        for e in 0..<cage.edgeCount where cage.isBoundary(edge: e) {
            let (a, b) = cage.edgeVertices(e)
            XCTAssertFalse(cage.positions[a].x == 0 && cage.positions[b].x == 0, "no open seam on the plane")
        }
        assertManifold(cage)
        let report = cage.retopologyReport(on: surface)
        XCTAssertEqual(report.symmetric, true)
        XCTAssertLessThan(report.vertexDistance!, 1e-5)

        // An edit on the left side wins and is mirrored to the right.
        let moved = try cage.applying(edit(#"{"kind":"transform","select":{"kind":"box","element":"vertex","low":[-0.6,0,0],"high":[-0.2,0.5,2]},"offset":[0,0.05,0]}"#), inputs: given)
        XCTAssertEqual(moved.retopologyReport(on: surface).symmetric, true)
        let right = moved.positions.filter { $0.x > 0.2 && $0.y > 0 }.map(\.y).max()!
        let before = cage.positions.filter { $0.x > 0.2 && $0.y > 0 }.map(\.y).max()!
        XCTAssertGreaterThan(right, before + 0.03, "the right side moved with the left")
        // Every vertex has its exact mirror image, bit for bit.
        let bits = Set(moved.positions.map(PositionKey.init))
        for p in moved.positions { XCTAssertTrue(bits.contains(PositionKey(V3(-p.x, p.y, p.z))) || p.x == 0) }
    }

    // MARK: The scene

    func testACageFollowsItsTargetWhenTheTargetChanges() throws {
        let game = Game(terrain: false)
        var ball = ShapeRecipe(kind: "sphere")
        ball.radius = 1
        ball.segments = 48
        try game.modelShape(ball, as: "Ball")
        try game.setRetopologyTarget(RetopologyTarget(target: "Ball"), of: "Cage")
        XCTAssertEqual(try game.shapePolygons("Cage").faceCount, 0, "a new cage starts empty")
        var cage = try XCTUnwrap(game.shapes["Cage"])
        cage.edits = try edits([
            #"{"kind":"drawStrip","points":[[-0.6,0,1.2],[0.6,0,1.2]],"normal":[0,0,-1],"amount":0.2,"count":6}"#,
            #"{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[-2,0.05,-2],"high":[2,2,2]},"amount":0.2}"#,
        ])
        try game.modelShape(cage, as: "Cage")
        XCTAssertEqual(game.shapeDependants(of: "Ball"), ["Cage"])
        let before = try game.shapePolygons("Cage")
        XCTAssertEqual(before.faceCount, 12)
        for p in before.positions { XCTAssertEqual(length(p), 1, accuracy: 5e-3) }

        ball.radius = 1.5
        try game.modelShape(ball, as: "Ball")
        let after = try game.shapePolygons("Cage")
        XCTAssertEqual(after.faceCount, 12)
        for p in after.positions { XCTAssertEqual(length(p), 1.5, accuracy: 7e-3, "the cage lies on the larger ball") }
        let report = try game.retopologyReport("Cage")
        XCTAssertEqual(report.target, "Ball")
        XCTAssertLessThan(report.vertexDistance!, 1e-5)
        XCTAssertLessThan(report.distance!, 0.02, "face centres sag a little below the ball")
        XCTAssertEqual(report.flippedCount, 0)

        // The saved recipe keeps the target, and only when it is set.
        let saved = try String(decoding: JSONEncoder().encode(game.shapes["Cage"]!), as: UTF8.self)
        XCTAssertTrue(saved.contains(#""retopology":{"target":"Ball"}"#), saved)
        XCTAssertFalse(try String(decoding: JSONEncoder().encode(game.shapes["Ball"]!), as: UTF8.self).contains("retopology"))
        let decoded = try JSONDecoder().decode(ShapeRecipe.self, from: Data(saved.utf8))
        XCTAssertEqual(decoded.retopology, RetopologyTarget(target: "Ball"))

        // A failed change leaves the scene as it was.
        var broken = game.shapes["Cage"]!
        broken.edits! += [try edit(#"{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[5,5,5],"high":[6,6,6]},"amount":0.1}"#)]
        XCTAssertThrowsError(try game.modelShape(broken, as: "Cage"))
        XCTAssertEqual(game.shapes["Cage"]?.edits?.count, 2)
        XCTAssertThrowsError(try game.setRetopologyTarget(RetopologyTarget(target: "Nothing"), of: "Cage")) {
            XCTAssertTrue("\($0)".contains("no shape, mesh or model named Nothing"), "\($0)")
        }
        XCTAssertEqual(game.shapes["Cage"]?.retopology?.target, "Ball")
        XCTAssertThrowsError(try game.setRetopologyTarget(RetopologyTarget(target: "Cage"), of: "Cage"))
        XCTAssertThrowsError(try game.setRetopologyTarget(RetopologyTarget(target: "Ball", symmetry: "w"), of: "Cage"))

        // Clearing the target leaves the edits, which then run without it.
        try game.setRetopologyTarget(nil, of: "Cage")
        XCTAssertNil(game.shapes["Cage"]?.retopology)
        XCTAssertTrue(game.shapeDependants(of: "Ball").isEmpty)
    }

    func testTheSameStackGivesTheSameBytes() throws {
        let stack = try edits([
            #"{"kind":"drawStrip","points":[[-0.6,0.2,1.2],[0,0.4,1.2],[0.6,0.2,1.2]],"amount":0.2,"size":0.15}"#,
            #"{"kind":"extendLoop","select":{"kind":"boundary"},"amount":0.1,"count":2}"#,
            #"{"kind":"relaxOnSurface"}"#,
        ])
        let first = try empty.applying(stack, inputs: inputs(try ball(), RetopologyTarget(target: "Target", symmetry: "x")))
        let second = try empty.applying(stack, inputs: inputs(try ball(), RetopologyTarget(target: "Target", symmetry: "x")))
        XCTAssertEqual(first.positions.map(PositionKey.init), second.positions.map(PositionKey.init))
        XCTAssertEqual(first.corners, second.corners)
    }

    func testFieldsAreCheckedBeforeAnythingRuns() throws {
        let refusals: [(String, String)] = [
            (#"{"kind":"drawFace","points":[[0,0,0],[1,0,0]]}"#, "3 or 4 points"),
            (#"{"kind":"drawFace","points":[[0,0,0],[1,0,0],[1,1,0]],"pixels":[[0,0],[1,0],[1,1]]}"#, "pixels need the view"),
            (#"{"kind":"drawStrip","points":[[0,0,0],[1,0,0]]}"#, "width"),
            (#"{"kind":"drawStrip","points":[[0,0,0],[1,0,0]],"amount":0.1,"count":3,"size":0.2}"#, "count or size"),
            (#"{"kind":"extendLoop","amount":0.1}"#, "open edges"),
            (#"{"kind":"fillPatch","points":[[0,0,0]]}"#, "2...5"),
            (#"{"kind":"fillPatch","count":6}"#, "count"),
            (#"{"kind":"relaxOnSurface","amount":2}"#, "0...1"),
            (#"{"kind":"drawFace","points":[[0,0,0],[1,0,0],[1,1,0]],"limit":-1}"#, "limit"),
            (#"{"kind":"relaxOnSurface","size":1}"#, "size"),
        ]
        for (json, phrase) in refusals {
            XCTAssertThrowsError(try edit(json).validate(), json) { XCTAssertTrue("\($0)".contains(phrase), "\(json): \($0)") }
        }
        XCTAssertThrowsError(try JSONDecoder().decode(RetopologyTarget.self, from: Data(#"{"target":"A","mirror":"x"}"#.utf8)))
    }

    func testUVEditsStayUnmirroredOnSymmetricTargetAndSeamsSurviveSymmetry() throws {
        let target = try ball(), given = inputs(target, RetopologyTarget(target: "Target", symmetry: "x"))
        let sphere = try ShapeRecipe(kind: "box", radius: 0.7, height: 1.4, edits: [PolyEdit(kind: "subdivide", count: 1)]).polygons()
        let unwrapped = try sphere.applying(try edits([
            #"{"kind":"uvUnwrap","mode":"charts"}"#,
            #"{"kind":"uvRelax","count":10}"#,
            #"{"kind":"uvPack","rotate":"any","margin":4}"#,
        ]), inputs: given)
        let metrics = try unwrapped.uvLayout(resolution: 512)
        XCTAssertEqual(metrics.overlap, 0, accuracy: 1e-6, "UV edits must not mirror +X UVs onto -X")
        XCTAssertEqual(metrics.flipped, 0, "UV edits must not flip one side's UV winding")
        XCTAssertEqual(metrics.mirrored, 0)
        XCTAssertGreaterThan(metrics.coverage, 0.5)

        // Seams marked on one side remain intact and mirror when a later geometry edit runs.
        let seamed = try sphere.applying(try edits([
            #"{"kind":"seam","select":{"kind":"nearest","element":"edge","point":[0.7,0,0]}}"#,
            #"{"kind":"relaxOnSurface","count":1}"#,
        ]), inputs: given)
        XCTAssertEqual(seamed.seams.filter { $0 }.count, 2, "seam edge and its mirror survive symmetrize")
    }
}

private extension ShapeRecipe {
    func with(_ change: (inout ShapeRecipe) -> Void) -> ShapeRecipe {
        var copy = self
        change(&copy)
        return copy
    }
}
