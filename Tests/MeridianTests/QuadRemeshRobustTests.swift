import Foundation
import XCTest
@testable import Meridian

/// Perturbation and timing checks for quad retopology: moving input vertices by a few ULPs,
/// turning by 1e-6 radians, or scaling by 0.37 or 3.7 must keep every dense form within its limits.
final class QuadRemeshRobustTests: XCTestCase {
    private typealias Forms = QuadRemeshForms

    private struct Limits {
        var irregular: Int
        var repaired = 0
        var flipped = 0
        var aspect: Float = 3
        var angle95: Float = 25
        var distance: Float = 0.5
        var sharp = 0
        var dropped: Int? = nil
    }

    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func step(_ maxUlps: Int) -> Int {
            Int(next() % UInt64(2 * maxUlps + 1)) - maxUlps
        }
    }

    private static func shiftUlp(_ value: Float, by steps: Int) -> Float {
        guard value != 0, value.isFinite, steps != 0 else { return value }
        var x = value
        if steps > 0 {
            for _ in 0..<steps { x = x.nextUp }
        } else {
            for _ in 0..<(-steps) { x = x.nextDown }
        }
        return x
    }

    private static func jittered(_ mesh: PolyMesh, seed: UInt64, maxUlps: Int = 3) throws -> PolyMesh {
        var rng = SplitMix64(state: seed)
        return try Forms.moved(mesh) { _, p in
            var sx = rng.step(maxUlps), sy = rng.step(maxUlps), sz = rng.step(maxUlps)
            if sx == 0 && sy == 0 && sz == 0 { sx = 1 }
            return V3(shiftUlp(p.x, by: sx), shiftUlp(p.y, by: sy), shiftUlp(p.z, by: sz))
        }
    }

    private static func rotated(_ mesh: PolyMesh, angle: Double) throws -> PolyMesh {
        let axis = QuadMath.unit(D3(1, 2, 3))
        let c = cos(angle), s = sin(angle)
        return try Forms.moved(mesh) { _, p in
            let v = D3(p)
            let r = v * c + QuadMath.cross(axis, v) * s + axis * (QuadMath.dot(axis, v) * (1 - c))
            return V3(r)
        }
    }

    private static func scaled(_ mesh: PolyMesh, by factor: Float) throws -> PolyMesh {
        try Forms.moved(mesh) { _, p in p * factor }
    }

    private func variants(of mesh: PolyMesh) throws -> [(String, PolyMesh)] {
        var list: [(String, PolyMesh)] = []
        for seed: UInt64 in 1...8 {
            list.append(("ulp\(seed)", try Self.jittered(mesh, seed: seed &* 0xD1B5_4A32_D192_ED03)))
        }
        list.append(("rot1e-6", try Self.rotated(mesh, angle: 1e-6)))
        list.append(("scale0.37", try Self.scaled(mesh, by: 0.37)))
        list.append(("scale3.7", try Self.scaled(mesh, by: 3.7)))
        return list
    }

    private func skipInCI() throws {
        if ProcessInfo.processInfo.environment["CI"] != nil {
            throw XCTSkip("Perturbation suite checks rounding robustness locally (66 remeshes); each platform's own rounding is covered by QuadRemeshPolishTests in CI")
        }
    }

    private func checkPerturbations(_ name: String, _ base: PolyMesh, _ options: QuadRemeshOptions, _ limits: Limits,
                                    customVariants: [(String, PolyMesh)]? = nil,
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        try skipInCI()
        var failures: [String] = []
        var worstAspect: Float = 0
        var worstAspectLabel = ""
        let all = try customVariants ?? variants(of: base)
        for (label, variant) in all {
            let tag = "\(name)[\(label)]"
            let started = Date()
            do {
                let (mesh, report) = try variant.quadRemeshedReporting(options)
                let elapsed = Date().timeIntervalSince(started)
                let flow = QuadFlow(mesh)
                if flow.aspectWorst > worstAspect {
                    worstAspect = flow.aspectWorst
                    worstAspectLabel = label
                }
                let sharp = mesh.sharp.filter { $0 }.count
                let distEdges = report.edgeLengthMean > 0 ? report.distance / report.edgeLengthMean : .infinity
                var reasons: [String] = []
                if flow.irregular > limits.irregular { reasons.append("irregular \(flow.irregular) > \(limits.irregular)") }
                if report.repairedFaces > limits.repaired { reasons.append("repaired \(report.repairedFaces) > \(limits.repaired)") }
                if report.repairedPlaces.count != report.repairedFaces { reasons.append("repairedPlaces mismatch") }
                if report.flippedFaces > limits.flipped { reasons.append("flipped \(report.flippedFaces) > \(limits.flipped)") }
                if flow.aspectWorst > limits.aspect { reasons.append("aspect \(String(format: "%.6f", Double(flow.aspectWorst))) > \(limits.aspect)") }
                if report.angleErrorMean >= 8 { reasons.append("angleMean \(String(format: "%.2f", Double(report.angleErrorMean))) >= 8") }
                if report.angleError95 >= limits.angle95 { reasons.append("angle95 \(String(format: "%.2f", Double(report.angleError95))) >= \(limits.angle95)") }
                if distEdges >= limits.distance { reasons.append("dist \(String(format: "%.3f", Double(distEdges))) >= \(limits.distance)") }
                if report.droppedLinePlaces.count != report.droppedLines { reasons.append("droppedLinePlaces mismatch") }
                if let quads = options.quads, abs(Double(report.quads + report.triangles) - Double(quads)) > 0.15 * Double(quads) {
                    reasons.append("count \(report.quads + report.triangles) vs \(quads)")
                }
                if sharp < limits.sharp { reasons.append("sharp \(sharp) < \(limits.sharp)") }
                if let maxDropped = limits.dropped, report.droppedLines > maxDropped {
                    reasons.append("dropped \(report.droppedLines) > \(maxDropped)")
                }
                if report.unclosedEdges > 0 { reasons.append("unclosed \(report.unclosedEdges)") }
                let status = reasons.isEmpty ? "OK" : "FAIL(\(reasons.joined(separator: ", ")))"
                let fmt: (Float, Int) -> String = { String(format: "%.\($1)f", Double($0)) }
                print("PERTURB \(tag): \(status) | \(report.quads) quads, \(report.triangles) tri, \(flow.irregular) irreg, \(report.repairedFaces) rep, \(report.flippedFaces) flip, ang \(fmt(report.angleErrorMean, 1))/\(fmt(report.angleError95, 1)), asp \(fmt(flow.aspectWorst, 4)), dist \(fmt(distEdges, 3)), sharp \(sharp), drop \(report.droppedLines), \(String(format: "%.2f", elapsed))s")
                if !reasons.isEmpty { failures.append("\(tag): \(reasons.joined(separator: "; "))") }
            } catch {
                let elapsed = Date().timeIntervalSince(started)
                print("PERTURB \(tag): THROW(\(error)) | \(String(format: "%.2f", elapsed))s")
                failures.append("\(tag): threw \(error)")
            }
        }
        print("PERTURB SUMMARY \(name): \(failures.count)/\(all.count) failed, worst aspect \(String(format: "%.6f", Double(worstAspect))) (\(worstAspectLabel))")
        XCTAssertTrue(failures.isEmpty, "\(name): \(failures.count)/\(all.count) perturbations failed:\n" + failures.joined(separator: "\n"),
                      file: file, line: line)
    }

    func testGearPerturbations() throws {
        try skipInCI()
        try checkPerturbations("gear", try Forms.gear(), QuadRemeshOptions(quads: 5000),
                               Limits(irregular: 362, repaired: 0, flipped: 0, aspect: 3, angle95: 25, distance: 0.65, sharp: 900, dropped: 120))
    }

    /// Regression check for the 12 extra deterministic +/-3 ULP gear seeds (`ulp9`...`ulp20`),
    /// where `ulp20` previously reached aspect 3.069 against the 3.0 limit.
    func testGearExtra12PerturbedSeeds() throws {
        try skipInCI()
        let gear = try Forms.gear()
        var extra: [(String, PolyMesh)] = []
        for seed: UInt64 in 9...20 {
            extra.append(("ulp\(seed)", try Self.jittered(gear, seed: seed &* 0xD1B5_4A32_D192_ED03)))
        }
        try checkPerturbations("gear-extra12", gear, QuadRemeshOptions(quads: 5000),
                               Limits(irregular: 362, repaired: 0, flipped: 0, aspect: 3, angle95: 25, distance: 0.65, sharp: 900, dropped: 120),
                               customVariants: extra)
    }

    func testPlatePerturbations() throws {
        try skipInCI()
        try checkPerturbations("plate", try Forms.plate(), QuadRemeshOptions(quads: 3000),
                               Limits(irregular: 50, repaired: 0, flipped: 0, aspect: 2.5, angle95: 25, distance: 0.25, sharp: 150, dropped: 0))
    }

    func testMugPerturbations() throws {
        try skipInCI()
        try checkPerturbations("mug", try Forms.mug(), QuadRemeshOptions(quads: 5000),
                               Limits(irregular: 24, repaired: 0, flipped: 0, aspect: 2.5, angle95: 25, distance: 0.2, sharp: 300, dropped: 0))
    }

    func testBustPerturbations() throws {
        try skipInCI()
        try checkPerturbations("bust", try Forms.bust(), QuadRemeshOptions(quads: 4000),
                               Limits(irregular: 88, repaired: 0, flipped: 0, aspect: 6, angle95: 25, distance: 1.0))
    }

    func testTubePerturbations() throws {
        try skipInCI()
        let tube = try Forms.lathe([V2(0.1, -1), V2(0.5, -1), V2(0.5, 1), V2(0.1, 1)], segments: 96)
        try checkPerturbations("tube", tube, QuadRemeshOptions(quads: 600),
                               Limits(irregular: 0, repaired: 0, flipped: 0, aspect: 3, angle95: 25, distance: 0.5))
    }

    func testSculptedHeadPerturbations() throws {
        try skipInCI()
        let head = try SculptHead.load().sculpt().polyMesh()
        try checkPerturbations("sculpted head mirrored", head, QuadRemeshOptions(quads: 2000, symmetry: "x"),
                               Limits(irregular: 52, repaired: 0, flipped: 0, aspect: 2, angle95: 25, distance: 0.5))
    }

    func testGearTiming() throws {
        guard let mode = ProcessInfo.processInfo.environment["MERIDIAN_QUAD_GEAR_BENCH"], !mode.isEmpty else {
            throw XCTSkip("Set MERIDIAN_QUAD_GEAR_BENCH=1 to measure gear remesh timing")
        }
        let gear = try Forms.gear()
        let options = QuadRemeshOptions(quads: 5000)
        var times: [Double] = []
        let runs = Int(mode) ?? 5
        for i in 1...runs {
            let started = Date()
            let (mesh, report) = try gear.quadRemeshedReporting(options)
            let elapsed = Date().timeIntervalSince(started)
            times.append(elapsed)
            let flow = QuadFlow(mesh)
            print(String(format: "GEAR_BENCH run %d/%d: %.3f s | %d quads, %d irreg, %d rep, %d flip, sharp %d, drop %d, asp %.2f, dist %.3f",
                         i, runs, elapsed, report.quads, flow.irregular, report.repairedFaces, report.flippedFaces,
                         mesh.sharp.filter { $0 }.count, report.droppedLines, flow.aspectWorst, report.distance / report.edgeLengthMean))
        }
        if let fastest = times.min(), let slowest = times.max() {
            let list = times.map { String(format: "%.3f", $0) }.joined(separator: ", ")
            print("GEAR_BENCH fastest \(String(format: "%.3f", fastest)) s, slowest \(String(format: "%.3f", slowest)) s (runs: \(list))")
        }
    }

    func testEvenLinesEvensInteriorCreaseWithoutMovingBorders() {
        // Two-quad strip along y = 0 (open border) and y = 1 (interior sharp line) to y = 2 (open border).
        // The middle vertex (1, 1) on the interior line is shifted left to x = 0.2.
        var cage = QuadCage()
        cage.position = [
            D3(0, 0, 0), D3(1, 0, 0), D3(2, 0, 0),
            D3(0, 1, 0), D3(0.2, 1, 0), D3(2, 1, 0),
            D3(0, 2, 0), D3(1, 2, 0), D3(2, 2, 0),
        ]
        cage.hold = [.point, .line, .point, .point, .line, .point, .point, .line, .point]
        cage.triangle = [Int32](repeating: 0, count: 9)
        cage.quads = [
            SIMD4(0, 1, 4, 3), SIMD4(1, 2, 5, 4),
            SIMD4(3, 4, 7, 6), SIMD4(4, 5, 8, 7),
        ]
        // Side 0 of bottom quads is border (0x11), side 2 is interior line (0x04); side 2 of top quads is border (0x44).
        cage.lines = [0x11 | 0x04, 0x11 | 0x04, 0x01 | 0x44, 0x01 | 0x44]
        cage.evenLines(rounds: 8)
        XCTAssertGreaterThan(cage.position[4].x, 0.9, "interior line vertex slides toward midpoint")
        XCTAssertEqual(cage.position[4].y, 1.0, accuracy: 1e-12, "stays strictly on the crease line")
        XCTAssertEqual(cage.position[4].z, 0.0, accuracy: 1e-12)
        XCTAssertEqual(cage.position[1].x, 1.0, accuracy: 1e-12, "open border vertices stay fixed")
        XCTAssertEqual(cage.position[3].x, 0.0, accuracy: 1e-12, "pinned endpoints stay fixed")
        XCTAssertEqual(cage.position[5].x, 2.0, accuracy: 1e-12, "pinned endpoints stay fixed")
    }

    func testClassifyLeavesUniformNarrowRingUnpinned() {
        // Annular strip with a smooth 96-sided circular feature ring narrow enough that straight < 0.82 everywhere.
        let sides = 96
        var positions: [D3] = [], corners: [Int32] = []
        for r in [0.06, 0.10, 0.14] {
            for i in 0..<sides {
                let a = 2 * Double.pi * Double(i) / Double(sides)
                positions.append(D3(r * cos(a), r * sin(a), 0))
            }
        }
        for band in 0..<2 {
            let lo = band * sides, hi = (band + 1) * sides
            for i in 0..<sides {
                let j = (i + 1) % sides
                corners += [Int32(lo + i), Int32(lo + j), Int32(hi + j), Int32(lo + i), Int32(hi + j), Int32(hi + i)]
            }
        }
        var surface = QuadSurface(position: positions, corner: corners, size: [Double](repeating: 0.11, count: positions.count))
        for h in surface.corner.indices {
            let u = Int(surface.corner[h]), v = surface.target(h)
            if u >= sides && u < 2 * sides && v >= sides && v < 2 * sides { surface.feature[h] = true }
        }
        surface.refreshOutgoing()
        let mesher = QuadWorkingMesher(surface, ratio: 0.5, threads: 1)
        let pinnedOnRing = (sides..<(2 * sides)).filter { mesher.pinned[$0] }.count
        XCTAssertEqual(pinnedOnRing, 0, "smooth uniform circular ring must not pin arbitrary vertices")
    }

    func testQuadGridUntangleUnfoldsFreeVertex() throws {
        // 3x3 triangulated flat grid with all boundary vertices integer-locked and center vertex (4) free.
        var positions: [D3] = [], corners: [Int32] = []
        for y in 0...2 { for x in 0...2 { positions.append(D3(Double(x), Double(y), 0)) } }
        for y in 0..<2 {
            for x in 0..<2 {
                let a = Int32(y * 3 + x), b = a + 1, c = a + 4, d = a + 3
                corners += [a, b, c, a, c, d]
            }
        }
        let surface = QuadSurface(position: positions, corner: corners, size: [Double](repeating: 1, count: 9))
        let frames = QuadFrames(surface)
        let field = QuadField(surface, frames, pulls: [QuadPull](repeating: QuadPull(), count: surface.triangleCount), threads: 1)
        let chart = try QuadChart(surface, frames, field)
        let solve = QuadSolve(chart, stiff: [Double](repeating: 1, count: surface.triangleCount), threads: 1)
        var sep = QuadSeparation(solve)
        let values = try solve.rounded(scale: 1, keeping: &sep)
        var (_, real) = solve.coordinates(values.map(Double.init), scale: 1)
        // Push the free center vertex far outside its one-ring to fold adjacent triangles.
        let rx = Int(chart.real[8]), ry = Int(chart.real[9])
        XCTAssertGreaterThanOrEqual(rx, 0)
        XCTAssertGreaterThanOrEqual(ry, 0)
        real[rx] += 1.6
        real[ry] += 1.6
        var grid = try QuadGrid(chart, raw: solve.raw(values), real: real)
        XCTAssertFalse(grid.flipped.isEmpty, "displaced center vertex should fold triangles")
        let moved = grid.untangle()
        XCTAssertGreaterThan(moved, 0)
        XCTAssertTrue(grid.flipped.isEmpty, "untangle should move the free vertex back into its kernel")
    }

    func testRelaxStretchedDoesNotShearRectangles() {
        // One free ring of 4 vertices around a 3:1 aspect rectangular cylinder between two pinned rings.
        // Without the corner-angle guard, shifting a middle vertex along the ring lengthens the vertical
        // sides and lowers the opposite-side ratio by shearing the rectangles into parallelograms.
        var cage = QuadCage()
        let sides = 4, r = 3.0 / (2.0 * Double.pi / Double(sides))
        for (row, y) in [0.0, 1.0, 2.0].enumerated() {
            for i in 0..<sides {
                let a = 2.0 * Double.pi * Double(i) / Double(sides)
                cage.position.append(D3(r * cos(a), y, r * sin(a)))
                cage.hold.append(row == 1 ? .free : .point)
                cage.triangle.append(0)
            }
        }
        for row in 0..<2 {
            for i in 0..<sides {
                let j = (i + 1) % sides
                let a = Int32(row * sides + i), b = Int32(row * sides + j)
                let c = Int32((row + 1) * sides + j), d = Int32((row + 1) * sides + i)
                cage.quads.append(SIMD4(a, b, c, d))
                cage.lines.append(row == 0 ? 0x11 : 0x44)
            }
        }
        cage.relaxStretched(above: 2.4, rounds: 8) { pts, _ in
            pts.map { p in
                let rad = hypot(p.x, p.z)
                return rad > 0 ? D3(p.x * r / rad, p.y, p.z * r / rad) : p
            }
        }
        for q in cage.quads {
            let p = [cage.position[Int(q.x)], cage.position[Int(q.y)], cage.position[Int(q.z)], cage.position[Int(q.w)]]
            for k in 0..<4 {
                let cosAngle = abs(QuadMath.dot(QuadMath.unit(p[(k + 1) & 3] - p[k]), QuadMath.unit(p[(k + 3) & 3] - p[k])))
                XCTAssertLessThanOrEqual(cosAngle, 0.27, "clean rectangles must not be sheared into parallelograms")
            }
        }
    }
}
