import Foundation

extension DeformableSolver {
    typealias ContactElement = (a: D3, b: D3, c: D3)

    /// Work in the collider's end frame. The chord between local endpoints
    /// includes the collider's translation and the rotation of its surface.
    static func carried(_ p: D3, by collider: DeformableCollider, h: Double) -> D3 {
        if collider.angular == .zero { return p + collider.linear * h }
        let center = collider.body.position
        let offset = p - center + collider.linear * h
        return center + Quaternion(rotationVector: collider.angular * h).rotate(offset)
    }

    /// Advance by at most the distance to the closest feature divided by
    /// the speed of the fastest corner. No fixed samples along a long link
    /// or across a fast substep. The projection uses the incoming normal.
    private static func sweep(_ start: ContactElement, _ end: ContactElement, skin: Double,
                              closest: (ContactElement) -> (D3, Double, D3)) -> FaceHit? {
        let da = end.a - start.a, db = end.b - start.b, dc = end.c - start.c
        let speed = max(da.norm, max(db.norm, dc.norm))
        var time = 0.0
        for _ in 0..<24 {
            let pose = (start.a + da * time, start.b + db * time, start.c + dc * time)
            let (bary, gap, normal) = closest(pose)
            if gap <= skin + 1e-8 {
                let on = end.a * bary.x + end.b * bary.y + end.c * bary.z
                let travel = da * bary.x + db * bary.y + dc * bary.z
                let depth = skin - gap - (1 - time) * (travel * normal).sum()
                guard depth > 1e-7 else { return nil }
                return FaceHit(u: bary.x, v: bary.y, w: bary.z, normal: normal, depth: depth,
                               onTriangle: on, crossed: time > 0, part: 0, feature: 0)
            }
            guard speed > 1e-12 else { return nil }
            time += (gap - skin) / speed
            if time > 1 { return nil }
        }
        return nil
    }

    /// Signed distance to a convex solid is convex along a line. Bisect
    /// its directional derivative, including the end minima. Compound
    /// hulls have separate minima and must be tested independently.
    static func linkHit(_ collider: DeformableCollider, h: Double, skin: Double,
                        from a0: D3, _ b0: D3, to a: D3, _ b: D3) -> FaceHit? {
        let body = collider.body
        let start = carried(a0, by: collider, h: h), finish = carried(b0, by: collider, h: h)
        return sweep((start, finish, finish), (a, b, b), skin: skin) { segment in
            let axis = segment.b - segment.a
            func minimum(_ distance: (D3) -> (Double, D3)) -> (D3, Double, D3) {
                var lo = 0.0, hi = 1.0
                for _ in 0..<26 {
                    let t = (lo + hi) * 0.5
                    let (gap, normal) = distance(segment.a + axis * t)
                    let slope = (axis * normal).sum()
                    if abs(slope) < 1e-12 { return (D3(1 - t, t, 0), gap, normal) }
                    if slope > 0 { hi = t } else { lo = t }
                }
                let t = (lo + hi) * 0.5
                let (gap, normal) = distance(segment.a + axis * t)
                return (D3(1 - t, t, 0), gap, normal)
            }
            if case .compound(let parts)? = body.shape?.form {
                var best = (D3.zero, Double.infinity, D3.zero)
                for hull in parts {
                    let hit = minimum { p in
                        let local = body.basis.inverse(p - body.position)
                        let (gap, normal) = RigidBody.hull(local, hull)
                        return (gap, body.basis.rotate(normal))
                    }
                    if hit.1 < best.1 { best = hit }
                }
                return best
            }
            return minimum { body.surface(at: $0) }
        }
    }

    /// Query the scenery BVH in mesh axes using the swept element box. Test
    /// rigid edges against the moving face: this includes rigid vertex / face
    /// and edge / edge events. Particle CCD already covers the reverse case.
    static func meshHits(_ mesh: TriangleMesh, collider: DeformableCollider, h: Double, skin: Double,
                         start: ContactElement, end: ContactElement, rope: Bool, into hits: inout [FaceHit]) {
        let body = collider.body
        let old = (a: carried(start.a, by: collider, h: h), b: carried(start.b, by: collider, h: h),
                   c: carried(start.c, by: collider, h: h))
        var low = D3(repeating: Double.infinity), high = -low
        for p in [old.a, old.b, old.c, end.a, end.b, end.c] {
            let local = body.basis.inverse(p - body.position)
            low = pointwiseMin(low, local)
            high = pointwiseMax(high, local)
        }
        let pad = D3(repeating: skin)
        var candidates = [Int]()
        mesh.tree.overlapping(low - pad, high + pad) { candidates.append($0) }
        candidates.sort()
        // The same supporting plane often has two triangles. Keep its
        // strongest constraint; a corner can still contribute both normals.
        let first = hits.count
        // Bound manifold work on a large coarse face touching many small
        // scenery triangles. An overfull patch retains the deepest eight.
        for ti in candidates {
            let (p, q, r) = mesh.triangle(ti)
            let a = body.position + body.basis.rotate(p)
            let b = body.position + body.basis.rotate(q)
            let c = body.position + body.basis.rotate(r)
            let n = body.basis.rotate(mesh.normals[ti])
            var best: FaceHit?
            let edges = rope ? [(a, b)] : [(a, b), (b, c), (c, a)]
            for (s, t) in edges {
                let found = sweep(old, end, skin: skin) { pose in
                    let bary: D3, offset: D3
                    if rope {
                        let d = pose.b - pose.a, length2 = (d * d).sum()
                        let pair = closestSegmentTriangle(pose.a, pose.b, a, b, c, facing: n)
                        let u = length2 > 1e-18 ? min(1, max(0, ((pair.segPt - pose.a) * d).sum() / length2)) : 0
                        bary = D3(1 - u, u, 0)
                        offset = pair.segPt - pair.triPt
                    } else {
                        let cross = (pose.b - pose.a).crossed(with: pose.c - pose.a)
                        let pair = closestSegmentTriangle(s, t, pose.a, pose.b, pose.c, facing: cross)
                        bary = D3(pair.u, pair.v, pair.w)
                        offset = pair.triPt - pair.segPt
                    }
                    let distance = offset.norm
                    let priorSide = ((old.a * bary.x + old.b * bary.y + old.c * bary.z - a) * n).sum()
                    if !mesh.twoSided && priorSide < -1e-8 { return (bary, .infinity, n) }
                    let outward = priorSide < 0 ? -n : n
                    return (bary, distance, distance > 1e-9 ? offset / distance : outward)
                }
                if let found, found.depth > (best?.depth ?? 0) { best = found }
            }
            guard let best else { continue }
            if let i = (first..<hits.count).first(where: { i in
                let hit = hits[i]
                return (hit.normal * best.normal).sum() > 0.99999 &&
                    (hit.onTriangle - best.onTriangle).norm < skin
            }) {
                if best.depth > hits[i].depth { hits[i] = best }
            } else if hits.count - first < 8 {
                hits.append(best)
            } else if let weakest = (first..<hits.count).min(by: { hits[$0].depth < hits[$1].depth }),
                      best.depth > hits[weakest].depth {
                hits[weakest] = best
            }
        }
    }
}
