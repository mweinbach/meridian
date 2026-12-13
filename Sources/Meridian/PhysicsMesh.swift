import Foundation

/// A static or kinematic triangle surface in its entity's scaled axes, with
/// a hierarchy built once. Each edge records whether a body can strike it.
/// An edge inside a flat or concave run of triangles cannot be reached from
/// outside, and a contact that claims to push along it is a ghost: left in,
/// a box sliding over a tessellated floor trips on every seam.
final class TriangleMesh: Sendable {
    let vertices: [D3]
    /// Three welded vertex indices per triangle, counter-clockwise about the front.
    let corners: [Int32]
    let normals: [D3]
    /// For each triangle kept, its ordinal among the triangles handed in.
    let source: [Int32]
    /// Bit k set: the edge from corner k to corner k+1 can be struck from
    /// the front. Bit k+4: from behind, which matters to a two-sided mesh.
    let active: [UInt8]
    let tree: BoundsTree
    let twoSided: Bool
    let low, high: D3
    let activeEdges: Int

    var count: Int { normals.count }

    /// Nil when no triangle has an area.
    init?(positions: [D3], indices: [UInt32], twoSided: Bool) {
        // Render meshes split a vertex wherever its normal or UV differs.
        // Collision needs the surface, so equal positions become one vertex.
        var welded = [D3](), slot = [SIMD3<UInt64>: Int32](), remap = [Int32]()
        remap.reserveCapacity(positions.count)
        for p in positions {
            let key = SIMD3((p.x + 0).bitPattern, (p.y + 0).bitPattern, (p.z + 0).bitPattern)
            if let i = slot[key] { remap.append(i); continue }
            slot[key] = Int32(welded.count)
            remap.append(Int32(welded.count))
            welded.append(p)
        }
        var corners = [Int32](), normals = [D3](), lows = [D3](), highs = [D3](), source = [Int32]()
        var lower = D3(repeating: .infinity), upper = -lower
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let i = remap[Int(indices[t])], j = remap[Int(indices[t + 1])], k = remap[Int(indices[t + 2])]
            let a = welded[Int(i)], b = welded[Int(j)], c = welded[Int(k)]
            let n = (b - a).crossed(with: c - a), area = n.norm
            let longest = max((b - a).norm, (c - a).norm, (c - b).norm)
            // A sliver has no reliable normal and no area to stand on.
            guard i != j, j != k, k != i, area > 1e-12 * longest * longest, area > 0 else { continue }
            corners += [i, j, k]
            normals.append(n / area)
            source.append(Int32(t / 3))
            let lo = pointwiseMin(a, pointwiseMin(b, c)), hi = pointwiseMax(a, pointwiseMax(b, c))
            lows.append(lo)
            highs.append(hi)
            lower = pointwiseMin(lower, lo)
            upper = pointwiseMax(upper, hi)
        }
        guard !normals.isEmpty else { return nil }
        // Every edge by its two vertices, with the triangles that use it.
        var users = [UInt64: (Int32, Int32, Int32)]()
        func key(_ u: Int32, _ v: Int32) -> UInt64 { UInt64(min(u, v)) << 32 | UInt64(max(u, v)) }
        for t in normals.indices {
            for e in 0..<3 {
                let k = key(corners[3 * t + e], corners[3 * t + (e + 1) % 3])
                var use = users[k] ?? (0, -1, -1)
                if use.0 == 0 { use.1 = Int32(t) } else if use.0 == 1 { use.2 = Int32(t) }
                use.0 += 1
                users[k] = use
            }
        }
        var active = [UInt8](repeating: 0, count: normals.count), total = 0
        let bend = 0.9986
        for t in normals.indices {
            for e in 0..<3 {
                let u = corners[3 * t + e], v = corners[3 * t + (e + 1) % 3]
                guard let use = users[key(u, v)] else { continue }
                var struck = true, behind = true
                if use.0 == 2 {
                    let other = Int(use.1 == Int32(t) ? use.2 : use.1)
                    // The neighbour's far corner below this plane makes the
                    // edge a ridge. Level or above, nothing can reach it.
                    var apex = welded[Int(corners[3 * other])]
                    for k in 0..<3 where corners[3 * other + k] != u && corners[3 * other + k] != v {
                        apex = welded[Int(corners[3 * other + k])]
                    }
                    let height = ((apex - welded[Int(u)]) * normals[t]).sum()
                    let bent = (normals[t] * normals[other]).sum() < bend
                    struck = height < 0 && bent
                    // Seen from behind, a valley is the ridge.
                    behind = height > 0 && bent
                }
                if struck { active[t] |= 1 << UInt8(e); total += 1 }
                if behind { active[t] |= 16 << UInt8(e) }
            }
        }
        vertices = welded
        self.corners = corners
        self.normals = normals
        self.source = source
        self.active = active
        self.twoSided = twoSided
        tree = BoundsTree(low: lows, high: highs)
        low = lower
        high = upper
        activeEdges = total
    }

    func triangle(_ t: Int) -> (D3, D3, D3) {
        (vertices[Int(corners[3 * t])], vertices[Int(corners[3 * t + 1])], vertices[Int(corners[3 * t + 2])])
    }

    /// Volume enclosed, when every edge joins exactly two triangles.
    var enclosedVolume: Double? {
        var edges = [UInt64: Int]()
        for t in normals.indices {
            for e in 0..<3 {
                let u = corners[3 * t + e], v = corners[3 * t + (e + 1) % 3]
                // Count a directed edge up and its reverse down.
                edges[UInt64(min(u, v)) << 32 | UInt64(max(u, v)), default: 0] += u < v ? 1 : -1
            }
        }
        guard edges.values.allSatisfy({ $0 == 0 }) else { return nil }
        var mass = MassProperties()
        for t in normals.indices {
            let (a, b, c) = triangle(t)
            mass.add(a, b, c)
        }
        return mass.volume > 0 ? mass.volume : nil
    }
}

/// One triangle as a body sees it: corners relative to the body, the normal
/// on the body's side, and which of its edges can be struck from there.
struct MeshFace {
    var v: (D3, D3, D3)
    var normal: D3
    var active: UInt8

    /// `offset` is the mesh's position seen from the body. Nil behind a
    /// one-sided face, where there is nothing to touch.
    init?(_ t: Int, of surface: TriangleMesh, basis: Basis, offset: D3) {
        let local = surface.triangle(t)
        v = (basis.rotate(local.0) + offset, basis.rotate(local.1) + offset, basis.rotate(local.2) + offset)
        normal = basis.rotate(surface.normals[t])
        active = surface.active[t] & 7
        // The body's centre decides which side it is on.
        guard (v.0 * normal).sum() > 0 else { return }
        guard surface.twoSided else { return nil }
        normal = -normal
        swap(&v.1, &v.2)
        // Reversed, edge k runs where edge 2 − k ran, and what was a valley
        // from the front is a ridge from here.
        let back = surface.active[t] >> 4
        active = (back & 1) << 2 | (back & 2) | (back & 4) >> 2
    }

    /// Whether a contact along `axis` at point `p` of the triangle is real.
    /// On the face itself, or on an edge that sticks out, it is. On an edge
    /// buried in a flat or concave run it is the neighbour's business.
    func strikes(_ p: D3, along axis: D3) -> Bool {
        let facing = (axis * normal).sum()
        if facing <= 0 { return false }
        if facing >= 1 - 1e-9 { return true }
        // Barycentric weights say which edges the point lies on.
        let e0 = v.1 - v.0, e1 = v.2 - v.0, r = p - v.0
        let d00 = (e0 * e0).sum(), d01 = (e0 * e1).sum(), d11 = (e1 * e1).sum()
        let d20 = (r * e0).sum(), d21 = (r * e1).sum()
        let det = d00 * d11 - d01 * d01
        guard det > 0 else { return true }
        let y = (d11 * d20 - d01 * d21) / det, z = (d00 * d21 - d01 * d20) / det, x = 1 - y - z
        let near = 1e-6
        var edges: UInt8 = 0
        if z <= near { edges |= 1 }
        if x <= near { edges |= 2 }
        if y <= near { edges |= 4 }
        return edges == 0 || edges & active != 0
    }
}
