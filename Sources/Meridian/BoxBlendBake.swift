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
        let maps = [material.albedo, material.normalMap, material.orm, material.emissionMap].compactMap { $0 }
        let density = maps.map { map in
            max(Float(map.levels[0].width) * (blend.u * blend.u).sum().squareRoot(),
                Float(map.levels[0].height) * (blend.v * blend.v).sum().squareRoot())
        }.max() ?? 0
        return resolution(area: area, density: density, coverage: coverage)
    }

    /// Texels on a side that keep the density of the mesh's own maps over
    /// `area`, given the share of the layout that charts cover.
    static func resolution(_ material: Material, mesh: Mesh, area: Float, coverage: Float = 0.4) -> Int {
        let maps = [material.albedo, material.normalMap, material.orm, material.emissionMap].compactMap { $0 }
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
        let baseOptions = MeshUnwrapOptions(angle: 40, maximumStretch: 1.6, resolution: size, margin: 4, projected: true)
        var options = baseOptions
        if forked, draw.material.normalMap != nil { options.seams = forkSeams(scaled, size: size, area: area) }
        guard let layout = (try? scaled.uvUnwrapped(options))
                ?? (options.seams.isEmpty ? nil : try? scaled.uvUnwrapped(baseOptions)) else { return nil }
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
        material.normalMap = put(m.normalMap, "normal") { taps, point, map in
            let (mapped, encoded) = taps.mapped(map, around: point.normal)
            // Back into the layout's own tangent frame, as the renderers turn
            // a charted texel on to the surface. The texel keeps the mean
            // length of the texels it mixes, which roughness filtering reads.
            let n = point.normal
            let t = normalized(point.tangent - n * dot(n, point.tangent))
            let b = cross(n, t)
            let hand: Float = dot(b, point.bitangent) < 0 ? -1 : 1
            let m = V3(dot(mapped, t), dot(mapped, b) * hand, dot(mapped, n)) * (2 * encoded.z - 1)
            return V4(m * 0.5 + V3(repeating: 0.5), 1)
        }
        material.orm = put(m.orm, "orm") { taps, _, map in taps.sample(map) }
        material.emissionMap = put(m.emissionMap, "emission") { taps, _, map in taps.sample(map) }
        var vertices = mesh.vertices
        if forked || m.forked {
            for i in vertices.indices { vertices[i].liquid = .zero }
        }
        let baked = Mesh(deforming: mesh, vertices: vertices)
        let result = Draw(mesh: baked, material: material, offset: draw.offset, yaw: draw.yaw)
        return (result, maps)
    }

    /// Isolates narrow forked triangles whose active normal-map tangent frame
    /// jumps sharply across a shared edge, so bilinear filtering in the baked
    /// normal map does not bleed an incompatible neighbour into their centre.
    private static func forkSeams(_ mesh: Mesh, size: Int, area: Float) -> [SIMD2<UInt32>] {
        let vertices = mesh.vertices, indices = mesh.indices
        let triCount = indices.count / 3
        guard triCount > 0, area > 0 else { return [] }
        let texelsPerMetre = Float(size) * (0.4 / area).squareRoot()
        struct Edge: Hashable { var a, b: SIMD3<UInt32> }
        @inline(__always) func key(_ p: V3) -> SIMD3<UInt32> { SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern) }
        @inline(__always) func before(_ a: SIMD3<UInt32>, _ b: SIMD3<UInt32>) -> Bool {
            a.x != b.x ? a.x < b.x : a.y != b.y ? a.y < b.y : a.z < b.z
        }
        struct Frame {
            var u1, v1, u2, v2, n: V3
            var minW, maxW: Float
            var narrow, forked: Bool
        }
        func tangent(_ ab: V3, _ ac: V3, _ p: V2, _ q: V2, _ r: V2) -> (V3, V3) {
            let s = q - p, t = r - p, det = s.x * t.y - s.y * t.x
            let sign: Float = det == 0 ? 0 : (det < 0 ? -1 : 1)
            return ((ab * t.y - ac * s.y) * sign, (ac * s.x - ab * t.x) * sign)
        }
        var frames: [Frame] = []
        frames.reserveCapacity(triCount)
        for t in 0..<triCount {
            let i = t * 3
            let a = vertices[Int(indices[i])], b = vertices[Int(indices[i + 1])], c = vertices[Int(indices[i + 2])]
            let forked = a.liquid != .zero || b.liquid != .zero || c.liquid != .zero
            let ab = b.position - a.position, ac = c.position - a.position
            let dbl = length(cross(ab, ac))
            let perim = length(ab) + length(ac) + length(c.position - b.position)
            let inradius = perim > 0 ? dbl / perim * texelsPerMetre : 0
            let fa = a.fork.sets(a.uv), fb = b.fork.sets(b.uv), fc = c.fork.sets(c.uv)
            let f1 = tangent(ab, ac, fa.first, fb.first, fc.first)
            let f2 = tangent(ab, ac, fa.second, fb.second, fc.second)
            let nSum = a.normal + b.normal + c.normal
            let n = nSum == .zero ? V3(0, 1, 0) : normalized(nSum)
            frames.append(Frame(u1: f1.0, v1: f1.1, u2: f2.0, v2: f2.1, n: n,
                                minW: min(a.fork.weight, b.fork.weight, c.fork.weight),
                                maxW: max(a.fork.weight, b.fork.weight, c.fork.weight),
                                narrow: inradius < 1.2, forked: forked))
        }
        func jumps(_ a: (V3, V3), _ b: (V3, V3), around n: V3) -> Bool {
            let pa = a.0 - n * dot(a.0, n), pb = b.0 - n * dot(b.0, n)
            let la = dot(pa, pa), lb = dot(pb, pb)
            guard la > 1e-20, lb > 1e-20 else { return la > 1e-20 || lb > 1e-20 }
            let ta = pa / la.squareRoot(), tb = pb / lb.squareRoot()
            if dot(ta, tb) < 0.88 { return true }
            return (dot(cross(n, ta), a.1) < 0) != (dot(cross(n, tb), b.1) < 0)
        }
        var seen: [Edge: Int] = [:]
        var isolate = [Bool](repeating: false, count: triCount)
        for t in 0..<triCount {
            let i = t * 3
            for e in 0..<3 {
                let kp = key(vertices[Int(indices[i + e])].position)
                let kq = key(vertices[Int(indices[i + (e + 1) % 3])].position)
                let edge = before(kq, kp) ? Edge(a: kq, b: kp) : Edge(a: kp, b: kq)
                guard let o = seen[edge] else { seen[edge] = t; continue }
                let ft = frames[t], fo = frames[o]
                guard ft.forked || fo.forked, ft.narrow || fo.narrow else { continue }
                let nSum = ft.n + fo.n
                let n = nSum == .zero ? ft.n : normalized(nSum)
                let tHas1 = !ft.forked || ft.minW < 0.95, oHas1 = !fo.forked || fo.minW < 0.95
                let tHas2 = !ft.forked || ft.maxW > 0.05, oHas2 = !fo.forked || fo.maxW > 0.05
                let kink = (tHas1 && oHas1 && jumps((ft.u1, ft.v1), (fo.u1, fo.v1), around: n))
                        || (tHas2 && oHas2 && jumps((ft.u2, ft.v2), (fo.u2, fo.v2), around: n))
                if kink {
                    if ft.narrow && ft.forked { isolate[t] = true }
                    if fo.narrow && fo.forked { isolate[o] = true }
                }
            }
        }
        var seams: [SIMD2<UInt32>] = []
        var added = Set<Edge>()
        for t in 0..<triCount where isolate[t] {
            let i = t * 3
            for e in 0..<3 {
                let ia = indices[i + e], ib = indices[i + (e + 1) % 3]
                let kp = key(vertices[Int(ia)].position), kq = key(vertices[Int(ib)].position)
                guard kp != kq else { continue }
                let edge = before(kq, kp) ? Edge(a: kq, b: kp) : Edge(a: kp, b: kq)
                if added.insert(edge).inserted { seams.append(SIMD2(ia, ib)) }
            }
        }
        return seams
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
        }

        let size: Int
        private let mesh: Mesh
        private let owner: [Int32]
        private let weights: [V2]
        /// Per triangle: the surface's change with each coordinate.
        private let frames: [(V3, V3)]

        /// Texels past a triangle's edge that still read from it.
        static let reach: Float = 2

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
                         triangle: triangle, weights: w)
        }

        /// Reads every covered texel, then spreads the charts' edges outwards
        /// and fills what is left with their mean, so filtering and smaller
        /// levels never pull in a colour from nowhere.
        func texture(_ read: (Point) -> V4) -> Texture2D {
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
                   maps: [m.albedo, m.normalMap, m.orm, m.emissionMap].map { $0.map(ObjectIdentifier.init) }, request: request)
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
        entries[key] = Entry(mesh: draw.mesh, sources: [m.albedo, m.normalMap, m.orm, m.emissionMap], result: nil, used: clock)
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
        entries[key] = Entry(mesh: draw.mesh, sources: [m.albedo, m.normalMap, m.orm, m.emissionMap], result: .some(result), used: clock)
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
        material.boxBlend = nil
        material.forked = false
        var placed = Draw(mesh: found.draw.mesh, material: material, offset: draw.offset, yaw: draw.yaw)
        placed.irradiance = draw.irradiance
        placed.object = draw.object
        return (placed, found.maps)
    }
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
        guard let request = BoxBlendBake.request(for: self) else { return self }
        return BoxBlendBakeCache.shared.ready(self, request)?.draw ?? self
    }
}
