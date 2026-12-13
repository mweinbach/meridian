import Foundation

/// One convex shape of a pair, placed relative to the first body's position
/// so that no query subtracts two astronomical coordinates. A shape is an
/// exact core swept by a radius: a sphere is a point, a capsule a segment,
/// and a cylinder its own shape drawn in by a small rim. Boxes, hulls and
/// triangles have no radius.
struct ConvexProxy {
    enum Core {
        case point
        /// Half the segment, in world axes.
        case segment(D3)
        case box(D3)
        case cylinder(axis: Int, half: Double, radius: Double)
        case hull(ConvexHull)
        /// Corners in world axes relative to `origin`, counter-clockwise about the front.
        case triangle(D3, D3, D3)
    }
    var core: Core
    var origin: D3
    var basis: Basis
    var radius = 0.0
    /// Sub-shape bits of every feature this proxy produces.
    var tag: ContactFeature = 0

    /// A whole body, or one hull of a compound. Nil for a triangle mesh.
    init?(_ body: RigidBody, at origin: D3, part: Int = 0) {
        self.origin = origin
        basis = body.basis
        switch body.shape?.form {
        case nil:
            if body.radius > 0 { core = .point; radius = body.radius } else { core = .box(body.half) }
        case .capsule(let axis, let half, let r):
            core = .segment(body.basis[axis] * half)
            radius = r
        case .cylinder(let axis, let half, let r):
            radius = ColliderShape.rim(half, r)
            core = .cylinder(axis: axis, half: half - radius, radius: r - radius)
        case .hull(let hull): core = .hull(hull)
        case .compound(let hulls):
            core = .hull(hulls[part])
            tag = ContactFeature(part) << 56
        case .mesh: return nil
        }
    }

    /// A bare point, as a ray's moving end.
    init(point: D3) {
        core = .point
        origin = point
        basis = Basis(x: D3(1, 0, 0), y: D3(0, 1, 0), z: D3(0, 0, 1))
    }

    init(triangle a: D3, _ b: D3, _ c: D3, index: Int) {
        core = .triangle(a, b, c)
        origin = .zero
        basis = Basis(x: D3(1, 0, 0), y: D3(0, 1, 0), z: D3(0, 0, 1))
        tag = ContactFeature(index & 0xff_ffff) << 32
    }

    /// Farthest point of the core along a world direction of any length.
    func support(_ d: D3) -> D3 {
        switch core {
        case .point: return origin
        case .segment(let h): return (d * h).sum() >= 0 ? origin + h : origin - h
        case .box(let half):
            let l = basis.inverse(d)
            return origin + basis.rotate(D3(l.x < 0 ? -half.x : half.x, l.y < 0 ? -half.y : half.y, l.z < 0 ? -half.z : half.z))
        case .cylinder(let axis, let half, let r):
            var l = basis.inverse(d)
            let along = l[axis] < 0 ? -half : half
            l[axis] = 0
            let length = l.norm
            var p = length > 0 ? l * (r / length) : .zero
            p[axis] = along
            return origin + basis.rotate(p)
        case .hull(let hull): return origin + basis.rotate(hull.support(basis.inverse(d)))
        case .triangle(let a, let b, let c):
            let x = (a * d).sum(), y = (b * d).sum(), z = (c * d).sum()
            return x >= y && x >= z ? a : (y >= z ? b : c)
        }
    }
}

struct GJKVertex {
    var w, a, b: D3
}

/// Up to four support points of the Minkowski difference and the weights of
/// the point of their hull nearest the origin.
struct GJKSimplex {
    var p = (GJKVertex(w: .zero, a: .zero, b: .zero), GJKVertex(w: .zero, a: .zero, b: .zero),
             GJKVertex(w: .zero, a: .zero, b: .zero), GJKVertex(w: .zero, a: .zero, b: .zero))
    var weight = (1.0, 0.0, 0.0, 0.0)
    var count = 0

    subscript(i: Int) -> GJKVertex {
        get { i == 0 ? p.0 : (i == 1 ? p.1 : (i == 2 ? p.2 : p.3)) }
        set { if i == 0 { p.0 = newValue } else if i == 1 { p.1 = newValue } else if i == 2 { p.2 = newValue } else { p.3 = newValue } }
    }

    mutating func keep(_ a: Int, _ x: Double) {
        p.0 = self[a]
        weight = (x, 0, 0, 0)
        count = 1
    }

    mutating func keep(_ a: Int, _ b: Int, _ x: Double, _ y: Double) {
        (p.0, p.1) = (self[a], self[b])
        weight = (x, y, 0, 0)
        count = 2
    }

    mutating func keep(_ a: Int, _ b: Int, _ c: Int, _ x: Double, _ y: Double, _ z: Double) {
        (p.0, p.1, p.2) = (self[a], self[b], self[c])
        weight = (x, y, z, 0)
        count = 3
    }

    var closest: D3 { p.0.w * weight.0 + p.1.w * weight.1 + p.2.w * weight.2 + p.3.w * weight.3 }
    var onA: D3 { p.0.a * weight.0 + p.1.a * weight.1 + p.2.a * weight.2 + p.3.a * weight.3 }
    var onB: D3 { p.0.b * weight.0 + p.1.b * weight.1 + p.2.b * weight.2 + p.3.b * weight.3 }

    /// Reduce to the face, edge or corner nearest the origin and weight it.
    /// False when the origin is inside a tetrahedron.
    mutating func reduce() -> Bool {
        switch count {
        case 1: weight = (1, 0, 0, 0)
        case 2: segment(0, 1)
        case 3: triangle(0, 1, 2)
        default:
            // The nearest of the faces the origin lies beyond. A flat
            // tetrahedron puts it beyond none by the plane test alone, so a
            // vanishing volume counts as beyond every face.
            var best = Double.infinity, choice = self, outside = false
            for (i, j, k, l) in [(0, 1, 2, 3), (0, 2, 3, 1), (0, 3, 1, 2), (1, 3, 2, 0)] {
                let a = self[i].w, n = (self[j].w - a).crossed(with: self[k].w - a)
                let side = -(a * n).sum(), apex = ((self[l].w - a) * n).sum()
                guard side * apex <= 0 else { continue }
                if side == 0 && apex != 0 { continue }
                outside = true
                var face = self
                face.triangle(i, j, k)
                let v = face.closest, distance = (v * v).sum()
                if distance < best { best = distance; choice = face }
            }
            guard outside else { return false }
            self = choice
        }
        return true
    }

    private mutating func segment(_ i: Int, _ j: Int) {
        let a = self[i].w, ab = self[j].w - a
        let length = (ab * ab).sum(), t = length > 0 ? -(a * ab).sum() / length : 0
        if t <= 0 { keep(i, 1) } else if t >= 1 { keep(j, 1) } else { keep(i, j, 1 - t, t) }
    }

    /// Closest point of a triangle to the origin by its Voronoi regions.
    private mutating func triangle(_ i: Int, _ j: Int, _ k: Int) {
        let a = self[i].w, b = self[j].w, c = self[k].w
        let ab = b - a, ac = c - a
        let d1 = -(ab * a).sum(), d2 = -(ac * a).sum()
        if d1 <= 0 && d2 <= 0 { return keep(i, 1) }
        let d3 = -(ab * b).sum(), d4 = -(ac * b).sum()
        if d3 >= 0 && d4 <= d3 { return keep(j, 1) }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 {
            let t = d1 / (d1 - d3)
            return keep(i, j, 1 - t, t)
        }
        let d5 = -(ab * c).sum(), d6 = -(ac * c).sum()
        if d6 >= 0 && d5 <= d6 { return keep(k, 1) }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 {
            let t = d2 / (d2 - d6)
            return keep(i, k, 1 - t, t)
        }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 {
            let t = (d4 - d3) / ((d4 - d3) + (d5 - d6))
            return keep(j, k, 1 - t, t)
        }
        let sum = va + vb + vc
        guard sum != 0 else { return segment(i, j) }
        keep(i, j, k, va / sum, vb / sum, vc / sum)
    }
}

/// How two convex cores stand to one another.
enum ConvexSeparation {
    /// Closest points of the cores, and the unit direction from B to A.
    case apart(distance: Double, normal: D3, onA: D3, onB: D3)
    case overlapping(GJKSimplex)
}

/// GJK for distance and the expanding polytope algorithm for depth, on any
/// pair of support functions. Chosen over separating axes because one routine
/// then serves every pair of shapes, curved ones included, at a cost that
/// does not grow with the square of a hull's edge count. Everything is
/// arithmetic and square roots in doubles, so results repeat exactly.
struct ConvexSolver {
    private var vertices = [GJKVertex]()
    private var corners = [(Int32, Int32, Int32)]()
    private var normals = [D3]()
    private var offsets = [Double]()
    private var alive = [Bool]()
    private var horizon = [(Int32, Int32)]()

    private func vertex(_ a: ConvexProxy, _ b: ConvexProxy, _ d: D3) -> GJKVertex {
        let p = a.support(d), q = b.support(-d)
        return GJKVertex(w: p - q, a: p, b: q)
    }

    /// `scale` is the size of the pair in metres; tolerances follow it.
    func separation(_ a: ConvexProxy, _ b: ConvexProxy, scale: Double) -> ConvexSeparation {
        var simplex = GJKSimplex()
        var v = a.origin - b.origin
        if (v * v).sum() < 1e-24 * scale * scale { v = D3(1, 0, 0) }
        simplex[0] = vertex(a, b, -v)
        simplex.count = 1
        v = simplex.p.0.w
        var vv = (v * v).sum()
        let touching = 1e-22 * scale * scale
        for _ in 0..<64 {
            if vv <= touching { return .overlapping(simplex) }
            let w = vertex(a, b, -v)
            // No support point is nearer the origin along v than v itself.
            if vv - (v * w.w).sum() <= max(1e-10 * vv, 1e-15 * scale * scale) { break }
            var repeated = false
            for i in 0..<simplex.count where simplex[i].w == w.w { repeated = true }
            if repeated { break }
            var next = simplex
            next[next.count] = w
            next.count += 1
            guard next.reduce() else { return .overlapping(next) }
            let closest = next.closest, distance = (closest * closest).sum()
            // Rounding has stalled; the simplex in hand is the answer.
            if distance >= vv { break }
            simplex = next
            v = closest
            vv = distance
        }
        if vv <= touching { return .overlapping(simplex) }
        let distance = vv.squareRoot()
        return .apart(distance: distance, normal: v / distance, onA: simplex.onA, onB: simplex.onB)
    }

    /// Depth of overlap of two cores and the direction from B to A that
    /// undoes it soonest. Nil when the difference of the shapes is flat, as
    /// for a segment lying in the plane of a triangle. A negative depth means
    /// the cores only touch.
    mutating func penetration(_ a: ConvexProxy, _ b: ConvexProxy, from simplex: GJKSimplex, scale: Double)
        -> (depth: Double, normal: D3, onA: D3, onB: D3)? {
        let limit = 1e-9 * scale
        vertices.removeAll(keepingCapacity: true)
        for i in 0..<simplex.count where !vertices.contains(where: { $0.w == simplex[i].w }) { vertices.append(simplex[i]) }
        // Grow a point, a segment or a triangle into a tetrahedron.
        let axes = [D3(1, 0, 0), D3(0, 1, 0), D3(0, 0, 1)]
        while vertices.count < 4 {
            var candidates = [D3]()
            let o = vertices[0].w
            switch vertices.count {
            case 1: for axis in axes { candidates += [axis, -axis] }
            case 2:
                let line = vertices[1].w - o
                for axis in axes {
                    let d = line.crossed(with: axis)
                    if (d * d).sum() > 1e-12 * (line * line).sum() { candidates += [d, -d] }
                }
            default:
                let n = (vertices[1].w - o).crossed(with: vertices[2].w - o)
                candidates = [n, -n]
            }
            var found = false
            for d in candidates {
                let w = vertex(a, b, d), r = w.w - o
                let independent: Bool
                switch vertices.count {
                case 1: independent = (r * r).sum() > limit * limit
                case 2:
                    let line = vertices[1].w - o
                    independent = r.crossed(with: line).norm > limit * line.norm
                default:
                    let n = (vertices[1].w - o).crossed(with: vertices[2].w - o)
                    independent = abs((r * n).sum()) > limit * n.norm
                }
                if independent { vertices.append(w); found = true; break }
            }
            if !found { return nil }
        }
        corners.removeAll(keepingCapacity: true)
        normals.removeAll(keepingCapacity: true)
        offsets.removeAll(keepingCapacity: true)
        alive.removeAll(keepingCapacity: true)
        let inside = (vertices[0].w + vertices[1].w + vertices[2].w + vertices[3].w) * 0.25
        for (i, j, k) in [(0, 1, 2), (0, 3, 1), (1, 3, 2), (2, 3, 0)] as [(Int32, Int32, Int32)] {
            guard face(i, j, k) else { return nil }
            if (normals[normals.count - 1] * inside).sum() > offsets[offsets.count - 1] {
                corners.removeLast(); normals.removeLast(); offsets.removeLast(); alive.removeLast()
                guard face(i, k, j) else { return nil }
            }
        }
        var best = 0
        for _ in 0..<64 {
            best = -1
            for f in corners.indices where alive[f] && (best < 0 || offsets[f] < offsets[best]) { best = f }
            let n = normals[best], w = vertex(a, b, n)
            if (w.w * n).sum() - offsets[best] <= limit || vertices.contains(where: { $0.w == w.w }) || corners.count > 240 { break }
            // Remove what the new point sees and close the hole from its rim.
            horizon.removeAll(keepingCapacity: true)
            for f in corners.indices where alive[f] && (normals[f] * w.w).sum() - offsets[f] > 0 {
                alive[f] = false
                let c = corners[f]
                for edge in [(c.0, c.1), (c.1, c.2), (c.2, c.0)] {
                    if let twin = horizon.firstIndex(where: { $0.0 == edge.1 && $0.1 == edge.0 }) { horizon.remove(at: twin) }
                    else { horizon.append(edge) }
                }
            }
            let index = Int32(vertices.count)
            vertices.append(w)
            var sound = !horizon.isEmpty
            for edge in horizon where !face(edge.0, edge.1, index) { sound = false }
            if !sound {
                // A sliver cannot be expanded. The last sound face stands.
                alive[best] = true
                break
            }
        }
        if !alive[best] {
            for f in corners.indices where alive[f] && (!alive[best] || offsets[f] < offsets[best]) { best = f }
        }
        let c = corners[best]
        var simplex = GJKSimplex()
        simplex[0] = vertices[Int(c.0)]
        simplex[1] = vertices[Int(c.1)]
        simplex[2] = vertices[Int(c.2)]
        simplex.count = 3
        _ = simplex.reduce()
        return (offsets[best], -normals[best], simplex.onA, simplex.onB)
    }

    private mutating func face(_ i: Int32, _ j: Int32, _ k: Int32) -> Bool {
        let a = vertices[Int(i)].w
        var n = (vertices[Int(j)].w - a).crossed(with: vertices[Int(k)].w - a)
        let length = n.norm
        guard length > 1e-300 else { return false }
        n /= length
        corners.append((i, j, k))
        normals.append(n)
        offsets.append((n * a).sum())
        alive.append(true)
        return true
    }
}
