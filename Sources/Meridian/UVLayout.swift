import Foundation

/// How one texture island lies: where, how large against its surface, and how far
/// its triangles are bent out of shape.
public struct UVIslandMetrics: Codable, Sendable, Equatable {
    /// The island's number, as `uvIslands` and the `island` selector count them.
    public var island = 0
    public var faces = 0
    /// Corners of the island's bounding box in texture units.
    public var low = V2.zero, high = V2.zero
    /// Area in texture units (one tile is one) and of the surface in square meters.
    public var uvArea = 0.0, surfaceArea = 0.0
    /// Texels per meter at the stated resolution.
    public var texelsPerMeter = 0.0
    /// Root mean square stretch at the island's own density: one when every triangle keeps its shape.
    public var stretch = 1.0
    /// Area-weighted mean ratio of greatest to least stretch: one for a map that keeps angles.
    public var angleDistortion = 1.0
    /// Area-weighted mean ratio of a triangle's density to the island's, at least one.
    public var areaDistortion = 1.0
    /// Triangles wound against the rest of the island.
    public var flipped = 0
    /// The island reads as a mirror image of the surface.
    public var mirrored = false
    /// Share of the island's texels that another triangle also covers.
    public var overlap = 0.0
    /// The island reaches outside the texture tiles.
    public var outside = false
}

/// A texture layout measured as a whole and island by island.
public struct UVLayoutMetrics: Codable, Sendable, Equatable {
    public var islands = 0
    public var faces = 0
    /// Share of the tiles' texels that the layout covers: how well it uses the square.
    public var coverage = 0.0
    /// Share of covered texels that more than one triangle covers.
    public var overlap = 0.0
    /// Triangles wound against their island, over every island.
    public var flipped = 0
    /// Islands that read as mirror images.
    public var mirrored = 0
    /// Islands that reach outside the tiles.
    public var outside = 0
    /// Edges marked as seams, and inner edges where the texture coordinates break.
    public var seams = 0, uvSeams = 0
    /// Texels per meter over the whole layout, and the densest island's against the sparsest's.
    public var texelsPerMeter = 0.0, densitySpread = 1.0
    /// Root mean square stretch at the layout's mean density, so uneven island sizes count.
    public var stretch = 1.0
    /// Area-weighted means over every triangle, as for one island.
    public var angleDistortion = 1.0, areaDistortion = 1.0
    public var resolution = 1024, tiles = 1
    public var perIsland: [UVIslandMetrics] = []
}

extension PolyMesh {
    /// Measure the texture layout of the chosen faces (default every face) for a texture
    /// `resolution` texels square, repeated `tiles` times along u.
    public func uvLayout(resolution: Int = 1024, tiles: Int = 1, faces chosen: [Bool]? = nil) throws -> UVLayoutMetrics {
        guard (16...16384).contains(resolution) else { throw ModelingError("Expected a texture resolution in 16...16384, got \(resolution)") }
        guard (1...100).contains(tiles) else { throw ModelingError("Expected 1...100 texture tiles, got \(tiles)") }
        guard chosen == nil || chosen!.count == faceCount else { throw ModelingError("Expected one face flag per face") }
        guard uvs.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { throw ModelingError("The shape has non-finite texture coordinates") }
        let (island, count) = uvIslands()
        let triangles = triangleCorners(), owners = triangleFaces()
        var metrics = UVLayoutMetrics()
        metrics.resolution = resolution
        metrics.tiles = tiles
        metrics.seams = seams.filter { $0 }.count
        for e in 0..<edgeCount {
            let h = edgeCorners[e]
            if twins[h] >= 0, chosen?[cornerFaces[h]] != false, !uvContinuous(h) { metrics.uvSeams += 1 }
        }
        var used = [Int](repeating: -1, count: count), order: [Int] = []
        for f in 0..<faceCount where chosen?[f] != false && used[island[f]] < 0 {
            used[island[f]] = order.count
            order.append(island[f])
        }
        var islands = order.map { i -> UVIslandMetrics in
            var m = UVIslandMetrics()
            m.island = i
            m.low = V2(repeating: .infinity)
            m.high = -m.low
            return m
        }
        for f in 0..<faceCount where chosen?[f] != false {
            let k = used[island[f]]
            islands[k].faces += 1
            for h in face(f) {
                islands[k].low = pointwiseMin(islands[k].low, uvs[h])
                islands[k].high = pointwiseMax(islands[k].high, uvs[h])
            }
        }
        var shapes = [UVTriangleShape](repeating: UVTriangleShape(), count: triangles.count / 3)
        for t in shapes.indices where chosen?[owners[t]] != false {
            let k = used[island[owners[t]]]
            shapes[t] = uvShape(triangles[t * 3], triangles[t * 3 + 1], triangles[t * 3 + 2])
            shapes[t].k = k
            islands[k].uvArea += shapes[t].image
            islands[k].surfaceArea += shapes[t].area
        }
        // Each island's own winding is the sign of its signed area; the engine's v runs down,
        // so a surface seen from outside lays out with negative signed area.
        var signs = islands.map { $0.uvArea < 0 ? -1.0 : 1.0 }
        for k in islands.indices {
            islands[k].mirrored = islands[k].uvArea > 0
            islands[k].uvArea = abs(islands[k].uvArea)
            if islands[k].uvArea == 0 { signs[k] = -1 }
        }
        var totalUV = 0.0, totalSurface = 0.0
        for m in islands { totalUV += m.uvArea; totalSurface += m.surfaceArea }
        let density = totalSurface > 0 ? totalUV / totalSurface : 0
        func stretchTerm(_ shape: UVTriangleShape, _ density: Double) -> Double {
            guard density > 0 else { return 1e4 }
            let x = shape.large * shape.large / density, y = shape.small * shape.small / density
            return min(1e4, ((x > 0 ? 1 / x : 1e4) + (y > 0 ? 1 / y : 1e4)) / 2)
        }
        var sums = [SIMD4<Double>](repeating: .zero, count: islands.count)
        var overall = SIMD4<Double>.zero
        for shape in shapes where shape.k >= 0 && shape.area > 0 {
            let k = shape.k, own = islands[k].surfaceArea > 0 ? islands[k].uvArea / islands[k].surfaceArea : 0
            if shape.image != 0 && (shape.image < 0) != (signs[k] < 0) { islands[k].flipped += 1 }
            let shear = shape.small > 0 ? min(1e6, shape.large / shape.small) : 1e6
            let ratio = own > 0 ? shape.large * shape.small / own : 0
            let uneven = ratio > 0 ? min(1e6, max(ratio, 1 / ratio)) : 1e6
            sums[k] += SIMD4(shape.area * stretchTerm(shape, own), shape.area * shear, shape.area * uneven, shape.area)
            let globalRatio = density > 0 ? shape.large * shape.small / density : 0
            let globalUneven = globalRatio > 0 ? min(1e6, max(globalRatio, 1 / globalRatio)) : 1e6
            overall += SIMD4(shape.area * stretchTerm(shape, density), shape.area * shear, shape.area * globalUneven, shape.area)
        }
        let high = V2(Float(tiles), 1)
        var sparse = Double.infinity, dense = 0.0
        for k in islands.indices {
            if sums[k].w > 0 {
                islands[k].stretch = (sums[k].x / sums[k].w).squareRoot()
                islands[k].angleDistortion = sums[k].y / sums[k].w
                islands[k].areaDistortion = sums[k].z / sums[k].w
            }
            if islands[k].surfaceArea > 0 {
                islands[k].texelsPerMeter = Double(resolution) * (islands[k].uvArea / islands[k].surfaceArea).squareRoot()
                sparse = min(sparse, islands[k].texelsPerMeter)
                dense = max(dense, islands[k].texelsPerMeter)
            }
            let slack: Float = 1e-5
            islands[k].outside = islands[k].low.x < -slack || islands[k].low.y < -slack
                || islands[k].high.x > high.x + slack || islands[k].high.y > high.y + slack
            metrics.flipped += islands[k].flipped
            if islands[k].mirrored { metrics.mirrored += 1 }
            if islands[k].outside { metrics.outside += 1 }
            metrics.faces += islands[k].faces
        }
        if overall.w > 0 {
            metrics.stretch = (overall.x / overall.w).squareRoot()
            metrics.angleDistortion = overall.y / overall.w
            metrics.areaDistortion = overall.z / overall.w
        }
        metrics.texelsPerMeter = Double(resolution) * density.squareRoot()
        if sparse > 0 && sparse.isFinite { metrics.densitySpread = dense / sparse }
        // Coverage and overlap on a raster of the tiles, at most 2048 texels a tile.
        let raster = UVRaster(resolution: min(resolution, 2048), tiles: tiles)
        var counts = [UInt8](repeating: 0, count: raster.width * raster.height)
        for t in shapes.indices where shapes[t].k >= 0 {
            raster.cover(uvs[triangles[t * 3]], uvs[triangles[t * 3 + 1]], uvs[triangles[t * 3 + 2]]) { i in
                if counts[i] < 255 { counts[i] += 1 }
            }
        }
        var hits = [SIMD2<Int>](repeating: .zero, count: islands.count)
        for t in shapes.indices where shapes[t].k >= 0 {
            let k = shapes[t].k
            raster.cover(uvs[triangles[t * 3]], uvs[triangles[t * 3 + 1]], uvs[triangles[t * 3 + 2]]) { i in
                hits[k] &+= SIMD2(1, counts[i] > 1 ? 1 : 0)
            }
        }
        for k in islands.indices where hits[k].x > 0 { islands[k].overlap = Double(hits[k].y) / Double(hits[k].x) }
        var covered = 0, shared = 0
        for c in counts where c > 0 {
            covered += 1
            if c > 1 { shared += 1 }
        }
        metrics.coverage = Double(covered) / Double(counts.count)
        metrics.overlap = covered > 0 ? Double(shared) / Double(covered) : 0
        metrics.islands = islands.count
        metrics.perIsland = islands
        return metrics
    }
}

/// One triangle's map from its flat shape to its texture image: the greatest and least
/// stretch (singular values), its surface area and its signed texture area.
struct UVTriangleShape {
    var large = 0.0, small = 0.0, area = 0.0, image = 0.0, k = -1
}

extension PolyMesh {
    func uvShape(_ h0: Int, _ h1: Int, _ h2: Int) -> UVTriangleShape {
        var shape = UVTriangleShape()
        let a = D3(positions[corners[h0]]), p = D3(positions[corners[h1]]) - a, q = D3(positions[corners[h2]]) - a
        let n = D3(p.y * q.z - p.z * q.y, p.z * q.x - p.x * q.z, p.x * q.y - p.y * q.x)
        let doubled = (n * n).sum().squareRoot(), length = (p * p).sum().squareRoot()
        let s = D2(uvs[h1] - uvs[h0]), r = D2(uvs[h2] - uvs[h0])
        shape.image = (s.x * r.y - s.y * r.x) / 2
        guard doubled > 0, length > 0 else { return shape }
        let c1 = s / length, c2 = (r - s * ((p * q).sum() / (length * length))) / (doubled / length)
        let aa = (c1 * c1).sum(), ab = (c1 * c2).sum(), bb = (c2 * c2).sum()
        let root = ((aa - bb) * (aa - bb) + 4 * ab * ab).squareRoot()
        shape.large = ((aa + bb + root) / 2).squareRoot()
        shape.small = (max(0, aa + bb - root) / 2).squareRoot()
        shape.area = doubled / 2
        return shape
    }
}

/// Texel centers that triangles cover in a row of square tiles, with v running down.
/// Coordinates snap to 1/16 texel and edges follow the top-left rule in integers,
/// so two triangles sharing an edge never both claim a texel.
struct UVRaster {
    let resolution: Int, tiles: Int
    var width: Int { resolution * tiles }
    var height: Int { resolution }

    func cover(_ p: V2, _ q: V2, _ r: V2, _ visit: (Int) -> Void) {
        let scale = Double(resolution * 16), limit = Double(width * 64)
        func snap(_ uv: V2) -> SIMD2<Int> {
            SIMD2(Int(min(limit, max(-limit, (Double(uv.x) * scale).rounded()))), Int(min(limit, max(-limit, (Double(uv.y) * scale).rounded()))))
        }
        var a = snap(p), b = snap(q)
        let c = snap(r)
        let doubled = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        guard doubled != 0 else { return }
        if doubled < 0 { swap(&a, &b) }
        let lowX = max(0, (min(a.x, b.x, c.x) - 8) / 16), highX = min(width - 1, (max(a.x, b.x, c.x) + 8) / 16)
        let lowY = max(0, (min(a.y, b.y, c.y) - 8) / 16), highY = min(height - 1, (max(a.y, b.y, c.y) + 8) / 16)
        guard lowX <= highX, lowY <= highY else { return }
        func edge(_ p: SIMD2<Int>, _ q: SIMD2<Int>, _ x: Int, _ y: Int) -> Bool {
            let value = (q.x - p.x) * (y - p.y) - (q.y - p.y) * (x - p.x)
            return value > 0 || (value == 0 && (q.y < p.y || (q.y == p.y && q.x > p.x)))
        }
        for y in lowY...highY {
            for x in lowX...highX {
                let px = x * 16 + 8, py = y * 16 + 8
                if edge(a, b, px, py) && edge(b, c, px, py) && edge(c, a, px, py) { visit(y * width + x) }
            }
        }
    }
}
