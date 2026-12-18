import Foundation

/// Mirror-plane placement and symmetry-preservation helpers shared by
/// `HairGroom.grow` and `GroomSession`.
enum GroomMirror {
    /// A candidate within this share of the Poisson spacing of a mirror plane is
    /// placed directly on the plane as a single self-mirrored guide instead of
    /// spawning a pair (or being rejected). At 0.42, the 1D arrival rate along
    /// the plane matches the 2D random-sequential-addition density in the
    /// one-spacing band around the plane across both `grow` and `add` (mean
    /// ratio 0.996 across 80 seeds, and pairs remain at least 0.84 spacing apart).
    static let snapFraction: Double = 0.42

    /// Sorted axis indices (`0` = x, `1` = y, `2` = z) of a symmetry's mirror planes.
    static func axes(of symmetry: BrushSymmetry) -> [Int] {
        var result: [Int] = []
        if symmetry.mirror.contains("x") { result.append(0) }
        if symmetry.mirror.contains("y") { result.append(1) }
        if symmetry.mirror.contains("z") { result.append(2) }
        return result
    }

    /// Bitmask of mirror axes along which every point of `guide` already lies on `pivot`.
    static func selfMask(for guide: HairGroom.Guide, guideLength: Float, mirrorAxes: [Int], pivot: V3) -> UInt8 {
        guard !mirrorAxes.isEmpty else { return 0 }
        let rootScale = guide.points.first.map { length($0 - pivot) } ?? 0
        let tol = max(guideLength, rootScale) * 1e-5
        var mask: UInt8 = 0
        for axis in mirrorAxes {
            let plane = pivot[axis]
            if guide.points.allSatisfy({ abs($0[axis] - plane) <= tol }) {
                mask |= UInt8(1 << axis)
            }
        }
        return mask
    }

    /// Mirror axes whose plane `point` lies strictly closer to than `threshold`.
    static func snappedAxes(for point: V3, mirrorAxes: [Int], pivot: V3, threshold: Double) -> [Int] {
        guard threshold > 0 else { return [] }
        var fixed: [Int] = []
        for axis in mirrorAxes {
            if abs(Double(point[axis]) - Double(pivot[axis])) < threshold {
                fixed.append(axis)
            }
        }
        return fixed
    }

    @inline(__always)
    static func zeroAxes(_ v: inout V3, mask: UInt8) {
        if mask & 1 != 0 { v.x = 0 }
        if mask & 2 != 0 { v.y = 0 }
        if mask & 4 != 0 { v.z = 0 }
    }

    @inline(__always)
    static func zeroAxes(_ v: inout D3, mask: UInt8) {
        if mask & 1 != 0 { v.x = 0 }
        if mask & 2 != 0 { v.y = 0 }
        if mask & 4 != 0 { v.z = 0 }
    }

    @inline(__always)
    static func pinAxes(_ p: inout V3, pivot: V3, mask: UInt8) {
        if mask & 1 != 0 { p.x = pivot.x }
        if mask & 2 != 0 { p.y = pivot.y }
        if mask & 4 != 0 { p.z = pivot.z }
    }

    static func mask(for axes: [Int]) -> UInt8 {
        var m: UInt8 = 0
        for a in axes { m |= UInt8(1 << a) }
        return m
    }

    /// Project a vector onto the mirror plane(s) in `axes` and renormalize, returning
    /// nil when the vector is nearly perpendicular to those planes.
    static func symmetrizedNormal(_ n: V3, mask: UInt8) -> V3? {
        var v = n
        zeroAxes(&v, mask: mask)
        let l = length(v)
        return l > 1e-5 ? v / l : nil
    }

    /// Area of the portion of triangle `(a, b, c)` with `p[axis] >= plane`.
    /// Computed in double precision for scale invariance and exact clipping.
    static func clippedHalfArea(_ a: V3, _ b: V3, _ c: V3, axis: Int, plane: Float) -> Double {
        let pa = D3(a), pb = D3(b), pc = D3(c)
        let p0 = Double(plane)
        let da = pa[axis] - p0, db = pb[axis] - p0, dc = pc[axis] - p0
        if da <= 0 && db <= 0 && dc <= 0 {
            if da == 0 && db == 0 && dc == 0 {
                return 0.5 * groomLength(groomCross(pb - pa, pc - pa))
            }
            return 0
        }
        if da >= 0 && db >= 0 && dc >= 0 {
            return 0.5 * groomLength(groomCross(pb - pa, pc - pa))
        }
        let verts = (pa, pb, pc)
        let dists = (da, db, dc)
        var out = (D3.zero, D3.zero, D3.zero, D3.zero)
        var count = 0
        @inline(__always) func push(_ p: D3) {
            switch count {
            case 0: out.0 = p
            case 1: out.1 = p
            case 2: out.2 = p
            default: out.3 = p
            }
            count += 1
        }
        @inline(__always) func edge(_ u: D3, _ du: Double, _ v: D3, _ dv: Double) {
            let inU = du >= 0, inV = dv >= 0
            if inU { push(u) }
            if inU != inV {
                let t = du / (du - dv)
                push(u + (v - u) * t)
            }
        }
        edge(verts.0, dists.0, verts.1, dists.1)
        edge(verts.1, dists.1, verts.2, dists.2)
        edge(verts.2, dists.2, verts.0, dists.0)
        guard count >= 3 else { return 0 }
        @inline(__always) func triArea(_ x: D3, _ y: D3, _ z: D3) -> Double {
            0.5 * groomLength(groomCross(y - x, z - x))
        }
        var total = triArea(out.0, out.1, out.2)
        if count == 4 { total += triArea(out.0, out.2, out.3) }
        return total
    }

    /// Nearest point on `surface` that also lies strictly on every mirror plane
    /// listed in `axes` (through `pivot`), within `searchRadius` of the projected
    /// point. Ties go to the lower triangle index.
    static func snapToPlanes(
        _ point: V3, axes: [Int], pivot: V3, on tree: SurfaceTree,
        searchRadius: Float, referenceNormal: V3? = nil
    ) -> (triangle: Int, weights: V3, position: V3, geoNormal: V3)? {
        guard !axes.isEmpty, searchRadius > 0 else { return nil }
        var q = point
        for a in axes { q[a] = pivot[a] }
        let qD = D3(q)

        if axes.count == 1 {
            let axis = axes[0]
            let plane = Double(pivot[axis])
            let tris = tree.triangles(within: searchRadius, of: q)
            let maxD2 = Double(searchRadius) * Double(searchRadius)
            var bestT = -1
            var bestD2 = Double.infinity
            var bestPos = D3.zero
            var bestW = D3.zero
            var bestN = V3.zero

            for t in tris {
                let tri = tree.triangles[t]
                let aF = tree.positions[Int(tri.x)], bF = tree.positions[Int(tri.y)], cF = tree.positions[Int(tri.z)]
                let cr = cross(bF - aF, cF - aF)
                let crLen = length(cr)
                guard crLen > 0 else { continue }
                let geoN = cr / crLen
                if let ref = referenceNormal, dot(geoN, ref) < -0.2 { continue }

                let a = D3(aF), b = D3(bF), c = D3(cF)
                let da = a[axis] - plane, db = b[axis] - plane, dc = c[axis] - plane
                if (da > 0 && db > 0 && dc > 0) || (da < 0 && db < 0 && dc < 0) { continue }

                if da == 0 && db == 0 && dc == 0 {
                    let (wF, _) = TriangleGrid.closest(q, aF, bF, cF)
                    var pos = a * Double(wF.x) + b * Double(wF.y) + c * Double(wF.z)
                    pos[axis] = plane
                    let d = pos - qD
                    let d2 = groomDot(d, d)
                    if d2 <= maxD2 && (d2 < bestD2 || (d2 == bestD2 && t < bestT)) {
                        bestT = t; bestD2 = d2; bestPos = pos; bestW = D3(wF); bestN = geoN
                    }
                    continue
                }

                // Collect the 1 or 2 intersection points of the triangle edges with the plane.
                var p0 = D3.zero, p1 = D3.zero
                var w0 = D3.zero, w1 = D3.zero
                var hitCount = 0
                @inline(__always) func addHit(_ p: D3, _ w: D3) {
                    if hitCount == 0 { p0 = p; w0 = w; hitCount = 1 }
                    else if hitCount == 1 { p1 = p; w1 = w; hitCount = 2 }
                    else {
                        // A vertex on the plane can be emitted twice; keep the farther endpoint.
                        let d01 = groomDot(p1 - p0, p1 - p0)
                        let d02 = groomDot(p - p0, p - p0)
                        if d02 > d01 { p1 = p; w1 = w }
                    }
                }
                @inline(__always) func checkEdge(_ u: D3, _ du: Double, _ wu: D3, _ v: D3, _ dv: Double, _ wv: D3) {
                    if du == 0 { addHit(u, wu); return }
                    if (du > 0) != (dv > 0) && dv != 0 {
                        let s = du / (du - dv)
                        addHit(u + (v - u) * s, wu + (wv - wu) * s)
                    }
                }
                checkEdge(a, da, D3(1, 0, 0), b, db, D3(0, 1, 0))
                checkEdge(b, db, D3(0, 1, 0), c, dc, D3(0, 0, 1))
                checkEdge(c, dc, D3(0, 0, 1), a, da, D3(1, 0, 0))
                guard hitCount > 0 else { continue }

                var candPos = p0
                var candW = w0
                if hitCount == 2 {
                    let seg = p1 - p0
                    let segLen2 = groomDot(seg, seg)
                    if segLen2 > 0 {
                        let u = min(1, max(0, groomDot(qD - p0, seg) / segLen2))
                        candPos = p0 + seg * u
                        candW = w0 + (w1 - w0) * u
                    }
                }
                candPos[axis] = plane
                let d = candPos - qD
                let d2 = groomDot(d, d)
                if d2 <= maxD2 && (d2 < bestD2 || (d2 == bestD2 && t < bestT)) {
                    bestT = t; bestD2 = d2; bestPos = candPos; bestW = candW; bestN = geoN
                }
            }
            guard bestT >= 0 else { return nil }
            var posF = V3(bestPos)
            posF[axis] = pivot[axis]
            return (bestT, V3(bestW), posF, bestN)
        }

        if axes.count == 2 {
            let free = 3 - axes[0] - axes[1]
            var dirPos = V3.zero; dirPos[free] = 1
            let hPos = tree.raycast(from: q, direction: dirPos, within: searchRadius)
            let hNeg = tree.raycast(from: q, direction: -dirPos, within: searchRadius)
            let chosen: SurfaceTree.Hit?
            switch (hPos, hNeg) {
            case let (a?, b?):
                chosen = (a.distance < b.distance || (a.distance == b.distance && a.triangle <= b.triangle)) ? a : b
            case let (a?, nil): chosen = a
            case let (nil, b?): chosen = b
            case (nil, nil): chosen = nil
            }
            guard let hit = chosen, hit.normal != .zero else { return nil }
            if let ref = referenceNormal, dot(hit.normal, ref) < -0.2 { return nil }
            var pos = hit.position
            pos[axes[0]] = pivot[axes[0]]
            pos[axes[1]] = pivot[axes[1]]
            return (hit.triangle, hit.weights, pos, hit.normal)
        }

        // All three axes fixed: the pivot itself must lie on the surface.
        guard let hit = tree.closest(to: q, within: searchRadius * 1e-3), hit.normal != .zero else { return nil }
        if let ref = referenceNormal, dot(hit.normal, ref) < -0.2 { return nil }
        return (hit.triangle, hit.weights, q, hit.normal)
    }

    /// True when `copy` leaves `axis` fixed (does not move a point already on `pivot[axis]` off it).
    static func copyPreservesAxis(_ copy: BrushSymmetry.Copy, axis: Int, pivot: V3) -> Bool {
        var basis = V3.zero; basis[axis] = 1
        let d = copy.direction(basis)
        return abs(d[axis]) > 1 - 1e-5
    }
}
