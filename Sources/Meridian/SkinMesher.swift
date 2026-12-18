import Foundation

/// Builds the closed quad cage of a `SkinGraph`.
///
/// Every run of links between joints and free ends becomes a tube of square (or
/// elliptical, when `secondRadii` is set) rings carried by rotation-minimizing
/// frames. A bend receives helper rings before and after it only when the cubic
/// B-spline chord shortcut exceeds 4% of the radius or the deflection exceeds
/// about 32 degrees, and omits a side whose neighbouring joint ring is already
/// within 1.25 radii. Inner corners of sharp-bend helper rings stay behind the
/// mitre plane, and acute hairpin folds (interior angle below about 81 degrees)
/// also taper their outer edge like a capsule tip and add a guard ring along
/// each leg so the bend keeps its width without bulging past the sphere.
///
/// Where three or more links meet, a ring is placed on each link and slid out
/// until no ring crosses another's plane (with a soft separation gap between
/// nearly parallel links such as fingers, falling back to strict clearance so
/// tight graphs are not refused). When the bare ring hull already covers the
/// joint's ellipsoid and pairs into quads, it is kept with no extra vertices.
/// Otherwise box corners (then axis poles, and a small cap toward the deepest
/// flat face when needed) are added, built with `SkinHull`, and paired into
/// quads without allowing ladder cuts through the hull interior.
///
/// Last, the cage is fitted so the Catmull-Clark limit surface meets each
/// vertex's target using a precomputed CSR stencil (`SkinStencil`), clamping
/// sliding rays so joint extras stay near their ring planes and joint rings
/// never cross neighbours or a mirror plane. Where the exact twice-subdivided
/// local patch (`SkinLocalSubdiv`) at a joint or degree-2 point falls short of
/// its radius (or ellipsoid radius), vertices facing that spot scale up smoothly
/// over up to five refinement rounds, warm-started from the prior fit.
struct SkinMesher {
    struct Mirror {
        let axis: Int
        let center: Double
        let map: [Int]
    }

    struct Ring {
        var center: D3
        var t: D3
        var s: D3
        var radius: Double
        var radiusB: Double
        var through: D3 = .zero
        var bend: D3 = .zero
        var widen = 1.0
        var outerTaper = 1.0

        init(center: D3, t: D3, s: D3, radius: Double, radiusB: Double? = nil, through: D3 = .zero,
             bend: D3 = .zero, widen: Double = 1.0, outerTaper: Double = 1.0) {
            self.center = center
            self.t = t
            self.s = s
            self.radius = radius
            self.radiusB = radiusB ?? radius
            self.through = through
            self.bend = bend
            self.widen = widen
            self.outerTaper = outerTaper
        }

        var isElliptical: Bool { abs(radius - radiusB) > 1e-12 * max(radius, radiusB, 1e-12) }

        /// Distance from `center` along unit `dir` (in the ring plane) to the ring's ellipse.
        func ellipseDistance(along dir: D3) -> Double {
            guard isElliptical else { return radius }
            let th = through != .zero ? through : SkinMesher.throughAxis(for: t)
            let ac = SkinMesher.unit(SkinMesher.cross(th, t))
            let x = SkinMesher.dot(dir, ac) / radius
            let y = SkinMesher.dot(dir, th) / radiusB
            let q = x * x + y * y
            return q > 0 ? 1.0 / q.squareRoot() : min(radius, radiusB)
        }

        /// Corners counter-clockwise about `t`: (+s+u), (-s+u), (-s-u), (+s-u) with u = t x s.
        /// For an elliptical ring, each corner is scaled to the axis-aligned ellipse `(radius, radiusB)`.
        /// For a bend (`widen > 1`), only the inner side (`dot(o, bend) > 0`) widens along `bend`.
        var corners: [D3] {
            let u = SkinMesher.cross(t, s)
            let th = isElliptical ? (through != .zero ? through : SkinMesher.throughAxis(for: t)) : .zero
            let ac = isElliptical ? SkinMesher.unit(SkinMesher.cross(th, t)) : .zero
            let cornerOrder: [(Double, Double)] = [(1.0, 1.0), (-1.0, 1.0), (-1.0, -1.0), (1.0, -1.0)]
            return cornerOrder.map { a, b in
                var o: D3
                if isElliptical {
                    let base = s * a + u * b
                    let ca = SkinMesher.dot(base, ac)
                    let cb = SkinMesher.dot(base, th)
                    o = ac * (ca * radius) + th * (cb * radiusB)
                } else {
                    o = (s * a + u * b) * radius
                }
                if widen > 1.0 && bend != .zero {
                    let along = SkinMesher.dot(o, bend)
                    if along > 0 || outerTaper >= 0.999 {
                        o += bend * (along * (widen - 1.0))
                    } else {
                        // Taper transverse width (perpendicular to bend) smoothly toward a capsule tip on acute folds.
                        let perp = o - bend * along
                        o = bend * along + perp * outerTaper
                    }
                }
                return center + o
            }
        }
    }

    struct Aim {
        var anchor: D3
        var distance: Double
        var shapes: [SkinShape] = []
        var slide = false
        var atLeast = false
        var minDist = 0.0
        var maxDist = Double.infinity
        var joint = -1
        var isExtra = false
        /// Point index for degree-2 ring wall checks; -1 for none.
        var ringPoint = -1
    }

    let graph: SkinGraph
    var p: [D3]
    var r: [Double]
    var r2: [Double]
    var neighbours: [[Int]]
    let flat: Set<Int>
    let mirror: Mirror?
    let reference: D3, fallback: D3
    let size: Double

    init(_ graph: SkinGraph) {
        self.graph = graph
        p = graph.points.map(D3.init)
        r = graph.radii.map(Double.init)
        r2 = graph.points.indices.map { Double(graph.secondRadius(at: $0)) }
        neighbours = [[Int]](repeating: [], count: graph.points.count)
        for link in graph.links {
            neighbours[link[0]].append(link[1])
            neighbours[link[1]].append(link[0])
        }
        for i in neighbours.indices { neighbours[i].sort() }
        flat = Set(graph.flatEnds ?? [])
        mirror = Self.mirror(of: graph)
        if let m = mirror {
            for i in p.indices where m.map[i] >= i {
                if m.map[i] == i {
                    p[i][m.axis] = m.center
                } else {
                    p[m.map[i]] = Self.reflect(p[i], m)
                    r[m.map[i]] = r[i]
                    r2[m.map[i]] = r2[i]
                }
            }
        }
        reference = mirror?.axis == 1 ? D3(1, 0, 0) : D3(0, 1, 0)
        fallback = D3(0, 0, 1)
        var low = p[0], high = p[0], maxR = 0.0
        for i in p.indices {
            low = pointwiseMin(low, p[i])
            high = pointwiseMax(high, p[i])
            maxR = max(maxR, r[i], r2[i])
        }
        size = max((high - low).max() + 2 * maxR, 1e-6)
    }

    static func reflect(_ q: D3, _ m: Mirror) -> D3 {
        var q = q
        q[m.axis] = 2 * m.center - q[m.axis]
        return q
    }

    /// World +Z projected perpendicular to `t`, falling back to +Y when `t` runs within ~18 degrees of Z.
    static func throughAxis(for t: D3) -> D3 {
        let ref = abs(t.z) < 0.95 ? D3(0, 0, 1) : D3(0, 1, 0)
        return unit(ref - t * dot(t, ref))
    }

    /// Distance from point `i` along unit `dir` to its axis-aligned ellipsoid `(r[i], r[i], r2[i])`.
    func ellipsoidRadius(_ i: Int, along dir: D3) -> Double {
        let ra = r[i], rb = r2[i]
        if abs(ra - rb) <= 1e-12 * max(ra, rb, 1e-12) { return ra }
        let q = (dir.x * dir.x + dir.y * dir.y) / (ra * ra) + (dir.z * dir.z) / (rb * rb)
        return q > 0 ? 1.0 / q.squareRoot() : min(ra, rb)
    }

    func isElliptical(_ i: Int) -> Bool {
        abs(r[i] - r2[i]) > 1e-12 * max(r[i], r2[i], 1e-12)
    }

    static func mirror(of graph: SkinGraph) -> Mirror? {
        let p = graph.points.map(D3.init)
        let radii = graph.radii.map(Double.init)
        let radii2 = graph.points.indices.map { Double(graph.secondRadius(at: $0)) }
        var low = p[0], high = p[0], maxR = 0.0
        for i in p.indices {
            low = pointwiseMin(low, p[i])
            high = pointwiseMax(high, p[i])
            maxR = max(maxR, radii[i], radii2[i])
        }
        let tolerance = 1e-5 * max((high - low).max() + 2 * maxR, 1e-6)
        let cell = max(4 * tolerance, 1e-9)
        let invCell = 1.0 / cell
        @inline(__always) func key(_ q: D3) -> SIMD3<Int> {
            SIMD3<Int>(Int((q.x * invCell).rounded(.down)), Int((q.y * invCell).rounded(.down)), Int((q.z * invCell).rounded(.down)))
        }
        let useGrid = p.count > 64
        var grid: [SIMD3<Int>: [Int]] = [:]
        if useGrid {
            grid.reserveCapacity(p.count)
            for i in p.indices { grid[key(p[i]), default: []].append(i) }
        }
        let links = Set(graph.links.map { EdgeKey($0[0], $0[1]) })
        for axis in [0, 2, 1] {
            let center = (low[axis] + high[axis]) / 2
            var map = [Int](repeating: -1, count: p.count)
            var ok = true
            for i in p.indices {
                var q = p[i]
                q[axis] = 2 * center - q[axis]
                var best = -1, nearest = tolerance
                if useGrid {
                    let k = key(q)
                    for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                        guard let bucket = grid[k &+ SIMD3(dx, dy, dz)] else { continue }
                        for j in bucket where abs(radii[j] - radii[i]) <= tolerance && abs(radii2[j] - radii2[i]) <= tolerance {
                            let d = q - p[j], distance = (d * d).sum().squareRoot()
                            if distance < nearest || (distance == nearest && (best < 0 || j < best)) { (best, nearest) = (j, distance) }
                        }
                    } } }
                } else {
                    for j in p.indices where abs(radii[j] - radii[i]) <= tolerance && abs(radii2[j] - radii2[i]) <= tolerance {
                        let d = q - p[j], distance = (d * d).sum().squareRoot()
                        if distance < nearest || (distance == nearest && (best < 0 || j < best)) { (best, nearest) = (j, distance) }
                    }
                }
                guard best >= 0 else { ok = false; break }
                map[i] = best
            }
            guard ok, map.indices.allSatisfy({ map[map[$0]] == $0 }),
                  graph.links.allSatisfy({ links.contains(EdgeKey(map[$0[0]], map[$0[1]])) }) else { continue }
            return Mirror(axis: axis, center: center, map: map)
        }
        return nil
    }

    @inline(__always) static func cross(_ a: D3, _ b: D3) -> D3 { D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
    @inline(__always) static func dot(_ a: D3, _ b: D3) -> Double { (a * b).sum() }
    @inline(__always) static func unit(_ v: D3) -> D3 { let l = (v * v).sum().squareRoot(); return l > 0 ? v / l : .zero }
    @inline(__always) static func rotate(_ v: D3, about axis: D3, by angle: Double) -> D3 {
        v * cos(angle) + cross(axis, v) * sin(angle) + axis * (dot(axis, v) * (1 - cos(angle)))
    }

    func preferred(_ t: D3) -> D3 {
        let a = abs(Self.dot(t, reference)) < 0.95 ? reference : fallback
        return Self.unit(a - t * Self.dot(t, a))
    }

    func ringSide(_ t: D3, elliptical: Bool, roll: Double = 0) -> (s: D3, through: D3) {
        if elliptical {
            let th = Self.throughAxis(for: t)
            let ac = Self.unit(Self.cross(th, t))
            return (roll == 0 ? ac : Self.rotate(ac, about: t, by: roll), th)
        }
        return (roll == 0 ? preferred(t) : Self.rotate(preferred(t), about: t, by: roll), .zero)
    }

    // MARK: Joints

    struct Joint {
        var rings: [Ring]
        var extras: [D3] = []
        var faces: [[Int]]
        var triangles: Int
        var minFacetRatio: Double = 1.0
        var worstNormal: D3 = .zero
        var extraMargin: Double? = nil
    }

    func length(_ a: Int, _ b: Int) -> Double { let d = p[b] - p[a]; return (d * d).sum().squareRoot() }

    func jointRing(_ j: Int, _ n: Int, distance: Double, roll: Double) -> Ring {
        let t = Self.unit(p[n] - p[j]), len = length(j, n)
        let frac = min(1.0, max(0.0, distance / len))
        let raInterp = r[j] + (r[n] - r[j]) * frac
        let rbInterp = r2[j] + (r2[n] - r2[j]) * frac
        let ra = min(raInterp, r[n])
        let rb = min(rbInterp, r2[n])
        let ell = abs(ra - rb) > 1e-12 * max(ra, rb, 1e-12)
        let (s, th) = ringSide(t, elliptical: ell, roll: ell ? 0 : roll)
        return Ring(center: p[j] + t * distance, t: t, s: s, radius: ra, radiusB: rb, through: th)
    }

    private func planarOpenAxis(of rings: [Ring], onPlane: Bool) -> Int {
        var best = -1, minAlign = 0.25
        for ax in [2, 1, 0] {
            if onPlane && mirror?.axis == ax { continue }
            var ma = 0.0
            for rg in rings { ma = max(ma, abs(rg.t[ax])) }
            if ma < minAlign - 1e-4 { minAlign = ma; best = ax }
        }
        return best
    }

    func joint(_ j: Int) throws -> Joint {
        var best: Joint?, placed: [Double: [Ring]] = [:]
        let rollOptions: [Double] = [0, Double.pi / 4]
        for roll in rollOptions { placed[roll] = rings(j, roll: roll) ?? [] }

        // 1. Bare hull of the rings alone (fewest faces): accept immediately if it already encloses the joint.
        var bareBest: Joint?
        for roll in rollOptions {
            guard let rings = placed[roll], !rings.isEmpty, let made = hub(j, rings, extras: []) else { continue }
            if made.triangles == 0 && made.minFacetRatio >= 0.90 { return made }
            if bareBest == nil || made.triangles < bareBest!.triangles { bareBest = made }
            if best == nil || made.triangles < best!.triangles { best = made }
        }

        // 2. Box of the joint's radius/ellipsoid: corners alone first (fewer faces), then with face poles.
        let ratioTie = 1e-4
        let boxModes: [(Double, Bool)] = [(0, false), (Double.pi / 4, false), (0, true), (Double.pi / 4, true)]
        var bestFull: Joint?
        var bestFullScore = -1.0
        for (turn, poles) in boxModes {
            for roll in rollOptions {
                guard let rings = placed[roll], !rings.isEmpty, let made = box(j, rings, turn: turn, poles: poles) else { continue }
                if made.triangles == 0 && made.minFacetRatio >= 0.88 { return made }
                if made.triangles == 0 {
                    let score = made.minFacetRatio
                    if score > bestFullScore + ratioTie { bestFull = made; bestFullScore = score }
                }
                if best == nil || made.triangles < best!.triangles
                    || (made.triangles == best!.triangles && made.minFacetRatio > best!.minFacetRatio + ratioTie) { best = made }
            }
        }
        if let bestFull, bestFull.minFacetRatio >= 0.85 { return bestFull }

        // 2b. Try augmenting the best all-quad box candidate with a single pole (or mirrored pair) toward its
        //     deepest flat/missing face (e.g. chest front/back, spider top).
        if var curBest = bestFull, curBest.worstNormal != .zero {
            let bf = curBest
            let m = mirror
            let onPlane = m.map { $0.map[j] == j } == true
            // For a nearly planar round joint whose standard box hull still falls short,
            // try a four-corner dome cap on the open normal, offset toward the side with
            // narrower links (e.g. upper chest toward the neck), so the broad front and
            // back faces stay smooth without a 45-degree ridge or overhanging ring planes.
            if !isElliptical(j), let rs0 = placed[0], rs0.count >= 4 {
                let openAxis = planarOpenAxis(of: rs0, onPlane: onPlane)
                if openAxis >= 0 {
                    var eOpen = D3.zero; eOpen[openAxis] = 1
                    var u1Axis = (onPlane && m != nil) ? m!.axis : (openAxis == 2 ? 0 : (openAxis == 1 ? 0 : 1))
                    if u1Axis == openAxis { u1Axis = (openAxis + 1) % 3 }
                    let u2Axis = 3 - openAxis - u1Axis
                    var u1 = D3.zero; u1[u1Axis] = 1
                    var u2 = D3.zero; u2[u2Axis] = 1
                    var posWeight = 0.0, negWeight = 0.0
                    for (k, rg) in rs0.enumerated() {
                        let c = Self.dot(rg.t, u2), rk = r[neighbours[j][k]]
                        if c > 0 { posWeight += c * rk } else { negWeight += -c * rk }
                    }
                    let sign2 = posWeight <= negWeight + ratioTie * r[j] ? 1.0 : -1.0
                    let rj = r[j]
                    var capExt: [D3] = []
                    var ok = true
                    for s1 in [-1.0, 1.0] {
                        for sO in [-1.0, 1.0] {
                            let raw = u1 * (s1 * 0.75 * rj) + u2 * (sign2 * 0.55 * rj) + eOpen * (sO * rj)
                            let l = (raw * raw).sum().squareRoot(), u = raw / l
                            let reach = min(l * 0.90, planeRoom(j, rs0, along: u, margin: 0.86))
                            if reach < 0.5 * rj { ok = false; break }
                            capExt.append(p[j] + u * reach)
                        }
                    }
                    if ok, var made = hub(j, rs0, extras: capExt), made.triangles == 0,
                       made.minFacetRatio > curBest.minFacetRatio + ratioTie {
                        made.extraMargin = 0.86
                        curBest = made; bestFull = made
                        if made.minFacetRatio >= 0.85 { return made }
                    }
                }
            }
            // Prefer exact world axis if close, else worstNormal; add mirror and opposite if helpful.
            var candidates: [[D3]] = []
            if onPlane, let m {
                var wn0 = bf.worstNormal
                if abs(wn0[m.axis]) <= 0.05 {
                    wn0[m.axis] = 0
                    wn0 = Self.unit(wn0)
                    if wn0 != .zero {
                        candidates.append([wn0])
                        candidates.append([wn0, -wn0])
                    }
                } else {
                    let mw = Self.mirrored(wn0, m)
                    candidates.append([wn0, mw])
                    candidates.append([wn0, mw, -wn0, -mw])
                }
            } else {
                candidates.append([bf.worstNormal])
                candidates.append([bf.worstNormal, -bf.worstNormal])
            }
            let wn = bf.worstNormal
            let dom = abs(wn.z) >= abs(wn.x) - ratioTie && abs(wn.z) >= abs(wn.y) - ratioTie
                ? 2 : (abs(wn.y) >= abs(wn.x) - ratioTie ? 1 : 0)
            var eDom = D3.zero; eDom[dom] = wn[dom] >= -ratioTie ? 1 : -1
            if !(onPlane && m?.axis == dom) { candidates.append([eDom]) }
            candidates.append([eDom, -eDom])
            // A 4-point square cap centered on `eDom` (and mirror-aligned) rounds an open flat side cleanly with all quads.
            func squareCap(_ axisVec: D3, spread: Double) -> [D3] {
                var a1 = D3(1, 0, 0)
                if let m, onPlane { a1 = .zero; a1[m.axis] = 1 }
                if abs(Self.dot(a1, axisVec)) > 0.9 { a1 = D3(0, 0, 1) }
                let u1 = Self.unit(a1 - axisVec * Self.dot(a1, axisVec))
                let u2 = Self.unit(Self.cross(axisVec, u1))
                return [
                    Self.unit(axisVec + u1 * spread + u2 * spread),
                    Self.unit(axisVec - u1 * spread + u2 * spread),
                    Self.unit(axisVec - u1 * spread - u2 * spread),
                    Self.unit(axisVec + u1 * spread - u2 * spread),
                ]
            }
            if !(onPlane && m?.axis == dom) {
                candidates.append(squareCap(eDom, spread: 0.42))
            }
            if abs(wn.z) > 0.35 && dom != 2 {
                let ez = D3(0, 0, 1)
                candidates.append([ez, -ez])
                if bf.minFacetRatio < 0.78 { candidates.append(squareCap(ez, spread: 0.42) + squareCap(-ez, spread: 0.42)) }
            }
            for add in candidates {
                var ext = bf.extras
                var ok = true
                for dir in add {
                    let u = Self.unit(dir)
                    let re = ellipsoidRadius(j, along: u)
                    let reach = min(re * (add.count >= 4 ? 1.12 : 1.0), planeRoom(j, bf.rings, along: u, margin: 0.92))
                    if reach < 0.35 * re { ok = false; break }
                    let pt = p[j] + u * reach
                    if ext.contains(where: { (($0 - pt) * ($0 - pt)).sum().squareRoot() < 0.15 * re }) { ok = false; break }
                    ext.append(pt)
                }
                guard ok else { continue }
                if let made = hub(j, bf.rings, extras: ext), made.triangles == 0, made.minFacetRatio > curBest.minFacetRatio + ratioTie {
                    curBest = made; bestFull = made
                    if made.minFacetRatio >= 0.85 { return made }
                }
            }
        }
        if let bestFull, bestFull.minFacetRatio >= 0.78 { return bestFull }

        // 3. Subsets of axis poles on the joint's ellipsoid, fewest first.
        let keep = mirror.map { m in m.map[j] == j ? [1, 2, 0].filter { $0 != m.axis } : [1, 2, 0] } ?? [1, 2, 0]
        var directions: [D3] = []
        for axis in keep {
            var e = D3.zero
            e[axis] = 1
            directions += [e, -e]
        }
        let masks = (1..<(1 << directions.count)).sorted { ($0.nonzeroBitCount, $0) < ($1.nonzeroBitCount, $1) }
        for mask in masks {
            let extra = directions.indices.filter { mask & (1 << $0) != 0 }.map { directions[$0] }
            for roll in rollOptions {
                guard let rings = placed[roll], !rings.isEmpty, let made = hub(j, rings, poles: extra) else { continue }
                if made.triangles == 0 {
                    if made.minFacetRatio >= 0.88 { return made }
                    if bestFull == nil || made.minFacetRatio > bestFull!.minFacetRatio + ratioTie { bestFull = made }
                }
                if best == nil || made.triangles < best!.triangles
                    || (made.triangles == best!.triangles && made.minFacetRatio > best!.minFacetRatio + ratioTie) { best = made }
            }
        }
        // 3b. When still unpaired on the mirror plane, also try including the mirrored axis pole pair
        //     and (for elliptical joints) a box turned about the mirror axis.
        if bestFull == nil, let m = mirror, m.map[j] == j {
            var eMir = D3.zero; eMir[m.axis] = 1
            for mask in [0] + masks {
                var extra = [eMir, -eMir]
                for i in directions.indices where mask & (1 << i) != 0 { extra.append(directions[i]) }
                for roll in rollOptions {
                    guard let rings = placed[roll], !rings.isEmpty, let made = hub(j, rings, poles: extra) else { continue }
                    if made.triangles == 0 {
                        if bestFull == nil || made.minFacetRatio > bestFull!.minFacetRatio + ratioTie { bestFull = made }
                    }
                    if best == nil || made.triangles < best!.triangles
                        || (made.triangles == best!.triangles && made.minFacetRatio > best!.minFacetRatio + ratioTie) { best = made }
                }
            }
            if bestFull == nil && isElliptical(j) && m.axis != 2 {
                var mAxis = D3.zero; mAxis[m.axis] = 1
                for (turn, poles) in [(Double.pi / 4, false), (Double.pi / 4, true)] {
                    for roll in rollOptions {
                        guard let rings = placed[roll], !rings.isEmpty,
                              let made = box(j, rings, turn: turn, poles: poles, axisOverride: mAxis) else { continue }
                        if made.triangles == 0 {
                            if bestFull == nil || made.minFacetRatio > bestFull!.minFacetRatio + ratioTie { bestFull = made }
                        }
                        if best == nil || made.triangles < best!.triangles
                            || (made.triangles == best!.triangles && made.minFacetRatio > best!.minFacetRatio + ratioTie) { best = made }
                    }
                }
            }
        }
        if let bestFull { return bestFull }
        // If bare hull had 0 triangles, prefer it over a hull with leftover triangles unless bare is severely pinched.
        if let bareBest, bareBest.triangles == 0, bareBest.minFacetRatio >= 0.65 {
            if let b = best, b.triangles > 0 && bareBest.minFacetRatio < 0.45 && b.minFacetRatio > 0.75 { return quadifyRemaining(j, b) }
            return bareBest
        }
        // 4. Last resort: first try relaxed diagonal ladders on the best remaining candidates,
        //    then split interior non-ring edges along dual paths.
        var fallbackBest: Joint?
        for cand in [best, bareBest].compactMap({ $0 }) where cand.triangles > 0 {
            let local = cand.rings.flatMap { $0.corners.map { $0 - p[j] } } + cand.extras.map { $0 - p[j] }
            let twin = mirror.map { $0.map[j] == j } == true ? Self.pointMirror(local, axis: mirror!.axis) : nil
            let (mq, mr) = Self.mendedPass(cand.faces.filter { $0.count != 3 }, cand.faces.filter { $0.count == 3 },
                                           local, rings: cand.rings.count, mirror: twin, relaxed: true)
            var relaxed = cand
            relaxed.faces = mq + mr
            relaxed.triangles = mr.count
            if relaxed.triangles < cand.triangles {
                if fallbackBest == nil || relaxed.triangles < fallbackBest!.triangles
                    || (relaxed.triangles == fallbackBest!.triangles && relaxed.minFacetRatio > fallbackBest!.minFacetRatio + ratioTie) {
                    fallbackBest = relaxed
                }
            }
        }
        if let fallbackBest, fallbackBest.triangles == 0 { return fallbackBest }
        if let fallbackBest, best == nil || fallbackBest.triangles < best!.triangles { best = fallbackBest }

        var quadified: Joint?
        for cand in [best, bareBest].compactMap({ $0 }) where cand.triangles > 0 {
            let fixed = quadifyRemaining(j, cand)
            if fixed.triangles < cand.triangles {
                if quadified == nil || fixed.triangles < quadified!.triangles
                    || (fixed.triangles == quadified!.triangles && fixed.minFacetRatio > quadified!.minFacetRatio + ratioTie) {
                    quadified = fixed
                }
            }
        }
        if let quadified, best == nil || quadified.triangles < best!.triangles { best = quadified }
        guard let best else {
            throw ModelingError("skin point \(j): its links leave too close together for their radii; "
                + "spread them, make their radii smaller or the links longer")
        }
        return best
    }

    func rings(_ j: Int, roll: Double) -> [Ring]? {
        if let soft = rings(j, roll: roll, softGap: true) { return soft }
        return rings(j, roll: roll, softGap: false)
    }

    private func rings(_ j: Int, roll: Double, softGap: Bool) -> [Ring]? {
        let limbs = neighbours[j]
        let onPlaneMirror = mirror.flatMap { $0.map[j] == j ? $0 : nil }
        let twinSlot: [Int] = limbs.indices.map { k in
            guard let m = onPlaneMirror, m.map[limbs[k]] != limbs[k],
                  let idx = limbs.firstIndex(of: m.map[limbs[k]]) else { return k }
            return idx
        }
        var caps = limbs.map { n in length(j, n) * (neighbours[n].count >= 3 ? 0.45 : 0.9) }
        var distance = limbs.indices.map { k -> Double in
            let t = Self.unit(p[limbs[k]] - p[j])
            return min(ellipsoidRadius(j, along: t), caps[k])
        }
        var narrow = [Double](repeating: 1, count: limbs.count)
        let rolls = limbs.map { n in onPlaneMirror.map { $0.map[n] == n } == true ? 0 : roll }
        let eps = 1e-6 * size
        for _ in 0..<200 {
            var rings = [Ring]()
            rings.reserveCapacity(limbs.count)
            for k in limbs.indices {
                if let m = onPlaneMirror, twinSlot[k] < k {
                    let twin = rings[twinSlot[k]]
                    rings.append(Ring(center: Self.reflect(twin.center, m), t: Self.mirrored(twin.t, m),
                                      s: Self.mirrored(twin.s, m), radius: twin.radius, radiusB: twin.radiusB,
                                      through: twin.through != .zero ? Self.mirrored(twin.through, m) : .zero))
                } else {
                    var ring = jointRing(j, limbs[k], distance: distance[k], roll: rolls[k])
                    ring.radius *= narrow[k]
                    ring.radiusB *= narrow[k]
                    rings.append(ring)
                }
            }
            let corners = rings.map(\.corners)
            var nextCaps = caps
            var nextDistance = distance
            var shrinkCount = [Int](repeating: 0, count: limbs.count)
            var pushed = [Bool](repeating: false, count: limbs.count)
            var changed = false, clear = true
            for k in rings.indices {
                var above: [Int] = []
                let canSlide = softGap && distance[k] < caps[k] * 0.96
                for i in rings.indices where i != k {
                    let cosAngle = Self.dot(rings[k].t, rings[i].t)
                    let minR = min(rings[k].radius, rings[i].radius)
                    let gap = (canSlide && cosAngle > 0.25) ? max(eps, 0.36 * minR) : eps
                    var hit = corners[i].contains(where: { Self.dot($0 - rings[k].center, rings[k].t) > -gap })
                    if !hit && canSlide && cosAngle > 0.40 {
                        let minSepSq = (0.48 * minR) * (0.48 * minR)
                        outer: for ci in corners[i] {
                            for ck in corners[k] {
                                let d = ci - ck
                                if (d * d).sum() < minSepSq { hit = true; break outer }
                            }
                        }
                    }
                    if hit { above.append(i) }
                }
                guard !above.isEmpty else { continue }
                clear = false
                for i in above where caps[i] > caps[k] + eps && (!softGap || Self.dot(rings[i].t, rings[k].t) > 0.72) {
                    if caps[k] < nextCaps[i] {
                        nextCaps[i] = caps[k]
                        changed = true
                    }
                }
                if distance[k] < caps[k] {
                    pushed[k] = true
                    changed = true
                } else {
                    for i in above where narrow[i] > 0.25 {
                        shrinkCount[i] += 1
                        changed = true
                    }
                }
            }
            if clear { return rings }
            if !changed { return nil }
            for k in limbs.indices {
                if pushed[k] { nextDistance[k] = min(distance[k] * 1.08 + 0.01 * r[j], nextCaps[k]) }
                else { nextDistance[k] = min(distance[k], nextCaps[k]) }
                if shrinkCount[k] > 0 {
                    var nk = narrow[k]
                    for _ in 0..<shrinkCount[k] { nk = max(nk * 0.95, 0.25) }
                    narrow[k] = nk
                }
            }
            if onPlaneMirror != nil {
                for k in limbs.indices where twinSlot[k] < k {
                    let tk = twinSlot[k]
                    let c = min(nextCaps[k], nextCaps[tk])
                    let d = min(c, max(nextDistance[k], nextDistance[tk]))
                    let nw = min(narrow[k], narrow[tk])
                    nextCaps[k] = c; nextCaps[tk] = c
                    nextDistance[k] = d; nextDistance[tk] = d
                    narrow[k] = nw; narrow[tk] = nw
                }
            }
            caps = nextCaps
            distance = nextDistance
        }
        return nil
    }


    func planeRoom(_ j: Int, _ rings: [Ring], along direction: D3, margin: Double = 0.96) -> Double {
        var room = Double.infinity
        for ring in rings {
            let rise = Self.dot(direction, ring.t)
            if rise > 1e-6 { room = min(room, margin * Self.dot(ring.center - p[j], ring.t) / rise) }
        }
        return room
    }

    func box(_ j: Int, _ rings: [Ring], turn: Double, poles: Bool, axisOverride: D3? = nil) -> Joint? {
        var axis = axisOverride ?? D3(0, 1, 0)
        if axisOverride == nil {
            if isElliptical(j) { axis = D3(0, 0, 1) } else if let m = mirror, m.map[j] == j { axis = .zero; axis[m.axis] = 1 }
        }
        let ringCorners = rings.flatMap(\.corners)
        let ra = r[j], rb = r2[j], minR = min(ra, rb)
        var extras: [D3] = []
        var rawPoints: [D3] = []
        for x in [-1.0, 1.0] { for y in [-1.0, 1.0] { for z in [-1.0, 1.0] { rawPoints.append(D3(x * ra, y * ra, z * rb)) } } }
        if poles {
            rawPoints += [D3(ra, 0, 0), D3(-ra, 0, 0), D3(0, ra, 0), D3(0, -ra, 0), D3(0, 0, rb), D3(0, 0, -rb)]
        }
        for raw in rawPoints {
            let base = turn == 0 ? raw : Self.rotate(raw, about: axis, by: turn)
            let baseLen = (base * base).sum().squareRoot()
            guard baseLen > 0 else { continue }
            let direction = base / baseLen
            let reach = min(baseLen, planeRoom(j, rings, along: direction, margin: 0.92))
            guard reach >= 0.25 * ellipsoidRadius(j, along: direction) else { continue }
            let point = p[j] + direction * reach
            guard ringCorners.allSatisfy({ let d = $0 - point; return (d * d).sum().squareRoot() > 0.1 * minR }) else { continue }
            extras.append(point)
        }
        let corners = 4 * rings.count
        let localAll = (ringCorners + extras).map { $0 - p[j] }
        let hull = SkinHull(localAll)
        guard hull.closed else { return nil }
        var keptIdx: [Int] = [], keptExtras: [D3] = []
        for k in extras.indices where hull.corner[corners + k] {
            keptIdx.append(corners + k)
            keptExtras.append(extras[k])
        }
        guard !keptExtras.isEmpty else { return nil }
        if keptExtras.count == extras.count {
            return hubFromHull(j, rings, extras: keptExtras, local: localAll, hull: hull)
        }
        // Remap facet vertex indices without recomputing the hull.
        var remap = [Int](repeating: -1, count: localAll.count)
        for i in 0..<corners { remap[i] = i }
        for (newK, oldK) in keptIdx.enumerated() { remap[oldK] = corners + newK }
        let remappedFacets = hull.facets.map { $0.map { remap[$0] } }
        guard remappedFacets.allSatisfy({ $0.allSatisfy { $0 >= 0 } }) else {
            return hub(j, rings, extras: keptExtras)
        }
        let local = ringCorners.map { $0 - p[j] } + keptExtras.map { $0 - p[j] }
        var remappedHull = hull
        remappedHull.facets = remappedFacets
        return hubFromHull(j, rings, extras: keptExtras, local: local, hull: remappedHull)
    }

    func hub(_ j: Int, _ rings: [Ring], poles: [D3]) -> Joint? {
        var extras: [D3] = []
        for direction in poles {
            let re = ellipsoidRadius(j, along: direction)
            let reach = min(re, planeRoom(j, rings, along: direction, margin: 0.92))
            guard reach >= 0.25 * re else { return nil }
            extras.append(p[j] + direction * reach)
        }
        return hub(j, rings, extras: extras)
    }

    func hub(_ j: Int, _ rings: [Ring], extras: [D3]) -> Joint? {
        let local = rings.flatMap { $0.corners.map { $0 - p[j] } } + extras.map { $0 - p[j] }
        let hull = SkinHull(local), corners = 4 * rings.count
        guard hull.closed, (corners..<local.count).allSatisfy({ hull.corner[$0] }) else { return nil }
        return hubFromHull(j, rings, extras: extras, local: local, hull: hull)
    }

    private func hubFromHull(_ j: Int, _ rings: [Ring], extras: [D3], local: [D3], hull: SkinHull) -> Joint? {
        let corners = 4 * rings.count
        let twin = mirror.map { $0.map[j] == j } == true ? Self.pointMirror(local, axis: mirror!.axis) : nil
        var quads: [[Int]] = [], triangles: [[Int]] = []
        var minRatio = Double.infinity, worstNormal = D3.zero, ringFacesFound = 0
        for (fi, facet) in hull.facets.enumerated() {
            if facet.count == 4 && facet.allSatisfy({ $0 < corners && $0 / 4 == facet[0] / 4 }) {
                ringFacesFound += 1; continue
            }
            let n = hull.normals[fi]
            let dist = Self.dot(n, local[facet[0]])
            let re = ellipsoidRadius(j, along: n)
            if re > 0 && dist / re < minRatio - 1e-5 { minRatio = dist / re; worstNormal = n }
            if facet.count == 4 { quads.append(facet) }
            else if facet.count == 3 { triangles.append(facet) }
            else { Self.splitFacet(facet, mirror: twin, quads: &quads, triangles: &triangles) }
        }
        guard ringFacesFound == rings.count, (0..<corners).allSatisfy({ hull.corner[$0] }) else { return nil }
        let (paired, rest) = Self.paired(triangles, local, mirror: twin)
        let (mended, left) = Self.mended(quads + paired, rest, local, rings: rings.count, mirror: twin)
        return Joint(rings: rings, extras: extras, faces: mended + left, triangles: left.count,
                     minFacetRatio: minRatio.isFinite ? minRatio : 1.0, worstNormal: worstNormal)
    }

    /// Splits a convex hull polygon with five or more sides into quads and triangles while
    /// preserving any vertex mirror map (so symmetric coplanar junctions stay mirror-symmetric).
    private static func splitFacet(_ facet: [Int], mirror twin: [Int]?, quads: inout [[Int]], triangles: inout [[Int]]) {
        let c = facet.count
        if let twin {
            let member = Set(facet)
            if facet.allSatisfy({ member.contains(twin[$0]) }) {
                var a = -1, b = -1
                for i in 0..<c {
                    let j = (i + 1) % c
                    if twin[facet[i]] == facet[j] { a = i; b = j; break }
                    if a < 0 && twin[facet[i]] == facet[i] { a = i; b = i }
                }
                if a >= 0 {
                    var outQ: [[Int]] = [], outT: [[Int]] = [], ok = true
                    while true {
                        let a2 = (a + c - 1) % c, b2 = (b + 1) % c
                        if a2 == b { break }
                        if a2 == b2 { outT.append([facet[a], facet[b], facet[a2]]); break }
                        guard twin[facet[a2]] == facet[b2] else { ok = false; break }
                        if a == b { outT.append([facet[a2], facet[a], facet[b2]]) }
                        else { outQ.append([facet[a2], facet[a], facet[b], facet[b2]]) }
                        a = a2; b = b2
                    }
                    if ok { quads += outQ; triangles += outT; return }
                }
            }
            var k0 = 0
            for k in 1..<c {
                let vk = facet[k], v0 = facet[k0]
                let pk = (min(vk, twin[vk]), max(vk, twin[vk]))
                let p0 = (min(v0, twin[v0]), max(v0, twin[v0]))
                if pk < p0 { k0 = k }
            }
            let anchor = facet[k0]
            for i in 1..<(c - 1) { triangles.append([anchor, facet[(k0 + i) % c], facet[(k0 + i + 1) % c]]) }
            return
        }
        for i in 1..<(c - 1) { triangles.append([facet[0], facet[i], facet[i + 1]]) }
    }

    static func pointMirror(_ q: [D3], axis: Int) -> [Int]? {
        let scale = q.map { ($0 * $0).sum().squareRoot() }.max() ?? 1, tolerance = 1e-6 * max(scale, 1e-9)
        var map: [Int] = []
        for a in q {
            var m = a
            m[axis] = -m[axis]
            guard let b = q.indices.first(where: { let d = q[$0] - m; return (d * d).sum().squareRoot() <= tolerance }) else { return nil }
            map.append(b)
        }
        return map.indices.allSatisfy({ map[map[$0]] == $0 }) ? map : nil
    }

    static func paired(_ triangles: [[Int]], _ q: [D3], mirror: [Int]?) -> (quads: [[Int]], rest: [[Int]]) {
        let n = triangles.count, points = q.count
        guard n > 0 else { return ([], []) }
        var owner: [Int: Int] = [:]
        owner.reserveCapacity(n * 3)
        for (t, tri) in triangles.enumerated() { for e in 0..<3 { owner[tri[e] * points + tri[(e + 1) % 3]] = t } }
        func quad(_ t: Int, _ u: Int) -> [Int]? {
            let a = triangles[t]
            for e in 0..<3 where owner[a[(e + 1) % 3] * points + a[e]] == u {
                let x = a[e], y = a[(e + 1) % 3], c = a[(e + 2) % 3]
                guard let d = triangles[u].first(where: { $0 != x && $0 != y }) else { return nil }
                return [x, d, y, c]
            }
            return nil
        }
        func triNormal(_ a: Int, _ b: Int, _ c: Int) -> D3 { unit(cross(q[b] - q[a], q[c] - q[a])) }
        func score(_ face: [Int], _ t: Int, _ u: Int) -> Double {
            let nt = triNormal(triangles[t][0], triangles[t][1], triangles[t][2])
            let nu = triNormal(triangles[u][0], triangles[u][1], triangles[u][2])
            return sharpest(face, q) * (0.25 + 0.75 * max(0.0, dot(nt, nu)))
        }
        var options = [[(Int, Double)]](repeating: [], count: n)
        for t in 0..<n {
            for e in 0..<3 {
                let a = triangles[t][e], b = triangles[t][(e + 1) % 3]
                if let u = owner[b * points + a], let face = quad(t, u) { options[t].append((u, score(face, t, u))) }
            }
            options[t].sort {
                if abs($0.1 - $1.1) > 1e-4 { return $0.1 > $1.1 }
                return $0.0 < $1.0
            }
        }
        var twin: [Int]?
        if let mirror {
            var index: [[Int]: Int] = [:]
            for (t, tri) in triangles.enumerated() { index[tri.sorted()] = t }
            let map = triangles.map { tri in index[tri.map { mirror[$0] }.sorted()] ?? -1 }
            if map.allSatisfy({ $0 >= 0 }) { twin = map }
        }
        var partner = [Int](repeating: -1, count: n), budget = 4000
        func pairs(_ t: Int, _ u: Int) -> [(Int, Int)]? {
            guard let twin else { return [(t, u)] }
            let (a, b) = (twin[t], twin[u])
            if (a == t && b == u) || (a == u && b == t) { return [(t, u)] }
            guard a != b, a != t, a != u, b != t, b != u, partner[a] < 0, partner[b] < 0 else { return nil }
            return [(t, u), (a, b)]
        }
        func solve() -> Bool {
            var pick = -1, fewest = Int.max
            for t in 0..<n where partner[t] < 0 {
                var free = 0
                for opt in options[t] where partner[opt.0] < 0 { free += 1 }
                if free < fewest { (pick, fewest) = (t, free) }
                if free == 0 { break }
            }
            guard pick >= 0 else { return true }
            guard fewest > 0, budget > 0 else { return false }
            budget -= 1
            for (u, _) in options[pick] where partner[u] < 0 {
                guard let chosen = pairs(pick, u) else { continue }
                for (x, y) in chosen { partner[x] = y; partner[y] = x }
                if solve() { return true }
                for (x, y) in chosen { partner[x] = -1; partner[y] = -1 }
                if budget <= 0 { return false }
            }
            return false
        }
        if !solve() {
            partner = [Int](repeating: -1, count: n)
            for t in 0..<n where partner[t] < 0 {
                for (u, _) in options[t] where partner[u] < 0 {
                    guard let chosen = pairs(t, u) else { continue }
                    for (x, y) in chosen { partner[x] = y; partner[y] = x }
                    break
                }
            }
        }
        var quads: [[Int]] = [], rest: [[Int]] = []
        for t in 0..<n {
            if partner[t] < 0 { rest.append(triangles[t]) } else if t < partner[t], let face = quad(t, partner[t]) { quads.append(face) }
        }
        return (quads, rest)
    }

    static func sharpest(_ face: [Int], _ q: [D3]) -> Double {
        var best = Double.infinity
        let c = face.count
        for k in 0..<c {
            let o = q[face[k]], a = unit(q[face[(k + 1) % c]] - o), b = unit(q[face[(k + c - 1) % c]] - o)
            best = min(best, acos(max(-1, min(1, dot(a, b)))))
        }
        return best
    }

    static func mended(_ quads: [[Int]], _ rest: [[Int]], _ q: [D3], rings: Int,
                       mirror: [Int]?) -> (quads: [[Int]], rest: [[Int]]) {
        mendedPass(quads, rest, q, rings: rings, mirror: mirror, relaxed: false)
    }

    static func mendedPass(_ quads: [[Int]], _ rest: [[Int]], _ q: [D3], rings: Int,
                           mirror: [Int]?, relaxed: Bool) -> (quads: [[Int]], rest: [[Int]]) {
        guard !rest.isEmpty else { return (quads, rest) }
        let maxChain = relaxed ? 12 : 6
        let minSharp = relaxed ? 0.08 : 0.25
        let minFlat = relaxed ? -0.15 : 0.25
        let minDistFactor = relaxed ? 0.25 : 0.72
        let minDiag2 = relaxed ? -0.25 : 0.15
        var faces = (quads + rest).map(canonicalCycle).sorted(by: lexLess)
        let points = q.count
        func key(_ face: [Int]) -> [Int] { face.sorted() }
        func image(_ face: [Int]) -> [Int]? { mirror.map { m in face.reversed().map { m[$0] } } }
        func merged(_ chain: [Int]) -> [Int]? {
            var poly = faces[chain[0]]
            for f in chain.dropFirst() {
                let g = faces[f]
                guard let e = poly.indices.first(where: { e in
                    let x = poly[e], y = poly[(e + 1) % poly.count]
                    return g.indices.contains { g[$0] == y && g[($0 + 1) % g.count] == x }
                }) else { return nil }
                let x = poly[e], y = poly[(e + 1) % poly.count], k = g.firstIndex(of: x)!
                let a = (0..<poly.count).map { poly[(e + 1 + $0) % poly.count] }
                let b = (0..<g.count).map { g[(k + $0) % g.count] }
                poly = a + b.dropFirst().dropLast()
                guard poly.first == y, Set(poly).count == poly.count else { return nil }
            }
            return poly
        }
        var owner: [UInt64: Int] = [:]
        func used(_ u: Int, _ v: Int) -> Bool {
            if u < 4 * rings, v < 4 * rings, u / 4 == v / 4, (u - v + 4) % 4 != 2 { return true }
            return owner[edgeCode(u, v, stride: points)] != nil || owner[edgeCode(v, u, stride: points)] != nil
        }
        func goodQuad(_ f: [Int], minDist: Double) -> Double? {
            let s = sharpest(f, q)
            guard s > minSharp else { return nil }
            let a = q[f[0]], b = q[f[1]], c = q[f[2]], d = q[f[3]]
            let n1 = unit(cross(b - a, c - a)), n2 = unit(cross(c - a, d - a))
            guard n1 != .zero, n2 != .zero else { return nil }
            let flatness = dot(n1, n2)
            guard flatness > minFlat else { return nil }
            let navg = unit(n1 + n2)
            let mid = (a + b + c + d) * 0.25
            let dist = dot(navg, mid)
            guard dist > minDist * minDistFactor else { return nil }
            let n3 = unit(cross(c - b, d - b)), n4 = unit(cross(d - b, a - b))
            guard dot(n3, n4) > minDiag2 else { return nil }
            return s * (0.3 + 0.7 * max(0.0, flatness))
        }
        func ladders(_ a: [Int], minDist: Double) -> [[[Int]]] {
            let n = a.count, m = n / 2
            var out: [([[Int]], Double, [[Int]])] = []
            for s in 0..<m {
                let quads = (0..<(m - 1)).map { i in
                    [a[(s - i + n) % n], a[(s + 1 + i) % n], a[(s + 2 + i) % n], a[(s - i - 1 + 2 * n) % n]]
                }
                guard quads.dropFirst().allSatisfy({ !used($0[0], $0[1]) }) else { continue }
                var worst = Double.infinity, ok = true
                for quad in quads {
                    guard let sc = goodQuad(quad, minDist: minDist) else { ok = false; break }
                    if sc < worst { worst = sc }
                }
                if ok {
                    let sig = quads.map(canonicalCycle).sorted(by: lexLess)
                    out.append((quads, worst, sig))
                }
            }
            return out.sorted {
                if abs($0.1 - $1.1) > 1e-4 { return $0.1 > $1.1 }
                for (a, b) in zip($0.2, $1.2) where a != b { return lexLess(a, b) }
                return $0.2.count < $1.2.count
            }.map(\.0)
        }
        func tryApply(_ chain: [Int], index: [[Int]: Int]) -> Bool {
            guard chain.count <= maxChain, let poly = merged(chain) else { return false }
            let chainMinD = chain.map { f -> Double in
                let fv = faces[f]
                let na = unit(cross(q[fv[1]] - q[fv[0]], q[fv[2]] - q[fv[0]]))
                let c = fv.reduce(D3.zero) { $0 + q[$1] } / Double(fv.count)
                return dot(na, c)
            }.min() ?? 0
            var cut: [[Int]]?, removed = Set(chain)
            if mirror != nil {
                let mirrored = chain.compactMap { image(faces[$0]).flatMap { index[key($0)] } }
                guard mirrored.count == chain.count else { return false }
                if Set(mirrored) == Set(chain) {
                    cut = ladders(poly, minDist: chainMinD).first { quads in
                        Set(quads.map(key)) == Set(quads.compactMap { image($0).map(key) })
                    }
                } else if Set(mirrored).isDisjoint(with: chain) {
                    if let best = ladders(poly, minDist: chainMinD).first {
                        cut = best + best.compactMap(image)
                        removed.formUnion(mirrored)
                    }
                }
            } else {
                cut = ladders(poly, minDist: chainMinD).first
            }
            guard let cut else { return false }
            faces = (faces.indices.filter { !removed.contains($0) }.map { faces[$0] } + cut)
                .map(canonicalCycle).sorted(by: lexLess)
            return true
        }
        var progress = true
        while progress, faces.contains(where: { $0.count == 3 }) {
            progress = false
            var index: [[Int]: Int] = [:]
            owner = [:]
            for (f, face) in faces.enumerated() {
                index[key(face)] = f
                for e in face.indices { owner[edgeCode(face[e], face[(e + 1) % face.count], stride: points)] = f }
            }
            var faceTwin: [Int]?
            if let mirror {
                let mapped = faces.map { f in index[f.map { mirror[$0] }.sorted()] ?? -1 }
                if mapped.allSatisfy({ $0 >= 0 }) { faceTwin = mapped }
            }
            if let ft = faceTwin, let vt = mirror {
                var did = false
                for t in faces.indices where faces[t].count == 3 && ft[t] > t {
                    if let chain = shortestMirrorPairChain(from: t, faces: faces, owner: owner, stride: points, faceTwin: ft, maxHalf: maxChain / 2),
                       tryApply(chain, index: index) { did = true; break }
                }
                if did { progress = true; continue }
                for t in faces.indices where faces[t].count == 3 && ft[t] == t {
                    if let chain = shortestSelfMirroredChain(from: t, faces: faces, owner: owner, stride: points, vertexTwin: vt, faceTwin: ft, maxLen: maxChain),
                       tryApply(chain, index: index) { did = true; break }
                }
                if did { progress = true; continue }
            }
            search: for t in faces.indices where faces[t].count == 3 {
                var parent = [Int: Int](), queue = [t], found: [Int] = []
                parent[t] = t
                var head = 0
                while head < queue.count {
                    let f = queue[head]
                    head += 1
                    if f != t && faces[f].count == 3 { found.append(f); continue }
                    for e in faces[f].indices {
                        guard let g = owner[edgeCode(faces[f][(e + 1) % faces[f].count], faces[f][e], stride: points)],
                              parent[g] == nil else { continue }
                        parent[g] = f
                        queue.append(g)
                    }
                }
                for u in found {
                    var chain = [u]
                    while chain.last! != t { chain.append(parent[chain.last!]!) }
                    if tryApply(chain.reversed(), index: index) {
                        progress = true
                        break search
                    }
                }
            }
        }
        return (faces.filter { $0.count != 3 }, faces.filter { $0.count == 3 })
    }

    // MARK: Cage

    func build() throws -> PolyMesh {
        let count = p.count
        var positions: [D3] = [], faces: [[Int]] = [], aims: [Aim] = []
        var jointRings: [Int: (ring: Ring, ids: [Int])] = [:]
        var built: [Int: Joint] = [:]
        for j in 0..<count where neighbours[j].count >= 3 {
            var made: Joint
            if let m = mirror, m.map[j] < j, let twin = built[m.map[j]] {
                let limbs = neighbours[j], twinLimbs = neighbours[m.map[j]]
                let order = limbs.map { n in twinLimbs.firstIndex(of: m.map[n])! }
                let rings = order.map { k -> Ring in
                    let ring = twin.rings[k]
                    return Ring(center: Self.reflect(ring.center, m), t: Self.mirrored(ring.t, m), s: Self.mirrored(ring.s, m),
                                radius: ring.radius, radiusB: ring.radiusB,
                                through: ring.through != .zero ? Self.mirrored(ring.through, m) : .zero)
                }
                let back = order.enumerated().reduce(into: [Int](repeating: 0, count: order.count)) { $0[$1.element] = $1.offset }
                let corners = 4 * rings.count
                let faces = twin.faces.map { face in face.reversed().map { $0 >= corners ? $0 : 4 * back[$0 / 4] + 3 - $0 % 4 } }
                made = Joint(rings: rings, extras: twin.extras.map { Self.reflect($0, m) }, faces: faces, triangles: twin.triangles,
                             extraMargin: twin.extraMargin)
            } else {
                made = try joint(j)
            }
            built[j] = made
            var ids: [Int] = []
            let minRJ = min(r[j], r2[j])
            for (k, n) in neighbours[j].enumerated() {
                let ring = made.rings[k]
                let ringCorners = ring.corners
                positions += ringCorners
                let span = length(j, n), along = Self.dot(ring.center - p[j], ring.t)
                let frac = along / span
                let raInterp = r[j] + (r[n] - r[j]) * frac
                let rbInterp = r2[j] + (r2[n] - r2[j]) * frac
                var bendsNext = false
                if neighbours[n].count == 2 {
                    let other = neighbours[n][0] == j ? neighbours[n][1] : neighbours[n][0]
                    let nextDir = Self.unit(p[other] - p[n])
                    bendsNext = Self.dot(ring.t, nextDir) < 0.88
                }
                let maxScale = bendsNext ? 1.00 : 1.30
                let scaleA = ring.radius > 0 ? max(1.0, min(raInterp / ring.radius, maxScale)) : 1.0
                let scaleB = ring.radiusB > 0 ? max(1.0, min(rbInterp / ring.radiusB, isElliptical(j) ? 1.0 : maxScale)) : 1.0
                // On a short direct bridge between two round joints of comparable radius, a square
                // ring's flat side sags inside its corner limit distance. Lift the target smoothly
                // along the planar joint's open normal (weighted toward the wider joint) so the
                // side profile does not dip without pushing sideways into flanking limbs.
                var bridgeAxis = -1
                var bridgeScale = 1.0
                if neighbours[n].count >= 3 && !isElliptical(j) && !isElliptical(n) {
                    let rLo = min(r[j], r[n]), rHi = max(r[j], r[n])
                    let rRatio = rHi > 0 ? rLo / rHi : 0
                    let gap = max(0.0, span - r[j] - r[n])
                    if rRatio > 0.70 && gap < rLo {
                        let onP = mirror.map { $0.map[j] == j } == true
                        let ax = planarOpenAxis(of: made.rings, onPlane: onP)
                        if ax >= 0 {
                            let tR = min(1.0, (rRatio - 0.70) / 0.15)
                            let tG = min(1.0, (rLo - gap) / (0.5 * rLo))
                            let share = r[j] / rHi
                            bridgeAxis = ax
                            bridgeScale = 1.0 + 0.22 * tR * tG * share
                        }
                    }
                }
                var bridgeThrough = ring.through
                if bridgeAxis >= 0 {
                    var e = D3.zero; e[bridgeAxis] = 1
                    bridgeThrough = Self.unit(e - ring.t * Self.dot(e, ring.t))
                }
                let targetRing = Ring(center: ring.center, t: ring.t, s: ring.s,
                                      radius: ring.radius * scaleA,
                                      radiusB: ring.radiusB * scaleB * bridgeScale,
                                      through: bridgeThrough)
                for cIdx in ringCorners.indices {
                    var corner = ringCorners[cIdx]
                    if bridgeAxis >= 0 {
                        let rel = corner - ring.center
                        corner = ring.center + rel + bridgeThrough * (Self.dot(rel, bridgeThrough) * (bridgeScale - 1.0))
                        positions[positions.count - 4 + cIdx] = corner
                    }
                    let dir = Self.unit(corner - ring.center)
                    let baseDist = targetRing.ellipseDistance(along: dir)
                    let startDist = ((corner - ring.center) * (corner - ring.center)).sum().squareRoot()
                    // Keep every joint ring corner below every other ring's plane and on its side of a mirror plane.
                    var maxD = max(startDist * 1.6, baseDist * 1.8)
                    for (ok, other) in made.rings.enumerated() where ok != k {
                        let rise = Self.dot(dir, other.t)
                        if rise > 1e-6 {
                            let cosA = Self.dot(ring.t, other.t)
                            let sep = (cosA > 0.55 ? 0.22 : 0.03) * min(ring.radius, other.radius)
                            let gap = Self.dot(other.center - ring.center, other.t) - sep
                            maxD = min(maxD, max(startDist * 0.95, gap / rise))
                        }
                    }
                    if let m = mirror, m.map[j] == j, abs(ring.center[m.axis] - m.center) > 1e-6 * size {
                        let side = ring.center[m.axis] > m.center ? 1.0 : -1.0
                        if side * dir[m.axis] < -1e-6 {
                            let gap = abs(ring.center[m.axis] - m.center) - 0.025 * minRJ
                            maxD = min(maxD, max(startDist * 0.95, gap / (-side * dir[m.axis])))
                        }
                    }
                    aims.append(Aim(anchor: ring.center, distance: min(baseDist, maxD), slide: true, atLeast: true,
                                    minDist: 0.5 * startDist, maxDist: maxD, joint: j, isExtra: false))
                }
                ids += Array(positions.count - 4..<positions.count)
                jointRings[j * count + n] = (ring, Array(positions.count - 4..<positions.count))
            }
            for extra in made.extras {
                positions.append(extra)
                let dir = Self.unit(extra - p[j])
                let re = ellipsoidRadius(j, along: dir)
                let startD = ((extra - p[j]) * (extra - p[j])).sum().squareRoot()
                let ellJ = isElliptical(j)
                let rm = planeRoom(j, made.rings, along: dir, margin: made.extraMargin ?? (ellJ ? 1.24 : 1.28))
                let targetFactor = made.extraMargin != nil ? 1.02 : (ellJ ? 0.95 : 1.04)
                let target = min(targetFactor * re, rm)
                let maxD = min(max((ellJ ? 2.40 : 2.15) * re, startD * (ellJ ? 1.70 : 1.65)), max(startD, rm))
                aims.append(Aim(anchor: p[j], distance: target, slide: true, atLeast: false,
                                minDist: max(0.85 * re, min(startD * 0.8, re * 1.1)), maxDist: maxD, joint: j, isExtra: true))
                ids.append(positions.count - 1)
            }
            faces += made.faces.map { $0.map { ids[$0] } }
        }

        // Runs of links from joints and free ends to the next joint or free end.
        var done = Set<EdgeKey>()
        var checkRingPoints: [Int] = []
        for start in 0..<count where neighbours[start].count != 2 {
            if neighbours[start].isEmpty {
                let c = p[start], ha = r[start], hb = r2[start]
                let offsets: [(Double, Double, Double)] = [(-1, -1, -1), (1, -1, -1), (1, 1, -1), (-1, 1, -1),
                                                           (-1, -1, 1), (1, -1, 1), (1, 1, 1), (-1, 1, 1)]
                for (x, y, z) in offsets {
                    let pt = c + D3(x * ha, y * ha, z * hb)
                    let dir = Self.unit(pt - c)
                    positions.append(pt)
                    aims.append(Aim(anchor: c, distance: ellipsoidRadius(start, along: dir)))
                }
                let b = positions.count - 8
                faces += [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]].map { $0.map { b + $0 } }
                continue
            }
            for next in neighbours[start] where !done.contains(EdgeKey(start, next)) {
                var run = [start, next]
                while neighbours[run.last!].count == 2 {
                    let v = run.last!, w = neighbours[v][0] == run[run.count - 2] ? neighbours[v][1] : neighbours[v][0]
                    run.append(w)
                }
                for k in 1..<run.count { done.insert(EdgeKey(run[k - 1], run[k])) }
                if neighbours[run[0]].count < 3 && neighbours[run.last!].count >= 3 {
                    run.reverse()
                } else if let m = mirror, (neighbours[run[0]].count >= 3) == (neighbours[run.last!].count >= 3) {
                    let a = run[0], b = run.last!
                    if min(b, m.map[b]) < min(a, m.map[a]) { run.reverse() }
                }
                try tube(run, jointRings: jointRings, positions: &positions, faces: &faces, aims: &aims,
                         checkRingPoints: &checkRingPoints)
            }
        }

        // Precompute topology, Catmull-Clark limit stencils, base rays, and per-joint vertex lists once.
        let nV = positions.count
        let topo = SkinTopo(vertexCount: nV, faces: faces)
        let stencil = SkinStencil(vertexCount: nV, faces: faces)
        let baseRays = rays(positions, aims)

        var jointVerts = [[Int]](repeating: [], count: count)
        var ringVerts = [[Int]](repeating: [], count: count)
        var activeJoints: [Int] = []
        var jointFaces = [[Int]](repeating: [], count: count)
        for k in 0..<nV {
            if aims[k].joint >= 0 { jointVerts[aims[k].joint].append(k) }
            if aims[k].ringPoint >= 0 { ringVerts[aims[k].ringPoint].append(k) }
        }
        for j in 0..<count where neighbours[j].count >= 3 && (mirror.map { $0.map[j] >= j } ?? true) {
            activeJoints.append(j)
            var seen = Set<Int>(), flist: [Int] = []
            for v in jointVerts[j] {
                for fi in topo.vFaceStart[v]..<topo.vFaceStart[v + 1] {
                    let f = topo.vFaces[fi]
                    if seen.insert(f).inserted { flist.append(f) }
                }
            }
            flist.sort()
            jointFaces[j] = flist
        }
        let checkRings = checkRingPoints.filter { rp in mirror.map { m in m.map[rp] >= rp } ?? true }
        var ringFaces: [Int: [Int]] = [:]
        for rp in checkRings {
            var seen = Set<Int>(), flist: [Int] = []
            for v in ringVerts[rp] {
                for fi in topo.vFaceStart[v]..<topo.vFaceStart[v + 1] {
                    let f = topo.vFaces[fi]
                    if seen.insert(f).inserted { flist.append(f) }
                }
            }
            flist.sort()
            ringFaces[rp] = flist
        }

        var scale = [Double](repeating: 1, count: nV)
        var fit = baseRays.map(\.start)
        var scratch = baseRays.map(\.start)
        var currentRays = baseRays
        var localSub = SkinLocalSubdiv(topo: topo)
        let hasChecks = !activeJoints.isEmpty || !checkRings.isEmpty
        var jointDirty = [Bool](repeating: true, count: count)
        var ringDirty = [Bool](repeating: true, count: count)
        var lastRatio = [Double](repeating: 1.0, count: count)

        var faceHits: [(D3, Double)] = []
        faceHits.reserveCapacity(64)
        var weightedDirs: [(D3, Double)] = []
        weightedDirs.reserveCapacity(64)
        let tieBand = 0.025

        for round in 0...5 {
            for k in 0..<nV { currentRays[k].distance = baseRays[k].distance * scale[k] }
            let ok = stencil.fit(&fit, scratch: &scratch, rays: currentRays, size: size)
            if !ok { fit = positions; break }
            if round == 5 || !hasChecks { break }
            localSub.beginRound()
            var settled = true

            for j in activeJoints where jointDirty[j] {
                faceHits.removeAll(keepingCapacity: true)
                var minRatio = Double.infinity
                for f in jointFaces[j] {
                    let (pos, dSq) = localSub.closestFace(to: p[j], face: f, positions: fit)
                    guard dSq.isFinite && dSq > 0 else { continue }
                    let dist = dSq.squareRoot()
                    let u = (pos - p[j]) / dist
                    let re = ellipsoidRadius(j, along: u)
                    let ratio = dist / re
                    if ratio < minRatio { minRatio = ratio }
                    faceHits.append((u, ratio))
                }
                let target = 0.955
                guard minRatio.isFinite && minRatio < target else { jointDirty[j] = false; continue }
                if round >= 3 && minRatio <= lastRatio[j] + 1e-4 { jointDirty[j] = false; continue }
                lastRatio[j] = minRatio
                settled = false
                weightedDirs.removeAll(keepingCapacity: true)
                let onPlane = mirror.map { $0.map[j] == j } == true
                for (u, ratio) in faceHits where ratio < minRatio + tieBand {
                    let t = 1.0 - (ratio - minRatio) / tieBand
                    let w = t * t
                    weightedDirs.append((u, w))
                    if onPlane, let m = mirror { weightedDirs.append((Self.mirrored(u, m), w)) }
                }
                let boost = target / minRatio - 1.0
                var targets = [(j, false)]
                if let m = mirror, m.map[j] != j { targets.append((m.map[j], true)) }
                for (joint, flip) in targets {
                    let hasExtra = built[joint]?.extras.isEmpty == false
                    var movedAny = false
                    for k in jointVerts[joint] {
                        let d = Self.unit(positions[k] - p[joint])
                        let qd = (flip && mirror != nil) ? Self.mirrored(d, mirror!) : d
                        var facing = 0.0
                        for (u, w) in weightedDirs {
                            let a = max(0.0, Self.dot(qd, u))
                            if a > 0.1 {
                                let v = w * a * a
                                if v > facing { facing = v }
                            }
                        }
                        guard facing > 0 else { continue }
                        let lowT = max(0.0, min(1.0, (0.90 - minRatio) / 0.08))
                        let ringWeight = hasExtra ? (0.55 + 0.35 * lowT) : 1.0
                        let weight = aims[k].isExtra ? 1.15 : ringWeight
                        let prev = scale[k]
                        let boostT = max(0.0, min(1.0, (0.85 - minRatio) / 0.12))
                        let cap = aims[k].isExtra ? (1.55 + 0.75 * boostT) : (1.35 + 0.50 * boostT)
                        scale[k] = min(scale[k] * (1.0 + boost * facing * weight), cap)
                        if scale[k] > prev + 1e-6 { movedAny = true }
                    }
                    if !movedAny { jointDirty[j] = false }
                }
            }

            for rp in checkRings where ringDirty[rp] {
                guard let fl = ringFaces[rp] else { ringDirty[rp] = false; continue }
                let minR = min(r[rp], r2[rp])
                faceHits.removeAll(keepingCapacity: true)
                var minRatio = Double.infinity
                for f in fl {
                    let (pos, dSq) = localSub.closestFace(to: p[rp], face: f, positions: fit)
                    guard dSq.isFinite && dSq > 0 else { continue }
                    let dist = dSq.squareRoot()
                    let ratio = dist / minR
                    if ratio < minRatio { minRatio = ratio }
                    faceHits.append(((pos - p[rp]) / dist, ratio))
                }
                let isLeaf = neighbours[rp].count == 1
                let target = isLeaf ? 0.88 : 0.89
                guard minRatio.isFinite && minRatio < target else { ringDirty[rp] = false; continue }
                settled = false
                weightedDirs.removeAll(keepingCapacity: true)
                let onPlane = mirror.map { $0.map[rp] == rp } == true
                for (u, ratio) in faceHits where ratio < minRatio + tieBand {
                    let t = 1.0 - (ratio - minRatio) / tieBand
                    let w = t * t
                    weightedDirs.append((u, w))
                    if onPlane, let m = mirror { weightedDirs.append((Self.mirrored(u, m), w)) }
                }
                let boost = target / minRatio - 1.0
                var targets = [(rp, false)]
                if let m = mirror, m.map[rp] != rp { targets.append((m.map[rp], true)) }
                let boostT = max(0.0, min(1.0, (0.85 - minRatio) / 0.12))
                let cap = 1.40 + 0.60 * boostT
                for (tp, flip) in targets {
                    var movedAny = false
                    for k in ringVerts[tp] {
                        let d = Self.unit(positions[k] - p[tp])
                        let qd = (flip && mirror != nil) ? Self.mirrored(d, mirror!) : d
                        var facing = 0.0
                        for (u, w) in weightedDirs {
                            let a = max(0.0, Self.dot(qd, u))
                            if a > 0.05 {
                                let v = w * a
                                if v > facing { facing = v }
                            }
                        }
                        guard facing > 0 else { continue }
                        let prev = scale[k]
                        scale[k] = min(scale[k] * (1.0 + boost * facing * 1.15), cap)
                        if scale[k] > prev + 1e-6 { movedAny = true }
                    }
                    if !movedAny { ringDirty[rp] = false }
                }
            }

            if settled { break }
        }
        positions = fit
        if let m = mirror { Self.snap(&positions, m, size: size) }
        return try Self.mesh(positions, faces, size: size)
    }

    static func mesh(_ positions: [D3], _ faces: [[Int]], size: Double) throws -> PolyMesh {
        var builder = PolyBuilder(positions: positions.map { V3($0) })
        for face in faces {
            builder.face(face, Self.projected(face.map { positions[$0] }, size: size), part: 0)
        }
        return try builder.build()
    }

    static func mirrored(_ v: D3, _ m: Mirror) -> D3 {
        var v = v
        v[m.axis] = -v[m.axis]
        return v
    }

    /// Pending ring before RMF twist is applied; `fanAxis` / `fanMitre` handle acute bends cleanly without crossing the mitre plane.
    private struct RingSpec {
        var ring: Ring
        var aim: Aim?
        /// For bend helper rings: offset corners backward along `fanStep` (unit link dir away from bend) so they stay past the mitre plane.
        var fanOrigin: D3 = .zero
        var fanMitreNormal: D3 = .zero // points toward the bend (mitre plane)
        var fanStep: D3 = .zero        // points away from the bend along link
        var fanGap: Double = 0
        var fanOuterScale: Double = 1.0
        var fanMaxBack: Double = 0
        var fanRa0: Double = 0, fanRa1: Double = 0
        var fanRb0: Double = 0, fanRb1: Double = 0
        var fanLen: Double = 0
        var isFan: Bool = false
        var isMitreClamp: Bool = false
        var fanPoint: Int = -1
    }

    private func tube(_ run: [Int], jointRings: [Int: (ring: Ring, ids: [Int])],
                      positions: inout [D3], faces: inout [[Int]], aims: inout [Aim],
                      checkRingPoints: inout [Int]) throws {
        let count = p.count, last = run.count - 1
        let first = jointRings[run[0] * count + run[1]], final = jointRings[run[last] * count + run[last - 1]]
        var specs: [RingSpec] = []
        let runElliptical = run.contains { isElliptical($0) }
        for (i, v) in run.enumerated() {
            if i == 0, let joint = first {
                specs.append(RingSpec(ring: joint.ring, aim: nil))
            } else if i == last, let joint = final {
                var ring = joint.ring
                ring.t = -ring.t
                specs.append(RingSpec(ring: ring, aim: nil))
            } else if i == 0 || i == last {
                let t = Self.unit(i == 0 ? p[run[1]] - p[v] : p[v] - p[run[i - 1]])
                let ell = isElliptical(v)
                let (s, th): (D3, D3)
                if let m = mirror, m.map[v] < v {
                    let (ts, tth) = ringSide(Self.mirrored(t, m), elliptical: ell)
                    s = Self.mirrored(ts, m)
                    th = tth != .zero ? Self.mirrored(tth, m) : .zero
                } else {
                    (s, th) = ringSide(t, elliptical: ell)
                }
                let isFlat = flat.contains(v)
                let ring = Ring(center: p[v], t: t, s: s, radius: r[v], radiusB: r2[v], through: th)
                let nb = i == 0 ? run[1] : run[i - 1]
                let needsLeafCheck = !isFlat && (max(r[v], r[nb]) > 1.45 * min(r[v], r[nb])
                    || length(v, nb) < 3.0 * max(r[v], r[nb]) || isElliptical(v) || isElliptical(nb))
                let aim = Aim(anchor: p[v], distance: r[v], slide: true, minDist: r[v] * 1.10, ringPoint: needsLeafCheck ? v : -1)
                var tip = ring
                tip.center = p[v] + t * (i == 0 ? -r[v] : r[v]) * 0.85
                tip.radius = r[v] / 2
                tip.radiusB = r2[v] / 2
                let cap = Aim(anchor: p[v], distance: r[v] * 1.045, ringPoint: needsLeafCheck ? v : -1)
                if isFlat {
                    specs.append(RingSpec(ring: ring, aim: aim))
                } else {
                    if needsLeafCheck { checkRingPoints.append(v) }
                    if i == 0 { specs += [RingSpec(ring: tip, aim: cap), RingSpec(ring: ring, aim: aim)] }
                    else { specs += [RingSpec(ring: ring, aim: aim), RingSpec(ring: tip, aim: cap)] }
                }
            } else {
                let before = run[i - 1], after = run[i + 1]
                let into = Self.unit(p[v] - p[before]), out = Self.unit(p[after] - p[v])
                let t = Self.unit(into + out)
                guard t != .zero else { throw ModelingError("skin turns straight back on itself at point \(v)") }
                let cosDeflect = Self.dot(into, out)
                let sinHalf = max(Self.dot(t, out), 1e-4)
                let bend = Self.unit(out - into)
                // Only add helper rings when the deflection exceeds ~40 degrees (interior angle < 140 degrees);
                // gentler bends stay accurate and smooth with a single mitred ring.
                let sinHalfDeflect = ((1.0 - max(-1.0, min(1.0, cosDeflect))) * 0.5).squareRoot()
                let lenA0 = length(before, v), lenB0 = length(v, after)
                let roomA0 = Self.dot(p[v] - specs.last!.ring.center, into)
                let roomB0 = i + 1 == last && final != nil ? Self.dot(final!.ring.center - p[v], out) : lenB0
                let rv0 = max(r[v], r2[v])
                let drift = (min(roomA0, lenA0) + min(roomB0, lenB0)) * sinHalfDeflect / 6.0
                let sharp = drift > 0.04 * rv0 || cosDeflect < 0.85
                let lenA = lenA0, lenB = lenB0
                let roomA = roomA0
                let roomB = i + 1 == last && final != nil ? Self.dot(final!.ring.center - p[v], out) : 0.8 * lenB
                let rv = rv0
                let dA = min(rv, 0.4 * lenA, 0.5 * roomA), dB = min(rv, 0.4 * lenB, 0.5 * roomB)
                let needFan = cosDeflect < 0.80
                let maxBackA = min(0.85 * lenA, max(dA, 0.78 * roomA))
                let maxBackB = min(0.85 * lenB, max(dB, 0.78 * roomB))
                // Skip a helper ring when a neighbouring ring is already within ~1.25 * rv (e.g. a shoulder
                // or hip joint ring right next to the bend), where an extra ring only creates a crowded Z-fold.
                let minRoomA = (i == 1 && first != nil) ? 1.25 * rv : 0.5 * rv
                let minRoomB = (i + 1 == last && final != nil) ? 1.25 * rv : 0.5 * rv

                let hairpin = sinHalf < 0.65
                let dGuardA = min(0.55 * lenA, 0.72 * roomA, 2.6 * rv)
                if hairpin && dGuardA >= 1.6 * rv && roomA >= 2.2 * rv {
                    let frac = dGuardA / lenA
                    let c = p[v] - into * dGuardA
                    let ra = r[v] + (r[before] - r[v]) * frac, rb = r2[v] + (r2[before] - r2[v]) * frac
                    let ell = abs(ra - rb) > 1e-12 * max(ra, rb, 1e-12)
                    let (s, th) = ringSide(into, elliptical: ell)
                    specs.append(RingSpec(ring: Ring(center: c, t: into, s: s, radius: ra, radiusB: rb, through: th),
                                          aim: Aim(anchor: c, distance: ra, slide: true)))
                }
                if sharp && dA >= 0.25 * rv && roomA >= minRoomA {
                    let frac = dA / lenA
                    let c = p[v] - into * dA
                    let ra = r[v] + (r[before] - r[v]) * frac, rb = r2[v] + (r2[before] - r2[v]) * frac
                    let ell = abs(ra - rb) > 1e-12 * max(ra, rb, 1e-12)
                    let (s, th) = ringSide(into, elliptical: ell)
                    var spec = RingSpec(ring: Ring(center: c, t: into, s: s, radius: ra, radiusB: rb, through: th),
                                        aim: Aim(anchor: c, distance: ra, slide: true))
                    if needFan {
                        spec.isFan = true
                        spec.fanPoint = v
                        spec.fanOrigin = p[v]
                        spec.fanMitreNormal = t
                        spec.fanStep = -into
                        spec.fanGap = 0.30 * rv * max(sinHalf, 0.2)
                        spec.fanOuterScale = sinHalf < 0.68 ? (0.42 * (sinHalf / 0.68) - 0.28) : 1.0
                        spec.fanMaxBack = (hairpin && dGuardA >= 1.6 * rv && roomA >= 2.2 * rv) ? min(maxBackA, dGuardA - 0.15 * rv) : maxBackA
                        spec.fanLen = lenA
                        spec.fanRa0 = r[v]; spec.fanRa1 = r[before]; spec.fanRb0 = r2[v]; spec.fanRb1 = r2[before]
                    }
                    specs.append(spec)
                }

                let ell = isElliptical(v)
                let (s, th) = ringSide(t, elliptical: ell)
                let maxCrotch = min(0.8 * min(lenA, lenB), rv / max(sinHalf, 0.5))
                let widen = min(1.0 / max(sinHalf, 0.5), max(1.0, maxCrotch / max(rv, 1e-9)))
                checkRingPoints.append(v)
                var midSpec = RingSpec(
                    ring: Ring(center: p[v], t: t, s: s, radius: r[v], radiusB: r2[v], through: th, bend: bend, widen: widen,
                               outerTaper: sinHalf < 0.70 ? (0.58 + 0.42 * (sinHalf / 0.70)) : 1.0),
                    aim: Aim(anchor: p[v], distance: r[v], shapes: [
                        SkinShape(p[v], r[v], p[v], r[v]),
                        SkinShape(p[before], r[before], p[v], r[v]),
                        SkinShape(p[v], r[v], p[after], r[after])],
                        slide: true,
                        maxDist: max(2.1 * rv, maxCrotch * 1.65), ringPoint: v))
                // Prevent a bend's inner corner from stepping behind an adjacent joint ring (e.g. pelvis/thigh crotch).
                if i == 1 && first != nil && roomA < 1.5 * rv && cosDeflect < 0.90 {
                    midSpec.isMitreClamp = true
                    midSpec.fanOrigin = first!.ring.center
                    midSpec.fanMitreNormal = -into
                    midSpec.fanStep = out
                    midSpec.fanGap = 0.38 * rv
                    midSpec.fanMaxBack = min(0.45 * lenB, rv)
                    midSpec.fanLen = lenB
                    midSpec.fanRa0 = r[v]; midSpec.fanRa1 = r[after]; midSpec.fanRb0 = r2[v]; midSpec.fanRb1 = r2[after]
                }
                specs.append(midSpec)

                let dGuardB = min(0.55 * lenB, 0.72 * roomB, 2.6 * rv)
                if sharp && dB >= 0.25 * rv && roomB >= minRoomB {
                    let frac = dB / lenB
                    let c = p[v] + out * dB
                    let ra = r[v] + (r[after] - r[v]) * frac, rb = r2[v] + (r2[after] - r2[v]) * frac
                    let ell = abs(ra - rb) > 1e-12 * max(ra, rb, 1e-12)
                    let (s, th) = ringSide(out, elliptical: ell)
                    var spec = RingSpec(ring: Ring(center: c, t: out, s: s, radius: ra, radiusB: rb, through: th),
                                        aim: Aim(anchor: c, distance: ra, slide: true))
                    if needFan {
                        spec.isFan = true
                        spec.fanPoint = v
                        spec.fanOrigin = p[v]
                        spec.fanMitreNormal = -t
                        spec.fanStep = out
                        spec.fanGap = 0.30 * rv * max(sinHalf, 0.2)
                        spec.fanOuterScale = sinHalf < 0.68 ? (0.42 * (sinHalf / 0.68) - 0.28) : 1.0
                        spec.fanMaxBack = (hairpin && dGuardB >= 1.6 * rv && roomB >= 2.2 * rv) ? min(maxBackB, dGuardB - 0.15 * rv) : maxBackB
                        spec.fanLen = lenB
                        spec.fanRa0 = r[v]; spec.fanRa1 = r[after]; spec.fanRb0 = r2[v]; spec.fanRb1 = r2[after]
                    }
                    specs.append(spec)
                }
                if hairpin && dGuardB >= 1.6 * rv && roomB >= 2.2 * rv {
                    let frac = dGuardB / lenB
                    let c = p[v] + out * dGuardB
                    let ra = r[v] + (r[after] - r[v]) * frac, rb = r2[v] + (r2[after] - r2[v]) * frac
                    let ell = abs(ra - rb) > 1e-12 * max(ra, rb, 1e-12)
                    let (s, th) = ringSide(out, elliptical: ell)
                    specs.append(RingSpec(ring: Ring(center: c, t: out, s: s, radius: ra, radiusB: rb, through: th),
                                          aim: Aim(anchor: c, distance: ra, slide: true)))
                }
            }
        }
        let end = specs.count - 1
        var sides = [specs[0].ring.s], along = [0.0]
        for i in 1...end {
            let v1 = specs[i].ring.center - specs[i - 1].ring.center, c1 = Self.dot(v1, v1)
            let s = sides[i - 1], tPrev = specs[i - 1].ring.t
            let sl = c1 > 1e-24 ? s - v1 * (2 / c1 * Self.dot(v1, s)) : s
            let tl = c1 > 1e-24 ? tPrev - v1 * (2 / c1 * Self.dot(v1, tPrev)) : tPrev
            let v2 = specs[i].ring.t - tl, c2 = Self.dot(v2, v2)
            let carried = c2 > 1e-24 ? sl - v2 * (2 / c2 * Self.dot(v2, sl)) : sl
            sides.append(Self.unit(carried - specs[i].ring.t * Self.dot(carried, specs[i].ring.t)))
            along.append(along[i - 1] + c1.squareRoot())
        }
        let tEnd = specs[end].ring.t, target = specs[end].ring.s, carried = sides[end]
        let turn = final == nil ? 0 : atan2(Self.dot(Self.cross(carried, target), tEnd), Self.dot(carried, target))
        let quarters = Self.roundHalfZero(turn / (.pi / 2)), twist = turn - quarters * .pi / 2
        let shift = ((Int(quarters) % 4) + 4) % 4
        var ids: [[Int]] = []
        for i in 0...end {
            if i == 0, let joint = first {
                ids.append(joint.ids)
            } else if i == end, let joint = final {
                ids.append((0..<4).map { c in joint.ids[3 - ((c - shift + 4) % 4)] })
            } else {
                var ring = specs[i].ring
                if !runElliptical || !ring.isElliptical {
                    ring.s = Self.rotate(sides[i], about: ring.t, by: twist * along[i] / max(along[end], 1e-30))
                } else {
                    // Align elliptical ring corners with its principal (across, through) axes, picking the
                    // quarter-turn closest to the carried RMF side in a reflection-equivariant way.
                    let th = ring.through != .zero ? ring.through : Self.throughAxis(for: ring.t)
                    let ac = Self.unit(Self.cross(th, ring.t))
                    let da = Self.dot(sides[i], ac), dt = Self.dot(sides[i], th)
                    if abs(da) >= abs(dt) - 1e-4 {
                        ring.s = da >= 0 ? ac : -ac
                    } else {
                        ring.s = dt >= 0 ? th : -th
                    }
                }
                let baseAim = specs[i].aim!
                let spec = specs[i]
                let corners = ring.corners
                for (cIdx, corner) in corners.enumerated() {
                    if spec.isMitreClamp {
                        let into = -spec.fanMitreNormal
                        let ahead = Self.dot(corner - spec.fanOrigin, into)
                        var pos = corner
                        var a = baseAim
                        if ahead < spec.fanGap {
                            let denom = max(Self.dot(spec.fanStep, into), 0.25)
                            let shift = min((spec.fanGap - ahead) / denom, spec.fanMaxBack)
                            pos = corner + spec.fanStep * shift
                            a.anchor = ring.center + spec.fanStep * shift
                        }
                        positions.append(pos)
                        aims.append(a)
                    } else if spec.isFan {
                        let o = corner - ring.center
                        let sinH = max(Self.dot(-spec.fanStep, spec.fanMitreNormal), 1e-3)
                        let dBase = ((ring.center - spec.fanOrigin) * (ring.center - spec.fanOrigin)).sum().squareRoot()
                        let proj = Self.dot(o, spec.fanMitreNormal)
                        let dNeed = (proj + spec.fanGap) / sinH
                        let dOuter = dBase * spec.fanOuterScale
                        let dCap = min(spec.fanMaxBack, max(dBase, 2.25 * max(ring.radius, ring.radiusB)))
                        let d = min(max(proj > 0 ? dBase : dOuter, dNeed), dCap)
                        let dir = Self.unit(o)
                        var dFinal = d
                        let ra = spec.fanRa0 + (spec.fanRa1 - spec.fanRa0) * (d / max(spec.fanLen, 1e-12))
                        if i > 0 && specs[i - 1].isMitreClamp {
                            let prevPos = positions[ids[i - 1][cIdx]]
                            let prevAlong = Self.dot(prevPos - spec.fanOrigin, spec.fanStep)
                            let need = prevAlong + 0.58 * ra
                            if dFinal < need { dFinal = min(need, spec.fanMaxBack) }
                        }
                        let dClamped = max(0.0, dFinal)
                        let anchorF = spec.fanOrigin + spec.fanStep * dFinal
                        let fracF = dClamped / max(spec.fanLen, 1e-12)
                        let raF = spec.fanRa0 + (spec.fanRa1 - spec.fanRa0) * fracF
                        let rbF = spec.fanRb0 + (spec.fanRb1 - spec.fanRb0) * fracF
                        var localRingF = ring
                        localRingF.center = anchorF; localRingF.radius = raF; localRingF.radiusB = rbF
                        var pos = anchorF + o * (raF / max(ring.radius, 1e-12))
                        var a = baseAim
                        if spec.fanOuterScale < 0.99 && proj <= 0 {
                            let rel = pos - spec.fanOrigin
                            let relDir = Self.unit(rel)
                            pos = spec.fanOrigin + relDir * raF
                            a.anchor = spec.fanOrigin
                            a.distance = raF * 0.98
                            a.maxDist = raF * 2.00
                            a.ringPoint = spec.fanPoint
                        } else {
                            a.anchor = anchorF
                            a.distance = localRingF.ellipseDistance(along: dir)
                        }
                        positions.append(pos)
                        aims.append(a)
                    } else {
                        positions.append(corner)
                        var a = baseAim
                        let dir = Self.unit(corner - ring.center)
                        if ring.outerTaper < 0.999 && Self.dot(dir, ring.bend) < 0 {
                            let arch = 0.76 + 0.24 * ring.outerTaper
                            a.distance *= arch
                            a.shapes = []
                        }
                        if ring.isElliptical && a.shapes.isEmpty && a.slide {
                            let ed = ring.ellipseDistance(along: dir)
                            a.distance = ed
                            if a.minDist > 0 { a.minDist = ed * 1.10 }
                        } else if ring.isElliptical && !a.slide {
                            // Tip cap on an elliptical free end: ellipsoid `(r, r, r2)` in the ring's `(t, across, through)` frame.
                            let v = i == 0 ? run[0] : run[last]
                            let dTip = Self.unit(corner - a.anchor)
                            let th = ring.through != .zero ? ring.through : Self.throughAxis(for: ring.t)
                            let ac = Self.unit(Self.cross(th, ring.t))
                            let ct = Self.dot(dTip, ring.t) / r[v]
                            let ca = Self.dot(dTip, ac) / r[v]
                            let cb = Self.dot(dTip, th) / r2[v]
                            let q = ct * ct + ca * ca + cb * cb
                            let re = q > 0 ? 1.0 / q.squareRoot() : min(r[v], r2[v])
                            a.distance = 1.045 * re
                        }
                        aims.append(a)
                    }
                }
                ids.append(Array(positions.count - 4..<positions.count))
            }
        }
        for i in 0..<end {
            let a = ids[i], b = ids[i + 1]
            for c in 0..<4 { faces.append([a[c], a[(c + 1) % 4], b[(c + 1) % 4], b[c]]) }
        }
        if first == nil { faces.append(ids[0].reversed()) }
        if final == nil { faces.append(ids[end]) }
    }

    // MARK: Fitting

    func rays(_ positions: [D3], _ aims: [Aim]) -> [Ray] {
        var out: [Ray] = []
        out.reserveCapacity(positions.count)
        for k in positions.indices {
            let position = positions[k], aim = aims[k]
            let direction = Self.unit(position - aim.anchor)
            guard direction != .zero else {
                out.append(Ray(anchor: position, direction: .zero, distance: 0, start: position))
                continue
            }
            var reach = aim.distance
            if !aim.shapes.isEmpty, let leaves = SkinShape.exit(aim.shapes, from: aim.anchor, along: direction) {
                reach = min(leaves, aim.distance * 2.0, aim.maxDist)
            }
            let start = aim.atLeast ? position : aim.anchor + direction * reach
            out.append(Ray(anchor: aim.anchor, direction: direction, distance: reach,
                           slide: aim.slide, atLeast: aim.atLeast,
                           minDist: aim.minDist, maxDist: aim.maxDist, start: start))
        }
        return out
    }

    struct Ray {
        var anchor: D3, direction: D3, distance: Double
        var slide = false, atLeast = false
        var minDist = 0.0, maxDist = Double.infinity
        var start: D3
    }

    static func snap(_ positions: inout [D3], _ m: Mirror, size: Double) {
        let tolerance = 1e-5 * size, cell = 4 * tolerance
        let invCell = 1.0 / cell
        func key(_ q: D3) -> SIMD3<Int> {
            SIMD3<Int>(Int((q.x * invCell).rounded(.down)), Int((q.y * invCell).rounded(.down)), Int((q.z * invCell).rounded(.down)))
        }
        var grid: [SIMD3<Int>: [Int]] = [:]
        grid.reserveCapacity(positions.count)
        for (v, q) in positions.enumerated() { grid[key(q), default: []].append(v) }
        var twin = [Int](repeating: -1, count: positions.count)
        for (v, q) in positions.enumerated() {
            let image = reflect(q, m), k = key(image)
            var best = -1, nearest = tolerance
            for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                guard let bucket = grid[k &+ SIMD3(dx, dy, dz)] else { continue }
                for w in bucket {
                    let d = positions[w] - image, distance = (d * d).sum().squareRoot()
                    if distance < nearest || (distance == nearest && w < best) { (best, nearest) = (w, distance) }
                }
            } } }
            guard best >= 0 else { return }
            twin[v] = best
        }
        guard twin.indices.allSatisfy({ twin[twin[$0]] == $0 }) else { return }
        for v in positions.indices where twin[v] >= v {
            if twin[v] == v { positions[v][m.axis] = m.center } else { positions[twin[v]] = reflect(positions[v], m) }
        }
    }

    static func projected(_ corners: [D3], size: Double) -> [V2] {
        var normal = D3.zero
        for k in corners.indices { normal += cross(corners[k], corners[(k + 1) % corners.count]) }
        let a = D3(abs(normal.x), abs(normal.y), abs(normal.z))
        let (u, v) = a.x >= a.y && a.x >= a.z ? (2, 1) : a.y >= a.z ? (0, 2) : (0, 1)
        let inv = 1.0 / size
        return corners.map { V2(Float($0[u] * inv + 0.5), Float($0[v] * inv + 0.5)) }
    }
}
