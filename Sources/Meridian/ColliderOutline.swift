import Foundation

/// The edges of a collider built from a mesh, for drawing it over the scene.
/// Points are in the entity's own scaled axes, so the outline moves with the
/// entity's position and rotation and needs building again only when the
/// mesh, scale or collider options change.
public struct ColliderOutline: Sendable, Equatable {
    public struct Edge: Sendable, Equatable {
        public var a, b: D3
        /// Which convex part of a decomposition the edge belongs to; 0 otherwise.
        public var piece: Int
    }
    public var shape: Body.Shape
    public var edges: [Edge]
    /// Number of convex parts: one for a hull, the part count for a decomposition, 0 for a mesh.
    public var pieces: Int
    /// Edges left out to stay within the budget. A mesh keeps the edges a body
    /// can strike, its borders and ridges, before the flat seams between them.
    public var omitted: Int
}

extension Game {
    /// The edges of a hull, a decomposition or a mesh collider as the solver
    /// sees it, at most `budget` of them. Nil for a box, a sphere, a capsule or
    /// a cylinder, which follow from the entity's scale, and for a collider
    /// that cannot be built.
    public func colliderOutline(_ id: String, budget: Int = 4096) -> ColliderOutline? {
        guard let world = worldEntity(id), let built = try? colliderShapes.built(for: world, in: assets) else { return nil }
        let shape = built.shape
        // A dynamic body's geometry sits about its centre of mass in its
        // principal axes; move it back into the entity's own frame.
        func local(_ v: D3) -> D3 { (shape.tilt?.rotate(v) ?? v) + shape.center }
        var edges = [ColliderOutline.Edge](), total = 0
        func add(_ hull: ConvexHull, piece: Int) {
            var seen = Set<UInt64>()
            for face in hull.faces {
                for k in 0..<face.count {
                    let i = hull.loops[face.first + k], j = hull.loops[face.first + (k + 1) % face.count]
                    guard seen.insert(UInt64(UInt32(min(i, j))) << 32 | UInt64(UInt32(max(i, j)))).inserted else { continue }
                    total += 1
                    if edges.count < budget {
                        edges.append(.init(a: local(hull.vertices[Int(i)]), b: local(hull.vertices[Int(j)]), piece: piece))
                    }
                }
            }
        }
        switch shape.form {
        case .hull(let hull):
            add(hull, piece: 0)
            return ColliderOutline(shape: world.body?.shape ?? .hull, edges: edges, pieces: 1, omitted: total - edges.count)
        case .compound(let hulls):
            // Share the budget so every part shows, not only the first ones.
            let share = max(6, budget / max(1, hulls.count))
            for (n, hull) in hulls.enumerated() {
                let start = edges.count
                add(hull, piece: n)
                if edges.count - start > share { edges.removeSubrange((start + share)...) }
            }
            return ColliderOutline(shape: world.body?.shape ?? .decomposed, edges: edges, pieces: hulls.count, omitted: total - edges.count)
        case .mesh(let mesh):
            return mesh.outline(budget: budget, local: local)
        case .capsule, .cylinder:
            return nil
        }
    }
}

extension TriangleMesh {
    /// Each edge once. Struck edges first, then flat seams spread evenly,
    /// so a dense floor thins to its outline and a coarse grid.
    fileprivate func outline(budget: Int, local: (D3) -> D3) -> ColliderOutline {
        var seen = Set<UInt64>(), struck = [(Int32, Int32)](), seams = [(Int32, Int32)]()
        for t in 0..<count {
            for k in 0..<3 {
                let i = corners[3 * t + k], j = corners[3 * t + (k + 1) % 3]
                guard seen.insert(UInt64(UInt32(min(i, j))) << 32 | UInt64(UInt32(max(i, j)))).inserted else { continue }
                let hit = active[t] & (1 << UInt8(k) | 1 << UInt8(k + 4)) != 0
                if hit { struck.append((i, j)) } else { seams.append((i, j)) }
            }
        }
        var chosen = Array(struck.prefix(budget))
        let room = budget - chosen.count
        if room > 0, !seams.isEmpty {
            let stride = max(1, (seams.count + room - 1) / room)
            for n in Swift.stride(from: 0, to: seams.count, by: stride) where chosen.count < budget { chosen.append(seams[n]) }
        }
        let edges = chosen.map {
            ColliderOutline.Edge(a: local(vertices[Int($0.0)]), b: local(vertices[Int($0.1)]), piece: 0)
        }
        return ColliderOutline(shape: .mesh, edges: edges, pieces: 0, omitted: struck.count + seams.count - edges.count)
    }
}
