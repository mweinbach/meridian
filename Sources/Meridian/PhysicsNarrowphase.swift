import Foundation

extension RigidBody {
    /// The radius a body rolls on: a ball's, or that of a capsule or a
    /// cylinder about its axis. Zero for a body that has only flat sides.
    var rollingRadius: Double {
        switch shape?.form {
        case .capsule(_, _, let radius), .cylinder(_, _, let radius): return radius
        default: return radius
        }
    }

    var mesh: TriangleMesh? {
        if case .mesh(let surface) = shape?.form { return surface }
        return nil
    }

    /// Convex pieces to test one by one: the hulls of a decomposition, else one.
    var partCount: Int {
        if case .compound(let hulls) = shape?.form { return hulls.count }
        return 1
    }

    /// Box about one convex piece in body axes, as a centre and half extents.
    func partBounds(_ part: Int) -> (center: D3, half: D3) {
        if case .compound(let hulls) = shape?.form {
            return ((hulls[part].low + hulls[part].high) * 0.5, (hulls[part].high - hulls[part].low) * 0.5)
        }
        return (.zero, radius > 0 ? D3(repeating: radius) : half)
    }

    /// Smallest dimension that matters to tolerances. A mesh has none of its own.
    var thickness: Double { shape?.wallHalfWidth ?? half.min() }
}

/// Sizes that scale the tolerances of one pair.
struct PairScale {
    let feature, margin, skin, size: Double

    init(_ a: RigidBody, _ b: RigidBody) {
        let moving = a.mesh != nil ? b : a, other = b.mesh != nil || a.mesh != nil ? moving : b
        feature = min(moving.thickness, other.thickness)
        // The same hovering allowance as between boxes.
        margin = min(0.001, 0.005 * feature)
        skin = min(1e-6, feature * 1e-5)
        size = moving.half.norm + other.half.norm
    }
}

extension ContactPatch {
    /// Any pair with a shape other than a box or a sphere. Everything is
    /// computed relative to A, as for boxes. With `paired`, a cached awake
    /// dynamic-dynamic non-mesh pair retains up to `min(persistenceSkin, 0.5 * margin)`
    /// separation skin so a transient position-pass shift does not drop its
    /// warm-start load.
    mutating func general(_ a: RigidBody, _ b: RigidBody, paired: Bool = false) {
        let delta = a.position - b.position
        let scale = PairScale(a, b)
        if let surface = b.mesh {
            guard a.mesh == nil else { return }
            mesh(surface, of: b, at: -delta, against: a, scale)
        } else if let surface = a.mesh {
            let first = hits.count
            mesh(surface, of: a, at: delta, against: b, scale)
            for i in first..<hits.count {
                let hit = hits[i]
                hits[i] = PhysicsHit(normal: -hit.normal, arm: hit.arm - delta, depth: hit.depth,
                                     meanSupport: hit.meanSupport, feature: hit.feature)
            }
        } else {
            let single = a.partCount == 1 && b.partCount == 1
            let skin = paired ? max(scale.skin, min(Self.persistenceSkin, scale.margin * 0.5)) : scale.skin
            for i in 0..<a.partCount {
                let one = a.partBounds(i)
                for j in 0..<b.partCount {
                    if !single {
                        // Most pieces of two compounds are nowhere near one another.
                        let two = b.partBounds(j)
                        let gap = a.basis.rotate(one.center) - (b.basis.rotate(two.center) - delta)
                        let reach = one.half.norm + two.half.norm + skin
                        if (gap * gap).sum() > reach * reach { continue }
                    }
                    guard let x = ConvexProxy(a, at: .zero, part: i), var y = ConvexProxy(b, at: -delta, part: j) else { continue }
                    y.tag >>= 8
                    convex.collide(x, y, scale: scale.size, margin: scale.margin, skin: skin, mean: single, into: &hits)
                }
            }
            if !single { reduce(scale, mean: false) }
        }
    }

    /// Contacts of a convex body with the triangles under it, relative to
    /// the body. `offset` is the mesh's position seen from the body.
    private mutating func mesh(_ surface: TriangleMesh, of m: RigidBody, at offset: D3, against c: RigidBody, _ scale: PairScale) {
        let first = hits.count
        for part in 0..<c.partCount {
            guard let proxy = ConvexProxy(c, at: .zero, part: part) else { continue }
            let bounds = c.partBounds(part)
            // The piece's box in the mesh's own axes.
            let center = m.basis.inverse(c.basis.rotate(bounds.center) - offset)
            var reach = D3(repeating: scale.skin + scale.margin)
            for i in 0..<3 {
                for j in 0..<3 { reach[i] += abs((m.basis[i] * c.basis[j]).sum()) * bounds.half[j] }
            }
            candidates.removeAll(keepingCapacity: true)
            surface.tree.overlapping(center - reach, center + reach) { candidates.append(Int32($0)) }
            for t in candidates { triangle(Int(t), of: surface, m, offset, proxy, scale) }
        }
        if hits.count - first > 1 { reduce(scale, mean: true, from: first) }
    }

    private mutating func triangle(_ t: Int, of surface: TriangleMesh, _ m: RigidBody, _ offset: D3,
                                   _ proxy: ConvexProxy, _ scale: PairScale) {
        guard let seen = MeshFace(t, of: surface, basis: m.basis, offset: offset) else { return }
        let normal = seen.normal
        // Deepest point of the body below the face's plane.
        let lowest = proxy.support(-normal)
        let sunk = ((seen.v.0 - lowest) * normal).sum() + proxy.radius
        if sunk < -scale.skin { return }
        let face = ConvexProxy(triangle: seen.v.0, seen.v.1, seen.v.2, index: t)
        // Where the nearest point is an edge nothing can reach, the face's
        // own plane stands in, and only what truly lies over the triangle
        // counts. The neighbour the body is over reports the rest.
        var n = normal, depth = sunk, onA = lowest, real = false
        switch convex.solver.separation(proxy, face, scale: scale.size) {
        case .apart(let distance, let axis, let a, let b):
            if proxy.radius - distance < -scale.skin { return }
            if seen.strikes(b, along: axis, claiming: claims ? surface : nil, basis: m.basis) { (n, depth, onA, real) = (axis, proxy.radius - distance, a, true) }
        case .overlapping(let simplex):
            // A flat difference has no depth of its own; the plane stands.
            if let p = convex.solver.penetration(proxy, face, from: simplex, scale: scale.size) {
                if seen.strikes(p.onB, along: p.normal, claiming: claims ? surface : nil, basis: m.basis) { (n, depth, onA, real) = (p.normal, p.depth + proxy.radius, p.onA, true) }
            } else { real = true }
        }
        convex.manifold(proxy, face, normal: n, depth: depth, onA: onA, margin: scale.margin, mean: false,
                        witness: real, into: &hits)
    }

    /// The corners of the outline of many coplanar points, at most eight,
    /// in their original order. What is dropped lies inside the outline or
    /// along its sides and carried nothing the corners cannot. Only where
    /// the points are decides, never how deep: depths flicker from tick to
    /// tick, and a choice that follows them would rename the contacts.
    static func spread(_ points: [PhysicsHit], normal n: D3) -> [Int] {
        let tangent = abs(n.x) > 0.7 ? D3(n.y, -n.x, 0) : D3(0, n.z, -n.y)
        let u = tangent / tangent.norm, v = n.crossed(with: u)
        var flat = points.map { SIMD2(($0.arm * u).sum(), ($0.arm * v).sum()) }
        func farthest(from origin: SIMD2<Double>) -> Int {
            var best = 0, reach = -1.0
            for (i, p) in flat.enumerated() {
                let d = (p - origin) * (p - origin)
                if d.sum() > reach { reach = d.sum(); best = i }
            }
            return best
        }
        // Measure along the longest span, so that points in one line sort
        // by where they are on it and not by the rounding across it.
        let end = farthest(from: flat[0]), span = flat[farthest(from: flat[end])] - flat[end]
        let size = (span * span).sum().squareRoot()
        guard size > 0 else { return [0] }
        let along = span / size
        flat = flat.map { SIMD2($0.x * along.x + $0.y * along.y, $0.y * along.x - $0.x * along.y) }
        let order = flat.indices.sorted { flat[$0].x != flat[$1].x ? flat[$0].x < flat[$1].x : (flat[$0].y != flat[$1].y ? flat[$0].y < flat[$1].y : $0 < $1) }
        let first = order[0]
        // A point this close to the line between its neighbours is on it.
        let slack = size * size * 1e-6
        var outline = [Int]()
        func turn(_ a: Int, _ b: Int, _ c: Int) -> Double {
            let ab = flat[b] - flat[a], ac = flat[c] - flat[a]
            return ab.x * ac.y - ab.y * ac.x
        }
        // Andrew's chain: the lower side left to right, then the upper side back.
        for pass in 0..<2 {
            let start = outline.count
            for i in pass == 0 ? order : order.reversed() {
                while outline.count >= start + 2, turn(outline[outline.count - 2], outline[outline.count - 1], i) <= slack {
                    outline.removeLast()
                }
                outline.append(i)
            }
            outline.removeLast()
        }
        if outline.isEmpty { outline = [first] }
        guard outline.count > 8 else { return outline.sorted() }
        // Still too many: a round patch. Keep the farthest along eight directions.
        var chosen = [Int]()
        let s = 0.7071067811865476
        for d in [SIMD2(1, 0), SIMD2(s, s), SIMD2(0, 1), SIMD2(-s, s), SIMD2(-1, 0), SIMD2(-s, -s), SIMD2(0, -1), SIMD2(s, -s)] {
            var best = outline[0], reach = -Double.infinity
            for i in outline {
                let along = flat[i].x * d.x + flat[i].y * d.y
                if along > reach { reach = along; best = i }
            }
            if !chosen.contains(best) { chosen.append(best) }
        }
        return chosen.sorted()
    }

    /// Many triangles or parts give many points, most of them redundant.
    /// Group them by direction, drop repeats, and keep the corners of each
    /// group's outline.
    private mutating func reduce(_ scale: PairScale, mean: Bool, from first: Int = 0) {
        var groups = [(normal: D3, members: [Int])]()
        let near = scale.size * scale.size * 1e-10
        for i in first..<hits.count {
            let hit = hits[i]
            var home = groups.firstIndex { ($0.normal * hit.normal).sum() >= 0.985 }
            if home == nil && groups.count == 8 {
                var best = -Double.infinity
                for (g, group) in groups.enumerated() where (group.normal * hit.normal).sum() > best {
                    best = (group.normal * hit.normal).sum()
                    home = g
                }
            }
            guard let g = home else { groups.append((hit.normal, [i])); continue }
            let repeated = groups[g].members.contains {
                let d = hits[$0].arm - hit.arm
                return (d * d).sum() <= near
            }
            if !repeated { groups[g].members.append(i) }
        }
        var kept = [PhysicsHit]()
        for group in groups {
            let members = group.members.map { hits[$0] }
            if members.count > 4 {
                for i in ContactPatch.spread(members, normal: group.normal) { kept.append(members[i]) }
            } else { kept.append(contentsOf: members) }
        }
        // One flat patch gets the mean row that steadies a box on a face.
        if mean, groups.count == 1, kept.count >= 3 {
            var arm = D3.zero, depth = 0.0
            for hit in kept {
                arm += hit.arm
                depth += hit.depth
            }
            let count = Double(kept.count)
            kept.insert(PhysicsHit(normal: groups[0].normal, arm: arm / count, depth: depth / count, meanSupport: true,
                                   feature: 1 << 30 | 0xfff), at: 0)
        }
        hits.removeSubrange(first...)
        hits.append(contentsOf: kept)
    }
}

extension RigidBody {
    /// Whether a face of this body looks along `outward`, a world direction:
    /// so that a point where it touches along that direction lies on the
    /// face and not on a corner or an edge. A box's six sides, a hull's
    /// faces or any of the hulls of a decomposition; a round body has none.
    func flat(along outward: D3) -> Bool {
        let local = basis.inverse(outward)
        let along = 1 - 1e-4
        switch shape?.form {
        case .hull(let hull): return hull.faces.contains { ($0.normal * local).sum() > along }
        case .compound(let hulls): return hulls.contains { $0.faces.contains { ($0.normal * local).sum() > along } }
        case .capsule, .cylinder, .mesh: return false
        case nil: return radius == 0 && local.absolute.max() > along
        }
    }
}
