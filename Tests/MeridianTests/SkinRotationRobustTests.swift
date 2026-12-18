import Foundation
import XCTest
@testable import Meridian

/// Probes, before/after pictures, and permanent regression tests for skin-rotation-robust:
/// frame, roll, and hub-polish stability across many 3D rotations and last-place coordinate nudges.
final class SkinRotationRobustTests: XCTestCase {
    typealias Rng = SkinMirrorAndTurnsTests.Rng

    static func stepUlps(_ value: Float, by count: Int) -> Float {
        var v = value
        if count > 0 {
            for _ in 0..<count { v = v.nextUp }
        } else if count < 0 {
            for _ in 0..<(-count) { v = v.nextDown }
        }
        return v
    }

    static func nudgeUlps(_ g: SkinGraph, rng: inout Rng, minUlps: Int = 1, maxUlps: Int = 4) -> SkinGraph {
        let span = maxUlps - minUlps + 1
        func perturb(_ x: Float) -> Float {
            let mag = minUlps + rng.int(span)
            let sign = rng.int(2) == 0 ? 1 : -1
            return stepUlps(x, by: sign * mag)
        }
        return SkinGraph(
            points: g.points.map { V3(perturb($0.x), perturb($0.y), perturb($0.z)) },
            radii: g.radii,
            links: g.links,
            names: g.names,
            flatEnds: g.flatEnds,
            secondRadii: g.secondRadii
        )
    }

    static func namedGraphs() -> [(String, SkinGraph)] {
        [
            ("figure", SkinGraph.figure),
            ("figureFingers", SkinSamples.figure(fingers: true)),
            ("hand", SkinSamples.hand()),
            ("animal", SkinSamples.animal()),
            ("tree", SkinWallTests.tree()),
            ("spider", SkinSamples.spider()),
            ("chair", SkinSamples.chair()),
            ("branch", SkinSamples.branch()),
        ]
    }

    static func unmirroredStars120() -> [(Int, SkinGraph)] {
        var srng = SkinJointFixTests.Rng(state: 424242)
        var out: [(Int, SkinGraph)] = []
        for trial in 0..<120 {
            let g = SkinJointFixTests.randomStar(degree: 3 + trial % 6, rng: &srng, mirrored: false, oval: trial % 3 == 0)
            if SkinMesher.mirror(of: g) == nil { out.append((trial, g)) }
        }
        return out
    }

    static func cornerHash(_ m: PolyMesh) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for c in m.corners {
            h ^= UInt64(c)
            h &*= 1099511628211
        }
        return h
    }

    static func compare(
        base: PolyMesh, baseSize sz: Float, other: PolyMesh, map: (V3) -> V3
    ) -> (sameCorners: Bool, maxDrift: Float, driftCount: Int) {
        guard other.vertexCount == base.vertexCount, other.corners == base.corners else {
            return (false, .infinity, max(base.vertexCount, other.vertexCount))
        }
        var worst: Float = 0
        var count = 0
        for (a, b) in zip(other.positions, base.positions) {
            let d = length(a - map(b)) / sz
            if d > worst { worst = d }
            if d >= 1e-4 { count += 1 }
        }
        return (true, worst, count)
    }

    // MARK: Permanent regression tests

    /// Multi-rotation and last-place-ULP sweep across seed2026 trees (with 64 rotations and 16 ULP
    /// seeds on the previously failing tree 227), unmirrored random stars, and all named graphs,
    /// plus straight-chain boundary stability around `1e-4 * size`, multi-plane mirror tie invariance,
    /// and 45-degree rolled hairpin-bend corner invariance. Sized to finish well under 5 s in release.
    func testRotationAndLastPlaceStability() throws {
        var rng = Rng(state: 0x2026_1218_cafe_babe)
        let trees = SkinJointFixTests.seed2026Trees()

        func checkGraph(_ label: String, _ g: SkinGraph, rotations: Int, ulps: Int) throws {
            let base = try g.polygons(), sz = SkinMirrorAndTurnsTests.size(g)
            for k in 0..<rotations {
                let rot = rng.rotationMatrix()
                let move = V3(rng.range(-3, 3), rng.range(-3, 3), rng.range(-3, 3)) * sz
                let tc = try SkinMirrorAndTurnsTests.transformed(g) { SkinMirrorAndTurnsTests.apply(rot, $0) + move }.polygons()
                let cmp = Self.compare(base: base, baseSize: sz, other: tc) { SkinMirrorAndTurnsTests.apply(rot, $0) + move }
                XCTAssertTrue(cmp.sameCorners, "\(label) rot[\(k)] corners changed (faces \(base.faceCount)->\(tc.faceCount))")
                XCTAssertLessThan(cmp.maxDrift, 1e-4, "\(label) rot[\(k)] drift \(cmp.maxDrift) (\(cmp.driftCount) verts)")
            }
            for k in 0..<ulps {
                let uc = try Self.nudgeUlps(g, rng: &rng, minUlps: 1, maxUlps: 4).polygons()
                let cmp = Self.compare(base: base, baseSize: sz, other: uc) { $0 }
                XCTAssertTrue(cmp.sameCorners, "\(label) ulp[\(k)] corners changed (faces \(base.faceCount)->\(uc.faceCount))")
                XCTAssertLessThan(cmp.maxDrift, 1e-4, "\(label) ulp[\(k)] drift \(cmp.maxDrift) (\(cmp.driftCount) verts)")
            }
        }

        // Focused regression on seed2026 tree 227 (previously flipped pillow alpha 0.35 vs 0.50 on
        // ~50% of rotations and ULP nudges due to exact `>= curQ.minAngle` with `minAngTol = 0.0`).
        try checkGraph("seed2026[227]", trees[227], rotations: 64, ulps: 16)

        var treeChecked = 0
        for (ti, g) in trees.enumerated() where g.points.count >= 3 && ti != 227 {
            guard SkinMesher.mirror(of: g) == nil, (try? g.polygons()) != nil else { continue }
            treeChecked += 1
            try checkGraph("seed2026[\(ti)]", g, rotations: 6, ulps: 2)
        }
        XCTAssertGreaterThanOrEqual(treeChecked, 180)

        var starChecked = 0
        for (si, g) in Self.unmirroredStars120() {
            guard (try? g.polygons()) != nil else { continue }
            starChecked += 1
            try checkGraph("star[\(si)]", g, rotations: 4, ulps: 2)
        }
        XCTAssertGreaterThanOrEqual(starChecked, 100)

        for (name, g) in Self.namedGraphs() {
            try checkGraph("named[\(name)]", g, rotations: 6, ulps: 3)
        }

        // Straight-chain stability around `1e-4 * size` (both unmirrored and mirrored 3-point chains):
        // every chain with offset <= 1.5e-4 * size stays cleanly straight (following chartBasis +X/+Y)
        // under 32 arbitrary 3D rotations, never flipping between straight and bent.
        for (label, radii) in [("unmirrored", [Float(0.2), 0.2, 0.1]), ("mirrored", [Float(0.2), 0.2, 0.2])] {
            let refChain = SkinGraph(points: [V3(0, 0, 0), V3(0, 0.5, 0), V3(0, 1, 0)], radii: radii, links: [[0, 1], [1, 2]])
            let invSz = Float(SkinMesher.invariantSize(points: refChain.points.map(D3.init),
                                                       radii: radii.map(Double.init),
                                                       radii2: radii.map(Double.init)))
            for frac: Float in [0, 0.5e-4, 1.0e-4, 1.5e-4] {
                let chain = SkinGraph(
                    points: [V3(0, 0, 0), V3(0, 0.5, frac * invSz), V3(0, 1, 0)],
                    radii: radii, links: [[0, 1], [1, 2]]
                )
                for k in 0..<32 {
                    let rot = rng.rotationMatrix()
                    let tg = SkinMirrorAndTurnsTests.transformed(chain) { SkinMirrorAndTurnsTests.apply(rot, $0) }
                    let m = SkinMesher(tg)
                    let n = m.mirror?.normal ?? m.graphFrame.y
                    let ref = abs(n.x) < 0.7 ? D3(1, 0, 0) : D3(0, 1, 0)
                    let expB1 = SkinMesher.unit(ref - n * SkinMesher.dot(ref, n))
                    let gotB1 = m.mirror != nil ? m.graphFrame.y : m.graphFrame.x
                    XCTAssertGreaterThan(abs(SkinMesher.dot(gotB1, expB1)), 1.0 - 1e-6,
                                         "straight chain \(label) frac=\(frac) rot[\(k)] flipped out of chartBasis")
                }
            }
            // A 1% bend locks roll and stays strictly invariant under 16 arbitrary 3D rotations.
            let bent = SkinGraph(
                points: [V3(0, 0, 0), V3(0, 0.5, 0.01 * invSz), V3(0, 1, 0)],
                radii: radii, links: [[0, 1], [1, 2]],
                secondRadii: radii.map { $0 * 0.5 }
            )
            try checkGraph("bent-\(label)", bent, rotations: 16, ulps: 4)
        }

        // Multi-plane mirror tie: p[0]=(1,0,1) lies at equal distance (1.0) from z=0 (swapping 0<->1)
        // and x=0 (swapping 0<->2), while p[5..8] break diagonal x=±z symmetry. Both upright and tilted
        // rotations must pick the exact same swap map (0<->1) rather than favouring world X when upright.
        let diagSquare = SkinGraph(
            points: [
                V3(1, 0, 1), V3(1, 0, -1), V3(-1, 0, 1), V3(-1, 0, -1), V3(0, 0.2, 0),
                V3(1.2, 0.5, 0.4), V3(1.2, 0.5, -0.4), V3(-1.2, 0.5, 0.4), V3(-1.2, 0.5, -0.4),
            ],
            radii: [0.08, 0.08, 0.08, 0.08, 0.14, 0.05, 0.05, 0.05, 0.05],
            links: [[4, 0], [4, 1], [4, 2], [4, 3], [0, 5], [1, 6], [2, 7], [3, 8]]
        )
        let baseMirror = try XCTUnwrap(SkinMesher.mirror(of: diagSquare))
        XCTAssertEqual(baseMirror.map, [1, 0, 3, 2, 4, 6, 5, 8, 7])
        for k in 0..<8 {
            let rot = rng.rotationMatrix()
            let tg = SkinMirrorAndTurnsTests.transformed(diagSquare) { SkinMirrorAndTurnsTests.apply(rot, $0) }
            XCTAssertEqual(SkinMesher.mirror(of: tg)?.map, baseMirror.map, "diagSquare rot[\(k)] mirror map changed")
        }
        try checkGraph("diagSquare", diagSquare, rotations: 8, ulps: 0)

        // Unmirrored 30-degree hairpin bend stays invariant across arbitrary 3D rotations and ULPs.
        let a30 = Float(30.0 * .pi / 180.0)
        let hairpin = SkinGraph(
            points: [V3(0, -1, 0), .zero, V3(sin(a30), -cos(a30), 0)],
            radii: [0.1, 0.1, 0.09],
            links: [[0, 1], [1, 2]]
        )
        try checkGraph("hairpin30", hairpin, rotations: 8, ulps: 4)
    }

    // MARK: Gated full sweep probe and picture capture

    func testProbeRotationAndUlpSweep() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKIN_ROT_PROBE"] == "1", "Set SKIN_ROT_PROBE=1")
        let rotCount = Int(ProcessInfo.processInfo.environment["SKIN_ROT_COUNT"] ?? "") ?? 64
        let ulpCount = Int(ProcessInfo.processInfo.environment["SKIN_ULP_COUNT"] ?? "") ?? 8

        var items: [(String, SkinGraph)] = []
        for (ti, g) in SkinJointFixTests.seed2026Trees().enumerated() where g.points.count >= 3 {
            guard SkinMesher.mirror(of: g) == nil else { continue }
            items.append(("seed2026[\(ti)]", g))
        }
        for (si, g) in Self.unmirroredStars120() {
            items.append(("star[\(si)]", g))
        }
        for (name, g) in Self.namedGraphs() {
            items.append(("named[\(name)]", g))
        }

        if let snapPath = ProcessInfo.processInfo.environment["SKIN_ROT_SNAPSHOT"] {
            var lines: [String] = []
            for (label, g) in items {
                if let c = try? g.polygons() {
                    lines.append("\(label) v=\(c.vertexCount) f=\(c.faceCount) ch=\(String(format: "%016llx", Self.cornerHash(c)))")
                } else {
                    lines.append("\(label) NIL")
                }
            }
            for (trial, g, _, _) in SkinMirrorAndTurnsTests.zCheckCreatures() {
                if let c = try? g.polygons() {
                    lines.append("zCheck[\(trial)] v=\(c.vertexCount) f=\(c.faceCount) ch=\(String(format: "%016llx", Self.cornerHash(c)))")
                }
            }
            try lines.joined(separator: "\n").write(toFile: snapPath, atomically: true, encoding: .utf8)
            print("SNAPSHOT wrote \(lines.count) lines to \(snapPath)")
        }

        var rng = Rng(state: 0x2026_1218_cafe_babe)
        var built = 0, skipped = 0
        var totalRotPairs = 0, failRotPairs = 0, failRotTopo = 0, failRotDrift = 0
        var totalUlpPairs = 0, failUlpPairs = 0, failUlpTopo = 0, failUlpDrift = 0
        var worstRotAll: Float = 0, worstUlpAll: Float = 0
        var failingGraphs: [(String, Int, Int, Float, Int, Float)] = []

        for (label, g) in items {
            guard let base = try? g.polygons() else { skipped += 1; continue }
            built += 1
            let sz = SkinMirrorAndTurnsTests.size(g)
            var gRotFail = 0, gRotTopo = 0, gRotWorst: Float = 0
            var gUlpFail = 0, gUlpWorst: Float = 0

            for _ in 0..<rotCount {
                let rot = rng.rotationMatrix()
                let move = V3(rng.range(-3, 3), rng.range(-3, 3), rng.range(-3, 3)) * sz
                let tg = SkinMirrorAndTurnsTests.transformed(g) { SkinMirrorAndTurnsTests.apply(rot, $0) + move }
                totalRotPairs += 1
                guard let tc = try? tg.polygons() else {
                    failRotPairs += 1; failRotTopo += 1; gRotFail += 1; gRotTopo += 1; gRotWorst = .infinity
                    continue
                }
                let cmp = Self.compare(base: base, baseSize: sz, other: tc) { SkinMirrorAndTurnsTests.apply(rot, $0) + move }
                if cmp.sameCorners { worstRotAll = max(worstRotAll, cmp.maxDrift) }
                if !cmp.sameCorners || cmp.maxDrift >= 1e-4 {
                    failRotPairs += 1; gRotFail += 1
                    if !cmp.sameCorners { failRotTopo += 1; gRotTopo += 1 } else { failRotDrift += 1 }
                    gRotWorst = max(gRotWorst, cmp.maxDrift)
                }
            }
            for _ in 0..<ulpCount {
                let ug = Self.nudgeUlps(g, rng: &rng, minUlps: 1, maxUlps: 4)
                totalUlpPairs += 1
                guard let uc = try? ug.polygons() else {
                    failUlpPairs += 1; failUlpTopo += 1; gUlpFail += 1; gUlpWorst = .infinity
                    continue
                }
                let cmp = Self.compare(base: base, baseSize: sz, other: uc) { $0 }
                if cmp.sameCorners { worstUlpAll = max(worstUlpAll, cmp.maxDrift) }
                if !cmp.sameCorners || cmp.maxDrift >= 1e-4 {
                    failUlpPairs += 1; gUlpFail += 1
                    if !cmp.sameCorners { failUlpTopo += 1 } else { failUlpDrift += 1 }
                    gUlpWorst = max(gUlpWorst, cmp.maxDrift)
                }
            }
            if gRotFail > 0 || gUlpFail > 0 {
                failingGraphs.append((label, gRotFail, gRotTopo, gRotWorst, gUlpFail, gUlpWorst))
            }
        }

        print("SWEEP SUMMARY: built=\(built) skipped=\(skipped)")
        print("  ROT: fail=\(failRotPairs)/\(totalRotPairs) (topo=\(failRotTopo), drift=\(failRotDrift)) worstSame=\(worstRotAll)")
        print("  ULP: fail=\(failUlpPairs)/\(totalUlpPairs) (topo=\(failUlpTopo), drift=\(failUlpDrift)) worstSame=\(worstUlpAll)")
        print("  FAILING GRAPHS (\(failingGraphs.count)):")
        for (label, rf, rt, rw, uf, uw) in failingGraphs {
            print(String(format: "    %-20s rotFail=%2d/%d(topo=%2d) rotWorst=%.3e  ulpFail=%d/%d ulpWorst=%.3e",
                         (label as NSString).utf8String!, rf, rotCount, rt, rw, uf, ulpCount, uw))
        }

        // Check seed2026[88] under 8*ulp*size nudges (the single graph that failed at ~1e-6*size in the audit).
        let t88 = SkinJointFixTests.seed2026Trees()[88]
        let b88 = try t88.polygons(), sz88 = SkinMirrorAndTurnsTests.size(t88)
        let eps88 = sz88 * Float.ulpOfOne * 8
        var t88EpsFail = 0
        var r88 = Rng(state: 0x1111_2222_3333)
        for _ in 0..<256 { _ = r88.rotationMatrix(); _ = r88.unit(); _ = r88.unit(); _ = r88.unit() }
        for _ in 0..<64 { _ = Self.nudgeUlps(t88, rng: &r88) }
        for _ in 0..<64 {
            let ng = SkinGraph(
                points: t88.points.map { $0 + V3(r88.range(-eps88, eps88), r88.range(-eps88, eps88), r88.range(-eps88, eps88)) },
                radii: t88.radii, links: t88.links, names: t88.names, flatEnds: t88.flatEnds, secondRadii: t88.secondRadii
            )
            if let nc = try? ng.polygons() {
                let cmp = Self.compare(base: b88, baseSize: sz88, other: nc) { $0 }
                if !cmp.sameCorners || cmp.maxDrift >= 1e-4 { t88EpsFail += 1 }
            } else { t88EpsFail += 1 }
        }
        print("  T88 eps8(8*ulp*size) fail=\(t88EpsFail)/64")
    }

    func testRenderRotationPictures() throws {
        guard let dir = ProcessInfo.processInfo.environment["SKIN_ROT_PICTURES"] else {
            throw XCTSkip("Set SKIN_ROT_PICTURES to a folder")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let prefix = ProcessInfo.processInfo.environment["SKIN_ROT_PREFIX"] ?? ""
        let tile = 480

        var rng = Rng(state: 0x2026_1218_cafe_babe)
        var rots: [(V3, V3, V3)] = []
        for _ in 0..<10 { rots.append(rng.rotationMatrix()) }
        let rIdx1 = Int(ProcessInfo.processInfo.environment["SKIN_ROT_A"] ?? "") ?? 0
        let rIdx2 = Int(ProcessInfo.processInfo.environment["SKIN_ROT_B"] ?? "") ?? 3
        while rots.count <= max(rIdx1, rIdx2) { rots.append(rng.rotationMatrix()) }
        let rotA = rots[rIdx1], rotB = rots[rIdx2]

        func renderGraph(_ name: String, _ g: SkinGraph, look: QuadSketch.Look) throws {
            let base = try g.polygons(), sz = SkinMirrorAndTurnsTests.size(g)
            let panels: [(String, (V3, V3, V3)?)] = [("base", nil), ("rotA", rotA), ("rotB", rotB)]
            var cages: [PolyMesh] = [], smooths: [PolyMesh] = [], drifts: [Set<Int>] = []
            for (_, rot) in panels {
                if let rot {
                    let tg = SkinMirrorAndTurnsTests.transformed(g) { SkinMirrorAndTurnsTests.apply(rot, $0) }
                    let rc = try tg.polygons()
                    let back = try SkinMirrorAndTurnsTests.transformMesh(rc) { SkinMirrorAndTurnsTests.applyTranspose(rot, $0) }
                    let backS = try SkinMirrorAndTurnsTests.transformMesh(try rc.subdivided(levels: 2)) { SkinMirrorAndTurnsTests.applyTranspose(rot, $0) }
                    var bad = Set<Int>()
                    if back.vertexCount == base.vertexCount {
                        for i in base.positions.indices where length(back.positions[i] - base.positions[i]) / sz >= 1e-4 { bad.insert(i) }
                    }
                    cages.append(back); smooths.append(backS); drifts.append(bad)
                } else {
                    cages.append(base); smooths.append(try base.subdivided(levels: 2)); drifts.append([])
                }
            }
            let b = base.bounds
            var sk = QuadSketch(width: 3 * tile, height: tile)
            var clay = [UInt8](repeating: 245, count: 3 * tile * tile * 3)
            for i in 0..<3 {
                sk.aim(look, at: b, x: i * tile, y: 0, width: tile, height: tile)
                sk.draw(cages[i], edges: true)
                for vi in drifts[i] where vi < cages[i].vertexCount {
                    sk.mark(cages[i].positions[vi], color: QuadSketch.red, radius: 5)
                }
                let panel = SkinJointFixTests.renderSmoothClayTile(smooths[i], look: look, bounds: b, tile: tile)
                for y in 0..<tile {
                    for x in 0..<tile {
                        let src = (y * tile + x) * 3, dst = (y * 3 * tile + i * tile + x) * 3
                        clay[dst] = panel[src]; clay[dst + 1] = panel[src + 1]; clay[dst + 2] = panel[src + 2]
                    }
                }
            }
            let cURL = folder.appendingPathComponent("\(prefix)\(name)-cage.png")
            let lURL = folder.appendingPathComponent("\(prefix)\(name)-clay.png")
            try sk.png().write(to: cURL)
            try HDRFrame.png(width: 3 * tile, height: tile, rgb: clay, compress: true).write(to: lURL)
            print("ROTPIC \(cURL.path) drifts=\(drifts.map(\.count))")
            print("ROTPIC \(lURL.path)")
        }

        let trees = SkinJointFixTests.seed2026Trees()
        try renderGraph("tree227", trees[227], look: QuadSketch.Look(0.65, 0.30))
        if let extra = ProcessInfo.processInfo.environment["SKIN_ROT_EXTRA"] {
            let namedMap = Dictionary(uniqueKeysWithValues: Self.namedGraphs())
            for token in extra.split(separator: ",").map(String.init) {
                if token.hasPrefix("tree"), let idx = Int(token.dropFirst(4)), idx < trees.count {
                    try renderGraph(token, trees[idx], look: QuadSketch.Look(0.65, 0.30))
                } else if let ng = namedMap[token] {
                    try renderGraph(token, ng, look: QuadSketch.Look(0.65, 0.30))
                }
            }
        }
    }
}
