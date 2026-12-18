import Foundation
import XCTest
@testable import Meridian

final class GroomCollisionTests: XCTestCase {
    /// Sphere of radius `0.2 * scale` with a horizontal channel cut across its
    /// top by a boolean difference with a box (closed mesh, hard concave edges).
    private func groovedSphere(scale s: Float = 1) throws -> (surface: GroomSurface, mesh: Mesh) {
        let sphere = try ShapeRecipe(kind: "sphere", radius: 0.2 * s, segments: 28).build()
        let rawBox = try ShapeRecipe(kind: "box", radius: 0.04 * s, height: 0.09 * s).build()
        // Elongate along X and position across the upper crown (y in [0.145, 0.235], z in [-0.04, 0.04]).
        let shifted = rawBox.vertices.map { v -> Vertex in
            var copy = v
            copy.position = V3(v.position.x * 8, v.position.y + 0.19 * s, v.position.z)
            return copy
        }
        let cutter = Mesh(vertices: shifted, indices: rawBox.indices)
        let diff = try sphere.boolean(.difference, with: cutter).mesh
        return (GroomSurface(diff), diff)
    }

    /// Open cap: single-sided heightfield with a deep concave groove along X (z near 0).
    private func groovedOpenCap(scale s: Float = 1, subdivisions n: Int = 36) -> GroomSurface {
        let size: Float = 0.4 * s
        let half = size * 0.5
        let step = size / Float(n)
        var positions: [V3] = []
        positions.reserveCapacity((n + 1) * (n + 1))
        for iz in 0...n {
            for ix in 0...n {
                let x = -half + Float(ix) * step
                let z = -half + Float(iz) * step
                // Dome curvature plus a sharp-ish U/V groove centered on z = 0.
                let r2 = (x * x + z * z) / (s * s)
                let dome = max(0, 0.04 - 0.5 * r2) * s
                let groove = 0.05 * s * expf(-powf(z / (0.045 * s), 2))
                positions.append(V3(x, dome - groove, z))
            }
        }
        var triangles: [SIMD3<Int32>] = []
        triangles.reserveCapacity(n * n * 2)
        let strideCount = n + 1
        for iz in 0..<n {
            for ix in 0..<n {
                let a = Int32(iz * strideCount + ix)
                let b = a + 1
                let c = a + Int32(strideCount)
                let d = c + 1
                triangles.append(SIMD3(a, c, b))
                triangles.append(SIMD3(b, c, d))
            }
        }
        return GroomSurface(SurfaceTree(positions: positions, triangles: triangles))
    }

    private func insideStats(_ groom: HairGroom, on surface: GroomSurface, winding: SurfaceWinding? = nil)
        -> (count: Int, deepest: Float, windingInside: Int)
    {
        var count = 0
        var deepest: Float = 0
        var windingInside = 0
        for g in groom.guides {
            for p in g.points.dropFirst() {
                if let sd = surface.collider.signedDistance(to: p, tree: surface.tree), sd < -1e-6 {
                    count += 1
                    deepest = max(deepest, -sd)
                }
                if let winding, winding.number(at: p) > 0.5 {
                    windingInside += 1
                }
            }
        }
        return (count, deepest, windingInside)
    }

    private func assertRootsAndLengths(_ before: HairGroom, _ after: HairGroom,
                                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(before.guides.count, after.guides.count, file: file, line: line)
        for (gi, (a, b)) in zip(before.guides, after.guides).enumerated() {
            XCTAssertEqual(a.points[0], b.points[0], "Guide \(gi) root moved", file: file, line: line)
            XCTAssertEqual(a.points.count, b.points.count, file: file, line: line)
            for i in 1..<a.points.count {
                let la = length(a.points[i] - a.points[i - 1])
                let lb = length(b.points[i] - b.points[i - 1])
                XCTAssertLessThanOrEqual(abs(lb - la), 1e-4 * la,
                                         "Guide \(gi) segment \(i - 1) length drifted: \(lb) vs \(la)",
                                         file: file, line: line)
            }
        }
    }

    private func makeGroomOnHollow(_ surface: GroomSurface, scale s: Float) throws -> HairGroom {
        // Place guides on the +Z lip and inside the groove, pointing upward.
        var guides: [HairGroom.Guide] = []
        for ix in -4...4 {
            for iz in -2...5 {
                let x = Float(ix) * 0.015 * s
                let z = (0.015 + Float(iz) * 0.014) * s
                guard let hit = surface.tree.raycast(from: V3(x, 0.4 * s, z), direction: V3(0, -1, 0), frontOnly: true) else {
                    continue
                }
                let root = hit.position
                let dir = V3(0, 1, 0)
                let len: Float = 0.09 * s
                let count = 10
                let step = len / Float(count - 1)
                let pts = (0..<count).map { root + dir * (step * Float($0)) }
                guides.append(HairGroom.Guide(points: pts, width: 0.008 * s))
            }
        }
        return HairGroom(guides: guides)
    }

    private func combAcrossHollowStroke(scale s: Float, yStart: Float, collision: Bool?) -> GroomStroke {
        // Drag sharply toward -Z and downward so points would cross straight into the far groove wall.
        let samples = (0..<12).map { i -> BrushSample in
            let t = Float(i) / 11
            let p = V3(0, (yStart - 0.065 * t) * s, (0.09 - 0.19 * t) * s)
            return BrushSample(p, normal: V3(0, 1, 0))
        }
        let brush = BrushStroke(samples: samples, radius: 0.14 * s, strength: 0.95)
        return GroomStroke(tool: .comb, brush: brush, collision: collision)
    }

    func testCombAcrossClosedBooleanHollowKeepsHairOutside() throws {
        let (surface, _) = try groovedSphere(scale: 1)
        XCTAssertFalse(surface.collider.hasBoundary, "Boolean difference sphere should be closed")
        let winding = SurfaceWinding(surface.tree)
        let groom = try makeGroomOnHollow(surface, scale: 1)
        XCTAssertGreaterThan(groom.guides.count, 30)

        let off = try groom.applying(combAcrossHollowStroke(scale: 1, yStart: 0.21, collision: false), on: surface)
        let on = try groom.applying(combAcrossHollowStroke(scale: 1, yStart: 0.21, collision: nil), on: surface)
        let onAgain = try groom.applying(combAcrossHollowStroke(scale: 1, yStart: 0.21, collision: true), on: surface)
        XCTAssertEqual(try on.groom.encoded(), try onAgain.groom.encoded(), "Default nil must match collision: true byte-for-byte")
        try on.groom.validate()

        let before = insideStats(off.groom, on: surface, winding: winding)
        let after = insideStats(on.groom, on: surface, winding: winding)
        print("COLLISION closed hollow: before inside=\(before.count) (winding \(before.windingInside), deepest \(before.deepest) m), after inside=\(after.count) (winding \(after.windingInside), deepest \(after.deepest) m)")
        if after.count > 0 {
            for (gi, g) in on.groom.guides.enumerated() {
                for (pi, p) in g.points.enumerated().dropFirst() {
                    if let sd = surface.collider.signedDistance(to: p, tree: surface.tree), sd < -1e-6 {
                        print("  STILL INSIDE g=\(gi) root=\(g.points[0]) p[\(pi)]=\(p) sd=\(sd)")
                    }
                }
            }
        }

        XCTAssertGreaterThan(before.count, 20, "Without collision, comb should pull points into the groove wall")
        XCTAssertEqual(after.count, 0, "With collision on, 0 points may lie inside the closed hollow")
        XCTAssertEqual(after.windingInside, 0, "Winding number must agree 0 points lie inside")
        assertRootsAndLengths(groom, on.groom)
    }

    func testCombAcrossOpenCapHollowKeepsHairOutside() throws {
        let surface = groovedOpenCap(scale: 1)
        XCTAssertTrue(surface.collider.hasBoundary, "Open cap must report boundary edges")
        let groom = try makeGroomOnHollow(surface, scale: 1)
        XCTAssertGreaterThan(groom.guides.count, 30)

        let off = try groom.applying(combAcrossHollowStroke(scale: 1, yStart: 0.04, collision: false), on: surface)
        let on = try groom.applying(combAcrossHollowStroke(scale: 1, yStart: 0.04, collision: true), on: surface)
        try on.groom.validate()

        let before = insideStats(off.groom, on: surface)
        let after = insideStats(on.groom, on: surface)
        print("COLLISION open cap: before inside=\(before.count) (deepest \(before.deepest) m), after inside=\(after.count) (deepest \(after.deepest) m)")

        XCTAssertGreaterThan(before.count, 20, "Without collision, comb should pull points below the open cap")
        XCTAssertEqual(after.count, 0, "With collision on, 0 points may lie behind the open cap")
        assertRootsAndLengths(groom, on.groom)
    }

    func testConcaveEdgePseudonormalWithSplitVertices() throws {
        // Two perpendicular faces meeting at the concave edge (x = 0, z = 0) along Y:
        //   Face 1: z = 0, x in [0, 1], normal +Z (0, 0, 1)
        //   Face 2: x = 0, z in [0, 1], normal +X (1, 0, 0)
        // Exterior is x > 0, z > 0. Split vertices duplicate the edge with distinct indices.
        let positions: [V3] = [
            // Face 1 (2 triangles)
            V3(0, -1, 0), V3(1, -1, 0), V3(1, 1, 0), V3(0, 1, 0),
            // Face 2 (2 triangles, duplicated edge positions at x = 0, z = 0)
            V3(0, -1, 0), V3(0, 1, 0), V3(0, 1, 1), V3(0, -1, 1),
        ]
        let triangles: [SIMD3<Int32>] = [
            SIMD3(0, 1, 2), SIMD3(0, 2, 3),
            SIMD3(4, 5, 6), SIMD3(4, 6, 7),
        ]
        let surface = GroomSurface(SurfaceTree(positions: positions, triangles: triangles))
        // Verify a point strictly inside the solid whose closest feature is the concave edge.
        let probe = V3(-0.02, 0, -0.02)
        let hit = try XCTUnwrap(surface.tree.closest(to: probe))
        let pseudo = surface.collider.normal(at: hit, tree: surface.tree)
        let expected = normalized(V3(1, 0, 1))
        XCTAssertLessThan(length(pseudo - expected), 1e-5, "Welded concave edge pseudonormal must bisect both faces")
        let sd = try XCTUnwrap(surface.collider.signedDistance(to: probe, tree: surface.tree))
        XCTAssertLessThan(sd, 0, "Probe behind concave edge must be classified inside")

        // Also test a point on the acute side of a 120-degree concave bend (60-degree interior fold)
        // where one face normal disagrees in sign with the edge pseudonormal.
        let angle: Float = .pi / 3 // 60 deg
        let p2 = V3(cosf(angle), -1, sinf(angle))
        let p3 = V3(cosf(angle), 1, sinf(angle))
        let n2 = normalized(V3(-sinf(angle), 0, cosf(angle))) // points into the open wedge (towards +Z, -X)
        _ = n2
        let acutePos: [V3] = [
            V3(0, -1, 0), V3(1, -1, 0), V3(1, 1, 0), V3(0, 1, 0), // normal (0, 0, +1) -> wait: flip for open wedge (0..60 deg)
            V3(0, -1, 0), p3, p2, V3(0, 1, 0),
        ]
        // Make open wedge be angles (0, 60 deg): face 1 has normal (0, 0, +1), face 2 has normal (+sin60, 0, -cos60).
        let acuteTris: [SIMD3<Int32>] = [
            SIMD3(0, 1, 2), SIMD3(0, 2, 3),
            SIMD3(4, 7, 5), SIMD3(4, 5, 6),
        ]
        let acuteSurface = GroomSurface(SurfaceTree(positions: acutePos, triangles: acuteTris))
        // Pick a point inside the solid in the edge Voronoi region (angle = 165 deg):
        // face 1 (index 0, wins the tie) has normal (0, 0, +1) with dot > 0 (WRONG),
        // while the edge pseudonormal along 30 deg has dot < 0 (RIGHT).
        let tricky = V3(-0.029, 0, 0.0078)
        let trickyHit = try XCTUnwrap(acuteSurface.tree.closest(to: tricky))
        XCTAssertLessThan(length(trickyHit.position), 1e-6)
        XCTAssertGreaterThan(dot(tricky - trickyHit.position, trickyHit.normal), 0, "Single face normal fails on this tricky point")
        let trickyPseudo = acuteSurface.collider.normal(at: trickyHit, tree: acuteSurface.tree)
        XCTAssertLessThan(dot(tricky - trickyHit.position, trickyPseudo), 0, "Pseudonormal classifies tricky concave edge point as inside")

        // Comb a guide straight into the 90-degree concave edge: collision must keep it inside x > 0, z > 0.
        let guide = HairGroom.Guide(points: (0..<6).map { i in
            V3(0.08, 0, 0) + V3(0, 0, 1) * (Float(i) * 0.02)
        }, width: 0.01)
        let groom = HairGroom(guides: [guide])
        let brush = BrushStroke(samples: [BrushSample(V3(0.08, 0, 0.05), normal: V3(0, 0, 1)),
                                          BrushSample(V3(-0.12, 0, -0.05), normal: V3(0, 0, 1))],
                                radius: 0.25, strength: 1)
        let res = try groom.applying(GroomStroke(tool: .comb, brush: brush), on: surface)
        try res.groom.validate()
        for p in res.groom.guides[0].points.dropFirst() {
            XCTAssertGreaterThan(p.x, 0, "Guide point crossed x = 0 wall at \(p)")
            XCTAssertGreaterThan(p.z, 0, "Guide point crossed z = 0 wall at \(p)")
        }
        assertRootsAndLengths(groom, res.groom)
    }

    func testAllFiveShapeToolsRespectCollision() throws {
        let surface = groovedOpenCap(scale: 1)
        let groom = try makeGroomOnHollow(surface, scale: 1)
        let samples = [
            BrushSample(V3(0, 0.02, 0.06), normal: V3(0, 1, 0)),
            BrushSample(V3(0, -0.03, -0.06), normal: V3(0, 1, 0)),
        ]
        let brush = BrushStroke(samples: samples, radius: 0.16, strength: 1)
        let tools: [(GroomTool, Float?)] = [
            (.comb, nil),
            (.puff, -0.08),
            (.smooth, nil),
            (.clump, nil),
            (.part, 0.08),
        ]
        for (tool, amount) in tools {
            let res = try groom.applying(GroomStroke(tool: tool, brush: brush, amount: amount), on: surface)
            try res.groom.validate()
            let stats = insideStats(res.groom, on: surface)
            XCTAssertEqual(stats.count, 0, "\(tool) left \(stats.count) points inside (deepest \(stats.deepest))")
            assertRootsAndLengths(groom, res.groom)
        }
    }

    func testCollisionScaleInvarianceAcross001_1_250() throws {
        let (surf1, mesh1) = try groovedSphere(scale: 1)
        let groom1 = try makeGroomOnHollow(surf1, scale: 1)
        let res1 = try groom1.applying(combAcrossHollowStroke(scale: 1, yStart: 0.21, collision: true), on: surf1)
        let b1 = try XCTUnwrap(res1.groom.bounds)
        let size1 = length(b1.high - b1.low)

        let cap1 = groovedOpenCap(scale: 1)
        let capGroom1 = try makeGroomOnHollow(cap1, scale: 1)
        let capRes1 = try capGroom1.applying(combAcrossHollowStroke(scale: 1, yStart: 0.04, collision: true), on: cap1)
        let cb1 = try XCTUnwrap(capRes1.groom.bounds)
        let capSize1 = length(cb1.high - cb1.low)

        for s: Float in [0.01, 250] {
            let scaledVerts = mesh1.vertices.map { v -> Vertex in
                var copy = v
                copy.position *= s
                return copy
            }
            let surfS = GroomSurface(Mesh(vertices: scaledVerts, indices: mesh1.indices))
            let groomS = HairGroom(guides: groom1.guides.map { g in
                HairGroom.Guide(points: g.points.map { $0 * s }, width: g.width * s)
            })
            let resS = try groomS.applying(combAcrossHollowStroke(scale: s, yStart: 0.21, collision: true), on: surfS)
            try resS.groom.validate()
            var worst: Float = 0
            var worstG = -1, worstP = -1
            for (gi, (g1, gS)) in zip(res1.groom.guides, resS.groom.guides).enumerated() {
                for (pi, (p1, pS)) in zip(g1.points, gS.points).enumerated() {
                    let d = length(pS / s - p1) / size1
                    if d > worst { worst = d; worstG = gi; worstP = pi }
                }
            }
            if worst > 1e-4 {
                print("  CLOSED DRIFT scale=\(s) g=\(worstG) root=\(groom1.guides[worstG].points[0]) p[\(worstP)] p1=\(res1.groom.guides[worstG].points[worstP]) pS/s=\(resS.groom.guides[worstG].points[worstP] / s)")
            }
            let capS = GroomSurface(SurfaceTree(positions: cap1.tree.positions.map { $0 * s },
                                                triangles: cap1.tree.triangles))
            let capGroomS = HairGroom(guides: capGroom1.guides.map { g in
                HairGroom.Guide(points: g.points.map { $0 * s }, width: g.width * s)
            })
            let capResS = try capGroomS.applying(combAcrossHollowStroke(scale: s, yStart: 0.04, collision: true), on: capS)
            var capWorst: Float = 0
            var cwG = -1, cwP = -1
            for (gi, (g1, gS)) in zip(capRes1.groom.guides, capResS.groom.guides).enumerated() {
                for (pi, (p1, pS)) in zip(g1.points, gS.points).enumerated() {
                    let d = length(pS / s - p1) / capSize1
                    if d > capWorst { capWorst = d; cwG = gi; cwP = pi }
                }
            }
            if capWorst > 1e-4 {
                print("  OPEN DRIFT scale=\(s) g=\(cwG) root=\(capGroom1.guides[cwG].points[0]) p[\(cwP)] p1=\(capRes1.groom.guides[cwG].points[cwP]) pS/s=\(capResS.groom.guides[cwG].points[cwP] / s)")
            }
            print("COLLISION scale \(s): closed worst drift = \(worst), open worst drift = \(capWorst)")
            XCTAssertLessThan(worst, 1e-4, "Closed scale \(s) drifted \(worst) of size")
            XCTAssertLessThan(capWorst, 1e-4, "Open scale \(s) drifted \(capWorst) of size")
        }
    }

    func testCollisionHardCasesEmptyDegenerateAndUntouchedPoints() throws {
        // Empty surface: collision is a clean no-op.
        let empty = GroomSurface(SurfaceTree(positions: [], triangles: []))
        let guide = HairGroom.Guide(points: [V3(0, 0, 0), V3(0, 0.05, 0), V3(0, 0.1, 0)], width: 0.01)
        let groom = HairGroom(guides: [guide])
        let brush = BrushStroke(samples: [BrushSample(V3(0, 0.05, 0)), BrushSample(V3(0.1, -0.05, 0))], radius: 0.2, strength: 1)
        let emptyRes = try groom.applying(GroomStroke(tool: .comb, brush: brush), on: empty)
        try emptyRes.groom.validate()

        // Degenerate triangle mixed with a real quad.
        let positions = [V3(0, 0, 0), V3(0, 0, 0), V3(1, 0, 0), V3(-1, 0, -1), V3(1, 0, -1), V3(-1, 0, 1), V3(1, 0, 1)]
        let triangles = [SIMD3<Int32>(0, 1, 2), SIMD3<Int32>(3, 5, 4), SIMD3<Int32>(4, 5, 6)]
        let degen = GroomSurface(SurfaceTree(positions: positions, triangles: triangles))
        let degenRes = try groom.applying(GroomStroke(tool: .comb, brush: brush), on: degen)
        try degenRes.groom.validate()
        for p in degenRes.groom.guides[0].points.dropFirst() {
            XCTAssertGreaterThan(p.y, 0)
        }
    }
}
