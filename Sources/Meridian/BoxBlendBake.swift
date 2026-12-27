import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// A blended box projection or forked bark written into maps of a part's
/// own, for files and renderers that only read coordinates. The part is
/// unwrapped into one layout with no overlaps, and each texel of the layout
/// reads the source maps the way the renderers do at that point of the
/// surface. The result carries no lines where the projections turn, or a
/// slip where a fork's two sets ease into one, because the blend it was read
/// from has none.
struct BoxBlendBake {
    /// The largest layout, in texels on a side. The layout is sized to keep
    /// the projection's texel density, up to this.
    static let largest = 2048
    static let smallest = 256

    /// What a draw needs baked: a blended box projection, or forked bark's
    /// two sets of coordinates.
    enum Request: Hashable, Sendable {
        case box(BoxBlend)
        case fork
    }

    /// The bake this draw needs. Nil for a draw whose coordinates alone are
    /// all it reads.
    static func request(for draw: Draw) -> Request? {
        guard draw.mesh.topology.strandColumns == 0 else { return nil }
        if let blend = draw.material.boxBlend { return .box(blend) }
        guard draw.material.forked, draw.mesh.vertices.contains(where: { $0.liquid != .zero }) else { return nil }
        return .fork
    }

    /// The same part, unwrapped, with baked maps and no blend or fork. Nil
    /// for a part whose projection does not blend and whose vertices carry no
    /// fork, or whose mesh cannot be unwrapped.
    static func baked(_ draw: Draw) -> (draw: Draw, maps: [(Texture2D, String)])? {
        guard let request = Self.request(for: draw) else { return nil }
        return BoxBlendBakeCache.shared.baked(draw, request)
    }

    /// Texels on a side that keep the projection's density over `area`, given
    /// the share of the layout that charts cover.
    static func resolution(_ material: Material, blend: BoxBlend, area: Float, coverage: Float = 0.4) -> Int {
        let maps = material.projectionMaps.compactMap { $0 }
        let density = maps.map { map in
            max(Float(map.levels[0].width) * (blend.u * blend.u).sum().squareRoot(),
                Float(map.levels[0].height) * (blend.v * blend.v).sum().squareRoot())
        }.max() ?? 0
        return resolution(area: area, density: density, coverage: coverage)
    }

    /// Texels on a side that keep the density of the mesh's own maps over
    /// `area`, given the share of the layout that charts cover.
    static func resolution(_ material: Material, mesh: Mesh, area: Float, coverage: Float = 0.4) -> Int {
        let maps = material.projectionMaps.compactMap { $0 }
        let gradient = gradients(mesh)
        let density = maps.map { map in
            max(Float(map.levels[0].width) * gradient.u, Float(map.levels[0].height) * gradient.v)
        }.max() ?? 0
        return resolution(area: area, density: density, coverage: coverage)
    }

    static func resolution(area: Float, density: Float, coverage: Float) -> Int {
        let wanted = (max(0, area) / coverage).squareRoot() * density
        var size = smallest
        while size < largest && Float(size) < wanted { size *= 2 }
        return size
    }

    /// Root mean square growth of the mesh's texture coordinates, in repeats
    /// per metre, over its surface. A forked triangle reads both sets, so its
    /// steeper set sets the density.
    private static func gradients(_ mesh: Mesh) -> (u: Float, v: Float) {
        var area: Float = 0, u2: Float = 0, v2: Float = 0
        let vertices = mesh.vertices, indices = mesh.indices
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = vertices[Int(indices[i])], b = vertices[Int(indices[i + 1])], c = vertices[Int(indices[i + 2])]
            let ab = b.position - a.position, ac = c.position - a.position
            let doubleArea = length(cross(ab, ac))
            guard doubleArea > 0 else { continue }
            let fa = a.fork.sets(a.uv), fb = b.fork.sets(b.uv), fc = c.fork.sets(c.uv)
            func slope(_ p: V2, _ q: V2, _ r: V2) -> (u: Float, v: Float)? {
                let s = q - p, t = r - p
                let det = s.x * t.y - s.y * t.x
                guard det != 0 else { return nil }
                let along = (ab * t.y - ac * s.y) / det, down = (ac * s.x - ab * t.x) / det
                let span = abs(det) / doubleArea
                return (length(down) * span, length(along) * span)
            }
            guard let one = slope(fa.first, fb.first, fc.first),
                  let two = slope(fa.second, fb.second, fc.second) else { continue }
            let n = cross(ab, ac), squared = dot(n, n)
            let ds = squared > 0 ? cross(ac, n) / squared : .zero, dt = squared > 0 ? cross(n, ab) / squared : .zero
            let dw = length(ds * (b.fork.weight - a.fork.weight) + dt * (c.fork.weight - a.fork.weight))
            let dx = max(abs(a.fork.difference.x), abs(b.fork.difference.x), abs(c.fork.difference.x))
            let dy = max(abs(a.fork.difference.y), abs(b.fork.difference.y), abs(c.fork.difference.y))
            let weight = doubleArea * 0.5
            let du = max(one.u, two.u) + dx * dw, dv = max(one.v, two.v) + dy * dw
            area += weight
            u2 += weight * du * du
            v2 += weight * dv * dv
        }
        guard area > 0 else { return (0, 0) }
        return ((u2 / area).squareRoot(), (v2 / area).squareRoot())
    }

    /// The two ways the renderers read a surface, box blend or fork, so a
    /// bake can read the maps the same way whichever it was given.
    private enum Taps {
        case box(BoxTaps)
        case fork(ForkTaps)

        func sample(_ map: Texture2D) -> V4 {
            switch self {
            case .box(let taps): return taps.sample(map)
            case .fork(let taps): return taps.sample(map)
            }
        }

        func mapped(_ map: Texture2D, around n: V3) -> (normal: V3, encoded: V3) {
            switch self {
            case .box(let taps): return taps.mapped(map, around: n)
            case .fork(let taps): return taps.mapped(map, around: n)
            }
        }
    }

    fileprivate static func make(_ draw: Draw, _ request: Request) -> (draw: Draw, maps: [(Texture2D, String)])? {
        // Work in the draw's scaled local space, where the blend's axes live.
        let scaled = draw.mesh.applyingTransform(scale: draw.scale, pitch: 0, roll: 0)
        var area: Float = 0
        let source = scaled.vertices, indices = scaled.indices
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = source[Int(indices[i])].position
            area += 0.5 * length(cross(source[Int(indices[i + 1])].position - a, source[Int(indices[i + 2])].position - a))
        }
        let size: Int
        let forked: Bool
        switch request {
        case .box(let blend):
            size = resolution(draw.material, blend: blend, area: area)
            forked = false
        case .fork:
            size = resolution(draw.material, mesh: scaled, area: area)
            forked = true
        }
        // Charts of faces within 40 degrees of one direction, each seen along
        // it: a little stretch costs a bake nothing, and a conformal solve
        // over a million triangles costs most of a minute.
        let options = MeshUnwrapOptions(angle: 40, maximumStretch: 1.6, resolution: size, margin: 4, projected: true)
        guard let layout = try? scaled.uvUnwrapped(options) else { return nil }
        let mesh = layout.mesh
        let bake = Raster(mesh, size: size)
        let local = Draw(mesh: mesh, material: draw.material, offset: .zero)
        let m = draw.material
        var material = m
        material.boxBlend = nil
        material.forked = false
        var maps: [(Texture2D, String)] = []
        func put(_ map: Texture2D?, _ name: String, _ read: (Taps, Raster.Point, Texture2D) -> V4) -> Texture2D? {
            guard let map else { return nil }
            let texture = bake.texture { point in
                let taps: Taps
                switch request {
                case .box(let blend):
                    taps = .box(BoxTaps(blend, draw: local, position: point.position, normal: point.normal,
                                        dx: point.across, dy: point.down))
                case .fork:
                    let i = point.triangle * 3
                    let a = source[Int(indices[i])], b = source[Int(indices[i + 1])], c = source[Int(indices[i + 2])]
                    let w = point.weights
                    taps = .fork(ForkTaps(a, b, c, ab: b.position - a.position, ac: c.position - a.position,
                                          at: V3(1 - w.x - w.y, w.x, w.y), dx: point.across, dy: point.down))
                }
                return read(taps, point, map)
            }
            maps.append((texture, name))
            return texture
        }
        material.albedo = put(m.albedo, "color") { taps, _, map in taps.sample(map) }
        if forked, let normalMap = m.normalMap {
            let texture = Self.forkNormalMap(normalMap, source: scaled, raster: bake)
            maps.append((texture, "normal"))
            material.normalMap = texture
        } else {
            material.normalMap = put(m.normalMap, "normal") { taps, point, map in
                let (mapped, encoded) = taps.mapped(map, around: point.normal)
                // Back into the layout's own tangent frame, as the renderers turn
                // a charted texel on to the surface. The texel keeps the mean
                // length of the texels it mixes, which roughness filtering reads.
                let m = Self.encodeNormal(mapped, length: 2 * encoded.z - 1, around: point.normal,
                                          tangent: point.tangent, bitangent: point.bitangent)
                return V4(m * 0.5 + V3(repeating: 0.5), 1)
            }
        }
        material.orm = put(m.orm, "orm") { taps, _, map in taps.sample(map) }
        material.emissionMap = put(m.emissionMap, "emission") { taps, _, map in taps.sample(map) }
        material.opacityMap = put(m.opacityMap, "opacity") { taps, _, map in taps.sample(map) }
        material.transmissionMap = put(m.transmissionMap, "transmission") { taps, _, map in taps.sample(map) }
        var vertices = mesh.vertices
        if forked || m.forked {
            for i in vertices.indices { vertices[i].liquid = .zero }
        }
        let baked = Mesh(deforming: mesh, vertices: vertices)
        let result = Draw(mesh: baked, material: material, offset: draw.offset, yaw: draw.yaw)
        return (result, maps)
    }

    /// Packs a surface-space normal into a triangle's layout tangent frame,
    /// scaled by `span` so roughness filtering reads the same mean length.
    @inline(__always)
    private static func encodeNormal(_ mapped: V3, length span: Float, around n: V3,
                                     tangent: V3, bitangent: V3) -> V3 {
        let projected = tangent - n * dot(n, tangent)
        guard dot(projected, projected) > 0 else { return V3(0, 0, span) }
        let t = normalized(projected)
        guard t.x.isFinite else { return V3(0, 0, span) }
        let b = cross(n, t)
        let hand: Float = dot(b, bitangent) < 0 ? -1 : 1
        return V3(dot(mapped, t), dot(mapped, b) * hand, dot(mapped, n)) * span
    }

    /// Bakes a forked mesh's normal map without splitting extra charts. Margin
    /// texels extrapolated far past a sliver are clamped back to the triangle,
    /// and texels in the 2×2 bilinear footprint of mismatched forked triangles
    /// are tuned with a bounded least-squares pass so filtering across a shared
    /// edge whose source tangent frame turns does not bleed the neighbour in.
    private static func forkNormalMap(_ map: Texture2D, source: Mesh, raster: Raster) -> Texture2D {
        let srcVertices = source.vertices, srcIndices = source.indices
        let layoutVertices = raster.mesh.vertices, layoutIndices = raster.mesh.indices
        let size = raster.size, scale = Float(size), step = 1 / scale
        return raster.texture({ point in
            let i = point.triangle * 3
            let a = srcVertices[Int(srcIndices[i])], b = srcVertices[Int(srcIndices[i + 1])], c = srcVertices[Int(srcIndices[i + 2])]
            var w = point.weights, first = 1 - w.x - w.y, n = point.normal
            let isForked = a.liquid != .zero || b.liquid != .zero || c.liquid != .zero
            if isForked && (min(first, w.x, w.y) < -1e-5) {
                let raw = a.normal * first + b.normal * w.x + c.normal * w.y
                let centerSum = a.normal + b.normal + c.normal
                let center = centerSum == .zero ? V3(0, 1, 0) : normalized(centerSum)
                let rawLen = length(raw)
                if min(first, w.x, w.y) < -0.5 || !(rawLen > 1e-6) || dot(raw, center) <= 0.5 * rawLen {
                    let fa = layoutVertices[Int(layoutIndices[i])], fb = layoutVertices[Int(layoutIndices[i + 1])]
                    let fc = layoutVertices[Int(layoutIndices[i + 2])]
                    let o = V2(Float(point.index % size), Float(point.index / size))
                    w = Raster.closestBarycentric(o, fa.uv * scale - 0.5, fb.uv * scale - 0.5, fc.uv * scale - 0.5)
                    first = 1 - w.x - w.y
                    let clamped = a.normal * first + b.normal * w.x + c.normal * w.y
                    n = clamped == .zero ? V3(0, 1, 0) : normalized(clamped)
                }
            }
            let taps = ForkTaps(a, b, c, ab: b.position - a.position, ac: c.position - a.position,
                                at: V3(first, w.x, w.y), dx: point.across, dy: point.down)
            let (mapped, encoded) = taps.mapped(map, around: n)
            let m = encodeNormal(mapped, length: 2 * encoded.z - 1, around: n,
                                 tangent: point.tangent, bitangent: point.bitangent)
            return V4(m * 0.5 + V3(repeating: 0.5), 1)
        }, refine: { pixels in
            let triCount = layoutIndices.count / 3
            @inline(__always) func stencil(_ uv: V2) -> (SIMD4<Int32>, V4) {
                let p = uv * scale - 0.5
                let x0 = Int(floorf(p.x)), y0 = Int(floorf(p.y))
                let tx = p.x - Float(x0), ty = p.y - Float(y0)
                let l = ((x0 % size) + size) % size, r = (l + 1) % size
                let t = ((y0 % size) + size) % size, b = (t + 1) % size
                return (SIMD4(Int32(t * size + l), Int32(t * size + r), Int32(b * size + l), Int32(b * size + r)),
                        V4((1 - tx) * (1 - ty), tx * (1 - ty), (1 - tx) * ty, tx * ty))
            }
            @inline(__always) func unpack(_ p: V4) -> V3 {
                V3(p.x, p.y, p.z) * 2 - V3(repeating: 1)
            }
            /// What a filtered lookup of the current pixels gives.
            @inline(__always) func blend(_ st: SIMD4<Int32>, _ wt: V4) -> V3 {
                var sum = unpack(pixels[Int(st[0])]) * wt[0]
                for q in 1..<4 { sum += unpack(pixels[Int(st[q])]) * wt[q] }
                return sum
            }
            @inline(__always) func target(_ tri: Int, _ bary: V3) -> (m: V3, uv: V2) {
                let i = tri * 3
                let a = srcVertices[Int(srcIndices[i])], b = srcVertices[Int(srcIndices[i + 1])], c = srcVertices[Int(srcIndices[i + 2])]
                let fa = layoutVertices[Int(layoutIndices[i])], fb = layoutVertices[Int(layoutIndices[i + 1])]
                let fc = layoutVertices[Int(layoutIndices[i + 2])]
                let raw = a.normal * bary.x + b.normal * bary.y + c.normal * bary.z
                let n = raw == .zero ? V3(0, 1, 0) : normalized(raw)
                let (tg, bt) = raster.frame(of: tri)
                let taps = ForkTaps(a, b, c, ab: b.position - a.position, ac: c.position - a.position,
                                    at: bary, dx: tg * step, dy: bt * step)
                let (mapped, encoded) = taps.mapped(map, around: n)
                return (encodeNormal(mapped, length: 2 * encoded.z - 1, around: n, tangent: tg, bitangent: bt),
                        fa.uv * bary.x + fb.uv * bary.y + fc.uv * bary.z)
            }
            let center = V3(repeating: 1.0 / 3)
            let triggerCosine: Float = 0.99995
            var active = [Bool](repeating: false, count: triCount)
            var freeIndex: [Int32: Int] = [:]
            var freeTexels: [Int] = []
            for tri in 0..<triCount {
                let i = tri * 3
                let a = srcVertices[Int(srcIndices[i])], b = srcVertices[Int(srcIndices[i + 1])], c = srcVertices[Int(srcIndices[i + 2])]
                guard a.liquid != .zero || b.liquid != .zero || c.liquid != .zero else { continue }
                let (tg, bt) = raster.frame(of: tri)
                guard tg != .zero || bt != .zero else { continue }
                let uv = (layoutVertices[Int(layoutIndices[i])].uv
                          + layoutVertices[Int(layoutIndices[i + 1])].uv
                          + layoutVertices[Int(layoutIndices[i + 2])].uv) / 3
                let (st, wt) = stencil(uv)
                var allOwned = true, straddles = false
                for q in 0..<4 {
                    let k = Int(st[q])
                    let owner = raster.ownerOf(k)
                    if owner < 0 { allOwned = false; break }
                    if wt[q] > 1e-5 && (owner != Int32(tri) || !raster.isInside(k)) { straddles = true }
                }
                guard allOwned, straddles else { continue }
                let wanted = target(tri, center).m
                let current = blend(st, wt)
                let curLen = length(current), wantLen = length(wanted)
                if curLen > 0 && wantLen > 0 && dot(current, wanted) / (curLen * wantLen) >= triggerCosine { continue }
                active[tri] = true
                for q in 0..<4 where wt[q] > 1e-5 {
                    let key = st[q]
                    if freeIndex[key] == nil {
                        freeIndex[key] = freeTexels.count
                        freeTexels.append(Int(key))
                    }
                }
            }
            guard !freeTexels.isEmpty else { return }

            // Symmetric seven-point interior quadrature keeps the whole triangle
            // accurate instead of overfitting centroids alone, and covers
            // neighbouring triangles sharing those texels so they do not drift.
            let quadrature: [(V3, Float)] = [
                (center, 0.4),
                (V3(0.6, 0.2, 0.2), 0.1), (V3(0.2, 0.6, 0.2), 0.1), (V3(0.2, 0.2, 0.6), 0.1),
                (V3(0.45, 0.45, 0.1), 0.1), (V3(0.45, 0.1, 0.45), 0.1), (V3(0.1, 0.45, 0.45), 0.1),
            ]
            struct Constraint { var st: SIMD4<Int32>; var wt: V4; var target: V3; var alpha: Float }
            var constraints: [Constraint] = []
            constraints.reserveCapacity(freeTexels.count * 7)
            for tri in 0..<triCount {
                let (tg, bt) = raster.frame(of: tri)
                guard tg != .zero || bt != .zero else { continue }
                var touches = active[tri]
                if !touches {
                    let i = tri * 3
                    let uv = (layoutVertices[Int(layoutIndices[i])].uv
                              + layoutVertices[Int(layoutIndices[i + 1])].uv
                              + layoutVertices[Int(layoutIndices[i + 2])].uv) / 3
                    let (st, wt) = stencil(uv)
                    for q in 0..<4 where wt[q] > 1e-5 && freeIndex[st[q]] != nil {
                        touches = true
                        break
                    }
                }
                guard touches else { continue }
                for (bary, alpha) in quadrature {
                    let wanted = target(tri, bary)
                    let (st, wt) = stencil(wanted.uv)
                    guard raster.ownerOf(Int(st[0])) >= 0 && raster.ownerOf(Int(st[1])) >= 0
                            && raster.ownerOf(Int(st[2])) >= 0 && raster.ownerOf(Int(st[3])) >= 0 else { continue }
                    constraints.append(Constraint(st: st, wt: wt, target: wanted.m, alpha: alpha))
                }
            }
            let count = freeTexels.count
            var incidence = [[(Int, Float)]](repeating: [], count: count)
            for (ci, con) in constraints.enumerated() {
                for q in 0..<4 where con.wt[q] > 0 {
                    if let li = freeIndex[con.st[q]] { incidence[li].append((ci, con.wt[q])) }
                }
            }
            let initial = freeTexels.map { unpack(pixels[$0]) }
            var solved = initial
            var residual = constraints.map { blend($0.st, $0.wt) - $0.target }
            let interiorDamping: Float = 0.02, marginDamping: Float = 0.001
            let maxShift = 20 * Float.pi / 180
            let minCosine = cosf(maxShift), maxSine = sinf(maxShift)
            for _ in 0..<16 {
                for li in 0..<count {
                    let damping = raster.isInside(freeTexels[li]) ? interiorDamping : marginDamping
                    var numerator = (initial[li] - solved[li]) * damping
                    var denominator = damping
                    for (ci, w) in incidence[li] {
                        let aw = constraints[ci].alpha * w
                        numerator -= residual[ci] * aw
                        denominator += aw * w
                    }
                    guard denominator > 1e-12 else { continue }
                    var next = solved[li] + numerator / denominator
                    next.z = max(0.05, next.z)
                    let origLen = length(initial[li]), safeOrig = max(0.05, origLen)
                    let origDir = origLen > 1e-6 ? initial[li] / origLen : V3(0, 0, 1)
                    let nextLen = length(next)
                    if nextLen > 1e-6 {
                        var dir = next / nextLen
                        let cosine = dot(dir, origDir)
                        if cosine < minCosine {
                            let perp = dir - origDir * cosine
                            let perpLen = length(perp)
                            if perpLen > 1e-6 { dir = origDir * minCosine + (perp / perpLen) * maxSine }
                        }
                        let clampedLen = min(1, max(safeOrig * 0.8, min(safeOrig * 1.2, nextLen)))
                        next = dir * clampedLen
                    }
                    let delta = next - solved[li]
                    if dot(delta, delta) > 0 {
                        solved[li] = next
                        for (ci, w) in incidence[li] { residual[ci] += delta * w }
                    }
                }
            }
            for li in 0..<count {
                pixels[freeTexels[li]] = V4(solved[li] * 0.5 + V3(repeating: 0.5), 1)
            }
        })
    }

    /// Which triangle covers each texel's center, and where in it.
    struct Raster {
        struct Point {
            let position, normal: V3
            /// One texel's step along the surface, across and down the layout.
            let across, down: V3
            /// The way the layout's coordinates grow over the triangle.
            let tangent, bitangent: V3
            /// The source triangle and the second and third corners' shares.
            let triangle: Int
            let weights: V2
            let index: Int
        }

        let size: Int
        let mesh: Mesh
        private let owner: [Int32]
        private let weights: [V2]
        /// Per triangle: the surface's change with each coordinate.
        private let frames: [(V3, V3)]

        /// Texels past a triangle's edge that still read from it.
        static let reach: Float = 2

        /// Closest point on the triangle `(a, b, c)` to `p`, returned as the
        /// second and third corners' barycentric shares.
        @inline(__always)
        static func closestBarycentric(_ p: V2, _ a: V2, _ b: V2, _ c: V2) -> V2 {
            let ab = b - a, ac = c - a, ap = p - a
            let d1 = ab.x * ap.x + ab.y * ap.y, d2 = ac.x * ap.x + ac.y * ap.y
            if d1 <= 0 && d2 <= 0 { return .zero }
            let bp = p - b, d3 = ab.x * bp.x + ab.y * bp.y, d4 = ac.x * bp.x + ac.y * bp.y
            if d3 >= 0 && d4 <= d3 { return V2(1, 0) }
            let vc = d1 * d4 - d3 * d2
            if vc <= 0 && d1 >= 0 && d3 <= 0 { return V2(d1 / (d1 - d3), 0) }
            let cp = p - c, d5 = ab.x * cp.x + ab.y * cp.y, d6 = ac.x * cp.x + ac.y * cp.y
            if d6 >= 0 && d5 <= d6 { return V2(0, 1) }
            let vb = d5 * d2 - d1 * d6
            if vb <= 0 && d2 >= 0 && d6 <= 0 { return V2(0, d2 / (d2 - d6)) }
            let va = d3 * d6 - d5 * d4
            if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
                let w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
                return V2(1 - w, w)
            }
            let inverse = 1 / (va + vb + vc)
            return V2(vb * inverse, vc * inverse)
        }

        @inline(__always) func ownerOf(_ index: Int) -> Int32 { owner[index] }
        @inline(__always) func isInside(_ index: Int) -> Bool {
            let w = weights[index]
            return w.x >= -1e-5 && w.y >= -1e-5 && w.x + w.y <= 1.00001
        }
        @inline(__always) func frame(of triangle: Int) -> (V3, V3) { frames[triangle] }

        /// Distance from `o` to the segment from `a` to `b`.
        private static func gap(_ o: V2, _ a: V2, _ b: V2) -> Float {
            let ab = b - a, t = max(0, min(1, ((o - a) * ab).sum() / max((ab * ab).sum(), 1e-12)))
            let d = o - (a + ab * t)
            return (d * d).sum().squareRoot()
        }

        init(_ mesh: Mesh, size: Int) {
            self.mesh = mesh
            self.size = size
            var owner = [Int32](repeating: -1, count: size * size)
            var weights = [V2](repeating: .zero, count: size * size)
            var distance = [Float](repeating: .infinity, count: size * size)
            var frames: [(V3, V3)] = []
            let v = mesh.vertices, indices = mesh.indices
            frames.reserveCapacity(indices.count / 3)
            let scale = Float(size)
            for i in stride(from: 0, to: indices.count, by: 3) {
                let a = v[Int(indices[i])], b = v[Int(indices[i + 1])], c = v[Int(indices[i + 2])]
                let s = b.uv - a.uv, t = c.uv - a.uv
                let det = s.x * t.y - s.y * t.x
                let ab = b.position - a.position, ac = c.position - a.position
                frames.append(det == 0 ? (.zero, .zero) : ((ab * t.y - ac * s.y) / det, (ac * s.x - ab * t.x) / det))
                // Texel centers sit at half steps. Texels a little outside
                // the triangle read the surface it would reach there, so a
                // chart's edge filters into values that continue it rather
                // than into a copy of its border.
                let p = a.uv * scale - 0.5, q = b.uv * scale - 0.5, r = c.uv * scale - 0.5
                let u = q - p, w = r - p, area = u.x * w.y - u.y * w.x
                guard abs(area) > 1e-12 else { continue }
                let x0 = max(0, Int(ceilf(min(p.x, q.x, r.x) - Self.reach)))
                let x1 = min(size - 1, Int(floorf(max(p.x, q.x, r.x) + Self.reach)))
                let y0 = max(0, Int(ceilf(min(p.y, q.y, r.y) - Self.reach)))
                let y1 = min(size - 1, Int(floorf(max(p.y, q.y, r.y) + Self.reach)))
                guard x0 <= x1, y0 <= y1 else { continue }
                for y in y0...y1 {
                    for x in x0...x1 {
                        let o = V2(Float(x), Float(y)), d = o - p
                        let e = (d.x * w.y - d.y * w.x) / area, f = (u.x * d.y - u.y * d.x) / area
                        let index = y * size + x
                        let away: Float = e >= -1e-5 && f >= -1e-5 && e + f <= 1.00001 ? 0
                            : min(Self.gap(o, p, q), Self.gap(o, q, r), Self.gap(o, r, p))
                        guard away <= Self.reach, away < distance[index] else { continue }
                        distance[index] = away
                        owner[index] = Int32(i / 3)
                        weights[index] = V2(e, f)
                    }
                }
            }
            self.owner = owner
            self.weights = weights
            self.frames = frames
        }

        func point(_ index: Int) -> Point? {
            let triangle = Int(owner[index])
            guard triangle >= 0 else { return nil }
            let v = mesh.vertices, i = triangle * 3
            let a = v[Int(mesh.indices[i])], b = v[Int(mesh.indices[i + 1])], c = v[Int(mesh.indices[i + 2])]
            let w = weights[index], first = 1 - w.x - w.y
            let n = a.normal * first + b.normal * w.x + c.normal * w.y
            let (tangent, bitangent) = frames[triangle]
            let step = 1 / Float(size)
            return Point(position: a.position * first + b.position * w.x + c.position * w.y,
                         normal: n == .zero ? V3(0, 1, 0) : normalized(n),
                         across: tangent * step, down: bitangent * step, tangent: tangent, bitangent: bitangent,
                         triangle: triangle, weights: w, index: index)
        }

        /// Reads every covered texel, then spreads the charts' edges outwards
        /// and fills what is left with their mean, so filtering and smaller
        /// levels never pull in a colour from nowhere.
        func texture(_ read: (Point) -> V4, refine: ((inout [V4]) -> Void)? = nil) -> Texture2D {
            let count = size * size, size = self.size
            var pixels = [V4](repeating: .zero, count: count)
            var filled = owner.map { $0 >= 0 }
            pixels.withUnsafeMutableBufferPointer { out in
                // Rows are disjoint; concurrentPerform joins every worker before returning.
                nonisolated(unsafe) let out = out
                withoutActuallyEscaping(read) { read in
                    nonisolated(unsafe) let read = read
                    DispatchQueue.concurrentPerform(iterations: size) { y in
                        for x in 0..<size {
                            let index = y * size + x
                            if let point = point(index) { out[index] = read(point) }
                        }
                    }
                }
            }
            refine?(&pixels)
            var rest = filled.reduce(0) { $0 + ($1 ? 0 : 1) }
            if rest > 0 {
                // Only the uncovered texels beside filled ones can change this
                // round. Each such texel is read once, then its unfilled
                // neighbors become the next round's edge.
                var active: [Int] = []
                active.reserveCapacity(count / 8)
                var queued = [Bool](repeating: false, count: count)
                for y in 0..<size {
                    for x in 0..<size {
                        let index = y * size + x
                        guard !filled[index] else { continue }
                        var near = false
                        for dy in -1...1 where !near {
                            let row = y + dy
                            guard row >= 0, row < size else { continue }
                            for dx in -1...1 {
                                let column = x + dx
                                guard column >= 0, column < size else { continue }
                                if filled[row * size + column] { near = true; break }
                            }
                        }
                        if near {
                            queued[index] = true
                            active.append(index)
                        }
                    }
                }
                var round = 0
                while rest > 0 && round < 16 && !active.isEmpty {
                    round += 1
                    var next: [Int] = []
                    next.reserveCapacity(active.count * 2)
                    var grew: [Int] = []
                    grew.reserveCapacity(active.count)
                    for index in active {
                        let y = index / size, x = index % size
                        var sum = V4.zero, n: Float = 0
                        for dy in -1...1 {
                            let row = y + dy
                            guard row >= 0, row < size else { continue }
                            for dx in -1...1 {
                                let column = x + dx
                                guard column >= 0, column < size, filled[row * size + column] else { continue }
                                sum += pixels[row * size + column]
                                n += 1
                            }
                        }
                        if n > 0 {
                            pixels[index] = sum / n
                            grew.append(index)
                        }
                    }
                    for index in grew { filled[index] = true }
                    rest -= grew.count
                    for index in grew {
                        let y = index / size, x = index % size
                        for dy in -1...1 {
                            let row = y + dy
                            guard row >= 0, row < size else { continue }
                            for dx in -1...1 {
                                let column = x + dx
                                guard column >= 0, column < size else { continue }
                                let neighbor = row * size + column
                                guard !filled[neighbor], !queued[neighbor] else { continue }
                                queued[neighbor] = true
                                next.append(neighbor)
                            }
                        }
                    }
                    for index in active { queued[index] = false }
                    active = next
                }
            }
            if rest > 0 {
                var mean = V4.zero, n: Float = 0
                for i in 0..<count where filled[i] {
                    mean += pixels[i]
                    n += 1
                }
                if n > 0 { mean /= n }
                for i in 0..<count where !filled[i] { pixels[i] = mean }
            }
            // Every size is a power of two in range, so this cannot fail.
            return (try? Texture2D(width: size, height: size, pixels: pixels))!
        }
    }
}

/// Baked parts by mesh, scale, maps and projection, so a part that does not
/// change is baked once however many times it is exported or drawn.
final class BoxBlendBakeCache: @unchecked Sendable {
    static let shared = BoxBlendBakeCache()
    typealias Result = (draw: Draw, maps: [(Texture2D, String)])

    private struct Key: Hashable {
        let mesh: ObjectIdentifier
        let scale: V3
        let maps: [ObjectIdentifier?]
        let request: BoxBlendBake.Request
    }
    private struct Entry {
        // Keeping the sources alive keeps their identities from being reused.
        let mesh: Mesh
        let sources: [Texture2D?]
        /// Nil while a bake in the background is still running.
        var result: Result??
        var used: Int
    }

    private let lock = NSLock()
    private var entries = [Key: Entry]()
    private var clock = 0
    /// Few parts blend, and each bake holds a few full maps.
    private let most = 8

    private func key(_ draw: Draw, _ request: BoxBlendBake.Request) -> Key {
        let m = draw.material
        return Key(mesh: ObjectIdentifier(draw.mesh), scale: draw.scale,
                   maps: m.projectionMaps.map { $0.map(ObjectIdentifier.init) }, request: request)
    }

    /// The bake for this draw: from the cache, or made now.
    func baked(_ draw: Draw, _ request: BoxBlendBake.Request) -> Result? {
        let key = key(draw, request)
        lock.lock()
        if let found = lookup(key) {
            lock.unlock()
            return found.map { placed($0, as: draw) }
        }
        lock.unlock()
        let result = BoxBlendBake.make(draw, request)
        lock.lock()
        store(key, draw, result)
        lock.unlock()
        return result.map { placed($0, as: draw) }
    }

    /// The bake for this draw if it is ready. Otherwise starts it in the
    /// background, once, and returns nil until it is done.
    func ready(_ draw: Draw, _ request: BoxBlendBake.Request) -> Result? {
        let key = key(draw, request)
        lock.lock()
        defer { lock.unlock() }
        if let found = lookup(key) { return found.map { placed($0, as: draw) } }
        if entries[key] != nil { return nil }
        trim()
        let m = draw.material
        entries[key] = Entry(mesh: draw.mesh, sources: m.projectionMaps, result: nil, used: clock)
        DispatchQueue.global(qos: .utility).async {
            let result = BoxBlendBake.make(draw, request)
            self.lock.lock()
            self.store(key, draw, result)
            self.lock.unlock()
        }
        return nil
    }

    /// Under the lock. Nil when there is no finished entry.
    private func lookup(_ key: Key) -> Result?? {
        clock += 1
        guard var entry = entries[key], let result = entry.result else { return nil }
        entry.used = clock
        entries[key] = entry
        return .some(result)
    }

    /// Under the lock.
    private func store(_ key: Key, _ draw: Draw, _ result: Result?) {
        if entries[key] == nil { trim() }
        let m = draw.material
        entries[key] = Entry(mesh: draw.mesh, sources: m.projectionMaps, result: .some(result), used: clock)
    }

    /// Under the lock: room for one more, dropping the longest unused
    /// finished entry. A bake still running is never dropped.
    private func trim() {
        guard entries.count >= most,
              let oldest = entries.filter({ $0.value.result != nil }).min(by: { $0.value.used < $1.value.used })?.key else { return }
        entries[oldest] = nil
    }

    /// The same mesh and maps, carrying this draw's place and factors.
    private func placed(_ found: Result, as draw: Draw) -> Result {
        var material = draw.material
        material.albedo = found.draw.material.albedo
        material.normalMap = found.draw.material.normalMap
        material.orm = found.draw.material.orm
        material.emissionMap = found.draw.material.emissionMap
        material.opacityMap = found.draw.material.opacityMap
        material.transmissionMap = found.draw.material.transmissionMap
        material.boxBlend = nil
        material.forked = false
        var placed = Draw(mesh: found.draw.mesh, material: material, offset: draw.offset, yaw: draw.yaw)
        placed.irradiance = draw.irradiance
        placed.object = draw.object
        return (placed, found.maps)
    }
}

private extension Material {
    var projectionMaps: [Texture2D?] { [albedo, normalMap, orm, emissionMap, opacityMap, transmissionMap] }
}

@_spi(MeridianShaders) public extension RenderScene {
    /// Bakes, now, every blended or forked part that `Draw.coordinatesOnly`
    /// would otherwise wait on, for a capture that must show the settled view.
    func settleBakes() {
        for draw in allDraws {
            guard let request = BoxBlendBake.request(for: draw) else { continue }
            _ = BoxBlendBakeCache.shared.baked(draw, request)
        }
    }
}

@_spi(MeridianShaders) public extension Draw {
    /// This draw as a renderer that reads coordinates alone should take it.
    /// A part whose box projection blends or whose bark reads two sets of
    /// coordinates gets its baked layout and maps (`BoxBlendBake`), made in
    /// the background the first time it is asked for; until then, and for
    /// every other draw, the draw is returned as is.
    var coordinatesOnly: Draw {
        // The bake stands a fixed mesh in for the part, which a mesh being edited is not.
        guard !mesh.isLive, let request = BoxBlendBake.request(for: self) else { return self }
        return BoxBlendBakeCache.shared.ready(self, request)?.draw ?? self
    }
}
