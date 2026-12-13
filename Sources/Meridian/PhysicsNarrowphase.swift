import Foundation

extension RigidBody {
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
    var thickness: Double { half.min() }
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
    /// computed relative to A, as for boxes.
    mutating func general(_ a: RigidBody, _ b: RigidBody) {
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
            for i in 0..<a.partCount {
                let one = a.partBounds(i)
                for j in 0..<b.partCount {
                    if !single {
                        // Most pieces of two compounds are nowhere near one another.
                        let two = b.partBounds(j)
                        let gap = a.basis.rotate(one.center) - (b.basis.rotate(two.center) - delta)
                        let reach = one.half.norm + two.half.norm + scale.skin
                        if (gap * gap).sum() > reach * reach { continue }
                    }
                    guard let x = ConvexProxy(a, at: .zero, part: i), var y = ConvexProxy(b, at: -delta, part: j) else { continue }
                    y.tag >>= 8
                    convex.collide(x, y, scale: scale.size, margin: scale.margin, skin: scale.skin, mean: single, into: &hits)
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
            if seen.strikes(b, along: axis) { (n, depth, onA, real) = (axis, proxy.radius - distance, a, true) }
        case .overlapping(let simplex):
            // A flat difference has no depth of its own; the plane stands.
            if let p = convex.solver.penetration(proxy, face, from: simplex, scale: scale.size) {
                if seen.strikes(p.onB, along: p.normal) { (n, depth, onA, real) = (p.normal, p.depth + proxy.radius, p.onA, true) }
            } else { real = true }
        }
        convex.manifold(proxy, face, normal: n, depth: depth, onA: onA, margin: scale.margin, mean: false,
                        witness: real, into: &hits)
    }

    /// Many triangles or parts give many points, most of them redundant.
    /// Group them by direction, drop repeats, and keep the four of each group
    /// that reach farthest along fixed axes. Never the deepest: depths flicker.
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
            var members = group.members
            if members.count > 4 {
                let n = group.normal, tangent = abs(n.x) > 0.7 ? D3(n.y, -n.x, 0) : D3(0, n.z, -n.y)
                let u = tangent / tangent.norm, v = n.crossed(with: u)
                var chosen = [Int]()
                for (axis, sign) in [(u, 1.0), (v, 1.0), (u, -1.0), (v, -1.0)] {
                    var best = members[0], reach = -Double.infinity
                    for i in members {
                        let d = (hits[i].arm * axis).sum() * sign
                        if d > reach { reach = d; best = i }
                    }
                    if !chosen.contains(best) { chosen.append(best) }
                }
                members = chosen.sorted()
            }
            for i in members { kept.append(hits[i]) }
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
