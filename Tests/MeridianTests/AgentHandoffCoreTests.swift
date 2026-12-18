import Foundation
import XCTest
@testable import Meridian

final class AgentHandoffCoreTests: XCTestCase {
    // MARK: - Item 1: Symmetry-plane notch closing

    private func openNonBorderCount(_ cage: QuadCage) -> Int {
        struct Side: Hashable { let a, b: Int32 }
        var used = Set<Side>()
        for q in cage.quads {
            let n = q.w < 0 ? 3 : 4
            for k in 0..<n { used.insert(Side(a: q[k], b: q[(k + 1) % n])) }
        }
        var open = 0
        for (f, q) in cage.quads.enumerated() {
            let n = q.w < 0 ? 3 : 4
            for k in 0..<n where cage.lines[f] & (16 << UInt8(k)) == 0 {
                if !used.contains(Side(a: q[(k + 1) % n], b: q[k])) { open += 1 }
            }
        }
        return open
    }

    func testCloseSymmetryNotchesForLengthsOneThroughFour() {
        // m = 2: two adjacent quads with a 2-edge open chain from plane v0 -> off-plane v1 -> plane v2.
        // The filling face must walk v0 -> v1 -> v2, so existing faces have directed sides v1->v0 and v2->v1.
        do {
            var cage = QuadCage()
            let basePositions = [
                D3(0, 0, 0),    // 0: on plane (head)
                D3(1, 0, 1),    // 1: off plane
                D3(0, 0, 2),    // 2: on plane (tail)
                D3(0, 0, -1),   // 3: on plane
                D3(1, 0, -1),   // 4: off plane
                D3(1, 0, 3),    // 5: off plane
                D3(0, 0, 3),    // 6: on plane
            ]
            cage.position = basePositions
            cage.hold = [.line, .free, .line, .line, .free, .free, .line]
            cage.triangle = [Int32](repeating: 0, count: 7)
            // Quad A: (3, 4, 1, 0) -> side 2 is 1->0 (unpaired, non-border); outer sides & plane border flagged.
            // Quad B: (2, 1, 5, 6) -> side 0 is 2->1 (unpaired, non-border); outer sides & plane border flagged.
            cage.quads = [SIMD4(3, 4, 1, 0), SIMD4(2, 1, 5, 6)]
            cage.lines = [(17 << 0) | (17 << 1) | (17 << 3), (17 << 1) | (17 << 2) | (17 << 3)]
            let added = cage.closeSymmetryNotches(axis: 0) { var p = $0; p.x = 0; return p }
            XCTAssertEqual(added, 1)
            XCTAssertEqual(openNonBorderCount(cage), 0)
            XCTAssertEqual(cage.position.count, 8)
            XCTAssertEqual(cage.position[7].x, 0, accuracy: 1e-12)
            XCTAssertTrue(cage.quads.allSatisfy { $0.w >= 0 })
            // New quad should start at off-plane vertex 1 so the fan diagonal stays non-degenerate.
            XCTAssertEqual(cage.quads[2].x, 1)

            // m = 2 with spurious border flag on off-plane notch edges: normalizeSymmetryBorders clears them
            // while keeping the true on-plane border bits and marking an unmarked unpaired on-plane side.
            var spurious = QuadCage()
            spurious.position = basePositions
            spurious.hold = [.free, .free, .line, .line, .free, .free, .line]
            spurious.triangle = [Int32](repeating: 0, count: 7)
            spurious.quads = [SIMD4(3, 4, 1, 0), SIMD4(2, 1, 5, 6)]
            spurious.lines = [(17 << 2), (17 << 0) | (17 << 3)]
            spurious.normalizeSymmetryBorders(axis: 0, planeOnly: true)
            XCTAssertEqual(spurious.lines[0], 17 << 3)
            XCTAssertEqual(spurious.lines[1], 17 << 3)
            // On-plane vertex 0 started .free; normalizeSymmetryBorders locks it to .line so settle keeps it on x = 0.
            XCTAssertEqual(spurious.hold[0], .line)
            var settled = spurious
            settled.settle(rounds: 4, threads: 1) { pts, _ in pts }
            XCTAssertEqual(settled.position[0].x, 0, accuracy: 1e-12)
            // Also lock the outer test boundary so closeSymmetryNotches only operates on the 2-edge notch.
            spurious.lines[0] |= (17 << 0) | (17 << 1)
            spurious.lines[1] |= (17 << 1) | (17 << 2)
            let spuriousAdded = spurious.closeSymmetryNotches(axis: 0) { var p = $0; p.x = 0; return p }
            XCTAssertEqual(spuriousAdded, 1)
            XCTAssertEqual(openNonBorderCount(spurious), 0)
            XCTAssertTrue(spurious.quads.allSatisfy { $0.w >= 0 })
        }

        // m = 3: 3-edge open chain v0 -> v1 -> v2 -> v3 closes directly with one quad (border v3 -> v0).
        do {
            var cage = QuadCage()
            cage.position = [
                D3(0, 0, 0),  // 0 plane
                D3(1, 0, 0),  // 1
                D3(1, 0, 1),  // 2
                D3(0, 0, 1),  // 3 plane
                D3(2, 0, 0),  // 4
                D3(2, 0, 1),  // 5
                D3(0, 0, -1), // 6 plane
                D3(1, 0, -1), // 7
                D3(1, 0, 2),  // 8
                D3(0, 0, 2),  // 9 plane
            ]
            cage.hold = [.line, .free, .free, .line, .free, .free, .line, .free, .free, .line]
            cage.triangle = [Int32](repeating: 0, count: 10)
            cage.quads = [
                SIMD4(6, 7, 1, 0), // 1->0 open, 0->6 border
                SIMD4(1, 4, 5, 2), // 2->1 open
                SIMD4(3, 2, 8, 9), // 3->2 open, 9->3 border
            ]
            cage.lines = [
                (17 << 0) | (17 << 1) | (17 << 3),
                (17 << 0) | (17 << 1) | (17 << 2),
                (17 << 1) | (17 << 2) | (17 << 3),
            ]
            let added = cage.closeSymmetryNotches(axis: 0) { var p = $0; p.x = 0; return p }
            XCTAssertEqual(added, 1)
            XCTAssertEqual(openNonBorderCount(cage), 0)
            XCTAssertTrue(cage.quads.allSatisfy { $0.w >= 0 })
        }

        // m = 4: 4-edge open chain adds 1 midpoint vertex and 2 quads (6-gon filled with 2 quads).
        do {
            var cage = QuadCage()
            cage.position = [
                D3(0, 0, 0),  // 0 plane
                D3(1, 0, 0),  // 1
                D3(1, 0, 1),  // 2
                D3(1, 0, 2),  // 3
                D3(0, 0, 2),  // 4 plane
                D3(0, 0, -1), // 5 plane
                D3(1, 0, -1), // 6
                D3(2, 0, 0),  // 7
                D3(2, 0, 1),  // 8
                D3(2, 0, 2),  // 9
                D3(1, 0, 3),  // 10
                D3(0, 0, 3),  // 11 plane
            ]
            cage.hold = [QuadCage.Hold](repeating: .free, count: 12)
            cage.hold[0] = .line; cage.hold[4] = .line; cage.hold[5] = .line; cage.hold[11] = .line
            cage.triangle = [Int32](repeating: 0, count: 12)
            cage.quads = [
                SIMD4(5, 6, 1, 0),
                SIMD4(1, 7, 8, 2),
                SIMD4(2, 8, 9, 3),
                SIMD4(4, 3, 10, 11),
            ]
            cage.lines = [
                (17 << 0) | (17 << 1) | (17 << 3),
                (17 << 0) | (17 << 1) | (17 << 2),
                (17 << 0) | (17 << 1) | (17 << 2),
                (17 << 1) | (17 << 2) | (17 << 3),
            ]
            let added = cage.closeSymmetryNotches(axis: 0) { var p = $0; p.x = 0; return p }
            XCTAssertEqual(added, 2)
            XCTAssertEqual(openNonBorderCount(cage), 0)
            XCTAssertTrue(cage.quads.allSatisfy { $0.w >= 0 })
            XCTAssertEqual(cage.position.last?.x ?? 1, 0, accuracy: 1e-12)
        }

        // m = 1: single unpaired edge lying on the plane gets flagged as border with no new face.
        do {
            var cage = QuadCage()
            cage.position = [
                D3(0, 0, 0), D3(0, 0, 1), D3(1, 0, 1), D3(1, 0, 0),
                D3(2, 0, 0), D3(2, 0, 1), D3(1, 0, 2), D3(1, 0, -1),
            ]
            cage.hold = [.line, .line, .free, .free, .free, .free, .free, .free]
            cage.triangle = [Int32](repeating: 0, count: 8)
            cage.quads = [SIMD4(1, 2, 3, 0)] // sides 0,1,2 marked border, only side 3 (0->1) unmarked on plane
            cage.lines = [(17 << 0) | (17 << 1) | (17 << 2)]
            let added = cage.closeSymmetryNotches(axis: 0) { $0 }
            XCTAssertEqual(added, 0)
            XCTAssertEqual(cage.lines[0] & (17 << 3), 17 << 3)
            XCTAssertEqual(cage.unclosedPlaces().count, 0)
        }

        // An open chain entirely off the symmetry plane is left alone and reported by unclosedPlaces().
        do {
            var cage = QuadCage()
            cage.position = [D3(1, 0, 0), D3(1, 0, 1), D3(2, 0, 1), D3(2, 0, 0)]
            cage.hold = [.free, .free, .free, .free]
            cage.triangle = [0, 0, 0, 0]
            cage.quads = [SIMD4(0, 1, 2, 3)]
            cage.lines = [0]
            XCTAssertEqual(cage.closeSymmetryNotches(axis: 0) { $0 }, 0)
            XCTAssertEqual(cage.unclosedPlaces().count, 4)
        }
    }

    // MARK: - Item 3: Paint-through, dots, and wide spacing

    private func boxSurface(size: V3, resolution: Int = 256) throws -> PaintSurface {
        let scaled = try Mesh.cube().transformed(translation: .zero, scale: size, yaw: 0, pitch: 0, roll: 0)
        let unwrapped = try scaled.uvUnwrapped(MeshUnwrapOptions(method: .angle, resolution: resolution, margin: 6)).mesh
        return try PaintSurface(parts: [(0, unwrapped)])
    }

    private func sampleColor(_ canvas: SurfacePaintCanvas, at p: V3) -> V3 {
        let hit = canvas.tree.closest(to: p)!, c = canvas.atlas.surface.triangles[hit.triangle], s = canvas.atlas.surface
        let uv = s.uvs[Int(c.x)] * hit.weights.x + s.uvs[Int(c.y)] * hit.weights.y + s.uvs[Int(c.z)] * hit.weights.z
        let lanes = canvas.evaluate(Int(canvas.atlas.source[canvas.atlas.texelIndex(uv)]))
        return V3(lanes[0], lanes[1], lanes[2])
    }

    private func makeCanvas(_ surface: PaintSurface, size: Int = 256) throws -> SurfacePaintCanvas {
        let doc = SurfacePaint(name: "test", source: "m", width: size, height: size,
                               base: PaintValues(color: V3(0, 0, 0)),
                               layers: [PaintLayer(name: "p", kind: .paint)])
        return try SurfacePaintCanvas(document: doc, surface: surface, textures: { _ in nil }, files: { _ in nil })
    }

    func testPaintThroughThinFinAndNotThickBody() throws {
        let red = PaintValues(color: V3(1, 0, 0))
        let fin = try boxSurface(size: V3(0.008, 0.2, 0.2)) // 8 mm thick along X

        // Default (paintThrough nil): paints +X front face only.
        let cDefault = try makeCanvas(fin)
        let normalStroke = PaintStroke(brush: BrushStroke(samples: [BrushSample(V3(0.004, 0, 0), normal: V3(1, 0, 0))],
                                                          radius: 0.03, strength: 1, falloff: .constant),
                                       values: red)
        try cDefault.paint([normalStroke], layer: "p")
        XCTAssertEqual(sampleColor(cDefault, at: V3(0.004, 0, 0)).x, 1, accuracy: 1e-4)
        XCTAssertEqual(sampleColor(cDefault, at: V3(-0.004, 0, 0)).x, 0, accuracy: 1e-4)

        // Default stroke JSON omits new optional fields so saved documents stay byte-identical.
        let encoded = String(decoding: try JSONEncoder().encode(normalStroke), as: UTF8.self)
        XCTAssertFalse(encoded.contains("paintThrough"))
        XCTAssertFalse(encoded.contains("depth"))
        XCTAssertFalse(encoded.contains("dots"))

        // paintThrough: true covers both faces of the 8 mm fin (default depth = 2 * 0.03 = 0.06).
        let cThrough = try makeCanvas(fin)
        let throughStroke = PaintStroke(brush: BrushStroke(samples: [BrushSample(V3(0.004, 0, 0), normal: V3(1, 0, 0))],
                                                           radius: 0.03, strength: 1, falloff: .constant),
                                        values: red, paintThrough: true)
        try cThrough.paint([throughStroke], layer: "p")
        XCTAssertEqual(sampleColor(cThrough, at: V3(0.004, 0, 0)).x, 1, accuracy: 1e-4)
        XCTAssertEqual(sampleColor(cThrough, at: V3(-0.004, 0, 0)).x, 1, accuracy: 1e-4)
        // Outside cylinder radius on back face stays untouched.
        XCTAssertEqual(sampleColor(cThrough, at: V3(-0.004, 0.06, 0)).x, 0, accuracy: 1e-4)

        // Explicit depth 0.004 stops before the back face at distance 0.008.
        let cShallow = try makeCanvas(fin)
        let shallowStroke = PaintStroke(brush: BrushStroke(samples: [BrushSample(V3(0.004, 0, 0), normal: V3(1, 0, 0))],
                                                           radius: 0.03, strength: 1, falloff: .constant),
                                        values: red, paintThrough: true, depth: 0.004)
        try cShallow.paint([shallowStroke], layer: "p")
        XCTAssertEqual(sampleColor(cShallow, at: V3(0.004, 0, 0)).x, 1, accuracy: 1e-4)
        XCTAssertEqual(sampleColor(cShallow, at: V3(-0.004, 0, 0)).x, 0, accuracy: 1e-4)

        // Thick body (0.2 m): paintThrough with default depth (0.06 m) does NOT reach the back face.
        let body = try boxSurface(size: V3(0.2, 0.2, 0.2))
        let cBody = try makeCanvas(body)
        let bodyStroke = PaintStroke(brush: BrushStroke(samples: [BrushSample(V3(0.1, 0, 0), normal: V3(1, 0, 0))],
                                                        radius: 0.03, strength: 1, falloff: .constant),
                                     values: red, paintThrough: true)
        try cBody.paint([bodyStroke], layer: "p")
        XCTAssertEqual(sampleColor(cBody, at: V3(0.1, 0, 0)).x, 1, accuracy: 1e-4)
        XCTAssertEqual(sampleColor(cBody, at: V3(-0.1, 0, 0)).x, 0, accuracy: 1e-4)

        // Validation: depth requires paintThrough == true and range 1e-6...1e6.
        let badDepth = PaintStroke(brush: BrushStroke(samples: [BrushSample(V3(0.1, 0, 0), normal: V3(1, 0, 0))], radius: 0.03),
                                   values: red, depth: 0.01)
        XCTAssertThrowsError(try cBody.paint([badDepth], layer: "p"))
        let zeroDepth = PaintStroke(brush: BrushStroke(samples: [BrushSample(V3(0.1, 0, 0), normal: V3(1, 0, 0))], radius: 0.03),
                                    values: red, paintThrough: true, depth: 0)
        XCTAssertThrowsError(try cBody.paint([zeroDepth], layer: "p"))
    }

    func testPaintDotsAndWideSpacing() throws {
        let surface = try boxSurface(size: V3(1, 1, 1))
        let red = PaintValues(color: V3(1, 0, 0))
        let n = V3(0, 0, 1)

        // dots: true lays one dab per sample with no interpolation between them.
        let cDots = try makeCanvas(surface)
        let pts: [Float] = [-0.3, 0, 0.3]
        let dotStroke = PaintStroke(brush: BrushStroke(samples: pts.map { BrushSample(V3($0, 0, 0.5), normal: n) },
                                                       radius: 0.04, strength: 1, falloff: .constant, spacing: 0.2),
                                    values: red, dots: true)
        try cDots.paint([dotStroke], layer: "p")
        for x in pts { XCTAssertEqual(sampleColor(cDots, at: V3(x, 0, 0.5)).x, 1, accuracy: 1e-4) }
        for x: Float in [-0.15, 0.15] { XCTAssertEqual(sampleColor(cDots, at: V3(x, 0, 0.5)).x, 0, accuracy: 1e-4) }

        // Wide spacing (> 2 radii) leaves unpainted gaps along a continuous stroke.
        let cSpaced = try makeCanvas(surface)
        let spacedStroke = PaintStroke(brush: BrushStroke(samples: [BrushSample(V3(-0.3, 0, 0.5), normal: n),
                                                                    BrushSample(V3(0.3, 0, 0.5), normal: n)],
                                                          radius: 0.04, strength: 1, falloff: .constant, spacing: 4),
                                       values: red)
        try cSpaced.paint([spacedStroke], layer: "p")
        for x: Float in [-0.3, -0.14, 0.02, 0.18] { XCTAssertEqual(sampleColor(cSpaced, at: V3(x, 0, 0.5)).x, 1, accuracy: 1e-4) }
        for x: Float in [-0.22, -0.06, 0.10] { XCTAssertEqual(sampleColor(cSpaced, at: V3(x, 0, 0.5)).x, 0, accuracy: 1e-4) }

        // Spacing range: 0.02...100.
        XCTAssertNoThrow(try BrushStroke(radius: 0.1, spacing: 100).validate())
        XCTAssertThrowsError(try BrushStroke(radius: 0.1, spacing: 100.1).validate())
    }

    // MARK: - Item 5: Organic UV unwrap

    func testOrganicUnwrapPreservesOldModesAndRespectsUserSeams() throws {
        let cube = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
        var chartsEdit = PolyEdit(kind: "uvUnwrap"); chartsEdit.mode = "charts"
        XCTAssertEqual(try cube.applying(chartsEdit).uvLayout().islands, 6)

        var organicEdit = PolyEdit(kind: "uvUnwrap"); organicEdit.mode = "organic"
        let cubeOrg = try cube.applying(organicEdit)
        let cubeMetrics = try cubeOrg.uvLayout()
        XCTAssertEqual(cubeOrg.faceCount, 6)
        XCTAssertEqual(cubeMetrics.overlap, 0, accuracy: 1e-6)
        XCTAssertEqual(cubeMetrics.flipped, 0)
        XCTAssertEqual(cubeMetrics.outside, 0)
        XCTAssertLessThan(cubeMetrics.stretch, 1.1)

        // Cylinder with marked rim and side seams: organic mode respects every marked seam.
        let cylinder = try ShapeRecipe(kind: "cylinder", segments: 16).polygons()
        var rims: [Int] = []
        for e in 0..<cylinder.edgeCount {
            let (a, b) = cylinder.edgeVertices(e)
            let p = cylinder.positions[a], q = cylinder.positions[b]
            if p.y == q.y && abs((p.x * p.x + p.z * p.z).squareRoot() - 0.5) < 1e-4 && abs((q.x * q.x + q.z * q.z).squareRoot() - 0.5) < 1e-4 && length(p - q) < 0.25 {
                rims.append(e)
            }
        }
        let ys = cylinder.positions.map(\.y)
        var seamEdit = PolyEdit(kind: "seam")
        seamEdit.select = PolySelector(kind: "union", of: [
            PolySelector(kind: "index", element: .edge, indices: rims),
            .nearest(.edge, to: V3(0.5, (ys.min()! + ys.max()!) / 2, 0)),
        ])
        let marked = try cylinder.applying(seamEdit)
        let cylOrg = try marked.applying(organicEdit)
        let cylMetrics = try cylOrg.uvLayout()
        XCTAssertEqual(cylOrg.faceCount, cylinder.faceCount)
        XCTAssertEqual(cylMetrics.islands, 3)
        XCTAssertEqual(cylMetrics.overlap, 0, accuracy: 1e-6)
        XCTAssertEqual(cylMetrics.flipped, 0)
        for e in 0..<cylOrg.edgeCount where cylOrg.seams[e] {
            XCTAssertFalse(cylOrg.uvContinuous(cylOrg.edgeCorners[e]), "marked seam edge \(e) must stay cut")
        }

        // Open plane stays 1 island with stretch 1.
        let plane = try ShapeRecipe(kind: "plane", radius: 0.5, height: 1, segments: 4).polygons()
        let planeOrg = try plane.applying(organicEdit)
        let planeMetrics = try planeOrg.uvLayout()
        XCTAssertEqual(planeMetrics.islands, 1)
        XCTAssertLessThan(planeMetrics.stretch, 1.01)

        // Character test model: clean, few islands, low stretch, deterministic.
        let character = try UVTestModels.character()
        let charA = try character.applying(organicEdit)
        let charB = try character.applying(organicEdit)
        XCTAssertEqual(charA.uvs, charB.uvs)
        XCTAssertEqual(charA.faceCount, character.faceCount)
        let charMetrics = try charA.uvLayout()
        XCTAssertLessThanOrEqual(charMetrics.islands, 30)
        XCTAssertLessThan(charMetrics.stretch, 1.1)
        XCTAssertEqual(charMetrics.overlap, 0, accuracy: 1e-6)
        XCTAssertEqual(charMetrics.flipped, 0)
        XCTAssertEqual(charMetrics.outside, 0)
    }
}
