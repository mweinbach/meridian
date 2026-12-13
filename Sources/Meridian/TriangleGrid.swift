import Foundation

/// Triangles of a cage binned into a uniform grid, for the two queries
/// rigging needs: the closest surface point, and whether a segment crosses
/// the surface. Results depend only on the geometry, never on hash order.
struct TriangleGrid {
    let positions: [V3]
    let triangles: [SIMD3<Int32>]
    private let low: V3
    private let cell: Float
    private let size: SIMD3<Int>
    private let bins: [[Int32]]

    /// The triangles of every face, in face order.
    init(_ mesh: PolyMesh) {
        var list: [SIMD3<Int32>] = []
        list.reserveCapacity(mesh.triangleCount)
        for f in 0..<mesh.faceCount {
            var corner: [Int32] = []
            mesh.triangulate(f, normal: mesh.faceNormal(f)) { corner.append(Int32(mesh.corners[$0])) }
            for t in stride(from: 0, to: corner.count, by: 3) { list.append(SIMD3(corner[t], corner[t + 1], corner[t + 2])) }
        }
        self.init(positions: mesh.positions, triangles: list)
    }

    init(positions: [V3], triangles: [SIMD3<Int32>]) {
        self.positions = positions
        self.triangles = triangles
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        for p in positions {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        if positions.isEmpty { (low, high) = (.zero, .zero) }
        let extent = high - low
        // About two triangles per cell of a surface, with at most 64 cells per axis.
        let longest = max(extent.x, extent.y, extent.z, 1e-6)
        let across = max(1, min(64, Int(Float(max(1, triangles.count / 2)).squareRoot().rounded(.up))))
        let cell = longest / Float(across)
        let size = SIMD3(Int(extent.x / cell) + 1, Int(extent.y / cell) + 1, Int(extent.z / cell) + 1)
        var bins = [[Int32]](repeating: [], count: size.x * size.y * size.z)
        func index(_ p: V3) -> SIMD3<Int> {
            let c = (p - low) / cell
            return SIMD3(min(size.x - 1, max(0, Int(c.x))), min(size.y - 1, max(0, Int(c.y))), min(size.z - 1, max(0, Int(c.z))))
        }
        for (t, triangle) in triangles.enumerated() {
            let a = positions[Int(triangle.x)], b = positions[Int(triangle.y)], c = positions[Int(triangle.z)]
            let from = index(pointwiseMin(a, pointwiseMin(b, c))), to = index(pointwiseMax(a, pointwiseMax(b, c)))
            for x in from.x...to.x { for y in from.y...to.y { for z in from.z...to.z {
                bins[(x * size.y + y) * size.z + z].append(Int32(t))
            } } }
        }
        self.low = low
        self.cell = cell
        self.size = size
        self.bins = bins
    }

    private func coordinate(_ p: V3) -> SIMD3<Int> {
        let c = (p - low) / cell
        return SIMD3(min(size.x - 1, max(0, Int(c.x.rounded(.down)))), min(size.y - 1, max(0, Int(c.y.rounded(.down)))),
                     min(size.z - 1, max(0, Int(c.z.rounded(.down)))))
    }

    /// The closest point of the surface: its triangle and barycentric
    /// weights. Ties go to the lower triangle. Nil without triangles.
    func closest(to p: V3) -> (triangle: Int, weights: V3, distance: Float)? {
        guard !triangles.isEmpty else { return nil }
        let home = coordinate(p)
        var best = Float.infinity, found = -1, weights = V3.zero
        let reach = max(size.x, size.y, size.z)
        for ring in 0...reach {
            // Every cell nearer than the ring's inner face has been searched.
            if found >= 0 && Float(ring - 1) * cell > best { break }
            let from = SIMD3(max(0, home.x - ring), max(0, home.y - ring), max(0, home.z - ring))
            let to = SIMD3(min(size.x - 1, home.x + ring), min(size.y - 1, home.y + ring), min(size.z - 1, home.z + ring))
            for x in from.x...to.x { for y in from.y...to.y { for z in from.z...to.z {
                guard max(abs(x - home.x), abs(y - home.y), abs(z - home.z)) == ring else { continue }
                for t in bins[(x * size.y + y) * size.z + z] {
                    let (w, d) = Self.closest(p, positions[Int(triangles[Int(t)].x)], positions[Int(triangles[Int(t)].y)],
                                              positions[Int(triangles[Int(t)].z)])
                    if d < best || (d == best && Int(t) < found) { (best, found, weights) = (d, Int(t), w) }
                }
            } } }
        }
        return (found, weights, best)
    }

    /// Whether the open segment from `a` to `b` crosses a triangle that does
    /// not touch `vertex`.
    func crosses(from a: V3, to b: V3, ignoring vertex: Int) -> Bool {
        let from = coordinate(pointwiseMin(a, b)), to = coordinate(pointwiseMax(a, b)), d = b - a
        for x in from.x...to.x { for y in from.y...to.y { for z in from.z...to.z {
            for t in bins[(x * size.y + y) * size.z + z] {
                let triangle = triangles[Int(t)]
                guard triangle.x != vertex, triangle.y != vertex, triangle.z != vertex else { continue }
                let p = positions[Int(triangle.x)], e1 = positions[Int(triangle.y)] - p, e2 = positions[Int(triangle.z)] - p
                let h = cross(d, e2), det = dot(e1, h)
                guard abs(det) > 1e-12 else { continue }
                let s = a - p, u = dot(s, h) / det
                guard u >= 0, u <= 1 else { continue }
                let q = cross(s, e1), v = dot(d, q) / det
                guard v >= 0, u + v <= 1 else { continue }
                let along = dot(e2, q) / det
                if along > 1e-4 && along < 1 - 1e-4 { return true }
            }
        } } }
        return false
    }

    /// Closest point of a triangle as barycentric weights, and its distance.
    static func closest(_ p: V3, _ a: V3, _ b: V3, _ c: V3) -> (weights: V3, distance: Float) {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = dot(ab, ap), d2 = dot(ac, ap)
        var w = V3(1, 0, 0)
        let bp = p - b, d3 = dot(ab, bp), d4 = dot(ac, bp)
        let cp = p - c, d5 = dot(ab, cp), d6 = dot(ac, cp)
        let vc = d1 * d4 - d3 * d2, vb = d5 * d2 - d1 * d6, va = d3 * d6 - d5 * d4
        if d1 <= 0 && d2 <= 0 {
            w = V3(1, 0, 0)
        } else if d3 >= 0 && d4 <= d3 {
            w = V3(0, 1, 0)
        } else if vc <= 0 && d1 >= 0 && d3 <= 0 {
            let t = d1 / (d1 - d3)
            w = V3(1 - t, t, 0)
        } else if d6 >= 0 && d5 <= d6 {
            w = V3(0, 0, 1)
        } else if vb <= 0 && d2 >= 0 && d6 <= 0 {
            let t = d2 / (d2 - d6)
            w = V3(1 - t, 0, t)
        } else if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 {
            let t = (d4 - d3) / ((d4 - d3) + (d5 - d6))
            w = V3(0, 1 - t, t)
        } else {
            let sum = va + vb + vc
            w = sum > 0 ? V3(va, vb, vc) / sum : V3(1, 0, 0)
        }
        return (w, length(p - (a * w.x + b * w.y + c * w.z)))
    }
}
