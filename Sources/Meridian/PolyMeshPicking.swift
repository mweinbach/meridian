import Foundation

/// A polygon mesh's faces as triangles that each remember their face. An
/// editor rasterizes or ray-casts these to find the polygon under a pointer.
public struct PolyTriangles: Sendable, Equatable {
    /// Three vertex indices per triangle, in face order and face winding.
    public let vertices: [UInt32]
    /// The face each triangle belongs to.
    public let faces: [UInt32]
    public var count: Int { faces.count }
}

/// Where a ray meets a polygon mesh.
public struct PolyHit: Sendable, Equatable {
    public let face: Int
    /// Distance along the ray in units of its direction's length.
    public let distance: Float
    public let point: V3
    /// The vertex and the edge of the hit face nearest the hit point.
    public let vertex, edge: Int

    public func element(_ kind: PolyElement) -> Int {
        switch kind {
        case .vertex: vertex
        case .edge: edge
        case .face: face
        }
    }
}

extension PolyMesh {
    /// Every face as triangles over the shared vertices, so a pick on the
    /// shaded surface maps back to its polygon. N-gons split as they render;
    /// a convex quad splits along the diagonal from its first corner.
    public func triangles() -> PolyTriangles {
        var vertices: [UInt32] = [], faces: [UInt32] = []
        vertices.reserveCapacity(triangleCount * 3)
        faces.reserveCapacity(triangleCount)
        for f in 0..<faceCount {
            let range = face(f)
            // Planar convex quads and triangles need no ear clipping; this is most of a dense mesh.
            if range.count == 3 || (range.count == 4 && isConvexQuad(f)) {
                let a = range.lowerBound
                for h in [a, a + 1, a + 2] { vertices.append(UInt32(corners[h])) }
                faces.append(UInt32(f))
                if range.count == 4 {
                    for h in [a, a + 2, a + 3] { vertices.append(UInt32(corners[h])) }
                    faces.append(UInt32(f))
                }
                continue
            }
            let before = vertices.count
            triangulate(f, normal: faceNormal(f)) { vertices.append(UInt32(corners[$0])) }
            for _ in 0..<(vertices.count - before) / 3 { faces.append(UInt32(f)) }
        }
        return PolyTriangles(vertices: vertices, faces: faces)
    }

    /// True when both triangles of the fan from the first corner turn the face's way.
    private func isConvexQuad(_ f: Int) -> Bool {
        let h = faceStart[f]
        let a = positions[corners[h]], b = positions[corners[h + 1]], c = positions[corners[h + 2]], d = positions[corners[h + 3]]
        let n = cross(c - a, d - b)
        return dot(cross(b - a, c - b), n) > 0 && dot(cross(c - b, d - c), n) > 0
            && dot(cross(d - c, a - d), n) > 0 && dot(cross(a - d, b - a), n) > 0
    }

    /// The nearest face a ray meets, from either side. Pass `triangles()` when casting many rays.
    public func pick(from origin: V3, along direction: V3, in cached: PolyTriangles? = nil) -> PolyHit? {
        let list = cached ?? triangles()
        var best: (t: Float, face: Int)?
        list.vertices.withUnsafeBufferPointer { index in
            for i in 0..<list.count {
                let a = positions[Int(index[3 * i])], b = positions[Int(index[3 * i + 1])], c = positions[Int(index[3 * i + 2])]
                let e1 = b - a, e2 = c - a, p = cross(direction, e2), det = dot(e1, p)
                guard abs(det) > 1e-20 else { continue }
                let s = origin - a, u = dot(s, p) / det
                guard u >= 0, u <= 1 else { continue }
                let q = cross(s, e1), v = dot(direction, q) / det
                guard v >= 0, u + v <= 1 else { continue }
                let t = dot(e2, q) / det
                if t > 0, t < best?.t ?? .infinity { best = (t, Int(list.faces[i])) }
            }
        }
        guard let best else { return nil }
        let point = origin + direction * best.t
        let vertex = face(best.face).min { length(positions[corners[$0]] - point) < length(positions[corners[$1]] - point) }!
        let edge = face(best.face).min { distance(point, toEdge: edges[$0]) < distance(point, toEdge: edges[$1]) }!
        return PolyHit(face: best.face, distance: best.t, point: point, vertex: corners[vertex], edge: edges[edge])
    }

    /// Distance from a point to an edge's segment.
    public func distance(_ point: V3, toEdge e: Int) -> Float {
        let (i, j) = edgeVertices(e), a = positions[i], d = positions[j] - a
        let t = dot(d, d) > 0 ? saturate(dot(point - a, d) / dot(d, d)) : 0
        return length(point - (a + d * t))
    }
}
