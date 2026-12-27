import Foundation

extension DeformableSolver {
    typealias ContactElement = (a: D3, b: D3, c: D3)

    /// Signed distance to a convex solid is convex along a line. Bisect
    /// its directional derivative, including the end minima. Compound
    /// hulls have separate minima and must be tested independently.
    static func linkHit(_ collider: DeformableCollider, h: Double, skin: Double,
                        from a0: D3, _ b0: D3, to a: D3, _ b: D3, work: inout DeformableContactWork) -> FaceHit? {
        let body = collider.body
        let trajectory = DeformableRigidSweep(collider, h: h, start: (a0, b0, b0), end: (a, b, b))
        guard work.allow(1) > 0 else { return nil }
        return trajectory.hit(skin: skin, convex: false, work: &work) { segment in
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
                         start: ContactElement, end: ContactElement, rope: Bool, into hits: inout [FaceHit],
                         work: inout DeformableContactWork) {
        guard work.remaining > 0 else {
            work.exhaustedSearches += 1
            return
        }
        let body = collider.body
        let trajectory = DeformableRigidSweep(collider, h: h, start: start, end: end)
        let old = trajectory.pose(0)
        var low = D3(repeating: Double.infinity), high = -low
        var radius = 0.0
        for p in [old.a, old.b, old.c, end.a, end.b, end.c] {
            let local = body.basis.inverse(p - body.position)
            if trajectory.angle > 0 { radius = max(radius, local.norm) }
            low = pointwiseMin(low, local)
            high = pointwiseMax(high, local)
        }
        // A chord can miss even the bounding box of an intermediate pose.
        let pad = D3(repeating: skin + radius * min(2, 0.5 * trajectory.angle))
        var candidates = [Int]()
        let capacity = min(4096, work.remaining)
        var visits = 0
        mesh.tree.overlapping(low - pad, high + pad) {
            visits += 1
            if candidates.count < capacity { candidates.append($0) }
        }
        candidates.sort()
        // The same supporting plane often has two triangles. Keep its
        // strongest constraint; a corner can still contribute both normals.
        let first = hits.count
        // Bound manifold work on a large coarse face touching many small
        // scenery triangles. An overfull patch retains the deepest eight.
        work.candidates += visits
        let limit = work.allow(candidates.count)
        if visits > limit { work.exhaustedSearches += 1 }
        for ti in candidates.prefix(limit) {
            let (p, q, r) = mesh.triangle(ti)
            let a = body.position + body.basis.rotate(p)
            let b = body.position + body.basis.rotate(q)
            let c = body.position + body.basis.rotate(r)
            let n = body.basis.rotate(mesh.normals[ti])
            var best: FaceHit?
            let edges = rope ? [(a, b)] : [(a, b), (b, c), (c, a)]
            for (s, t) in edges {
                let found = trajectory.hit(skin: skin, convex: false, work: &work) { pose in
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
