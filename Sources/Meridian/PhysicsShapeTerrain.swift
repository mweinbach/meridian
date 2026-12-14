import Foundation

extension RigidBody {
    /// Lowest point of the surface relative to the position. Nil for a
    /// triangle mesh, which never rests on terrain.
    var lowest: D3? {
        var best: D3?
        for part in 0..<partCount {
            guard let proxy = ConvexProxy(self, at: .zero, part: part) else { return nil }
            var p = proxy.support(D3(0, -1, 0))
            p.y -= proxy.radius
            if p.y < best?.y ?? .infinity { best = p }
        }
        return best
    }
}

/// Points of a cylinder's cap, fixed in its frame, that a standing cylinder rests on.
private let capRim: [(Double, Double)] = [
    (1, 0), (0.7071067811865476, 0.7071067811865476), (0, 1), (-0.7071067811865476, 0.7071067811865476),
    (-1, 0), (-0.7071067811865476, -0.7071067811865476), (0, -1), (0.7071067811865476, -0.7071067811865476)]

extension ContactPatch {
    /// Terrain is a height field, so a shape meets it at sample points of
    /// its own underside. Each sample is a fixed feature of the shape, or
    /// the lowest point of a round edge, and keeps its name while it rolls.
    mutating func terrain(_ shape: ColliderShape, _ body: RigidBody, _ ground: TerrainStream) {
        switch shape.form {
        case .capsule(let axis, let half, let radius):
            let h = body.basis[axis] * half
            // The middle first, as a box's face centre comes before its corners.
            for (k, s) in [(2, 0.0), (0, -1.0), (1, 1.0)] as [(ContactFeature, Double)] {
                let n = ground.slope(at: body.position + h * s), arm = h * s - n * radius
                let p = body.position + arm
                let depth = ground.height(x: p.x, z: p.z) - p.y
                if depth >= 0 { hits.append(PhysicsHit(normal: n, arm: arm, depth: depth * n.y, feature: k)) }
            }
        case .cylinder(let axis, let half, let radius):
            let a = body.basis[axis], u = body.basis[(axis + 1) % 3] * radius, v = body.basis[(axis + 2) % 3] * radius
            // The way down within the plane of a cap.
            var down = D3(0, -1, 0) + a * a.y
            let length = down.norm
            if length > 1e-6 { down *= radius / length }
            if length > 1e-6 && abs(a.y) < 0.5 { touch(down, 0x28, body, ground) }
            for cap in 0..<2 {
                let s = cap == 0 ? 1.0 : -1.0, c = a * (s * half), name = ContactFeature(cap) << 4
                if a.y * s < -0.5 {
                    touch(c, name | 9, body, ground)
                    for (k, (x, y)) in capRim.enumerated() { touch(c + u * x + v * y, name | ContactFeature(k), body, ground) }
                }
                if length > 1e-6 { touch(c + down, name | 8, body, ground) }
            }
        case .hull(let hull): underside(hull, 0, center: true, body, ground)
        case .compound(let hulls):
            for (part, hull) in hulls.enumerated() { underside(hull, part, center: false, body, ground) }
        case .mesh: return
        }
        guard hits.count > 10 else { return }
        // A many-sided face lays down more points than can carry anything.
        // Keep those farthest out in eight fixed compass directions.
        var keep = [Int]()
        let diagonal = 0.7071067811865476
        for (x, z) in [(1, 0), (diagonal, diagonal), (0, 1), (-diagonal, diagonal),
                       (-1, 0), (-diagonal, -diagonal), (0, -1), (diagonal, -diagonal)] {
            var best = 0, reach = -Double.infinity
            for (i, hit) in hits.enumerated() where hit.feature & 0x100 == 0 {
                let d = hit.arm.x * x + hit.arm.z * z
                if d > reach { reach = d; best = i }
            }
            if !keep.contains(best) { keep.append(best) }
        }
        for (i, hit) in hits.enumerated() where hit.feature & 0x100 != 0 && !keep.contains(i) { keep.append(i) }
        let chosen = keep.sorted().map { hits[$0] }
        hits.removeAll(keepingCapacity: true)
        hits.append(contentsOf: chosen)
    }

    private mutating func touch(_ arm: D3, _ feature: ContactFeature, _ body: RigidBody, _ ground: TerrainStream) {
        let p = body.position + arm
        let depth = ground.height(x: p.x, z: p.z) - p.y
        guard depth >= 0 else { return }
        let n = ground.slope(at: p)
        hits.append(PhysicsHit(normal: n, arm: arm, depth: depth * n.y, feature: feature))
    }

    /// Vertices of the faces that look down. Ground can only reach a convex
    /// shape from below, so no other vertex touches first.
    private mutating func underside(_ hull: ConvexHull, _ part: Int, center: Bool, _ body: RigidBody, _ ground: TerrainStream) {
        let tag = ContactFeature(part) << 56
        var seen: UInt64 = 0
        let down = body.basis.inverse(D3(0, -1, 0))
        if center {
            let index = hull.face(toward: down), face = hull.faces[index]
            if (face.normal * down).sum() > 0.5 {
                var middle = D3.zero
                for k in face.first..<(face.first + face.count) { middle += hull.vertices[Int(hull.loops[k])] }
                touch(body.basis.rotate(middle / Double(face.count)), tag | 0x100 | ContactFeature(index), body, ground)
            }
        }
        for face in hull.faces where (face.normal * down).sum() > 0 {
            for k in face.first..<(face.first + face.count) {
                let v = Int(hull.loops[k])
                if seen & 1 << UInt64(v & 63) != 0 { continue }
                seen |= 1 << UInt64(v & 63)
                touch(body.basis.rotate(hull.vertices[v]), tag | ContactFeature(v), body, ground)
            }
        }
    }
}
