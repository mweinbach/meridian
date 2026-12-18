import Foundation

/// A Float for every texel of an atlas, tile order. Only covered texels
/// carry meaning until the map is spread over the rest.
final class PaintField: @unchecked Sendable {
    let values: UnsafeMutableBufferPointer<Float>

    init(count: Int, value: Float = 0) {
        values = .allocate(capacity: count)
        values.initialize(repeating: value)
    }

    deinit { values.deallocate() }
}

/// Sharp and smooth edges of a surface, measured once and shared by every
/// curvature and cavity mask of a document.
final class PaintEdges: @unchecked Sendable {
    /// Segment ends and the signed angle between the two faces, positive where the edge is convex.
    let ends: [(V3, V3)]
    let angles: [Float]
    private let tree: RayBVH

    init(_ surface: PaintSurface) {
        // Join corners that share a position, so seams and hard edges count as edges.
        var ids: [SIMD3<UInt32>: Int32] = [:]
        var welded = [Int32](repeating: 0, count: surface.positions.count)
        var points: [V3] = []
        for (i, p) in surface.positions.enumerated() {
            let key = SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)
            if let id = ids[key] { welded[i] = id } else {
                ids[key] = Int32(points.count)
                welded[i] = Int32(points.count)
                points.append(p)
            }
        }
        struct Side { var face: Int32; var opposite: Int32 }
        var sides: [SIMD2<Int32>: [Side]] = [:]
        var order: [SIMD2<Int32>] = []
        var normals: [V3] = []
        for (f, t) in surface.triangles.enumerated() {
            let c = [welded[Int(t.x)], welded[Int(t.y)], welded[Int(t.z)]]
            let a = points[Int(c[0])], b = points[Int(c[1])], d = points[Int(c[2])]
            let n = cross(b - a, d - a), l = length(n)
            normals.append(l > 1e-20 ? n / l : .zero)
            for k in 0..<3 {
                let p = c[k], q = c[(k + 1) % 3]
                guard p != q else { continue }
                let key = SIMD2(min(p, q), max(p, q))
                if sides[key] == nil { order.append(key) }
                sides[key, default: []].append(Side(face: Int32(f), opposite: c[(k + 2) % 3]))
            }
        }
        var ends: [(V3, V3)] = [], angles: [Float] = []
        for key in order {
            guard let pair = sides[key], pair.count == 2 else { continue }
            let n1 = normals[Int(pair[0].face)], n2 = normals[Int(pair[1].face)]
            guard n1 != .zero, n2 != .zero else { continue }
            let angle = atan2f(length(cross(n1, n2)), dot(n1, n2))
            guard angle > 1e-4 else { continue }
            let a = points[Int(key.x)], b = points[Int(key.y)]
            // Convex when the far corner of the second face lies under the first face's plane.
            let below = dot(points[Int(pair[1].opposite)] - a, n1) < 0
            ends.append((a, b))
            angles.append(below ? angle : -angle)
        }
        self.ends = ends
        self.angles = angles
        var items = ends.enumerated().map { i, e -> RayPrimitive in
            var box = RayBounds()
            box.include(e.0)
            box.include(e.1)
            return RayPrimitive(box: box, index: i)
        }
        tree = RayBVH(&items, leafSize: 4)
    }

    /// Edges that come within `radius` of a box, ascending.
    func near(_ box: PaintBox, _ radius: Float) -> [Int32] {
        guard !ends.isEmpty, !box.isEmpty else { return [] }
        let center = (box.low + box.high) * 0.5, reach = length(box.high - box.low) * 0.5 + radius
        var limit = reach * reach, found: [Int32] = []
        tree.visit(near: center, limit: &limit) { i, _ in
            let (a, b) = ends[i], d = b - a, l = dot(d, d)
            let t = l > 0 ? max(0, min(1, dot(center - a, d) / l)) : 0
            let gap = center - (a + d * t)
            if dot(gap, gap) <= reach * reach { found.append(Int32(i)) }
        }
        return found.sorted()
    }

    /// Mean curvature near `p` times the radius, from the edges listed: the
    /// turning of each edge weighted by how much of it lies in a smooth
    /// ball. A flat surface gives 0 and a right-angled outer edge 1.
    func curvature(at p: V3, radius r: Float, edges: [Int32]) -> Float {
        var sum: Float = 0
        let r2 = r * r
        for e32 in edges {
            let e = Int(e32), (a, b) = ends[e], d = b - a, span = length(d)
            guard span > 0 else { continue }
            let dir = d / span, t0 = dot(p - a, dir), h2 = max(0, dot(p - a, p - a) - t0 * t0)
            guard h2 < r2 else { continue }
            let m = (r2 - h2).squareRoot(), lo = max(-t0, -m), hi = min(span - t0, m)
            guard hi > lo else { continue }
            // Integral of (c - u²/r²)² along the edge, with c = 1 - h²/r².
            let c = 1 - h2 / r2
            func integral(_ u: Float) -> Float {
                let u2 = u * u
                return u * (c * c - 2 * c * u2 / (3 * r2) + u2 * u2 / (5 * r2 * r2))
            }
            sum += angles[e] * (integral(hi) - integral(lo))
        }
        return 1.875 * sum / (Float.pi * r)
    }
}

extension SurfacePaintCanvas {
    /// The generated part of a mask at every covered texel, 0...1.
    func generatedMask(_ mask: PaintMask, layer: String) throws -> PaintField {
        let atlas = self.atlas, count = atlas.tileCount * PaintAtlas.tileTexels
        let accumulator = PaintField(count: count, value: mask.base ?? 1)
        for (i, generator) in (mask.generators ?? []).enumerated() {
            let raw = try generate(generator, place: "layer \(layer) mask generator \(i)")
            let levels = generator.levels ?? V2(0, 1), gamma = generator.gamma ?? 1, invert = generator.invert == true
            let combine = generator.combine ?? .multiply
            let out = accumulator.values, input = raw.values
            nonisolated(unsafe) let o = out, inp = input
            // Levels and gamma first, so blur softens the shaped edge.
            TextureWork.rows(atlas.coveredTiles.count, threads: threads) { k in
                let base = Int(atlas.coveredTiles[k]) << 12
                for i in base..<(base + PaintAtlas.tileTexels) where atlas.triangle[i] >= 0 {
                    var v = saturate((inp[i] - levels.x) / (levels.y - levels.x))
                    if gamma != 1, v > 0 { v = powf(v, 1 / gamma) }
                    inp[i] = v
                }
            }
            if let blur = generator.blur, blur > 0 { soften(raw, texels: blur / atlas.medianTexelMeters) }
            TextureWork.rows(atlas.coveredTiles.count, threads: threads) { k in
                let base = Int(atlas.coveredTiles[k]) << 12
                for i in base..<(base + PaintAtlas.tileTexels) where atlas.triangle[i] >= 0 {
                    var v = inp[i]
                    if invert { v = 1 - v }
                    switch combine {
                    case .multiply: o[i] = o[i] * v
                    case .add: o[i] = min(1, o[i] + v)
                    case .subtract: o[i] = max(0, o[i] - v)
                    }
                }
            }
        }
        return accumulator
    }

    /// One generator's raw values at every covered texel.
    private func generate(_ g: PaintMaskGenerator, place: String) throws -> PaintField {
        let atlas = self.atlas, surface = atlas.surface
        let field = PaintField(count: atlas.tileCount * PaintAtlas.tileTexels)
        nonisolated(unsafe) let out = field.values
        let bounds = surface.bounds, extent = max(length(bounds.high - bounds.low), 1e-6)
        func each(_ body: @escaping @Sendable (Int) -> Float) {
            TextureWork.rows(atlas.coveredTiles.count, threads: threads) { k in
                let base = Int(atlas.coveredTiles[k]) << 12
                for i in base..<(base + PaintAtlas.tileTexels) where atlas.triangle[i] >= 0 { out[i] = body(i) }
            }
        }
        switch g.kind {
        case .curvature, .cavity:
            let edges = self.edges, radius = g.radius ?? extent * 0.01, sign: Float = g.kind == .curvature ? 1 : -1
            TextureWork.rows(atlas.coveredTiles.count, threads: threads) { k in
                let tile = Int(atlas.coveredTiles[k]), base = tile << 12
                var cache: [Int: [Int32]] = [:]
                for i in base..<(base + PaintAtlas.tileTexels) where atlas.triangle[i] >= 0 {
                    let texel = atlas.texel(i)
                    let list: [Int32]
                    if let known = cache[texel.triangle] { list = known } else {
                        let c = surface.triangles[texel.triangle]
                        var box = PaintBox()
                        box.include(surface.positions[Int(c.x)])
                        box.include(surface.positions[Int(c.y)])
                        box.include(surface.positions[Int(c.z)])
                        list = edges.near(box, radius)
                        cache[texel.triangle] = list
                    }
                    out[i] = saturate(sign * edges.curvature(at: texel.position, radius: radius, edges: list))
                }
            }
        case .occlusion:
            occlusion(into: field, radius: g.radius ?? extent * 0.1, rays: g.rays ?? 32)
        case .facing:
            let direction = normalized(g.direction ?? V3(0, 1, 0))
            each { saturate(dot(atlas.texel($0).normal, direction)) }
        case .height:
            let direction = normalized(g.direction ?? V3(0, 1, 0))
            var low = Float.infinity, high = -Float.infinity
            for p in surface.positions {
                low = min(low, dot(p, direction))
                high = max(high, dot(p, direction))
            }
            let span = max(high - low, 1e-9), floor = low
            each { saturate((dot(atlas.texel($0).position, direction) - floor) / span) }
        case .noise:
            let noise = FormNoise(kind: .fbm, seed: g.seed ?? 1, frequency: g.scale ?? 10, octaves: g.octaves ?? 4)
            each { saturate(0.5 + 0.5 * noise.value(atlas.texel($0).position)) }
        case .part:
            let part = Int32(g.part ?? 0)
            guard surface.parts.contains(part) else { throw ModelingError("\(place): the document covers no part \(part)") }
            each { surface.parts[Int(atlas.triangle[$0])] == part ? 1 : 0 }
        case .map:
            guard let texture = texture(g.map ?? "") else { throw ModelingError("\(place): no texture named \(g.map ?? "")") }
            let channel = ["r": 0, "g": 1, "b": 2, "a": 3][g.channel ?? "r"]!
            let base = texture.levels[0], lod = max(0, log2f(Float(max(base.width, base.height)) / Float(max(atlas.width, atlas.height))))
            each { texture.sample(atlas.texel($0).uv, lod: lod)[channel] }
        }
        return field
    }

    /// Ambient occlusion on a sparse grid of texels, filled in between from
    /// grid points that lie close by on the surface.
    private func occlusion(into field: PaintField, radius: Float, rays: Int) {
        let atlas = self.atlas, tree = self.tree
        let step = max(1, (max(atlas.width, atlas.height) + 511) / 512)
        let gw = (atlas.width + step - 1) / step + 1, gh = (atlas.height + step - 1) / step + 1
        let grid = PaintField(count: gw * gh, value: -1)
        let points = UnsafeMutableBufferPointer<V3>.allocate(capacity: gw * gh)
        points.initialize(repeating: .zero)
        defer { points.deallocate() }
        nonisolated(unsafe) let g = grid.values, at = points, out = field.values
        let directions = (0..<rays).map { k -> V3 in
            let s = (Float(k) + 0.5) / Float(rays), a = Float(k) * 2.39996323
            return V3(cosf(a) * s.squareRoot(), sinf(a) * s.squareRoot(), (1 - s).squareRoot())
        }
        TextureWork.rows(gh, threads: threads) { gy in
            for gx in 0..<gw {
                let x = min(atlas.width - 1, gx * step), y = min(atlas.height - 1, gy * step), i = atlas.index(x, y)
                guard atlas.triangle[i] >= 0 else { continue }
                let texel = atlas.texel(i), n = texel.normal
                let u = normalized(cross(abs(n.x) < 0.8 ? V3(1, 0, 0) : V3(0, 1, 0), n)), w = cross(n, u)
                let epsilon = max(radius * 1e-3, atlas.texelMeters[texel.triangle] * 0.5)
                let start = texel.position + n * epsilon
                // Turn the pattern by a fixed amount per grid point, so its rings do not line up.
                let turn = Float(UInt32(truncatingIfNeeded: gx &* 73_856_093 ^ gy &* 19_349_663) % 1024) / 1024 * 2 * .pi
                let c = cosf(turn), s = sinf(turn)
                var hidden = 0
                for d in directions {
                    let dx = d.x * c - d.y * s, dy = d.x * s + d.y * c
                    if tree.blocks(from: start, to: start + (u * dx + w * dy + n * d.z) * radius, margin: 1e-6) { hidden += 1 }
                }
                g[gy * gw + gx] = Float(hidden) / Float(rays)
                at[gy * gw + gx] = texel.position
            }
        }
        TextureWork.rows(atlas.coveredTiles.count, threads: threads) { k in
            let base = Int(atlas.coveredTiles[k]) << 12
            for i in base..<(base + PaintAtlas.tileTexels) where atlas.triangle[i] >= 0 {
                let (x, y) = atlas.coordinates(i), texel = atlas.texel(i)
                let reach = Float(step) * 2.5 * max(atlas.texelMeters[texel.triangle], 1e-9)
                let fx = Float(x) / Float(step), fy = Float(y) / Float(step)
                let x0 = Int(fx), y0 = Int(fy), tx = fx - Float(x0), ty = fy - Float(y0)
                var sum: Float = 0, weight: Float = 0
                for (dx, dy, wt) in [(0, 0, (1 - tx) * (1 - ty)), (1, 0, tx * (1 - ty)), (0, 1, (1 - tx) * ty), (1, 1, tx * ty)] {
                    let j = (y0 + dy) * gw + x0 + dx
                    guard x0 + dx < gw, y0 + dy < gh, g[j] >= 0, length(at[j] - texel.position) <= reach else { continue }
                    sum += g[j] * (wt + 1e-4)
                    weight += wt + 1e-4
                }
                if weight > 0 { out[i] = sum / weight; continue }
                // No grid point of this chart nearby: trace this texel itself.
                let n = texel.normal
                let u = normalized(cross(abs(n.x) < 0.8 ? V3(1, 0, 0) : V3(0, 1, 0), n)), w = cross(n, u)
                let start = texel.position + n * max(radius * 1e-3, atlas.texelMeters[texel.triangle] * 0.5)
                var hidden = 0
                for d in directions where tree.blocks(from: start, to: start + (u * d.x + w * d.y + n * d.z) * radius, margin: 1e-6) { hidden += 1 }
                out[i] = Float(hidden) / Float(rays)
            }
        }
    }

    /// Spread covered values over the whole image, then soften with three
    /// box passes each way, which come close to a Gaussian of the given size.
    private func soften(_ field: PaintField, texels: Float) {
        let atlas = self.atlas, w = atlas.width, h = atlas.height
        let half = max(1, Int((texels * 0.5).rounded()))
        let image = UnsafeMutableBufferPointer<Float>.allocate(capacity: w * h)
        defer { image.deallocate() }
        nonisolated(unsafe) let img = image, values = field.values
        TextureWork.rows(h, threads: threads) { y in
            for x in 0..<w {
                let s = atlas.source[atlas.index(x, y)]
                img[y * w + x] = s >= 0 ? values[Int(s)] : 0
            }
        }
        func pass(count: Int, length: Int, at: @escaping @Sendable (Int, Int) -> Int) {
            TextureWork.rows(count, threads: threads) { line in
                var row = [Float](repeating: 0, count: length), out = row
                for k in 0..<3 {
                    for i in 0..<length { row[i] = k == 0 ? img[at(line, i)] : out[i] }
                    var sum: Float = 0
                    for i in -half...half { sum += row[min(length - 1, max(0, i))] }
                    for i in 0..<length {
                        out[i] = sum / Float(2 * half + 1)
                        sum += row[min(length - 1, i + half + 1)] - row[max(0, i - half)]
                    }
                }
                for i in 0..<length { img[at(line, i)] = out[i] }
            }
        }
        pass(count: h, length: w) { y, x in y * w + x }
        pass(count: w, length: h) { x, y in y * w + x }
        TextureWork.rows(atlas.coveredTiles.count, threads: threads) { k in
            let base = Int(atlas.coveredTiles[k]) << 12
            for i in base..<(base + PaintAtlas.tileTexels) where atlas.triangle[i] >= 0 {
                let (x, y) = atlas.coordinates(i)
                values[i] = img[y * w + x]
            }
        }
    }
}
