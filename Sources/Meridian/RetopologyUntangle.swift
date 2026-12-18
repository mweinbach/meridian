import Foundation

/// Two-dimensional signed area (twice the triangle area) of `a`, `b`, `c`.
@inline(__always)
func retopoCross2(_ a: D2, _ b: D2, _ c: D2) -> Double {
    (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
}

@inline(__always)
private func retopoCross3(_ a: D3, _ b: D3) -> D3 {
    D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

@inline(__always)
private func retopoLength3(_ a: D3) -> Double { (a * a).sum().squareRoot() }

@inline(__always)
private func retopoUnit3(_ a: D3) -> D3 {
    let m = retopoLength3(a)
    return m > 0 ? a / m : .zero
}

/// Newell area vector (twice the area) and mean centre of a polygon in double precision.
func retopoFaceMetrics(_ face: [Int], _ positions: [V3]) -> (twiceArea: D3, center: D3) {
    let origin = D3(positions[face[0]])
    var area = D3.zero, sum = D3.zero
    for k in face.indices {
        let a = D3(positions[face[k]]), b = D3(positions[face[(k + 1) % face.count]])
        area += retopoCross3(a - origin, b - origin)
        sum += a
    }
    return (area, sum / Double(face.count))
}

/// Whether triangle `(a, b, c)` faces positively along `up` without collapsing to a line.
@inline(__always)
private func retopoTriangleValid(_ a: D3, _ b: D3, _ c: D3, up: D3, minSin: Double) -> Bool {
    let u = b - a, v = c - a
    let lu = retopoLength3(u), lv = retopoLength3(v)
    guard lu > 0, lv > 0 else { return false }
    return (retopoCross3(u, v) * up).sum() > minSin * lu * lv
}

/// Whether a triangle or quad is flipped against `up`, degenerate, or crossed like a bowtie.
/// A quad passes when its Newell normal points along `up` and at least one diagonal splits it
/// into two positively oriented triangles (so convex quads and simple dart quads both pass).
func retopoFaceFolded(_ face: [Int], _ positions: [V3], up: D3, minSin: Double = 1e-6, minCos: Double = 1e-4) -> Bool {
    let u = retopoUnit3(up)
    guard u != .zero else { return true }
    let (twiceArea, _) = retopoFaceMetrics(face, positions)
    let mag = retopoLength3(twiceArea)
    guard mag > 0, (twiceArea * u).sum() > minCos * mag else { return true }
    // Ensure Float32 rounding of `PolyMesh.faceNormal` cannot drop to zero or flip.
    let fArea = V3(twiceArea * 0.5)
    guard length(fArea) > 0, dot(normalized(fArea), V3(u)) > 0 else { return true }
    if face.count == 3 {
        return !retopoTriangleValid(D3(positions[face[0]]), D3(positions[face[1]]), D3(positions[face[2]]), up: u, minSin: minSin)
    }
    guard face.count == 4 else { return false }
    let a = D3(positions[face[0]]), b = D3(positions[face[1]]), c = D3(positions[face[2]]), d = D3(positions[face[3]])
    let ac = retopoTriangleValid(a, b, c, up: u, minSin: minSin) && retopoTriangleValid(a, c, d, up: u, minSin: minSin)
    if ac { return false }
    let bd = retopoTriangleValid(b, c, d, up: u, minSin: minSin) && retopoTriangleValid(b, d, a, up: u, minSin: minSin)
    return !bd
}

/// Whether a 2D quad splits along at least one diagonal into two strictly counter-clockwise triangles.
@inline(__always)
private func retopoQuadSimple2D(_ a: D2, _ b: D2, _ c: D2, _ d: D2, minSin: Double) -> Bool {
    func ok(_ p: D2, _ q: D2, _ r: D2) -> Bool {
        let u = q - p, v = r - p
        let lu = (u * u).sum().squareRoot(), lv = (v * v).sum().squareRoot()
        return lu > 0 && lv > 0 && (u.x * v.y - u.y * v.x) > minSin * lu * lv
    }
    return (ok(a, b, c) && ok(a, c, d)) || (ok(b, c, d) && ok(b, d, a))
}

/// Minimum normalised triangle sine of the better diagonal of a 2D quad.
@inline(__always)
private func retopoQuadDiagonalSin(_ a: D2, _ b: D2, _ c: D2, _ d: D2) -> Double {
    func s(_ p: D2, _ q: D2, _ r: D2) -> Double {
        let u = q - p, v = r - p
        let lu = (u * u).sum().squareRoot(), lv = (v * v).sum().squareRoot()
        return lu > 0 && lv > 0 ? (u.x * v.y - u.y * v.x) / (lu * lv) : -1
    }
    return max(min(s(a, b, c), s(a, c, d)), min(s(b, c, d), s(b, d, a)))
}

/// Whether two open 2D segments strictly cross (endpoints touching do not count).
@inline(__always)
private func retopoSegmentsCross2D(_ a: D2, _ b: D2, _ c: D2, _ d: D2) -> Bool {
    if min(a.x, b.x) >= max(c.x, d.x) || min(c.x, d.x) >= max(a.x, b.x) { return false }
    if min(a.y, b.y) >= max(c.y, d.y) || min(c.y, d.y) >= max(a.y, b.y) { return false }
    let s1 = retopoCross2(a, b, c), s2 = retopoCross2(a, b, d)
    let s3 = retopoCross2(c, d, a), s4 = retopoCross2(c, d, b)
    let eps = 1e-12
    return ((s1 > eps && s2 < -eps) || (s1 < -eps && s2 > eps)) && ((s3 > eps && s4 < -eps) || (s3 < -eps && s4 > eps))
}

/// Tangent basis perpendicular to unit vector `n`, aligned with `preferredAxis` when possible.
func retopoBasis(_ n: D3, preferredAxis: Int? = nil) -> (u: D3, v: D3) {
    var helper: D3
    if let axis = preferredAxis {
        var e = D3.zero
        e[axis] = 1
        let proj = e - n * (e * n).sum()
        if retopoLength3(proj) > 0.25 {
            let u = retopoUnit3(proj)
            return (u, retopoCross3(n, u))
        }
    }
    helper = abs(n.x) < 0.6 ? D3(1, 0, 0) : D3(0, 1, 0)
    let u = retopoUnit3(retopoCross3(helper, n))
    return (u, retopoCross3(n, u))
}

/// Whether two 3D segments that lie on the same side of a surface cross in their shared tangent plane.
func retopoEdgesCrossOnSurface(_ a: V3, _ b: V3, upA: D3, _ c: V3, _ d: V3, upB: D3) -> Bool {
    guard (upA * upB).sum() > 0.3 else { return false }
    let da = D3(a), db = D3(b), dc = D3(c), dd = D3(d)
    let midA = (da + db) * 0.5, midB = (dc + dd) * 0.5
    let span = max(retopoLength3(db - da), retopoLength3(dd - dc))
    guard span > 0 else { return false }
    let up = retopoUnit3(upA + upB)
    guard abs(((midA - midB) * up).sum()) < 0.25 * span else { return false }
    let (u, v) = retopoBasis(up)
    func flat(_ p: D3) -> D2 { let q = p - midA; return D2((q * u).sum(), (q * v).sum()) }
    return retopoSegmentsCross2D(flat(da), flat(db), flat(dc), flat(dd))
}

/// Whether a 2D point lies strictly inside a simple quad (split along its valid diagonal).
private func retopoPointInQuad2D(_ p: D2, _ q: (D2, D2, D2, D2), margin: Double) -> Bool {
    func inside(_ a: D2, _ b: D2, _ c: D2) -> Bool {
        let s = retopoCross2(a, b, c)
        guard s > margin else { return false }
        let m = margin * s
        return retopoCross2(a, b, p) > m && retopoCross2(b, c, p) > m && retopoCross2(c, a, p) > m
    }
    if retopoCross2(q.0, q.1, q.2) > 0 && retopoCross2(q.0, q.2, q.3) > 0 {
        return inside(q.0, q.1, q.2) || inside(q.0, q.2, q.3)
    }
    return inside(q.1, q.2, q.3) || inside(q.1, q.3, q.0)
}

/// Whether two quads on the same side of the surface overlap (crossing non-adjacent edges, or one
/// quad's centre lying strictly inside the other).
func retopoQuadsOverlapOnSurface(_ q0: [Int], up0: D3, _ q1: [Int], up1: D3, _ positions: [V3]) -> Bool {
    guard (up0 * up1).sum() > 0.4 else { return false }
    let p0 = q0.map { D3(positions[$0]) }, p1 = q1.map { D3(positions[$0]) }
    let c0 = (p0[0] + p0[1] + p0[2] + p0[3]) * 0.25, c1 = (p1[0] + p1[1] + p1[2] + p1[3]) * 0.25
    let up = retopoUnit3(up0 + up1)
    let span = max(retopoLength3(p0[2] - p0[0]), retopoLength3(p0[3] - p0[1]),
                   retopoLength3(p1[2] - p1[0]), retopoLength3(p1[3] - p1[1]))
    guard span > 0, abs(((c0 - c1) * up).sum()) < 0.25 * span else { return false }
    let (u, v) = retopoBasis(up)
    func flat(_ p: D3) -> D2 { let q = p - c0; return D2((q * u).sum(), (q * v).sum()) }
    let f0 = p0.map(flat), f1 = p1.map(flat)
    for i in 0..<4 {
        let a = q0[i], b = q0[(i + 1) & 3]
        for j in 0..<4 {
            let c = q1[j], d = q1[(j + 1) & 3]
            if a == c || a == d || b == c || b == d { continue }
            if retopoSegmentsCross2D(f0[i], f0[(i + 1) & 3], f1[j], f1[(j + 1) & 3]) { return true }
        }
    }
    let fc0 = (f0[0] + f0[1] + f0[2] + f0[3]) * 0.25, fc1 = (f1[0] + f1[1] + f1[2] + f1[3]) * 0.25
    if retopoPointInQuad2D(fc0, (f1[0], f1[1], f1[2], f1[3]), margin: 1e-4) { return true }
    if retopoPointInQuad2D(fc1, (f0[0], f0[1], f0[2], f0[3]), margin: 1e-4) { return true }
    return false
}

/// Axis-aligned bounding box for quick rejection of non-overlapping quads.
struct RetopoBox {
    let low, high: V3
    init(_ face: [Int], _ positions: [V3]) {
        var lo = positions[face[0]], hi = lo
        for v in face.dropFirst() { lo = pointwiseMin(lo, positions[v]); hi = pointwiseMax(hi, positions[v]) }
        (low, high) = (lo, hi)
    }
    func overlaps(_ other: RetopoBox, pad: Float = 0) -> Bool {
        low.x - pad <= other.high.x && high.x + pad >= other.low.x &&
        low.y - pad <= other.high.y && high.y + pad >= other.low.y &&
        low.z - pad <= other.high.z && high.z + pad >= other.low.z
    }
}

/// A simple planar projection of a closed border loop, together with its ear-clipping triangulation
/// for mapping points between the border's 2D interior and the unit circle or 3D border surface.
struct RetopologyPatchPlane {
    let origin, u, v, normal: D3
    /// Border vertices in normalised 2D coordinates (shifted by `centroid` and scaled so area is 1).
    let border: [D2]
    /// Border vertices placed counter-clockwise around the unit circle by arc length.
    let disk: [D2]
    let earTris: [(Int, Int, Int)]
    let centroid: D2
    let scale: Double
    let isConvex: Bool

    init?(_ border3D: [V3], surface: RetopologySurface?) {
        let m = border3D.count
        guard m >= 4 else { return nil }
        let pts = border3D.map(D3.init)
        let origin = pts.reduce(.zero, +) / Double(m)
        var newell = D3.zero
        for i in 0..<m { newell += retopoCross3(pts[i] - origin, pts[(i + 1) % m] - origin) }
        let nNewell = retopoUnit3(newell)
        var candidates: [D3] = []
        if let surface {
            var sum = D3.zero
            for p in border3D { sum += D3(surface.nearest(p).normal) }
            var nSurf = retopoUnit3(sum)
            if nSurf != .zero {
                if nNewell != .zero && (nSurf * nNewell).sum() < 0 { nSurf = -nSurf }
                candidates.append(nSurf)
            }
        }
        if nNewell != .zero { candidates.append(nNewell) }
        if candidates.count == 2 {
            let mid = retopoUnit3(candidates[0] + candidates[1])
            if mid != .zero { candidates.append(mid) }
        }
        for n in candidates {
            let (u, v) = retopoBasis(n, preferredAxis: surface?.axis)
            let raw = pts.map { p -> D2 in let q = p - origin; return D2((q * u).sum(), (q * v).sum()) }
            var twiceArea = 0.0, lo = raw[0], hi = raw[0]
            for i in 0..<m {
                twiceArea += retopoCross2(raw[0], raw[i], raw[(i + 1) % m])
                lo = pointwiseMin(lo, raw[i]); hi = pointwiseMax(hi, raw[i])
            }
            let diag = hi - lo, diag2 = (diag * diag).sum()
            guard diag2 > 0, twiceArea > 1e-10 * diag2 else { continue }
            var poly = raw.enumerated().map { ProjectedCorner(x: $1.x, y: $1.y, index: UInt32($0)) }
            var triIdx: [UInt32] = []
            guard (try? ProjectedCorner.triangulate(&poly, into: &triIdx)) != nil, triIdx.count == (m - 2) * 3 else { continue }
            var tris: [(Int, Int, Int)] = []
            tris.reserveCapacity(m - 2)
            for k in stride(from: 0, to: triIdx.count, by: 3) {
                tris.append((Int(triIdx[k]), Int(triIdx[k + 1]), Int(triIdx[k + 2])))
            }
            let area = 0.5 * twiceArea, scale = area.squareRoot()
            let centroid = raw.reduce(.zero, +) / Double(m)
            let norm = raw.map { ($0 - centroid) / scale }
            var lengths = [Double](repeating: 0, count: m + 1)
            for i in 0..<m {
                let d = norm[(i + 1) % m] - norm[i]
                lengths[i + 1] = lengths[i] + (d * d).sum().squareRoot()
            }
            let perim = max(1e-15, lengths[m])
            let disk = (0..<m).map { i -> D2 in
                let angle = 2.0 * Double.pi * lengths[i] / perim
                return D2(cos(angle), sin(angle))
            }
            var convex = true
            for i in 0..<m {
                let a = norm[(i + m - 1) % m], b = norm[i], c = norm[(i + 1) % m]
                let e1 = b - a, e2 = c - b
                let l1 = (e1 * e1).sum().squareRoot(), l2 = (e2 * e2).sum().squareRoot()
                if l1 > 0 && l2 > 0 && (e1.x * e2.y - e1.y * e2.x) < -1e-7 * l1 * l2 { convex = false; break }
            }
            self.origin = origin; self.u = u; self.v = v; self.normal = n
            self.border = norm; self.disk = disk; self.earTris = tris
            self.centroid = centroid; self.scale = scale; self.isConvex = convex
            return
        }
        return nil
    }

    /// Map a normalised 2D point from the unit disk into the border polygon via the shared ear triangulation.
    func mapFromDisk(_ p: D2) -> D2 {
        let (tri, w) = locate(p, in: disk)
        return border[tri.0] * w.x + border[tri.1] * w.y + border[tri.2] * w.z
    }

    /// Lift a normalised 2D point back to 3D by interpolating `border3D` across the ear triangulation.
    func lift(_ p: D2, border3D: [V3]) -> V3 {
        let (tri, w) = locate(p, in: border)
        let q = D3(border3D[tri.0]) * w.x + D3(border3D[tri.1]) * w.y + D3(border3D[tri.2]) * w.z
        return V3(q)
    }

    /// Triangle of `earTris` containing `p` (or closest to it) with clamped non-negative barycentric weights.
    private func locate(_ p: D2, in verts: [D2]) -> ((Int, Int, Int), D3) {
        var bestTri = earTris[0], bestW = D3(1, 0, 0), bestMin = -Double.infinity
        for tri in earTris {
            let a = verts[tri.0], b = verts[tri.1], c = verts[tri.2]
            let denom = retopoCross2(a, b, c)
            guard abs(denom) > 1e-18 else { continue }
            let w0 = retopoCross2(b, c, p) / denom
            let w1 = retopoCross2(c, a, p) / denom
            let w2 = 1.0 - w0 - w1
            let m = min(w0, min(w1, w2))
            if m > bestMin { bestMin = m; bestTri = tri; bestW = D3(w0, w1, w2) }
            if m >= 0 { return (tri, D3(w0, w1, w2)) }
        }
        let clamped = D3(max(0, bestW.x), max(0, bestW.y), max(0, bestW.z))
        let sum = clamped.x + clamped.y + clamped.z
        return (bestTri, sum > 0 ? clamped / sum : D3(1.0 / 3, 1.0 / 3, 1.0 / 3))
    }
}

/// Solution of a quad patch's interior vertices in the normalised 2D parameter plane.
struct PatchSolution2D {
    let uv: [D2]
    /// True when no quad has a reflex corner at a free vertex (and no fixed corner is badly pinched).
    let strictlyConvex: Bool
    /// Smallest normalised triangle sine across every quad's valid diagonal.
    let minSin: Double
    /// Smallest interior corner angle across all quads (degrees).
    let minAngle: Double
    /// Largest edge-length ratio within any single quad.
    let maxEdgeRatio: Double
}

/// Solve a fold-free, well-shaped 2D embedding for a quad patch whose vertices `0..<borderCount` are fixed on `plane.border`.
/// `localFaces` indexes into `0..<totalVerts`. Returns nil when no valid embedding is found.
func solvePatch2D(
    plane: RetopologyPatchPlane,
    totalVerts: Int,
    localFaces: [[Int]],
    seedUV: [D2]? = nil,
    initial: PatchSolution2D? = nil,
    refineQuality: Bool = true
) -> PatchSolution2D? {
    let m = plane.border.count
    let interior = totalVerts - m
    let minSin = 1e-6

    // Boundary-only quads cannot be improved by moving interior vertices; reject impossible patterns fast.
    for q in localFaces where q[0] < m && q[1] < m && q[2] < m && q[3] < m {
        if !retopoQuadSimple2D(plane.border[q[0]], plane.border[q[1]], plane.border[q[2]], plane.border[q[3]], minSin: minSin) {
            return nil
        }
    }
    func evaluate(_ uv: [D2]) -> PatchSolution2D? {
        var worst = Double.infinity, convex = true
        var minAngle = 180.0, maxRatio = 1.0
        let radToDeg = 180.0 / Double.pi
        for q in localFaces {
            let a = uv[q[0]], b = uv[q[1]], c = uv[q[2]], d = uv[q[3]]
            if !retopoQuadSimple2D(a, b, c, d, minSin: minSin) { return nil }
            worst = min(worst, retopoQuadDiagonalSin(a, b, c, d))
            var qMinL = Double.infinity, qMaxL = 0.0
            for k in 0..<4 {
                let i0 = q[k], i1 = q[(k + 1) & 3], i2 = q[(k + 3) & 3]
                let e1 = uv[i1] - uv[i0], e2 = uv[i2] - uv[i0]
                let l1 = (e1 * e1).sum().squareRoot(), l2 = (e2 * e2).sum().squareRoot()
                if l1 < qMinL { qMinL = l1 }
                if l1 > qMaxL { qMaxL = l1 }
                if l1 > 0 && l2 > 0 {
                    let cr = e1.x * e2.y - e1.y * e2.x
                    let dt = e1.x * e2.x + e1.y * e2.y
                    var ang = atan2(cr, dt) * radToDeg
                    if ang < 0 { ang += 360.0 }
                    if ang < minAngle { minAngle = ang }
                    if convex && (i0 >= m || i1 >= m || i2 >= m) && cr <= -1e-6 * l1 * l2 { convex = false }
                } else {
                    minAngle = 0
                    if i0 >= m || i1 >= m || i2 >= m { convex = false }
                }
            }
            let ratio = qMinL > 0 ? qMaxL / qMinL : Double.infinity
            if ratio > maxRatio { maxRatio = ratio }
        }
        return PatchSolution2D(uv: uv, strictlyConvex: convex, minSin: worst, minAngle: minAngle, maxEdgeRatio: maxRatio)
    }

    if interior == 0 {
        return evaluate(plane.border)
    }

    // Sorted adjacency lists for deterministic uniform Laplacian (Tutte) solves.
    var sets = [Set<Int>](repeating: [], count: interior)
    for q in localFaces {
        for k in 0..<4 {
            let a = q[k], b = q[(k + 1) & 3]
            if a >= m { sets[a - m].insert(b) }
            if b >= m { sets[b - m].insert(a) }
        }
    }
    let adj = sets.map { $0.sorted() }

    func solveTutte(boundary: [D2]) -> [D2] {
        let mean = boundary.reduce(.zero, +) / Double(m)
        var uv = boundary + [D2](repeating: mean, count: interior)
        let n = Double(interior + 4).squareRoot()
        let omega = min(1.88, 2.0 / (1.0 + sin(Double.pi / max(3.0, n))))
        let limit = min(800, max(160, interior * 4))
        let tol = refineQuality ? 1e-16 : 1e-12
        for _ in 0..<limit {
            var maxMove = 0.0
            for v in m..<totalVerts {
                let nb = adj[v - m]
                guard !nb.isEmpty else { continue }
                var sum = D2.zero
                for u in nb { sum += uv[u] }
                let target = sum / Double(nb.count)
                let delta = (target - uv[v]) * omega
                uv[v] += delta
                maxMove = max(maxMove, (delta * delta).sum())
            }
            if maxMove < tol { break }
        }
        return uv
    }

    // 1. Direct Tutte embedding (skipped when Stage 2 already starts from a valid Stage 1 solution).
    var tutte: [D2]?
    var tutteSol: PatchSolution2D?
    if initial == nil || initial?.uv.count != totalVerts {
        let t = solveTutte(boundary: plane.border)
        tutte = t
        tutteSol = evaluate(t)
        if let sol = tutteSol, sol.strictlyConvex {
            if !refineQuality || (sol.minAngle >= 55.0 && sol.maxEdgeRatio <= 2.2) { return sol }
        }
    }

    // Build corner triangles that contain at least one free vertex for Garanzha-Kaporin untangling.
    struct Corner { let p0, p1, p2: Int }
    var corners: [Corner] = []
    corners.reserveCapacity(localFaces.count * 4)
    var incident = [[(corner: Int, role: Int)]](repeating: [], count: interior)
    for q in localFaces {
        for k in 0..<4 {
            let p0 = q[k], p1 = q[(k + 1) & 3], p2 = q[(k + 3) & 3]
            guard p0 >= m || p1 >= m || p2 >= m else { continue }
            let idx = corners.count
            corners.append(Corner(p0: p0, p1: p1, p2: p2))
            if p0 >= m { incident[p0 - m].append((idx, 0)) }
            if p1 >= m { incident[p1 - m].append((idx, 1)) }
            if p2 >= m { incident[p2 - m].append((idx, 2)) }
        }
    }
    let invS0 = Double(max(1, localFaces.count))

    func untangle(from start: [D2], theta: Double, sweeps: Int, weights: [Double]? = nil) -> [D2] {
        var uv = start
        var eps = 1e-2
        var allPositive = false
        for sweep in 0..<sweeps {
            // Once strictly positive, the barrier check below keeps every corner positive on all later sweeps.
            if !allPositive {
                var minS = Double.infinity
                for c in corners {
                    let s = retopoCross2(uv[c.p0], uv[c.p1], uv[c.p2]) * invS0
                    if s < minS { minS = s }
                }
                allPositive = minS > 0
                eps = allPositive ? 1e-6 : max(1e-5, 0.2 * (-minS) + 1e-4)
            }
            let barrier = allPositive

            func cornerEnergy(_ c: Corner, at pos: [D2], vOverride: Int, vp: D2) -> (e: Double, s: Double) {
                let a = c.p0 == vOverride ? vp : pos[c.p0]
                let b = c.p1 == vOverride ? vp : pos[c.p1]
                let d = c.p2 == vOverride ? vp : pos[c.p2]
                let u = b - a, w = d - a
                let f = ((u * u).sum() + (w * w).sum()) * invS0
                let s = (u.x * w.y - u.y * w.x) * invS0
                let r = (s * s + 4 * eps * eps).squareRoot()
                let chi = s >= 0 ? 0.5 * (s + r) : (2 * eps * eps) / (r - s)
                let num = (1 - theta) * f + theta * (1 + s * s)
                return (num / chi, s)
            }

            var maxMove = 0.0
            for v in m..<totalVerts {
                let list = incident[v - m]
                guard !list.isEmpty else { continue }
                var energy = 0.0, gx = 0.0, gy = 0.0, h00 = 0.0, h01 = 0.0, h11 = 0.0
                for item in list {
                    let c = corners[item.corner]
                    let wt = weights?[item.corner] ?? 1.0
                    let u = uv[c.p1] - uv[c.p0], w = uv[c.p2] - uv[c.p0]
                    let f = ((u * u).sum() + (w * w).sum()) * invS0
                    let s = (u.x * w.y - u.y * w.x) * invS0
                    let r = (s * s + 4 * eps * eps).squareRoot()
                    let chi = s >= 0 ? 0.5 * (s + r) : (2 * eps * eps) / (r - s)
                    let rMinusS = s <= 0 ? (r - s) : (4 * eps * eps) / (r + s)
                    let num = (1 - theta) * f + theta * (1 + s * s)
                    let e = num / chi
                    let ef = ((1 - theta) / chi) * wt
                    let es = ((2 * theta * s) / chi - e / r) * wt
                    let efs = -ef / r
                    let ess = (2 * theta * rMinusS / (r * chi) - ((2 * theta * s) / chi - e / r) / r + e * s / (r * r * r)) * wt
                    energy += e * wt
                    let gf: D2, gs: D2, cf: Double
                    switch item.role {
                    case 0: gf = -2 * (u + w) * invS0; gs = D2(u.y - w.y, w.x - u.x) * invS0; cf = 4 * invS0
                    case 1: gf = 2 * u * invS0; gs = D2(w.y, -w.x) * invS0; cf = 2 * invS0
                    default: gf = 2 * w * invS0; gs = D2(-u.y, u.x) * invS0; cf = 2 * invS0
                    }
                    gx += ef * gf.x + es * gs.x
                    gy += ef * gf.y + es * gs.y
                    h00 += ef * cf + 2 * efs * gf.x * gs.x + ess * gs.x * gs.x
                    h01 += efs * (gf.x * gs.y + gf.y * gs.x) + ess * gs.x * gs.y
                    h11 += ef * cf + 2 * efs * gf.y * gs.y + ess * gs.y * gs.y
                }
                guard energy.isFinite && gx.isFinite && gy.isFinite else { continue }
                let tr = h00 + h11, diff = h00 - h11
                let disc = (diff * diff + 4 * h01 * h01).squareRoot()
                let lam1 = 0.5 * (tr + disc), lam2 = 0.5 * (tr - disc)
                let floor = max(1e-12, 1e-5 * max(abs(lam1), 1.0))
                if lam2 < floor { let add = floor - lam2; h00 += add; h11 += add }
                let det = h00 * h11 - h01 * h01
                guard det > 1e-30 else { continue }
                var step = D2(-(h11 * gx - h01 * gy) / det, -(-h01 * gx + h00 * gy) / det)
                let stepLen = (step * step).sum().squareRoot()
                if stepLen > 1.5 { step *= 1.5 / stepLen }
                var alpha = 1.0
                for _ in 0..<14 {
                    let cand = uv[v] + step * alpha
                    var nextE = 0.0, ok = true
                    for item in list {
                        let (ce, cs) = cornerEnergy(corners[item.corner], at: uv, vOverride: v, vp: cand)
                        if (barrier && cs <= 0) || !ce.isFinite { ok = false; break }
                        nextE += ce * (weights?[item.corner] ?? 1.0)
                    }
                    if ok && nextE < energy {
                        let moved = cand - uv[v]
                        uv[v] = cand
                        maxMove = max(maxMove, (moved * moved).sum())
                        break
                    }
                    alpha *= 0.5
                }
            }
            if allPositive && sweep >= 12 && maxMove < 1e-10 { break }
            if !allPositive && sweep >= 40 && maxMove < 1e-14 { break }
        }
        return uv
    }

    var best: PatchSolution2D? = tutteSol
    func consider(_ uv: [D2]) {
        guard let sol = evaluate(uv) else { return }
        guard let cur = best else { best = sol; return }
        if sol.strictlyConvex != cur.strictlyConvex {
            if sol.strictlyConvex { best = sol }
            return
        }
        let sOk = sol.minAngle >= 30.0 && sol.maxEdgeRatio <= 4.0
        let cOk = cur.minAngle >= 30.0 && cur.maxEdgeRatio <= 4.0
        if sOk != cOk {
            if sOk { best = sol }
            return
        }
        if abs(sol.minAngle - cur.minAngle) > 0.25 {
            if sol.minAngle > cur.minAngle { best = sol }
        } else if abs(sol.maxEdgeRatio - cur.maxEdgeRatio) > 0.05 {
            if sol.maxEdgeRatio < cur.maxEdgeRatio { best = sol }
        } else if sol.minSin > cur.minSin {
            best = sol
        }
    }

    func cornerWeights(for uv: [D2]) -> [Double] {
        var weights = [Double](repeating: 1.0, count: corners.count)
        let radToDeg = 180.0 / Double.pi
        for (idx, c) in corners.enumerated() {
            let u = uv[c.p1] - uv[c.p0], w = uv[c.p2] - uv[c.p0]
            let lu = (u * u).sum().squareRoot(), lw = (w * w).sum().squareRoot()
            var wt = 1.0
            if lu > 0 && lw > 0 {
                let cr = u.x * w.y - u.y * w.x
                let dt = u.x * w.x + u.y * w.y
                var ang = atan2(cr, dt) * radToDeg
                if ang < 0 { ang += 360.0 }
                if ang < 38.0 {
                    let t = (38.0 - ang) / 38.0
                    wt += 6.0 * t * t
                } else if ang > 148.0 {
                    let t = min(1.0, (ang - 148.0) / 32.0)
                    wt += 4.0 * t * t
                }
                let ratio = max(lu, lw) / min(lu, lw)
                if ratio > 3.4 {
                    wt *= min(4.0, 1.0 + (ratio - 3.4) * 0.6)
                }
            }
            weights[idx] = min(16.0, wt)
        }
        return weights
    }

    func minimaxPolish() {
        guard refineQuality, let cur = best, cur.minAngle < 35.0 || cur.maxEdgeRatio > 3.8 else { return }
        let rounds = interior <= 40 ? 2 : 1
        let sweeps = interior <= 40 ? 50 : 35
        for _ in 0..<rounds {
            guard let b = best, b.minAngle < 34.0 || b.maxEdgeRatio > 3.9 else { break }
            let w = cornerWeights(for: b.uv)
            let beforeMin = b.minAngle, beforeRatio = b.maxEdgeRatio
            consider(untangle(from: b.uv, theta: 0.0, sweeps: sweeps, weights: w))
            if let after = best, after.minAngle <= beforeMin + 0.1 && after.maxEdgeRatio >= beforeRatio - 0.01 { break }
        }
    }

    if let initial, initial.uv.count == totalVerts, refineQuality {
        best = initial
        let sweeps = initial.strictlyConvex ? 36 : 60
        consider(untangle(from: initial.uv, theta: 0.01, sweeps: sweeps))
        if let b = best, b.strictlyConvex {
            minimaxPolish()
            return best
        }
        // Only compute Tutte and fallback untangles when the Stage 1 solution still has a concave free corner.
        let t = solveTutte(boundary: plane.border)
        tutte = t
        tutteSol = evaluate(t)
        if let ts = tutteSol { consider(t); if ts.strictlyConvex { minimaxPolish(); return best } }
    }

    let tutteUV = tutte ?? solveTutte(boundary: plane.border)
    if let sol = tutteSol, sol.strictlyConvex {
        // Tutte is already strictly convex (even on mildly concave borders); one fast polish suffices.
        consider(untangle(from: tutteUV, theta: 0.01, sweeps: 36))
        minimaxPolish()
        return best
    }

    if let seedUV, seedUV.count == totalVerts {
        consider(seedUV)
        consider(untangle(from: seedUV, theta: 0.01, sweeps: refineQuality ? 90 : 20))
        if !refineQuality {
            if best != nil { return best }
        } else if let b = best, b.strictlyConvex && b.minAngle >= 34.0 && b.maxEdgeRatio <= 3.5 {
            minimaxPolish()
            return best
        }
    }

    if !refineQuality {
        // Fast screening pass for concave topologies where Tutte folded: one short pullback or Tutte untangle.
        if let sol = tutteSol { return sol }
        let diskUV = solveTutte(boundary: plane.disk)
        let pullback = plane.border + (m..<totalVerts).map { plane.mapFromDisk(diskUV[$0]) }
        consider(pullback)
        if best != nil { return best }
        consider(untangle(from: pullback, theta: 0.05, sweeps: 20))
        if best != nil { return best }
        consider(untangle(from: tutteUV, theta: 0.05, sweeps: 20))
        return best
    }

    if tutteSol != nil {
        consider(untangle(from: tutteUV, theta: 0.01, sweeps: 60))
        if let b = best, b.strictlyConvex {
            minimaxPolish()
            return best
        }
    }

    // 2. Pullback from the unit disk through the border's ear triangulation places every interior vertex inside the polygon.
    let diskUV = solveTutte(boundary: plane.disk)
    let pullback = plane.border + (m..<totalVerts).map { plane.mapFromDisk(diskUV[$0]) }
    consider(pullback)
    let fromPullback = untangle(from: pullback, theta: 0.02, sweeps: 100)
    consider(fromPullback)
    if let b = best, b.strictlyConvex {
        minimaxPolish()
        return best
    }

    // 3. Also try untangling directly from the Tutte embedding, and with zero area bias for narrow corners.
    if tutteSol == nil {
        let fromTutte = untangle(from: tutteUV, theta: 0.02, sweeps: 100)
        consider(fromTutte)
        if let b = best, b.strictlyConvex {
            minimaxPolish()
            return best
        }
        consider(untangle(from: pullback, theta: 0.0, sweeps: 120))
        if best == nil {
            consider(untangle(from: fromTutte, theta: 0.25, sweeps: 140))
        }
    } else {
        consider(untangle(from: pullback, theta: 0.0, sweeps: 100))
    }
    minimaxPolish()
    return best
}

/// Lift a local 2D patch solution onto `surface` and relax its interior vertices without turning any face over
/// or degrading its 2D-optimised angles and edge ratios. Returns the `totalVerts - border3D.count` interior 3D
/// positions when every face is valid and non-flipped, else nil.
func liftAndSettlePatch(
    border3D: [V3],
    localFaces: [[Int]],
    plane: RetopologyPatchPlane,
    solution: PatchSolution2D,
    surface: RetopologySurface?,
    skipRelax: Bool = false
) -> [V3]? {
    let m = border3D.count, total = solution.uv.count
    let interior = total - m
    let normalF = V3(plane.normal)
    let radius = border3D.map { length($0 - V3(plane.origin)) }.max() ?? 1

    func projectPoint(_ p3: V3, alongPlane: Bool) -> V3 {
        guard let surface else { return p3 }
        if alongPlane {
            let hit = surface.projected(p3, along: normalF)
            if length(hit.position - p3) <= 3 * radius && dot(hit.normal, normalF) > 0.05 {
                return hit.position
            }
        }
        return surface.nearest(p3).position
    }

    var rings = [Set<Int>](repeating: [], count: interior)
    for face in localFaces {
        for k in 0..<4 {
            let a = face[k], b = face[(k + 1) & 3]
            if a >= m { rings[a - m].insert(b) }
            if b >= m { rings[b - m].insert(a) }
        }
    }
    let order = rings.map { $0.sorted() }

    func faceUp(_ face: [Int], _ p: [V3]) -> D3 {
        guard let surface else { return plane.normal }
        let c = (p[face[0]] + p[face[1]] + p[face[2]] + p[face[3]]) * 0.25
        return D3(surface.nearest(c).normal)
    }

    func evaluateLifted(_ p: [V3]) -> (minA: Double, maxR: Double)? {
        var minA = 180.0, maxR = 1.0
        let radToDeg = 180.0 / Double.pi
        for face in localFaces {
            let up = faceUp(face, p)
            if retopoFaceFolded(face, p, up: up, minSin: 1e-6, minCos: 1e-3) { return nil }
            let c = (D3(p[face[0]]) + D3(p[face[1]]) + D3(p[face[2]]) + D3(p[face[3]])) * 0.25
            let (u, w) = retopoBasis(up)
            var q = [D2](repeating: .zero, count: 4)
            for k in 0..<4 { let d = D3(p[face[k]]) - c; q[k] = D2((d * u).sum(), (d * w).sum()) }
            var lo = Double.infinity, hi = 0.0
            for k in 0..<4 {
                let e1 = q[(k + 1) & 3] - q[k], e2 = q[(k + 3) & 3] - q[k]
                let l1 = (e1 * e1).sum().squareRoot(), l2 = (e2 * e2).sum().squareRoot()
                lo = min(lo, l1); hi = max(hi, l1)
                if l1 > 0 && l2 > 0 {
                    var a = atan2(e1.x * e2.y - e1.y * e2.x, e1.x * e2.x + e1.y * e2.y) * radToDeg
                    if a < 0 { a += 360.0 }
                    if a < minA { minA = a }
                } else { minA = 0 }
            }
            maxR = max(maxR, lo > 0 ? hi / lo : Double.infinity)
        }
        return (minA, maxR)
    }

    func attempt(alongPlane: Bool) -> [V3]? {
        var p = border3D
        p.reserveCapacity(total)
        for i in 0..<interior {
            let lifted = plane.lift(solution.uv[m + i], border3D: border3D)
            p.append(projectPoint(lifted, alongPlane: alongPlane))
        }
        // If curved projection flipped a face, pull flipped faces' free vertices gently toward their neighbours,
        // caching each face's surface normal and recomputing only faces whose vertices moved.
        var cachedUp = localFaces.map { faceUp($0, p) }
        if localFaces.indices.contains(where: { retopoFaceFolded(localFaces[$0], p, up: cachedUp[$0], minSin: 1e-6, minCos: 1e-3) }), interior > 0 {
            var vertFaces = [[Int]](repeating: [], count: interior)
            for (fi, face) in localFaces.enumerated() {
                for v in face where v >= m { vertFaces[v - m].append(fi) }
            }
            for _ in 0..<40 {
                var badVerts = [Bool](repeating: false, count: interior), anyBad = false
                for (fi, face) in localFaces.enumerated() where retopoFaceFolded(face, p, up: cachedUp[fi], minSin: 1e-6, minCos: 1e-3) {
                    anyBad = true
                    for v in face where v >= m { badVerts[v - m] = true }
                }
                if !anyBad { break }
                var dirtyFaces = [Bool](repeating: false, count: localFaces.count)
                for i in 0..<interior where badVerts[i] && !order[i].isEmpty {
                    let v = m + i
                    let mean = order[i].reduce(V3.zero) { $0 + p[$1] } / Float(order[i].count)
                    var step = (mean - p[v]) * 0.5
                    if let surface {
                        let up = surface.nearest(p[v]).normal
                        step -= up * dot(step, up)
                        p[v] = surface.nearest(p[v] + step).position
                    } else { p[v] += step }
                    for fi in vertFaces[i] { dirtyFaces[fi] = true }
                }
                for fi in localFaces.indices where dirtyFaces[fi] { cachedUp[fi] = faceUp(localFaces[fi], p) }
            }
        }
        guard var curQ = evaluateLifted(p) else { return nil }
        guard interior > 0 else { return [] }
        // Only run surface Laplacian smoothing on convex curved patches when it does not degrade quality.
        guard plane.isConvex, let surface, !skipRelax else { return Array(p[m...]) }
        var vUp = (0..<interior).map { surface.nearest(p[m + $0]).normal }
        for _ in 0..<12 {
            var next = p
            var nextUp = vUp
            for i in 0..<interior where !order[i].isEmpty {
                let v = m + i
                let mean = order[i].reduce(V3.zero) { $0 + p[$1] } / Float(order[i].count)
                var step = (mean - p[v]) * 0.5
                step -= vUp[i] * dot(step, vUp[i])
                let hit = surface.nearest(p[v] + step)
                next[v] = hit.position
                nextUp[i] = hit.normal
            }
            if let nextQ = evaluateLifted(next), nextQ.minA >= curQ.minA - 0.5 && nextQ.maxR <= curQ.maxR * 1.02 {
                p = next
                vUp = nextUp
                curQ = nextQ
                continue
            }
            break
        }
        return Array(p[m...])
    }

    if let p = attempt(alongPlane: true) { return p }
    if surface != nil, let p = attempt(alongPlane: false) { return p }
    return nil
}
