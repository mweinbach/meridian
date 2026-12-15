import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// A blended box projection written into maps of a part's own, for files and
/// renderers that only read coordinates. The part is unwrapped into one
/// layout with no overlaps, and each texel of the layout reads the source
/// maps the way the renderers do at that point of the surface. The result
/// carries no lines where the projections turn, because the blend it was
/// read from has none.
struct BoxBlendBake {
    /// The largest layout, in texels on a side. The layout is sized to keep
    /// the projection's texel density, up to this.
    static let largest = 2048
    static let smallest = 256

    /// The same part, unwrapped, with baked maps and no blend. Nil for a part
    /// whose projection does not blend, or whose mesh cannot be unwrapped.
    static func baked(_ draw: Draw) -> (draw: Draw, maps: [(Texture2D, String)])? {
        guard let blend = draw.material.boxBlend, draw.mesh.topology.strandColumns == 0 else { return nil }
        return BoxBlendBakeCache.shared.baked(draw, blend)
    }

    /// Texels on a side that keep the projection's density over `area`, given
    /// the share of the layout that charts cover.
    static func resolution(_ material: Material, blend: BoxBlend, area: Float, coverage: Float = 0.4) -> Int {
        let maps = [material.albedo, material.normalMap, material.orm, material.emissionMap].compactMap { $0 }
        let density = maps.map { map in
            max(Float(map.levels[0].width) * (blend.u * blend.u).sum().squareRoot(),
                Float(map.levels[0].height) * (blend.v * blend.v).sum().squareRoot())
        }.max() ?? 0
        let wanted = (max(0, area) / coverage).squareRoot() * density
        var size = smallest
        while size < largest && Float(size) < wanted { size *= 2 }
        return size
    }

    fileprivate static func make(_ draw: Draw, _ blend: BoxBlend) -> (draw: Draw, maps: [(Texture2D, String)])? {
        // Work in the draw's scaled local space, where the blend's axes live.
        let scaled = draw.mesh.applyingTransform(scale: draw.scale, pitch: 0, roll: 0)
        var area: Float = 0
        let source = scaled.vertices, indices = scaled.indices
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = source[Int(indices[i])].position
            area += 0.5 * length(cross(source[Int(indices[i + 1])].position - a, source[Int(indices[i + 2])].position - a))
        }
        let size = resolution(draw.material, blend: blend, area: area)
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
        var maps: [(Texture2D, String)] = []
        func put(_ map: Texture2D?, _ name: String, _ read: (BoxTaps, Raster.Point, Texture2D) -> V4) -> Texture2D? {
            guard let map else { return nil }
            let texture = bake.texture { point in
                read(BoxTaps(blend, draw: local, position: point.position, normal: point.normal,
                             dx: point.across, dy: point.down), point, map)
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
        let result = Draw(mesh: mesh, material: material, offset: draw.offset, yaw: draw.yaw)
        return (result, maps)
    }

    /// Which triangle covers each texel's center, and where in it.
    struct Raster {
        struct Point {
            let position, normal: V3
            /// One texel's step along the surface, across and down the layout.
            let across, down: V3
            /// The way the layout's coordinates grow over the triangle.
            let tangent, bitangent: V3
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
                         across: tangent * step, down: bitangent * step, tangent: tangent, bitangent: bitangent)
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
            var round = 0
            while rest > 0 && round < 16 {
                round += 1
                var next = pixels, grew = filled
                for y in 0..<size {
                    for x in 0..<size where !filled[y * size + x] {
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
                            next[y * size + x] = sum / n
                            grew[y * size + x] = true
                            rest -= 1
                        }
                    }
                }
                pixels = next
                filled = grew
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
        let blend: BoxBlend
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

    private func key(_ draw: Draw, _ blend: BoxBlend) -> Key {
        let m = draw.material
        return Key(mesh: ObjectIdentifier(draw.mesh), scale: draw.scale,
                   maps: [m.albedo, m.normalMap, m.orm, m.emissionMap].map { $0.map(ObjectIdentifier.init) }, blend: blend)
    }

    /// The bake for this draw: from the cache, or made now.
    func baked(_ draw: Draw, _ blend: BoxBlend) -> Result? {
        let key = key(draw, blend)
        lock.lock()
        if let found = lookup(key) {
            lock.unlock()
            return found.map { placed($0, as: draw) }
        }
        lock.unlock()
        let result = BoxBlendBake.make(draw, blend)
        lock.lock()
        store(key, draw, result)
        lock.unlock()
        return result.map { placed($0, as: draw) }
    }

    /// The bake for this draw if it is ready. Otherwise starts it in the
    /// background, once, and returns nil until it is done.
    func ready(_ draw: Draw, _ blend: BoxBlend) -> Result? {
        let key = key(draw, blend)
        lock.lock()
        defer { lock.unlock() }
        if let found = lookup(key) { return found.map { placed($0, as: draw) } }
        if entries[key] != nil { return nil }
        trim()
        let m = draw.material
        entries[key] = Entry(mesh: draw.mesh, sources: [m.albedo, m.normalMap, m.orm, m.emissionMap], result: nil, used: clock)
        DispatchQueue.global(qos: .utility).async {
            let result = BoxBlendBake.make(draw, blend)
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
        var placed = Draw(mesh: found.draw.mesh, material: material, offset: draw.offset, yaw: draw.yaw)
        placed.irradiance = draw.irradiance
        placed.object = draw.object
        return (placed, found.maps)
    }
}

@_spi(MeridianShaders) public extension RenderScene {
    /// Bakes, now, every blended part that `Draw.coordinatesOnly` would
    /// otherwise wait on, for a capture that must show the settled view.
    func settleBakes() {
        for draw in allDraws {
            guard let blend = draw.material.boxBlend, draw.mesh.topology.strandColumns == 0 else { continue }
            _ = BoxBlendBakeCache.shared.baked(draw, blend)
        }
    }
}

@_spi(MeridianShaders) public extension Draw {
    /// This draw as a renderer that reads coordinates alone should take it.
    /// A part whose box projection blends gets its baked layout and maps
    /// (`BoxBlendBake`), made in the background the first time it is asked
    /// for; until then, and for every other draw, the draw is returned as is.
    var coordinatesOnly: Draw {
        guard let blend = material.boxBlend, mesh.topology.strandColumns == 0 else { return self }
        return BoxBlendBakeCache.shared.ready(self, blend)?.draw ?? self
    }
}
