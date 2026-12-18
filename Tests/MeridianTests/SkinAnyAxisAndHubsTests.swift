import Foundation
import XCTest
@testable import Meridian

/// Probes, before/after pictures, and regression tests for the skin-any-axis-and-hubs lane:
/// 1. Any-axis 3D rotation invariance (including tilted mirror planes) and straight-chain roll rule.
/// 2. Hub-quad quality on named graphs, 1,200 random 5..16-link joints, and random trees.
/// 3. Flat-end skeleton tip joints inside the skin and receiving bone-heat weights.
final class SkinAnyAxisAndHubsTests: XCTestCase {
    /// A turn about a unit axis (Rodrigues' formula), matching `ZSkinJointChecks.AxisTurn`.
    struct AxisTurn {
        let axis: V3, angle: Float, c: Float, s: Float
        init(axis: V3, angle: Float) { self.axis = axis; self.angle = angle; c = cos(angle); s = sin(angle) }
        func act(_ p: V3) -> V3 { p * c + cross(axis, p) * s + axis * (dot(axis, p) * (1 - c)) }
        var inverse: AxisTurn { AxisTurn(axis: axis, angle: -angle) }
    }

    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
        mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
        mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * unit() }
        mutating func int(_ n: Int) -> Int { Int(next() >> 33) % n }
        mutating func axisTurn() -> AxisTurn {
            let axis = normalized(V3(range(-1, 1), range(-1, 1), range(-1, 1)) + V3(0, 0, 0.001))
            return AxisTurn(axis: axis, angle: range(-Float.pi, Float.pi))
        }
    }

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

    static func size(_ g: SkinGraph) -> Float {
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        for p in g.points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        return max(1e-6, (high - low).max() + 2 * (g.radii.max() ?? 0))
    }

    static func isStraightChain(_ g: SkinGraph) -> Bool {
        guard g.points.count >= 2 else { return true }
        let p = g.points.map(D3.init)
        let r = g.radii.map(Double.init)
        let r2 = g.points.indices.map { Double(g.secondRadius(at: $0)) }
        let sz = SkinMesher.invariantSize(points: p, radii: r, radii2: r2)
        var center = D3.zero
        for pt in p { center += pt }
        center /= Double(p.count)
        guard let far = p.max(by: { (($0 - center) * ($0 - center)).sum() < (($1 - center) * ($1 - center)).sum() }) else { return true }
        let axis = SkinMesher.unit(far - center)
        guard axis != .zero else { return true }
        let tol = 1e-4 * sz
        return p.allSatisfy { pt in
            let d = pt - center
            let perp = d - axis * SkinMesher.dot(d, axis)
            return (perp * perp).sum().squareRoot() <= tol
        }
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

    /// Replays ZSkinJointChecks's exact RNG cadence to align trial indices (including trial 114).
    static func zCheckTrials() -> [(trial: Int, graph: SkinGraph, move: V3, turn: AxisTurn)] {
        var rng = Rng(state: 0x5eed_2026_1218)
        var out: [(Int, SkinGraph, V3, AxisTurn)] = []
        for trial in 0..<160 {
            let g = creature(&rng)
            guard (try? g.polygons()) != nil else { continue }
            let sz = size(g)
            _ = rng.range(-5, 5); _ = rng.range(-5, 5) // shift
            _ = rng.range(-Float.pi, Float.pi)         // angle
            let move = V3(0, rng.range(-5, 5), rng.range(-5, 5)) * sz
            let turn = rng.axisTurn()
            out.append((trial, g, move, turn))
        }
        return out
    }

    /// Standing figure with a flat neck stub and flat sleeve ends (round legs/feet).
    static func flatEndedFigure() -> SkinGraph {
        SkinGraph(
            points: [
                V3(0, 0.95, 0), V3(0, 1.4, 0), V3(0, 1.62, 0),
                V3(-0.3, 1.5, 0), V3(-0.58, 1.3, 0.02),
                V3(0.3, 1.5, 0), V3(0.58, 1.3, 0.02),
                V3(-0.14, 0.86, 0), V3(-0.15, 0.48, 0.03), V3(-0.15, 0.08, 0),
                V3(0.14, 0.86, 0), V3(0.15, 0.48, 0.03), V3(0.15, 0.08, 0),
            ],
            radii: [
                0.2, 0.24, 0.07,
                0.08, 0.065,
                0.08, 0.065,
                0.11, 0.085, 0.065,
                0.11, 0.085, 0.065,
            ],
            links: [
                [0, 1], [1, 2],
                [1, 3], [3, 4],
                [1, 5], [5, 6],
                [0, 7], [7, 8], [8, 9],
                [0, 10], [10, 11], [11, 12],
            ],
            names: [
                "pelvis", "chest", "neck",
                "upperArm.L", "sleeve.L",
                "upperArm.R", "sleeve.R",
                "thigh.L", "shin.L", "foot.L",
                "thigh.R", "shin.R", "foot.R",
            ],
            flatEnds: [2, 4, 6]
        )
    }

    static func pointInsideClosedMesh(_ p: V3, _ mesh: PolyMesh) -> Bool {
        // Signed solid angle (generalized winding number) over triangulated faces: ~1 inside, ~0 outside.
        var omega = 0.0
        let pd = D3(p)
        for f in 0..<mesh.faceCount {
            let fv = mesh.faceVertices(f)
            let p0 = D3(mesh.positions[fv[0]]) - pd
            for k in 1..<(fv.count - 1) {
                let a = p0, b = D3(mesh.positions[fv[k]]) - pd, c = D3(mesh.positions[fv[k + 1]]) - pd
                let la = (a * a).sum().squareRoot(), lb = (b * b).sum().squareRoot(), lc = (c * c).sum().squareRoot()
                guard la > 1e-12 && lb > 1e-12 && lc > 1e-12 else { return false }
                let num = SkinMesher.dot(a, SkinMesher.cross(b, c))
                let den = la * lb * lc + SkinMesher.dot(a, b) * lc + SkinMesher.dot(b, c) * la + SkinMesher.dot(c, a) * lb
                omega += 2.0 * atan2(num, den)
            }
        }
        return abs(omega / (4.0 * .pi)) > 0.5
    }

    static func faceMetrics(_ f: [Int], _ pts: [D3]) -> (minAng: Double, maxAng: Double, aspect: Double, edges: [Double], normal: D3) {
        let c = f.count
        var edges: [Double] = [], minA = 180.0, maxA = 0.0
        var n = D3.zero
        for k in 0..<c {
            let o = pts[f[k]], a = pts[f[(k + 1) % c]] - o, b = pts[f[(k + c - 1) % c]] - o
            let la = (a * a).sum().squareRoot(), lb = (b * b).sum().squareRoot()
            edges.append(la)
            if la > 1e-12 && lb > 1e-12 {
                let ang = acos(max(-1.0, min(1.0, SkinMesher.dot(a, b) / (la * lb)))) * 180.0 / .pi
                minA = min(minA, ang); maxA = max(maxA, ang)
            } else { minA = 0 }
            n += SkinMesher.cross(pts[f[k]], pts[f[(k + 1) % c]])
        }
        let mn = edges.min() ?? 0, mx = edges.max() ?? 0
        return (minA, maxA, mn > 1e-12 ? mx / mn : .infinity, edges, SkinMesher.unit(n))
    }

    // MARK: Diagnostic probes

    func testProbeAll() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKIN_AA_PROBE"] == "1", "Set SKIN_AA_PROBE=1")

        // 1. Any-axis check on ZSkinJointChecks's 160 creatures (1 check turn + 3 extra turns).
        let trials = Self.zCheckTrials()
        var straightCount = 0, anyFailZ = 0, anyFail3 = 0
        var worstNonStraightZ: Float = 0, worstNonStraight3: Float = 0
        var rng3 = Rng(state: 0x2026_1218_aaaa)
        for item in trials {
            let g = item.graph, sz = Self.size(g), base = try g.polygons()
            let straight = Self.isStraightChain(g)
            if straight { straightCount += 1 }
            func check(_ turn: AxisTurn, _ move: V3, _ label: String) throws -> (ok: Bool, drift: Float) {
                let tg = Self.transformed(g) { turn.act($0) + move }
                let tc = try tg.polygons()
                var drift: Float = 0
                let same = tc.corners == base.corners && tc.vertexCount == base.vertexCount
                if same {
                    for (a, b) in zip(tc.positions, base.positions) {
                        drift = max(drift, length(a - (turn.act(b) + move)) / sz)
                    }
                } else { drift = .infinity }
                let ok = same && drift <= 1e-4
                if !ok && !straight {
                    let m0 = SkinMesher.mirror(of: g), m1 = SkinMesher.mirror(of: tg)
                    let p0 = g.points.map(D3.init), r0 = g.radii.map(Double.init)
                    let p1 = tg.points.map(D3.init)
                    let e0 = SkinMesher.eigenCovariance3D(points: p0, weights: r0)
                    let e1 = SkinMesher.eigenCovariance3D(points: p1, weights: r0)
                    print("P1 FAIL trial=\(item.trial) [\(label)] pts=\(g.points.count) oval=\(g.secondRadii != nil) same=\(same) f=\(base.faceCount)->\(tc.faceCount) drift=\(drift)")
                    print("  m0=\(m0.map { "ax\($0.axis) n=\($0.normal)" } ?? "nil")  m1=\(m1.map { "ax\($0.axis) n=\($0.normal)" } ?? "nil")")
                    if let m0, let m1 {
                        let expN = D3(turn.act(V3(m0.normal)))
                        print("  |dot(m1.n, R*m0.n)| = \(abs(SkinMesher.dot(m1.normal, SkinMesher.unit(expN))))  m0.map==m1.map: \(m0.map == m1.map)")
                    }
                    print("  e0.vals=\(e0.values)  e1.vals=\(e1.values)")
                    let gf0 = SkinMesher(g).graphFrame, gf1 = SkinMesher(tg).graphFrame
                    print("  gf0.x=\(gf0.x) y=\(gf0.y) z=\(gf0.z)")
                    print("  gf1.x=\(gf1.x) y=\(gf1.y) z=\(gf1.z)")
                    print("  R*gf0.x=\(turn.act(V3(gf0.x))) y=\(turn.act(V3(gf0.y))) z=\(turn.act(V3(gf0.z)))")
                }
                return (ok, drift)
            }
            let rZ = try check(item.turn, item.move, "Z")
            if !straight {
                if !rZ.ok { anyFailZ += 1 }
                else { worstNonStraightZ = max(worstNonStraightZ, rZ.drift) }
            }
            for k in 0..<3 {
                let t = rng3.axisTurn()
                let mv = V3(rng3.range(-5, 5), rng3.range(-5, 5), rng3.range(-5, 5)) * sz
                let rk = try check(t, mv, "R\(k)")
                if !straight {
                    if !rk.ok { anyFail3 += 1 }
                    else { worstNonStraight3 = max(worstNonStraight3, rk.drift) }
                }
            }
        }
        print("P1 summary: built=\(trials.count) straight=\(straightCount) nonStraight=\(trials.count - straightCount) failZ=\(anyFailZ) worstZ=\(worstNonStraightZ) fail3=\(anyFail3) worst3=\(worstNonStraight3)")

        // Print trial 114 details explicitly.
        if let t114 = trials.first(where: { $0.trial == 114 }) {
            print("P1 trial 114: pts=\(t114.graph.points) radii=\(t114.graph.radii) second=\(String(describing: t114.graph.secondRadii)) links=\(t114.graph.links)")
            let base = t114.graph
            let tg = Self.transformed(base) { t114.turn.act($0) + t114.move }
            let p1 = tg.points.map(D3.init), r0 = base.radii.map(Double.init), r2 = base.points.indices.map { Double(base.secondRadius(at: $0)) }
            let invSz = SkinMesher.invariantSize(points: p1, radii: r0, radii2: r2)
            let expN = SkinMesher.unit(D3(t114.turn.act(V3(1, 0, 0))))
            let e1 = SkinMesher.eigenCovariance3D(points: p1, weights: r0)
            print("  invSz=\(invSz) tol=\(1e-5 * invSz) expN=\(expN)")
            print("  e1.vecs dots with expN: \(abs(SkinMesher.dot(e1.vectors.0, expN))), \(abs(SkinMesher.dot(e1.vectors.1, expN))), \(abs(SkinMesher.dot(e1.vectors.2, expN)))")
            let m0 = SkinMesher.mirror(of: base)!
            for i in p1.indices {
                let j = m0.map[i]
                let s = p1.map { SkinMesher.dot($0, expN) }
                let c0 = 0.5 * (s.min()! + s.max()!)
                let q = p1[i] - expN * (2 * (SkinMesher.dot(p1[i], expN) - c0))
                let d = ((q - p1[j]) * (q - p1[j])).sum().squareRoot()
                print(String(format: "  i=%d map=%d reflectErr/invSz=%.3e", i, j, d / invSz))
            }
        }

        // 1b. Tilted-mirror detection tolerance across scales (off-plane point and on-plane point).
        let tilt = AxisTurn(axis: normalized(V3(0.4, 0.7, -0.5)), angle: 1.13)
        for scale: Float in [0.01, 1.0, 100.0] {
            let g0 = SkinGraph.figure
            let p0 = g0.points.map { D3($0 * scale) }, r0 = g0.radii.map { Double($0 * scale) }
            let invSz = SkinMesher.invariantSize(points: p0, radii: r0, radii2: r0)
            func bisect(_ idx: Int) -> Double {
                var lo: Double = 0, hi: Double = 1e-2
                for _ in 0..<40 {
                    let mid = 0.5 * (lo + hi)
                    var g = g0
                    g.points[idx].x += Float(mid * invSz / Double(scale))
                    let sg = SkinGraph(points: g.points.map { tilt.act($0 * scale) }, radii: g.radii.map { $0 * scale }, links: g.links)
                    if SkinMesher.mirror(of: sg) != nil { lo = mid } else { hi = mid }
                }
                return lo
            }
            print("P1 tilted-mirror tol (figure, scale=\(String(format: "%.2f", scale)), invSz=\(String(format: "%.4f", invSz))): offPlane=\(String(format: "%.3e", bisect(6))) onPlane=\(String(format: "%.3e", bisect(3)))")
        }

        // 2. Named graph hub details (every 3+-link joint, especially 4+).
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
            let mesher = SkinMesher(g)
            let cage = try g.polygons()
            let qs = try SkinMirrorAndTurnsTests.hubQualities(g)
            for q in qs {
                let isDetail = q.degree >= 4 || name == "branch" || (name == "figure" && q.joint == 0)
                if !isDetail {
                    let np = name.padding(toLength: 14, withPad: " ", startingAt: 0)
                    print("P2 \(np) j=\(String(format: "%2d", q.joint)) deg=\(q.degree) post(\(String(format: "%.1f°/%.2f", q.minAngleDeg, q.maxEdgeAspect))) f=\(q.faceCount)")
                    continue
                }
                let jj = try mesher.joint(q.joint)
                let corners = 4 * jj.rings.count
                let loc = jj.rings.flatMap { $0.corners.map { $0 - mesher.p[q.joint] } } + jj.extras.map { $0 - mesher.p[q.joint] }
                func tag(_ v: Int) -> String { v < corners ? "r\(v / 4)c\(v % 4)" : "e\(v - corners)" }
                var faceCursor = 0
                for prevJ in 0..<q.joint where mesher.neighbours[prevJ].count >= 3 {
                    let pj = try mesher.joint(prevJ)
                    faceCursor += pj.faces.count
                }
                let postPts = cage.positions.map(D3.init)
                let badPre = jj.faces.enumerated().map { (i, f) in (i, f, Self.faceMetrics(f, loc)) }
                    .filter { $0.2.minAng < 30 || $0.2.aspect > 4 }
                    .sorted { $0.2.minAng < $1.2.minAng }
                var badPost: [(Int, [Int], [Int], (minAng: Double, maxAng: Double, aspect: Double, edges: [Double], normal: D3))] = []
                for i in 0..<jj.faces.count {
                    let fv = cage.faceVertices(faceCursor + i)
                    let m = Self.faceMetrics(fv, postPts)
                    if m.minAng < 30 || m.aspect > 4 { badPost.append((i, jj.faces[i], fv, m)) }
                }
                badPost.sort { $0.3.minAng < $1.3.minAng }
                let minPre = jj.faces.map { SkinMesher.sharpest($0, loc) * 180 / .pi }.min() ?? 180
                let aspPre = jj.faces.map { Self.faceMetrics($0, loc).aspect }.max() ?? 1
                let np = name.padding(toLength: 14, withPad: " ", startingAt: 0)
                let pinStr = jj.pinnedExtraStart == Int.max ? "-1" : "\(jj.pinnedExtraStart)"
                let preStr = String(format: "%.1f°/%.2f", minPre, aspPre)
                let postStr = String(format: "%.1f°/%.2f", q.minAngleDeg, q.maxEdgeAspect)
                let minRStr = String(format: "%.3f", jj.minFacetRatio)
                let jStr = String(format: "%2d", q.joint)
                let extStr = String(format: "%2d", jj.extras.count)
                let fStr = String(format: "%2d", jj.faces.count)
                print("P2 \(np) j=\(jStr) deg=\(q.degree) ext=\(extStr)(pin@\(pinStr)) f=\(fStr) pre(\(preStr)) post(\(postStr)) badPre=\(badPre.count) badPost=\(badPost.count) minR=\(minRStr)")
                for (i, f, m) in badPre.prefix(4) {
                    let sameR = SkinMesher.hasThreeFromSameRing(f, rings: jj.rings.count)
                    let fStr = f.map(tag).joined(separator: ",")
                    let eStr = m.edges.map { String(format: "%.3f", $0) }.joined(separator: ",")
                    print("  PRE  f\(i) [\(fStr)] ang=\(String(format: "%.1f", m.minAng))°..\(String(format: "%.1f", m.maxAng))° asp=\(String(format: "%.2f", m.aspect)) sameR=\(sameR ? 1 : 0) e=\(eStr)")
                }
                for (i, lf, _, m) in badPost.prefix(6) {
                    let sameR = SkinMesher.hasThreeFromSameRing(lf, rings: jj.rings.count)
                    let fStr = lf.map(tag).joined(separator: ",")
                    let eStr = m.edges.map { String(format: "%.3f", $0) }.joined(separator: ",")
                    print("  POST f\(i) [\(fStr)] ang=\(String(format: "%.1f", m.minAng))°..\(String(format: "%.1f", m.maxAng))° asp=\(String(format: "%.2f", m.aspect)) sameR=\(sameR ? 1 : 0) e=\(eStr)")
                }
                if let wa = badPost.max(by: { $0.3.aspect < $1.3.aspect }) {
                    let fStr = wa.1.map(tag).joined(separator: ",")
                    let eStr = wa.3.edges.map { String(format: "%.3f", $0) }.joined(separator: ",")
                    print("  WASP f\(wa.0) [\(fStr)] ang=\(String(format: "%.1f", wa.3.minAng))° asp=\(String(format: "%.2f", wa.3.aspect)) e=\(eStr)")
                }
                // Print all base candidates (bare and box modes) when post quality is outside target.
                if q.degree >= 4 && (q.minAngleDeg < 30 || q.maxEdgeAspect > 4) {
                    for roll in [0.0, Double.pi / 4] {
                        guard let rs = mesher.rings(q.joint, roll: roll) else { continue }
                        let rLabel = roll == 0 ? "r0" : "r45"
                        func show(_ lbl: String, _ c: SkinMesher.Joint?) {
                            guard let c else { return }
                            let qStr = c.triangles == 0 ? String(format: "%.1f°/%.2f", c.quality.minAngle * 180 / .pi, c.quality.maxAspect) : "t\(c.triangles)"
                            let d = c.triangles == 0 ? mesher.deSliverHub(q.joint, c) : c
                            let dStr = (d.triangles == 0 && d.faces != c.faces) ? String(format: "->ds(%.1f°/%.2f,e%d)", d.quality.minAngle * 180 / .pi, d.quality.maxAspect, d.extras.count) : ""
                            print("  CAND \(rLabel) \(lbl): \(qStr)\(dStr) ext=\(c.extras.count) minR=\(String(format: "%.3f", c.minFacetRatio))")
                        }
                        show("bare", mesher.hub(q.joint, rs, extras: []))
                        show("b0", mesher.box(q.joint, rs, turn: 0, poles: false))
                        show("b45", mesher.box(q.joint, rs, turn: .pi / 4, poles: false))
                        show("b0p", mesher.box(q.joint, rs, turn: 0, poles: true))
                        show("b45p", mesher.box(q.joint, rs, turn: .pi / 4, poles: true))
                    }
                }
            }
        }

        // 2b. 1,200 random 5..16-link joints (same seed 1337 as SkinJointFixTests) and random trees.
        var srng = SkinJointFixTests.Rng(state: 1337)
        for deg in [3, 4] {
            for trial in 0..<400 { _ = SkinJointFixTests.randomStar(degree: deg, rng: &srng, mirrored: trial % 2 == 0, oval: (trial / 2) % 2 == 1) }
        }
        var starBuilt = 0, starMinAng = 180.0, starMaxAsp = 1.0, starNonQuad = 0, starSliverCount = 0
        var starWorstAngInfo = "", starWorstAspInfo = ""
        for deg in 5...16 {
            var built = 0, trials = 0, dMin = 180.0, dMax = 1.0, dSliv = 0
            while built < 100 && trials < 1200 {
                trials += 1
                let g = SkinJointFixTests.randomStar(degree: deg, rng: &srng, mirrored: trials % 2 == 0, oval: (trials / 2) % 2 == 1)
                guard let cage = try? g.polygons() else { continue }
                built += 1; starBuilt += 1
                if SkinJointFixTests.nonQuadCount(cage) > 0 { starNonQuad += 1 }
                let hq = try SkinMirrorAndTurnsTests.hubQualities(g)[0]
                if hq.minAngleDeg < dMin { dMin = hq.minAngleDeg }
                if hq.maxEdgeAspect > dMax { dMax = hq.maxEdgeAspect }
                if hq.minAngleDeg < 30 || hq.maxEdgeAspect > 4 { dSliv += 1; starSliverCount += 1 }
                if hq.minAngleDeg < starMinAng { starMinAng = hq.minAngleDeg; starWorstAngInfo = "deg=\(deg) t=\(trials)" }
                if hq.maxEdgeAspect > starMaxAsp { starMaxAsp = hq.maxEdgeAspect; starWorstAspInfo = "deg=\(deg) t=\(trials)" }
            }
            print(String(format: "P2 star deg=%2d: built=%d minAng=%5.1f° maxAsp=%6.2f sliver=%d", deg, built, dMin, dMax, dSliv))
        }
        print("P2 stars(5..16) total: built=\(starBuilt) nonQuad=\(starNonQuad) sliver=\(starSliverCount) worstAng=\(String(format: "%.2f", starMinAng))°(\(starWorstAngInfo)) worstAsp=\(String(format: "%.2f", starMaxAsp))(\(starWorstAspInfo))")

        // 2c. Random trees (seed 2026: 240 trees, and SkinWallTests 120 trees)
        var tBuilt = 0, tRefused = 0, tMin4 = 180.0, tMax4 = 1.0, tMin3 = 180.0, tMax3 = 1.0, tJoints4 = 0, tSliv4 = 0
        for g in SkinJointFixTests.seed2026Trees() {
            guard (try? g.polygons()) != nil else { tRefused += 1; continue }
            tBuilt += 1
            for hq in try SkinMirrorAndTurnsTests.hubQualities(g) {
                tMin3 = min(tMin3, hq.minAngleDeg); tMax3 = max(tMax3, hq.maxEdgeAspect)
                if hq.degree >= 4 {
                    tJoints4 += 1
                    tMin4 = min(tMin4, hq.minAngleDeg); tMax4 = max(tMax4, hq.maxEdgeAspect)
                    if hq.minAngleDeg < 30 || hq.maxEdgeAspect > 4 { tSliv4 += 1 }
                }
            }
        }
        print(String(format: "P2 seed2026 trees: built=%d refused=%d deg4+joints=%d sliver=%d minAng4=%.2f° maxAsp4=%.2f (all3+: %.2f°/%.2f)",
                     tBuilt, tRefused, tJoints4, tSliv4, tMin4, tMax4, tMin3, tMax3))

        var wState: UInt64 = 0x9E3779B97F4A7C15
        func wNext() -> Float { wState = wState &* 6364136223846793005 &+ 1442695040888963407; return Float(wState >> 40) / Float(1 << 24) }
        var wBuilt = 0, wRefused = 0, wMin4 = 180.0, wMax4 = 1.0, wMin3 = 180.0, wMax3 = 1.0
        for _ in 0..<120 {
            let count = 2 + Int(wNext() * 14)
            var points: [V3] = [.zero], links: [[Int]] = [], radii: [Float] = [0.05 + wNext() * 0.1]
            for i in 1..<count {
                let parent = Int(wNext() * Float(i))
                var dir = V3(wNext() * 2 - 1, wNext() * 2 - 1, wNext() * 2 - 1)
                if length(dir) < 0.1 { dir = V3(0, 1, 0) }
                points.append(points[parent] + normalized(dir) * (0.3 + wNext() * 0.5))
                radii.append(0.03 + wNext() * 0.1); links.append([parent, i])
            }
            let g = SkinGraph(points: points, radii: radii, links: links)
            guard (try? g.polygons()) != nil else { wRefused += 1; continue }
            wBuilt += 1
            for hq in try SkinMirrorAndTurnsTests.hubQualities(g) {
                wMin3 = min(wMin3, hq.minAngleDeg); wMax3 = max(wMax3, hq.maxEdgeAspect)
                if hq.degree >= 4 { wMin4 = min(wMin4, hq.minAngleDeg); wMax4 = max(wMax4, hq.maxEdgeAspect) }
            }
        }
        print(String(format: "P2 wall120 trees: built=%d refused=%d minAng4=%.2f° maxAsp4=%.2f (all3+: %.2f°/%.2f)",
                     wBuilt, wRefused, wMin4, wMax4, wMin3, wMax3))

        // 3. Flat-ended figure skeleton & bone-heat weights (cage and subdivided).
        let fig = Self.flatEndedFigure()
        let rig = try fig.skeleton()
        let cage = try fig.polygons()
        let smooth = try cage.subdivided(levels: 2)
        let world = rig.restWorld
        print("P3 flat-ended figure skeleton (joints=\(rig.joints.count)):")
        for (i, j) in rig.joints.enumerated() {
            let head = world[i].t
            let tail = j.tail.map { world[i].point($0) }
            let inCageH = Self.pointInsideClosedMesh(head, cage)
            let inSubH = Self.pointInsideClosedMesh(head, smooth)
            let inCageT = tail.map { Self.pointInsideClosedMesh($0, cage) } ?? true
            let inSubT = tail.map { Self.pointInsideClosedMesh($0, smooth) } ?? true
            let isFlat = ["neck", "sleeve.L", "sleeve.R"].contains(j.name)
            if isFlat || !inCageH || !inSubH || !inCageT || !inSubT {
                print("  joint \(j.name) (parent=\(j.parent ?? "nil")) head=\(head) tail=\(String(describing: tail)) inCage=\(inCageH)/\(inCageT) inSub=\(inSubH)/\(inSubT)")
            }
        }
        for (label, mesh) in [("cage", cage), ("sub2", smooth)] {
            let (table, report) = try AutoWeights(method: .heat).weights(cage: mesh, skeleton: rig)
            print("P3 heat(\(label)): \(report)")
            for (endIdx, endName) in [(2, "neck"), (4, "sleeve.L"), (6, "sleeve.R")] {
                let ji = rig.index(of: endName)!
                let pt = fig.points[endIdx], nb = fig.neighbours(of: endIdx)[0]
                let isSub = label == "sub2"
                let ring = Self.flatEndOneRingVertices(in: mesh, tip: pt, parent: fig.points[nb], radius: fig.radii[endIdx], isSubdivided: isSub, expand: isSub)
                let cap = Self.flatEndOneRingVertices(in: mesh, tip: pt, parent: fig.points[nb], radius: fig.radii[endIdx], isSubdivided: isSub, expand: false)
                let ws = ring.map { table[$0, ji] }
                let cws = cap.map { table[$0, ji] }
                let allWs = (0..<mesh.vertexCount).map { table[$0, ji] }
                let capStr = String(format: "%.3f..%.3f", cws.min() ?? -1, cws.max() ?? -1)
                let ringStr = String(format: "%.3f..%.3f", ws.min() ?? -1, ws.max() ?? -1)
                let maxStr = String(format: "%.3f", allWs.max() ?? 0)
                print("  \(label) \(endName): cap=\(cap.count)(\(capStr)) ring=\(ring.count)(\(ringStr)) maxAll=\(maxStr)")
            }
        }
        // Per-joint timing breakdown on figureFingers and spider.
        let clock = ContinuousClock()
        for (name, g) in [("figureFingers", SkinSamples.figure(fingers: true)), ("spider", SkinSamples.spider())] {
            _ = try g.polygons()
            let t0 = clock.now
            let m = SkinMesher(g)
            let t1 = clock.now
            var parts: [String] = []
            for j in 0..<m.p.count where m.neighbours[j].count >= 3 {
                if let mir = m.mirror, mir.map[j] < j { continue }
                let a = clock.now
                let jj = try m.joint(j)
                let b = clock.now
                let d = a.duration(to: b).components
                let ms = Double(d.seconds) * 1e3 + Double(d.attoseconds) / 1e15
                parts.append("j\(j)(d\(jj.rings.count))=\(String(format: "%.2f", ms))ms")
            }
            let d0 = t0.duration(to: t1).components
            let initMs = Double(d0.seconds) * 1e3 + Double(d0.attoseconds) / 1e15
            print("P2 TIME \(name): init=\(String(format: "%.2f", initMs))ms \(parts.joined(separator: " "))")
        }
    }

    /// Returns vertices on the flat end cap face (and its 1-ring of vertices on the subdivided mesh).
    static func flatEndOneRingVertices(in mesh: PolyMesh, tip: V3, parent: V3, radius: Float, isSubdivided: Bool, expand: Bool = true) -> [Int] {
        let axis = normalized(tip - parent)
        let linkLen = length(tip - parent)
        // Find faces whose centroid is near the tip plane and whose normal points along `axis`.
        var capVerts = Set<Int>()
        for f in 0..<mesh.faceCount {
            let fv = mesh.faceVertices(f)
            let c = fv.reduce(V3.zero) { $0 + mesh.positions[$1] } / Float(fv.count)
            let along = dot(c - parent, axis)
            let radial = length((c - parent) - axis * along)
            let alongMin = isSubdivided ? linkLen * 0.88 : linkLen * 0.80
            let radMax = isSubdivided ? radius * 1.15 : radius * 2.2
            guard along > alongMin, radial < radMax, dot(mesh.faceNormal(f), axis) > 0.85 else { continue }
            for v in fv { capVerts.insert(v) }
        }
        if expand {
            var ring = capVerts
            for v in capVerts { for nb in mesh.neighbors(v) { ring.insert(nb) } }
            return ring.sorted()
        }
        return capVerts.sorted()
    }

    // MARK: Permanent regression tests

    /// Part 1: every non-straight random creature in the 160-trial generator (plus the named graphs)
    /// keeps the exact face layout (`corners`) and every cage vertex within 1e-4 of graph size under
    /// arbitrary 3D rotations and shifts, including exact covariance eigenvalue ties and tilted mirrors.
    /// Also verifies the tilted-mirror tolerance (`1e-5 * invariantSize`) across scales and the
    /// documented straight-chain roll rule (plus locking roll with a slight third-point offset).
    func testAnyAxisRotationAndTiltedMirrorInvariance() throws {
        let trials = Self.zCheckTrials()
        var nonStraightCount = 0, straightCount = 0
        var rng = Rng(state: 0x2026_1218_aaaa)
        for item in trials {
            let g = item.graph, sz = Self.size(g), base = try g.polygons()
            if Self.isStraightChain(g) { straightCount += 1; continue }
            nonStraightCount += 1
            var checks: [(String, AxisTurn, V3)] = [("Z", item.turn, item.move)]
            for k in 0..<3 {
                let mv = V3(rng.range(-5, 5), rng.range(-5, 5), rng.range(-5, 5)) * sz
                checks.append(("R\(k)", rng.axisTurn(), mv))
            }
            for (label, turn, move) in checks {
                let tg = Self.transformed(g) { turn.act($0) + move }
                let tc = try tg.polygons()
                XCTAssertEqual(tc.corners, base.corners, "trial \(item.trial) [\(label)] topology changed")
                XCTAssertEqual(tc.vertexCount, base.vertexCount, "trial \(item.trial) [\(label)] vertex count changed")
                var drift: Float = 0
                for (a, b) in zip(tc.positions, base.positions) {
                    drift = max(drift, length(a - (turn.act(b) + move)) / sz)
                }
                XCTAssertLessThanOrEqual(drift, 1e-4, "trial \(item.trial) [\(label)] drift \(drift)")
            }
        }
        XCTAssertGreaterThanOrEqual(trials.count, 155)
        XCTAssertEqual(straightCount, 4)
        XCTAssertGreaterThanOrEqual(nonStraightCount, 150)

        // Named graphs under 3 random 3D rotations and shifts.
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
            for k in 0..<3 {
                let turn = rng.axisTurn()
                let move = V3(rng.range(-4, 4), rng.range(-4, 4), rng.range(-4, 4)) * sz
                let tc = try Self.transformed(g) { turn.act($0) + move }.polygons()
                XCTAssertEqual(tc.corners, base.corners, "\(name) rot3D[\(k)] topology changed")
                for (a, b) in zip(tc.positions, base.positions) {
                    XCTAssertLessThanOrEqual(length(a - (turn.act(b) + move)) / sz, 1e-4, "\(name) rot3D[\(k)] drift")
                }
            }
        }

        // Exact covariance eigenvalue tie (square/octahedral-like 4-arm star in XZ plus spine along Y)
        // and multi-plane equilateral triangle tie: mirror must stay detected and identical when tilted.
        let star = SkinGraph(
            points: [.zero, V3(1, 0, 0), V3(-1, 0, 0), V3(0, 0, 1), V3(0, 0, -1), V3(0, 1, 0)],
            radii: [0.15, 0.08, 0.08, 0.08, 0.08, 0.08],
            links: [[0, 1], [0, 2], [0, 3], [0, 4], [0, 5]]
        )
        let starTilt = AxisTurn(axis: normalized(V3(0.3, -0.8, 0.5)), angle: 1.05)
        let starTilted = Self.transformed(star) { starTilt.act($0) + V3(2, -1, 3) }
        XCTAssertNotNil(SkinMesher.mirror(of: starTilted), "tied-eigenvalue star must keep tilted mirror")
        let sBase = try star.polygons(), sTilt = try starTilted.polygons(), sSz = Self.size(star)
        XCTAssertEqual(sTilt.corners, sBase.corners)
        for (a, b) in zip(sTilt.positions, sBase.positions) {
            XCTAssertLessThanOrEqual(length(a - (starTilt.act(b) + V3(2, -1, 3))) / sSz, 1e-4)
        }

        let r3: Float = Float(3.0).squareRoot() * 0.5
        let tri = SkinGraph(
            points: [.zero, V3(0, 1, 0), V3(-r3, -0.5, 0), V3(r3, -0.5, 0)],
            radii: [0.12, 0.06, 0.06, 0.06],
            links: [[0, 1], [0, 2], [0, 3]]
        )
        let triBase = try tri.polygons(), triSz = Self.size(tri)
        for k in 0..<4 {
            let turn = rng.axisTurn()
            let move = V3(rng.range(-2, 2), rng.range(-2, 2), rng.range(-2, 2))
            let tc = try Self.transformed(tri) { turn.act($0) + move }.polygons()
            XCTAssertEqual(tc.corners, triBase.corners, "equilateral tri rot[\(k)] topology changed")
            for (a, b) in zip(tc.positions, triBase.positions) {
                XCTAssertLessThanOrEqual(length(a - (turn.act(b) + move)) / triSz, 1e-4)
            }
        }

        // Tilted-mirror tolerance is relative to invariantSize: 1e-5 for an off-plane point, 0.5e-5 for on-plane.
        let tilt = AxisTurn(axis: normalized(V3(0.4, 0.7, -0.5)), angle: 1.13)
        for scale: Float in [0.01, 1.0, 100.0] {
            let g0 = SkinGraph.figure
            let p0 = g0.points.map { D3($0 * scale) }, r0 = g0.radii.map { Double($0 * scale) }
            let invSz = SkinMesher.invariantSize(points: p0, radii: r0, radii2: r0)
            func hasMirror(_ idx: Int, _ frac: Double) -> Bool {
                var g = g0
                g.points[idx].x += Float(frac * invSz / Double(scale))
                let sg = SkinGraph(points: g.points.map { tilt.act($0 * scale) }, radii: g.radii.map { $0 * scale }, links: g.links)
                return SkinMesher.mirror(of: sg) != nil
            }
            XCTAssertTrue(hasMirror(6, 5e-6), "scale \(scale) off-plane 5e-6 should be mirrored")
            XCTAssertFalse(hasMirror(6, 2e-5), "scale \(scale) off-plane 2e-5 should not be mirrored")
            XCTAssertTrue(hasMirror(3, 2.5e-6), "scale \(scale) on-plane 2.5e-6 should be mirrored")
            XCTAssertFalse(hasMirror(3, 1e-5), "scale \(scale) on-plane 1e-5 should not be mirrored")
        }

        // Straight-chain roll rule: upright and tilted sticks follow world +X (|axis.x| < 0.7) else +Y,
        // and adding a third point offset by 1% of length locks the roll across arbitrary 3D turns.
        for (ax, r0, r1) in [
            (normalized(V3(0.2, 0.9, 0.3)), Float(0.2), Float(0.1)),
            (normalized(V3(0.2, 0.9, 0.3)), Float(0.2), Float(0.2)),
            (normalized(V3(0.9, 0.3, 0.2)), Float(0.2), Float(0.1)),
            (normalized(V3(0.9, 0.3, 0.2)), Float(0.2), Float(0.2)),
        ] {
            let stick = SkinGraph(points: [.zero, ax], radii: [r0, r1], links: [[0, 1]])
            let m = SkinMesher(stick)
            let n = m.mirror?.normal ?? m.graphFrame.y
            let ref = abs(n.x) < 0.7 ? D3(1, 0, 0) : D3(0, 1, 0)
            let expB1 = SkinMesher.unit(ref - n * SkinMesher.dot(ref, n))
            let gotB1 = m.mirror != nil ? m.graphFrame.y : m.graphFrame.x
            XCTAssertGreaterThan(abs(SkinMesher.dot(gotB1, expB1)), 1.0 - 1e-6, "straight-chain roll rule mismatch")
        }
        let bentStick = SkinGraph(
            points: [V3(0, 0, 0), V3(0, 0.5, 0.01), V3(0, 1, 0)],
            radii: [0.2, 0.2, 0.2], links: [[0, 1], [1, 2]],
            secondRadii: [0.08, 0.08, 0.08]
        )
        let bentBase = try bentStick.polygons(), bentSz = Self.size(bentStick)
        for k in 0..<5 {
            let turn = rng.axisTurn()
            let move = V3(rng.range(-2, 2), rng.range(-2, 2), rng.range(-2, 2))
            let tc = try Self.transformed(bentStick) { turn.act($0) + move }.polygons()
            XCTAssertEqual(tc.corners, bentBase.corners, "bentStick rot[\(k)] topology changed")
            for (a, b) in zip(tc.positions, bentBase.positions) {
                XCTAssertLessThanOrEqual(length(a - (turn.act(b) + move)) / bentSz, 1e-4)
            }
        }
    }

    /// Part 2: named-graph hub quads stay all-quad, closed, Euler 2, positive-volume, deterministic,
    /// and exact-mirror (<= 1e-5 of size), meeting 30 degrees / aspect 4.0 wherever geometrically
    /// reachable (and staying within documented tight bounds on remaining hubs), and random trees
    /// keep building without extra refusals or worse worst-case hub quality than baseline.
    func testNamedHubQuadQualityAndDeterminism() throws {
        // (name, graph, mirroredX, [(joint, minAngleDeg, maxEdgeAspect)])
        let cases: [(String, SkinGraph, Bool, [(Int, Double, Double)])] = [
            ("figure", SkinGraph.figure, true, [(0, 30.0, 4.0), (1, 27.0, 4.0)]),
            ("figureFingers", SkinSamples.figure(fingers: true), true, [(0, 30.0, 4.0), (1, 27.0, 4.6), (7, 20.0, 4.0), (25, 20.0, 4.0)]),
            ("hand", SkinSamples.hand(), false, [(1, 30.0, 4.0)]),
            ("animal", SkinSamples.animal(), true, [(0, 19.0, 15.0), (2, 30.0, 4.0)]),
            ("tree", SkinWallTests.tree(), false, [(1, 30.0, 4.8)]),
            ("spider", SkinSamples.spider(), true, [(0, 29.0, 4.10)]),
            ("branch", SkinSamples.branch(), false, [(1, 20.0, 4.5), (2, 25.0, 4.5), (3, 30.0, 4.0)]),
        ]
        for (name, g, mirroredX, bounds) in cases {
            let cage = try g.polygons()
            assertManifold(cage, closed: true, euler: 2)
            XCTAssertTrue((0..<cage.faceCount).allSatisfy { cage.face($0).count == 4 }, "\(name) non-quad")
            XCTAssertGreaterThan(cage.volume, 0, "\(name) volume")
            let again = try g.polygons()
            XCTAssertEqual(again.positions, cage.positions, "\(name) positions nondeterministic")
            XCTAssertEqual(again.corners, cage.corners, "\(name) corners nondeterministic")
            if mirroredX {
                let gap = SkinMirrorAndTurnsTests.mirrorGap(cage).gap / Self.size(g)
                XCTAssertLessThanOrEqual(gap, 1e-5, "\(name) mirror gap \(gap)")
            }
            let qs = try SkinMirrorAndTurnsTests.hubQualities(g)
            for (j, loAng, hiAsp) in bounds {
                let q = try XCTUnwrap(qs.first(where: { $0.joint == j }), "\(name) missing hub j=\(j)")
                XCTAssertGreaterThanOrEqual(q.minAngleDeg, loAng, "\(name) j=\(j) minAngle \(q.minAngleDeg)° < \(loAng)°")
                XCTAssertLessThanOrEqual(q.maxEdgeAspect, hiAsp, "\(name) j=\(j) maxAspect \(q.maxEdgeAspect) > \(hiAsp)")
            }
        }

        // Random trees (seed 2026: 240 trees, baseline 215 built / 25 refused, deg4+ 0.44° / 66.11;
        // SkinWallTests 120 trees: baseline 111 built / 9 refused, deg4+ 1.71° / 48.41).
        var sBuilt = 0, sRefused = 0, sMin4 = 180.0, sMax4 = 1.0
        for g in SkinJointFixTests.seed2026Trees() {
            guard let cage = try? g.polygons() else { sRefused += 1; continue }
            sBuilt += 1
            XCTAssertTrue((0..<cage.faceCount).allSatisfy { cage.face($0).count == 4 })
            for hq in try SkinMirrorAndTurnsTests.hubQualities(g) where hq.degree >= 4 {
                sMin4 = min(sMin4, hq.minAngleDeg)
                sMax4 = max(sMax4, hq.maxEdgeAspect)
            }
        }
        XCTAssertGreaterThanOrEqual(sBuilt, 215)
        XCTAssertLessThanOrEqual(sRefused, 25)
        XCTAssertGreaterThanOrEqual(sMin4, 0.44)
        XCTAssertLessThanOrEqual(sMax4, 66.11)

        var wState: UInt64 = 0x9E3779B97F4A7C15
        func wNext() -> Float { wState = wState &* 6364136223846793005 &+ 1442695040888963407; return Float(wState >> 40) / Float(1 << 24) }
        var wBuilt = 0, wRefused = 0, wMin4 = 180.0, wMax4 = 1.0
        for _ in 0..<120 {
            let count = 2 + Int(wNext() * 14)
            var points: [V3] = [.zero], links: [[Int]] = [], radii: [Float] = [0.05 + wNext() * 0.1]
            for i in 1..<count {
                let parent = Int(wNext() * Float(i))
                var dir = V3(wNext() * 2 - 1, wNext() * 2 - 1, wNext() * 2 - 1)
                if length(dir) < 0.1 { dir = V3(0, 1, 0) }
                points.append(points[parent] + normalized(dir) * (0.3 + wNext() * 0.5))
                radii.append(0.03 + wNext() * 0.1); links.append([parent, i])
            }
            let g = SkinGraph(points: points, radii: radii, links: links)
            guard let cage = try? g.polygons() else { wRefused += 1; continue }
            wBuilt += 1
            XCTAssertTrue((0..<cage.faceCount).allSatisfy { cage.face($0).count == 4 })
            for hq in try SkinMirrorAndTurnsTests.hubQualities(g) where hq.degree >= 4 {
                wMin4 = min(wMin4, hq.minAngleDeg)
                wMax4 = max(wMax4, hq.maxEdgeAspect)
            }
        }
        XCTAssertGreaterThanOrEqual(wBuilt, 111)
        XCTAssertLessThanOrEqual(wRefused, 9)
        XCTAssertGreaterThanOrEqual(wMin4, 1.71)
        XCTAssertLessThanOrEqual(wMax4, 48.41)
    }

    /// Part 3: flat-end skeleton joints and tails lie strictly inside both the cage and the
    /// twice-subdivided surface, receive > 0.5 bone-heat weight on every flat-end cap/1-ring
    /// vertex, stay normalized and mirrored, and move those vertices when posed.
    func testFlatEndSkeletonJointsStayInsideAndReceiveHeatWeight() throws {
        let fig = Self.flatEndedFigure()
        let rig = try fig.skeleton()
        let cage = try fig.polygons()
        let smooth = try cage.subdivided(levels: 2)
        let cageTree = SurfaceTree(cage), subTree = SurfaceTree(smooth)
        let world = rig.restWorld
        let flatNames: Set<String> = ["neck", "sleeve.L", "sleeve.R"]
        for (i, j) in rig.joints.enumerated() {
            let head = world[i].t
            let clearance: Float = flatNames.contains(j.name) ? 1e-3 : 1e-4
            XCTAssertTrue(Self.pointInsideClosedMesh(head, cage), "\(j.name) head outside cage")
            XCTAssertTrue(Self.pointInsideClosedMesh(head, smooth), "\(j.name) head outside sub2")
            XCTAssertGreaterThan(cageTree.closest(to: head)!.distance, clearance, "\(j.name) head on cage wall")
            XCTAssertGreaterThan(subTree.closest(to: head)!.distance, clearance, "\(j.name) head on sub2 wall")
            if let t = j.tail {
                let tail = world[i].point(t)
                XCTAssertTrue(Self.pointInsideClosedMesh(tail, cage), "\(j.name) tail outside cage")
                XCTAssertTrue(Self.pointInsideClosedMesh(tail, smooth), "\(j.name) tail outside sub2")
                XCTAssertGreaterThan(cageTree.closest(to: tail)!.distance, clearance, "\(j.name) tail on cage wall")
                XCTAssertGreaterThan(subTree.closest(to: tail)!.distance, clearance, "\(j.name) tail on sub2 wall")
            }
        }

        // Also check a 2-point bar with both ends flat (root is a flat end) and one end flat.
        for flats in [[0, 1], [1], [0]] {
            let bar = SkinGraph(points: [V3(0, 0, 0), V3(0, 1, 0)], radii: [0.2, 0.2], links: [[0, 1]], flatEnds: flats)
            let br = try bar.skeleton(), bc = try bar.polygons(), bs = try bc.subdivided(levels: 2)
            let bw = br.restWorld
            for (i, j) in br.joints.enumerated() {
                XCTAssertTrue(Self.pointInsideClosedMesh(bw[i].t, bc), "bar \(flats) \(j.name) head outside cage")
                XCTAssertTrue(Self.pointInsideClosedMesh(bw[i].t, bs), "bar \(flats) \(j.name) head outside sub2")
                if let t = j.tail {
                    XCTAssertTrue(Self.pointInsideClosedMesh(bw[i].point(t), bc), "bar \(flats) \(j.name) tail outside cage")
                    XCTAssertTrue(Self.pointInsideClosedMesh(bw[i].point(t), bs), "bar \(flats) \(j.name) tail outside sub2")
                }
            }
        }

        // Bone-heat weights on both cage and subdivided surface: normalized, <= 4 influences,
        // mirrored across x = 0, deterministic, and flat-end 1-ring vertices get most weight from that bone.
        for (label, mesh) in [("cage", cage), ("sub2", smooth)] {
            let (table, report) = try AutoWeights(method: .heat).weights(cage: mesh, skeleton: rig)
            let (again, _) = try AutoWeights(method: .heat).weights(cage: mesh, skeleton: rig)
            XCTAssertEqual(report.joints, rig.joints.count, "\(label) all joints must receive weight")
            XCTAssertEqual(report.hidden, 0, "\(label) no hidden vertices")
            XCTAssertEqual(report.fallback, 0, "\(label) no fallback vertices")
            XCTAssertEqual(table.unweighted, 0, "\(label) no unweighted vertices")
            for v in 0..<mesh.vertexCount {
                XCTAssertEqual(table.total(v), 1, accuracy: 1e-5, "\(label) v\(v) sum != 1")
                XCTAssertLessThanOrEqual(table.joints.indices.filter { table[v, $0] > 0 }.count, 4)
                for j in table.joints.indices { XCTAssertEqual(table[v, j], again[v, j]) }
            }
            for (endIdx, endName) in [(2, "neck"), (4, "sleeve.L"), (6, "sleeve.R")] {
                let ji = try XCTUnwrap(rig.index(of: endName))
                let nb = fig.neighbours(of: endIdx)[0]
                let isSub = label == "sub2"
                let ring = Self.flatEndOneRingVertices(in: mesh, tip: fig.points[endIdx], parent: fig.points[nb],
                                                       radius: fig.radii[endIdx], isSubdivided: isSub, expand: isSub)
                let cap = Self.flatEndOneRingVertices(in: mesh, tip: fig.points[endIdx], parent: fig.points[nb],
                                                      radius: fig.radii[endIdx], isSubdivided: isSub, expand: false)
                XCTAssertFalse(cap.isEmpty, "\(label) \(endName) missing cap")
                XCTAssertFalse(ring.isEmpty, "\(label) \(endName) missing cap ring")
                let capMin = cap.map { table[$0, ji] }.min() ?? 0
                let ringMean = ring.map { table[$0, ji] }.reduce(0, +) / Float(ring.count)
                XCTAssertGreaterThan(capMin, 0.5, "\(label) \(endName) flat-cap vertex weight \(capMin) <= 0.5")
                XCTAssertGreaterThan(ringMean, 0.5, "\(label) \(endName) flat-end 1-ring mean weight \(ringMean) <= 0.5")
            }
            let sL = try XCTUnwrap(rig.index(of: "sleeve.L")), sR = try XCTUnwrap(rig.index(of: "sleeve.R"))
            for (v, pos) in mesh.positions.enumerated() where table[v, sL] > 0.1 {
                let twin = try XCTUnwrap(mesh.positions.firstIndex { length($0 - V3(-pos.x, pos.y, pos.z)) < 1e-4 })
                XCTAssertEqual(table[v, sL], table[twin, sR], accuracy: 1e-4, "\(label) sleeve weights not mirrored")
            }
        }

        // Posing each flat-end bone through the real binding pipeline moves its flat-end vertices.
        let game = Game(terrain: false)
        var recipe = ShapeRecipe(kind: "skin", edits: [PolyEdit(kind: "subdivide", count: 2)])
        recipe.skin = fig
        try game.modelShape(recipe, as: "body")
        try game.setSkeleton(rig, named: "rig")
        _ = try game.bind(shape: "body", to: "rig", as: "bound", weights: AutoWeights(method: .heat))
        try game.upsert(Entity(id: "hero", mesh: "bound", position: .zero))
        let restCage = try XCTUnwrap(game.presentedCage(of: "hero"))
        func curve(_ v: Double) -> Curve { Curve(keys: [CurveKey(tick: 0, value: v, interpolation: .linear)]) }
        for (endIdx, endName, rot) in [(2, "neck", [0.0, 0.9, 0.5]), (4, "sleeve.L", [0.0, 0.9, 0.6]), (6, "sleeve.R", [0.0, 0.9, -0.6])] {
            try game.setPoseClip(PoseClip(model: "bound", duration: 1, joints: [
                JointCurves(joint: endName, rotation: rot.map(curve)),
            ]), named: "Pose")
            var hero = try XCTUnwrap(game.entities["hero"])
            hero.animation = "Pose"
            try game.upsert(hero)
            let posedCage = try XCTUnwrap(game.presentedCage(of: "hero"))
            let nb = fig.neighbours(of: endIdx)[0]
            let ring = Self.flatEndOneRingVertices(in: restCage, tip: fig.points[endIdx], parent: fig.points[nb],
                                                   radius: fig.radii[endIdx], isSubdivided: false, expand: false)
            XCTAssertFalse(ring.isEmpty)
            let maxMove = ring.map { length(posedCage.positions[$0] - restCage.positions[$0]) }.max() ?? 0
            XCTAssertGreaterThan(maxMove, 0.02, "posing \(endName) moved its flat end only \(maxMove) m")
        }
    }

    func testRenderPictures() throws {
        guard let dir = ProcessInfo.processInfo.environment["SKIN_AA_PICTURES"] else {
            throw XCTSkip("Set SKIN_AA_PICTURES to a folder")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let prefix = ProcessInfo.processInfo.environment["SKIN_AA_PREFIX"] ?? ""
        let tile = 480

        func saveStrip(_ name: String, _ items: [(PolyMesh, PolyMesh, QuadSketch.Look, (low: V3, high: V3)?)]) throws {
            var sk = QuadSketch(width: items.count * tile, height: tile)
            var clay = [UInt8](repeating: 245, count: items.count * tile * tile * 3)
            for (i, (c, s, look, bOverride)) in items.enumerated() {
                let b = bOverride ?? c.bounds
                sk.aim(look, at: b, x: i * tile, y: 0, width: tile, height: tile)
                sk.draw(c, edges: true)
                let panel = SkinJointFixTests.renderSmoothClayTile(s, look: look, bounds: b, tile: tile)
                for y in 0..<tile {
                    for x in 0..<tile {
                        let src = (y * tile + x) * 3, dst = (y * items.count * tile + i * tile + x) * 3
                        clay[dst] = panel[src]; clay[dst + 1] = panel[src + 1]; clay[dst + 2] = panel[src + 2]
                    }
                }
            }
            let cURL = folder.appendingPathComponent("\(prefix)\(name)-cage.png")
            let lURL = folder.appendingPathComponent("\(prefix)\(name)-clay.png")
            try sk.png().write(to: cURL)
            try HDRFrame.png(width: items.count * tile, height: tile, rgb: clay, compress: true).write(to: lURL)
            print("AAPIC \(cURL.path)")
            print("AAPIC \(lURL.path)")
        }

        // 1. Trial 114 upright and turned (turned back so they line up).
        if let t114 = Self.zCheckTrials().first(where: { $0.trial == 114 }) {
            let g = t114.graph
            let c0 = try g.polygons(), s0 = try c0.subdivided(levels: 2)
            let tg = Self.transformed(g) { t114.turn.act($0) + t114.move }
            let ctRaw = try tg.polygons(), stRaw = try ctRaw.subdivided(levels: 2)
            let inv = t114.turn.inverse
            let c1 = try Self.transformMesh(ctRaw) { inv.act($0 - t114.move) }
            let s1 = try Self.transformMesh(stRaw) { inv.act($0 - t114.move) }
            let b = c0.bounds
            try saveStrip("trial114", [
                (c0, s0, QuadSketch.Look(0.35, 0.2), b),
                (c1, s1, QuadSketch.Look(0.35, 0.2), b),
                (c0, s0, QuadSketch.Look(0.0, 0.05), b),
                (c1, s1, QuadSketch.Look(0.0, 0.05), b),
            ])
        }

        // 2. figureFingers palm (and chest).
        let ff = SkinSamples.figure(fingers: true)
        let ffC = try ff.polygons(), ffS = try ffC.subdivided(levels: 2)
        let palm = ff.points[7]
        let palmLooks = [
            QuadSketch.Look(-0.8, 0.85, target: palm + V3(-0.04, -0.02, 0.01), span: 0.28),
            QuadSketch.Look(-0.8, -0.85, target: palm + V3(-0.04, -0.02, 0.01), span: 0.28),
            QuadSketch.Look(0.4, 0.25, target: ff.points[1], span: 0.95),
        ]
        try saveStrip("figureFingers-palm", palmLooks.map { (ffC, ffS, $0, nil) })

        // 3. animal joint 0 (hips) from rear/side/3q.
        let ani = SkinSamples.animal()
        let aniC = try ani.polygons(), aniS = try aniC.subdivided(levels: 2)
        let hip = ani.points[0]
        try saveStrip("animal-j0", [
            (aniC, aniS, QuadSketch.Look(.pi + 0.35, 0.25, target: hip, span: 1.0), nil),
            (aniC, aniS, QuadSketch.Look(.pi, 0.05, target: hip, span: 1.0), nil),
            (aniC, aniS, QuadSketch.Look(.pi / 2, 0.15, target: hip + V3(0, 0, 0.15), span: 1.15), nil),
        ])

        // 4. Flat-ended figure rest and posed (neck bent, sleeves bent).
        let flat = Self.flatEndedFigure()
        let rig = try flat.skeleton()
        let game = Game(terrain: false)
        var recipe = ShapeRecipe(kind: "skin", edits: [PolyEdit(kind: "subdivide", count: 2)])
        recipe.skin = flat
        try game.modelShape(recipe, as: "body")
        try game.setSkeleton(rig, named: "rig")
        _ = try game.bind(shape: "body", to: "rig", as: "bound", weights: AutoWeights(method: .heat))
        try game.upsert(Entity(id: "hero", mesh: "bound", position: .zero))
        let modelPart = try XCTUnwrap(game.model("bound")?.parts.first?.mesh)
        // Weld render vertices by rest position so smooth clay normals stay continuous across UV seams.
        var keyToWelded: [SIMD3<Int>: Int] = [:]
        var remap = [Int](repeating: 0, count: modelPart.vertices.count)
        var weldedSource: [Int] = []
        for (i, v) in modelPart.vertices.enumerated() {
            let k = SIMD3<Int>(Int((v.position.x * 1e4).rounded()), Int((v.position.y * 1e4).rounded()), Int((v.position.z * 1e4).rounded()))
            if let existing = keyToWelded[k] {
                remap[i] = existing
            } else {
                let id = weldedSource.count
                keyToWelded[k] = id
                weldedSource.append(i)
                remap[i] = id
            }
        }
        var triFaces: [[Int]] = []
        triFaces.reserveCapacity(modelPart.indices.count / 3)
        for t in stride(from: 0, to: modelPart.indices.count, by: 3) {
            triFaces.append([remap[Int(modelPart.indices[t])], remap[Int(modelPart.indices[t + 1])], remap[Int(modelPart.indices[t + 2])]])
        }
        func renderMeshPoly(_ verts: [Vertex]) throws -> PolyMesh {
            try PolyMesh(positions: weldedSource.map { verts[$0].position }, faces: triFaces)
        }
        let restCage = try XCTUnwrap(game.presentedCage(of: "hero"))
        let restSmooth = try renderMeshPoly(modelPart.vertices)
        func curve(_ v: Double) -> Curve { Curve(keys: [CurveKey(tick: 0, value: v, interpolation: .linear)]) }
        try game.setPoseClip(PoseClip(model: "bound", duration: 1, joints: [
            JointCurves(joint: "neck", rotation: [0, 1.0, 0.7].map(curve)),
            JointCurves(joint: "sleeve.L", rotation: [0, 0.85, 0.9].map(curve)),
            JointCurves(joint: "sleeve.R", rotation: [0, 0.85, -0.9].map(curve)),
        ]), named: "Pose")
        var hero = try XCTUnwrap(game.entities["hero"])
        hero.animation = "Pose"
        try game.upsert(hero)
        let posedCage = try XCTUnwrap(game.presentedCage(of: "hero"))
        let posedVerts = try RigFixture.posed(game)
        let posedSmooth = try renderMeshPoly(posedVerts)
        let fb = restCage.bounds
        try saveStrip("flat-figure-posed", [
            (restCage, restSmooth, QuadSketch.Look(0.3, 0.1), fb),
            (posedCage, posedSmooth, QuadSketch.Look(0.3, 0.1), fb),
            (posedCage, posedSmooth, QuadSketch.Look(0.0, 0.15, target: V3(0, 1.38, 0), span: 1.50), fb),
            (posedCage, posedSmooth, QuadSketch.Look(-0.7, 0.25, target: flat.points[4] + V3(0.06, 0.02, 0), span: 0.60), fb),
        ])
    }
}
