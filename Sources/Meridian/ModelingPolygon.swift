import Foundation

/// Shared by OBJ face import and polygon modeling. Double precision keeps the
/// orientation tests accurate even on small features far from the local origin.
struct ProjectedCorner {
    let x: Double
    let y: Double
    let index: UInt32

    func side(_ b: Self, _ c: Self) -> Double {
        (b.x - x) * (c.y - y) - (b.y - y) * (c.x - x)
    }

    private func intersects(_ b: Self, _ c: Self, _ d: Self) -> Bool {
        min(x, b.x) <= max(c.x, d.x) && min(c.x, d.x) <= max(x, b.x) &&
        min(y, b.y) <= max(c.y, d.y) && min(c.y, d.y) <= max(y, b.y) &&
        side(b, c) * side(b, d) <= 0 && c.side(d, self) * c.side(d, b) <= 0
    }

    static func validate(_ polygon: [Self]) throws(ModelingError) {
        let count = polygon.count
        guard count >= 3 else { throw ModelingError("Expected at least three polygon corners") }
        for i in 0..<count {
            let a = polygon[(i + count - 1) % count], b = polygon[i], c = polygon[(i + 1) % count]
            guard a.x != b.x || a.y != b.y else { throw ModelingError("Repeated corner") }
            if a.side(b, c) == 0 && (a.x - b.x) * (c.x - b.x) + (a.y - b.y) * (c.y - b.y) > 0 {
                throw ModelingError("Overlapping edges")
            }
            if i >= count - 2 { continue }
            for j in (i + 2)..<count where i != 0 || j != count - 1 {
                if b.intersects(c, polygon[j], polygon[(j + 1) % count]) {
                    throw ModelingError("Self-intersecting face")
                }
            }
        }
    }

    /// Minimum altitude divided by longest edge. Non-positive scores are
    /// degenerate or reflex turns and cannot be clipped.
    private func quality(_ b: Self, _ c: Self) -> Double {
        func squared(_ a: Self, _ b: Self) -> Double {
            let x = a.x - b.x, y = a.y - b.y
            return x * x + y * y
        }
        return side(b, c) / max(squared(self, b), squared(b, c), squared(c, self))
    }

    /// Clip well-shaped ears first rather than building a fan of slivers.
    /// Check containment lazily: a blocked ear contains a reflex or collinear
    /// vertex, so only removing one of its neighbors can make it eligible.
    static func triangulate(_ polygon: inout [Self], into indices: inout [UInt32], tieBreak: Double = 0) throws(ModelingError) {
        try validate(polygon)
        if polygon.count > 4 {
            func score(_ i: Int) -> Double {
                let n = polygon.count
                return polygon[(i + n - 1) % n].quality(polygon[i], polygon[(i + 1) % n])
            }
            var scores = polygon.indices.map(score)
            while polygon.count > 4 {
                let i: Int
                if tieBreak > 0 {
                    guard let best = scores.max(), best > 0 else {
                        throw ModelingError("Cannot triangulate face")
                    }
                    let cutoff = best * (1 - tieBreak)
                    i = scores.indices.first { scores[$0] >= cutoff }!
                } else {
                    guard let picked = scores.indices.max(by: { scores[$0] < scores[$1] }), scores[picked] > 0 else {
                        throw ModelingError("Cannot triangulate face")
                    }
                    i = picked
                }
                let n = polygon.count, prev = (i + n - 1) % n, next = (i + 1) % n
                let a = polygon[prev], b = polygon[i], c = polygon[next]
                let blocked = polygon.indices.contains { j in
                    if j == prev || j == i || j == next { return false }
                    let p = polygon[j]
                    return a.side(b, p) >= 0 && b.side(c, p) >= 0 && c.side(a, p) >= 0
                }
                if blocked {
                    scores[i] = 0
                    continue
                }
                indices.append(a.index)
                indices.append(b.index)
                indices.append(c.index)
                polygon.remove(at: i)
                scores.remove(at: i)
                let left = i == 0 ? n - 2 : i - 1, right = i % (n - 1)
                scores[left] = score(left)
                scores[right] = score(right)
            }
        }
        if polygon.count == 4 {
            // Maximize the weaker triangle. In a concave quad, only the
            // interior diagonal has two positive scores.
            let a = polygon[0], b = polygon[1], c = polygon[2], d = polygon[3]
            let ac = min(a.quality(b, c), c.quality(d, a))
            let bd = min(b.quality(c, d), d.quality(a, b))
            guard max(ac, bd) > 0 else { throw ModelingError("Degenerate face") }
            let preferAC = tieBreak > 0 ? (ac > 0 && (bd <= 0 || ac + tieBreak * max(ac, bd) >= bd)) : (ac >= bd)
            if preferAC {
                indices.append(contentsOf: [a.index, b.index, c.index, c.index, d.index, a.index])
            } else {
                indices.append(contentsOf: [b.index, c.index, d.index, d.index, a.index, b.index])
            }
            return
        }
        guard polygon[0].side(polygon[1], polygon[2]) > 0 else { throw ModelingError("Degenerate face") }
        for corner in polygon { indices.append(corner.index) }
    }
}

extension ShapeRecipe {
    func extrude() throws -> Mesh {
        var points = profile
        if points.count > 1 && points.first == points.last { points.removeLast() }
        let count = points.count
        guard count >= 3 else { throw ModelingError("Extrusion needs at least three XZ points") }
        var low = points[0], high = low, perimeter: Float = 0
        var area: Double = 0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % count]
            low = V2(min(low.x, a.x), min(low.y, a.y))
            high = V2(max(high.x, a.x), max(high.y, a.y))
            area += Double(a.x) * Double(b.y) - Double(a.y) * Double(b.x)
            let length = hypotf(b.x - a.x, b.y - a.y)
            guard length > 0 else { throw ModelingError("Extrusion has a zero-length edge") }
            perimeter += length
        }
        guard area != 0 else { throw ModelingError("Extrusion needs a nonzero area") }
        if area < 0 { points.reverse() }

        // In XZ a CCW triangle faces -Y. Reuse its triangulation in reverse on top.
        var mesh = MeshBuilder(vertices: count * 6, triangles: 4 * count - 4)
        var polygon: [ProjectedCorner] = []
        polygon.reserveCapacity(count)
        for (i, p) in points.enumerated() {
            polygon.append(ProjectedCorner(x: Double(p.x), y: Double(p.y), index: UInt32(i)))
        }
        try ProjectedCorner.triangulate(&polygon, into: &mesh.indices)
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let n = UInt32(count)
            mesh.triangle(mesh.indices[i] + n, mesh.indices[i + 2] + n, mesh.indices[i + 1] + n)
        }
        let half = height / 2
        for sign: Float in [-1, 1] {
            for p in points {
                var uv = (p - low) / (high - low)
                if sign < 0 { uv.y = 1 - uv.y }
                mesh.vertices.append(Vertex(position: V3(p.x, sign * half, p.y), normal: V3(0, sign, 0), uv: uv))
            }
        }

        // Split hard edges but keep the side texture continuous by perimeter distance.
        var distance: Float = 0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % count]
            let edge = b - a, length = hypotf(edge.x, edge.y)
            let normal = V3(edge.y, 0, -edge.x) / length
            let u0 = 1 - distance / perimeter
            distance += length
            let u1 = i == count - 1 ? 0 : max(0, 1 - distance / perimeter)
            let k = UInt32(mesh.vertices.count)
            mesh.vertices.append(Vertex(position: V3(a.x, -half, a.y), normal: normal, uv: V2(u0, 1)))
            mesh.vertices.append(Vertex(position: V3(a.x, half, a.y), normal: normal, uv: V2(u0, 0)))
            mesh.vertices.append(Vertex(position: V3(b.x, half, b.y), normal: normal, uv: V2(u1, 0)))
            mesh.vertices.append(Vertex(position: V3(b.x, -half, b.y), normal: normal, uv: V2(u1, 1)))
            mesh.quad(k, k + 1, k + 2, k + 3)
        }
        return mesh.build()
    }
}
