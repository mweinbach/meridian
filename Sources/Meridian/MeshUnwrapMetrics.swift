import Foundation

public struct MeshUnwrapMetrics: Codable, Sendable, Equatable {
    /// Connected pieces of the texture layout.
    public var charts = 0
    /// Edges inside the surface whose two faces disagree in texture
    /// coordinates: the cuts between charts, not the mesh's own borders.
    public var seamEdges = 0
    public var vertices = 0
    /// How far triangles are sheared out of shape: the ratio of greatest to
    /// least stretch, one for a conformal map. Area-weighted mean and worst,
    /// over every triangle wide enough for the texture to resolve.
    public var angleDistortion = 1.0, maximumAngleDistortion = 1.0
    /// How unevenly texels are spread: each triangle's texel density against
    /// the mesh average, as a ratio of at least one. Area-weighted mean and worst.
    public var areaDistortion = 1.0, maximumAreaDistortion = 1.0
    /// Root mean square texture stretch at the average density. One when
    /// every triangle keeps its shape and size. A triangle squeezed below a
    /// hundredth of its size counts as that.
    public var stretch = 1.0
    /// Triangles wound against the rest of the layout.
    public var flippedTriangles = 0
    /// Share of covered texels that more than one triangle covers.
    public var overlap = 0.0
    /// Share of the texture that triangles cover.
    public var coverage = 0.0
    /// Texels per meter of surface at the given resolution.
    public var texelsPerMeter = 0.0

    public init() {}
}

public extension Mesh {
    /// Measure the mesh's texture coordinates as they are: distortion,
    /// overlap and coverage in a square texture `resolution` texels wide.
    func unwrapMetrics(resolution: Int = 1024) throws -> MeshUnwrapMetrics {
        guard (16...16384).contains(resolution) else { throw ModelingError("Expected a texture resolution in 16...16384") }
        let topology = try MeshRepairTopology(self)
        var metrics = MeshUnwrapMetrics()
        metrics.vertices = vertices.count
        let count = indices.count / 3
        var surface = 0.0, layout = 0.0, signed = 0.0
        var shapes = [SIMD4<Double>](repeating: .zero, count: count), slim = [Double](repeating: 0, count: count)
        for t in 0..<count {
            let v = (0..<3).map { vertices[Int(indices[t * 3 + $0])] }
            guard v.allSatisfy({ $0.uv.x.isFinite && $0.uv.y.isFinite }) else { throw ModelingError("Mesh has non-finite texture coordinates") }
            let a = D3(v[0].position), p = D3(v[1].position) - a, q = D3(v[2].position) - a
            let n = D3(p.y * q.z - p.z * q.y, p.z * q.x - p.x * q.z, p.x * q.y - p.y * q.x)
            let doubled = (n * n).sum().squareRoot(), length = (p * p).sum().squareRoot()
            let s = D2(v[1].uv) - D2(v[0].uv), r = D2(v[2].uv) - D2(v[0].uv), image = (s.x * r.y - s.y * r.x) / 2
            guard doubled > 0, length > 0 else { continue }
            // Singular values of the map from the flat triangle to its image.
            let c1 = s / length, c2 = (r - s * ((p * q).sum() / (length * length))) / (doubled / length)
            let aa = (c1 * c1).sum(), ab = (c1 * c2).sum(), bb = (c2 * c2).sum()
            let root = ((aa - bb) * (aa - bb) + 4 * ab * ab).squareRoot()
            let third = q - p
            slim[t] = doubled / max(length, (q * q).sum().squareRoot(), (third * third).sum().squareRoot())
            shapes[t] = SIMD4(((aa + bb + root) / 2).squareRoot(), (max(0, aa + bb - root) / 2).squareRoot(), doubled / 2, image)
            surface += doubled / 2
            layout += abs(image)
            signed += image
        }
        guard surface > 0 else { return metrics }
        let density = layout / surface
        var angle = 0.0, spread = 0.0, stretch = 0.0, measured = 0.0
        for (t, shape) in shapes.enumerated() where shape.z > 0 {
            if shape.w != 0 && (shape.w < 0) != (signed < 0) { metrics.flippedTriangles += 1 }
            let x = shape.x * shape.x / density, y = shape.y * shape.y / density
            stretch += shape.z * min(1e4, ((x > 0 ? 1 / x : 1e4) + (y > 0 ? 1 / y : 1e4)) / 2)
            // Float coordinates cannot place an image thinner than about 1/4096
            // of the texture, so the shape of such a sliver's image is rounding.
            guard slim[t] * density.squareRoot() >= 1.0 / 4096 else { continue }
            let shear = shape.y > 0 ? min(1e6, shape.x / shape.y) : 1e6
            let ratio = density > 0 ? shape.x * shape.y / density : 0
            let uneven = ratio > 0 ? min(1e6, max(ratio, 1 / ratio)) : 1e6
            measured += shape.z
            angle += shear * shape.z
            spread += uneven * shape.z
            metrics.maximumAngleDistortion = max(metrics.maximumAngleDistortion, shear)
            metrics.maximumAreaDistortion = max(metrics.maximumAreaDistortion, uneven)
        }
        if measured > 0 { (metrics.angleDistortion, metrics.areaDistortion) = (angle / measured, spread / measured) }
        metrics.stretch = (stretch / surface).squareRoot()
        metrics.texelsPerMeter = Double(resolution) * density.squareRoot()

        // Charts: triangles joined across edges whose ends agree in position and texture coordinate.
        var wedges: [SIMD3<UInt32>: UInt64] = [:], edges: [SIMD2<UInt64>: Int] = [:], sets = MeshRepairSets(count: count)
        for t in 0..<count {
            var ids = SIMD3<UInt64>.zero
            for i in 0..<3 {
                let uv = vertices[Int(indices[t * 3 + i])].uv
                let key = SIMD3(topology.corners[t * 3 + i], (uv.x + 0).bitPattern, (uv.y + 0).bitPattern)
                if let known = wedges[key] { ids[i] = known }
                else {
                    ids[i] = UInt64(wedges.count)
                    wedges[key] = ids[i]
                }
            }
            for i in 0..<3 {
                let a = ids[i], b = ids[(i + 1) % 3], key = SIMD2(min(a, b), max(a, b))
                if let other = edges[key] { sets.union(t, other) } else { edges[key] = t }
            }
        }
        for t in 0..<count where sets.find(t) == t { metrics.charts += 1 }
        for edge in 0..<topology.edgeCount {
            let row = topology.slots(of: edge)
            guard row.count == 2 else { continue }
            let first = Int(row[row.startIndex]), second = Int(row[row.startIndex + 1])
            let same = topology.corners[second] == topology.corners[first]
            let a = same ? second : topology.next(second), b = same ? topology.next(second) : second
            if vertices[Int(indices[first])].uv != vertices[Int(indices[a])].uv
                || vertices[Int(indices[topology.next(first)])].uv != vertices[Int(indices[b])].uv { metrics.seamEdges += 1 }
        }
        (metrics.coverage, metrics.overlap) = MeshUnwrapRaster.measure(self, resolution: min(resolution, 2048))
        return metrics
    }
}

enum MeshUnwrapRaster {
    /// Count the triangles over each texel center. Coordinates snap to
    /// 1/16 texel and edges follow the top-left rule in integers, so two
    /// triangles sharing an edge never both claim a texel.
    static func measure(_ mesh: Mesh, resolution: Int) -> (coverage: Double, overlap: Double) {
        var counts = [UInt8](repeating: 0, count: resolution * resolution)
        let scale = Double(resolution * 16), limit = Double(resolution * 64)
        func snap(_ uv: V2) -> SIMD2<Int> {
            SIMD2(Int(min(limit, max(-limit, (Double(uv.x) * scale).rounded()))), Int(min(limit, max(-limit, (Double(uv.y) * scale).rounded()))))
        }
        for t in 0..<mesh.indices.count / 3 {
            var a = snap(mesh.vertices[Int(mesh.indices[t * 3])].uv), b = snap(mesh.vertices[Int(mesh.indices[t * 3 + 1])].uv)
            let c = snap(mesh.vertices[Int(mesh.indices[t * 3 + 2])].uv)
            let doubled = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            guard doubled != 0 else { continue }
            if doubled < 0 { swap(&a, &b) }
            let lowX = max(0, (min(a.x, b.x, c.x) - 8) / 16), highX = min(resolution - 1, (max(a.x, b.x, c.x) + 8) / 16)
            let lowY = max(0, (min(a.y, b.y, c.y) - 8) / 16), highY = min(resolution - 1, (max(a.y, b.y, c.y) + 8) / 16)
            guard lowX <= highX, lowY <= highY else { continue }
            // An edge owns the points on it when it runs left, or level along the top.
            func edge(_ p: SIMD2<Int>, _ q: SIMD2<Int>, _ x: Int, _ y: Int) -> Bool {
                let value = (q.x - p.x) * (y - p.y) - (q.y - p.y) * (x - p.x)
                return value > 0 || (value == 0 && (q.y < p.y || (q.y == p.y && q.x > p.x)))
            }
            for y in lowY...highY {
                for x in lowX...highX {
                    let px = x * 16 + 8, py = y * 16 + 8
                    if edge(a, b, px, py) && edge(b, c, px, py) && edge(c, a, px, py) {
                        let i = y * resolution + x
                        if counts[i] < 255 { counts[i] += 1 }
                    }
                }
            }
        }
        var covered = 0, shared = 0
        for count in counts where count > 0 {
            covered += 1
            if count > 1 { shared += 1 }
        }
        return (Double(covered) / Double(counts.count), covered > 0 ? Double(shared) / Double(covered) : 0)
    }
}
