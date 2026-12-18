import Foundation
import XCTest
@testable import Meridian

/// Tests, diagnostics, and before/after pictures for the skin-mirror-and-turns lane:
/// 1. Exact mirror symmetry on random mirrored creatures and seed-77 graphs.
/// 2. Rotation and translation invariance for mirrored graphs (about the mirror axis)
///    and unmirrored graphs (arbitrary 3D rotations).
/// 3. Sliver-free hub quads on joints of 4+ links (especially the hand palm).
final class SkinMirrorAndTurnsTests: XCTestCase {
    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
        mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
        mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * unit() }
        mutating func int(_ n: Int) -> Int { Int(next() >> 33) % n }
        mutating func rotationMatrix() -> (V3, V3, V3) {
            // Shoemake uniform random unit quaternion -> 3x3 rotation rows.
            let u1 = Double(unit()), u2 = Double(unit()) * 2.0 * .pi, u3 = Double(unit()) * 2.0 * .pi
            let r1 = (1.0 - u1).squareRoot(), r2 = u1.squareRoot()
            let x = r1 * sin(u2), y = r1 * cos(u2), z = r2 * sin(u3), w = r2 * cos(u3)
            let c0 = V3(Float(1 - 2 * (y * y + z * z)), Float(2 * (x * y - z * w)), Float(2 * (x * z + y * w)))
            let c1 = V3(Float(2 * (x * y + z * w)), Float(1 - 2 * (x * x + z * z)), Float(2 * (y * z - x * w)))
            let c2 = V3(Float(2 * (x * z - y * w)), Float(2 * (y * z + x * w)), Float(1 - 2 * (x * x + y * y)))
            return (c0, c1, c2)
        }
    }

    static func apply(_ rot: (V3, V3, V3), _ p: V3) -> V3 {
        V3(dot(rot.0, p), dot(rot.1, p), dot(rot.2, p))
    }

    static func applyTranspose(_ rot: (V3, V3, V3), _ p: V3) -> V3 {
        rot.0 * p.x + rot.1 * p.y + rot.2 * p.z
    }

    static func rotateX(_ p: V3, angle: Float) -> V3 {
        let cs = cos(angle), sn = sin(angle)
        return V3(p.x, cs * p.y - sn * p.z, sn * p.y + cs * p.z)
    }

    static func transformed(_ g: SkinGraph, _ f: (V3) -> V3) -> SkinGraph {
        SkinGraph(points: g.points.map(f), radii: g.radii, links: g.links, names: g.names,
                  flatEnds: g.flatEnds, secondRadii: g.secondRadii)
    }

    static func transformMesh(_ m: PolyMesh, _ f: (V3) -> V3) throws -> PolyMesh {
        var builder = PolyBuilder(positions: m.positions.map(f))
        for fi in 0..<m.faceCount {
            let fv = m.faceVertices(fi)
            builder.face(fv, fv.map { _ in V2.zero }, part: 0)
        }
        return try builder.build()
    }

    /// Copied verbatim from the independent merge check (`ZSkinJointChecks.swift.txt`).
    static func creature(_ rng: inout Rng) -> SkinGraph {
        var points: [V3] = [], radii: [Float] = [], links: [[Int]] = [], second: [Float?] = []
        let oval = rng.unit() < 0.4
        func add(_ p: V3, _ r: Float) -> Int {
            points.append(p); radii.append(r)
            second.append(oval && rng.unit() < 0.35 ? r * rng.range(0.55, 1.35) : nil)
            return points.count - 1
        }
        let spineCount = 2 + rng.int(3)
        var spine: [Int] = []
        var y: Float = 0
        for k in 0..<spineCount {
            let r = rng.range(0.1, 0.22)
            let index = add(V3(0, y, rng.range(-0.05, 0.05)), r)
            if k > 0 { links.append([spine[k - 1], index]) }
            spine.append(index)
            y += rng.range(0.35, 0.6)
        }
        for s in spine where rng.unit() < 0.75 {
            var dir = normalized(V3(rng.range(0.4, 1), rng.range(-0.8, 0.8), rng.range(-0.6, 0.6)))
            var prevR = rng.range(0.04, 0.1), from = points[s]
            var chain: [(V3, Float)] = []
            let segments = 1 + rng.int(3)
            for _ in 0..<segments {
                let step = (radii[s] + prevR) * rng.range(1.4, 2.6)
                from += dir * step
                chain.append((from, prevR))
                prevR *= rng.range(0.7, 1.0)
                dir = normalized(dir + V3(rng.range(-0.3, 0.3), rng.range(-0.4, 0.2), rng.range(-0.3, 0.3)))
                if dir.x < 0.25 { dir.x = 0.25; dir = normalized(dir) }
            }
            let branch = segments >= 2 && rng.unit() < 0.5
            let branchDir = normalized(dir + V3(0, rng.range(0.5, 1), rng.range(-0.5, 0.5)))
            let branchR = chain[0].1 * rng.range(0.5, 0.8)
            let branchStep = (chain[0].1 + branchR) * rng.range(1.6, 2.4)
            for side: Float in [1, -1] {
                var prev = s
                var first = -1
                for (p, r) in chain {
                    let i = add(V3(p.x * side, p.y, p.z), r)
                    if first < 0 { first = i }
                    links.append([prev, i])
                    prev = i
                }
                if branch {
                    let p = points[first] + V3(branchDir.x * side, branchDir.y, branchDir.z) * branchStep
                    let i = add(p, branchR)
                    links.append([first, i])
                }
            }
        }
        var mirrored = second
        for (i, p) in points.enumerated() where p.x < 0 {
            if let j = points.firstIndex(where: { abs($0.x + p.x) < 1e-6 && abs($0.y - p.y) < 1e-6 && abs($0.z - p.z) < 1e-6 }) {
                mirrored[i] = second[j]
            }
        }
        return SkinGraph(points: points, radii: radii, links: links, secondRadii: oval ? mirrored : nil)
    }

    static func creatures160() -> [SkinGraph] {
        // Match ZSkinJointChecks.swift.txt's exact RNG consumption per trial so trial indices align.
        var rng = Rng(state: 0x5eed_2026_1218)
        var out: [SkinGraph] = []
        for _ in 0..<160 {
            let g = creature(&rng)
            out.append(g)
            // ZSkinJointChecks consumes 2 (shift) + 1 (angle) + 2 (move) = 5 floats only when g.polygons() succeeds.
            // To avoid depending on polygons() here, expose a helper that runs the exact same cadence too.
        }
        return out
    }

    static func zCheckCreatures() -> [(Int, SkinGraph, Float, V3)] {
        var rng = Rng(state: 0x5eed_2026_1218)
        var out: [(Int, SkinGraph, Float, V3)] = []
        for trial in 0..<160 {
            let g = creature(&rng)
            if (try? g.polygons()) == nil { continue }
            _ = rng.range(-5, 5); _ = rng.range(-5, 5)
            let angle = rng.range(-Float.pi, Float.pi)
            let sz = size(g)
            let move = V3(0, rng.range(-5, 5), rng.range(-5, 5)) * sz
            out.append((trial, g, angle, move))
        }
        return out
    }

    static func size(_ g: SkinGraph) -> Float {
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        for p in g.points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        return max(1e-6, (high - low).max() + 2 * (g.radii.max() ?? 0))
    }

    static func mirrorGap(_ m: PolyMesh, centerX: Float = 0) -> (gap: Float, worstVertex: Int) {
        var worst: Float = 0, worstV = -1
        for (i, p) in m.positions.enumerated() {
            let q = V3(2 * centerX - p.x, p.y, p.z)
            let d = m.positions.map { length($0 - q) }.min() ?? .infinity
            if d > worst { worst = d; worstV = i }
        }
        return (worst, worstV)
    }

    struct HubQuality {
        var joint: Int
        var degree: Int
        var faceCount: Int
        var minAngleDeg: Double
        var maxEdgeAspect: Double
        var maxAltAspect: Double
        var worstAngleFace: [Int]
        var worstAspectFace: [Int]
    }

    /// Measure corner angles and aspect ratios of the final fitted hub quads of every joint
    /// with degree >= 3 in `g`. Joint hub faces come first in `SkinMesher.build()`, matching
    /// each joint's `made.faces` count in ascending joint index order.
    static func hubQualities(_ g: SkinGraph) throws -> [HubQuality] {
        let mesher = SkinMesher(g)
        let cage = try g.polygons()
        var built = [Int: SkinMesher.Joint]()
        var faceCursor = 0
        var out: [HubQuality] = []
        for j in 0..<mesher.p.count where mesher.neighbours[j].count >= 3 {
            let made: SkinMesher.Joint
            if let m = mesher.mirror, m.map[j] < j, let twin = built[m.map[j]] {
                made = twin
            } else {
                made = try mesher.joint(j)
            }
            built[j] = made
            let count = made.faces.count
            var minAng = 180.0, maxEdgeA = 1.0, maxAltA = 1.0
            var worstAF: [Int] = [], worstEF: [Int] = []
            for fi in faceCursor..<(faceCursor + count) {
                let fv = cage.faceVertices(fi)
                let c = fv.count
                var minE = Double.infinity, maxE = 0.0, fMinAng = 180.0
                for k in 0..<c {
                    let o = D3(cage.positions[fv[k]])
                    let a = D3(cage.positions[fv[(k + 1) % c]]) - o
                    let b = D3(cage.positions[fv[(k + c - 1) % c]]) - o
                    let la = (a * a).sum().squareRoot(), lb = (b * b).sum().squareRoot()
                    minE = min(minE, la); maxE = max(maxE, la)
                    if la > 1e-12 && lb > 1e-12 {
                        let ang = acos(max(-1.0, min(1.0, (a * b).sum() / (la * lb)))) * 180.0 / .pi
                        fMinAng = min(fMinAng, ang)
                    } else {
                        fMinAng = 0
                    }
                }
                let edgeA = minE > 1e-12 ? maxE / minE : .infinity
                var area = 0.0
                for k in 1..<(c - 1) {
                    let u = D3(cage.positions[fv[k]]) - D3(cage.positions[fv[0]])
                    let v = D3(cage.positions[fv[k + 1]]) - D3(cage.positions[fv[0]])
                    let cr = SkinMesher.cross(u, v)
                    area += 0.5 * (cr * cr).sum().squareRoot()
                }
                // Diameter squared over area (1 for a square, ~aspect for a rectangle, large for slivers).
                var diam = maxE
                for i in 0..<c { for k in (i + 1)..<c {
                    let d = D3(cage.positions[fv[k]]) - D3(cage.positions[fv[i]])
                    diam = max(diam, (d * d).sum().squareRoot())
                } }
                let altA = area > 1e-15 ? (maxE * maxE) / area : .infinity
                if fMinAng < minAng { minAng = fMinAng; worstAF = fv }
                if edgeA > maxEdgeA { maxEdgeA = edgeA; worstEF = fv }
                if altA > maxAltA { maxAltA = altA }
                _ = diam
            }
            out.append(HubQuality(joint: j, degree: mesher.neighbours[j].count, faceCount: count,
                                  minAngleDeg: minAng, maxEdgeAspect: maxEdgeA, maxAltAspect: maxAltA,
                                  worstAngleFace: worstAF, worstAspectFace: worstEF))
            faceCursor += count
        }
        return out
    }

    // MARK: Permanent regression tests

    /// Part 1: every mirrored creature from the 160-trial generator (both the check cadence and
    /// fixed cadence) plus all 60 seed-77 graphs produces a closed, all-quad, Euler-2, positive-volume,
    /// deterministic cage that is its own mirror image within 1e-5 of its size, vertex for vertex.
    func testMirroredCreaturesAndSeed77AreExactMirrors() throws {
        var zBuilt = 0, zWorst: Float = 0
        for (trial, g, _, _) in Self.zCheckCreatures() {
            let cage = try g.polygons()
            zBuilt += 1
            assertManifold(cage, closed: true, euler: 2)
            XCTAssertTrue((0..<cage.faceCount).allSatisfy { cage.face($0).count == 4 }, "zCheck \(trial) non-quad")
            XCTAssertGreaterThan(cage.volume, 0, "zCheck \(trial) volume")
            XCTAssertEqual(try g.polygons(), cage, "zCheck \(trial) nondeterministic")
            let rel = Self.mirrorGap(cage).gap / Self.size(g)
            zWorst = max(zWorst, rel)
            XCTAssertLessThanOrEqual(rel, 1e-5, "zCheck \(trial) mirror gap \(rel) > 1e-5")
        }
        XCTAssertGreaterThanOrEqual(zBuilt, 155)
        XCTAssertLessThanOrEqual(zWorst, 1e-5)

        var fBuilt = 0
        for (trial, g) in Self.creatures160().enumerated() {
            guard let cage = try? g.polygons() else { continue }
            fBuilt += 1
            assertManifold(cage, closed: true, euler: 2)
            XCTAssertTrue((0..<cage.faceCount).allSatisfy { cage.face($0).count == 4 }, "creature \(trial) non-quad")
            XCTAssertGreaterThan(cage.volume, 0, "creature \(trial) volume")
            let rel = Self.mirrorGap(cage).gap / Self.size(g)
            XCTAssertLessThanOrEqual(rel, 1e-5, "creature \(trial) mirror gap \(rel) > 1e-5")
        }
        XCTAssertGreaterThanOrEqual(fBuilt, 150)

        for item in SkinJointFixTests.seed77Graphs() {
            let cage = try item.graph.polygons()
            assertManifold(cage, closed: true, euler: 2)
            XCTAssertTrue((0..<cage.faceCount).allSatisfy { cage.face($0).count == 4 }, "seed77 \(item.index) non-quad")
            XCTAssertGreaterThan(cage.volume, 0, "seed77 \(item.index) volume")
            let rel = Self.mirrorGap(cage).gap / Self.size(item.graph)
            XCTAssertLessThanOrEqual(rel, 1e-5, "seed77 \(item.index) mirror gap \(rel) > 1e-5")
        }
    }

    /// Part 2: turning and moving mirrored graphs about their mirror axis (and turning unmirrored
    /// random trees, stars, and all named graphs by arbitrary 3D rotations) preserves the exact face
    /// layout (`corners`) and keeps every cage vertex within 1e-4 of the graph's size.
    func testRotatedAndMovedGraphsKeepTopologyAndShape() throws {
        // Mirrored creatures turned about X and moved in Y/Z, plus pure translation and uniform scale.
        var rng = Rng(state: 0x1234_5678_9abc)
        for (trial, g, angle, move) in Self.zCheckCreatures() {
            let base = try g.polygons(), sz = Self.size(g)
            let turned = try Self.transformed(g) { Self.rotateX($0, angle: angle) + move }.polygons()
            XCTAssertEqual(turned.corners, base.corners, "zCheck \(trial) rotX topology changed")
            for (a, b) in zip(turned.positions, base.positions) {
                XCTAssertLessThan(length(a - (Self.rotateX(b, angle: angle) + move)) / sz, 1e-4, "zCheck \(trial) rotX drift")
            }
            let shift = V3(0, rng.range(-5, 5), rng.range(-5, 5)) * sz
            let moved = try Self.transformed(g) { $0 + shift }.polygons()
            XCTAssertEqual(moved.corners, base.corners, "zCheck \(trial) shift topology changed")
            for (a, b) in zip(moved.positions, base.positions) {
                XCTAssertLessThan(length(a - (b + shift)) / sz, 1e-4, "zCheck \(trial) shift drift")
            }
            for scale: Float in [0.01, 0.37, 3.7, 250] {
                let sg = SkinGraph(points: g.points.map { $0 * scale }, radii: g.radii.map { $0 * scale }, links: g.links,
                                   secondRadii: g.secondRadii?.map { $0.map { $0 * scale } })
                let sc = try sg.polygons()
                XCTAssertEqual(sc.corners, base.corners, "zCheck \(trial) scale \(scale) topology changed")
                for (a, b) in zip(sc.positions, base.positions) {
                    XCTAssertLessThan(length(a / scale - b) / sz, 1e-4, "zCheck \(trial) scale \(scale) drift")
                }
            }
        }

        // Unmirrored random trees (pts >= 3, round and oval) under several arbitrary 3D rotations and shifts.
        var treeChecked = 0
        for (ti, g) in SkinJointFixTests.seed2026Trees().enumerated() where g.points.count >= 3 {
            guard SkinMesher.mirror(of: g) == nil, let base = try? g.polygons() else { continue }
            let sz = Self.size(g)
            treeChecked += 1
            for rIdx in 0..<4 {
                let rot = rng.rotationMatrix()
                let move = V3(rng.range(-3, 3), rng.range(-3, 3), rng.range(-3, 3)) * sz
                let tc = try Self.transformed(g) { Self.apply(rot, $0) + move }.polygons()
                XCTAssertEqual(tc.corners, base.corners, "seed2026 tree \(ti) rot3D[\(rIdx)] topology changed")
                for (a, b) in zip(tc.positions, base.positions) {
                    XCTAssertLessThan(length(a - (Self.apply(rot, b) + move)) / sz, 1e-4, "seed2026 tree \(ti) rot3D[\(rIdx)] drift")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(treeChecked, 180)

        // Unmirrored random stars (deg 3..8) under arbitrary 3D rotations and shifts.
        var srng = SkinJointFixTests.Rng(state: 424242)
        var starChecked = 0
        for trial in 0..<120 {
            let g = SkinJointFixTests.randomStar(degree: 3 + trial % 6, rng: &srng, mirrored: false, oval: trial % 3 == 0)
            guard SkinMesher.mirror(of: g) == nil, let base = try? g.polygons() else { continue }
            let sz = Self.size(g)
            let rot = rng.rotationMatrix()
            let move = V3(rng.range(-2, 2), rng.range(-2, 2), rng.range(-2, 2)) * sz
            let tc = try Self.transformed(g) { Self.apply(rot, $0) + move }.polygons()
            starChecked += 1
            XCTAssertEqual(tc.corners, base.corners, "star \(trial) rot3D topology changed")
            for (a, b) in zip(tc.positions, base.positions) {
                XCTAssertLessThan(length(a - (Self.apply(rot, b) + move)) / sz, 1e-4, "star \(trial) rot3D drift")
            }
        }
        XCTAssertGreaterThanOrEqual(starChecked, 100)

        // Named graphs under X-rotations and arbitrary 3D rotations.
        let named: [(String, SkinGraph)] = [
            ("figure", SkinGraph.figure),
            ("figureFingers", SkinSamples.figure(fingers: true)),
            ("hand", SkinSamples.hand()),
            ("animal", SkinSamples.animal()),
            ("tree", SkinWallTests.tree()),
            ("spider", SkinSamples.spider()),
            ("chair", SkinSamples.chair()),
            ("branch", SkinSamples.branch()),
        ]
        for (name, g) in named {
            let base = try g.polygons(), sz = Self.size(g)
            for a: Float in [0.37, .pi / 2, 3 * .pi / 4, -1.23, .pi] {
                let shift = V3(0, 1.5 * sz, -0.8 * sz)
                let tc = try Self.transformed(g) { Self.rotateX($0, angle: a) + shift }.polygons()
                XCTAssertEqual(tc.corners, base.corners, "\(name) rotX(\(a)) topology changed")
                for (p, q) in zip(tc.positions, base.positions) {
                    XCTAssertLessThan(length(p - (Self.rotateX(q, angle: a) + shift)) / sz, 1e-4, "\(name) rotX drift")
                }
            }
            for k in 0..<5 {
                let rot = rng.rotationMatrix()
                let shift = V3(0.7, -1.2, 0.5) * sz
                let tc = try Self.transformed(g) { Self.apply(rot, $0) + shift }.polygons()
                XCTAssertEqual(tc.corners, base.corners, "\(name) rot3D[\(k)] topology changed")
                for (p, q) in zip(tc.positions, base.positions) {
                    XCTAssertLessThan(length(p - (Self.apply(rot, q) + shift)) / sz, 1e-4, "\(name) rot3D drift")
                }
            }
        }
    }

    /// Part 3: the hand palm builds with interior quad-grid vertices (no pole-fan slivers on either
    /// front or back palm face), and every named graph keeps all-quad, mirror-symmetric hubs.
    func testWideFlatHubsAvoidSlivers() throws {
        let hand = SkinSamples.hand()
        let hm = SkinMesher(hand)
        let hCage = try hand.polygons()
        assertManifold(hCage, closed: true, euler: 2)
        XCTAssertTrue((0..<hCage.faceCount).allSatisfy { hCage.face($0).count == 4 })
        let hj = try hm.joint(1)
        XCTAssertGreaterThan(hj.extras.count, 0, "hand palm should gain interior grid vertices instead of a bare pole fan")
        let hq = try Self.hubQualities(hand).first(where: { $0.joint == 1 })!
        XCTAssertGreaterThanOrEqual(hq.minAngleDeg, 30.0, "hand palm hub min angle \(hq.minAngleDeg)° < 30°")
        XCTAssertLessThanOrEqual(hq.maxEdgeAspect, 4.0, "hand palm hub max edge aspect \(hq.maxEdgeAspect) > 4.0")
        // Verify front and back palm faces (|normal.z| > 0.7) are free of acute slivers.
        var palmMinAng = 180.0, palmMaxAsp = 1.0, palmFaces = 0
        for fi in 0..<hj.faces.count {
            let fv = hCage.faceVertices(fi)
            let pts = fv.map { D3(hCage.positions[$0]) }
            var n = D3.zero
            for k in pts.indices { n += SkinMesher.cross(pts[k] - pts[0], pts[(k + 1) % pts.count] - pts[0]) }
            let un = SkinMesher.unit(n)
            guard abs(un.z) > 0.7 else { continue }
            palmFaces += 1
            var mn = Double.infinity, mx = 0.0
            for k in pts.indices {
                let d = pts[(k + 1) % pts.count] - pts[k]
                let l = (d * d).sum().squareRoot()
                mn = min(mn, l); mx = max(mx, l)
            }
            palmMaxAsp = max(palmMaxAsp, mx / max(mn, 1e-12))
            palmMinAng = min(palmMinAng, SkinMesher.sharpest([0, 1, 2, 3], pts) * 180.0 / .pi)
        }
        XCTAssertGreaterThanOrEqual(palmFaces, 8)
        XCTAssertGreaterThanOrEqual(palmMinAng, 30.0, "hand palm face corner \(palmMinAng)° < 30°")
        XCTAssertLessThanOrEqual(palmMaxAsp, 4.0, "hand palm face aspect \(palmMaxAsp) > 4.0")

        // Every named graph stays all-quad, closed, and exact-mirror when symmetric across x = 0.
        for (name, g, mirroredX) in [
            ("figure", SkinGraph.figure, true),
            ("figureFingers", SkinSamples.figure(fingers: true), true),
            ("hand", hand, false),
            ("animal", SkinSamples.animal(), true),
            ("tree", SkinWallTests.tree(), false),
            ("spider", SkinSamples.spider(), true),
            ("chair", SkinSamples.chair(), true),
            ("branch", SkinSamples.branch(), false),
        ] {
            let cage = try g.polygons()
            assertManifold(cage, closed: true, euler: 2)
            XCTAssertTrue((0..<cage.faceCount).allSatisfy { cage.face($0).count == 4 }, "\(name) non-quad")
            if mirroredX {
                XCTAssertLessThanOrEqual(Self.mirrorGap(cage).gap / Self.size(g), 1e-5, "\(name) off-mirror")
            }
        }
    }

    // MARK: Gated diagnostic probe

    func testProbeBaseline() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKIN_MT_PROBE"] == "1", "Set SKIN_MT_PROBE=1")

        // 1. Mirrored creatures
        let creatures = Self.creatures160()
        var built = 0, badMirror = 0, badMirror1e5 = 0
        var worstGap: Float = 0, worstTrial = -1
        var rng = Rng(state: 0x1234_5678_9abc)
        var turnJumps = 0, worstTurn: Float = 0, worstTurnSurf: Float = 0
        for (trial, g) in creatures.enumerated() {
            let sz = Self.size(g)
            guard let cage = try? g.polygons() else { continue }
            built += 1
            let (gap, wv) = Self.mirrorGap(cage)
            let rel = gap / sz
            if rel > worstGap { worstGap = rel; worstTrial = trial }
            if rel > 1e-5 { badMirror1e5 += 1 }
            if rel > 1e-4 {
                badMirror += 1
                if badMirror <= 12 {
                    let m = SkinMesher(g)
                    var jointInfo: [String] = []
                    for j in g.points.indices where g.neighbours(of: j).count >= 3 {
                        if let jj = try? m.joint(j) {
                            let loc = jj.rings.flatMap { $0.corners.map { $0 - m.p[j] } } + jj.extras.map { $0 - m.p[j] }
                            let onP = m.mirror?.map[j] == j
                            if onP {
                                let pm = SkinMesher.pointMirror(loc, axis: m.mirror!.axis)
                                var faceSym = false
                                if let pm {
                                    let fset = Set(jj.faces.map { $0.sorted() })
                                    faceSym = jj.faces.allSatisfy { fset.contains($0.map { pm[$0] }.sorted()) }
                                }
                                let rLoc = jj.rings.flatMap { $0.corners.map { $0 - m.p[j] } }
                                let rPm = SkinMesher.pointMirror(rLoc, axis: m.mirror!.axis)
                                jointInfo.append("j\(j)(d\(jj.rings.count),ext\(jj.extras.count),rSym=\(rPm != nil),vSym=\(pm != nil),fSym=\(faceSym))")
                            }
                        }
                    }
                    print(String(format: "MT1 trial=%3d gap=%.5f oval=%d wv=%d pos=(%.3f,%.3f,%.3f) mirrorAx=%d joints=[%@]",
                                 trial, rel, g.secondRadii != nil ? 1 : 0, wv,
                                 cage.positions[wv].x, cage.positions[wv].y, cage.positions[wv].z,
                                 m.mirror?.axis ?? -1, jointInfo.joined(separator: " ")))
                }
            }
            let angle = rng.range(-Float.pi, Float.pi)
            let move = V3(0, rng.range(-5, 5), rng.range(-5, 5)) * sz
            let tg = Self.transformed(g) { Self.rotateX($0, angle: angle) + move }
            if let tc = try? tg.polygons() {
                if tc.vertexCount == cage.vertexCount && tc.corners == cage.corners {
                    for (a, b) in zip(tc.positions, cage.positions) {
                        worstTurn = max(worstTurn, length(a - (Self.rotateX(b, angle: angle) + move)) / sz)
                    }
                } else {
                    turnJumps += 1
                }
                var s: Float = 0
                for b in cage.positions {
                    let q = Self.rotateX(b, angle: angle) + move
                    s = max(s, tc.positions.map { length($0 - q) }.min() ?? .infinity)
                }
                worstTurnSurf = max(worstTurnSurf, s / sz)
            }
        }
        print(String(format: "MT1 summary: built=%d bad>1e-5=%d bad>1e-4=%d worst=%.6f(trial %d)", built, badMirror1e5, badMirror, worstGap, worstTrial))
        print(String(format: "MT2 creatures(rotX): jumps=%d/%d worstVert=%.6f worstNearest=%.6f", turnJumps, built, worstTurn, worstTurnSurf))

        // 2a. zCheckCreatures turned about x and moved in y/z
        let zc = Self.zCheckCreatures()
        var zTurnJumps = 0, zWorstTurn: Float = 0, zWorstTurnT = -1
        for (trial, g, angle, move) in zc {
            let sz = Self.size(g)
            let base = try g.polygons()
            let tg = Self.transformed(g) { Self.rotateX($0, angle: angle) + move }
            guard let tc = try? tg.polygons() else { zTurnJumps += 1; print("  MT2Z trial \(trial) FAILED"); continue }
            if tc.vertexCount == base.vertexCount && tc.corners == base.corners {
                var w: Float = 0
                for (a, b) in zip(tc.positions, base.positions) {
                    w = max(w, length(a - (Self.rotateX(b, angle: angle) + move)) / sz)
                }
                if w > zWorstTurn { zWorstTurn = w; zWorstTurnT = trial }
                if w > 1e-4 { print("  MT2Z trial \(trial) drift=\(w)") }
            } else {
                zTurnJumps += 1
                if zTurnJumps <= 8 { print("  MT2Z trial \(trial) JUMP v=\(tc.vertexCount)/\(base.vertexCount) f=\(tc.faceCount)/\(base.faceCount) angle=\(angle)") }
            }
        }
        print(String(format: "MT2 zCheck(rotX): jumps=%d/%d worstVert=%.6e (trial %d)", zTurnJumps, zc.count, zWorstTurn, zWorstTurnT))

        // 2b. Unmirrored trees (round + oval) rotated by arbitrary 3D rotation
        var uBuilt = 0, uJumps = 0, uWorst: Float = 0, uDrift = 0
        for (ti, g) in SkinJointFixTests.seed2026Trees().enumerated() where g.points.count >= 3 {
            guard SkinMesher.mirror(of: g) == nil else { continue }
            guard let base = try? g.polygons() else { continue }
            let sz = Self.size(g)
            let rot = rng.rotationMatrix()
            let move = V3(rng.range(-3, 3), rng.range(-3, 3), rng.range(-3, 3)) * sz
            let tg = Self.transformed(g) { Self.apply(rot, $0) + move }
            guard let tc = try? tg.polygons() else { uJumps += 1; continue }
            uBuilt += 1
            if tc.vertexCount == base.vertexCount && tc.corners == base.corners {
                var w: Float = 0
                for (a, b) in zip(tc.positions, base.positions) {
                    w = max(w, length(a - (Self.apply(rot, b) + move)) / sz)
                }
                uWorst = max(uWorst, w)
                if w > 1e-4 { uDrift += 1; if uDrift <= 5 { print("  MT2U tree \(ti) drift=\(w)") } }
            } else {
                uJumps += 1
                if uJumps <= 5 { print("  MT2U tree \(ti) pts=\(g.points.count) JUMP v=\(tc.vertexCount)/\(base.vertexCount)") }
            }
        }
        print(String(format: "MT2 unmirrored trees(all,pts>=3): jumps=%d/%d drift>1e-4=%d worstVert=%.6e", uJumps, uBuilt, uDrift, uWorst))

        // 2c. Unmirrored random stars (deg 3..8) rotated by arbitrary 3D rotation
        var srng = SkinJointFixTests.Rng(state: 424242)
        var sBuilt = 0, sJumps = 0, sWorst: Float = 0, sDrift = 0
        for trial in 0..<120 {
            let deg = 3 + trial % 6
            let g = SkinJointFixTests.randomStar(degree: deg, rng: &srng, mirrored: false, oval: trial % 3 == 0)
            guard SkinMesher.mirror(of: g) == nil else { continue }
            guard let base = try? g.polygons() else { continue }
            let sz = Self.size(g)
            let rot = rng.rotationMatrix()
            let move = V3(rng.range(-2, 2), rng.range(-2, 2), rng.range(-2, 2)) * sz
            let tg = Self.transformed(g) { Self.apply(rot, $0) + move }
            guard let tc = try? tg.polygons() else { sJumps += 1; continue }
            sBuilt += 1
            if tc.vertexCount == base.vertexCount && tc.corners == base.corners {
                var w: Float = 0
                for (a, b) in zip(tc.positions, base.positions) {
                    w = max(w, length(a - (Self.apply(rot, b) + move)) / sz)
                }
                sWorst = max(sWorst, w)
                if w > 1e-4 { sDrift += 1 }
            } else {
                sJumps += 1
                if sJumps <= 5 { print("  MT2S star \(trial) deg=\(deg) JUMP v=\(tc.vertexCount)/\(base.vertexCount) f=\(tc.faceCount)/\(base.faceCount)") }
            }
        }
        print(String(format: "MT2 unmirrored stars(deg3..8): jumps=%d/%d drift>1e-4=%d worstVert=%.6e", sJumps, sBuilt, sDrift, sWorst))

        // 2d. Named graphs under 5 X-rotations and 5 arbitrary 3D rotations
        let namedAll: [(String, SkinGraph)] = [
            ("figure", SkinGraph.figure),
            ("figureFingers", SkinSamples.figure(fingers: true)),
            ("hand", SkinSamples.hand()),
            ("animal", SkinSamples.animal()),
            ("tree", SkinWallTests.tree()),
            ("spider", SkinSamples.spider()),
            ("chair", SkinSamples.chair()),
            ("branch", SkinSamples.branch()),
        ]
        for (name, g) in namedAll {
            let base = try g.polygons(), sz = Self.size(g)
            var xJ = 0, xW: Float = 0, aJ = 0, aW: Float = 0
            for a: Float in [0.37, .pi / 2, 3 * .pi / 4, -1.23, .pi] {
                let tg = Self.transformed(g) { Self.rotateX($0, angle: a) + V3(0, 1.5 * sz, -0.8 * sz) }
                let tc = try tg.polygons()
                if tc.corners == base.corners && tc.vertexCount == base.vertexCount {
                    for (p, q) in zip(tc.positions, base.positions) {
                        xW = max(xW, length(p - (Self.rotateX(q, angle: a) + V3(0, 1.5 * sz, -0.8 * sz))) / sz)
                    }
                } else { xJ += 1 }
            }
            for _ in 0..<5 {
                let rot = rng.rotationMatrix()
                let tg = Self.transformed(g) { Self.apply(rot, $0) + V3(0.7, -1.2, 0.5) * sz }
                let tc = try tg.polygons()
                if tc.corners == base.corners && tc.vertexCount == base.vertexCount {
                    for (p, q) in zip(tc.positions, base.positions) {
                        aW = max(aW, length(p - (Self.apply(rot, q) + V3(0.7, -1.2, 0.5) * sz)) / sz)
                    }
                } else { aJ += 1 }
            }
            let mInfo = SkinMesher.mirror(of: g).map { "ax\($0.axis)" } ?? "nil"
            print(String(format: "MT2N %-14s f=%3d mirror=%-4s rotX(j=%d w=%.2e) rot3D(j=%d w=%.2e)",
                         (name as NSString).utf8String!, base.faceCount, (mInfo as NSString).utf8String!, xJ, xW, aJ, aW))
        }

        // 3. Hub quad quality on all named graphs
        let named: [(String, SkinGraph)] = [
            ("figure", SkinGraph.figure),
            ("figureFingers", SkinSamples.figure(fingers: true)),
            ("hand", SkinSamples.hand()),
            ("animal", SkinSamples.animal()),
            ("tree", SkinWallTests.tree()),
            ("spider", SkinSamples.spider()),
            ("chair", SkinSamples.chair()),
            ("branch", SkinSamples.branch()),
        ]
        for (name, g) in named {
            let qs = try Self.hubQualities(g)
            let hm0 = SkinMesher(g)
            for q in qs {
                let flag = (q.minAngleDeg < 30 || q.maxEdgeAspect > 4) ? " ***SLIVER***" : ""
                var preInfo = ""
                if q.degree >= 4, let jj = try? hm0.joint(q.joint) {
                    let loc = jj.rings.flatMap { $0.corners.map { $0 - hm0.p[q.joint] } } + jj.extras.map { $0 - hm0.p[q.joint] }
                    let pAng = jj.faces.map { SkinMesher.sharpest($0, loc) * 180.0 / .pi }.min() ?? 180
                    var pAsp = 1.0
                    for f in jj.faces {
                        var mn = Double.infinity, mx = 0.0
                        for k in f.indices {
                            let d = loc[f[(k + 1) % f.count]] - loc[f[k]]
                            let l = (d * d).sum().squareRoot()
                            mn = min(mn, l); mx = max(mx, l)
                        }
                        pAsp = max(pAsp, mx / max(mn, 1e-12))
                    }
                    preInfo = String(format: " [pre: ang=%.1f° asp=%.2f ext=%d]", pAng, pAsp, jj.extras.count)
                }
                print(String(format: "MT3 %-14s j=%2d deg=%d faces=%2d minAng=%5.1f° maxEdgeAsp=%5.2f maxAltAsp=%5.2f%@%@",
                             (name as NSString).utf8String!, q.joint, q.degree, q.faceCount, q.minAngleDeg, q.maxEdgeAspect, q.maxAltAspect, preInfo, flag))
            }
        }
        // 1b. zCheckCreatures mirror summary (same RNG cadence as ZSkinJointChecks)
        var zBad = 0, zWorst: Float = 0, zWorstT = -1
        for (trial, g, _, _) in zc {
            let cage = try g.polygons()
            let rel = Self.mirrorGap(cage).gap / Self.size(g)
            if rel > zWorst { zWorst = rel; zWorstT = trial }
            if rel > 1e-5 { zBad += 1 }
        }
        print("ZCHECK summary: built=\(zc.count) bad>1e-5=\(zBad) worst=\(zWorst) (trial \(zWorstT))")

        // 3b. Hand joint 1 summary
        let hand = SkinSamples.hand()
        let hj = try SkinMesher(hand).joint(1)
        print("MT3 HAND joint 1: rings=\(hj.rings.count) extras=\(hj.extras.count) faces=\(hj.faces.count) tris=\(hj.triangles) minRatio=\(String(format: "%.3f", hj.minFacetRatio))")
    }

    func testRenderMirrorAndTurnsPictures() throws {
        guard let dir = ProcessInfo.processInfo.environment["SKIN_MT_PICTURES"] else {
            throw XCTSkip("Set SKIN_MT_PICTURES to a folder")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let prefix = ProcessInfo.processInfo.environment["SKIN_MT_PREFIX"] ?? ""
        let tile = 480
        let creatures = Self.creatures160()

        // 1. Off-mirror creature with mirror plane marked.
        let mirrorTrial = Int(ProcessInfo.processInfo.environment["SKIN_MT_MIRROR_TRIAL"] ?? "") ?? 11
        let mg = creatures[mirrorTrial]
        let mCage = try mg.polygons(), mSmooth = try mCage.subdivided(levels: 2)
        let mLooks = [
            QuadSketch.Look(0, 0.05),
            QuadSketch.Look(.pi, 0.05),
            QuadSketch.Look(0, 0.05, target: mg.points[0], span: Self.size(mg) * 0.55),
        ]
        var mSk = QuadSketch(width: 3 * tile, height: tile)
        var mClay = [UInt8](repeating: 245, count: 3 * tile * tile * 3)
        let b = mCage.bounds
        let sz = Self.size(mg)
        for (i, look) in mLooks.enumerated() {
            mSk.aim(look, at: b, x: i * tile, y: 0, width: tile, height: tile)
            mSk.draw(mCage, edges: true)
            // Draw mirror plane line at x = 0 in front of the mesh.
            let zFront: Float = i == 1 ? b.low.z - sz * 0.2 : b.high.z + sz * 0.2
            mSk.line(V3(0, b.low.y - sz * 0.1, zFront), V3(0, b.high.y + sz * 0.1, zFront), color: QuadSketch.red, thick: 2)
            // Mark vertices whose mirror partner is missing (> 1e-4 * size).
            for p in mCage.positions {
                let q = V3(-p.x, p.y, p.z)
                let d = mCage.positions.map { length($0 - q) }.min() ?? .infinity
                if d > 1e-4 * sz { mSk.mark(p, color: QuadSketch.blue, radius: 5) }
            }
            let panel = SkinJointFixTests.renderSmoothClayTile(mSmooth, look: look, bounds: b, tile: tile)
            for y in 0..<tile {
                for x in 0..<tile {
                    let src = (y * tile + x) * 3, dst = (y * 3 * tile + i * tile + x) * 3
                    mClay[dst] = panel[src]; mClay[dst + 1] = panel[src + 1]; mClay[dst + 2] = panel[src + 2]
                }
            }
            // Draw mirror line on clay panel down x = tile/2 when camera is at yaw 0 or pi.
            let midX = i * tile + tile / 2
            for y in 0..<tile where (y / 6) % 2 == 0 {
                let dst = (y * 3 * tile + midX) * 3
                mClay[dst] = 220; mClay[dst + 1] = 40; mClay[dst + 2] = 40
            }
        }
        let mcURL = folder.appendingPathComponent("\(prefix)mirror-t\(mirrorTrial)-cage.png")
        let mlURL = folder.appendingPathComponent("\(prefix)mirror-t\(mirrorTrial)-clay.png")
        try mSk.png().write(to: mcURL)
        try HDRFrame.png(width: 3 * tile, height: tile, rgb: mClay, compress: true).write(to: mlURL)
        print("MTPIC \(mcURL.path)")
        print("MTPIC \(mlURL.path)")

        // 2. Creature upright, turned 90 deg and 135 deg about x, turned back to line up.
        let turnTrial = Int(ProcessInfo.processInfo.environment["SKIN_MT_TURN_TRIAL"] ?? "") ?? 1
        let tg = creatures[turnTrial]
        let angles: [Float] = [0, .pi / 2, 3 * .pi / 4]
        var tCages: [PolyMesh] = [], tSmooths: [PolyMesh] = []
        for a in angles {
            let rotG = Self.transformed(tg) { Self.rotateX($0, angle: a) }
            let rc = try rotG.polygons()
            let rs = try rc.subdivided(levels: 2)
            tCages.append(try Self.transformMesh(rc) { Self.rotateX($0, angle: -a) })
            tSmooths.append(try Self.transformMesh(rs) { Self.rotateX($0, angle: -a) })
        }
        let tb = tCages[0].bounds
        let tLook = QuadSketch.Look(0.45, 0.22)
        var tSk = QuadSketch(width: 3 * tile, height: tile)
        var tClay = [UInt8](repeating: 245, count: 3 * tile * tile * 3)
        for i in 0..<3 {
            tSk.aim(tLook, at: tb, x: i * tile, y: 0, width: tile, height: tile)
            tSk.draw(tCages[i], edges: true)
            let panel = SkinJointFixTests.renderSmoothClayTile(tSmooths[i], look: tLook, bounds: tb, tile: tile)
            for y in 0..<tile {
                for x in 0..<tile {
                    let src = (y * tile + x) * 3, dst = (y * 3 * tile + i * tile + x) * 3
                    tClay[dst] = panel[src]; tClay[dst + 1] = panel[src + 1]; tClay[dst + 2] = panel[src + 2]
                }
            }
        }
        let tcURL = folder.appendingPathComponent("\(prefix)turn-t\(turnTrial)-cage.png")
        let tlURL = folder.appendingPathComponent("\(prefix)turn-t\(turnTrial)-clay.png")
        try tSk.png().write(to: tcURL)
        try HDRFrame.png(width: 3 * tile, height: tile, rgb: tClay, compress: true).write(to: tlURL)
        print("MTPIC \(tcURL.path)")
        print("MTPIC \(tlURL.path)")

        // 3. Hand palm: front (+z), back (-z), close-up front, close-up back.
        let hand = SkinSamples.hand()
        let hCage = try hand.polygons(), hSmooth = try hCage.subdivided(levels: 2)
        let hLooks = [
            QuadSketch.Look(0, 0.05),
            QuadSketch.Look(.pi, 0.05),
            QuadSketch.Look(0, 0.05, target: V3(0.02, 0.38, 0), span: 0.72),
            QuadSketch.Look(.pi, 0.05, target: V3(0.02, 0.38, 0), span: 0.72),
        ]
        var hSk = QuadSketch(width: 4 * tile, height: tile)
        var hClay = [UInt8](repeating: 245, count: 4 * tile * tile * 3)
        for (i, look) in hLooks.enumerated() {
            hSk.aim(look, at: hCage.bounds, x: i * tile, y: 0, width: tile, height: tile)
            hSk.draw(hCage, edges: true)
            let panel = SkinJointFixTests.renderSmoothClayTile(hSmooth, look: look, bounds: hCage.bounds, tile: tile)
            for y in 0..<tile {
                for x in 0..<tile {
                    let src = (y * tile + x) * 3, dst = (y * 4 * tile + i * tile + x) * 3
                    hClay[dst] = panel[src]; hClay[dst + 1] = panel[src + 1]; hClay[dst + 2] = panel[src + 2]
                }
            }
        }
        let hcURL = folder.appendingPathComponent("\(prefix)hand-palm-cage.png")
        let hlURL = folder.appendingPathComponent("\(prefix)hand-palm-clay.png")
        try hSk.png().write(to: hcURL)
        try HDRFrame.png(width: 4 * tile, height: tile, rgb: hClay, compress: true).write(to: hlURL)
        print("MTPIC \(hcURL.path)")
        print("MTPIC \(hlURL.path)")
    }
}
