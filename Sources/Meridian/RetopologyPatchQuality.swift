import Foundation

/// Tangent-plane geometric quality of a candidate quad patch in `fillPatch`.
struct PatchQuality: Sendable {
    /// Target bounds used to rank candidate layouts and assert quality in tests.
    static let targetMinAngle = 30.0
    static let targetMaxEdgeRatio = 4.0
    static let targetMaxBoundaryFan = 2
    /// Corner angle above which a boundary corner is effectively collinear (180°) or reflex.
    static let flatCornerLimit = 178.0

    /// Smallest interior corner angle across all new quads, in degrees (0...180).
    let minAngle: Double
    /// Mean of each new quad's smallest interior corner angle, in degrees.
    let meanMinAngle: Double
    /// Largest interior corner angle across all new quads, in degrees.
    let maxAngle: Double
    /// Largest ratio of longest to shortest edge within any single new quad (>= 1).
    let maxEdgeRatio: Double
    /// Mean of each new quad's longest-to-shortest edge ratio (>= 1).
    let meanEdgeRatio: Double
    /// Maximum number of new quads incident to any single border vertex.
    let maxBoundaryFan: Int
    /// Number of interior vertices whose valence is not 4.
    let innerPoles: Int
    /// Sum of `|valence - 4|` over all interior vertices (prefers 3/5-poles over valence 6+).
    let poleDefect: Int
    /// Number of new quads in the patch.
    let quadCount: Int
    /// True when every quad corner involving at least one interior vertex is strictly convex.
    let freeConvex: Bool
    /// Interior border angle above which a reflex corner may accept a 3-quad fan when no fan-<=2 fill reaches 10°.
    static let reflexFanAngleRad = 210.0 * Double.pi / 180.0
    /// Minimum corner angle below which a `fan <= 2` fill yields to a reflex-only `fan == 3` fill of at least 15°.
    static let pinchedFanFallbackAngle = 10.0
    static let reflexFanMinAngle = 15.0

    /// True when every boundary vertex receiving more than 2 new quads receives exactly 3 and sits at a
    /// reflex border corner exceeding 210°.
    let reflexFanOnly: Bool
    /// Existing corner-mismatch cost, used only after quality and poles tie.
    let cornerCost: Int

    init(
        minAngle: Double,
        meanMinAngle: Double,
        maxAngle: Double,
        maxEdgeRatio: Double,
        meanEdgeRatio: Double,
        maxBoundaryFan: Int,
        innerPoles: Int,
        poleDefect: Int,
        quadCount: Int,
        freeConvex: Bool,
        cornerCost: Int,
        reflexFanOnly: Bool = false
    ) {
        self.minAngle = minAngle
        self.meanMinAngle = meanMinAngle
        self.maxAngle = maxAngle
        self.maxEdgeRatio = maxEdgeRatio
        self.meanEdgeRatio = meanEdgeRatio
        self.maxBoundaryFan = maxBoundaryFan
        self.innerPoles = innerPoles
        self.poleDefect = poleDefect
        self.quadCount = quadCount
        self.freeConvex = freeConvex
        self.cornerCost = cornerCost
        self.reflexFanOnly = reflexFanOnly
    }

    /// True when every new quad meets the angle, aspect-ratio, convexity and boundary-fan targets.
    var meetsTarget: Bool {
        freeConvex && maxBoundaryFan <= Self.targetMaxBoundaryFan
            && minAngle >= Self.targetMinAngle && maxEdgeRatio <= Self.targetMaxEdgeRatio
            && maxAngle <= Self.flatCornerLimit
    }

    /// Dimensionless quality score in `0...1` (higher is better), combining worst and mean angle and edge ratio.
    var score: Double {
        let worstA = min(1.0, max(0.0, minAngle / 90.0))
        let meanA = min(1.0, max(0.0, meanMinAngle / 90.0))
        let worstR = maxEdgeRatio.isFinite && maxEdgeRatio > 0 ? min(1.0, 1.0 / maxEdgeRatio) : 0.0
        let meanR = meanEdgeRatio.isFinite && meanEdgeRatio > 0 ? min(1.0, 1.0 / meanEdgeRatio) : 0.0
        return 0.50 * worstA + 0.25 * meanA + 0.15 * worstR + 0.10 * meanR
    }

    /// Non-negative distance below the target thresholds (0 when `meetsTarget` is true; lower is better).
    var deficit: Double {
        let angleGap = max(0.0, (Self.targetMinAngle - minAngle) / Self.targetMinAngle)
        let ratioGap: Double
        if !maxEdgeRatio.isFinite { ratioGap = 10.0 }
        else if maxEdgeRatio > Self.targetMaxEdgeRatio { ratioGap = log2(maxEdgeRatio / Self.targetMaxEdgeRatio) / 2.0 }
        else { ratioGap = 0.0 }
        let flatGap = maxAngle > 190.0 ? 1.05 : (maxAngle > 179.0 ? 0.55 : (maxAngle > Self.flatCornerLimit ? 0.10 : 0.0))
        let convexGap = freeConvex ? 0.0 : 0.60
        return 1.5 * angleGap + ratioGap + flatGap + convexGap
    }

    /// Discrete ranking tier (lower is better), keeping strict weak ordering while allowing a fan of 3
    /// strictly at reflex corners exceeding 210° when every `fan <= 2` layout has a corner under 10°
    /// and the reflex split reaches at least 15° with convex free corners.
    var tier: Int {
        if maxBoundaryFan <= Self.targetMaxBoundaryFan {
            if meetsTarget { return 0 }
            return minAngle >= Self.pinchedFanFallbackAngle ? 1 : 3
        }
        if maxBoundaryFan == 3 && reflexFanOnly && freeConvex
            && minAngle >= Self.reflexFanMinAngle && maxAngle <= Self.flatCornerLimit {
            return 2
        }
        return 4 + (maxBoundaryFan - Self.targetMaxBoundaryFan)
    }

    /// Compare two valid candidates: quality tier first (fan limit and target satisfaction, with the
    /// reflex-only fan-3 fallback for severely pinched concave loops), then deficit/score (quantised into
    /// coarse bands so trivial noise does not buy extra poles), then poles, then corner cost.
    func isBetter(than other: PatchQuality) -> Bool {
        if tier != other.tier { return tier < other.tier }
        if !meetsTarget {
            let da = Int((deficit * 1000.0).rounded()), db = Int((other.deficit * 1000.0).rounded())
            if da != db { return da < db }
            let ma = Int((minAngle * 2.0).rounded()), mb = Int((other.minAngle * 2.0).rounded())
            if ma != mb { return ma > mb }
            let ra = maxEdgeRatio.isFinite ? Int((min(maxEdgeRatio, 1e6) * 20.0).rounded()) : Int.max
            let rb = other.maxEdgeRatio.isFinite ? Int((min(other.maxEdgeRatio, 1e6) * 20.0).rounded()) : Int.max
            if ra != rb { return ra < rb }
            let mma = Int((meanMinAngle * 2.0).rounded()), mmb = Int((other.meanMinAngle * 2.0).rounded())
            if mma != mmb { return mma > mmb }
        } else {
            let bandA = Int((score * 20.0).rounded())
            let bandB = Int((other.score * 20.0).rounded())
            if bandA != bandB { return bandA > bandB }
        }
        if innerPoles != other.innerPoles { return innerPoles < other.innerPoles }
        if poleDefect != other.poleDefect { return poleDefect < other.poleDefect }
        if cornerCost != other.cornerCost { return cornerCost < other.cornerCost }
        let sa = Int((score * 10000.0).rounded()), sb = Int((other.score * 10000.0).rounded())
        if sa != sb { return sa > sb }
        if quadCount != other.quadCount { return quadCount < other.quadCount }
        return false
    }
}

/// Evaluate tangent-plane quality of a 2D patch embedding (counter-clockwise quads in `uv`).
func evaluatePatchQuality2D(
    uv: [D2],
    borderCount: Int,
    faces: [[Int]],
    maxBoundaryFan: Int,
    innerPoles: Int,
    poleDefect: Int,
    cornerCost: Int,
    reflexFanOnly: Bool = false
) -> PatchQuality {
    var minAngle = 180.0, sumMinAngle = 0.0, maxAngle = 0.0
    var maxRatio = 1.0, sumRatio = 0.0
    var freeConvex = true
    let radToDeg = 180.0 / Double.pi
    for q in faces {
        var qMinA = 360.0, qMinL = Double.infinity, qMaxL = 0.0
        for k in 0..<4 {
            let i0 = q[k], i1 = q[(k + 1) & 3], i2 = q[(k + 3) & 3]
            let e1 = uv[i1] - uv[i0], e2 = uv[i2] - uv[i0]
            let l1 = (e1 * e1).sum().squareRoot(), l2 = (e2 * e2).sum().squareRoot()
            if l1 < qMinL { qMinL = l1 }
            if l1 > qMaxL { qMaxL = l1 }
            if l1 > 0 && l2 > 0 {
                let c = e1.x * e2.y - e1.y * e2.x
                let d = e1.x * e2.x + e1.y * e2.y
                var a = atan2(c, d) * radToDeg
                if a < 0 { a += 360.0 }
                if a < qMinA { qMinA = a }
                if a > maxAngle { maxAngle = a }
                if freeConvex && (i0 >= borderCount || i1 >= borderCount || i2 >= borderCount) && c <= -1e-6 * l1 * l2 {
                    freeConvex = false
                }
            } else {
                qMinA = 0
                maxAngle = 360
                if i0 >= borderCount || i1 >= borderCount || i2 >= borderCount { freeConvex = false }
            }
        }
        let ratio = qMinL > 0 ? qMaxL / qMinL : Double.infinity
        if qMinA < minAngle { minAngle = qMinA }
        sumMinAngle += qMinA
        if ratio > maxRatio { maxRatio = ratio }
        sumRatio += ratio.isFinite ? ratio : 1e6
    }
    let n = Double(max(1, faces.count))
    return PatchQuality(
        minAngle: minAngle, meanMinAngle: sumMinAngle / n, maxAngle: maxAngle,
        maxEdgeRatio: maxRatio, meanEdgeRatio: sumRatio / n,
        maxBoundaryFan: maxBoundaryFan, innerPoles: innerPoles, poleDefect: poleDefect,
        quadCount: faces.count, freeConvex: freeConvex, cornerCost: cornerCost, reflexFanOnly: reflexFanOnly
    )
}

/// Evaluate tangent-plane quality of 3D quads in `positions`, projected into the local surface tangent plane
/// (or each quad's own Newell plane when `surface` is nil).
func evaluatePatchQuality3D(
    faces: [[Int]],
    positions: [V3],
    isBorder: (Int) -> Bool,
    surface: RetopologySurface?,
    cornerCost: Int = 0,
    reflexFanOnly: Bool = false
) -> PatchQuality {
    var fan: [Int: Int] = [:]
    var innerValence: [Int: Int] = [:]
    var minAngle = 180.0, sumMinAngle = 0.0, maxAngle = 0.0
    var maxRatio = 1.0, sumRatio = 0.0
    var freeConvex = true
    var quadCount = 0
    let radToDeg = 180.0 / Double.pi
    for vs in faces where vs.count == 4 {
        quadCount += 1
        for v in vs {
            if isBorder(v) { fan[v, default: 0] += 1 }
            else { innerValence[v, default: 0] += 1 }
        }
        let (twiceArea, center) = retopoFaceMetrics(vs, positions)
        let areaLen = (twiceArea * twiceArea).sum().squareRoot()
        let up = surface.map { D3($0.nearest(V3(center)).normal) } ?? (areaLen > 0 ? twiceArea / areaLen : D3(0, 1, 0))
        let (u, w) = retopoBasis(up)
        let q0 = D3(positions[vs[0]]) - center, q1 = D3(positions[vs[1]]) - center
        let q2 = D3(positions[vs[2]]) - center, q3 = D3(positions[vs[3]]) - center
        let p = [D2((q0 * u).sum(), (q0 * w).sum()), D2((q1 * u).sum(), (q1 * w).sum()),
                 D2((q2 * u).sum(), (q2 * w).sum()), D2((q3 * u).sum(), (q3 * w).sum())]
        var qMinA = 360.0, qMinL = Double.infinity, qMaxL = 0.0
        for k in 0..<4 {
            let e1 = p[(k + 1) & 3] - p[k], e2 = p[(k + 3) & 3] - p[k]
            let l1 = (e1 * e1).sum().squareRoot(), l2 = (e2 * e2).sum().squareRoot()
            if l1 < qMinL { qMinL = l1 }
            if l1 > qMaxL { qMaxL = l1 }
            if l1 > 0 && l2 > 0 {
                let c = e1.x * e2.y - e1.y * e2.x
                let d = e1.x * e2.x + e1.y * e2.y
                var a = atan2(c, d) * radToDeg
                if a < 0 { a += 360.0 }
                if a < qMinA { qMinA = a }
                if a > maxAngle { maxAngle = a }
                if freeConvex && (!isBorder(vs[k]) || !isBorder(vs[(k + 1) & 3]) || !isBorder(vs[(k + 3) & 3])) && c <= -1e-6 * l1 * l2 {
                    freeConvex = false
                }
            } else {
                qMinA = 0
                maxAngle = 360
                if !isBorder(vs[k]) || !isBorder(vs[(k + 1) & 3]) || !isBorder(vs[(k + 3) & 3]) { freeConvex = false }
            }
        }
        let ratio = qMinL > 0 ? qMaxL / qMinL : Double.infinity
        if qMinA < minAngle { minAngle = qMinA }
        sumMinAngle += qMinA
        if ratio > maxRatio { maxRatio = ratio }
        sumRatio += ratio.isFinite ? ratio : 1e6
    }
    var innerPoles = 0, poleDefect = 0
    for v in innerValence.keys.sorted() {
        let d = abs(innerValence[v]! - 4)
        if d > 0 { innerPoles += 1; poleDefect += d }
    }
    let maxFan = fan.values.max() ?? 0
    let n = Double(max(1, quadCount))
    return PatchQuality(
        minAngle: quadCount > 0 ? minAngle : 0, meanMinAngle: sumMinAngle / n, maxAngle: maxAngle,
        maxEdgeRatio: maxRatio, meanEdgeRatio: sumRatio / n,
        maxBoundaryFan: maxFan, innerPoles: innerPoles, poleDefect: poleDefect,
        quadCount: quadCount, freeConvex: freeConvex, cornerCost: cornerCost, reflexFanOnly: reflexFanOnly
    )
}

/// A local quad patch topology referencing border vertices `0..<borderCount` and interior vertices
/// `borderCount..<vertexCount`, with optional 2D seed coordinates in `plane.border` space.
struct PatchTopology: Sendable {
    let borderCount: Int
    let vertexCount: Int
    let faces: [[Int]]
    let seedUV: [D2]?
    let cost: Int
    let primary: Bool
    let maxBoundaryFan: Int
    /// True when every boundary vertex with fan > 2 has fan == 3 and an interior border angle exceeding 210°.
    let reflexFanOnly: Bool
    let innerPoles: Int
    let poleDefect: Int
    let seamFriendly: Bool
    let priority: Int

    init(
        borderCount: Int,
        vertexCount: Int,
        faces: [[Int]],
        seedUV: [D2]? = nil,
        cost: Int,
        primary: Bool,
        seamFriendly: Bool = true,
        priority: Int = 0,
        borderAngles: [Double]? = nil
    ) {
        self.borderCount = borderCount
        self.vertexCount = vertexCount
        self.faces = faces
        self.seedUV = seedUV
        self.cost = cost
        self.primary = primary
        self.seamFriendly = seamFriendly
        self.priority = priority
        var counts = [Int](repeating: 0, count: vertexCount)
        for f in faces {
            counts[f[0]] += 1; counts[f[1]] += 1; counts[f[2]] += 1; counts[f[3]] += 1
        }
        var maxFan = 0
        var reflexOnly = true
        for v in 0..<borderCount {
            let c = counts[v]
            if c > maxFan { maxFan = c }
            if c > PatchQuality.targetMaxBoundaryFan {
                if c != 3 || (borderAngles.map { $0[v] <= PatchQuality.reflexFanAngleRad } ?? true) {
                    reflexOnly = false
                }
            }
        }
        var poles = 0, defect = 0
        for v in borderCount..<vertexCount {
            let d = abs(counts[v] - 4)
            if d > 0 { poles += 1; defect += d }
        }
        self.maxBoundaryFan = maxFan
        self.reflexFanOnly = maxFan > PatchQuality.targetMaxBoundaryFan && reflexOnly
        self.innerPoles = poles
        self.poleDefect = defect
    }

    /// True when the patch contains a quad whose four corners all lie on the border and that quad is folded
    /// or degenerate in `borderUV`.
    func hasBadBoundaryQuad(in borderUV: [D2]) -> Bool {
        for q in faces where q[0] < borderCount && q[1] < borderCount && q[2] < borderCount && q[3] < borderCount {
            let a = borderUV[q[0]], b = borderUV[q[1]], c = borderUV[q[2]], d = borderUV[q[3]]
            let ac = retopoCross2(a, b, c) > 1e-12 && retopoCross2(a, c, d) > 1e-12
            let bd = retopoCross2(b, c, d) > 1e-12 && retopoCross2(b, d, a) > 1e-12
            if !ac && !bd { return true }
        }
        return false
    }

    /// Deterministic topology signature for deduplicating identical candidate quad layouts.
    var signature: UInt64 {
        var acc: UInt64 = 0xcbf2_9ce4_8422_2325
        var canonical = faces.map { f -> [Int] in
            var best = 0
            for k in 1..<4 where f[k] < f[best] { best = k }
            return [f[best], f[(best + 1) & 3], f[(best + 2) & 3], f[(best + 3) & 3]]
        }
        canonical.sort { $0.lexicographicallyPrecedes($1) }
        for f in canonical {
            for v in f {
                acc ^= UInt64(bitPattern: Int64(v))
                acc &*= 0x0000_0100_0000_01b3
            }
            acc ^= 0xff
        }
        return acc
    }
}

/// Build the local quad topology of a standard 2-, 3-, 4- or 5-sided `PatchPattern`.
func localPatternTopology(
    borderCount m: Int,
    pattern: PatchPattern,
    borderUV: [D2],
    cost: Int,
    primary: Bool,
    seamFriendly: Bool,
    priority: Int
) -> PatchTopology {
    var builder = LocalQuadBuilder(positions: borderUV)
    let n = pattern.corners.count
    func side(_ k: Int) -> [Int] { (0...pattern.sides[k]).map { (pattern.corners[k] + $0) % m } }
    switch n {
    case 4:
        builder.grid(bottom: side(0), right: side(1), top: side(2), left: side(3))
    case 2:
        let r = pattern.rows, first = side(0), second = side(1)
        builder.grid(bottom: Array(first[...r]), right: Array(first[r...]), top: Array(second[...r]), left: Array(second[r...]))
    default:
        var sum = D2.zero
        for p in borderUV { sum += p }
        let centre = builder.vertex(sum / Double(m))
        let t = pattern.spokes
        let foot = (0..<n).map { k in side(k)[t[(k + n - 1) % n]] }
        let spokes = (0..<n).map { k in builder.chain(from: foot[k], to: centre, edges: t[k]) }
        for k in 0..<n {
            let before = (k + n - 1) % n, along = side(k), back = side(before)
            builder.grid(bottom: Array(along[...t[before]]), right: spokes[k],
                         top: Array(spokes[before].reversed()), left: Array(back[t[(before + n - 1) % n]...]))
        }
    }
    return PatchTopology(borderCount: m, vertexCount: builder.positions.count, faces: builder.faces,
                         seedUV: nil, cost: cost, primary: primary, seamFriendly: seamFriendly, priority: priority)
}

/// Build an extra ring of `borderCount` quads around an existing patch so every border vertex gets exactly
/// two incident quads (splitting blunt corners whose adjacent border edges differ sharply in length).
func pillowedTopology(_ base: PatchTopology, borderUV: [D2], priority: Int) -> PatchTopology {
    let m = base.borderCount
    var faces: [[Int]] = []
    faces.reserveCapacity(base.faces.count + m)
    for i in 0..<m {
        let j = (i + 1) % m
        faces.append([i, j, m + j, m + i])
    }
    for f in base.faces {
        faces.append([f[0] + m, f[1] + m, f[2] + m, f[3] + m])
    }
    return PatchTopology(borderCount: m, vertexCount: base.vertexCount + m, faces: faces,
                         seedUV: nil, cost: base.cost, primary: base.primary,
                         seamFriendly: base.seamFriendly, priority: priority)
}

/// Mutable helper for assembling manifold, counter-clockwise quad strips, step-downs and sub-patches
/// with 2D seed coordinates.
private struct LocalQuadBuilder {
    var positions: [D2]
    var faces: [[Int]] = []

    @inline(__always)
    mutating func vertex(_ p: D2) -> Int {
        let id = positions.count
        positions.append(p)
        return id
    }

    @inline(__always)
    private func lerp(_ a: D2, _ b: D2, _ t: Double) -> D2 { a + (b - a) * t }

    mutating func chain(from a: Int, to b: Int, edges: Int) -> [Int] {
        var out = [a]
        out.reserveCapacity(edges + 1)
        let pa = positions[a], pb = positions[b]
        if edges > 1 {
            for i in 1..<edges { out.append(vertex(lerp(pa, pb, Double(i) / Double(edges)))) }
        }
        out.append(b)
        return out
    }

    /// Regular Coons grid. All four rails run counter-clockwise around the patch with matching opposite lengths.
    mutating func grid(bottom: [Int], right: [Int], top: [Int], left: [Int]) {
        let a = bottom.count - 1, b = right.count - 1
        var cell = [[Int]](repeating: [Int](repeating: -1, count: b + 1), count: a + 1)
        for i in 0...a { cell[i][0] = bottom[i]; cell[i][b] = top[a - i] }
        for j in 0...b { cell[a][j] = right[j]; cell[0][j] = left[b - j] }
        if a > 1, b > 1 {
            let p00 = positions[cell[0][0]], pa0 = positions[cell[a][0]]
            let p0b = positions[cell[0][b]], pab = positions[cell[a][b]]
            for i in 1..<a {
                let u = Double(i) / Double(a)
                for j in 1..<b {
                    let v = Double(j) / Double(b)
                    let rails = lerp(positions[cell[i][0]], positions[cell[i][b]], v)
                        + lerp(positions[cell[0][j]], positions[cell[a][j]], u)
                    let corners = p00 * ((1 - u) * (1 - v)) + pa0 * (u * (1 - v))
                        + p0b * ((1 - u) * v) + pab * (u * v)
                    cell[i][j] = vertex(rails - corners)
                }
            }
        }
        for i in 0..<a {
            for j in 0..<b {
                faces.append([cell[i][j], cell[i + 1][j], cell[i + 1][j + 1], cell[i][j + 1]])
            }
        }
    }

    /// Nested-arch cap connecting left-to-right `bot` (`nB` edges) to left-to-right `top` (`nT` edges)
    /// across one row, where `nB >= nT >= 1` and `nB - nT` is even. Keeps at most two incident quads on
    /// every vertex of `bot` and `top`, introducing only two interior 3-poles when `nB > nT`.
    mutating func wideCap(bot: [Int], top: [Int]) {
        let nB = bot.count - 1, nT = top.count - 1
        let c = (nB - nT) / 2
        if c == 0 {
            for j in 0..<nT { faces.append([bot[j], bot[j + 1], top[j + 1], top[j]]) }
            return
        }
        var arches = [top]
        arches.reserveCapacity(c + 1)
        let pt0 = positions[top[0]], ptN = positions[top[nT]]
        for k in 1...c {
            let t = Double(k) / Double(c + 1)
            let leftK = lerp(pt0, positions[bot[k]], t)
            let rightK = lerp(ptN, positions[bot[nB - k]], t)
            var row: [Int] = []
            row.reserveCapacity(nT + 1)
            for j in 0...nT {
                row.append(vertex(lerp(leftK, rightK, Double(j) / Double(nT))))
            }
            arches.append(row)
        }
        for k in 0..<c {
            faces.append([bot[k], bot[k + 1], arches[k + 1][0], arches[k][0]])
            faces.append([bot[nB - 1 - k], bot[nB - k], arches[k][nT], arches[k + 1][nT]])
            for j in 0..<nT {
                faces.append([arches[k + 1][j], arches[k + 1][j + 1], arches[k][j + 1], arches[k][j]])
            }
        }
        for j in 0..<nT {
            faces.append([bot[c + j], bot[c + j + 1], arches[c][j + 1], arches[c][j]])
        }
    }

    /// One transition row connecting left-to-right `bot` (`sum(segments)` edges) to left-to-right `top`
    /// (`segments.count` edges), where each `segments[i]` is odd (`1` for a regular quad, `2c+1` for a cap).
    mutating func stepRow(bot: [Int], top: [Int], segments: [Int]) {
        var cursor = 0
        for (i, len) in segments.enumerated() {
            wideCap(bot: Array(bot[cursor...(cursor + len)]), top: [top[i], top[i + 1]])
            cursor += len
        }
    }

    /// Odd segment splits distributing `(nB - nT) / 2` pairs across `nT` slots. When `padEdges` is true
    /// and `nT >= 3`, the first and last slots stay 1 so the row's side boundary vertices keep fan 2.
    static func segmentSplits(from nB: Int, to nT: Int, padEdges: Bool) -> [[Int]] {
        let d = (nB - nT) / 2
        guard d >= 0, (nB - nT).isMultiple(of: 2), nT >= 1 else { return [] }
        if d == 0 { return [[Int](repeating: 1, count: nT)] }
        if nT == 1 { return [[nB]] }
        let lo = (padEdges && nT >= 3) ? 1 : 0
        let hi = (padEdges && nT >= 3) ? nT - 1 : nT
        let inner = hi - lo
        var results: [[Int]] = []
        if d == 1 {
            let mid = (lo + hi) / 2
            var a = [Int](repeating: 1, count: nT); a[mid] = 3; results.append(a)
            if inner.isMultiple(of: 2) && mid - 1 >= lo {
                var b = [Int](repeating: 1, count: nT); b[mid - 1] = 3; results.append(b)
            }
            return results
        }
        if d <= (inner + 1) / 2 {
            // Space caps evenly without placing two caps adjacent, avoiding valence-6 poles.
            var spaced = [Int](repeating: 1, count: nT)
            if d == 1 {
                spaced[(lo + hi) / 2] = 3
            } else {
                for k in 0..<d {
                    let pos = lo + (k * (inner - 1) + (d - 1) / 2) / (d - 1)
                    spaced[pos] += 2
                }
            }
            results.append(spaced)
        }
        // Center-outward packing keeps a single wider cap in the middle when symmetry helps.
        let center2 = nT - 1
        let order = (lo..<hi).sorted {
            let da = abs(2 * $0 - center2), db = abs(2 * $1 - center2)
            return da != db ? da < db : $0 < $1
        }
        var packed = [Int](repeating: 1, count: nT)
        for k in 0..<d { packed[order[k % inner]] += 2 }
        if !results.contains(packed) { results.append(packed) }
        return results
    }

    /// Fill a 4-sided strip with `bottom` (`nB`) >= `top` (`nT`), `nB - nT` even, and equal side counts `rows`.
    /// All four rails run counter-clockwise.
    enum StripMode { case capTop, stepBottom, gradual }

    mutating func unevenStrip(bottom: [Int], right: [Int], top: [Int], left: [Int], mode: StripMode, splitIndex: Int = 0) -> Bool {
        let nB = bottom.count - 1, nT = top.count - 1, rows = right.count - 1
        guard nB >= nT, nT >= 1, rows >= 1, (nB - nT).isMultiple(of: 2) else { return false }
        if nB == nT { grid(bottom: bottom, right: right, top: top, left: left); return true }
        let topLR = Array(top.reversed())
        let leftBU = Array(left.reversed())
        if rows == 1 {
            if mode == .capTop {
                wideCap(bot: bottom, top: topLR)
                return true
            }
            let splits = Self.segmentSplits(from: nB, to: nT, padEdges: false)
            guard splitIndex < splits.count else { return false }
            stepRow(bot: bottom, top: topLR, segments: splits[splitIndex])
            return true
        }
        switch mode {
        case .capTop:
            // Run `rows - 1` regular rows at width `nB`, then finish with a wide cap to `nT`.
            let midL = leftBU[rows - 1], midR = right[rows - 1]
            let mid = chain(from: midL, to: midR, edges: nB)
            grid(bottom: bottom, right: Array(right[...(rows - 1)]), top: Array(mid.reversed()), left: Array(left[1...]))
            wideCap(bot: mid, top: topLR)
            return true
        case .stepBottom:
            // Reduce in the first row using padded 3-to-1 / 5-to-1 caps so the upper corners stay fan 1.
            let splits = Self.segmentSplits(from: nB, to: nT, padEdges: nT >= 3)
            guard splitIndex < splits.count else { return false }
            let mid = chain(from: leftBU[1], to: right[1], edges: nT)
            stepRow(bot: bottom, top: mid, segments: splits[splitIndex])
            grid(bottom: mid, right: Array(right[1...]), top: top, left: Array(left[...(rows - 1)]))
            return true
        case .gradual:
            // Step down via padded interior rows to an intermediate count `>= 3`, then finish into `nT`.
            let diff = (nB - nT) / 2
            guard diff >= 2, rows >= 2 else { return false }
            let midCount = max(nT + 2, nB - 2)
            let altCount = max(3, nT + 2 * (diff / 2))
            let chosen = splitIndex == 0 ? altCount : midCount
            guard chosen < nB, chosen >= nT, (nB - chosen).isMultiple(of: 2) else { return false }
            let splits = Self.segmentSplits(from: nB, to: chosen, padEdges: chosen >= 3)
            guard let seg = splits.first else { return false }
            let mid = chain(from: leftBU[1], to: right[1], edges: chosen)
            stepRow(bot: bottom, top: mid, segments: seg)
            if chosen == nT {
                grid(bottom: mid, right: Array(right[1...]), top: top, left: Array(left[...(rows - 1)]))
                return true
            }
            return unevenStrip(bottom: mid, right: Array(right[1...]), top: top, left: Array(left[...(rows - 1)]),
                               mode: rows - 1 >= 2 && chosen >= 5 ? .stepBottom : .capTop)
        }
    }

    /// Fill a 4-sided patch where `bottom = a + r`, `right = b + r`, `top = a`, `left = b` (exact corner 3-pole),
    /// optionally absorbing extra even edge counts `2 * kB` on `bottom` or `2 * kR` on `right`.
    mutating func cornerThreeGrid(
        bottom: [Int], right: [Int], top: [Int], left: [Int],
        excessInFirst: Bool, stripMode: StripMode
    ) -> Bool {
        let l0 = bottom.count - 1, l1 = right.count - 1, a = top.count - 1, b = left.count - 1
        let dx = l0 - a, dy = l1 - b
        guard a >= 1, b >= 1, dx >= 1, dy >= 1, (dx - dy).isMultiple(of: 2) else { return false }
        let r = min(dx, dy)
        let extraB = dx - r, extraR = dy - r
        let splitB = r + (excessInFirst ? extraB : 0)
        let splitR = b + (excessInFirst ? extraR : 0)
        let centre = vertex((positions[bottom[splitB]] + positions[right[splitR]] + positions[top[a]]) / 3.0)
        let s1 = chain(from: bottom[splitB], to: centre, edges: b)
        let s2 = chain(from: centre, to: right[splitR], edges: a)
        let s3 = chain(from: centre, to: top[a], edges: r)
        // Grid 1 (bottom-left): bottom `splitB` vs top `r`, sides `b`.
        if splitB == r {
            grid(bottom: Array(bottom[0...splitB]), right: s1, top: s3, left: left)
        } else {
            guard unevenStrip(bottom: Array(bottom[0...splitB]), right: s1, top: s3, left: left, mode: stripMode) else { return false }
        }
        // Grid 2 (bottom-right): bottom `l0 - splitB` vs top `a`, right `splitR` vs left `b`.
        let g2B = Array(bottom[splitB...l0]), g2R = Array(right[0...splitR])
        let g2T = Array(s2.reversed()), g2L = Array(s1.reversed())
        if l0 - splitB > a {
            guard unevenStrip(bottom: g2B, right: g2R, top: g2T, left: g2L, mode: stripMode) else { return false }
        } else if splitR > b {
            guard unevenStrip(bottom: g2R, right: g2T, top: g2L, left: g2B, mode: stripMode) else { return false }
        } else {
            grid(bottom: g2B, right: g2R, top: g2T, left: g2L)
        }
        // Grid 3 (top-right): bottom `a` vs top `a`, right `l1 - splitR` vs left `r`.
        let g3R = Array(right[splitR...l1]), g3L = Array(s3.reversed())
        if l1 - splitR > r {
            guard unevenStrip(bottom: g3R, right: top, top: g3L, left: s2, mode: stripMode) else { return false }
        } else {
            grid(bottom: s2, right: g3R, top: top, left: g3L)
        }
        return true
    }
}

/// Generate up to a few manifold 4-sided quad patch variants for arbitrary CCW rails `(s0, s1, s2, s3)` with
/// `l_i >= 1` and even perimeter, using pole-pair step-downs whenever opposite sides differ.
private func quadPatch4Variants(
    sides: [[Int]],
    baseUV: [D2],
    limit: Int = 4
) -> [(positions: [D2], faces: [[Int]])] {
    let lens = sides.map { $0.count - 1 }
    guard lens.count == 4, lens.allSatisfy({ $0 >= 1 }), lens.reduce(0, +).isMultiple(of: 2) else { return [] }
    // Rotate so d0 >= 0 and d1 >= 0 (with d0 > 0 whenever opposite sides differ).
    let d0 = lens[0] - lens[2], d1 = lens[1] - lens[3]
    let rot: Int
    if d0 == 0 && d1 == 0 {
        var b = LocalQuadBuilder(positions: baseUV)
        b.grid(bottom: sides[0], right: sides[1], top: sides[2], left: sides[3])
        return [(b.positions, b.faces)]
    } else if d0 > 0 && d1 == 0 { rot = 0 }
    else if d1 > 0 && d0 == 0 { rot = 1 }
    else if d0 < 0 && d1 == 0 { rot = 2 }
    else if d1 < 0 && d0 == 0 { rot = 3 }
    else if d0 > 0 && d1 > 0 { rot = 0 }
    else if d1 > 0 && d0 < 0 { rot = 1 }
    else if d0 < 0 && d1 < 0 { rot = 2 }
    else { rot = 3 }

    let s0 = sides[rot], s1 = sides[(rot + 1) & 3], s2 = sides[(rot + 2) & 3], s3 = sides[(rot + 3) & 3]
    let l0 = s0.count - 1, l1 = s1.count - 1, l2 = s2.count - 1, l3 = s3.count - 1
    var out: [(positions: [D2], faces: [[Int]])] = []
    func tryBuild(_ body: (inout LocalQuadBuilder) -> Bool) {
        guard out.count < limit else { return }
        var b = LocalQuadBuilder(positions: baseUV)
        if body(&b), !b.faces.isEmpty { out.append((b.positions, b.faces)) }
    }

    if l1 == l3 {
        // Case 1: one pair of opposite sides differs (`l0 > l2`, even difference).
        if l1 >= 2 && l2 >= 3 {
            tryBuild { $0.unevenStrip(bottom: s0, right: s1, top: s2, left: s3, mode: .stepBottom, splitIndex: 0) }
            tryBuild { $0.unevenStrip(bottom: s0, right: s1, top: s2, left: s3, mode: .stepBottom, splitIndex: 1) }
        }
        tryBuild { $0.unevenStrip(bottom: s0, right: s1, top: s2, left: s3, mode: .capTop) }
        if l0 - l2 >= 4 && l1 >= 2 {
            tryBuild { $0.unevenStrip(bottom: s0, right: s1, top: s2, left: s3, mode: .gradual, splitIndex: 0) }
            tryBuild { $0.unevenStrip(bottom: s0, right: s1, top: s2, left: s3, mode: .gradual, splitIndex: 1) }
        }
        if l1 >= 2 && l2 < 3 {
            tryBuild { $0.unevenStrip(bottom: s0, right: s1, top: s2, left: s3, mode: .stepBottom, splitIndex: 0) }
        }
    } else {
        // Case 2: both adjacent longer sides exceed their opposites (`l0 > l2` and `l1 > l3`).
        let dx = l0 - l2, dy = l1 - l3
        if dx == dy {
            tryBuild { $0.cornerThreeGrid(bottom: s0, right: s1, top: s2, left: s3, excessInFirst: false, stripMode: .capTop) }
        } else if dx > dy {
            let target = l2 + dy
            if l3 >= 2 && target >= 3 {
                tryBuild { b in
                    let leftBU = Array(s3.reversed())
                    let splits = LocalQuadBuilder.segmentSplits(from: l0, to: target, padEdges: true)
                    guard let seg = splits.first else { return false }
                    let mid = b.chain(from: leftBU[1], to: s1[1], edges: target)
                    b.stepRow(bot: s0, top: mid, segments: seg)
                    return b.cornerThreeGrid(bottom: mid, right: Array(s1[1...]), top: s2, left: Array(s3[...(l3 - 1)]),
                                             excessInFirst: false, stripMode: .capTop)
                }
            }
            tryBuild { $0.cornerThreeGrid(bottom: s0, right: s1, top: s2, left: s3, excessInFirst: false, stripMode: l3 >= 2 && l2 >= 3 ? .stepBottom : .capTop) }
            tryBuild { $0.cornerThreeGrid(bottom: s0, right: s1, top: s2, left: s3, excessInFirst: true, stripMode: l3 >= 2 && dy >= 3 ? .stepBottom : .capTop) }
            if l3 >= 2 {
                tryBuild { b in
                    let leftBU = Array(s3.reversed())
                    let mid = b.chain(from: leftBU[1], to: s1[1], edges: target)
                    b.wideCap(bot: s0, top: mid)
                    return b.cornerThreeGrid(bottom: mid, right: Array(s1[1...]), top: s2, left: Array(s3[...(l3 - 1)]),
                                             excessInFirst: false, stripMode: .capTop)
                }
            }
        } else {
            let target = l3 + dx
            if l2 >= 2 && target >= 3 {
                tryBuild { b in
                    let topLR = Array(s2.reversed())
                    let splits = LocalQuadBuilder.segmentSplits(from: l1, to: target, padEdges: true)
                    guard let seg = splits.first else { return false }
                    let mid = b.chain(from: s0[l0 - 1], to: topLR[l2 - 1], edges: target)
                    b.stepRow(bot: s1, top: mid, segments: seg)
                    return b.cornerThreeGrid(bottom: Array(s0[...(l0 - 1)]), right: mid, top: Array(s2[1...]), left: s3,
                                             excessInFirst: false, stripMode: .capTop)
                }
            }
            tryBuild { $0.cornerThreeGrid(bottom: s0, right: s1, top: s2, left: s3, excessInFirst: false, stripMode: l2 >= 2 && dx >= 3 ? .stepBottom : .capTop) }
            tryBuild { $0.cornerThreeGrid(bottom: s0, right: s1, top: s2, left: s3, excessInFirst: true, stripMode: l2 >= 2 && l3 >= 3 ? .stepBottom : .capTop) }
        }
    }
    return out
}

// MARK: 2D polygon visibility & corner detection

/// Signed interior angle (in radians, `0...2π`) at vertex `i` of a counter-clockwise 2D polygon.
func polygonInteriorAngle(_ poly: [D2], at i: Int) -> Double {
    let m = poly.count
    let a = poly[(i + m - 1) % m], b = poly[i], c = poly[(i + 1) % m]
    let e1 = c - b, e2 = a - b
    let l1 = (e1 * e1).sum().squareRoot(), l2 = (e2 * e2).sum().squareRoot()
    guard l1 > 0, l2 > 0 else { return .pi }
    var ang = atan2(e1.x * e2.y - e1.y * e2.x, e1.x * e2.x + e1.y * e2.y)
    if ang < 0 { ang += 2 * .pi }
    return ang
}

/// True when the ray from `poly[i]` to `target` lies strictly inside the interior cone at `poly[i]`.
private func rayInCornerCone(_ poly: [D2], at i: Int, toward target: D2) -> Bool {
    let m = poly.count
    let prev = poly[(i + m - 1) % m], cur = poly[i], next = poly[(i + 1) % m]
    let eps = 1e-9
    let cPrevNext = retopoCross2(cur, next, prev)
    if cPrevNext >= 0 {
        // Convex or straight corner: target must lie strictly left of (cur->next) and strictly right of (cur->prev).
        return retopoCross2(cur, next, target) > eps && retopoCross2(prev, cur, target) > eps
    }
    // Reflex corner: target is outside the exterior wedge.
    return !(retopoCross2(cur, prev, target) >= -eps && retopoCross2(next, cur, target) >= -eps)
}

/// True when two closed 2D segments intersect or touch (within `eps`), used for interior diagonal visibility.
private func segmentsTouch2D(_ a: D2, _ b: D2, _ c: D2, _ d: D2) -> Bool {
    let eps = 1e-10
    if max(a.x, b.x) < min(c.x, d.x) - eps || max(c.x, d.x) < min(a.x, b.x) - eps { return false }
    if max(a.y, b.y) < min(c.y, d.y) - eps || max(c.y, d.y) < min(a.y, b.y) - eps { return false }
    let s1 = retopoCross2(a, b, c), s2 = retopoCross2(a, b, d)
    let s3 = retopoCross2(c, d, a), s4 = retopoCross2(c, d, b)
    if (s1 > eps && s2 > eps) || (s1 < -eps && s2 < -eps) { return false }
    if (s3 > eps && s4 > eps) || (s3 < -eps && s4 < -eps) { return false }
    return true
}

/// True when open segment `(poly[i], poly[j])` is a strictly interior diagonal of the CCW polygon `poly`.
private func isInteriorDiagonal(_ poly: [D2], _ i: Int, _ j: Int) -> Bool {
    let m = poly.count
    guard i != j, (i + 1) % m != j, (j + 1) % m != i else { return false }
    guard rayInCornerCone(poly, at: i, toward: poly[j]),
          rayInCornerCone(poly, at: j, toward: poly[i]) else { return false }
    let a = poly[i], b = poly[j]
    for e in 0..<m {
        let e1 = (e + 1) % m
        if e == i || e1 == i || e == j || e1 == j { continue }
        if segmentsTouch2D(a, b, poly[e], poly[e1]) { return false }
    }
    return true
}

/// True when open segment `(point, poly[i])` lies strictly inside `poly` (for an interior `point`).
private func isVisibleFromInterior(_ poly: [D2], from point: D2, to i: Int) -> Bool {
    let m = poly.count
    guard rayInCornerCone(poly, at: i, toward: point) else { return false }
    let b = poly[i]
    for e in 0..<m {
        let e1 = (e + 1) % m
        if e == i || e1 == i { continue }
        if segmentsTouch2D(point, b, poly[e], poly[e1]) { return false }
    }
    return true
}

/// Squared distance from `p` to segment `(a, b)`.
private func pointSegmentDistSq(_ p: D2, _ a: D2, _ b: D2) -> Double {
    let ab = b - a, ap = p - a
    let d2 = (ab * ab).sum()
    guard d2 > 0 else { return (ap * ap).sum() }
    let t = max(0.0, min(1.0, (ap * ab).sum() / d2))
    let q = a + ab * t - p
    return (q * q).sum()
}

/// True when `p` lies strictly inside the simple CCW polygon `poly`.
private func pointInPolygon(_ p: D2, _ poly: [D2]) -> Bool {
    var inside = false
    let m = poly.count
    var j = m - 1
    for i in 0..<m {
        let pi = poly[i], pj = poly[j]
        if (pi.y > p.y) != (pj.y > p.y) {
            let x = (pj.x - pi.x) * (p.y - pi.y) / (pj.y - pi.y) + pi.x
            if p.x < x { inside.toggle() }
        }
        j = i
    }
    return inside
}

/// Closest positive integer to `ideal` with the requested parity (`parity` is 0 or 1).
private func nearestWithParity(_ ideal: Double, parity: Int, maxValue: Int) -> Int {
    let p = parity & 1
    var n = max(1, min(maxValue, Int(ideal.rounded())))
    if (n & 1) != p {
        let up = n + 1, down = n - 1
        if down >= 1 && (abs(Double(down) - ideal) <= abs(Double(up) - ideal) || up > maxValue) { n = down }
        else { n = up }
    }
    return max(p == 1 ? 1 : 2, n)
}

/// Candidate split-count values matching `parity` near `ideal`.
private func parityCounts(near ideal: Double, parity: Int, maxValue: Int) -> [Int] {
    let base = nearestWithParity(ideal, parity: parity, maxValue: maxValue)
    var out = [base]
    if base - 2 >= 1 { out.append(base - 2) }
    if base + 2 <= maxValue { out.append(base + 2) }
    return out
}

/// Check whether all faces of a convex/sub-loop topology fit cleanly with even perimeter.
private func meanEdgeLength(_ poly: [D2]) -> Double {
    var sum = 0.0
    let m = poly.count
    for i in 0..<m {
        let d = poly[(i + 1) % m] - poly[i]
        sum += (d * d).sum().squareRoot()
    }
    return max(1e-9, sum / Double(m))
}

/// Return ascending boundary vertex indices whose interior angle deviates from `π` by more than `threshold` radians.
private func geometricCorners(_ poly: [D2], threshold: Double = 0.25) -> (convex: [Int], reflex: [Int], angles: [Double]) {
    let m = poly.count
    var convex: [Int] = [], reflex: [Int] = [], angles: [Double] = []
    angles.reserveCapacity(m)
    for i in 0..<m {
        let a = polygonInteriorAngle(poly, at: i)
        angles.append(a)
        if a < .pi - threshold { convex.append(i) }
        else if a > .pi + threshold { reflex.append(i) }
    }
    return (convex, reflex, angles)
}

/// Largest ratio between two adjacent border edges meeting at a vertex of `poly`, and smallest convex corner angle (deg).
func borderExtremes(_ poly: [D2]) -> (minCornerDeg: Double, maxAdjacentRatio: Double, bboxAspect: Double) {
    let m = poly.count
    var minDeg = 180.0, maxRatio = 1.0
    var lo = poly[0], hi = poly[0]
    for i in 0..<m {
        lo = pointwiseMin(lo, poly[i]); hi = pointwiseMax(hi, poly[i])
        let a = poly[(i + m - 1) % m], b = poly[i], c = poly[(i + 1) % m]
        let e1 = b - a, e2 = c - b
        let l1 = (e1 * e1).sum().squareRoot(), l2 = (e2 * e2).sum().squareRoot()
        if l1 > 0 && l2 > 0 {
            maxRatio = max(maxRatio, max(l1, l2) / min(l1, l2))
        }
        let ang = polygonInteriorAngle(poly, at: i) * 180.0 / .pi
        if ang < minDeg { minDeg = ang }
    }
    let span = hi - lo
    let loSpan = min(span.x, span.y), hiSpan = max(span.x, span.y)
    let aspect = loSpan > 1e-12 ? hiSpan / loSpan : Double.infinity
    return (minDeg, maxRatio, aspect)
}

/// Fill a convex (or nearly convex) sub-loop of global vertex indices using its geometric corners.
private func fillConvexSubLoop(
    loop: [Int],
    allUV: [D2],
    limit: Int = 2
) -> [(positions: [D2], faces: [[Int]])] {
    let m = loop.count
    guard m >= 4, m.isMultiple(of: 2) else { return [] }
    let poly = loop.map { allUV[$0] }
    let (convex, _, angles) = geometricCorners(poly, threshold: 0.20)
    var out: [(positions: [D2], faces: [[Int]])] = []

    func emit4(_ c: [Int], perChoice: Int) {
        let sorted = c.sorted()
        guard sorted.count == 4, Set(sorted).count == 4 else { return }
        let sides = (0..<4).map { k -> [Int] in
            let len = (sorted[(k + 1) & 3] - sorted[k] + m) % m
            return (0...len).map { loop[(sorted[k] + $0) % m] }
        }
        guard sides.allSatisfy({ $0.count >= 2 }) else { return }
        for v in quadPatch4Variants(sides: sides, baseUV: allUV, limit: perChoice) where out.count < limit {
            out.append(v)
        }
    }

    if convex.count == 4 {
        emit4(convex, perChoice: limit)
    } else if convex.count == 3 {
        let c = convex.sorted()
        let sideLens = (0..<3).map { (c[($0 + 1) % 3] - c[$0] + m) % m }
        let half = m / 2
        // Try exact 3-sided pole patch when triangle inequality holds.
        let s = (0..<3).map { half - sideLens[$0] }
        if m >= 6 && s.allSatisfy({ $0 >= 1 }) && out.count < limit {
            var b = LocalQuadBuilder(positions: allUV)
            let mean = poly.reduce(.zero, +) / Double(m)
            let centre = b.vertex(mean)
            let sides = (0..<3).map { k in (0...sideLens[k]).map { loop[(c[k] + $0) % m] } }
            let foot = (0..<3).map { k in sides[k][s[(k + 2) % 3]] }
            let spokes = (0..<3).map { k in b.chain(from: foot[k], to: centre, edges: s[k]) }
            for k in 0..<3 {
                let before = (k + 2) % 3
                b.grid(bottom: Array(sides[k][...s[before]]), right: spokes[k],
                       top: Array(spokes[before].reversed()), left: Array(sides[before][s[(before + 2) % 3]...]))
            }
            out.append((b.positions, b.faces))
        }
        // Also split the longest side with >= 2 edges into two to form a 4-sided step-down patch.
        let splitOrder = (0..<3).filter { sideLens[$0] >= 2 }.sorted { sideLens[$0] > sideLens[$1] }
        for k in splitOrder where out.count < limit {
            let mid = (c[k] + sideLens[k] / 2) % m
            emit4(c + [mid], perChoice: 1)
        }
    } else if convex.count == 5 {
        let c = convex.sorted()
        let dropOrder = (0..<5).sorted { angles[c[$0]] > angles[c[$1]] }
        for k in dropOrder where out.count < limit {
            var four = c; four.remove(at: k)
            emit4(four, perChoice: 1)
        }
    }
    if out.isEmpty {
        let top4 = Array((0..<m).sorted { angles[$0] != angles[$1] ? angles[$0] < angles[$1] : $0 < $1 }.prefix(4)).sorted()
        emit4(top4, perChoice: limit)
    }
    return out
}

/// Recursively split a concave sub-loop along interior diagonals from its sharpest reflex corner, then fill
/// each convex piece with matching counts along every shared diagonal.
private func splitConcaveLoop(
    loop: [Int],
    allUV: [D2],
    depth: Int,
    limit: Int
) -> [(positions: [D2], faces: [[Int]])] {
    let m = loop.count
    guard m >= 4, m.isMultiple(of: 2) else { return [] }
    let poly = loop.map { allUV[$0] }
    let (_, reflex, angles) = geometricCorners(poly, threshold: 0.20)
    if reflex.isEmpty || depth <= 0 || m <= 4 {
        return fillConvexSubLoop(loop: loop, allUV: allUV, limit: limit)
    }
    guard let r = reflex.max(by: { angles[$0] < angles[$1] }) else { return [] }
    let prev = poly[(r + m - 1) % m], cur = poly[r], next = poly[(r + 1) % m]
    let ePrev = cur - prev, eNext = next - cur
    let lPrev = (ePrev * ePrev).sum().squareRoot(), lNext = (eNext * eNext).sum().squareRoot()
    guard lPrev > 0, lNext > 0 else { return [] }
    // Inward bisector of the reflex corner.
    let in1 = D2(-ePrev.y / lPrev, ePrev.x / lPrev)
    let in2 = D2(-eNext.y / lNext, eNext.x / lNext)
    let bisRaw = in1 + in2
    let bisLen = (bisRaw * bisRaw).sum().squareRoot()
    let bis = bisLen > 1e-9 ? bisRaw / bisLen : in1

    struct Target { let j: Int; let score: Double }
    var targets: [Target] = []
    let avgEdge = meanEdgeLength(poly)
    for j in 0..<m where isInteriorDiagonal(poly, r, j) {
        let dir = poly[j] - cur
        let dist = (dir * dir).sum().squareRoot()
        guard dist > 1e-9 else { continue }
        let unit = dir / dist
        let align = (unit * bis).sum()
        // Measure the two sub-angles created at `r` and `j`.
        let uNext = eNext / lNext
        let uPrevBack = -ePrev / lPrev
        var a1 = atan2(uNext.x * unit.y - uNext.y * unit.x, (uNext * unit).sum())
        if a1 < 0 { a1 += 2 * .pi }
        var a2 = atan2(unit.x * uPrevBack.y - unit.y * uPrevBack.x, (unit * uPrevBack).sum())
        if a2 < 0 { a2 += 2 * .pi }
        let jp = poly[(j + m - 1) % m], jn = poly[(j + 1) % m]
        let jNext = jn - poly[j], jPrevBack = jp - poly[j]
        let ljn = (jNext * jNext).sum().squareRoot(), ljp = (jPrevBack * jPrevBack).sum().squareRoot()
        guard ljn > 0, ljp > 0 else { continue }
        let back = -unit
        var b1 = atan2((jNext.x / ljn) * back.y - (jNext.y / ljn) * back.x, (jNext * back).sum() / ljn)
        if b1 < 0 { b1 += 2 * .pi }
        var b2 = atan2(back.x * (jPrevBack.y / ljp) - back.y * (jPrevBack.x / ljp), (back * jPrevBack).sum() / ljp)
        if b2 < 0 { b2 += 2 * .pi }
        let minSub = min(min(a1, a2), min(b1, b2))
        let maxR = max(a1, a2)
        // Prefer diagonals that resolve the reflex angle cleanly and keep all four sub-angles >= 30 deg.
        var sc = align * 1.5 - (dist / (avgEdge * Double(m))) * 0.4
        if maxR < .pi - 0.05 { sc += 2.0 }
        if minSub >= .pi / 6 { sc += 2.0 }
        else { sc -= (.pi / 6 - minSub) * 4.0 }
        if angles[j] > .pi + 0.15 { sc += 0.8 }
        else if angles[j] < .pi - 0.4 && angles[j] >= .pi / 3 { sc += 0.4 }
        targets.append(Target(j: j, score: sc))
    }
    targets.sort { $0.score != $1.score ? $0.score > $1.score : $0.j < $1.j }

    var out: [(positions: [D2], faces: [[Int]])] = []
    let maxTargets = depth == 4 ? 4 : 2
    for target in targets.prefix(maxTargets) {
        let j = target.j
        let len1 = (j - r + m) % m
        let len2 = m - len1
        let dVec = poly[j] - cur
        let dist = (dVec * dVec).sum().squareRoot()
        let maxS = max(2, min(m, min(len1, len2) + 6))
        let counts = parityCounts(near: dist / avgEdge, parity: len1 & 1, maxValue: maxS)
        for s in counts.prefix(depth == 4 ? 3 : 2) {
            guard s >= 1, (len1 + s).isMultiple(of: 2), len1 + s >= 4, len2 + s >= 4 else { continue }
            var b = LocalQuadBuilder(positions: allUV)
            let diag = b.chain(from: loop[r], to: loop[j], edges: s)
            let loop1 = (0..<len1).map { loop[(r + $0) % m] } + Array(diag.reversed().dropLast())
            let loop2 = (0..<len2).map { loop[(j + $0) % m] } + Array(diag.dropLast())
            let subLimit = depth == 4 ? 2 : 1
            let sub1 = splitConcaveLoop(loop: loop1, allUV: b.positions, depth: depth - 1, limit: subLimit)
            for p1 in sub1 {
                let sub2 = splitConcaveLoop(loop: loop2, allUV: p1.positions, depth: depth - 1, limit: subLimit)
                for p2 in sub2 {
                    out.append((p2.positions, p1.faces + p2.faces))
                    if out.count >= limit { return out }
                }
            }
        }
    }
    return out
}

/// Generate hub-split topologies connecting an interior point `centre` to `K` visible boundary spoke feet
/// (always including every reflex corner so each splits cleanly into two `< 180°` angles with fan 2).
private func hubSplitTopologies(
    borderUV: [D2],
    convex: [Int],
    reflex: [Int],
    angles: [Double],
    isSymFriendly: ([[Int]]) -> Bool,
    priority: Int
) -> [PatchTopology] {
    let m = borderUV.count
    guard m >= 6, m.isMultiple(of: 2) else { return [] }
    // Pick up to two interior hub candidates: the polygon centroid (if inside) and the deepest sample of a 9x9 grid.
    var lo = borderUV[0], hi = borderUV[0]
    for p in borderUV { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
    var centres: [D2] = []
    let centroid = borderUV.reduce(.zero, +) / Double(m)
    if pointInPolygon(centroid, borderUV) { centres.append(centroid) }
    if !reflex.isEmpty {
        let rMean = reflex.reduce(.zero) { $0 + borderUV[$1] } / Double(reflex.count)
        if pointInPolygon(rMean, borderUV) { centres.append(rMean) }
    }
    var bestPt: D2?, bestDist = 0.0
    for gx in 1..<10 {
        for gy in 1..<10 {
            let p = D2(lo.x + (hi.x - lo.x) * Double(gx) / 10.0, lo.y + (hi.y - lo.y) * Double(gy) / 10.0)
            guard pointInPolygon(p, borderUV) else { continue }
            var d = Double.infinity
            for e in 0..<m { d = min(d, pointSegmentDistSq(p, borderUV[e], borderUV[(e + 1) % m])) }
            if d > bestDist { bestDist = d; bestPt = p }
        }
    }
    if let bestPt {
        if centres.allSatisfy({ (($0 - bestPt) * ($0 - bestPt)).sum() > 1e-4 }) { centres.append(bestPt) }
    }
    guard !centres.isEmpty else { return [] }

    var feetSets: [[Int]] = []
    if reflex.count >= 3 && reflex.count <= 8 {
        feetSets.append(reflex.sorted())
    } else if reflex.count == 1 && convex.count == 3 {
        // Arrow-like shape: 1 reflex valley + 3 convex tips -> connect to the reflex valley and midpoints of the two non-adjacent sides.
        let r = reflex[0]
        let all = (convex + [r]).sorted()
        if let pos = all.firstIndex(of: r) {
            let cNext = all[(pos + 1) % 4], cOpp = all[(pos + 2) % 4], cPrev = all[(pos + 3) % 4]
            let lenA = (cOpp - cNext + m) % m
            let lenB = (cPrev - cOpp + m) % m
            if lenA >= 2 && lenB >= 2 {
                let fa = (cNext + lenA / 2) % m, fb = (cOpp + lenB / 2) % m
                feetSets.append([r, fa, fb].sorted())
                let fa2 = (cNext + (lenA + 1) / 2) % m, fb2 = (cOpp + (lenB + 1) / 2) % m
                let alt = [r, fa2, fb2].sorted()
                if alt != feetSets.last { feetSets.append(alt) }
            }
        }
    } else if reflex.count == 1 && convex.count >= 4 {
        // L-like shape: 1 reflex valley + 2 midpoints of the two opposite outer sides.
        let r = reflex[0]
        let all = (convex + [r]).sorted()
        if let pos = all.firstIndex(of: r), all.count >= 5 {
            let cA = all[(pos + 2) % all.count], cB = all[(pos + 3) % all.count], cC = all[(pos + 4) % all.count]
            let len1 = (cB - cA + m) % m, len2 = (cC - cB + m) % m
            if len1 >= 2 && len2 >= 2 {
                feetSets.append([r, (cA + len1 / 2) % m, (cB + len2 / 2) % m].sorted())
            }
            // Also try the two blunt convex corners opposite `r` when they are >= 65 deg.
            if angles[cA] >= 1.1 && angles[cC] >= 1.1 {
                let set = [r, cA, cC].sorted()
                if !feetSets.contains(set) { feetSets.append(set) }
            }
        }
    } else if reflex.count == 0 && convex.count == 5 {
        // Convex 5-gon with uneven sides: pick midpoints of each side that has >= 2 edges.
        let c = convex.sorted()
        var feet: [Int] = []
        var ok = true
        for k in 0..<5 {
            let len = (c[(k + 1) % 5] - c[k] + m) % m
            guard len >= 2 else { ok = false; break }
            feet.append((c[k] + len / 2) % m)
        }
        if ok { feetSets.append(feet.sorted()) }
    }

    let avgEdge = meanEdgeLength(borderUV)
    var out: [PatchTopology] = []
    for centre in centres.prefix(2) {
        for feet in feetSets {
            let k = feet.count
            guard k >= 3, feet.allSatisfy({ isVisibleFromInterior(borderUV, from: centre, to: $0) }) else { continue }
            var arcs: [(len: Int, corner: Int)] = []
            var valid = true
            for i in 0..<k {
                let a = feet[i], b = feet[(i + 1) % k]
                let len = (b - a + m) % m
                guard len >= 2 else { valid = false; break }
                // Pick the sharpest convex corner strictly inside the arc `(a, b)`.
                var bestV = (a + len / 2) % m, bestA = Double.infinity
                for step in 1..<len {
                    let v = (a + step) % m
                    if angles[v] < bestA { bestA = angles[v]; bestV = v }
                }
                arcs.append((len, bestV))
            }
            guard valid else { continue }
            let ideals = feet.map { f -> Double in
                let d = borderUV[f] - centre
                return max(1.0, (d * d).sum().squareRoot() / avgEdge)
            }
            for startParity in 0...1 {
                var baseSpokes = [Int](repeating: 1, count: k)
                var par = startParity
                for i in 0..<k {
                    baseSpokes[i] = nearestWithParity(ideals[i], parity: par, maxValue: max(2, m / 2))
                    par ^= (arcs[i].len & 1)
                }
                guard par == startParity else { continue }
                var spokeOptions = [baseSpokes]
                let padded = baseSpokes.map { $0 < 3 ? $0 + 2 : $0 }
                if padded != baseSpokes && padded.reduce(0, +) <= m * 2 { spokeOptions.append(padded) }
                for spokes in spokeOptions {
                    var b = LocalQuadBuilder(positions: borderUV)
                    let cId = b.vertex(centre)
                    let spokeChains = (0..<k).map { i in b.chain(from: feet[i], to: cId, edges: spokes[i]) }
                    var sectorOk = true
                    for i in 0..<k {
                        let a = feet[i], cV = arcs[i].corner, dV = feet[(i + 1) % k]
                        let l1 = (cV - a + m) % m, l2 = (dV - cV + m) % m
                        guard l1 >= 1, l2 >= 1 else { sectorOk = false; break }
                        let s0 = (0...l1).map { (a + $0) % m }
                        let s1 = (0...l2).map { (cV + $0) % m }
                        let s2 = spokeChains[(i + 1) % k]
                        let s3 = Array(spokeChains[i].reversed())
                        let variants = quadPatch4Variants(sides: [s0, s1, s2, s3], baseUV: b.positions, limit: 3)
                        // Prefer the sector variant that adds the fewest quads at the outer spoke feet `a` and `dV`.
                        let chosen = variants.min { v1, v2 in
                            func footFan(_ faces: [[Int]]) -> Int {
                                var fa = 0, fd = 0
                                for f in faces { for x in f { if x == a { fa += 1 } else if x == dV { fd += 1 } } }
                                return max(fa, fd) * 16 + fa + fd
                            }
                            let f1 = footFan(v1.faces), f2 = footFan(v2.faces)
                            return f1 != f2 ? f1 < f2 : v1.faces.count < v2.faces.count
                        }
                        guard let chosen else { sectorOk = false; break }
                        b.positions = chosen.positions
                        b.faces.append(contentsOf: chosen.faces)
                    }
                    if sectorOk, !b.faces.isEmpty {
                        out.append(PatchTopology(borderCount: m, vertexCount: b.positions.count, faces: b.faces,
                                                 seedUV: b.positions, cost: 0, primary: true,
                                                 seamFriendly: isSymFriendly(b.faces), priority: priority, borderAngles: angles))
                    }
                }
            }
        }
    }
    return out
}

/// Generate uneven-side 4-sided step-down, concave hub-split, and concave diagonal-split candidate topologies
/// for a border in `plane.border`. Does not run when explicit `edit.modifier.points` are supplied.
func extraPatchTopologies(
    plane: RetopologyPatchPlane,
    requestedSides: Int?,
    isSymFriendly: ([[Int]]) -> Bool
) -> [PatchTopology] {
    let borderUV = plane.border, m = borderUV.count
    guard m >= 4, m.isMultiple(of: 2) else { return [] }
    let (convex, reflex, angles) = geometricCorners(borderUV, threshold: 0.20)
    var out: [PatchTopology] = []
    var seenCorners = Set<[Int]>()

    func addFourStepDown(_ corners: [Int], cost: Int, primary: Bool, priority: Int, limit: Int = 4, onlyUneven: Bool = true) {
        let sorted = corners.sorted()
        guard sorted.count == 4, Set(sorted).count == 4, seenCorners.insert(sorted).inserted else { return }
        let sides = (0..<4).map { k -> [Int] in
            let len = (sorted[(k + 1) & 3] - sorted[k] + m) % m
            return (0...len).map { (sorted[k] + $0) % m }
        }
        let l0 = sides[0].count - 1, l1 = sides[1].count - 1, l2 = sides[2].count - 1, l3 = sides[3].count - 1
        guard l0 >= 1, l1 >= 1, l2 >= 1, l3 >= 1 else { return }
        if onlyUneven && l0 == l2 && l1 == l3 { return }
        for v in quadPatch4Variants(sides: sides, baseUV: borderUV, limit: limit) {
            out.append(PatchTopology(borderCount: m, vertexCount: v.positions.count, faces: v.faces,
                                     seedUV: nil, cost: cost, primary: primary,
                                     seamFriendly: isSymFriendly(v.faces), priority: priority, borderAngles: angles))
        }
    }

    if requestedSides == 4 {
        // Explicit 4-sided request: keep equal-opposite-side 4-gons pole-free; add step-downs when opposite sides differ.
        if reflex.isEmpty && convex.count == 4 {
            let s = (0..<4).map { (convex[($0 + 1) & 3] - convex[$0] + m) % m }
            if s[0] != s[2] || s[1] != s[3] {
                addFourStepDown(convex, cost: 0, primary: true, priority: 1, limit: 4)
            }
        } else if reflex.isEmpty && convex.count == 3 {
            let c = convex.sorted()
            let sideLens = (0..<3).map { (c[($0 + 1) % 3] - c[$0] + m) % m }
            for k in (0..<3) where sideLens[k] >= 2 {
                addFourStepDown(c + [(c[k] + sideLens[k] / 2) % m], cost: 0, primary: true, priority: 1, limit: 3)
            }
        } else if reflex.isEmpty && convex.count == 5 {
            let c = convex.sorted()
            for k in (0..<5).sorted(by: { angles[c[$0]] > angles[c[$1]] }) {
                var four = c; four.remove(at: k)
                addFourStepDown(four, cost: 0, primary: true, priority: 1, limit: 2)
            }
        } else {
            let top4 = Array((0..<m).sorted { angles[$0] != angles[$1] ? angles[$0] < angles[$1] : $0 < $1 }.prefix(4)).sorted()
            addFourStepDown(top4, cost: 0, primary: true, priority: 1, limit: 3)
        }
        return out
    }

    if requestedSides == 5 {
        if reflex.isEmpty && convex.count == 5 {
            out.append(contentsOf: hubSplitTopologies(borderUV: borderUV, convex: convex, reflex: [],
                                                      angles: angles, isSymFriendly: isSymFriendly, priority: 1))
        }
        return out
    }

    guard requestedSides == nil else { return [] }

    // 1. Uneven 4-sided step-downs matching the border's actual geometric corners.
    if reflex.isEmpty {
        if convex.count == 4 {
            addFourStepDown(convex, cost: 0, primary: true, priority: 1, limit: 4)
        } else if convex.count == 3 {
            let c = convex.sorted()
            let sideLens = (0..<3).map { (c[($0 + 1) % 3] - c[$0] + m) % m }
            for k in (0..<3) where sideLens[k] >= 2 {
                let m1 = (c[k] + sideLens[k] / 2) % m
                addFourStepDown(c + [m1], cost: 0, primary: true, priority: 1, limit: 3)
                if sideLens[k] >= 3 {
                    let m2 = (c[k] + (sideLens[k] + 1) / 2) % m
                    addFourStepDown(c + [m2], cost: 1, primary: true, priority: 2, limit: 2)
                }
            }
        } else if convex.count == 5 {
            let c = convex.sorted()
            for k in (0..<5).sorted(by: { angles[c[$0]] > angles[c[$1]] }) {
                var four = c; four.remove(at: k)
                addFourStepDown(four, cost: 0, primary: true, priority: 1, limit: 3)
            }
            out.append(contentsOf: hubSplitTopologies(borderUV: borderUV, convex: convex, reflex: [],
                                                      angles: angles, isSymFriendly: isSymFriendly, priority: 1))
        } else if convex.count >= 6 {
            let top4 = Array((0..<m).sorted { angles[$0] != angles[$1] ? angles[$0] < angles[$1] : $0 < $1 }.prefix(4)).sorted()
            addFourStepDown(top4, cost: 0, primary: true, priority: 2, limit: 3)
        }
    }

    // 2. Concave borders: hub splits and recursive reflex-corner diagonal splits.
    if !reflex.isEmpty {
        out.append(contentsOf: hubSplitTopologies(borderUV: borderUV, convex: convex, reflex: reflex,
                                                  angles: angles, isSymFriendly: isSymFriendly, priority: 0))
        let splits = splitConcaveLoop(loop: Array(0..<m), allUV: borderUV, depth: 4, limit: 24)
        for sp in splits {
            out.append(PatchTopology(borderCount: m, vertexCount: sp.positions.count, faces: sp.faces,
                                     seedUV: sp.positions, cost: 0, primary: true,
                                     seamFriendly: isSymFriendly(sp.faces), priority: 0, borderAngles: angles))
        }
    }

    return out
}
