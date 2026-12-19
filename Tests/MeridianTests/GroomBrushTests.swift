import Foundation
import XCTest
@testable import Meridian

final class GroomBrushTests: XCTestCase {
    private func flatQuad(size: Float = 2, y: Float = 0, subdivisions: Int = 4) -> GroomSurface {
        var positions: [V3] = []
        var triangles: [SIMD3<Int32>] = []
        var uvs: [V2] = []
        var normals: [V3] = []
        let step = size / Float(subdivisions)
        let half = size * 0.5
        for iz in 0...subdivisions {
            for ix in 0...subdivisions {
                positions.append(V3(-half + Float(ix) * step, y, -half + Float(iz) * step))
            }
        }
        let strideCount = subdivisions + 1
        for iz in 0..<subdivisions {
            for ix in 0..<subdivisions {
                let a = Int32(iz * strideCount + ix)
                let b = a + 1
                let c = a + Int32(strideCount)
                let d = c + 1
                // Counterclockwise looking from +Y -> normal +Y.
                triangles.append(SIMD3(a, c, b))
                triangles.append(SIMD3(b, c, d))
                let ua = V2(Float(ix) / Float(subdivisions), Float(iz) / Float(subdivisions))
                let ub = V2(Float(ix + 1) / Float(subdivisions), Float(iz) / Float(subdivisions))
                let uc = V2(Float(ix) / Float(subdivisions), Float(iz + 1) / Float(subdivisions))
                let ud = V2(Float(ix + 1) / Float(subdivisions), Float(iz + 1) / Float(subdivisions))
                uvs.append(contentsOf: [ua, uc, ub, ub, uc, ud])
                for _ in 0..<6 { normals.append(V3(0, 1, 0)) }
            }
        }
        return GroomSurface(tree: SurfaceTree(positions: positions, triangles: triangles), uvs: uvs, normals: normals)
    }

    private func sphereSurface(radius: Float = 0.2, segments: Int = 24) throws -> GroomSurface {
        let mesh = try ShapeRecipe(kind: "sphere", radius: radius, segments: segments).build()
        return GroomSurface(mesh)
    }

    private func straightGuide(root: V3, dir: V3 = V3(0, 1, 0), length len: Float = 0.2, points: Int = 8,
                               width: Float = 0.01, column: Int? = 1, pinned: Float? = 0.2,
                               response: Float? = 0.6) -> HairGroom.Guide {
        let d = normalized(dir)
        let step = len / Float(points - 1)
        let pts = (0..<points).map { root + d * (step * Float($0)) }
        return HairGroom.Guide(points: pts, width: width, column: column, pinned: pinned, response: response)
    }

    private func arcLength(_ guide: HairGroom.Guide) -> Float {
        zip(guide.points, guide.points.dropFirst()).reduce(0) { $0 + length($1.1 - $1.0) }
    }

    private func mirrorX(_ p: V3) -> V3 { V3(-p.x, p.y, p.z) }

    private func assertMirrored(_ groom: HairGroom, tolerance: Float = 1e-4, file: StaticString = #filePath, line: UInt = #line) {
        let guides = groom.guides
        for (i, g) in guides.enumerated() {
            let target = g.points.map(mirrorX)
            let matched = guides.contains { other in
                guard other.points.count == target.count else { return false }
                guard abs(other.width - g.width) <= tolerance + g.width * 1e-4 else { return false }
                return zip(other.points, target).allSatisfy { length($0 - $1) <= tolerance }
            }
            XCTAssertTrue(matched, "Guide \(i) at \(g.points[0]) has no x-mirrored match", file: file, line: line)
        }
    }

    // MARK: Comb

    func testCombMovesAlongStrokeKeepingRootsAndSegmentLengths() throws {
        let surface = flatQuad(size: 2)
        let groom = HairGroom(guides: [
            straightGuide(root: V3(0, 0, 0), length: 0.2, points: 8),
            straightGuide(root: V3(0.05, 0, 0), length: 0.2, points: 8),
        ])
        let origSegs = groom.guides.map { g in zip(g.points, g.points.dropFirst()).map { length($1 - $0) } }
        let brush = BrushStroke(
            samples: [BrushSample(V3(0, 0.1, 0), normal: V3(0, 1, 0)),
                      BrushSample(V3(0, 0.1, -0.3), normal: V3(0, 1, 0))],
            radius: 0.25, strength: 0.8
        )
        let res = try groom.applying(GroomStroke(tool: .comb, brush: brush), on: surface)
        try res.groom.validate()
        XCTAssertEqual(res.moved, 2)
        for (gi, g) in res.groom.guides.enumerated() {
            XCTAssertEqual(g.points[0], groom.guides[gi].points[0], "Root must stay put")
            let tip = g.points.last!
            XCTAssertLessThan(tip.z, -0.05, "Tip should comb toward -Z")
            let segs = zip(g.points, g.points.dropFirst()).map { length($1 - $0) }
            for (s, os) in zip(segs, origSegs[gi]) {
                XCTAssertEqual(s, os, accuracy: 1e-5, "Segment length must be preserved")
            }
            // Tip moves more than point right above root.
            let d1 = length(g.points[1] - groom.guides[gi].points[1])
            let dTip = length(tip - groom.guides[gi].points.last!)
            XCTAssertGreaterThan(dTip, d1)
        }
    }

    // MARK: Length

    func testLengthGrowsAddingPointsAndShrinksRemovingPoints() throws {
        let surface = flatQuad(size: 2)
        let groom = HairGroom(guides: [
            straightGuide(root: V3(0, 0, 0), length: 0.1, points: 4),
        ])
        let growBrush = BrushStroke(samples: [BrushSample(V3(0, 0.05, 0))], radius: 0.3, strength: 1, falloff: .constant)
        let grown = try groom.applying(GroomStroke(tool: .length, brush: growBrush, amount: 0.15), on: surface)
        try grown.groom.validate()
        XCTAssertEqual(grown.moved, 1)
        XCTAssertEqual(arcLength(grown.groom.guides[0]), 0.25, accuracy: 1e-4)
        XCTAssertGreaterThan(grown.groom.guides[0].points.count, 4, "Growing should add points")

        let shrunk = try grown.groom.applying(GroomStroke(tool: .length, brush: growBrush, amount: -0.18), on: surface)
        try shrunk.groom.validate()
        XCTAssertEqual(arcLength(shrunk.groom.guides[0]), 0.07, accuracy: 1e-4)
        XCTAssertLessThan(shrunk.groom.guides[0].points.count, grown.groom.guides[0].points.count, "Shrinking should remove points")

        // Over-shrinking keeps guide valid and non-degenerate.
        let tiny = try groom.applying(GroomStroke(tool: .length, brush: growBrush, amount: -5.0), on: surface)
        try tiny.groom.validate()
        XCTAssertGreaterThanOrEqual(tiny.groom.guides[0].points.count, 2)
        XCTAssertGreaterThan(arcLength(tiny.groom.guides[0]), 1e-5)
    }

    // MARK: Cut

    func testCutIn3DAndInView() throws {
        let surface = flatQuad(size: 2)
        let groom = HairGroom(guides: [
            straightGuide(root: V3(0, 0, 0), length: 0.4, points: 9),
        ])
        // 3D sphere cut at y = 0.2.
        let brush3D = BrushStroke(samples: [BrushSample(V3(0, 0.2, 0))], radius: 0.02, strength: 1)
        let cut3D = try groom.applying(GroomStroke(tool: .cut, brush: brush3D), on: surface)
        try cut3D.groom.validate()
        XCTAssertEqual(cut3D.moved, 1)
        XCTAssertEqual(cut3D.groom.guides[0].points.last!.y, 0.18, accuracy: 1e-3)

        // View-space cut looking along -Z from +Z: dab placed forward at z = 0.3 still cuts guide at z = 0.
        let view = InspectionView(yaw: 0, pitch: 0, target: V3(0, 0.2, 0), size: 1, zoom: 1, width: 512, height: 512)
        let brushView = BrushStroke(samples: [BrushSample(V3(0, 0.2, 0.3))], radius: 0.02, strength: 1)
        let cutView = try groom.applying(GroomStroke(tool: .cut, brush: brushView, view: view), on: surface)
        try cutView.groom.validate()
        XCTAssertEqual(cutView.moved, 1)
        XCTAssertLessThan(cutView.groom.guides[0].points.last!.y, 0.21)

        // Cutting directly at the root leaves a valid short stubble.
        let cutRoot = try groom.applying(GroomStroke(tool: .cut, brush: BrushStroke(samples: [BrushSample(V3(0, 0, 0))], radius: 0.05, strength: 1)), on: surface)
        try cutRoot.groom.validate()
        XCTAssertGreaterThanOrEqual(cutRoot.groom.guides[0].points.count, 2)
    }

    // MARK: Puff

    func testPuffLiftsNearRootAlongSurfaceNormal() throws {
        let surface = flatQuad(size: 2)
        // Guide lying nearly flat along +X.
        let groom = HairGroom(guides: [
            straightGuide(root: V3(0, 0, 0), dir: V3(1, 0.05, 0), length: 0.2, points: 8),
        ])
        let brush = BrushStroke(samples: [BrushSample(V3(0, 0, 0))], radius: 0.25, strength: 1, falloff: .constant)
        let res = try groom.applying(GroomStroke(tool: .puff, brush: brush), on: surface)
        try res.groom.validate()
        XCTAssertEqual(res.moved, 1)
        XCTAssertEqual(res.groom.guides[0].points[0], .zero)
        let lifted = res.groom.guides[0].points[1]
        XCTAssertGreaterThan(lifted.y, groom.guides[0].points[1].y + 0.01)
        XCTAssertEqual(arcLength(res.groom.guides[0]), arcLength(groom.guides[0]), accuracy: 1e-4)
    }

    // MARK: Smooth

    func testSmoothRelaxesBendsKeepingLengths() throws {
        let surface = flatQuad(size: 2)
        let zigzag: [V3] = [
            V3(0, 0, 0), V3(0.04, 0.04, 0), V3(-0.04, 0.08, 0), V3(0.04, 0.12, 0),
            V3(-0.04, 0.16, 0), V3(0, 0.2, 0),
        ]
        let groom = HairGroom(guides: [HairGroom.Guide(points: zigzag, width: 0.01)])
        let origSegs = zip(zigzag, zigzag.dropFirst()).map { length($1 - $0) }
        func bendEnergy(_ pts: [V3]) -> Float {
            var total: Float = 0
            for i in 1..<(pts.count - 1) {
                let d0 = normalized(pts[i] - pts[i - 1])
                let d1 = normalized(pts[i + 1] - pts[i])
                total += 1 - dot(d0, d1)
            }
            return total
        }
        let brush = BrushStroke(samples: [BrushSample(V3(0, 0.1, 0))], radius: 0.3, strength: 1, falloff: .constant)
        let res = try groom.applying(GroomStroke(tool: .smooth, brush: brush), on: surface)
        try res.groom.validate()
        XCTAssertLessThan(bendEnergy(res.groom.guides[0].points), bendEnergy(zigzag))
        XCTAssertEqual(res.groom.guides[0].points[0], .zero)
        for (a, b) in zip(zip(res.groom.guides[0].points, res.groom.guides[0].points.dropFirst()).map { length($1 - $0) }, origSegs) {
            XCTAssertEqual(a, b, accuracy: 1e-5)
        }
    }

    // MARK: Clump

    func testClumpPullsTipsTowardLocalCenter() throws {
        let surface = flatQuad(size: 2)
        let groom = HairGroom(guides: [
            straightGuide(root: V3(-0.06, 0, 0), length: 0.2, points: 8),
            straightGuide(root: V3(0.06, 0, 0), length: 0.2, points: 8),
            straightGuide(root: V3(0, 0, 0.06), length: 0.2, points: 8),
        ])
        func spread(_ g: HairGroom) -> Float {
            let tips = g.guides.map { $0.points.last! }
            let mean = tips.reduce(.zero, +) / Float(tips.count)
            return tips.reduce(0) { $0 + length($1 - mean) }
        }
        let brush = BrushStroke(samples: [BrushSample(V3(0, 0.2, 0.02))], radius: 0.2, strength: 1, falloff: .constant)
        let res = try groom.applying(GroomStroke(tool: .clump, brush: brush), on: surface)
        try res.groom.validate()
        XCTAssertEqual(res.moved, 3)
        XCTAssertLessThan(spread(res.groom), spread(groom) * 0.7)
        for i in 0..<3 {
            XCTAssertEqual(res.groom.guides[i].points[0], groom.guides[i].points[0])
            XCTAssertEqual(arcLength(res.groom.guides[i]), 0.2, accuracy: 1e-4)
        }
    }

    // MARK: Part

    func testPartPushesGuidesAwayOnBothSides() throws {
        let surface = flatQuad(size: 2)
        let groom = HairGroom(guides: [
            straightGuide(root: V3(-0.03, 0, 0), length: 0.2, points: 8),
            straightGuide(root: V3(0.03, 0, 0), length: 0.2, points: 8),
        ])
        let brush = BrushStroke(
            samples: [BrushSample(V3(0, 0.1, 0.1), normal: V3(0, 1, 0)),
                      BrushSample(V3(0, 0.1, -0.1), normal: V3(0, 1, 0))],
            radius: 0.2, strength: 1
        )
        let res = try groom.applying(GroomStroke(tool: .part, brush: brush), on: surface)
        try res.groom.validate()
        XCTAssertEqual(res.moved, 2)
        XCTAssertLessThan(res.groom.guides[0].points.last!.x, -0.05)
        XCTAssertGreaterThan(res.groom.guides[1].points.last!.x, 0.05)
    }

    // MARK: Add

    func testAddPlantsOnSurfaceInterpolatingNeighbors() throws {
        let surface = try sphereSurface(radius: 0.2, segments: 24)
        let top = surface.tree.closest(to: V3(0, 0.5, 0))!
        let groom = HairGroom(guides: [
            straightGuide(root: top.position, dir: surface.normal(at: top), length: 0.12, points: 6,
                          width: 0.015, column: 3, pinned: 0.4, response: 0.8),
        ])
        let brush = BrushStroke(samples: [BrushSample(top.position, normal: surface.normal(at: top))],
                                radius: 0.12, strength: 1, falloff: .constant)
        let res = try groom.applying(GroomStroke(tool: .add, brush: brush, density: 4000, seed: 42), on: surface)
        try res.groom.validate()
        XCTAssertGreaterThan(res.added, 50)
        for g in res.groom.guides.dropFirst() {
            let hit = surface.tree.closest(to: g.points[0])!
            XCTAssertLessThan(hit.distance, 1e-4, "Added root must lie on the surface")
            XCTAssertEqual(g.width, 0.015, accuracy: 1e-5)
            XCTAssertEqual(g.column, 3)
            XCTAssertEqual(g.pinned ?? -1, 0.4, accuracy: 1e-5)
            XCTAssertEqual(g.response ?? -1, 0.8, accuracy: 1e-5)
            XCTAssertEqual(arcLength(g), 0.12, accuracy: 1e-4)
        }
    }

    // MARK: Delete

    func testDeleteRemovesGuidesUnderBrushAndRefusesDeletingAll() throws {
        let surface = flatQuad(size: 2)
        let groom = HairGroom(guides: [
            straightGuide(root: V3(0, 0, 0), length: 0.2, points: 4),
            straightGuide(root: V3(0.02, 0, 0), length: 0.2, points: 4),
            straightGuide(root: V3(0.5, 0, 0), length: 0.2, points: 4),
        ])
        let brush = BrushStroke(samples: [BrushSample(V3(0, 0, 0))], radius: 0.1, strength: 1)
        let res = try groom.applying(GroomStroke(tool: .delete, brush: brush), on: surface)
        try res.groom.validate()
        XCTAssertEqual(res.removed, 2)
        XCTAssertEqual(res.groom.guides.count, 1)
        XCTAssertEqual(res.groom.guides[0].points[0], V3(0.5, 0, 0))

        // Deleting all guides throws and leaves groom unchanged.
        let huge = BrushStroke(samples: [BrushSample(V3(0, 0, 0))], radius: 5, strength: 1)
        XCTAssertThrowsError(try groom.applying(GroomStroke(tool: .delete, brush: huge), on: surface))
    }

    // MARK: Invariants (determinism, outside no-op, scale invariance, mirror symmetry, session parity)

    func testOutsideStrokeChangesNothingAndDeterminism() throws {
        let surface = flatQuad(size: 1)
        let groom = HairGroom(guides: [
            straightGuide(root: V3(0, 0, 0), length: 0.2, points: 6),
            straightGuide(root: V3(0.1, 0, 0), length: 0.2, points: 6),
        ])
        let origBytes = try groom.encoded()
        let farBrush = BrushStroke(samples: [BrushSample(V3(5, 5, 5)), BrushSample(V3(5, 5, 4.8))], radius: 0.2, strength: 1)
        for tool in GroomTool.allCases {
            let res = try groom.applying(GroomStroke(tool: tool, brush: farBrush, amount: 0.1, density: 500, seed: 7), on: surface)
            XCTAssertFalse(res.changed, "\(tool) far away must not change anything")
            XCTAssertEqual(try res.groom.encoded(), origBytes)
        }

        // Determinism across repeated runs.
        let nearBrush = BrushStroke(samples: [BrushSample(V3(0, 0, 0), normal: V3(0, 1, 0)),
                                              BrushSample(V3(0.05, 0, -0.1), normal: V3(0, 1, 0))],
                                    radius: 0.25, strength: 0.9)
        for tool in GroomTool.allCases where tool != .delete {
            let stroke = GroomStroke(tool: tool, brush: nearBrush, amount: 0.05, density: 800, seed: 123)
            let a = try groom.applying(stroke, on: surface)
            let b = try groom.applying(stroke, on: surface)
            XCTAssertEqual(try a.groom.encoded(), try b.groom.encoded(), "\(tool) must be byte-deterministic")
        }
    }

    func testLiveSessionMatchesBatchApplyingByteForByte() throws {
        let surface = flatQuad(size: 2)
        let groom = try HairGroom.grow(GroomGrowth(count: 64, length: 0.2, points: 8, seed: 9), on: surface)
        let samples = (0..<12).map { i -> BrushSample in
            let t = Float(i) / 11
            return BrushSample(V3(-0.3 + 0.6 * t, 0.05, -0.2 + 0.4 * t), normal: V3(0, 1, 0), pressure: 0.4 + 0.6 * t)
        }
        let brush = BrushStroke(samples: samples, radius: 0.22, strength: 0.85, pressureRadius: 0.3, pressureStrength: 0.7,
                                symmetry: BrushSymmetry(mirror: ["x"]))
        for tool in GroomTool.allCases where tool != .delete {
            let stroke = GroomStroke(tool: tool, brush: brush, amount: 0.04, density: 120, seed: 55)
            let batch = try groom.applying(stroke, on: surface)
            var liveStroke = stroke
            liveStroke.brush.samples = []
            var session = try GroomSession(groom, stroke: liveStroke, on: surface)
            for s in samples { session.add(s) }
            let live = try session.finish()
            XCTAssertEqual(try live.groom.encoded(), try batch.groom.encoded(), "Live vs batch mismatch for \(tool)")
        }
    }

    func testMirrorSymmetryAcrossXForAllTools() throws {
        let surface = flatQuad(size: 2)
        var guides: [HairGroom.Guide] = []
        for x: Float in [0.05, 0.12, 0.2] {
            for z: Float in [-0.08, 0.0, 0.08] {
                let pts: [V3] = [
                    V3(x, 0, z), V3(x + 0.02, 0.06, z + 0.01), V3(x - 0.01, 0.12, z - 0.01), V3(x + 0.01, 0.18, z)
                ]
                guides.append(HairGroom.Guide(points: pts, width: 0.01, column: 2))
                guides.append(HairGroom.Guide(points: pts.map(mirrorX), width: 0.01, column: 2))
            }
        }
        let groom = HairGroom(guides: guides)
        let sym = BrushSymmetry(mirror: ["x"])
        let brush = BrushStroke(
            samples: [BrushSample(V3(0.08, 0.08, 0.05), normal: V3(0, 1, 0)),
                      BrushSample(V3(0.14, 0.08, -0.08), normal: V3(0, 1, 0))],
            radius: 0.16, strength: 0.8, symmetry: sym
        )
        for tool in GroomTool.allCases where tool != .delete {
            let view = tool == .cut ? InspectionView(yaw: 0.3, pitch: -0.2, target: .zero, size: 1, width: 256, height: 256) : nil
            let res = try groom.applying(GroomStroke(tool: tool, brush: brush, amount: 0.05, density: 400, seed: 11, view: view), on: surface)
            try res.groom.validate()
            assertMirrored(res.groom, tolerance: 1e-4)
        }
        let delBrush = BrushStroke(samples: [BrushSample(V3(0.05, 0, 0))], radius: 0.04, strength: 1, symmetry: sym)
        let delRes = try groom.applying(GroomStroke(tool: .delete, brush: delBrush), on: surface)
        XCTAssertEqual(delRes.removed, 2)
        assertMirrored(delRes.groom, tolerance: 1e-4)
    }

    func testScaleInvariance() throws {
        let s: Float = 10
        let surface1 = flatQuad(size: 2)
        let surfaceS = flatQuad(size: 2 * s)
        let baseGuides: [HairGroom.Guide] = [
            HairGroom.Guide(points: [V3(-0.04, 0, 0), V3(-0.02, 0.05, 0.01), V3(-0.05, 0.1, -0.01), V3(-0.03, 0.15, 0)], width: 0.01),
            HairGroom.Guide(points: [V3(0.04, 0, 0), V3(0.02, 0.05, -0.01), V3(0.05, 0.1, 0.01), V3(0.03, 0.15, 0)], width: 0.01),
            HairGroom.Guide(points: [V3(0.0, 0, 0.04), V3(0.01, 0.05, 0.05), V3(-0.01, 0.1, 0.03), V3(0.0, 0.15, 0.04)], width: 0.01),
        ]
        let groom1 = HairGroom(guides: baseGuides)
        let groomS = HairGroom(guides: baseGuides.map { g in
            HairGroom.Guide(points: g.points.map { $0 * s }, width: g.width * s)
        })
        let b1 = BrushStroke(
            samples: [BrushSample(V3(0, 0.05, 0.05), normal: V3(0, 1, 0)),
                      BrushSample(V3(0, 0.05, -0.08), normal: V3(0, 1, 0))],
            radius: 0.18, strength: 0.8
        )
        let bS = BrushStroke(
            samples: b1.samples.map { BrushSample($0.position * s, normal: $0.normal, pressure: $0.pressure) },
            radius: b1.radius * s, strength: b1.strength
        )
        let tol = 1e-5 * s * 2 // within 1e-5 of surface size
        for tool in GroomTool.allCases where tool != .delete {
            let r1 = try groom1.applying(GroomStroke(tool: tool, brush: b1, amount: 0.04, density: 200, seed: 3), on: surface1)
            let rS = try groomS.applying(GroomStroke(tool: tool, brush: bS, amount: 0.04 * s, density: 200 / (s * s), seed: 3), on: surfaceS)
            XCTAssertEqual(r1.groom.guides.count, rS.groom.guides.count, "Count mismatch for \(tool)")
            for (g1, gS) in zip(r1.groom.guides, rS.groom.guides) {
                XCTAssertEqual(g1.points.count, gS.points.count, "Point count mismatch for \(tool)")
                for (p1, pS) in zip(g1.points, gS.points) {
                    XCTAssertLessThan(length(pS - p1 * s), tol, "Scale mismatch for \(tool)")
                }
            }
        }
    }

    func testHardCasesDegenerateEmptySmallAndLarge() throws {
        // Empty surface rejects grow.
        let empty = GroomSurface(SurfaceTree(positions: [], triangles: []))
        XCTAssertThrowsError(try HairGroom.grow(GroomGrowth(count: 10, length: 0.1), on: empty))

        // Surface with degenerate triangle + valid triangle still grows cleanly.
        let positions = [V3(0, 0, 0), V3(0, 0, 0), V3(1, 0, 0), V3(0, 0, 1)]
        let triangles = [SIMD3<Int32>(0, 1, 2), SIMD3<Int32>(0, 3, 2)]
        let degen = GroomSurface(tree: SurfaceTree(positions: positions, triangles: triangles))
        let grown = try HairGroom.grow(GroomGrowth(count: 16, length: 0.1, seed: 5), on: degen)
        try grown.validate()
        XCTAssertEqual(grown.guides.count, 16)

        // Very small (1 cm) and large (100 m) surfaces.
        let small = flatQuad(size: 0.01)
        let smallGroom = try HairGroom.grow(GroomGrowth(count: 8, length: 0.002, width: 0.0001, seed: 2), on: small)
        try smallGroom.validate()
        let large = flatQuad(size: 100)
        let largeGroom = try HairGroom.grow(GroomGrowth(count: 8, length: 5, width: 0.2, seed: 2), on: large)
        try largeGroom.validate()

        // Single huge triangle add (2-triangle 100x100 quad, tiny brush).
        let hugeQuad = flatQuad(size: 100, subdivisions: 1)
        let seedGroom = HairGroom(guides: [straightGuide(root: V3(0, 0, 0), length: 0.2, points: 4)])
        let addRes = try seedGroom.applying(
            GroomStroke(tool: .add, brush: BrushStroke(samples: [BrushSample(V3(0, 0, 0), normal: V3(0, 1, 0))], radius: 0.2, strength: 1, falloff: .constant),
                        density: 400, seed: 9),
            on: hugeQuad
        )
        try addRes.groom.validate()
        XCTAssertGreaterThan(addRes.added, 20)
    }

    func testGrowRegionsGroupsMaskAndDensityMap() throws {
        // Sculpt with mask on +X cap and face group 2 on -X cap.
        let sphereMesh = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 24).build()
        let baseSculpt = try Sculpt(sphereMesh)
        let maskStroke = SculptStroke(.mask, BrushStroke(samples: [BrushSample(V3(0.5, 0, 0), normal: V3(1, 0, 0))], radius: 0.35, strength: 1, falloff: .constant))
        let maskSession = try SculptSession(baseSculpt, stroke: maskStroke)
        _ = maskSession.finish()
        let groupStroke = SculptStroke(.group, BrushStroke(samples: [BrushSample(V3(-0.5, 0, 0), normal: V3(-1, 0, 0))], radius: 0.35, strength: 1, falloff: .constant), group: 2)
        let groupSession = try SculptSession(maskSession.sculpt, stroke: groupStroke)
        _ = groupSession.finish()
        let surface = GroomSurface(groupSession.sculpt)

        let maskedGroom = try HairGroom.grow(GroomGrowth(count: 40, length: 0.1, useMask: true, seed: 3), on: surface)
        try maskedGroom.validate()
        XCTAssertTrue(maskedGroom.guides.allSatisfy { $0.points[0].x > 0 }, "Masked grow must stay on +X")

        let groupedGroom = try HairGroom.grow(GroomGrowth(count: 40, length: 0.1, groups: [2], seed: 6), on: surface)
        try groupedGroom.validate()
        XCTAssertTrue(groupedGroom.guides.allSatisfy { $0.points[0].x < 0 }, "Grouped grow must stay on -X")

        // Symmetry growth.
        let quad = flatQuad(size: 1)
        let symGroom = try HairGroom.grow(GroomGrowth(count: 20, length: 0.1, symmetry: BrushSymmetry(mirror: ["x"]), seed: 4), on: quad)
        try symGroom.validate()
        assertMirrored(symGroom, tolerance: 1e-4)

        // Density map: interior band u in [0.125, 0.375] (x in [-0.375, -0.125]) white, rest black.
        let w = 32, h = 32
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let v: UInt8 = (x >= 4 && x < 12) ? 255 : 0
                pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v; pixels[i + 3] = 255
            }
        }
        let png = HDRFrame.png(width: w, height: h, components: 4, bytes: pixels)
        let tex = try Texture2D(data: png)
        let mapGroom = try HairGroom.grow(GroomGrowth(count: 40, length: 0.1, densityMap: tex, seed: 7), on: quad)
        try mapGroom.validate()
        XCTAssertTrue(mapGroom.guides.allSatisfy { $0.points[0].x >= -0.45 && $0.points[0].x <= -0.05 },
                      "Density map should keep guides inside the painted band")
    }

    // MARK: Speed benchmarks

    func testCombAndAddSpeedTargets() throws {
        let surface = try sphereSurface(radius: 0.25, segments: 32)
        // 4,096 guides of 16 points.
        let dense = try HairGroom.grow(GroomGrowth(count: 4096, length: 0.12, points: 16, seed: 1), on: surface)
        XCTAssertEqual(dense.guides.count, 4096)
        let combSamples = (0..<10).map { i -> BrushSample in
            let a = Float(i) / 9 * 0.8 - 0.4
            let p = V3(sinf(a) * 0.25, cosf(a) * 0.25, 0)
            return BrushSample(p, normal: normalized(p))
        }
        let combStrokeOn = GroomStroke(tool: .comb, brush: BrushStroke(samples: combSamples, radius: 0.15, strength: 0.8), collision: true)
        let combStrokeOff = GroomStroke(tool: .comb, brush: BrushStroke(samples: combSamples, radius: 0.15, strength: 0.8), collision: false)
        // Warmup
        _ = try dense.applying(combStrokeOff, on: surface)
        _ = try dense.applying(combStrokeOn, on: surface)
        let combRuns = 5
        var combMoved = 0
        let offStart = Date()
        for _ in 0..<combRuns {
            combMoved = try dense.applying(combStrokeOff, on: surface).moved
        }
        let offMs = Date().timeIntervalSince(offStart) * 1000 / Double(combRuns)
        let onStart = Date()
        for _ in 0..<combRuns {
            combMoved = try dense.applying(combStrokeOn, on: surface).moved
        }
        let onMs = Date().timeIntervalSince(onStart) * 1000 / Double(combRuns)
        XCTAssertGreaterThan(combMoved, 500)
        print(String(format: "BENCHMARK comb 4096x16: off %.2f ms, on %.2f ms (ratio %.2fx, moved %d)", offMs, onMs, onMs / max(0.001, offMs), combMoved))

        // Add 1,000 guides onto a sphere with 100 existing guides.
        let sparse = try HairGroom.grow(GroomGrowth(count: 100, length: 0.12, points: 8, seed: 2), on: surface)
        let addStroke = GroomStroke(
            tool: .add,
            brush: BrushStroke(samples: [BrushSample(V3(0, 0.25, 0), normal: V3(0, 1, 0))], radius: 0.25, strength: 1, falloff: .constant),
            density: 8000, seed: 10
        )
        let warmAdd = try sparse.applying(addStroke, on: surface)
        let addStart = Date()
        let addRuns = 5
        for _ in 0..<addRuns {
            _ = try sparse.applying(addStroke, on: surface)
        }
        let addMs = Date().timeIntervalSince(addStart) * 1000 / Double(addRuns)
        print(String(format: "BENCHMARK add %d guides: %.2f ms", warmAdd.added, addMs))
        XCTAssertGreaterThanOrEqual(warmAdd.added, 800)
    }

    func testRepeatedCutScaleDriftBelowOneFiftieth() throws {
        let head1 = try ShapeRecipe(kind: "sphere", radius: 0.14, segments: 24).build()
        let base1 = try HairGroom.grow(
            GroomGrowth(count: 24, length: 0.1, points: 6, width: 0.012,
                        facing: V3(0, 1, 0), facingMin: 0.5, seed: 11),
            on: GroomSurface(head1)
        )
        let size: Float = 0.28
        func runRepeatedCuts(scale s: Float, pinned: Float?) throws -> HairGroom {
            let scaledMesh = Mesh(
                vertices: head1.vertices.map { Vertex(position: $0.position * s, normal: $0.normal, uv: $0.uv) },
                indices: head1.indices
            )
            let surf = GroomSurface(scaledMesh)
            var g = HairGroom(
                origin: base1.origin * s,
                guides: base1.guides.map {
                    HairGroom.Guide(points: $0.points.map { $0 * s }, width: $0.width * s,
                                    pinned: pinned, response: pinned == nil ? 0 : 0.6)
                }
            )
            for k in 0..<5 {
                let y: Float = 0.24 - Float(k) * 0.03
                let brush = BrushStroke(samples: [BrushSample(V3(0, y * s, 0))], radius: 0.18 * s, strength: 1)
                g = try g.applying(GroomStroke(tool: .cut, brush: brush), on: surf).groom
                try g.validate()
                _ = try g.build()
            }
            return g
        }
        for pinned: Float? in [nil, 0.5] {
            let ref = try runRepeatedCuts(scale: 1, pinned: pinned)
            let cap100: Float = pinned == nil ? 5.5e-5 : 6.5e-5
            let cap128: Float = pinned == nil ? 7.0e-5 : 8.5e-5
            for (s, cap) in [(Float(1.0 / 100.0), cap100), (Float(1.0 / 128.0), cap128)] {
                let got = try runRepeatedCuts(scale: s, pinned: pinned)
                var worst: Float = 0
                for (a, b) in zip(ref.guides, got.guides) {
                    let la = zip(a.points, a.points.dropFirst()).reduce(Float(0)) { $0 + length($1.1 - $1.0) }
                    let lb = zip(b.points, b.points.dropFirst()).reduce(Float(0)) { $0 + length($1.1 - $1.0) } / s
                    worst = max(worst, abs(la - lb) / size)
                }
                XCTAssertLessThan(worst, cap, "pinned=\(String(describing: pinned)) scale=1/\(Int((1 / s).rounded())) drift=\(worst)")
            }
        }
    }
}
