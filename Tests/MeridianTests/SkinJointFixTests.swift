import Foundation
import XCTest
@testable import Meridian

/// Regression tests, diagnostics, and before/after picture capture for the
/// skin-joints-fix lane: all-quad 3/4-link joints (plus 5..16-link rate),
/// scale/perturbation stability, leaf-cap wall thickness, and torso smoothness.
final class SkinJointFixTests: XCTestCase {
    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
        mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * unit() }
        mutating func direction() -> V3 {
            while true {
                let v = V3(range(-1, 1), range(-1, 1), range(-1, 1))
                let l = length(v)
                if l > 0.2, l <= 1 { return v / l }
            }
        }
    }

    static func shells(_ m: PolyMesh) -> Int {
        var parent = Array(0..<m.vertexCount)
        func find(_ x: Int) -> Int { var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
        for f in 0..<m.faceCount { let face = m.faceVertices(f); for v in face.dropFirst() { parent[find(Int(v))] = find(Int(face[0])) } }
        return Set((0..<m.vertexCount).map(find)).count
    }

    static func nonQuadCount(_ m: PolyMesh) -> Int {
        (0..<m.faceCount).filter { m.face($0).count != 4 }.count
    }

    static func closedManifold(_ m: PolyMesh) -> Bool {
        m.volume > 0 && m.vertexCount - m.edgeCount + m.faceCount == 2 * shells(m)
    }

    static func mirrorGap(_ m: PolyMesh) -> Float {
        var worst: Float = 0
        for p in m.positions {
            let q = V3(-p.x, p.y, p.z)
            worst = max(worst, m.positions.map { length($0 - q) }.min() ?? .infinity)
        }
        return worst
    }

    static func wellPosed(_ g: SkinGraph) -> Bool {
        func r(_ i: Int) -> Float { max(g.radii[i], g.secondRadius(at: i)) }
        for (i, p) in g.points.enumerated() {
            let mine = g.links.filter { $0.contains(i) }
            for link in g.links where !link.contains(i) {
                let a = g.points[link[0]], b = g.points[link[1]], ab = b - a
                let t = max(0, min(1, dot(p - a, ab) / dot(ab, ab))), q = a + ab * t
                let rr = r(link[0]) + (r(link[1]) - r(link[0])) * t
                if length(p - q) < (r(i) + rr) * 1.3 { return false }
            }
            for x in 0..<mine.count {
                for y in (x + 1)..<mine.count {
                    let du = g.points[mine[x][0] == i ? mine[x][1] : mine[x][0]] - p, u = du / length(du)
                    let dv = g.points[mine[y][0] == i ? mine[y][1] : mine[y][0]] - p, v = dv / length(dv)
                    if dot(u, v) > cos(Float.pi / 4) { return false }
                }
            }
        }
        return true
    }

    static func seed77Graphs() -> [(index: Int, graph: SkinGraph, at: Int, spine: Int, limb: Int)] {
        var rng = Rng(state: 77)
        var out: [(Int, SkinGraph, Int, Int, Int)] = []
        for idx in 0..<60 {
            var points: [V3] = [], radii: [Float] = [], links: [[Int]] = [], second: [Float?] = []
            let spine = 2 + Int(rng.next() % 3)
            for s in 0..<spine {
                points.append(V3(0, Float(s) * 0.5, rng.range(-0.1, 0.1)))
                let r = rng.range(0.08, 0.16)
                radii.append(r); second.append(rng.unit() < 0.4 ? r * 0.6 : nil)
                if s > 0 { links.append([s - 1, s]) }
            }
            let at = Int(rng.next() % UInt64(spine)), limb = 1 + Int(rng.next() % 3)
            var offsets: [V3] = [], limbRadii: [Float] = [], limbSecond: [Float?] = []
            var p = points[at]
            for _ in 0..<limb {
                p += V3(rng.range(0.3, 0.45), rng.range(-0.2, 0.2), rng.range(-0.15, 0.15))
                offsets.append(p)
                let r = rng.range(0.04, 0.08)
                limbRadii.append(r); limbSecond.append(rng.unit() < 0.4 ? r * 0.7 : nil)
            }
            for sign: Float in [1, -1] {
                var previous = at
                for (k, o) in offsets.enumerated() {
                    points.append(V3(o.x * sign, o.y, o.z)); radii.append(limbRadii[k]); second.append(limbSecond[k])
                    links.append([previous, points.count - 1]); previous = points.count - 1
                }
            }
            out.append((idx, SkinGraph(points: points, radii: radii, links: links, secondRadii: second), at, spine, limb))
        }
        return out
    }

    static func seed2026Trees() -> [SkinGraph] {
        var rng = Rng(state: 2026)
        var out: [SkinGraph] = []
        for _ in 0..<240 {
            let n = 2 + Int(rng.next() % 14)
            var points = [V3.zero], radii: [Float] = [rng.range(0.04, 0.2)], links: [[Int]] = [], second: [Float?] = [nil]
            for i in 1..<n {
                let parent = Int(rng.next() % UInt64(i)), r = rng.range(0.03, 0.18)
                let step = (radii[parent] + r) * rng.range(1.4, 3.5)
                points.append(points[parent] + rng.direction() * step)
                radii.append(r)
                links.append([parent, i])
                second.append(rng.unit() < 0.3 ? r * rng.range(0.5, 1.5) : nil)
            }
            out.append(SkinGraph(points: points, radii: radii, links: links, secondRadii: second))
        }
        return out
    }

    static func randomStar(degree: Int, rng: inout Rng, mirrored: Bool, oval: Bool) -> SkinGraph {
        let r0 = rng.range(0.08, 0.2)
        var points: [V3] = [.zero], radii: [Float] = [r0], links: [[Int]] = []
        var second: [Float?]? = oval ? [rng.unit() < 0.5 ? r0 * rng.range(0.45, 1.4) : nil] : nil
        var dirs: [V3] = []
        if mirrored {
            let pairs = degree / 2
            let center = degree % 2
            for _ in 0..<center {
                let d = normalized(V3(0, rng.range(-1, 1), rng.range(-1, 1)))
                dirs.append(length(d) > 0.1 ? d : V3(0, 1, 0))
            }
            for _ in 0..<pairs {
                var d = rng.direction()
                if abs(d.x) < 0.15 { d.x = d.x >= 0 ? 0.35 : -0.35; d = normalized(d) }
                dirs.append(d)
                dirs.append(V3(-d.x, d.y, d.z))
            }
        } else {
            for _ in 0..<degree { dirs.append(rng.direction()) }
        }
        var k = 0
        while k < dirs.count {
            let rk = rng.range(0.025, 0.12)
            let step = (r0 + rk) * rng.range(1.6, 3.2)
            let sk: Float? = oval && rng.unit() < 0.4 ? rk * rng.range(0.5, 1.4) : nil
            if mirrored && k >= (degree % 2) && k + 1 < dirs.count {
                points.append(dirs[k] * step); radii.append(rk); links.append([0, points.count - 1]); second?.append(sk)
                points.append(dirs[k + 1] * step); radii.append(rk); links.append([0, points.count - 1]); second?.append(sk)
                k += 2
            } else {
                points.append(dirs[k] * step); radii.append(rk); links.append([0, points.count - 1]); second?.append(sk)
                k += 1
            }
        }
        return SkinGraph(points: points, radii: radii, links: links, secondRadii: second)
    }

    static func graphSize(_ g: SkinGraph) -> Float {
        var lo = g.points[0], hi = g.points[0], mr: Float = 0
        for i in g.points.indices {
            lo = pointwiseMin(lo, g.points[i]); hi = pointwiseMax(hi, g.points[i])
            mr = max(mr, g.radii[i], g.secondRadius(at: i))
        }
        return max((hi - lo).max() + 2 * mr, 1e-3)
    }

    /// Extract the max and min coordinate along `outAxis` of `mesh` as a function of `alongAxis`
    /// inside `[a, b]` by sampling edges intersecting evenly spaced planes, filtered by `sliceAxis` if given.
    static func silhouetteProfile(_ mesh: PolyMesh, alongAxis: Int, outAxis: Int, from a: Float, to b: Float,
                                  steps: Int, xBand: Float? = nil) -> (lo: [Float], hi: [Float]) {
        var edges: [(V3, V3)] = []
        edges.reserveCapacity(mesh.edgeCount)
        for e in 0..<mesh.edgeCount {
            let (u, v) = mesh.edgeVertices(e)
            edges.append((mesh.positions[u], mesh.positions[v]))
        }
        var lo = [Float](repeating: .infinity, count: steps + 1)
        var hi = [Float](repeating: -.infinity, count: steps + 1)
        for s in 0...steps {
            let y = a + (b - a) * Float(s) / Float(steps)
            for (p, q) in edges {
                let ya = p[alongAxis], yb = q[alongAxis]
                if (ya - y) * (yb - y) > 0 { continue }
                let dy = yb - ya
                let t: Float = abs(dy) < 1e-9 ? 0.5 : (y - ya) / dy
                if t < 0 || t > 1 { continue }
                let hit = p + (q - p) * t
                if let xb = xBand, abs(hit.x) > xb { continue }
                let z = hit[outAxis]
                if z < lo[s] { lo[s] = z }
                if z > hi[s] { hi[s] = z }
            }
        }
        return (lo, hi)
    }

    struct ProfileStats {
        var signChanges: Int
        var slopeChanges: Int
        var maxDeviation: Float
        var minVal: Float
        var maxVal: Float
    }

    /// Measure lumpiness of a uniformly sampled 1D profile `vals` with step `h`:
    /// count interior local extrema (slope sign changes above `slopeEps`),
    /// curvature sign changes (second-difference sign changes above `curvEps`),
    /// and max deviation from a single quadratic through endpoints and midpoint (or linear ramp).
    static func profileStats(_ vals: [Float], h: Float, slopeEps: Float = 0.015, curvEps: Float = 0.25) -> ProfileStats {
        let valid = vals.filter(\.isFinite)
        guard valid.count >= 5 else { return ProfileStats(signChanges: 0, slopeChanges: 0, maxDeviation: 0, minVal: 0, maxVal: 0) }
        var slopeChanges = 0, lastSlope = 0
        for i in 1..<vals.count {
            guard vals[i].isFinite && vals[i - 1].isFinite else { continue }
            let d = (vals[i] - vals[i - 1]) / h
            let s = d > slopeEps ? 1 : (d < -slopeEps ? -1 : 0)
            if s != 0 {
                if lastSlope != 0 && s != lastSlope { slopeChanges += 1 }
                lastSlope = s
            }
        }
        var curvChanges = 0, lastCurv = 0
        for i in 1..<(vals.count - 1) {
            guard vals[i - 1].isFinite && vals[i].isFinite && vals[i + 1].isFinite else { continue }
            let d2 = (vals[i + 1] - 2 * vals[i] + vals[i - 1]) / (h * h)
            let s = d2 > curvEps ? 1 : (d2 < -curvEps ? -1 : 0)
            if s != 0 {
                if lastCurv != 0 && s != lastCurv { curvChanges += 1 }
                lastCurv = s
            }
        }
        // Best quadratic fit deviation
        let n = vals.count
        var sx = 0.0, sx2 = 0.0, sx3 = 0.0, sx4 = 0.0, sy = 0.0, sxy = 0.0, sx2y = 0.0, cnt = 0.0
        for i in 0..<n where vals[i].isFinite {
            let x = Double(i) / Double(n - 1) * 2.0 - 1.0, y = Double(vals[i])
            sx += x; sx2 += x * x; sx3 += x * x * x; sx4 += x * x * x * x
            sy += y; sxy += x * y; sx2y += x * x * y; cnt += 1
        }
        // Solve 3x3 normal equations by Gaussian elimination
        var A = [[cnt, sx, sx2, sy], [sx, sx2, sx3, sxy], [sx2, sx3, sx4, sx2y]]
        for col in 0..<3 {
            var piv = col
            for r in (col + 1)..<3 where abs(A[r][col]) > abs(A[piv][col]) { piv = r }
            A.swapAt(col, piv)
            let d = A[col][col]
            guard abs(d) > 1e-18 else { continue }
            for c in col..<4 { A[col][c] /= d }
            for r in 0..<3 where r != col {
                let f = A[r][col]
                for c in col..<4 { A[r][c] -= f * A[col][c] }
            }
        }
        let (c0, c1, c2) = (A[0][3], A[1][3], A[2][3])
        var maxDev: Float = 0
        for i in 0..<n where vals[i].isFinite {
            let x = Double(i) / Double(n - 1) * 2.0 - 1.0
            let fit = c0 + c1 * x + c2 * x * x
            maxDev = max(maxDev, Float(abs(Double(vals[i]) - fit)))
        }
        return ProfileStats(signChanges: curvChanges, slopeChanges: slopeChanges, maxDeviation: maxDev,
                            minVal: valid.min()!, maxVal: valid.max()!)
    }

    /// Detailed diagnostic probe for all four items (does not fail assertions; prints baseline/current metrics).
    func testProbeAll() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKIN_PROBE"] == "1", "Set SKIN_PROBE=1")

        // 1a. Seed-77 mirrored graphs
        var s77Checked = 0, s77NonQuad = 0, s77BadMirror = 0, s77Ids: [Int] = []
        for item in Self.seed77Graphs() {
            guard let cage = try? item.graph.polygons() else { continue }
            s77Checked += 1
            let nq = Self.nonQuadCount(cage)
            let mg = Self.mirrorGap(cage)
            if mg > 1e-3 { s77BadMirror += 1 }
            if nq > 0 {
                s77NonQuad += 1; s77Ids.append(item.index)
                let deg = item.graph.neighbours(of: item.at).count
                print("PROBE1 seed77[\(item.index)] nonQuads=\(nq) deg=\(deg) at=\(item.at)/\(item.spine) limb=\(item.limb) faces=\(cage.faceCount)")
                let mesher = SkinMesher(item.graph)
                for roll in [0.0, Double.pi / 4] {
                    if let rs = mesher.rings(item.at, roll: roll) {
                        let bare = mesher.hub(item.at, rs, extras: [])
                        let b00 = mesher.box(item.at, rs, turn: 0, poles: false)
                        let b40 = mesher.box(item.at, rs, turn: .pi / 4, poles: false)
                        let b01 = mesher.box(item.at, rs, turn: 0, poles: true)
                        let b41 = mesher.box(item.at, rs, turn: .pi / 4, poles: true)
                        print("  roll=\(String(format: "%.2f", roll)) bare=\(bare?.triangles ?? -1) b00=\(b00?.triangles ?? -1) b40=\(b40?.triangles ?? -1) b01=\(b01?.triangles ?? -1) b41=\(b41?.triangles ?? -1)")
                    }
                }
            }
        }
        print("PROBE1 seed77 summary: checked=\(s77Checked)/60 nonQuad=\(s77NonQuad) badMirror=\(s77BadMirror) ids=\(s77Ids)")

        // 1b. Random 3-link and 4-link joints (300 each across mirrored/unmirrored, round/oval)
        var rng = Rng(state: 1337)
        for deg in [3, 4] {
            var built = 0, refused = 0, nonQuad = 0, badTopo = 0
            for trial in 0..<400 {
                let g = Self.randomStar(degree: deg, rng: &rng, mirrored: trial % 2 == 0, oval: (trial / 2) % 2 == 1)
                guard let cage = try? g.polygons() else { refused += 1; continue }
                built += 1
                if !Self.closedManifold(cage) { badTopo += 1 }
                if Self.nonQuadCount(cage) > 0 { nonQuad += 1 }
            }
            print("PROBE1 star deg=\(deg): built=\(built) refused=\(refused) nonQuad=\(nonQuad) badTopo=\(badTopo)")
        }

        // 1c. Random 5..16 link joints (100 each)
        for deg in 5...16 {
            var built = 0, refused = 0, nonQuad = 0, badTopo = 0, totalTris = 0
            var trials = 0
            while built < 100 && trials < 1200 {
                trials += 1
                let g = Self.randomStar(degree: deg, rng: &rng, mirrored: trials % 2 == 0, oval: (trials / 2) % 2 == 1)
                guard let cage = try? g.polygons() else { refused += 1; continue }
                built += 1
                if !Self.closedManifold(cage) { badTopo += 1 }
                let nq = Self.nonQuadCount(cage)
                if nq > 0 { nonQuad += 1; totalTris += nq }
            }
            print("PROBE1 star deg=\(deg): built=\(built)/\(trials) refused=\(refused) nonQuad=\(nonQuad) totalTris=\(totalTris) badTopo=\(badTopo)")
        }

        // 2. Scale and perturbation stability
        let named: [(String, SkinGraph)] = [
            ("hand", SkinSamples.hand()),
            ("figure", SkinGraph.figure),
            ("chair", SkinSamples.chair()),
            ("spider", SkinSamples.spider()),
        ]
        for (name, g) in named {
            let base = try g.polygons()
            let sz = Self.graphSize(g)
            for scale: Float in [0.05, 0.3, 7, 1000] {
                let sg = SkinGraph(points: g.points.map { $0 * scale }, radii: g.radii.map { $0 * scale }, links: g.links,
                                   flatEnds: g.flatEnds, secondRadii: g.secondRadii?.map { $0.map { $0 * scale } })
                let cage = try sg.polygons()
                var worst: Float = 0, worstV = -1
                if cage.positions.count == base.positions.count {
                    for i in base.positions.indices {
                        let d = length(cage.positions[i] / scale - base.positions[i]) / sz
                        if d > worst { worst = d; worstV = i }
                    }
                } else { worst = .infinity }
                print("PROBE2 \(name) scale=\(scale) faces=\(cage.faceCount)/\(base.faceCount) verts=\(cage.vertexCount)/\(base.vertexCount) worstRel=\(String(format: "%.3e", worst)) (v=\(worstV))")
            }
            var prng = Rng(state: 9001)
            let eps = sz * 1e-6
            let pg = SkinGraph(points: g.points.map { $0 + V3(prng.range(-eps, eps), prng.range(-eps, eps), prng.range(-eps, eps)) },
                               radii: g.radii, links: g.links, flatEnds: g.flatEnds, secondRadii: g.secondRadii)
            let pcage = try pg.polygons()
            var pw: Float = 0, pv = -1
            if pcage.positions.count == base.positions.count {
                for i in base.positions.indices {
                    let d = length(pcage.positions[i] - base.positions[i]) / sz
                    if d > pw { pw = d; pv = i }
                }
            } else { pw = .infinity }
            print("PROBE2 \(name) nudge=1e-6 faces=\(pcage.faceCount)/\(base.faceCount) verts=\(pcage.vertexCount)/\(base.vertexCount) worstRel=\(String(format: "%.3e", pw)) (v=\(pv))")
        }

        // 3. Thin leaf caps (seed 2026)
        var built = 0, refused = 0, wp = 0, worstLeaf = 10.0, worstAll = 10.0
        var thin: [(Int, Int, Double, Int)] = []
        for (ti, g) in Self.seed2026Trees().enumerated() {
            guard let cage = try? g.polygons() else { refused += 1; continue }
            built += 1
            guard Self.wellPosed(g) else { continue }
            wp += 1
            let smooth = try cage.subdivided(levels: 2)
            let w = SkinWallTests.walls(g, smooth)
            for (i, val) in w.enumerated() {
                let deg = g.neighbours(of: i).count
                worstAll = min(worstAll, val)
                if deg == 1 { worstLeaf = min(worstLeaf, val) }
                if val < 0.8 { thin.append((ti, i, val, deg)) }
            }
        }
        thin.sort { $0.2 < $1.2 }
        print(String(format: "PROBE3 seed2026 built=%d refused=%d wellPosed=%d worstAll=%.4f worstLeaf=%.4f below0.8=%d",
                     built, refused, wp, worstAll, worstLeaf, thin.count))
        for t in thin.prefix(15) {
            let g = Self.seed2026Trees()[t.0]
            let nb = g.neighbours(of: t.1)
            let info = nb.map { n in
                let d = length(g.points[t.1] - g.points[n])
                return String(format: "nb=%d(deg%d,r=%.3f,r2=%.3f,len=%.3f)", n, g.neighbours(of: n).count, g.radii[n], g.secondRadius(at: n), d)
            }.joined(separator: ",")
            print("  tree=\(t.0) pt=\(t.1) deg=\(t.3) wall=\(String(format: "%.4f", t.2)) r=\(String(format: "%.3f", g.radii[t.1])) r2=\(String(format: "%.3f", g.secondRadius(at: t.1))) \(info)")
            if t.3 >= 3 {
                let mm = SkinMesher(g), jj = try? mm.joint(t.1)
                print("    joint extras=\(jj?.extras.count ?? -1) faces=\(jj?.faces.count ?? -1) minR=\(String(format: "%.3f", jj?.minFacetRatio ?? -1))")
            }
        }

        // 4. Torso / back / trunk silhouette smoothness
        let figSmooth = try SkinGraph.figure.polygons().subdivided(levels: 2)
        // Pelvis y=0.95, chest y=1.40, neck y=1.62
        let figProf = Self.silhouetteProfile(figSmooth, alongAxis: 1, outAxis: 2, from: 0.95, to: 1.62, steps: 67)
        let fHi = Self.profileStats(figProf.hi, h: 0.01)
        let fLo = Self.profileStats(figProf.lo.map { -$0 }, h: 0.01)
        print(String(format: "PROBE4 figure front(0.95..1.62): slopeChg=%d curvChg=%d maxQuadDev=%.4f range=%.3f..%.3f",
                     fHi.slopeChanges, fHi.signChanges, fHi.maxDeviation, fHi.minVal, fHi.maxVal))
        print(String(format: "PROBE4 figure back (0.95..1.62): slopeChg=%d curvChg=%d maxQuadDev=%.4f range=%.3f..%.3f",
                     fLo.slopeChanges, fLo.signChanges, fLo.maxDeviation, fLo.minVal, fLo.maxVal))
        // Also print sample profile values every 3cm and inspect pelvis..chest (0.95..1.40) and chest..neck (1.40..1.62)
        let samples = stride(from: 0, through: 67, by: 3).map { s in
            String(format: "%.2f:%.3f/%.3f", 0.95 + Float(s) * 0.01, figProf.lo[s], figProf.hi[s])
        }.joined(separator: " ")
        print("  figure z(y): \(samples)")
        let figPC = Self.silhouetteProfile(figSmooth, alongAxis: 1, outAxis: 2, from: 0.95, to: 1.40, steps: 45)
        let fPCHi = Self.profileStats(figPC.hi, h: 0.01)
        let fPCLo = Self.profileStats(figPC.lo.map { -$0 }, h: 0.01)
        print(String(format: "PROBE4 figure pelvis-chest(0.95..1.40) front: slopeChg=%d curvChg=%d maxQuadDev=%.4f | back: slopeChg=%d curvChg=%d maxQuadDev=%.4f",
                     fPCHi.slopeChanges, fPCHi.signChanges, fPCHi.maxDeviation, fPCLo.slopeChanges, fPCLo.signChanges, fPCLo.maxDeviation))

        // Figure cage vertices near torso (z vs y)
        let figCage = try SkinGraph.figure.polygons()
        print("  figure cage faces=\(figCage.faceCount) verts=\(figCage.vertexCount)")
        let figM = SkinMesher(SkinGraph.figure)
        for j in [0, 1] {
            let jj = try figM.joint(j)
            print("  figure joint \(j): rings=\(jj.rings.count) extras=\(jj.extras.count) faces=\(jj.faces.count) minRatio=\(String(format: "%.3f", jj.minFacetRatio))")
            for (k, ex) in jj.extras.enumerated() {
                print(String(format: "    extra[%d]=(%.3f,%.3f,%.3f)", k, ex.x, ex.y, ex.z))
            }
            for (k, rg) in jj.rings.enumerated() {
                print(String(format: "    ring[%d] nb=%d c=(%.3f,%.3f,%.3f) r=%.3f", k, figM.neighbours[j][k], rg.center.x, rg.center.y, rg.center.z, rg.radius))
            }
        }

        // Animal back: z from -0.7 (hip) to 0.6 (shoulder), top y (outAxis=1), alongAxis=2
        let aniSmooth = try SkinSamples.animal().polygons().subdivided(levels: 2)
        let aniProf = Self.silhouetteProfile(aniSmooth, alongAxis: 2, outAxis: 1, from: -0.7, to: 0.6, steps: 65, xBand: 0.15)
        let aHi = Self.profileStats(aniProf.hi, h: 0.02)
        let aLo = Self.profileStats(aniProf.lo.map { -$0 }, h: 0.02)
        print(String(format: "PROBE4 animal back(-0.7..0.6): slopeChg=%d curvChg=%d maxQuadDev=%.4f range=%.3f..%.3f",
                     aHi.slopeChanges, aHi.signChanges, aHi.maxDeviation, aHi.minVal, aHi.maxVal))
        print(String(format: "PROBE4 animal belly(-0.7..0.6): slopeChg=%d curvChg=%d maxQuadDev=%.4f range=%.3f..%.3f",
                     aLo.slopeChanges, aLo.signChanges, aLo.maxDeviation, aLo.minVal, aLo.maxVal))

        // Tree trunk: y from 0.0 to 1.2, max x (outAxis=0) and max z (outAxis=2)
        let treeSmooth = try SkinWallTests.tree().polygons().subdivided(levels: 2)
        let tProfX = Self.silhouetteProfile(treeSmooth, alongAxis: 1, outAxis: 0, from: 0.05, to: 1.15, steps: 55)
        let tHi = Self.profileStats(tProfX.hi, h: 0.02)
        print(String(format: "PROBE4 tree trunk +x(0.05..1.15): slopeChg=%d curvChg=%d maxQuadDev=%.4f range=%.3f..%.3f",
                     tHi.slopeChanges, tHi.signChanges, tHi.maxDeviation, tHi.minVal, tHi.maxVal))

        // Figure per-point walls and joint box candidates
        let figWalls = SkinWallTests.walls(SkinGraph.figure, figSmooth)
        print("  figure walls: " + figWalls.enumerated().map { "p\($0.offset)=\(String(format: "%.3f", $0.element))" }.joined(separator: " "))
        for j in [0, 1] {
            if let rs = figM.rings(j, roll: 0) {
                for (turn, poles) in [(0.0, false), (Double.pi / 4, false), (0.0, true), (Double.pi / 4, true)] {
                    let b = figM.box(j, rs, turn: turn, poles: poles)
                    print(String(format: "  figure j=%d box(turn=%.2f,poles=%d): tris=%d extras=%d faces=%d minR=%.3f",
                                 j, turn, poles ? 1 : 0, b?.triangles ?? -1, b?.extras.count ?? -1, b?.faces.count ?? -1, b?.minFacetRatio ?? -1))
                }
            }
        }
        // ChairN j=9 bare diagnostics
        let ch = SkinSamples.chair(), chSz = Self.graphSize(ch)
        var crng = Rng(state: 9001); let ceps = chSz * 1e-6
        let chN = SkinGraph(points: ch.points.map { $0 + V3(crng.range(-ceps, ceps), crng.range(-ceps, ceps), crng.range(-ceps, ceps)) },
                            radii: ch.radii, links: ch.links, flatEnds: ch.flatEnds, secondRadii: ch.secondRadii)
        let chM = SkinMesher(ch), chNM = SkinMesher(chN)
        if let r0 = chM.rings(9, roll: 0), let rn = chNM.rings(9, roll: 0) {
            let b0 = chM.hub(9, r0, extras: []), bn = chNM.hub(9, rn, extras: [])
            print("  chair j=9 bare base=\(b0.map { "t\($0.triangles)/f\($0.faces.count)/r\(String(format:"%.3f",$0.minFacetRatio))" } ?? "nil") nudge=\(bn.map { "t\($0.triangles)/f\($0.faces.count)/r\(String(format:"%.3f",$0.minFacetRatio))" } ?? "nil")")
        }

        // Also diagnose hand scale=0.05 exact diff
        let hand = SkinSamples.hand()
        let hm1 = SkinMesher(hand)
        let hand005 = SkinGraph(points: hand.points.map { $0 * 0.05 }, radii: hand.radii.map { $0 * 0.05 }, links: hand.links,
                                flatEnds: hand.flatEnds, secondRadii: hand.secondRadii?.map { $0.map { $0 * 0.05 } })
        let hm2 = SkinMesher(hand005)
        let hj1 = try hm1.joint(1), hj2 = try hm2.joint(1)
        print("PROBE2 hand joint1 extras=\(hj1.extras.count)/\(hj2.extras.count) faces=\(hj1.faces.count)/\(hj2.faces.count)")
        for k in 0..<min(hj1.rings.count, hj2.rings.count) {
            let dc = hj2.rings[k].center / 0.05 - hj1.rings[k].center
            let ds = hj2.rings[k].s - hj1.rings[k].s
            print(String(format: "  ring[%d] dCenter=%.3e dS=%.3e dR=%.3e", k, (dc*dc).sum().squareRoot(), (ds*ds).sum().squareRoot(), hj2.rings[k].radius/0.05 - hj1.rings[k].radius))
        }
        for k in 0..<min(hj1.extras.count, hj2.extras.count) {
            let de = hj2.extras[k] / 0.05 - hj1.extras[k]
            print(String(format: "  extra[%d] d=%.3e (1=(%.3f,%.3f,%.3f) 2=(%.3f,%.3f,%.3f))", k, (de*de).sum().squareRoot(),
                         hj1.extras[k].x, hj1.extras[k].y, hj1.extras[k].z, hj2.extras[k].x/0.05, hj2.extras[k].y/0.05, hj2.extras[k].z/0.05))
        }
    }

    /// Part 1: every seed-77 mirrored graph and random 3-link / 4-link joint (with
    /// or without secondRadii, mirrored or not) builds as a closed, Euler-2 all-quad cage.
    func testThreeAndFourLinkJointsAreAlwaysAllQuads() throws {
        var checked = 0
        for item in Self.seed77Graphs() {
            guard let cage = try? item.graph.polygons() else { continue }
            checked += 1
            XCTAssertTrue(Self.closedManifold(cage), "seed77[\(item.index)] not closed manifold")
            XCTAssertEqual(Self.nonQuadCount(cage), 0, "seed77[\(item.index)] left triangles")
            XCTAssertLessThan(Self.mirrorGap(cage), 1e-4, "seed77[\(item.index)] broke mirror")
            XCTAssertEqual(try item.graph.polygons(), cage, "seed77[\(item.index)] not deterministic")
        }
        XCTAssertEqual(checked, 60)

        var rng = Rng(state: 1337)
        for deg in [3, 4] {
            var built = 0
            for trial in 0..<400 {
                let mirrored = trial % 2 == 0
                let g = Self.randomStar(degree: deg, rng: &rng, mirrored: mirrored, oval: (trial / 2) % 2 == 1)
                guard let cage = try? g.polygons() else { continue }
                built += 1
                XCTAssertTrue(Self.closedManifold(cage), "deg \(deg) trial \(trial) not closed manifold")
                XCTAssertEqual(Self.nonQuadCount(cage), 0, "deg \(deg) trial \(trial) left triangles")
                if mirrored { XCTAssertLessThan(Self.mirrorGap(cage), 1e-3, "deg \(deg) trial \(trial) broke mirror") }
                XCTAssertEqual(try g.polygons(), cage, "deg \(deg) trial \(trial) not deterministic")
            }
            XCTAssertGreaterThan(built, 350, "too many deg \(deg) stars refused")
        }
    }

    /// Part 2: scaling by non-powers-of-two (0.05, 0.3, 7, 1000) or perturbing every
    /// point by a seeded random 1e-6 of the graph size keeps the face count and keeps
    /// every vertex within 1e-4 of the graph size.
    func testScaleAndTinyPerturbationStayStable() throws {
        let named: [(String, SkinGraph)] = [
            ("hand", SkinSamples.hand()),
            ("figure", SkinGraph.figure),
            ("chair", SkinSamples.chair()),
            ("spider", SkinSamples.spider()),
        ]
        for (name, g) in named {
            let base = try g.polygons()
            let sz = Self.graphSize(g)
            for scale: Float in [0.05, 0.3, 7, 1000] {
                let sg = SkinGraph(points: g.points.map { $0 * scale }, radii: g.radii.map { $0 * scale }, links: g.links,
                                   flatEnds: g.flatEnds, secondRadii: g.secondRadii?.map { $0.map { $0 * scale } })
                let cage = try sg.polygons()
                XCTAssertEqual(cage.faceCount, base.faceCount, "\(name) scale \(scale) face count changed")
                XCTAssertEqual(cage.vertexCount, base.vertexCount, "\(name) scale \(scale) vertex count changed")
                var worst: Float = 0
                for (a, b) in zip(cage.positions, base.positions) { worst = max(worst, length(a / scale - b) / sz) }
                XCTAssertLessThan(worst, 1e-4, "\(name) scale \(scale) jumped by \(worst) of size")
            }
            var rng = Rng(state: 9001)
            let eps = sz * 1e-6
            let pg = SkinGraph(points: g.points.map { $0 + V3(rng.range(-eps, eps), rng.range(-eps, eps), rng.range(-eps, eps)) },
                               radii: g.radii, links: g.links, flatEnds: g.flatEnds, secondRadii: g.secondRadii)
            let pcage = try pg.polygons()
            XCTAssertEqual(pcage.faceCount, base.faceCount, "\(name) nudge face count changed")
            XCTAssertEqual(pcage.vertexCount, base.vertexCount, "\(name) nudge vertex count changed")
            var worst: Float = 0
            for (a, b) in zip(pcage.positions, base.positions) { worst = max(worst, length(a - b) / sz) }
            XCTAssertLessThan(worst, 1e-4, "\(name) nudge jumped by \(worst) of size")
        }
    }

    /// Part 3: every built random tree (seed 2026) is closed, Euler 2, all quads and
    /// deterministic, and every point of every well-posed tree keeps a wall >= 0.80.
    func testWellPosedRandomTreesKeepWallsAtLeastPointEight() throws {
        var built = 0, wellPosedCount = 0, worstWall = 10.0, worstLeaf = 10.0
        for (ti, g) in Self.seed2026Trees().enumerated() {
            guard let cage = try? g.polygons() else { continue }
            built += 1
            XCTAssertTrue(Self.closedManifold(cage), "tree \(ti) not closed manifold")
            XCTAssertEqual(Self.nonQuadCount(cage), 0, "tree \(ti) left triangles")
            XCTAssertEqual(try g.polygons(), cage, "tree \(ti) not deterministic")
            guard Self.wellPosed(g) else { continue }
            wellPosedCount += 1
            let smooth = try cage.subdivided(levels: 2)
            let walls = SkinWallTests.walls(g, smooth)
            for (i, w) in walls.enumerated() {
                worstWall = min(worstWall, w)
                if g.neighbours(of: i).count == 1 { worstLeaf = min(worstLeaf, w) }
                XCTAssertGreaterThanOrEqual(w, 0.80, "tree \(ti) point \(i) (deg \(g.neighbours(of: i).count)) wall \(w) < 0.80")
            }
        }
        XCTAssertGreaterThanOrEqual(built, 215)
        XCTAssertGreaterThanOrEqual(wellPosedCount, 70)
        XCTAssertGreaterThanOrEqual(worstWall, 0.80)
        XCTAssertGreaterThanOrEqual(worstLeaf, 0.80)
    }

    /// Part 4: the figure's subdivided torso bulges once between pelvis and neck
    /// (matching radii 0.20, 0.24, 0.07), stays front/back symmetric, and the
    /// animal's back and tree trunk remain smooth.
    func testFigureTorsoSilhouetteIsSmooth() throws {
        let figSmooth = try SkinGraph.figure.polygons().subdivided(levels: 2)
        let figProf = Self.silhouetteProfile(figSmooth, alongAxis: 1, outAxis: 2, from: 0.95, to: 1.62, steps: 67)
        let front = Self.profileStats(figProf.hi, h: 0.01)
        let back = Self.profileStats(figProf.lo.map { -$0 }, h: 0.01)
        XCTAssertEqual(front.slopeChanges, 1, "figure front silhouette should bulge once, got \(front.slopeChanges)")
        XCTAssertEqual(back.slopeChanges, 1, "figure back silhouette should bulge once, got \(back.slopeChanges)")
        let maxAsym = zip(figProf.hi, figProf.lo).map { abs($0 + $1) }.max() ?? 0
        XCTAssertLessThan(maxAsym, 0.01, "figure torso front/back asymmetry \(maxAsym)")
        let figPC = Self.silhouetteProfile(figSmooth, alongAxis: 1, outAxis: 2, from: 0.95, to: 1.40, steps: 45)
        let pcFront = Self.profileStats(figPC.hi, h: 0.01)
        XCTAssertLessThan(pcFront.maxDeviation, 0.015, "figure pelvis-chest deviation \(pcFront.maxDeviation)")

        let aniSmooth = try SkinSamples.animal().polygons().subdivided(levels: 2)
        let aniProf = Self.silhouetteProfile(aniSmooth, alongAxis: 2, outAxis: 1, from: -0.7, to: 0.6, steps: 65, xBand: 0.15)
        let aniBack = Self.profileStats(aniProf.hi, h: 0.02)
        XCTAssertLessThanOrEqual(aniBack.slopeChanges, 1)
        XCTAssertLessThan(aniBack.maxDeviation, 0.015)

        let treeSmooth = try SkinWallTests.tree().polygons().subdivided(levels: 2)
        let treeProf = Self.silhouetteProfile(treeSmooth, alongAxis: 1, outAxis: 0, from: 0.05, to: 1.15, steps: 55)
        let trunk = Self.profileStats(treeProf.hi, h: 0.02)
        XCTAssertLessThanOrEqual(trunk.slopeChanges, 1)
        XCTAssertLessThan(trunk.maxDeviation, 0.01)
    }

    /// Second-pass deep probe into the exact root causes of items 1-4.
    func testProbeDeep() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SKIN_DEEP"] == "1", "Set SKIN_DEEP=1")

        // 1. Inspect seed77[1, 2, 9] joint hull and pairing
        let s77 = Self.seed77Graphs()
        for idx in [1, 2, 9, 29, 44, 55] {
            let item = s77[idx]
            let m = SkinMesher(item.graph)
            let j = item.at
            let made = try m.joint(j)
            let tris = made.faces.filter { $0.count == 3 }
            print("DEEP1 seed77[\(idx)] j=\(j) mirror=\(m.mirror != nil) onPlane=\(m.mirror?.map[j] == j) ell=\(m.isElliptical(j)) r=\(m.r[j]) r2=\(m.r2[j]) extras=\(made.extras.count) faces=\(made.faces.count) tris=\(tris)")
            let rs = m.rings(j, roll: 0)!
            for (k, rg) in rs.enumerated() {
                print(String(format: "  nb=%d t=(%.3f,%.3f,%.3f) d=%.3f r=%.3f r2=%.3f", m.neighbours[j][k], rg.t.x, rg.t.y, rg.t.z, ((rg.center-m.p[j])*(rg.center-m.p[j])).sum().squareRoot(), rg.radius, rg.radiusB))
            }
            // Check raw hull facets for bare
            let local = rs.flatMap { $0.corners.map { $0 - m.p[j] } }
            let hull = SkinHull(local)
            let twin = SkinMesher.pointMirror(local, axis: m.mirror!.axis)
            print("  bare hull closed=\(hull.closed) facets=\(hull.facets.map(\.count)) twin=\(twin != nil)")
            var quads: [[Int]] = [], tlist: [[Int]] = []
            for f in hull.facets {
                if f.count == 4 && f.allSatisfy({ $0 < 12 && $0 / 4 == f[0] / 4 }) { continue }
                if f.count == 4 { quads.append(f) }
                else if f.count == 3 { tlist.append(f) }
                else { print("  ngon \(f)") }
            }
            let (pq, pr) = SkinMesher.paired(tlist, local, mirror: twin)
            print("  bare quads=\(quads.count) tris=\(tlist.count) -> pairedQ=\(pq.count) restT=\(pr.count) pr=\(pr)")
            if let twin {
                for t in pr { print("    rest tri \(t) twin=\(t.map { twin[$0] }) sortedTwin=\(t.map { twin[$0] }.sorted())") }
            }
            // Check unmirrored pairing too
            let (_, pr0) = SkinMesher.paired(tlist, local, mirror: nil)
            let (_, mr0) = SkinMesher.mended(quads + pq, pr0, local, rings: rs.count, mirror: nil)
            print("  unmirrored paired rest=\(pr0.count) mended rest=\(mr0.count)")
        }

        // 2a. Hand scale=0.05 diff vertices
        let hand = SkinSamples.hand()
        let hand005 = SkinGraph(points: hand.points.map { $0 * 0.05 }, radii: hand.radii.map { $0 * 0.05 }, links: hand.links,
                                flatEnds: hand.flatEnds, secondRadii: hand.secondRadii?.map { $0.map { $0 * 0.05 } })
        let h1 = try hand.polygons(), h2 = try hand005.polygons()
        var diffs = 0
        for i in h1.positions.indices {
            let a = h1.positions[i], b = h2.positions[i] / 0.05
            let d = length(a - b)
            if d > 1e-4 {
                diffs += 1
                if diffs <= 16 {
                    print(String(format: "DEEP2 hand v=%d d=%.5f base=(%.4f,%.4f,%.4f) s005=(%.4f,%.4f,%.4f)", i, d, a.x, a.y, a.z, b.x, b.y, b.z))
                }
            }
        }
        print("DEEP2 hand total diffs > 1e-4: \(diffs)")

        // 2b. Chair scale=0.3 and nudge=1e-6
        let chair = SkinSamples.chair()
        let cSz = Self.graphSize(chair)
        let chair03 = SkinGraph(points: chair.points.map { $0 * 0.3 }, radii: chair.radii.map { $0 * 0.3 }, links: chair.links,
                                flatEnds: chair.flatEnds, secondRadii: chair.secondRadii?.map { $0.map { $0 * 0.3 } })
        let cm1 = SkinMesher(chair), cm2 = SkinMesher(chair03)
        for j in chair.points.indices where chair.neighbours(of: j).count >= 3 {
            let j1 = try cm1.joint(j), j2 = try cm2.joint(j)
            if j1.faces.count != j2.faces.count || j1.extras.count != j2.extras.count || j1.faces != j2.faces {
                print("DEEP2 chair03 j=\(j) faces=\(j1.faces.count)/\(j2.faces.count) extras=\(j1.extras.count)/\(j2.extras.count) sameFaces=\(j1.faces == j2.faces)")
            }
        }
        var prng = Rng(state: 9001)
        let ceps = cSz * 1e-6
        let chairN = SkinGraph(points: chair.points.map { $0 + V3(prng.range(-ceps, ceps), prng.range(-ceps, ceps), prng.range(-ceps, ceps)) },
                               radii: chair.radii, links: chair.links, flatEnds: chair.flatEnds, secondRadii: chair.secondRadii)
        print("DEEP2 chairN mirror=\(SkinMesher.mirror(of: chairN)?.axis ?? -1) (base=\(SkinMesher.mirror(of: chair)?.axis ?? -1))")
        let cmN = SkinMesher(chairN)
        for j in chair.points.indices where chair.neighbours(of: j).count >= 3 {
            let j1 = try cm1.joint(j), jn = try cmN.joint(j)
            if j1.faces.count != jn.faces.count || j1.extras.count != jn.extras.count {
                print("DEEP2 chairN j=\(j) faces=\(j1.faces.count)/\(jn.faces.count) extras=\(j1.extras.count)/\(jn.extras.count) minR=\(String(format: "%.4f/%.4f", j1.minFacetRatio, jn.minFacetRatio))")
            }
        }

        // 2c. Figure nudge=1e-6
        let fig = SkinGraph.figure
        let fSz = Self.graphSize(fig)
        var frng = Rng(state: 9001)
        let feps = fSz * 1e-6
        let figN = SkinGraph(points: fig.points.map { $0 + V3(frng.range(-feps, feps), frng.range(-feps, feps), frng.range(-feps, feps)) },
                             radii: fig.radii, links: fig.links, flatEnds: fig.flatEnds, secondRadii: fig.secondRadii)
        print("DEEP2 figN mirror=\(SkinMesher.mirror(of: figN)?.axis ?? -1)")
        let fm1 = SkinMesher(fig), fmN = SkinMesher(figN)
        for j in [0, 1] {
            let j1 = try fm1.joint(j), jn = try fmN.joint(j)
            print("DEEP2 figN j=\(j) sameFaces=\(j1.faces == jn.faces) faces=\(j1.faces.count)/\(jn.faces.count)")
        }
        let fc1 = try fig.polygons(), fcN = try figN.polygons()
        for i in fc1.positions.indices {
            let d = length(fc1.positions[i] - fcN.positions[i])
            if d > 1e-4 {
                print(String(format: "DEEP2 figN v=%d d=%.5f base=(%.4f,%.4f,%.4f) nudge=(%.4f,%.4f,%.4f)", i, d,
                             fc1.positions[i].x, fc1.positions[i].y, fc1.positions[i].z,
                             fcN.positions[i].x, fcN.positions[i].y, fcN.positions[i].z))
            }
        }

        // 3. Leaf cap trees: 158, 39, 43, 113
        let trees = Self.seed2026Trees()
        for (ti, pt) in [(158, 0), (39, 1), (43, 2), (113, 2)] {
            let g = trees[ti]
            let cage = try g.polygons(), smooth = try cage.subdivided(levels: 2)
            let st = SurfaceTree(smooth)
            let hit = st.closest(to: g.points[pt])!
            let dir = normalized(hit.position - g.points[pt])
            print(String(format: "DEEP3 tree=%d pt=%d r=%.3f r2=%.3f hitDist=%.4f ratio=%.4f hit=(%.3f,%.3f,%.3f) dir=(%.3f,%.3f,%.3f)",
                         ti, pt, g.radii[pt], g.secondRadius(at: pt), hit.distance,
                         hit.distance / min(g.radii[pt], g.secondRadius(at: pt)),
                         hit.position.x, hit.position.y, hit.position.z, dir.x, dir.y, dir.z))
            for nb in g.neighbours(of: pt) {
                let d = normalized(g.points[nb] - g.points[pt])
                print(String(format: "  nb=%d len=%.3f r=%.3f r2=%.3f dot(dir,nb)=%.3f", nb, length(g.points[nb]-g.points[pt]), g.radii[nb], g.secondRadius(at: nb), dot(dir, d)))
            }
        }
        // Also inspect tree 158 cage vertex distances from axis
        let t158 = trees[158]
        let c158 = try t158.polygons()
        let ax = normalized(t158.points[1] - t158.points[0])
        for (i, pos) in c158.positions.enumerated() {
            let rel = pos - t158.points[0]
            let along = dot(rel, ax)
            let rad = length(rel - ax * along)
            print(String(format: "DEEP3 t158 v=%d along=%.4f rad=%.4f", i, along, rad))
        }
    }

    func testRenderFixPictures() throws {
        guard let dir = ProcessInfo.processInfo.environment["SKIN_FIX_PICTURES"] else {
            throw XCTSkip("Set SKIN_FIX_PICTURES to a folder")
        }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let prefix = ProcessInfo.processInfo.environment["SKIN_FIX_PREFIX"] ?? ""
        let tile = 480

        func saveSheet(_ name: String, _ cage: PolyMesh, _ smooth: PolyMesh, looks: [QuadSketch.Look]) throws {
            let cageURL = folder.appendingPathComponent("\(prefix)\(name)-cage.png")
            var sk = QuadSketch(width: looks.count * tile, height: tile)
            for (i, look) in looks.enumerated() {
                sk.aim(look, at: cage.bounds, x: i * tile, y: 0, width: tile, height: tile)
                sk.draw(cage, edges: true)
            }
            try sk.png().write(to: cageURL)
            let clayURL = folder.appendingPathComponent("\(prefix)\(name)-clay.png")
            let raw = Self.renderSmoothClay(smooth, looks: looks, bounds: cage.bounds, tile: tile)
            try HDRFrame.png(width: looks.count * tile, height: tile, rgb: raw, compress: true).write(to: clayURL)
            print("PIC \(cageURL.path)")
            print("PIC \(clayURL.path)")
        }

        // 1. Figure: front, side, three-quarter + side torso closeup
        let figCage = try SkinGraph.figure.polygons(), figSmooth = try figCage.subdivided(levels: 2)
        try saveSheet("figure", figCage, figSmooth, looks: [
            QuadSketch.Look(0, 0.05),
            QuadSketch.Look(.pi / 2, 0.0),
            QuadSketch.Look(0.65, 0.2),
            QuadSketch.Look(.pi / 2, 0.0, target: V3(0, 1.32, 0), span: 0.95),
        ])

        // 2. Animal + tree side/3q
        let aniCage = try SkinSamples.animal().polygons(), aniSmooth = try aniCage.subdivided(levels: 2)
        try saveSheet("animal", aniCage, aniSmooth, looks: [
            QuadSketch.Look(.pi / 2, 0.0),
            QuadSketch.Look(0, 0.05),
            QuadSketch.Look(0.85, 0.2),
        ])
        let treeCage = try SkinWallTests.tree().polygons(), treeSmooth = try treeCage.subdivided(levels: 2)
        try saveSheet("tree", treeCage, treeSmooth, looks: [
            QuadSketch.Look(0, 0.05),
            QuadSketch.Look(.pi / 2, 0.05),
            QuadSketch.Look(0.7, 0.25),
        ])

        // 3. Seed-77 graph that had triangles (pick id from env or first with non-quads, fallback 0)
        let s77 = Self.seed77Graphs()
        let pickIdx = Int(ProcessInfo.processInfo.environment["SKIN_FIX_S77"] ?? "")
            ?? s77.first(where: { (try? $0.graph.polygons()).map { Self.nonQuadCount($0) > 0 } == true })?.index
            ?? 0
        let s77Item = s77[pickIdx]
        let s77Cage = try s77Item.graph.polygons(), s77Smooth = try s77Cage.subdivided(levels: 2)
        let s77Focus = s77Item.graph.points[s77Item.at]
        try saveSheet("seed77-\(pickIdx)", s77Cage, s77Smooth, looks: [
            QuadSketch.Look(0, 0.05),
            QuadSketch.Look(.pi / 2, -0.35, target: s77Focus, span: 0.9),
            QuadSketch.Look(0.45, -1.1, target: s77Focus, span: 0.9),
        ])

        // 4. Hand at scale 0.05 (rescaled back for direct visual overlay/side-by-side) next to scale 1
        let hand1 = SkinSamples.hand()
        let hand005 = SkinGraph(points: hand1.points.map { $0 * 0.05 }, radii: hand1.radii.map { $0 * 0.05 }, links: hand1.links,
                                flatEnds: hand1.flatEnds, secondRadii: hand1.secondRadii?.map { $0.map { $0 * 0.05 } })
        let h1Cage = try hand1.polygons(), h1Smooth = try h1Cage.subdivided(levels: 2)
        let h5Cage = try hand005.polygons(), h5Smooth = try h5Cage.subdivided(levels: 2)
        var hSk = QuadSketch(width: 4 * tile, height: tile)
        var hClay = [UInt8](repeating: 245, count: 4 * tile * tile * 3)
        let hLooks: [(PolyMesh, PolyMesh, QuadSketch.Look)] = [
            (h1Cage, h1Smooth, QuadSketch.Look(0, 0.05)),
            (h5Cage, h5Smooth, QuadSketch.Look(0, 0.05)),
            (h1Cage, h1Smooth, QuadSketch.Look(.pi, 0.15)),
            (h5Cage, h5Smooth, QuadSketch.Look(.pi, 0.15)),
        ]
        for (i, (c, s, look)) in hLooks.enumerated() {
            hSk.aim(look, at: c.bounds, x: i * tile, y: 0, width: tile, height: tile)
            hSk.draw(c, edges: true)
            let panel = Self.renderSmoothClayTile(s, look: look, bounds: c.bounds, tile: tile)
            for y in 0..<tile {
                for x in 0..<tile {
                    let src = (y * tile + x) * 3, dst = (y * 4 * tile + i * tile + x) * 3
                    hClay[dst] = panel[src]; hClay[dst + 1] = panel[src + 1]; hClay[dst + 2] = panel[src + 2]
                }
            }
        }
        let hcURL = folder.appendingPathComponent("\(prefix)hand-scale-cage.png")
        let hlURL = folder.appendingPathComponent("\(prefix)hand-scale-clay.png")
        try hSk.png().write(to: hcURL)
        try HDRFrame.png(width: 4 * tile, height: tile, rgb: hClay, compress: true).write(to: hlURL)
        print("PIC \(hcURL.path)")
        print("PIC \(hlURL.path)")

        // 5. Leaf-cap tree (worst well-posed leaf in seed 2026, or env override)
        let trees = Self.seed2026Trees()
        var leafIdx = Int(ProcessInfo.processInfo.environment["SKIN_FIX_LEAF"] ?? "") ?? -1
        var leafPt = Int(ProcessInfo.processInfo.environment["SKIN_FIX_LEAF_PT"] ?? "") ?? -1
        if leafIdx < 0 {
            var bestW = 10.0
            for (ti, g) in trees.enumerated() where Self.wellPosed(g) {
                guard let c = try? g.polygons(), let s = try? c.subdivided(levels: 2) else { continue }
                let w = SkinWallTests.walls(g, s)
                for (i, val) in w.enumerated() where g.neighbours(of: i).count == 1 && val < bestW {
                    bestW = val; leafIdx = ti; leafPt = i
                }
            }
        }
        if leafIdx >= 0 {
            let lg = trees[leafIdx]
            let lc = try lg.polygons(), ls = try lc.subdivided(levels: 2)
            let focus = leafPt >= 0 ? lg.points[leafPt] : (lc.bounds.low + lc.bounds.high) * 0.5
            let span: Float = leafPt >= 0 ? max(lg.radii[leafPt], lg.secondRadius(at: leafPt)) * 5.0 : length(lc.bounds.high - lc.bounds.low)
            try saveSheet("leaf-\(leafIdx)-p\(leafPt)", lc, ls, looks: [
                QuadSketch.Look(0, 0.1),
                QuadSketch.Look(0.6, 0.25, target: focus, span: span),
                QuadSketch.Look(2.1, 0.2, target: focus, span: span),
            ])
        }
    }

    static func renderSmoothClayTile(_ mesh: PolyMesh, look: QuadSketch.Look, bounds: (low: V3, high: V3), tile: Int) -> [UInt8] {
        let fine = 2, w = tile * fine, h = tile * fine
        var rgb = [V3](repeating: V3(0.96, 0.96, 0.96), count: w * h)
        var depth = [Float](repeating: -.infinity, count: w * h)
        var vnorm = [V3](repeating: .zero, count: mesh.vertexCount)
        for f in 0..<mesh.faceCount {
            let fv = mesh.faceVertices(f)
            let an = mesh.faceArea(vector: f)
            for v in fv { vnorm[v] += an }
        }
        for v in vnorm.indices { vnorm[v] = normalized(vnorm[v]) }
        let toward = V3(sin(look.yaw) * cos(look.pitch), sin(look.pitch), cos(look.yaw) * cos(look.pitch))
        let right = V3(cos(look.yaw), 0, -sin(look.yaw))
        let up = cross(toward, right)
        let target = look.target ?? (bounds.low + bounds.high) / 2
        let span = look.span ?? length(bounds.high - bounds.low) * 1.02
        let scale = Float(w) / span
        let key = normalized(toward * 0.65 + up * 0.6 + right * 0.45)
        let fill = normalized(toward * 0.3 + up * 0.1 - right * 0.85)
        let clay = V3(0.82, 0.78, 0.74)
        func place(_ p: V3) -> V3 {
            let d = p - target
            return V3(Float(w) * 0.5 + dot(d, right) * scale, Float(h) * 0.5 - dot(d, up) * scale, dot(d, toward))
        }
        for f in 0..<mesh.faceCount {
            let fv = mesh.faceVertices(f)
            for k in 1..<(fv.count - 1) {
                let i0 = fv[0], i1 = fv[k], i2 = fv[k + 1]
                let p = place(mesh.positions[i0]), q = place(mesh.positions[i1]), r = place(mesh.positions[i2])
                let area = (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
                guard area != 0 else { continue }
                let x0 = max(0, Int(min(p.x, q.x, r.x).rounded(.down))), x1 = min(w - 1, Int(max(p.x, q.x, r.x).rounded(.up)))
                let y0 = max(0, Int(min(p.y, q.y, r.y).rounded(.down))), y1 = min(h - 1, Int(max(p.y, q.y, r.y).rounded(.up)))
                guard x0 <= x1, y0 <= y1 else { continue }
                let n0 = vnorm[i0], n1 = vnorm[i1], n2 = vnorm[i2]
                for y in y0...y1 {
                    for x in x0...x1 {
                        let sx = Float(x) + 0.5, sy = Float(y) + 0.5
                        let u = ((q.x - sx) * (r.y - sy) - (q.y - sy) * (r.x - sx)) / area
                        let v = ((r.x - sx) * (p.y - sy) - (r.y - sy) * (p.x - sx)) / area
                        let b = 1 - u - v
                        guard u >= 0, v >= 0, b >= 0 else { continue }
                        let z = u * p.z + v * q.z + b * r.z, idx = y * w + x
                        if z > depth[idx] {
                            depth[idx] = z
                            let n = normalized(n0 * u + n1 * v + n2 * b)
                            let diff = max(0, dot(n, key)) * 0.65 + max(0, dot(n, fill)) * 0.20 + 0.15
                            let half = normalized(key + toward)
                            let spec = pow(max(0, dot(n, half)), 24) * 0.14
                            rgb[idx] = clay * diff + V3(spec, spec, spec)
                        }
                    }
                }
            }
        }
        var out = [UInt8](repeating: 0, count: tile * tile * 3)
        for y in 0..<tile {
            for x in 0..<tile {
                var sum = V3.zero
                for dy in 0..<fine { for dx in 0..<fine { sum += rgb[(y * fine + dy) * w + x * fine + dx] } }
                sum /= Float(fine * fine)
                for c in 0..<3 { out[(y * tile + x) * 3 + c] = UInt8(max(0, min(255, (sum[c] * 255).rounded()))) }
            }
        }
        return out
    }

    static func renderSmoothClay(_ mesh: PolyMesh, looks: [QuadSketch.Look], bounds: (low: V3, high: V3), tile: Int) -> [UInt8] {
        var row = [UInt8](repeating: 245, count: looks.count * tile * tile * 3)
        for (i, look) in looks.enumerated() {
            let panel = renderSmoothClayTile(mesh, look: look, bounds: bounds, tile: tile)
            for y in 0..<tile {
                for x in 0..<tile {
                    let src = (y * tile + x) * 3, dst = (y * looks.count * tile + i * tile + x) * 3
                    row[dst] = panel[src]; row[dst + 1] = panel[src + 1]; row[dst + 2] = panel[src + 2]
                }
            }
        }
        return row
    }
}
