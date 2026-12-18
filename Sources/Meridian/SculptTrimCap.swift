import Foundation

/// Replaces a planar trim cap's triangulation with an even equilateral-lattice constrained
/// Delaunay triangulation while keeping its boundary vertices and edges untouched.
enum SculptTrimCap {
    struct Output {
        /// New interior vertex positions on the cap plane, numbered starting at `nextVertex`.
        let addedPositions: [V3]
        /// Outward-wound cap triangles referencing original boundary IDs and `nextVertex...`.
        let triangles: [SIMD3<Int32>]
    }

    private struct BoundaryEdge {
        let a, b: Int32
        let pa, pb: D2
        let minX, maxX, minY, maxY: Double
        let lengthSq: Double
    }

    /// Retriangulate one planar cap region to spacing near `detail`.
    /// Returns `nil` to keep `triangles` unchanged when the boundary is degenerate or no
    /// interior points need to be added; throws only if `detail` would exceed `maxNewVertices`.
    static func refine(triangles: [SIMD3<Int32>], position: (Int32) -> V3, detail: Float,
                       nextVertex: Int32, maxNewVertices: Int) throws -> Output? {
        guard !triangles.isEmpty, detail > 0 else { return nil }
        // 1. Compute average outward plane normal and anchor from the emitted cap triangles.
        var normalSum = D3.zero
        var originSum = D3.zero
        for t in triangles {
            let a = D3(position(t.x)), b = D3(position(t.y)), c = D3(position(t.z))
            let ab = b - a, ac = c - a
            normalSum += D3(ab.y * ac.z - ab.z * ac.y, ab.z * ac.x - ab.x * ac.z, ab.x * ac.y - ab.y * ac.x)
            originSum += a + b + c
        }
        let nLen2 = (normalSum * normalSum).sum()
        guard nLen2 > 0 else { return nil }
        let normalLen = nLen2.squareRoot()
        let capArea = 0.5 * normalLen
        let normal = normalSum / normalLen
        let planeOrigin = originSum / Double(triangles.count * 3)

        // Canonical right-handed orthonormal basis aligned with X when possible so symmetric
        // horizontal/front cuts receive a symmetric equilateral lattice.
        let ref = abs(normal.x) < 0.9 ? D3(1, 0, 0) : D3(0, 1, 0)
        let uRaw = ref - normal * (ref * normal).sum()
        let uLen = (uRaw * uRaw).sum().squareRoot()
        guard uLen > 0 else { return nil }
        let u = uRaw / uLen
        let v = D3(normal.y * u.z - normal.z * u.y, normal.z * u.x - normal.x * u.z, normal.x * u.y - normal.y * u.x)

        // 2. Extract unmatched directed boundary edges (internal diagonals between coplanar
        //    cap faces cancel out). Sorted deterministically by (low, high, dir).
        var rawEdges: [(low: Int32, high: Int32, forward: Bool)] = []
        rawEdges.reserveCapacity(triangles.count * 3)
        for t in triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                guard a != b else { continue }
                rawEdges.append(a < b ? (a, b, true) : (b, a, false))
            }
        }
        rawEdges.sort {
            if $0.low != $1.low { return $0.low < $1.low }
            if $0.high != $1.high { return $0.high < $1.high }
            return $0.forward && !$1.forward
        }
        var directedBoundary: [(Int32, Int32)] = []
        var idx = 0
        while idx < rawEdges.count {
            let lo = rawEdges[idx].low, hi = rawEdges[idx].high
            var end = idx + 1
            while end < rawEdges.count && rawEdges[end].low == lo && rawEdges[end].high == hi { end += 1 }
            var net = 0
            for j in idx..<end { net += rawEdges[j].forward ? 1 : -1 }
            if abs(net) > 1 { return nil }
            if net == 1 { directedBoundary.append((lo, hi)) }
            else if net == -1 { directedBoundary.append((hi, lo)) }
            idx = end
        }
        guard directedBoundary.count >= 3 else { return nil }

        // 3. Collect unique boundary vertices (sorted ascending) and project onto (u, v).
        var boundaryVerts: [Int32] = []
        boundaryVerts.reserveCapacity(directedBoundary.count * 2)
        for (a, b) in directedBoundary { boundaryVerts.append(a); boundaryVerts.append(b) }
        boundaryVerts.sort()
        var uniqueVerts: [Int32] = []
        uniqueVerts.reserveCapacity(boundaryVerts.count)
        for v in boundaryVerts where v != uniqueVerts.last { uniqueVerts.append(v) }
        boundaryVerts = uniqueVerts
        let bCount = boundaryVerts.count
        var localOf: [Int32: Int32] = [:]
        localOf.reserveCapacity(bCount * 2)
        var boundary2D: [D2] = []
        boundary2D.reserveCapacity(bCount)
        var boundary3D: [V3] = []
        boundary3D.reserveCapacity(bCount)
        var seenBits = Set<SIMD3<UInt32>>()
        seenBits.reserveCapacity(bCount * 2)
        var minX = Double.infinity, maxX = -Double.infinity
        var minY = Double.infinity, maxY = -Double.infinity
        for (i, vid) in boundaryVerts.enumerated() {
            let p3 = position(vid) + V3.zero
            guard seenBits.insert(SIMD3(p3.x.bitPattern, p3.y.bitPattern, p3.z.bitPattern)).inserted else { return nil }
            let d = D3(p3) - planeOrigin
            let p2 = D2((d * u).sum(), (d * v).sum())
            localOf[vid] = Int32(i)
            boundary2D.append(p2)
            boundary3D.append(p3)
            if p2.x < minX { minX = p2.x }
            if p2.x > maxX { maxX = p2.x }
            if p2.y < minY { minY = p2.y }
            if p2.y > maxY { maxY = p2.y }
        }
        let spanX = maxX - minX, spanY = maxY - minY
        let span = max(spanX, spanY)
        guard span > 0 else { return nil }

        // Check that the projected 2D winding is CCW (positive signed area).
        var polyArea2 = 0.0
        var edges: [BoundaryEdge] = []
        edges.reserveCapacity(directedBoundary.count)
        for (a, b) in directedBoundary {
            let la = localOf[a]!, lb = localOf[b]!
            let pa = boundary2D[Int(la)], pb = boundary2D[Int(lb)]
            polyArea2 += pa.x * pb.y - pb.x * pa.y
            let dx = pb.x - pa.x, dy = pb.y - pa.y
            let l2 = dx * dx + dy * dy
            if l2 <= 1e-24 * span * span { return nil }
            edges.append(BoundaryEdge(a: la, b: lb, pa: pa, pb: pb,
                                      minX: min(pa.x, pb.x), maxX: max(pa.x, pb.x),
                                      minY: min(pa.y, pb.y), maxY: max(pa.y, pb.y), lengthSq: l2))
        }
        guard polyArea2 > 0 else { return nil }

        // 4. Generate equilateral hex-grid interior points via scanline inclusion + clearance grid.
        //    Spacing 0.9 * detail places interior edges squarely inside [0.5, 2.0] * detail and
        //    below the requested detail size.
        let h = Double(detail) * 0.9
        guard h > span * Double(Float.ulpOfOne) * 4 else {
            throw ModelingError("Trim detail \(detail) m is too small for the cap size; use a larger detail size")
        }
        let cellArea = h * h * 0.8660254037844386
        let estimated = capArea / cellArea
        if estimated > Double(maxNewVertices) {
            throw ModelingError("Trim detail \(detail) m would exceed the limit of \(Sculpt.maximumVertices) vertices; use a larger detail size")
        }
        let dy = h * 0.8660254037844386
        let clearance = h * 0.58
        let clearanceSq = clearance * clearance
        let rowEstimate = (spanY / dy) + 2
        if rowEstimate > 250_000 || (spanX / h) > 250_000 { return nil }

        let originX = 0.5 * (minX + maxX)
        let originY = 0.5 * (minY + maxY)

        // Spatial grid over boundary edges for O(1) clearance queries.
        let invCell = 1.0 / h
        var edgeGrid: [SIMD2<Int32>: [Int32]] = [:]
        edgeGrid.reserveCapacity(edges.count * 2)
        for (ei, e) in edges.enumerated() {
            let gx0 = Int32(((e.minX - clearance) * invCell).rounded(.down))
            let gx1 = Int32(((e.maxX + clearance) * invCell).rounded(.down))
            let gy0 = Int32(((e.minY - clearance) * invCell).rounded(.down))
            let gy1 = Int32(((e.maxY + clearance) * invCell).rounded(.down))
            // Skip populating excessive cells for a single absurdly long edge; fallback below checks it.
            guard Int64(gx1 - gx0 + 1) * Int64(gy1 - gy0 + 1) <= 4096 else { return nil }
            for gy in gy0...gy1 {
                for gx in gx0...gx1 { edgeGrid[SIMD2(gx, gy), default: []].append(Int32(ei)) }
            }
        }
        @inline(__always) func isClear(_ x: Double, _ y: Double) -> Bool {
            let gx = Int32((x * invCell).rounded(.down)), gy = Int32((y * invCell).rounded(.down))
            guard let list = edgeGrid[SIMD2(gx, gy)] else { return true }
            for ei in list {
                let e = edges[Int(ei)]
                let ex = e.pb.x - e.pa.x, ey = e.pb.y - e.pa.y
                let px = x - e.pa.x, py = y - e.pa.y
                let t = min(1.0, max(0.0, (px * ex + py * ey) / e.lengthSq))
                let dx = px - ex * t, dy = py - ey * t
                if dx * dx + dy * dy < clearanceSq { return false }
            }
            return true
        }

        // Scanline active-edge list sorted by minY.
        let sortedByY = edges.indices.sorted { edges[$0].minY < edges[$1].minY }
        var active: [Int] = []
        var cursor = 0
        var crossings: [(x: Double, dir: Int)] = []
        var interior2D: [D2] = []
        if spanY > 2 * clearance && spanX > 2 * clearance {
            let rStart = Int(((minY + clearance - originY) / dy).rounded(.up))
            let rEnd = Int(((maxY - clearance - originY) / dy).rounded(.down))
            if rStart <= rEnd {
                interior2D.reserveCapacity(min(maxNewVertices, max(16, Int(estimated) + 16)))
                for r in rStart...rEnd {
                    let y = originY + Double(r) * dy
                    while cursor < sortedByY.count && edges[sortedByY[cursor]].minY <= y {
                        active.append(sortedByY[cursor])
                        cursor += 1
                    }
                    active.removeAll { edges[$0].maxY <= y }
                    guard active.count >= 2 else { continue }
                    crossings.removeAll(keepingCapacity: true)
                    for ei in active {
                        let e = edges[ei]
                        let up = e.pa.y <= y && e.pb.y > y
                        let dn = e.pb.y <= y && e.pa.y > y
                        guard up || dn else { continue }
                        let t = (y - e.pa.y) / (e.pb.y - e.pa.y)
                        crossings.append((e.pa.x + t * (e.pb.x - e.pa.x), up ? 1 : -1))
                    }
                    guard crossings.count >= 2 else { continue }
                    crossings.sort { $0.x < $1.x }
                    let shift = (r & 1) != 0 ? 0.5 : 0.0
                    let reverse = (r & 1) != 0
                    var rowPts: [D2] = []
                    var winding = 0
                    for i in 0..<(crossings.count - 1) {
                        winding += crossings[i].dir
                        guard winding != 0 else { continue }
                        let xLo = crossings[i].x + clearance
                        let xHi = crossings[i + 1].x - clearance
                        guard xLo <= xHi else { continue }
                        let cStart = Int(((xLo - originX) / h - shift).rounded(.up))
                        let cEnd = Int(((xHi - originX) / h - shift).rounded(.down))
                        guard cStart <= cEnd else { continue }
                        for c in cStart...cEnd {
                            let x = originX + (Double(c) + shift) * h
                            if isClear(x, y) { rowPts.append(D2(x, y)) }
                        }
                    }
                    if reverse && rowPts.count > 1 { rowPts.reverse() }
                    if interior2D.count + rowPts.count > maxNewVertices {
                        throw ModelingError("Trim detail \(detail) m would exceed the limit of \(Sculpt.maximumVertices) vertices; use a larger detail size")
                    }
                    interior2D.append(contentsOf: rowPts)
                }
            }
        }

        // If no interior points fit, keep the existing minimal Delaunay cap (unless a side wall
        // seam splits a tiny cap with many faces, in which case CDT below cleans it cleanly).
        if interior2D.isEmpty && triangles.count <= bCount - 2 { return nil }

        // 5. Build exact constrained Delaunay triangulation using MeshBooleanTriangulation.
        let iCount = interior2D.count
        let cx = 0.5 * (minX + maxX), cy = 0.5 * (minY + maxY)
        let big = max(span * 4.0, h * 4.0)
        @inline(__always) func to3D(_ p: D2) -> V3 { V3(planeOrigin + u * p.x + v * p.y) }
        var pts3D: [V3] = []
        pts3D.reserveCapacity(3 + bCount + iCount)
        pts3D.append(to3D(D2(cx - 2 * big, cy - big)))
        pts3D.append(to3D(D2(cx + 2 * big, cy - big)))
        pts3D.append(to3D(D2(cx, cy + 3 * big)))
        pts3D.append(contentsOf: boundary3D)
        for p in interior2D { pts3D.append(to3D(p)) }

        let mbPoints = MeshBooleanPoints(pts3D)
        guard var cdt = MeshBooleanTriangulation(mbPoints, corners: SIMD3(0, 1, 2)) else { return nil }
        do {
            for i in 0..<bCount { try cdt.insert(Int32(3 + i), keepDelaunay: true) }
            for i in 0..<iCount { try cdt.insert(Int32(3 + bCount + i), keepDelaunay: true) }
            for e in edges { try cdt.constrain(3 + e.a, 3 + e.b) }
        } catch {
            return nil
        }
        cdt.relax()

        // 6. Keep connected components separated by constrained edges whose centroid lies inside.
        let cdtTriCount = cdt.triangles.count / 3
        var comp = [Int32](repeating: -1, count: cdtTriCount)
        var keep = [Bool](repeating: false, count: cdtTriCount)
        var queue: [Int] = []
        var nextComp: Int32 = 0
        func isInside2D(_ p: D2) -> Bool {
            var w = 0
            for e in edges {
                if e.pa.y <= p.y {
                    if e.pb.y > p.y && (e.pb.x - e.pa.x) * (p.y - e.pa.y) - (p.x - e.pa.x) * (e.pb.y - e.pa.y) > 0 { w += 1 }
                } else if e.pb.y <= p.y && (e.pb.x - e.pa.x) * (p.y - e.pa.y) - (p.x - e.pa.x) * (e.pb.y - e.pa.y) < 0 {
                    w -= 1
                }
            }
            return w != 0
        }
        var all2D = boundary2D
        all2D.append(contentsOf: interior2D)
        for seed in 0..<cdtTriCount where comp[seed] < 0 {
            let cid = nextComp
            nextComp += 1
            queue.removeAll(keepingCapacity: true)
            queue.append(seed)
            comp[seed] = cid
            var touchesSuper = false
            var head = 0
            while head < queue.count {
                let t = queue[head]
                head += 1
                for k in 0..<3 {
                    if cdt.triangles[3 * t + k] < 3 { touchesSuper = true }
                    if !cdt.fixed[3 * t + k] {
                        let nb = Int(cdt.neighbors[3 * t + k])
                        if nb >= 0 && comp[nb] < 0 {
                            comp[nb] = cid
                            queue.append(nb)
                        }
                    }
                }
            }
            guard !touchesSuper else { continue }
            let a = all2D[Int(cdt.triangles[3 * seed] - 3)]
            let b = all2D[Int(cdt.triangles[3 * seed + 1] - 3)]
            let c = all2D[Int(cdt.triangles[3 * seed + 2] - 3)]
            guard isInside2D((a + b + c) / 3.0) else { continue }
            for t in queue { keep[t] = true }
        }

        var localTris: [SIMD3<Int32>] = []
        localTris.reserveCapacity(cdtTriCount)
        for t in 0..<cdtTriCount where keep[t] {
            let a = cdt.triangles[3 * t] - 3
            let b = cdt.triangles[3 * t + 1] - 3
            let c = cdt.triangles[3 * t + 2] - 3
            localTris.append(SIMD3(a, b, c))
        }
        guard !localTris.isEmpty else { return nil }

        // Verify the kept cap triangles match the exact input boundary edge set (no split edge).
        var outEdges: [(low: Int32, high: Int32, forward: Bool)] = []
        outEdges.reserveCapacity(localTris.count * 3)
        for t in localTris {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                outEdges.append(a < b ? (a, b, true) : (b, a, false))
            }
        }
        outEdges.sort {
            if $0.low != $1.low { return $0.low < $1.low }
            if $0.high != $1.high { return $0.high < $1.high }
            return $0.forward && !$1.forward
        }
        var expected = Set<UInt64>()
        expected.reserveCapacity(edges.count * 2)
        for e in edges { expected.insert(UInt64(UInt32(e.a)) << 32 | UInt64(UInt32(e.b))) }
        var matched = 0
        idx = 0
        while idx < outEdges.count {
            let lo = outEdges[idx].low, hi = outEdges[idx].high
            var end = idx + 1
            while end < outEdges.count && outEdges[end].low == lo && outEdges[end].high == hi { end += 1 }
            var net = 0
            for j in idx..<end { net += outEdges[j].forward ? 1 : -1 }
            if abs(net) > 1 { return nil }
            if net != 0 {
                let key = net == 1 ? (UInt64(UInt32(lo)) << 32 | UInt64(UInt32(hi)))
                                   : (UInt64(UInt32(hi)) << 32 | UInt64(UInt32(lo)))
                guard expected.contains(key) else { return nil }
                matched += 1
            } else if end - idx != 2 {
                return nil
            }
            idx = end
        }
        guard matched == expected.count else { return nil }

        // 7. Gentle interior 2D tangential relaxation + Lawson flips to smooth the rim transition.
        if iCount > 0 {
            relaxInterior(positions: &all2D, triangles: &localTris, boundaryCount: bCount, minArea2: h * h * 1e-10)
        }

        var added: [V3] = []
        added.reserveCapacity(iCount)
        for i in 0..<iCount { added.append(to3D(all2D[bCount + i])) }
        var result: [SIMD3<Int32>] = []
        result.reserveCapacity(localTris.count)
        let bc = Int32(bCount)
        for t in localTris {
            let a = t.x < bc ? boundaryVerts[Int(t.x)] : nextVertex + (t.x - bc)
            let b = t.y < bc ? boundaryVerts[Int(t.y)] : nextVertex + (t.y - bc)
            let c = t.z < bc ? boundaryVerts[Int(t.z)] : nextVertex + (t.z - bc)
            result.append(SIMD3(a, b, c))
        }
        return Output(addedPositions: added, triangles: result)
    }

    @inline(__always) private static func area2(_ a: D2, _ b: D2, _ c: D2) -> Double {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    }

    /// Three passes of simultaneous Jacobi Laplacian smoothing on interior vertices (pinned boundary),
    /// reverting any vertex involved in a flipped or crushed triangle, followed by Lawson flips.
    private static func relaxInterior(positions: inout [D2], triangles: inout [SIMD3<Int32>],
                                      boundaryCount: Int, minArea2: Double) {
        let n = positions.count
        let iCount = n - boundaryCount
        guard iCount > 0 else { return }
        var sum = [D2](repeating: .zero, count: iCount)
        var count = [Int32](repeating: 0, count: iCount)
        var next = positions
        var revert = [Bool](repeating: false, count: iCount)
        let bc = Int32(boundaryCount)
        for _ in 0..<3 {
            for i in 0..<iCount { sum[i] = .zero; count[i] = 0; revert[i] = false }
            for t in triangles {
                for (u, w) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] {
                    if u >= bc { sum[Int(u - bc)] += positions[Int(w)]; count[Int(u - bc)] += 1 }
                    if w >= bc { sum[Int(w - bc)] += positions[Int(u)]; count[Int(w - bc)] += 1 }
                }
            }
            for i in 0..<iCount {
                let p = positions[boundaryCount + i]
                if count[i] > 0 {
                    let avg = sum[i] / Double(count[i])
                    next[boundaryCount + i] = p + (avg - p) * 0.5
                } else {
                    next[boundaryCount + i] = p
                }
            }
            for t in triangles {
                let a = Int(t.x), b = Int(t.y), c = Int(t.z)
                let oldA = area2(positions[a], positions[b], positions[c])
                let newA = area2(next[a], next[b], next[c])
                if newA <= max(minArea2, oldA * 0.2) {
                    if t.x >= bc { revert[Int(t.x - bc)] = true }
                    if t.y >= bc { revert[Int(t.y - bc)] = true }
                    if t.z >= bc { revert[Int(t.z - bc)] = true }
                }
            }
            for i in 0..<iCount where revert[i] { next[boundaryCount + i] = positions[boundaryCount + i] }
            // Re-check once in case reverting one vertex inverted a neighbor triangle.
            var bad = false
            for t in triangles {
                if area2(next[Int(t.x)], next[Int(t.y)], next[Int(t.z)]) <= minArea2 { bad = true; break }
            }
            if !bad { swap(&positions, &next) }
            lawsonPass(positions: positions, triangles: &triangles, minArea2: minArea2)
        }
    }

    private static func lawsonPass(positions: [D2], triangles: inout [SIMD3<Int32>], minArea2: Double) {
        let m = triangles.count
        var halfEdges: [(low: Int32, high: Int32, t: Int32, k: UInt8)] = []
        halfEdges.reserveCapacity(m * 3)
        for t in 0..<m {
            let tri = triangles[t]
            let cs = (tri.x, tri.y, tri.z)
            for (k, a, b) in [(UInt8(0), cs.0, cs.1), (UInt8(1), cs.1, cs.2), (UInt8(2), cs.2, cs.0)] {
                halfEdges.append((min(a, b), max(a, b), Int32(t), k))
            }
        }
        halfEdges.sort {
            if $0.low != $1.low { return $0.low < $1.low }
            if $0.high != $1.high { return $0.high < $1.high }
            return $0.t < $1.t
        }
        var touched = [Bool](repeating: false, count: m)
        var i = 0
        while i + 1 < halfEdges.count {
            let e0 = halfEdges[i]
            var j = i + 1
            while j < halfEdges.count && halfEdges[j].low == e0.low && halfEdges[j].high == e0.high { j += 1 }
            if j - i == 2 {
                let e1 = halfEdges[i + 1]
                let t0 = Int(e0.t), t1 = Int(e1.t)
                if !touched[t0] && !touched[t1] {
                    let k0 = Int(e0.k), k1 = Int(e1.k)
                    let a = triangles[t0][k0], b = triangles[t0][(k0 + 1) % 3], c = triangles[t0][(k0 + 2) % 3]
                    let d = triangles[t1][(k1 + 2) % 3]
                    if a != d && b != d && c != d && triangles[t1][k1] == b && triangles[t1][(k1 + 1) % 3] == a {
                        let pa = positions[Int(a)], pb = positions[Int(b)], pc = positions[Int(c)], pd = positions[Int(d)]
                        if area2(pc, pd, pb) > minArea2 && area2(pd, pc, pa) > minArea2 {
                            let ax = pa.x - pd.x, ay = pa.y - pd.y
                            let bx = pb.x - pd.x, by = pb.y - pd.y
                            let cx = pc.x - pd.x, cy = pc.y - pd.y
                            let la = ax * ax + ay * ay, lb = bx * bx + by * by, lc = cx * cx + cy * cy
                            let inCircle = la * (bx * cy - by * cx) - lb * (ax * cy - ay * cx) + lc * (ax * by - ay * bx)
                            let scale = max(la, lb, lc)
                            if inCircle > 1e-9 * scale * scale {
                                triangles[t0] = SIMD3(c, d, b)
                                triangles[t1] = SIMD3(d, c, a)
                                touched[t0] = true
                                touched[t1] = true
                            }
                        }
                    }
                }
            }
            i = j
        }
    }
}
