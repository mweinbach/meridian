import Foundation
import XCTest
@testable import Meridian

final class GroomMirrorTests: XCTestCase {
    private struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
        mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
        mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * unit() }
        mutating func int(_ n: Int) -> Int { Int(next() >> 33) % n }
    }

    private func groomSize(_ groom: HairGroom) -> Float {
        guard let b = groom.bounds else { return 0 }
        return length(b.high - b.low)
    }

    /// Largest distance between any guide and its closest mirrored match across `axes` about `pivot`.
    private func worstMirrorError(_ groom: HairGroom, symmetry: BrushSymmetry) -> Float {
        let copies = symmetry.copies.dropFirst()
        var worst: Float = 0
        for g in groom.guides {
            for copy in copies {
                let target = g.points.map(copy.point)
                let best = groom.guides.filter { $0.points.count == target.count }
                    .map { o in zip(o.points, target).map { length($0 - $1) }.max() ?? 0 }
                    .min() ?? .infinity
                if best > worst { worst = best }
            }
        }
        return worst
    }

    /// Exact clipped surface area of `surface` triangles (passing optional facing) inside `|p[axis] - plane| <= halfWidth`.
    private func bandDensity(_ groom: HairGroom, on surface: GroomSurface, axis: Int = 0, plane: Float = 0,
                             halfWidth: Float, facing: V3? = nil, facingMin: Float = -1)
        -> (bandCount: Int, outerCount: Int, bandArea: Double, outerArea: Double, ratio: Double)
    {
        let positions = surface.tree.positions
        let triangles = surface.tree.triangles
        let fDir = facing.map(normalized)
        var bandArea: Double = 0
        var totalArea: Double = 0
        for t in 0..<triangles.count {
            let tri = triangles[t]
            let a = positions[Int(tri.x)], b = positions[Int(tri.y)], c = positions[Int(tri.z)]
            let cr = cross(b - a, c - a)
            let crLen = length(cr)
            guard crLen > 0 else { continue }
            if let fDir, dot(cr / crLen, fDir) < facingMin { continue }
            let area = 0.5 * Double(crLen)
            totalArea += area
            // Area in [plane - halfWidth, plane + halfWidth] = area(>= lo) - area(>= hi).
            let aboveLo = GroomMirror.clippedHalfArea(a, b, c, axis: axis, plane: plane - halfWidth)
            let aboveHi = GroomMirror.clippedHalfArea(a, b, c, axis: axis, plane: plane + halfWidth)
            bandArea += max(0, aboveLo - aboveHi)
        }
        let outerArea = max(1e-18, totalArea - bandArea)
        let bandCount = groom.guides.filter { abs($0.points[0][axis] - plane) <= halfWidth }.count
        let outerCount = groom.guides.count - bandCount
        let ratio = (Double(bandCount) / max(1e-18, bandArea)) / (Double(outerCount) / outerArea)
        return (bandCount, outerCount, bandArea, outerArea, ratio)
    }

    func testSphereMirroredGrowFillsBandEvenlyAndMatchesMirror() throws {
        let r: Float = 0.2
        let mesh = try ShapeRecipe(kind: "sphere", radius: r, segments: 32).build()
        let surface = GroomSurface(mesh)
        let facing = V3(0, 1, 0)
        let facingMin: Float = 0.3
        let count = 1600
        let sym = BrushSymmetry(mirror: ["x"])
        let statsArea = bandDensity(HairGroom(guides: [HairGroom.Guide(points: [.zero, V3(0, 1, 0)], width: 0.01)]),
                                    on: surface, halfWidth: 10, facing: facing, facingMin: facingMin)
        let spacing = Float(0.78 * (statsArea.bandArea / Double(count)).squareRoot())
        var pooledBand = 0, pooledOuter = 0, pooledOnPlane = 0
        var totalBandArea: Double = 0, totalOuterArea: Double = 0
        var ratios: [Double] = []
        var sampleGroom: HairGroom?
        for seed in 1...8 {
            let groom = try HairGroom.grow(
                GroomGrowth(count: count, length: 0.06, points: 6, width: 0.004,
                            facing: facing, facingMin: facingMin, symmetry: sym, seed: UInt64(seed)),
                on: surface
            )
            try groom.validate()
            let s = Float(0.78 * (statsArea.bandArea / Double(groom.guides.count)).squareRoot())
            let st = bandDensity(groom, on: surface, halfWidth: s * 0.5, facing: facing, facingMin: facingMin)
            pooledBand += st.bandCount
            pooledOuter += st.outerCount
            pooledOnPlane += groom.guides.filter { $0.points[0].x == 0 }.count
            totalBandArea += st.bandArea
            totalOuterArea += st.outerArea
            ratios.append(st.ratio)
            if seed == 7 { sampleGroom = groom }
        }
        let groom = try XCTUnwrap(sampleGroom)
        let pooledRatio = (Double(pooledBand) / totalBandArea) / (Double(pooledOuter) / totalOuterArea)
        let onPlane = groom.guides.filter { $0.points[0].x == 0 }.count
        let err = worstMirrorError(groom, symmetry: sym) / groomSize(groom)
        print(String(format: "MIRROR sphere n=%d s=%.5f onPlane=%d (pooled %d) pooledRatio=%.3f (min %.3f max %.3f) mirrorErr=%.3e",
                     groom.guides.count, spacing, onPlane, pooledOnPlane, pooledRatio, ratios.min() ?? 0, ratios.max() ?? 0, err))

        XCTAssertGreaterThan(onPlane, 15, "Self-mirrored guides must sit on the mirror plane")
        XCTAssertGreaterThanOrEqual(pooledRatio, 0.85, "Band density too low: \(pooledRatio)")
        XCTAssertLessThanOrEqual(pooledRatio, 1.15, "Band density too high: \(pooledRatio)")
        XCTAssertLessThan(err, 1e-6, "Mirror error \(err) exceeds 1e-6 of size")

        // Every self-mirrored guide has exact x == 0 at every point and sits on the surface.
        for g in groom.guides where g.points[0].x == 0 {
            XCTAssertTrue(g.points.allSatisfy { $0.x == 0 })
            let hit = try XCTUnwrap(surface.tree.closest(to: g.points[0]))
            XCTAssertLessThan(hit.distance, 1e-5)
        }

        // Single-guide and odd-count mirrored grows succeed via self-mirrored guide(s).
        let single = try HairGroom.grow(GroomGrowth(count: 1, length: 0.06, points: 4, symmetry: sym, seed: 3), on: surface)
        XCTAssertEqual(single.guides.count, 1)
        XCTAssertEqual(single.guides[0].points[0].x, 0)
        let odd = try HairGroom.grow(GroomGrowth(count: 101, length: 0.06, points: 4, facing: facing, facingMin: facingMin, symmetry: sym, seed: 5), on: surface)
        XCTAssertEqual(odd.guides.count, 101)
        XCTAssertLessThan(worstMirrorError(odd, symmetry: sym) / groomSize(odd), 1e-6)
    }

    func testAddStrokeAcrossMirrorPlaneFillsStripAndStaysSymmetric() throws {
        let r: Float = 0.2
        let mesh = try ShapeRecipe(kind: "sphere", radius: r, segments: 32).build()
        let surface = GroomSurface(mesh)
        let sym = BrushSymmetry(mirror: ["x"])
        let seed = HairGroom(guides: [
            HairGroom.Guide(points: (0..<5).map { V3(0, r + Float($0) * 0.015, 0) }, width: 0.006),
        ])
        let brush = BrushStroke(samples: [BrushSample(V3(0, r, 0), normal: V3(0, 1, 0))],
                                radius: 0.14, strength: 1, falloff: .constant, symmetry: sym)
        let res = try seed.applying(GroomStroke(tool: .add, brush: brush, density: 18000, seed: 19), on: surface)
        try res.groom.validate()
        let onPlane = res.groom.guides.filter { $0.points[0].x == 0 }.count
        let err = worstMirrorError(res.groom, symmetry: sym) / groomSize(res.groom)
        print("MIRROR add n=\(res.groom.guides.count) onPlane=\(onPlane) mirrorErr=\(err)")
        XCTAssertGreaterThan(onPlane, 10, "Mirrored add must plant self-mirrored guides on x = 0")
        XCTAssertLessThan(err, 1e-6)
        for g in res.groom.guides where g.points[0].x == 0 {
            XCTAssertTrue(g.points.allSatisfy { $0.x == 0 })
            let hit = try XCTUnwrap(surface.tree.closest(to: g.points[0]))
            XCTAssertLessThan(hit.distance, 1e-5)
        }
    }

    func testRandomMirroredStrokesPreserveSelfMirrorAndPairs() throws {
        let r: Float = 0.2
        let mesh = try ShapeRecipe(kind: "sphere", radius: r, segments: 24).build()
        let surface = GroomSurface(mesh)
        let sym = BrushSymmetry(mirror: ["x"])
        var groom = try HairGroom.grow(
            GroomGrowth(count: 180, length: 0.08, lengthVariation: 0.15, points: 8, width: 0.005,
                        facing: V3(0, 1, 0), facingMin: 0.2, symmetry: sym, seed: 13),
            on: surface
        )
        let initialOnPlane = groom.guides.filter { $0.points[0].x == 0 }.count
        XCTAssertGreaterThan(initialOnPlane, 3)

        var rng = Rng(state: 0x00C0_FFEE_1234)
        let tools: [GroomTool] = [.comb, .comb, .part, .part, .clump, .clump, .puff, .smooth, .length, .cut, .add]
        var worstFrac: Float = 0
        for step in 0..<40 {
            let tool = tools[step < tools.count ? step : rng.int(tools.count)]
            // Half the strokes hit right on/near x = 0 so self-mirrored guides are heavily exercised.
            let x0: Float = step % 2 == 0 ? 0 : rng.range(0.01, 0.12)
            let p0 = normalized(V3(x0, rng.range(0.6, 1.0), rng.range(-0.6, 0.6))) * (r + 0.02)
            let p1 = normalized(V3(x0 + rng.range(-0.08, 0.08), rng.range(0.5, 1.0), rng.range(-0.6, 0.6))) * (r + 0.02)
            let brush = BrushStroke(samples: [BrushSample(p0, normal: normalized(p0)), BrushSample(p1, normal: normalized(p1))],
                                    radius: rng.range(0.05, 0.14), strength: rng.range(0.5, 1.0), symmetry: sym)
            let amount: Float = tool == .length ? rng.range(-0.02, 0.03) : rng.range(0.01, 0.04)
            let res = try groom.applying(GroomStroke(tool: tool, brush: brush, amount: amount, density: 1500, seed: UInt64(step + 1)),
                                         on: surface)
            try res.groom.validate()
            let frac = worstMirrorError(res.groom, symmetry: sym) / groomSize(res.groom)
            worstFrac = max(worstFrac, frac)
            XCTAssertLessThan(frac, 1e-6, "Step \(step) (\(tool)) broke mirror symmetry: \(frac)")
            // Every surviving guide rooted on x = 0 stays strictly on x = 0 at every point.
            for g in res.groom.guides where g.points[0].x == 0 {
                XCTAssertTrue(g.points.allSatisfy { $0.x == 0 }, "Self-mirrored guide drifted off x = 0 after \(tool)")
            }
            groom = res.groom
        }
        print("MIRROR random strokes (40): worst mirrorErr/size = \(worstFrac)")
    }

    func testSelfMirroredGuideInSymmetricVGrooveAndNonZeroPivot() throws {
        // Symmetric 90-degree V-groove along Z, centered at x = pivotX = 0.15.
        let pivotX: Float = 0.15
        let positions: [V3] = [
            V3(pivotX, 0, -1), V3(pivotX, 0, 1), V3(pivotX - 1, 1, 1), V3(pivotX - 1, 1, -1),
            V3(pivotX, 0, -1), V3(pivotX + 1, 1, -1), V3(pivotX + 1, 1, 1), V3(pivotX, 0, 1),
        ]
        // Wound upward so normals point (+1, +1, 0)/sqrt(2) and (-1, +1, 0)/sqrt(2) into the open groove.
        let triangles: [SIMD3<Int32>] = [
            SIMD3(0, 2, 1), SIMD3(0, 3, 2),
            SIMD3(4, 6, 5), SIMD3(4, 7, 6),
        ]
        let surface = GroomSurface(SurfaceTree(positions: positions, triangles: triangles))
        let sym = BrushSymmetry(mirror: ["x"], pivot: V3(pivotX, 0, 0))
        let guide = HairGroom.Guide(points: (0..<6).map { V3(pivotX, Float($0) * 0.02, 0) }, width: 0.006)
        let left = HairGroom.Guide(points: (0..<6).map { V3(pivotX - 0.05, 0.05 + Float($0) * 0.02, 0) }, width: 0.006)
        let right = HairGroom.Guide(points: left.points.map { V3(2 * pivotX - $0.x, $0.y, $0.z) }, width: 0.006)
        let groom = HairGroom(guides: [guide, left, right])

        // Comb straight down and sideways into the groove with mirror symmetry.
        let comb = GroomStroke(tool: .comb, brush: BrushStroke(
            samples: [BrushSample(V3(pivotX + 0.04, 0.06, 0), normal: V3(0, 1, 0)),
                      BrushSample(V3(pivotX - 0.02, -0.05, -0.04), normal: V3(0, 1, 0))],
            radius: 0.2, strength: 1, symmetry: sym
        ))
        let res = try groom.applying(comb, on: surface)
        try res.groom.validate()
        for p in res.groom.guides[0].points {
            XCTAssertEqual(p.x, pivotX, "Self-mirrored guide must stay strictly on x = pivot.x")
            XCTAssertGreaterThanOrEqual(p.y, 0, "Self-mirrored guide must stay outside V-groove")
        }
        XCTAssertLessThan(worstMirrorError(res.groom, symmetry: sym) / groomSize(res.groom), 1e-6)

        // Multi-axis mirror ["x", "z"] with non-zero pivot.
        let multiSym = BrushSymmetry(mirror: ["x", "z"], pivot: V3(0.05, 0, -0.03))
        let sphere = try GroomSurface(ShapeRecipe(kind: "sphere", radius: 0.25, segments: 24).build())
        let shiftedPos = sphere.tree.positions.map { $0 + V3(0.05, 0, -0.03) }
        let shiftedSurf = GroomSurface(SurfaceTree(positions: shiftedPos, triangles: sphere.tree.triangles))
        let multi = try HairGroom.grow(GroomGrowth(count: 160, length: 0.06, points: 5, facing: V3(0, 1, 0), facingMin: 0.3,
                                                   symmetry: multiSym, seed: 4), on: shiftedSurf)
        try multi.validate()
        XCTAssertLessThan(worstMirrorError(multi, symmetry: multiSym) / groomSize(multi), 1e-6)
    }
}
