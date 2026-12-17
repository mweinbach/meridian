import Foundation
@testable import Meridian

/// Surfaces with known normals and heights, and the renderers' own reading
/// of a tangent-space map, for checking bakes against the truth.
enum DetailBakeFixtures {
    /// A latitude-longitude sphere. `radius` gives the distance along each
    /// direction and `normal` the true normal there. UVs run once around.
    static func sphere(segments: Int, rings: Int, radius: (V3) -> Float = { _ in 1 },
                       normal: (V3) -> V3 = { $0 }) -> Mesh {
        var vertices: [Vertex] = [], indices: [UInt32] = []
        for j in 0...rings {
            for i in 0...segments {
                let theta = Float.pi * Float(j) / Float(rings), phi = 2 * Float.pi * Float(i) / Float(segments)
                let ring = j == 0 || j == rings ? 0 : sinf(theta)
                let d = V3(ring * cosf(phi), j == rings ? -1 : cosf(theta), ring * sinf(phi))
                vertices.append(Vertex(position: d * radius(d), normal: normal(d), uv: V2(Float(i) / Float(segments), Float(j) / Float(rings))))
            }
        }
        let row = segments + 1
        func add(_ a: Int, _ b: Int, _ c: Int) {
            let pa = vertices[a].position, pb = vertices[b].position, pc = vertices[c].position
            let face = cross(pb - pa, pc - pa)
            guard length(face) > 1e-9 else { return }
            if dot(face, pa + pb + pc) > 0 { indices += [UInt32(a), UInt32(b), UInt32(c)] } else { indices += [UInt32(a), UInt32(c), UInt32(b)] }
        }
        for j in 0..<rings {
            for i in 0..<segments {
                let a = j * row + i, b = a + 1, c = a + row + 1, d = a + row
                add(a, b, c)
                add(a, c, d)
            }
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    /// The bumpy sphere: radius 1 + 0.04 sin(5x) cos(4y) along each direction.
    static func bumpRadius(_ d: V3) -> Float { 1 + 0.04 * sinf(5 * d.x) * cosf(4 * d.y) }

    /// Its true normal: the direction less the surface gradient of the radius over the radius.
    static func bumpNormal(_ d: V3) -> V3 {
        let g = 0.04 * V3(5 * cosf(5 * d.x) * cosf(4 * d.y), -4 * sinf(5 * d.x) * sinf(4 * d.y), 0)
        let along = g - d * dot(d, g)
        return normalized(d - along / bumpRadius(d))
    }

    /// A square grid over x and z in -1...1, raised by `height`, with UVs
    /// u = (x + 1) / 2 and v = (z + 1) / 2, facing +Y.
    static func grid(_ n: Int, height: (Float, Float) -> Float = { _, _ in 0 },
                     normal: (Float, Float) -> V3 = { _, _ in V3(0, 1, 0) }) -> Mesh {
        var vertices: [Vertex] = [], indices: [UInt32] = []
        for j in 0...n {
            for i in 0...n {
                let x = 2 * Float(i) / Float(n) - 1, z = 2 * Float(j) / Float(n) - 1
                vertices.append(Vertex(position: V3(x, height(x, z), z), normal: normal(x, z), uv: V2((x + 1) / 2, (z + 1) / 2)))
            }
        }
        for j in 0..<n {
            for i in 0..<n {
                let a = UInt32(j * (n + 1) + i), b = a + 1, c = a + UInt32(n + 1), d = c + 1
                indices += [a, c, d, a, d, b]
            }
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    /// A rounded box of half size 1 with edge radius `r`: each point of a
    /// subdivided cube moved onto the rounded surface, with its exact normal.
    static func roundedBox(_ n: Int, r: Float) -> Mesh {
        var vertices: [Vertex] = [], indices: [UInt32] = []
        let inner: Float = 1 - r
        for axis in 0..<3 {
            for sign: Float in [1, -1] {
                let base = UInt32(vertices.count)
                for j in 0...n {
                    for i in 0...n {
                        let s = 2 * Float(i) / Float(n) - 1, t = 2 * Float(j) / Float(n) - 1
                        var p = V3.zero
                        p[axis] = sign
                        p[(axis + 1) % 3] = s * sign
                        p[(axis + 2) % 3] = t
                        let q = pointwiseMin(pointwiseMax(p, V3(repeating: -inner)), V3(repeating: inner))
                        let d = normalized(p - q)
                        vertices.append(Vertex(position: q + d * r, normal: d, uv: V2((s + 1) / 2, (t + 1) / 2)))
                    }
                }
                for j in 0..<n {
                    for i in 0..<n {
                        let a = base + UInt32(j * (n + 1) + i), b = a + 1, c = a + UInt32(n + 1), d = c + 1
                        let pa = vertices[Int(a)].position, pb = vertices[Int(b)].position, pd = vertices[Int(d)].position
                        if dot(cross(pb - pa, pd - pa), pa) > 0 { indices += [a, b, d, a, d, c] } else { indices += [a, d, b, a, c, d] }
                    }
                }
            }
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    /// The exact normal of the rounded box at a point on it.
    static func roundedNormal(_ p: V3, r: Float) -> V3 {
        let inner = 1 - r
        return normalized(p - pointwiseMin(pointwiseMax(p, V3(repeating: -inner)), V3(repeating: inner)))
    }

    /// A hard-edged cube of half size `half`: 24 vertices with face normals,
    /// each face its own chart in a 3 × 2 layout with a gap between charts.
    static func cube(half: Float = 1) -> Mesh {
        var vertices: [Vertex] = [], indices: [UInt32] = []
        for face in 0..<6 {
            let axis = face / 2, sign: Float = face % 2 == 0 ? 1 : -1
            var n = V3.zero
            n[axis] = sign
            var u = V3.zero, v = V3.zero
            u[(axis + 1) % 3] = sign
            v[(axis + 2) % 3] = 1
            let cell = V2(Float(face % 3), Float(face / 3)), gap: Float = 0.04
            let base = UInt32(vertices.count)
            for (s, t) in [(Float(-1), Float(-1)), (1, -1), (1, 1), (-1, 1)] {
                let uv = V2(cell.x + gap + (s + 1) / 2 * (1 - 2 * gap), cell.y + gap + (t + 1) / 2 * (1 - 2 * gap)) / V2(3, 2)
                vertices.append(Vertex(position: (n + u * s + v * t) * half, normal: n, uv: uv))
            }
            let p = vertices.suffix(4).map(\.position)
            if dot(cross(p[1] - p[0], p[2] - p[0]), n) > 0 { indices += [base, base + 1, base + 2, base, base + 2, base + 3] }
            else { indices += [base, base + 2, base + 1, base, base + 3, base + 2] }
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    /// What the software and Metal renderers make of a tangent-space map
    /// value at UV `uv` of `mesh`: the point and the shading normal, or nil
    /// where no triangle covers it. The first covering triangle is used.
    static func shade(_ mesh: Mesh, at uv: V2, encoded: V3, skip: Set<Int> = []) -> (point: V3, normal: V3)? {
        let index = mesh.indices
        for t in 0..<index.count / 3 where !skip.contains(t) {
            let a = mesh.vertices[Int(index[3 * t])], b = mesh.vertices[Int(index[3 * t + 1])], c = mesh.vertices[Int(index[3 * t + 2])]
            let s = b.uv - a.uv, q = c.uv - a.uv, det = s.x * q.y - s.y * q.x
            guard det != 0 else { continue }
            let d = uv - a.uv
            let wb = (d.x * q.y - d.y * q.x) / det, wc = (s.x * d.y - s.y * d.x) / det
            guard wb >= -1e-6, wc >= -1e-6, wb + wc <= 1 + 1e-6 else { continue }
            let w = V3(1 - wb - wc, wb, wc)
            let point = a.position * w.x + b.position * w.y + c.position * w.z
            let n = normalized(a.normal * w.x + b.normal * w.y + c.normal * w.z)
            let ab = b.position - a.position, ac = c.position - a.position
            let sign: Float = det > 0 ? 1 : -1
            // The software renderer's TangentFrame, line for line.
            let tangent = normalized(ab * q.y - ac * s.y) * sign, bitangent = normalized(ac * s.x - ab * q.x) * sign
            let tt = normalized(tangent - n * dot(n, tangent)), bb = cross(n, tt)
            let m = encoded * 2 - V3(repeating: 1)
            return (point, normalized(tt * m.x + bb * (dot(bb, bitangent) > 0 ? m.y : -m.y) + n * m.z))
        }
        return nil
    }

    static func degrees(_ a: V3, _ b: V3) -> Float { acosf(max(-1, min(1, dot(normalized(a), normalized(b))))) * 180 / .pi }
}
