import Foundation

@inline(__always) func groomDot(_ a: D3, _ b: D3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
@inline(__always) func groomLength(_ a: D3) -> Double { groomDot(a, a).squareRoot() }
@inline(__always) func groomCross(_ a: D3, _ b: D3) -> D3 {
    D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

/// Precomputed angle-weighted pseudonormals (Baerentzen and Aanaes 2005) on a
/// `SurfaceTree` so grooming brushes classify inside versus outside accurately
/// on both closed scalps and oriented open caps, including concave edges and
/// corners. Vertices with identical positions are welded by exact bit pattern
/// (normalizing -0 to +0) so hard edges and UV seams share their edge and
/// vertex pseudonormals, independent of object scale.
struct GroomCollider: Sendable {
    private struct PositionKey: Hashable {
        let x, y, z: UInt32
        init(_ p: V3) {
            func bits(_ v: Float) -> UInt32 { v == 0 ? 0 : v.bitPattern }
            x = bits(p.x)
            y = bits(p.y)
            z = bits(p.z)
        }
    }

    private struct EdgeKey: Hashable {
        let a, b: Int32
        init(_ u: Int32, _ v: Int32) {
            if u <= v { a = u; b = v } else { a = v; b = u }
        }
    }

    /// Unit geometric normal per triangle, or zero for degenerate triangles.
    let faceNormals: [V3]
    /// Unit edge pseudonormal per triangle edge (`3 * t + 0` for `(0,1)`,
    /// `+1` for `(1,2)`, `+2` for `(2,0)`), accumulated in double precision.
    let edgeNormals: [V3]
    /// Angle-weighted vertex pseudonormal per original vertex slot, shared
    /// across coincident welded vertices.
    let vertexNormals: [V3]
    /// True when at least one non-degenerate welded edge belongs to a single triangle.
    let hasBoundary: Bool
    /// Conservative bounding sphere center and radius (for fast outside rejection on closed surfaces).
    let boundCenter: V3
    let boundRadius: Float

    init(_ tree: SurfaceTree) {
        let positions = tree.positions
        let triangles = tree.triangles
        let triCount = triangles.count
        guard triCount > 0, !positions.isEmpty else {
            faceNormals = []
            edgeNormals = []
            vertexNormals = []
            hasBoundary = false
            boundCenter = .zero
            boundRadius = 0
            return
        }

        // Assign each distinct position a welded index in ascending vertex order.
        var weldMap: [PositionKey: Int32] = [:]
        weldMap.reserveCapacity(positions.count)
        var welded = [Int32](repeating: 0, count: positions.count)
        var weldedCount: Int32 = 0
        for v in 0..<positions.count {
            let key = PositionKey(positions[v])
            if let existing = weldMap[key] {
                welded[v] = existing
            } else {
                weldMap[key] = weldedCount
                welded[v] = weldedCount
                weldedCount += 1
            }
        }

        var faces = [V3](repeating: .zero, count: triCount)
        var vertexSum = [D3](repeating: .zero, count: Int(weldedCount))
        var edgeSum: [EdgeKey: D3] = [:]
        var edgeCount: [EdgeKey: Int32] = [:]
        edgeSum.reserveCapacity((triCount * 3) / 2 + 1)
        edgeCount.reserveCapacity((triCount * 3) / 2 + 1)

        @inline(__always)
        func cornerAngle(_ u: D3, _ v: D3) -> Double {
            let lu = groomLength(u), lv = groomLength(v)
            guard lu > 0, lv > 0 else { return 0 }
            let un = u / lu, vn = v / lv
            let c = groomCross(un, vn)
            return atan2(groomLength(c), groomDot(un, vn))
        }

        // Accumulate in ascending triangle order so results never depend on hash order.
        for t in 0..<triCount {
            let tri = triangles[t]
            let i0 = Int(tri.x), i1 = Int(tri.y), i2 = Int(tri.z)
            let a = D3(positions[i0]), b = D3(positions[i1]), c = D3(positions[i2])
            let ab = b - a, ac = c - a
            let cr = groomCross(ab, ac)
            let area2 = groomLength(cr)
            guard area2 > 0, area2.isFinite else { continue }
            let n = cr / area2
            faces[t] = V3(n)

            let w0 = welded[i0], w1 = welded[i1], w2 = welded[i2]
            let a0 = cornerAngle(ab, ac)
            let a1 = cornerAngle(a - b, c - b)
            let a2 = cornerAngle(a - c, b - c)
            vertexSum[Int(w0)] += n * a0
            vertexSum[Int(w1)] += n * a1
            vertexSum[Int(w2)] += n * a2

            let e0 = EdgeKey(w0, w1), e1 = EdgeKey(w1, w2), e2 = EdgeKey(w2, w0)
            if w0 != w1 { edgeSum[e0, default: .zero] += n; edgeCount[e0, default: 0] &+= 1 }
            if w1 != w2 { edgeSum[e1, default: .zero] += n; edgeCount[e1, default: 0] &+= 1 }
            if w2 != w0 { edgeSum[e2, default: .zero] += n; edgeCount[e2, default: 0] &+= 1 }
        }

        @inline(__always)
        func unit(_ v: D3) -> V3 {
            let l = groomLength(v)
            return l > 0 && l.isFinite ? V3(v / l) : .zero
        }

        var weldedUnit = [V3](repeating: .zero, count: Int(weldedCount))
        for w in 0..<Int(weldedCount) { weldedUnit[w] = unit(vertexSum[w]) }
        var vNormals = [V3](repeating: .zero, count: positions.count)
        for v in 0..<positions.count { vNormals[v] = weldedUnit[Int(welded[v])] }

        var eNormals = [V3](repeating: .zero, count: triCount * 3)
        for t in 0..<triCount {
            let tri = triangles[t]
            let w0 = welded[Int(tri.x)], w1 = welded[Int(tri.y)], w2 = welded[Int(tri.z)]
            if w0 != w1, let s = edgeSum[EdgeKey(w0, w1)] { eNormals[3 * t] = unit(s) }
            if w1 != w2, let s = edgeSum[EdgeKey(w1, w2)] { eNormals[3 * t + 1] = unit(s) }
            if w2 != w0, let s = edgeSum[EdgeKey(w2, w0)] { eNormals[3 * t + 2] = unit(s) }
        }

        var bCenter = V3.zero
        var bRadius: Float = 0
        if let b = tree.bounds {
            let cD = (D3(b.low) + D3(b.high)) * 0.5
            bCenter = V3(cD)
            let cf = D3(bCenter)
            var maxD2: Double = 0
            for p in positions {
                let d = D3(p) - cf
                let d2 = groomDot(d, d)
                if d2 > maxD2 { maxD2 = d2 }
            }
            bRadius = Float(maxD2.squareRoot() * (1 + 1e-5))
        }

        faceNormals = faces
        edgeNormals = eNormals
        vertexNormals = vNormals
        hasBoundary = edgeCount.values.contains(1)
        boundCenter = bCenter
        boundRadius = bRadius
    }

    /// Outward pseudonormal at the closest feature (vertex, edge or face interior)
    /// of `hit`. Barycentric weights are dimensionless, so classification is
    /// invariant to object scale.
    @inline(__always)
    func normal(at hit: SurfaceTree.Hit, tree: SurfaceTree) -> V3 {
        let t = hit.triangle
        guard t >= 0, t < faceNormals.count else { return hit.normal }
        let w = hit.weights
        let eps: Float = 1e-5
        let z0 = w.x <= eps, z1 = w.y <= eps, z2 = w.z <= eps
        let tri = tree.triangles[t]
        let chosen: V3
        if z1 && z2 {
            chosen = vertexNormals[Int(tri.x)]
        } else if z0 && z2 {
            chosen = vertexNormals[Int(tri.y)]
        } else if z0 && z1 {
            chosen = vertexNormals[Int(tri.z)]
        } else if z2 {
            chosen = edgeNormals[3 * t]
        } else if z0 {
            chosen = edgeNormals[3 * t + 1]
        } else if z1 {
            chosen = edgeNormals[3 * t + 2]
        } else {
            chosen = faceNormals[t]
        }
        if chosen != .zero { return chosen }
        let face = faceNormals[t]
        if face != .zero { return face }
        // Degenerate triangle hit: fall back to any incident valid edge or vertex normal.
        for e in 0..<3 where edgeNormals[3 * t + e] != .zero { return edgeNormals[3 * t + e] }
        if vertexNormals[Int(tri.x)] != .zero { return vertexNormals[Int(tri.x)] }
        if vertexNormals[Int(tri.y)] != .zero { return vertexNormals[Int(tri.y)] }
        if vertexNormals[Int(tri.z)] != .zero { return vertexNormals[Int(tri.z)] }
        return hit.normal
    }

    /// Signed distance to `tree`: negative when `p` is behind the closest feature's pseudonormal.
    func signedDistance(to p: V3, tree: SurfaceTree) -> Float? {
        guard let hit = tree.closest(to: p) else { return nil }
        let n = normal(at: hit, tree: tree)
        guard n != .zero else { return nil }
        return dot(p - hit.position, n) < 0 ? -hit.distance : hit.distance
    }
}
