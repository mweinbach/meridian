import Foundation

// Rotation-, translation-, and scale-invariant graph and joint frames, plus
// mirror-plane detection across both world axes and tilted symmetry planes.

extension SkinMesher {
    /// Right-handed orthonormal basis tied to the graph or a joint:
    /// `x` is the across axis (mirror normal when mirrored, middle principal axis otherwise),
    /// `y` is the primary axis (major in-plane axis when mirrored, major principal axis otherwise),
    /// `z` is the through axis (`x × y`, used as the `secondRadii` axis).
    struct Frame {
        var x: D3
        var y: D3
        var z: D3
    }

    /// Minimum normalized eigenvalue gap (and 2D covariance discriminant ratio) needed to trust
    /// PCA eigenvectors rather than falling back to rotation-invariant point-index tie-breaking.
    /// At `1e-3`, single-precision input rounding (`~1e-7`) tilts an eigenvector by at most `~1e-4` rad.
    static let axisTieSeparation = 1e-3

    /// Perpendicular-distance threshold (as a fraction of `invariantSize`) below which a graph is
    /// treated as a straight chain whose roll follows world `+X` or `+Y` via `chartBasis`.
    /// Staying 10x above `1e-4` keeps chains near `1e-4 * size` cleanly straight under float turns
    /// and keeps the projected fallback direction conditioned within `~1e-4` rad once bent.
    static let straightToleranceFactor = 1e-3

    /// Bounding-sphere diameter around the unweighted centroid, invariant under
    /// rigid motions and homogeneous under uniform scale above `1e-6`.
    static func invariantSize(points p: [D3], radii r: [Double], radii2 r2: [Double]) -> Double {
        var center = D3.zero
        for pt in p { center += pt }
        center /= Double(p.count)
        var radius = 0.0
        for i in p.indices {
            let d = p[i] - center
            let reach = (d * d).sum().squareRoot() + max(r[i], r2[i])
            if reach > radius { radius = reach }
        }
        return max(2.0 * radius, 1e-6)
    }

    /// Orthonormal pair `(b1, b2)` spanning the plane perpendicular to unit `n`.
    /// When `n` lies on a world axis, chooses the standard remaining world axes so
    /// degenerate (single-point or collinear) graphs match world `(X, Y, Z)`.
    /// For straight chains (all points within `straightToleranceFactor * size`, i.e. `1e-3 * size`,
    /// of one line), both mirrored and unmirrored graphs take `b1` by projecting world `+X`
    /// perpendicular to `n` when `|n.x| < 0.7`, and world `+Y` otherwise.
    private static func chartBasis(orthogonalTo n: D3, axis: Int) -> (D3, D3) {
        if axis == 0 { return (D3(0, 1, 0), D3(0, 0, 1)) }
        if axis == 1 { return (D3(1, 0, 0), D3(0, 0, 1)) }
        if axis == 2 { return (D3(1, 0, 0), D3(0, 1, 0)) }
        let ref = abs(n.x) < 0.7 ? D3(1, 0, 0) : D3(0, 1, 0)
        let b1 = unit(ref - n * dot(ref, n))
        return (b1, unit(cross(n, b1)))
    }

    /// Fixes the sign of unit axis `v` using rotation-invariant weighted moments
    /// around `center`, falling back to the lowest-index point clear of zero.
    private static func orientAxis(
        _ v: D3, points p: [D3], weights w: [Double], radii r: [Double], center: D3, size: Double
    ) -> D3 {
        var m3 = 0.0, a3 = 0.0
        var mR = 0.0, aR = 0.0
        for i in p.indices {
            let s = dot(p[i] - center, v)
            let ws = w[i] * s
            m3 += ws * s * s
            a3 += abs(ws * s * s)
            let rs = r[i] * r[i] * s
            mR += rs
            aR += abs(rs)
        }
        if a3 > 0 && abs(m3) > 1e-4 * a3 { return m3 >= 0 ? v : -v }
        if aR > 0 && abs(mR) > 1e-4 * aR { return mR >= 0 ? v : -v }
        let tol = 1e-4 * size
        for i in p.indices {
            let s = dot(p[i] - center, v)
            if abs(s) > tol { return s >= 0 ? v : -v }
        }
        return v
    }

    /// Weighted centroid and normalized 3x3 covariance eigensystem sorted `val[0] >= val[1] >= val[2]`.
    static func eigenCovariance3D(
        points p: [D3], weights w: [Double]
    ) -> (center: D3, values: (Double, Double, Double), vectors: (D3, D3, D3), trace: Double) {
        var wSum = 0.0, center = D3.zero
        for i in p.indices { center += p[i] * w[i]; wSum += w[i] }
        if wSum > 0 { center /= wSum }
        var c00 = 0.0, c01 = 0.0, c02 = 0.0, c11 = 0.0, c12 = 0.0, c22 = 0.0
        for i in p.indices {
            let d = p[i] - center, wi = w[i]
            c00 += wi * d.x * d.x; c01 += wi * d.x * d.y; c02 += wi * d.x * d.z
            c11 += wi * d.y * d.y; c12 += wi * d.y * d.z; c22 += wi * d.z * d.z
        }
        let trace = c00 + c11 + c22
        guard trace > 1e-30 else {
            return (center, (0, 0, 0), (D3(0, 1, 0), D3(1, 0, 0), D3(0, 0, 1)), 0)
        }
        let inv = 1.0 / trace
        var m = SIMD16<Double>(c00 * inv, c01 * inv, c02 * inv,
                               c01 * inv, c11 * inv, c12 * inv,
                               c02 * inv, c12 * inv, c22 * inv,
                               0, 0, 0, 0, 0, 0, 0)
        var v = SIMD16<Double>(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0)
        for _ in 0..<32 {
            if abs(m[1]) + abs(m[2]) + abs(m[5]) < 1e-15 { break }
            for pair in 0..<3 {
                let a = pair == 2 ? 1 : 0, b = pair == 0 ? 1 : 2
                let ab = m[a * 3 + b]
                if abs(ab) < 1e-300 { continue }
                let theta = (m[b * 3 + b] - m[a * 3 + a]) / (2 * ab)
                let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
                let cs = 1.0 / (t * t + 1).squareRoot(), sn = t * cs
                for k in 0..<3 {
                    let ka = m[k * 3 + a], kb = m[k * 3 + b]
                    m[k * 3 + a] = cs * ka - sn * kb
                    m[k * 3 + b] = sn * ka + cs * kb
                }
                for k in 0..<3 {
                    let ak = m[a * 3 + k], bk = m[b * 3 + k]
                    m[a * 3 + k] = cs * ak - sn * bk
                    m[b * 3 + k] = sn * ak + cs * bk
                }
                for k in 0..<3 {
                    let ka = v[k * 3 + a], kb = v[k * 3 + b]
                    v[k * 3 + a] = cs * ka - sn * kb
                    v[k * 3 + b] = sn * ka + cs * kb
                }
            }
        }
        var items: [(Double, D3)] = (0..<3).map { i in (m[i * 4], unit(D3(v[i], v[3 + i], v[6 + i]))) }
        items.sort { $0.0 > $1.0 }
        return (center, (items[0].0, items[1].0, items[2].0), (items[0].1, items[1].1, items[2].1), trace)
    }

    /// Principal unit axes `(v0, v1, v2)` ordered from largest to smallest spread,
    /// with rotation-invariant signs and deterministic resolution of repeated eigenvalues.
    static func principalAxes3D(points p: [D3], radii r: [Double], size: Double) -> (D3, D3, D3) {
        let (center, vals, vecs, trace) = eigenCovariance3D(points: p, weights: r)
        guard trace > 1e-30 else { return (D3(0, 1, 0), D3(1, 0, 0), D3(0, 0, 1)) }
        let sep = axisTieSeparation
        let tol = straightToleranceFactor * size
        let d01 = vals.0 - vals.1 > sep
        let d12 = vals.1 - vals.2 > sep

        func firstPerp(to u: D3) -> D3? {
            for pt in p {
                let q = (pt - center) - u * dot(pt - center, u)
                if (q * q).sum().squareRoot() > tol { return unit(q) }
            }
            return nil
        }

        if d01 && d12 {
            let v0 = orientAxis(vecs.0, points: p, weights: r, radii: r, center: center, size: size)
            let v1 = orientAxis(vecs.1, points: p, weights: r, radii: r, center: center, size: size)
            let v1o = unit(v1 - v0 * dot(v1, v0))
            return (v0, v1o, unit(cross(v0, v1o)))
        }
        if d01 && !d12 {
            let v0 = orientAxis(vecs.0, points: p, weights: r, radii: r, center: center, size: size)
            let v1 = firstPerp(to: v0) ?? chartBasis(orthogonalTo: v0, axis: -1).0
            return (v0, v1, unit(cross(v0, v1)))
        }
        if !d01 && d12 {
            let v2 = orientAxis(vecs.2, points: p, weights: r, radii: r, center: center, size: size)
            let v0 = firstPerp(to: v2) ?? chartBasis(orthogonalTo: v2, axis: -1).0
            return (v0, unit(cross(v2, v0)), v2)
        }
        // All three eigenvalues equal (e.g. regular tetrahedron, octahedron, or cube).
        var v0: D3?
        for pt in p {
            let q = pt - center
            if (q * q).sum().squareRoot() > tol { v0 = unit(q); break }
        }
        guard let a0 = v0 else { return (D3(0, 1, 0), D3(1, 0, 0), D3(0, 0, 1)) }
        let a1 = firstPerp(to: a0) ?? chartBasis(orthogonalTo: a0, axis: -1).0
        return (a0, a1, unit(cross(a0, a1)))
    }

    /// Major unit axis of a weighted 2D covariance of `vectors` projected orthogonal to unit `normal`.
    private static func majorAxisInPlane(
        _ vectors: [D3], weights: [Double], normal: D3, axis: Int, minTrace: Double = 1e-30
    ) -> D3? {
        let (b1, b2) = chartBasis(orthogonalTo: normal, axis: axis)
        var c11 = 0.0, c12 = 0.0, c22 = 0.0
        for i in vectors.indices {
            let d = vectors[i], wi = weights[i]
            let x = dot(d, b1), y = dot(d, b2)
            c11 += wi * x * x; c12 += wi * x * y; c22 += wi * y * y
        }
        let trace = c11 + c22
        let diff = c11 - c22
        let disc = (diff * diff + 4 * c12 * c12).squareRoot()
        guard trace > minTrace, disc > axisTieSeparation * trace else { return nil }
        let phi = 0.5 * atan2(2 * c12, diff)
        return unit(b1 * cos(phi) + b2 * sin(phi))
    }

    /// Intrinsic right-handed frame for the whole graph.
    static func computeGraphFrame(points p: [D3], radii r: [Double], size: Double, mirror: Mirror?) -> Frame {
        if let m = mirror {
            let fx = m.normal
            var wSum = 0.0, center = D3.zero
            for i in p.indices { center += p[i] * r[i]; wSum += r[i] }
            if wSum > 0 { center /= wSum }
            let offsets = p.map { $0 - center }
            let tol = straightToleranceFactor * size
            let minTrace = max(1e-30, wSum * tol * tol)
            let fy: D3
            if let major = majorAxisInPlane(offsets, weights: r, normal: fx, axis: m.axis, minTrace: minTrace) {
                fy = orientAxis(major, points: p, weights: r, radii: r, center: center, size: size)
            } else {
                var picked: D3?
                for d in offsets {
                    let q = d - fx * dot(d, fx)
                    if (q * q).sum().squareRoot() > tol { picked = unit(q); break }
                }
                fy = picked ?? chartBasis(orthogonalTo: fx, axis: m.axis).0
            }
            return Frame(x: fx, y: fy, z: unit(cross(fx, fy)))
        }
        let (v0, v1, _) = principalAxes3D(points: p, radii: r, size: size)
        return Frame(x: v1, y: v0, z: unit(cross(v1, v0)))
    }

    /// Intrinsic right-handed frame for joint `j`.
    /// Elliptical joints share the graph frame so their box aligns with `graphThrough`.
    /// Round mirrored joints orient their in-plane `y` axis to their own links (preferring
    /// on-plane spine links, then the major 2D spread of links, then the first projected link)
    /// so upright skeletons and orthogonal frames stay aligned to their own limbs.
    func jointFrame(_ j: Int) -> Frame {
        guard let m = mirror else { return graphFrame }
        if isElliptical(j) { return graphFrame }
        if m.map[j] < j {
            let tf = jointFrame(m.map[j])
            return Frame(x: Self.mirrored(tf.x, m), y: Self.mirrored(tf.y, m), z: Self.mirrored(tf.z, m))
        }
        let fx = m.normal
        let limbs = neighbours[j]
        let onPlane = m.map[j] == j
        var fy: D3?
        if onPlane {
            let spineDirs = limbs.filter { m.map[$0] == $0 }.map { n -> D3 in
                let d = Self.unit(p[n] - p[j])
                return Self.unit(d - fx * Self.dot(d, fx))
            }.filter { $0 != .zero }
            if !spineDirs.isEmpty {
                let ws = [Double](repeating: 1.0, count: spineDirs.count)
                let minTrace = Double(spineDirs.count) * Self.axisTieSeparation * Self.axisTieSeparation
                fy = Self.majorAxisInPlane(spineDirs, weights: ws, normal: fx, axis: m.axis, minTrace: minTrace) ?? spineDirs[0]
            }
        }
        if fy == nil {
            var projDirs: [D3] = []
            for n in limbs {
                let d = Self.unit(p[n] - p[j])
                let q = d - fx * Self.dot(d, fx)
                if (q * q).sum().squareRoot() > 0.05 { projDirs.append(Self.unit(q)) }
            }
            if !projDirs.isEmpty {
                let ws = [Double](repeating: 1.0, count: projDirs.count)
                let minTrace = Double(projDirs.count) * Self.axisTieSeparation * Self.axisTieSeparation
                fy = Self.majorAxisInPlane(projDirs, weights: ws, normal: fx, axis: m.axis, minTrace: minTrace) ?? projDirs[0]
            }
        }
        var ay = fy ?? graphFrame.y
        let dy = Self.dot(ay, graphFrame.y)
        if abs(dy) > 1e-4 {
            if dy < 0 { ay = -ay }
        } else if Self.dot(ay, graphFrame.z) < 0 {
            ay = -ay
        }
        return Frame(x: fx, y: ay, z: Self.unit(Self.cross(fx, ay)))
    }

    // MARK: Mirror plane helpers

    @inline(__always) static func signedPlaneDistance(_ q: D3, _ m: Mirror) -> Double {
        if m.axis >= 0 {
            let sign = m.normal[m.axis] >= 0 ? 1.0 : -1.0
            return (q[m.axis] - m.center) * sign
        }
        return dot(q, m.normal) - m.center
    }

    @inline(__always) static func reflect(_ q: D3, _ m: Mirror) -> D3 {
        if m.axis >= 0 {
            var q = q
            q[m.axis] = 2 * m.center - q[m.axis]
            return q
        }
        return q - m.normal * (2 * (dot(q, m.normal) - m.center))
    }

    @inline(__always) static func mirrored(_ v: D3, _ m: Mirror) -> D3 {
        if m.axis >= 0 {
            var v = v
            v[m.axis] = -v[m.axis]
            return v
        }
        return v - m.normal * (2 * dot(v, m.normal))
    }

    @inline(__always) static func snapToPlane(_ q: D3, _ m: Mirror) -> D3 {
        if m.axis >= 0 {
            var q = q
            q[m.axis] = m.center
            return q
        }
        return q - m.normal * (dot(q, m.normal) - m.center)
    }

    @inline(__always) static func snapDirToPlane(_ v: D3, _ m: Mirror) -> D3 {
        if m.axis >= 0 {
            var v = v
            v[m.axis] = 0
            return v
        }
        return v - m.normal * dot(v, m.normal)
    }

    /// Detects a reflection plane of `graph` (preserving points, `radii`, `secondRadii`, `flatEnds`,
    /// and `links`) within `1e-5` of the graph's bounding-sphere diameter (`invariantSize`).
    /// Checks world axes `[0, 2, 1]`, raw covariance principal axes, and candidate normals `p[i] - p[j]`
    /// from compatible vertex pairs so tilted mirror planes stay detected even when two covariance
    /// eigenvalues are equal or close enough for float-rotation drift to tilt an eigenvector.
    /// When multiple non-trivial planes exist, chooses rotation-invariantly and independent of
    /// discovery order by the lowest-index swapped vertex, then largest offset from the plane
    /// (clustering ties within `1e-4 * invariantSize`), then lexicographically smallest swap map.
    static func detectMirror(of graph: SkinGraph) -> Mirror? {
        let p = graph.points.map(D3.init)
        let radii = graph.radii.map(Double.init)
        let radii2 = graph.points.indices.map { Double(graph.secondRadius(at: $0)) }
        let invSize = invariantSize(points: p, radii: radii, radii2: radii2)
        let tolerance = 1e-5 * invSize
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
        let flatSet = Set(graph.flatEnds ?? [])

        func checkPlane(axis: Int, rawNormal: D3) -> Mirror? {
            let n = unit(rawNormal)
            guard n != .zero else { return nil }
            var lo = Double.infinity, hi = -Double.infinity
            if axis >= 0 {
                for pt in p { lo = min(lo, pt[axis]); hi = max(hi, pt[axis]) }
            } else {
                for pt in p { let s = dot(pt, n); lo = min(lo, s); hi = max(hi, s) }
            }
            let c0 = 0.5 * (lo + hi)
            var map = [Int](repeating: -1, count: p.count)
            for i in p.indices {
                var q: D3
                if axis >= 0 {
                    q = p[i]; q[axis] = 2 * c0 - q[axis]
                } else {
                    q = p[i] - n * (2 * (dot(p[i], n) - c0))
                }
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
                guard best >= 0 else { return nil }
                map[i] = best
            }
            guard map.indices.allSatisfy({ map[map[$0]] == $0 && flatSet.contains($0) == flatSet.contains(map[$0]) }),
                  let i0 = map.indices.first(where: { map[$0] != $0 }),
                  graph.links.allSatisfy({ links.contains(EdgeKey(map[$0[0]], map[$0[1]])) }) else { return nil }
            if axis >= 0 {
                var signed = D3.zero; signed[axis] = 1
                if p[i0][axis] - c0 < 0 { signed[axis] = -1 }
                return Mirror(axis: axis, normal: signed, center: c0, map: map)
            }
            // Refine the plane normal from swapped pairs to eliminate float-rotation drift.
            var refined = D3.zero
            for i in p.indices where map[i] > i {
                var diff = p[i] - p[map[i]]
                if dot(diff, n) < 0 { diff = -diff }
                refined += diff
            }
            var rn = unit(refined)
            if rn == .zero { rn = n }
            var rLo = Double.infinity, rHi = -Double.infinity
            for pt in p { let s = dot(pt, rn); rLo = min(rLo, s); rHi = max(rHi, s) }
            var rc = 0.5 * (rLo + rHi)
            if dot(p[i0], rn) - rc < 0 { rn = -rn; rc = -rc }
            return Mirror(axis: -1, normal: rn, center: rc, map: map)
        }

        var nonTrivial: [Mirror] = []
        for axis in [0, 2, 1] {
            var e = D3.zero; e[axis] = 1
            if let m = checkPlane(axis: axis, rawNormal: e) {
                nonTrivial.append(m)
            }
        }
        // Check raw covariance principal axes for tilted mirror planes (skip those already matching a world candidate).
        let (wCenter, _, (v0, v1, v2), covTrace) = eigenCovariance3D(points: p, weights: radii)
        for cand in [v0, v1, v2] {
            if nonTrivial.contains(where: { abs(dot($0.normal, cand)) > 1.0 - 1e-6 }) { continue }
            if let m = checkPlane(axis: -1, rawNormal: cand),
               !nonTrivial.contains(where: { $0.map == m.map }) {
                nonTrivial.append(m)
            }
        }
        // Check candidate normals from compatible vertex pairs `p[i] - p[j]` (exact mirror normal
        // direction with no division by covariance eigenvalue gaps, so near-equal or tied eigenvalues
        // still find every tilted mirror plane).
        if p.count >= 2 {
            var deg = [Int](repeating: 0, count: p.count)
            var nbSingle = [Int](repeating: -1, count: p.count)
            for link in graph.links {
                let a = link[0], b = link[1]
                deg[a] += 1; deg[b] += 1
                nbSingle[a] = b; nbSingle[b] = a
            }
            var centroid = D3.zero
            for pt in p { centroid += pt }
            centroid /= Double(p.count)
            let distC = p.map { pt -> Double in
                let d = pt - centroid
                return (d * d).sum().squareRoot()
            }
            var c00 = 0.0, c01 = 0.0, c02 = 0.0, c11 = 0.0, c12 = 0.0, c22 = 0.0
            let hasCov = covTrace > 1e-30
            if hasCov {
                let inv = 1.0 / covTrace
                for i in p.indices {
                    let d = p[i] - wCenter, wi = radii[i] * inv
                    c00 += wi * d.x * d.x; c01 += wi * d.x * d.y; c02 += wi * d.x * d.z
                    c11 += wi * d.y * d.y; c12 += wi * d.y * d.z; c22 += wi * d.z * d.z
                }
            }
            let order = Array(p.indices).sorted { distC[$0] < distC[$1] }
            let distTol = 4 * tolerance
            var pairCands: [(Double, D3)] = []
            for a in order.indices {
                let i = order[a], di = distC[i], degi = deg[i], fi = flatSet.contains(i)
                let ri = radii[i], r2i = radii2[i], nbi = nbSingle[i]
                var b = a + 1
                while b < order.count && distC[order[b]] - di <= distTol {
                    let j = order[b]
                    b += 1
                    guard deg[j] == degi, flatSet.contains(j) == fi,
                          abs(radii[j] - ri) <= tolerance, abs(radii2[j] - r2i) <= tolerance else { continue }
                    if degi == 1 {
                        let nbj = nbSingle[j]
                        guard deg[nbj] == deg[nbi], abs(distC[nbj] - distC[nbi]) <= distTol,
                              abs(radii[nbj] - radii[nbi]) <= tolerance else { continue }
                    }
                    let diff = p[i] - p[j]
                    let len = (diff * diff).sum().squareRoot()
                    guard len > tolerance else { continue }
                    let n = diff / len
                    if hasCov {
                        let cn = D3(c00 * n.x + c01 * n.y + c02 * n.z,
                                    c01 * n.x + c11 * n.y + c12 * n.z,
                                    c02 * n.x + c12 * n.y + c22 * n.z)
                        let res = cn - n * dot(n, cn)
                        if (res * res).sum() > 1e-6 { continue }
                    }
                    pairCands.append((len, n))
                }
            }
            // Test widest pairs first so the most accurate normal vector runs first.
            if pairCands.count > 1 { pairCands.sort { $0.0 > $1.0 } }
            var tested: [D3] = []
            for (_, cand) in pairCands {
                if nonTrivial.contains(where: { abs(dot($0.normal, cand)) > 1.0 - 1e-6 }) { continue }
                if tested.contains(where: { abs(dot($0, cand)) > 1.0 - 1e-12 }) { continue }
                if let m = checkPlane(axis: -1, rawNormal: cand) {
                    if !nonTrivial.contains(where: { $0.map == m.map }) { nonTrivial.append(m) }
                } else {
                    tested.append(cand)
                }
            }
        }
        if nonTrivial.isEmpty { return nil }
        if nonTrivial.count == 1 { return nonTrivial[0] }
        // Pick rotation-invariantly and independent of discovery order: lowest-index swapped vertex,
        // then largest offset from the plane (clustering ties within `1e-4 * invSize`), then
        // lexicographically smallest swap map (never preferring a world-axis plane on a tie, since
        // a 3D rotation turns every world-axis plane tilted).
        let ranked = nonTrivial.map { m -> (mirror: Mirror, i0: Int, dist: Double) in
            let i0 = m.map.indices.first(where: { m.map[$0] != $0 }) ?? Int.max
            let dist = i0 < p.count ? abs(signedPlaneDistance(p[i0], m)) : 0
            return (m, i0, dist)
        }
        let bestI0 = ranked.map(\.i0).min() ?? Int.max
        let atI0 = ranked.filter { $0.i0 == bestI0 }
        let bestDist = atI0.map(\.dist).max() ?? 0
        let distTol = 1e-4 * invSize
        return atI0.filter { $0.dist >= bestDist - distTol }
            .min { $0.mirror.map.lexicographicallyPrecedes($1.mirror.map) }?
            .mirror
    }
}
