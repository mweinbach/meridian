import Foundation

/// A triangle surface prepared for the questions modeling tools ask: what a
/// ray meets, which point of the surface is nearest, and which triangles a
/// brush can reach. Answers depend only on the geometry: ties go to the
/// triangle with the lower number on every platform.
public struct SurfaceTree: Sendable {
    public struct Hit: Sendable, Equatable {
        public let triangle: Int
        /// Barycentric weights of the triangle's three corners.
        public let weights: V3
        public let position: V3
        /// The triangle's own unit normal, facing outward by its winding.
        public let normal: V3
        public let distance: Float
    }

    public let positions: [V3]
    public let triangles: [SIMD3<Int32>]
    /// The polygon each triangle came from, when built from a `PolyMesh`.
    public let faces: [Int32]
    private let tree: RayBVH

    public init(positions: [V3], triangles: [SIMD3<Int32>]) {
        self.init(positions: positions, triangles: triangles, faces: [])
    }

    private init(positions: [V3], triangles: [SIMD3<Int32>], faces: [Int32]) {
        self.positions = positions
        self.triangles = triangles
        self.faces = faces
        var items: [RayPrimitive] = []
        items.reserveCapacity(triangles.count)
        for (i, t) in triangles.enumerated() {
            var box = RayBounds()
            for v in [t.x, t.y, t.z] { box.include(positions[Int(v)]) }
            items.append(RayPrimitive(box: box, index: i))
        }
        tree = RayBVH(&items, leafSize: 4)
    }

    /// Triangles keep the mesh's order; vertices split at seams stay split.
    public init(_ mesh: Mesh) {
        let index = mesh.indices
        self.init(positions: mesh.vertices.map(\.position), triangles: stride(from: 0, to: index.count, by: 3).map {
            SIMD3(Int32(index[$0]), Int32(index[$0 + 1]), Int32(index[$0 + 2]))
        })
    }

    /// Triangles of every face, in face order; `faces` maps them back.
    public init(_ mesh: PolyMesh) {
        var triangles: [SIMD3<Int32>] = [], faces: [Int32] = []
        triangles.reserveCapacity(mesh.triangleCount)
        faces.reserveCapacity(mesh.triangleCount)
        for f in 0..<mesh.faceCount {
            var corner: [Int32] = []
            mesh.triangulate(f, normal: mesh.faceNormal(f)) { corner.append(Int32(mesh.corners[$0])) }
            for t in stride(from: 0, to: corner.count, by: 3) {
                triangles.append(SIMD3(corner[t], corner[t + 1], corner[t + 2]))
                faces.append(Int32(f))
            }
        }
        self.init(positions: mesh.positions, triangles: triangles, faces: faces)
    }

    /// Lowest and highest corner, or nil for an empty surface.
    public var bounds: (low: V3, high: V3)? { tree.bounds.map { ($0.low, $0.high) } }

    @inline(__always)
    private func corners(_ t: Int) -> (V3, V3, V3) {
        let i = triangles[t]
        return (positions[Int(i.x)], positions[Int(i.y)], positions[Int(i.z)])
    }

    private func hit(_ t: Int, _ w: V3, _ distance: Float) -> Hit {
        let (a, b, c) = corners(t)
        return Hit(triangle: t, weights: w, position: a * w.x + b * w.y + c * w.z,
                   normal: normalized(cross(b - a, c - a)), distance: distance)
    }

    /// The first triangle a ray meets, from either side. With `frontOnly`,
    /// triangles that face away from the ray are passed through.
    public func raycast(from origin: V3, direction: V3, within reach: Float = .greatestFiniteMagnitude,
                        frontOnly: Bool = false) -> Hit? {
        let d = normalized(direction)
        guard d != .zero else { return nil }
        let ray = TriangleRay(origin, d)
        var limit = reach, found = -1, weights = V3.zero
        _ = tree.visit(RaySlabs(origin, d), minimum: 0, maximum: &limit) { t, limit in
            let (a, b, c) = corners(t)
            guard let (distance, w) = ray.intersect(a, b, c, 0, limit), distance < limit || found < 0 || t < found,
                  !frontOnly || dot(cross(b - a, c - a), d) < 0 else { return false }
            (limit, found, weights) = (distance, t, w)
            return false
        }
        return found < 0 ? nil : hit(found, weights, limit)
    }

    /// Whether anything lies between two points. Ends are left out by
    /// `margin`, so a point on the surface does not block itself.
    public func blocks(from a: V3, to b: V3, margin: Float = 1e-5) -> Bool {
        let span = length(b - a)
        guard span > 2 * margin else { return false }
        let d = (b - a) / span, ray = TriangleRay(a, d)
        var limit = span - margin
        return tree.visit(RaySlabs(a, d), minimum: margin, maximum: &limit) { t, limit in
            let (p, q, r) = corners(t)
            return ray.intersect(p, q, r, margin, limit) != nil
        }
    }

    /// The nearest point of the surface, or nil when none lies within `reach`.
    public func closest(to p: V3, within reach: Float = .greatestFiniteMagnitude) -> Hit? {
        var limit = reach < 1e18 ? reach * reach : .greatestFiniteMagnitude
        var best = Float.infinity, found = -1, weights = V3.zero
        tree.visit(near: p, limit: &limit) { t, limit in
            let (a, b, c) = corners(t)
            let (w, distance) = TriangleGrid.closest(p, a, b, c)
            guard distance <= reach, distance < best || (distance == best && t < found) else { return }
            (best, found, weights) = (distance, t, w)
            // Rounding in the square must not hide an equally near triangle.
            limit = min(limit, distance * distance * (1 + 4 * Float.ulpOfOne))
        }
        return found < 0 ? nil : hit(found, weights, best)
    }

    /// Triangles that come within `radius` of a point, ascending.
    public func triangles(within radius: Float, of p: V3) -> [Int] {
        var limit = radius * radius, found: [Int] = []
        tree.visit(near: p, limit: &limit) { t, _ in
            let (a, b, c) = corners(t)
            if TriangleGrid.closest(p, a, b, c).distance <= radius { found.append(t) }
        }
        return found.sorted()
    }
}
