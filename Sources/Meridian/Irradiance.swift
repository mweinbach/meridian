import Foundation

/// A diffuse light field for one instance. Each axis has separate positive and
/// negative projections; atlas coordinates are in scaled, pre-yaw object space.
/// RGB stores irradiance divided by pi, alpha is valid filter coverage.
public struct Irradiance: Sendable {
    public let texture: Texture2D
    public let origin, density, size: V3
    public let strength: Float

    func sample(_ draw: Draw, position: V3, normal: V3, ambient: V3) -> V3 {
        let p = (draw.unrotate(position - draw.offset) - origin) * density
        let q = V3(min(size.x - 0.5, max(0.5, p.x)), min(size.y - 0.5, max(0.5, p.y)),
                   min(size.z - 0.5, max(0.5, p.z)))
        let d = draw.unrotate(normal), squared = d * d, w = squared * squared
        let level = texture.levels[0]
        let texel = V2(1 / Float(level.width), 1 / Float(level.height))
        func tap(_ uv: V2, _ side: Float) -> V4 {
            texture.sample(uv * texel + V2(0, side < 0 ? 0.5 : 0), lod: 0)
        }
        var light = V4.zero
        if w.x > 0.005 { light += tap(V2(q.y, q.z), d.x) * w.x }
        if w.y > 0.005 { light += tap(V2(q.z + size.y, q.x), d.y) * w.y }
        if w.z > 0.005 { light += tap(V2(q.x + size.y + size.z, q.y), d.z) * w.z }
        guard light.w > 0.001 else { return ambient }
        let traced = V3(light.x, light.y, light.z) * (max(1, strength) / light.w)
        return mix(ambient, traced, saturate(strength))
    }
}

struct IrradianceChart: Sendable {
    struct Surfel: Sendable {
        let position, normal: V3
        let pixel: Int
    }

    let origin, density, size: V3
    let width, height: Int
    let surfels: [Surfel]

    // Rasterize the actual mesh, not a proxy box. This also works for sculpted
    // ground, cracks, skinning and models with overlapping or missing UVs.
    init(_ draw: Draw, bounds: IrradianceBounds, limit: Int) {
        let origin = bounds.low, extent = bounds.high - origin
        func count(_ length: Float) -> Float { min(Float(limit), max(1, ceilf(length / 0.72))) }
        let size = V3(count(extent.x), count(extent.y), count(extent.z))
        let density = size / V3(max(1e-8, extent.x), max(1e-8, extent.y), max(1e-8, extent.z))
        let width = Int(size.sum()), rows = Int(max(size.x, size.y, size.z))
        self.origin = origin
        self.density = density
        self.size = size
        self.width = width
        height = 2 * rows
        var best = [Float](repeating: .infinity, count: width * 2 * rows)
        var pixels = [Surfel?](repeating: nil, count: best.count)
        let mesh = draw.mesh, foliage = draw.material.kind == .foliage
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
            let c = mesh.vertices[Int(mesh.indices[i + 2])]
            let p = a.position * draw.scale, ab = (b.position - a.position) * draw.scale
            let ac = (c.position - a.position) * draw.scale
            var face = normalized(cross(ab, ac))
            guard face != .zero else { continue }
            let na = a.normal / draw.scale, nb = b.normal / draw.scale, nc = c.normal / draw.scale
            if dot(face, na + nb + nc) < 0 { face = -face }
            let s = (p - origin) * density, u = ab * density, v = ac * density
            // A second chart covers the transition on beveled and curved surfaces.
            for axis in 0..<3 where abs(face[axis]) >= 0.45 {
                let x = (axis + 1) % 3, y = (axis + 2) % 3
                let det = u[x] * v[y] - v[x] * u[y]
                guard abs(det) > 1e-16 else { continue }
                let column = axis == 0 ? 0 : Int(axis == 1 ? size.y : size.y + size.z)
                func span(_ d: Int) -> ClosedRange<Int> {
                    let low = s[d] + min(0, u[d], v[d]), high = s[d] + max(0, u[d], v[d])
                    let last = Int(size[d]) - 1
                    return min(last, max(0, Int(low)))...min(last, max(0, Int(high)))
                }
                let columns = span(x)
                for row in span(y) {
                    let dy = Float(row) + 0.5 - s[y]
                    for col in columns {
                        let dx = Float(col) + 0.5 - s[x]
                        // Project out-of-triangle taps back onto the simplex. A
                        // sub-texel sliver can contribute, but a center hit wins.
                        let t = (dx * v[y] - dy * v[x]) / det
                        let h = (dy * u[x] - dx * u[y]) / det
                        var weights = V3(max(0, 1 - t - h), max(0, t), max(0, h))
                        weights /= weights.sum()
                        let offset = u * weights.y + v * weights.z
                        let ex = offset[x] - dx, ey = offset[y] - dy
                        let error = ex * ex + ey * ey
                        guard error <= 0.51 else { continue }
                        let point = p + ab * weights.y + ac * weights.z
                        var n = normalized(na * weights.x + nb * weights.y + nc * weights.z)
                        if n == .zero { n = face }
                        func place(_ normal: V3) {
                            let negative = normal[axis] < 0
                            let pixel = (row + (negative ? rows : 0)) * width + column + col
                            // For stacked triangles in one chart prefer the outermost sheet.
                            let depth = (s[axis] + offset[axis]) / size[axis]
                            let score = error + (negative ? depth : 1 - depth) * 0.001
                            guard score < best[pixel] else { return }
                            best[pixel] = score
                            pixels[pixel] = Surfel(position: point, normal: normal, pixel: pixel)
                        }
                        place(n)
                        if foliage { place(-n) }
                    }
                }
            }
        }
        surfels = pixels.compactMap { $0 }
    }
}
