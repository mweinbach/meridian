import Foundation

/// Distances from a particle to every collider kind, in closed form. A
/// particle is a point with a thickness, so no pair needs an iterative
/// solver: a box, a ball, a capsule and a cylinder have exact distances,
/// and a hull is the largest of its face distances, which is exact inside
/// it and never more than the true distance outside.
extension RigidBody {
    /// How far a world point is outside this body's surface, negative
    /// inside, and the way out. A triangle mesh has no inside; see `meshTouch`.
    func surface(at point: D3) -> (distance: Double, normal: D3) {
        let l = basis.inverse(point - position)
        let d: Double, n: D3
        switch shape?.form {
        case nil:
            if radius > 0 {
                let length = l.norm
                return (length - radius, length > 1e-12 ? (point - position) / length : D3(0, 1, 0))
            }
            (d, n) = Self.box(l, half)
        case .capsule(let axis, let h, let r):
            var core = D3.zero
            core[axis] = min(h, max(-h, l[axis]))
            let v = l - core, length = v.norm
            var out = D3.zero
            out[(axis + 1) % 3] = 1
            (d, n) = (length - r, length > 1e-12 ? v / length : out)
        case .cylinder(let axis, let h, let r):
            var radial = l
            radial[axis] = 0
            let rho = radial.norm, side = rho - r, cap = abs(l[axis]) - h
            var along = D3.zero
            along[axis] = l[axis] < 0 ? -1 : 1
            var out = D3.zero
            out[(axis + 1) % 3] = 1
            let outward = rho > 1e-12 ? radial / rho : out
            if side > 0 && cap > 0 {
                let length = (side * side + cap * cap).squareRoot()
                (d, n) = (length, (outward * side + along * cap) / length)
            } else if side > cap { (d, n) = (side, outward) } else { (d, n) = (cap, along) }
        case .hull(let hull): (d, n) = Self.hull(l, hull)
        case .compound(let hulls):
            var best = (Double.infinity, D3(0, 1, 0))
            for hull in hulls {
                let found = Self.hull(l, hull)
                if found.0 < best.0 { best = found }
            }
            (d, n) = best
        case .mesh: return (.infinity, D3(0, 1, 0))
        }
        return (d, basis.rotate(n))
    }

    private static func box(_ l: D3, _ half: D3) -> (Double, D3) {
        let q = l.absolute - half
        if q.max() > 0 {
            let m = pointwiseMax(q, .zero), length = m.norm
            return (length, D3(l.x < 0 ? -m.x : m.x, l.y < 0 ? -m.y : m.y, l.z < 0 ? -m.z : m.z) / length)
        }
        // Inside, the nearest face is the way out.
        let axis = q.x >= q.y && q.x >= q.z ? 0 : (q.y >= q.z ? 1 : 2)
        var n = D3.zero
        n[axis] = l[axis] < 0 ? -1 : 1
        return (q[axis], n)
    }

    private static func hull(_ l: D3, _ hull: ConvexHull) -> (Double, D3) {
        var best = -Double.infinity, normal = D3(0, 1, 0)
        for face in hull.faces {
            let d = (face.normal * l).sum() - face.offset
            if d > best { best = d; normal = face.normal }
        }
        return (best, normal)
    }

    /// Where a point going from `a` to `b` first comes within `skin` of the
    /// surface, by stepping the distance it has left: the fraction of the
    /// way, and the way out there. A point that starts within the skin has
    /// touched already; one that starts inside the solid, or never arrives,
    /// gives nil.
    func firstTouch(from a: D3, to b: D3, skin: Double) -> (fraction: Double, normal: D3)? {
        let travel = b - a, length = travel.norm
        guard length > 0 else { return nil }
        var t = 0.0
        for _ in 0..<16 {
            let found = surface(at: a + travel * t), gap = found.distance - skin
            if gap <= 1e-7 { return found.distance > 0 ? (t, found.normal) : nil }
            t += gap / length
            if t >= 1 { return nil }
        }
        return (t, surface(at: a + travel * t).normal)
    }

    /// A particle against a triangle surface, in world space. A particle
    /// that crossed a face since `from` is put back on the side it came
    /// from; one that is merely close is held a `skin` away. A one-sided
    /// mesh is only met from its front, as a rigid body meets it.
    func meshTouch(_ surface: TriangleMesh, from: D3, to: D3, skin: Double) -> (point: D3, normal: D3)? {
        let a = basis.inverse(from - position), b = basis.inverse(to - position), travel = b - a
        var first = 2.0, crossed: (D3, D3)?
        if (travel * travel).sum() > 0 {
            surface.tree.along(a, travel, margin: D3(repeating: 1e-9), { t in
                let (p, q, r) = surface.triangle(t)
                let n = surface.normals[t], approach = (travel * n).sum()
                guard approach < 0 || (surface.twoSided && approach > 0) else { return }
                let e1 = q - p, e2 = r - p, h = travel.crossed(with: e2), det = (e1 * h).sum()
                guard det != 0 else { return }
                let s = a - p, u = (s * h).sum() / det, c = s.crossed(with: e1), w = (travel * c).sum() / det
                guard u >= -1e-9, w >= -1e-9, u + w <= 1 + 1e-9 else { return }
                let time = (e2 * c).sum() / det
                guard time >= 0, time <= 1, time < first else { return }
                first = time
                crossed = (p, approach < 0 ? n : -n)
            }, limit: { min(1, first) })
        }
        if let (corner, side) = crossed {
            // Slide along the face it struck, a skin away on the near side.
            let target = b + side * (skin - ((b - corner) * side).sum())
            return (position + basis.rotate(target), basis.rotate(side))
        }
        var nearest = skin, found: (D3, D3)?
        surface.tree.overlapping(b - D3(repeating: skin), b + D3(repeating: skin)) { t in
            let (p, q, r) = surface.triangle(t)
            let on = Self.closest(b, p, q, r), offset = b - on, distance = offset.norm
            let n = surface.normals[t], front = (offset * n).sum() >= 0
            guard distance < nearest, front || surface.twoSided else { return }
            nearest = distance
            // Over the face the way out is its normal; past an edge it is the way to the point.
            let out = distance > 1e-9 ? offset / distance : (front ? n : -n)
            found = (on + out * skin, out)
        }
        return found.map { (position + basis.rotate($0.0), basis.rotate($0.1)) }
    }

    /// Nearest point of a triangle to a point, by its Voronoi regions.
    static func closest(_ p: D3, _ a: D3, _ b: D3, _ c: D3) -> D3 {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = (ab * ap).sum(), d2 = (ac * ap).sum()
        if d1 <= 0 && d2 <= 0 { return a }
        let bp = p - b, d3 = (ab * bp).sum(), d4 = (ac * bp).sum()
        if d3 >= 0 && d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
        let cp = p - c, d5 = (ab * cp).sum(), d6 = (ac * cp).sum()
        if d6 >= 0 && d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 { return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))) }
        let sum = va + vb + vc
        guard sum != 0 else { return a }
        return a + ab * (vb / sum) + ac * (vc / sum)
    }
}
