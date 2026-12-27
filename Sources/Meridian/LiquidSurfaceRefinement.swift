import Foundation

extension LiquidSurface {
    /// Bisect mutually longest edges with appreciable bending or an air
    /// front. Both triangles must agree before either is replaced. This
    /// keeps a closed, indexed contour even when the work budget runs out.
    static func refine(_ mesh: inout MeshBuilder, cell: Float, tankSize: V3?,
                       flow: LiquidSurfaceFlow?, budget: Int) {
        let half = tankSize.map { $0 * 0.5 - 0.001 * cell } ?? V3(repeating: .infinity)
        let firstCount = mesh.vertices.count
        var waiting = [UInt64: Int]()
        // Encode the selected corner in the original triangle's index offset.
        func corners(_ start: Int) -> (UInt32, UInt32, UInt32) {
            let base = start - start % 3
            return (mesh.indices[start], mesh.indices[base + (start + 1) % 3], mesh.indices[base + (start + 2) % 3])
        }
        func accepts(_ a: Vertex, _ b: Vertex, _ c: Vertex, _ m: Vertex) -> Bool {
            let side = c.position - a.position
            let original = cross(b.position - a.position, side)
            let left = cross(m.position - a.position, side)
            let right = original - left
            let threshold = 0.2 * dot(original, original)
            return dot(original, left) > threshold && dot(original, right) > threshold &&
                dot(left, a.normal + m.normal + c.normal) > 0 && dot(right, m.normal + b.normal + c.normal) > 0
        }

        let minimum = 0.42 * cell * cell
        let originalCount = mesh.indices.count
        for base in stride(from: 0, to: originalCount, by: 3) {
            if mesh.vertices.count - firstCount >= budget { break }
            var longest = minimum, chosen = -1
            for k in 0..<3 {
                let a = Int(mesh.indices[base + k]), b = Int(mesh.indices[base + (k + 1) % 3])
                let d = mesh.vertices[a].position - mesh.vertices[b].position
                let squared = dot(d, d)
                if squared > longest { longest = squared; chosen = base + k }
            }
            guard chosen >= 0 else { continue }
            let (i, j, k) = corners(chosen)
            let a = mesh.vertices[Int(i)], b = mesh.vertices[Int(j)]
            let agreement = dot(a.normal, b.normal)
            guard agreement > 0.1, agreement < 0.965 || (flow != nil && abs(a.uv.y - b.uv.y) > 0.16) else { continue }
            let key = (UInt64(min(i,j)) << 32) | UInt64(max(i,j))
            guard let other = waiting.removeValue(forKey: key) else {
                if waiting.count < budget * 2 { waiting[key] = chosen }
                continue
            }
            let (u, v, w) = corners(other)
            guard u == j, v == i else { continue }

            // Evaluate the cubic Hermite edge at t = 1/2. Endpoint tangents
            // are the chord projected onto each local level-set tangent
            // plane. A flat patch is unchanged and a drop recovers its sag.
            let d = b.position - a.position
            let bend = b.normal * dot(d, b.normal) - a.normal * dot(d, a.normal)
            let center = (a.position + b.position) * 0.5 + 0.125 * bend
            let point = center.clamped(lowerBound: -half, upperBound: half)
            let uv = flow?.sample(point) ?? V2(point.x, point.z)
            let mid = Vertex(position: point, normal: normalized(a.normal + b.normal), uv: uv)
            guard accepts(a, b, mesh.vertices[Int(k)], mid),
                  accepts(b, a, mesh.vertices[Int(w)], mid) else { continue }

            let m = UInt32(mesh.vertices.count)
            mesh.vertices.append(mid)
            for offset in [chosen, other] {
                let (_, end, opposite) = corners(offset)
                mesh.indices[offset - offset % 3 + (offset + 1) % 3] = m
                mesh.indices.append(m)
                mesh.indices.append(end)
                mesh.indices.append(opposite)
            }
        }
    }
}
