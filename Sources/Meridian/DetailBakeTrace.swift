import Foundation

/// High-to-low baking: rays from the low model's cage meet the high model,
/// and what they find is written into the low model's texture layout.
public enum DetailBake {
    /// Called after each band of rows with the share done. Return false to cancel.
    public typealias Progress = @Sendable (Double) -> Bool

    /// Bake `options.maps` from the high parts onto the low parts' UVs.
    /// `cage`, when given, has one mesh per low part with the same vertices
    /// and triangles, moved outward; it replaces the automatic cage.
    public static func bake(high: [DetailBakePart], low: [DetailBakePart], options: DetailBakeOptions,
                            cage: [Mesh]? = nil, progress: Progress? = nil) throws -> DetailBakeResult {
        let clock = ContinuousClock(), start = clock.now
        func seconds(since t: ContinuousClock.Instant) -> Double {
            let d = clock.now - t
            return Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
        }
        try options.validate()
        let highSurface = try DetailBakeSurface(high, side: "high"), lowSurface = try DetailBakeSurface(low, side: "low")
        let groups = try DetailBakeGroups(high: highSurface, low: lowSurface, match: options.match,
                                          matchedOcclusion: options.matchedOcclusion)
        var report = DetailBakeReport(width: options.width, height: options.height, samples: options.samples)
        report.highTriangles = highSurface.triangles.count
        report.lowTriangles = lowSurface.triangles.count
        report.seconds.prepare = seconds(since: start)
        var mark = clock.now
        let cageField = try DetailBakeCage(high: highSurface, low: lowSurface, groups: groups, options: options, explicit: cage)
        report.cageOffsets = cageField.range
        report.seconds.cage = seconds(since: mark)
        mark = clock.now
        let tracer = DetailBakeTracer(high: highSurface, low: lowSurface, groups: groups, cage: cageField, options: options)
        let traced = try tracer.run(progress)
        report.seconds.trace = seconds(since: mark)
        mark = clock.now
        let planes = traced.finish(into: &report)
        report.seconds.fill = seconds(since: mark)
        report.seconds.total = seconds(since: start)
        return DetailBakeResult(width: options.width, height: options.height, report: report, planes: planes)
    }

    /// The cage the bake would trace from, one mesh per low part, for drawing it.
    public static func cage(high: [DetailBakePart], low: [DetailBakePart], options: DetailBakeOptions,
                            cage: [Mesh]? = nil) throws -> [Mesh] {
        try options.validate()
        let highSurface = try DetailBakeSurface(high, side: "high"), lowSurface = try DetailBakeSurface(low, side: "low")
        let groups = try DetailBakeGroups(high: highSurface, low: lowSurface, match: options.match,
                                          matchedOcclusion: options.matchedOcclusion)
        return try DetailBakeCage(high: highSurface, low: lowSurface, groups: groups, options: options, explicit: cage).meshes(lowSurface)
    }

    /// What a bake will need, before running it: the memory it holds at its
    /// peak, the rays it traces when the charts cover `coverage` of the image,
    /// and the seconds that takes at the rates measured on Apple silicon.
    public struct Estimate: Codable, Sendable, Equatable {
        public var bytes: Int
        public var rays: Int
        public var seconds: Double
    }

    public static func estimate(highTriangles: Int, lowTriangles: Int, options: DetailBakeOptions,
                                coverage: Double = 0.7) throws -> Estimate {
        try options.validate()
        let texels = options.width * options.height, computed = options.computed
        let channels = computed.reduce(0) { $0 + $1.channels } + (computed.contains(.orm) ? 0 : 0)
        let planes = texels * channels * 4
        let fill = texels * (1 + 4 + 4)
        let trees = highTriangles * 120 + lowTriangles * 200
        let covered = Double(texels) * coverage
        let primary = covered * Double(options.samples)
        var hemisphere = 0.0
        if computed.contains(.occlusion) || computed.contains(.bentNormal) { hemisphere += Double(options.rays) }
        if computed.contains(.cavity) { hemisphere += Double(options.rays) * 0.4 }
        if computed.contains(.thickness) { hemisphere += Double(options.rays) * 1.6 }
        let rays = primary + covered * hemisphere
        // Measured: about 50 ns per ray against a million triangles on all cores, growing with the log of the count.
        let depth = max(1, log2(Double(max(highTriangles, 2)))) / 20
        let seconds = rays * 50e-9 * depth * 24 / Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        return Estimate(bytes: planes + fill + trees, rays: Int(rays), seconds: seconds)
    }
}

/// One rasterized low triangle in pixel space. Each edge is evaluated from
/// its lexicographically lower end, so two triangles that share an edge get
/// the same number for every sample and exactly one of them owns it.
private struct RasterTriangle: Sendable {
    let a: V2, ab: V2, ac: V2
    let inverseArea: Float
    let ends: (V2, V2, V2, V2, V2, V2)
    let sides: V3
    let x0, y0, x1, y1: Int32

    init?(_ p: V2, _ q: V2, _ r: V2, width: Int, height: Int) {
        let area = (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        guard area != 0, area.isFinite else { return nil }
        a = p
        ab = q - p
        ac = r - p
        inverseArea = 1 / area
        func ordered(_ u: V2, _ v: V2) -> (V2, V2) { (u.x < v.x || (u.x == v.x && u.y < v.y)) ? (u, v) : (v, u) }
        func edge(_ s: V2, _ e: (V2, V2)) -> Float { (e.1.x - e.0.x) * (s.y - e.0.y) - (e.1.y - e.0.y) * (s.x - e.0.x) }
        let e0 = ordered(q, r), e1 = ordered(r, p), e2 = ordered(p, q)
        ends = (e0.0, e0.1, e1.0, e1.1, e2.0, e2.1)
        sides = V3(edge(p, e0) > 0 ? 1 : -1, edge(q, e1) > 0 ? 1 : -1, edge(r, e2) > 0 ? 1 : -1)
        let low = pointwiseMin(p, pointwiseMin(q, r)), high = pointwiseMax(p, pointwiseMax(q, r))
        x0 = Int32(max(0, min(Float(width), (low.x - 1).rounded(.down))))
        y0 = Int32(max(0, min(Float(height), (low.y - 1).rounded(.down))))
        x1 = Int32(max(-1, min(Float(width - 1), high.x.rounded(.down))))
        y1 = Int32(max(-1, min(Float(height - 1), high.y.rounded(.down))))
    }

    /// Barycentric weights of a sample inside the triangle, or nil outside.
    @inline(__always) func weights(_ s: V2) -> V3? {
        @inline(__always) func inside(_ e0: V2, _ e1: V2, _ side: Float) -> Bool {
            let e = (e1.x - e0.x) * (s.y - e0.y) - (e1.y - e0.y) * (s.x - e0.x)
            return e * side > 0 || (e == 0 && side > 0)
        }
        guard inside(ends.0, ends.1, sides.x), inside(ends.2, ends.3, sides.y), inside(ends.4, ends.5, sides.z) else { return nil }
        let d = s - a
        let wb = (d.x * ac.y - d.y * ac.x) * inverseArea, wc = (ab.x * d.y - ab.y * d.x) * inverseArea
        let b = min(1, max(0, wb)), c = min(1 - b, max(0, wc))
        return V3(1 - b - c, b, c)
    }
}

/// The per-texel work of a bake. Bands of rows are independent: each reads
/// only immutable inputs and writes its own rows, so the output is the same
/// for any number of threads.
final class DetailBakeTracer: @unchecked Sendable {
    static let bandRows = 4
    static let regionCells = 16

    let high, low: DetailBakeSurface
    let groups: DetailBakeGroups
    let cage: DetailBakeCage
    let options: DetailBakeOptions
    let computed: Set<DetailBakeMap>
    let width, height: Int
    private let triangles: [RasterTriangle?]
    private let tangents: [(V3, V3)]
    private let bins: [[Int32]]
    private let offsets: [V2]
    private let hemisphere: [V3]
    private let curvature: [Float]
    private let identity: [Int32]
    private let identityColors: [V3]
    let occlusionDistance, cavityDistance, thicknessDistance, curvatureRadius, epsilon: Float

    /// Output planes. Height holds metres until `finish`.
    let planes: [DetailBakeMap: TexturePlane]
    /// Per texel: 0 empty, 1 baked, 2 covered but missed.
    let state: UnsafeMutableBufferPointer<UInt8>
    private var bandResults: [Band]

    struct Band: Sendable {
        var covered = 0, missed = 0, overlapped = 0, rays = 0
        var heightLow = Float.infinity, heightHigh = -Float.infinity
        var missedCells: [Int32] = [], overlapCells: [Int32] = []
    }

    init(high: DetailBakeSurface, low: DetailBakeSurface, groups: DetailBakeGroups, cage: DetailBakeCage, options: DetailBakeOptions) {
        self.high = high
        self.low = low
        self.groups = groups
        self.cage = cage
        self.options = options
        computed = options.computed
        width = options.width
        height = options.height
        let size = V2(Float(width), Float(height))
        let w = width, h = height
        triangles = DetailBakeWork.map(low.triangles.count) { t in
            let (a, b, c) = low.corners(t)
            // A sliver with no area in space never renders and has no tangent frame to bake for.
            let ab = low.positions[b] - low.positions[a], ac = low.positions[c] - low.positions[a], bc = low.positions[c] - low.positions[b]
            let longest = max(dot(ab, ab), dot(ac, ac), dot(bc, bc))
            guard length(cross(ab, ac)) > 1e-6 * longest else { return nil }
            return RasterTriangle(low.uvs[a] * size, low.uvs[b] * size, low.uvs[c] * size, width: w, height: h)
        }
        // The renderers' own frame: dP/du and dP/dv of each triangle.
        tangents = (0..<low.triangles.count).map { t in
            let (a, b, c) = low.corners(t)
            let e1 = low.positions[b] - low.positions[a], e2 = low.positions[c] - low.positions[a]
            let s = low.uvs[b] - low.uvs[a], q = low.uvs[c] - low.uvs[a]
            let det = s.x * q.y - s.y * q.x
            guard det != 0 else { return (.zero, .zero) }
            return ((e1 * q.y - e2 * s.y) / det, (e2 * s.x - e1 * q.x) / det)
        }
        let bandCount = (height + Self.bandRows - 1) / Self.bandRows
        var bins = [[Int32]](repeating: [], count: bandCount)
        for (t, triangle) in triangles.enumerated() {
            guard let triangle, triangle.y1 >= triangle.y0, triangle.x1 >= triangle.x0 else { continue }
            for band in Int(triangle.y0) / Self.bandRows...Int(triangle.y1) / Self.bandRows { bins[band].append(Int32(t)) }
        }
        self.bins = bins
        let n = options.samples == 16 ? 4 : (options.samples == 4 ? 2 : 1)
        offsets = (0..<options.samples).map { V2((Float($0 % n) + 0.5) / Float(n), (Float($0 / n) + 0.5) / Float(n)) }
        let rays = options.rays
        hemisphere = (0..<rays).map { i in
            let s = (Float(i) + 0.5) / Float(rays), a = Float(i) * 2.39996323
            return V3(cosf(a) * sqrtf(s), sinf(a) * sqrtf(s), sqrtf(1 - s))
        }
        let diagonal = max(high.diagonal, 1e-6)
        occlusionDistance = options.occlusionDistance ?? 0.25 * diagonal
        cavityDistance = options.cavityDistance ?? 0.02 * diagonal
        thicknessDistance = options.thicknessDistance ?? 0.25 * diagonal
        curvatureRadius = options.curvatureRadius ?? 0.01 * diagonal
        epsilon = max(1e-5 * diagonal, 1e-7)
        curvature = options.computed.contains(.curvature) ? high.curvature() : []
        // One colour per part, or per distinct material name in part order.
        var names: [String: Int32] = [:]
        var identity: [Int32] = []
        var count: Int32 = 0
        for part in high.parts {
            if options.identity == .material, let name = part.name, let found = names[name] {
                identity.append(found)
                continue
            }
            if let name = part.name { names[name] = count }
            identity.append(count)
            count += 1
        }
        self.identity = identity
        identityColors = (0..<Int(count)).map { DetailBakeTracer.color(Float($0)) }
        var planes: [DetailBakeMap: TexturePlane] = [:]
        for map in options.computed where map != .orm { planes[map] = TexturePlane(width: width, height: height, channels: map.channels) }
        self.planes = planes
        state = .allocate(capacity: width * height)
        state.initialize(repeating: 0)
        bandResults = []
    }

    deinit { state.deallocate() }

    /// Evenly spread hues by the golden ratio, at fixed saturation and value, linear.
    static func color(_ i: Float) -> V3 {
        let hue = (i * 0.618034).truncatingRemainder(dividingBy: 1) * 6, value: Float = 0.92, chroma: Float = 0.92 * 0.8
        let x = chroma * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1)), m = value - chroma
        let rgb: V3
        switch Int(hue) {
        case 0: rgb = V3(chroma, x, 0)
        case 1: rgb = V3(x, chroma, 0)
        case 2: rgb = V3(0, chroma, x)
        case 3: rgb = V3(0, x, chroma)
        case 4: rgb = V3(x, 0, chroma)
        default: rgb = V3(chroma, 0, x)
        }
        let encoded = rgb + V3(repeating: m)
        func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4) }
        // Round through bytes so the file holds exactly the reported colour.
        let bytes = (encoded * Float(255)).rounded(.toNearestOrAwayFromZero)
        return V3(linear(bytes.x / 255), linear(bytes.y / 255), linear(bytes.z / 255))
    }

    var identityReport: [DetailBakeReport.Identity] {
        identityColors.enumerated().map { i, color in
            let part = identity.firstIndex(of: Int32(i)) ?? 0
            let name = options.identity == .material ? (high.parts[part].name ?? "part \(part)") : (high.parts[part].name.map { "part \(part) (\($0))" } ?? "part \(part)")
            func code(_ c: Float) -> Int { Int(((c <= 0.0031308 ? 12.92 * c : 1.055 * powf(c, 1 / 2.4) - 0.055) * 255).rounded()) }
            return .init(name: name, color: SIMD3(code(color.x), code(color.y), code(color.z)))
        }
    }

    func run(_ progress: DetailBake.Progress?) throws -> DetailBakeTracer {
        let count = bins.count
        let lock = NSLock()
        nonisolated(unsafe) var done = 0, cancelled = false
        bandResults = DetailBakeWork.map(count) { [self] band in
            lock.lock()
            let stop = cancelled
            lock.unlock()
            if stop { return Band() }
            let result = trace(band: band)
            lock.lock()
            done += 1
            if let progress, !cancelled, !progress(Double(done) / Double(count)) { cancelled = true }
            lock.unlock()
            return result
        }
        if cancelled { throw ModelingError("The bake was cancelled") }
        return self
    }

    private struct Sample {
        var lowTriangle = 0, highTriangle = 0, occluder = 0
        var weights = V3.zero, highWeights = V3.zero
        var point = V3.zero, normal = V3.zero, tangent = V3.zero, bitangent = V3.zero
        var hit = V3.zero, highNormal = V3.zero, face = V3.zero
    }

    @inline(__always) private static func spin(_ x: Int, _ y: Int) -> Float {
        var h = UInt32(truncatingIfNeeded: x) &* 0x9E37_79B1 ^ UInt32(truncatingIfNeeded: y) &* 0x85EB_CA77
        h ^= h >> 15
        h &*= 0x2C1B_3C6D
        h ^= h >> 12
        h &*= 0x297A_2D39
        h ^= h >> 15
        return Float(h >> 8) / 16_777_216
    }

    private func trace(band: Int) -> Band {
        let samples = options.samples, rows = Self.bandRows, top = band * rows, bottom = min(height, top + rows)
        let texels = (bottom - top) * width
        var owner = [Int32](repeating: -1, count: texels * samples)
        var lambda = [V3](repeating: .zero, count: texels * samples)
        var overlap = [Bool](repeating: false, count: texels)
        for t in bins[band] {
            let triangle = triangles[Int(t)]!
            for y in max(Int(triangle.y0), top)...min(Int(triangle.y1), bottom - 1) {
                for x in Int(triangle.x0)...Int(triangle.x1) {
                    let texel = (y - top) * width + x
                    for s in 0..<samples {
                        guard let w = triangle.weights(V2(Float(x), Float(y)) + offsets[s]) else { continue }
                        let i = texel * samples + s
                        if owner[i] < 0 {
                            owner[i] = t
                            lambda[i] = w
                        } else { overlap[texel] = true }
                    }
                }
            }
        }
        var result = Band()
        let cells = Self.regionCells
        result.missedCells = [Int32](repeating: 0, count: cells * cells)
        result.overlapCells = result.missedCells
        var hits: [Sample] = []
        hits.reserveCapacity(samples)
        for y in top..<bottom {
            for x in 0..<width {
                let texel = (y - top) * width + x, index = y * width + x
                hits.removeAll(keepingCapacity: true)
                var covered = false
                for s in 0..<samples where owner[texel * samples + s] >= 0 {
                    covered = true
                    result.rays += 1
                    if let hit = sample(Int(owner[texel * samples + s]), lambda[texel * samples + s]) { hits.append(hit) }
                }
                guard covered else { continue }
                let cell = (y * cells / height) * cells + x * cells / width
                result.covered += 1
                if overlap[texel] {
                    result.overlapped += 1
                    result.overlapCells[cell] += 1
                }
                guard !hits.isEmpty else {
                    result.missed += 1
                    result.missedCells[cell] += 1
                    state[index] = 2
                    continue
                }
                state[index] = 1
                result.rays += write(hits, x: x, y: y, at: index, band: &result)
            }
        }
        return result
    }

    /// The ray of one low sample and where it meets the high model.
    @inline(__always) private func sample(_ t: Int, _ w: V3) -> Sample? {
        let (a, b, c) = low.corners(t)
        var s = Sample()
        s.lowTriangle = t
        s.weights = w
        s.point = low.positions[a] * w.x + low.positions[b] * w.y + low.positions[c] * w.z
        var n = normalized(low.normals[a] * w.x + low.normals[b] * w.y + low.normals[c] * w.z)
        if n == .zero { n = normalized(cross(low.positions[b] - low.positions[a], low.positions[c] - low.positions[a])) }
        s.normal = n
        let part = Int(low.triangleParts[t]), group = groups.ofLowPart[part]
        s.occluder = groups.occluders[part]
        let ray = cage.ray(low, t, w, at: s.point, normal: n)
        let tree = groups.trees[group]
        guard let hit = tree.raycast(from: ray.origin, direction: ray.direction, within: ray.reach, frontOnly: true)
            ?? tree.raycast(from: ray.origin, direction: ray.direction, within: ray.reach) else { return nil }
        s.highTriangle = groups.triangle(group, hit.triangle)
        s.highWeights = hit.weights
        s.hit = hit.position
        s.face = hit.normal
        s.highNormal = high.normal(s.highTriangle, hit.weights)
        // The tangent frame every renderer rebuilds: dP/du projected off the normal, and
        // the bitangent turned to agree with dP/dv, so mirrored charts flip it.
        let (dpdu, dpdv) = tangents[t]
        let tangent = normalized(dpdu - n * dot(n, dpdu))
        if tangent != .zero {
            let b0 = cross(n, tangent)
            s.tangent = tangent
            s.bitangent = dot(b0, dpdv) < 0 ? -b0 : b0
        }
        return s
    }

    private func tangentSpace(_ v: V3, _ s: Sample) -> V3 {
        guard s.tangent != .zero else { return V3(0, 0, 1) }
        let m = V3(dot(v, s.tangent), dot(v, s.bitangent), dot(v, s.normal))
        return options.flipGreen ? V3(m.x, -m.y, m.z) : m
    }

    /// Write one texel from its hits. Returns the hemisphere rays traced.
    private func write(_ hits: [Sample], x: Int, y: Int, at i: Int, band: inout Band) -> Int {
        let share = 1 / Float(hits.count)
        func put(_ map: DetailBakeMap, _ v: V3) {
            guard let plane = planes[map] else { return }
            plane.channels[0][i] = v.x
            plane.channels[1][i] = v.y
            plane.channels[2][i] = v.z
        }
        func put(_ map: DetailBakeMap, _ v: Float) { planes[map]?.channels[0][i] = v }
        if computed.contains(.normal) {
            let m = normalized(hits.reduce(V3.zero) { $0 + tangentSpace($1.highNormal, $1) })
            put(.normal, (m == .zero ? V3(0, 0, 1) : m) * 0.5 + V3(repeating: 0.5))
        }
        if computed.contains(.objectNormal) {
            put(.objectNormal, normalized(hits.reduce(V3.zero) { $0 + $1.highNormal }) * 0.5 + V3(repeating: 0.5))
        }
        if computed.contains(.height) {
            let h = hits.reduce(Float(0)) { $0 + dot($1.hit - $1.point, $1.normal) } * share
            band.heightLow = min(band.heightLow, h)
            band.heightHigh = max(band.heightHigh, h)
            put(.height, h)
        }
        if computed.contains(.position) {
            let extent = high.high - high.low, p = hits.reduce(V3.zero) { $0 + $1.hit } * share
            put(.position, V3(extent.x > 0 ? (p.x - high.low.x) / extent.x : 0.5, extent.y > 0 ? (p.y - high.low.y) / extent.y : 0.5,
                              extent.z > 0 ? (p.z - high.low.z) / extent.z : 0.5))
        }
        if computed.contains(.curvature) {
            let k = hits.reduce(Float(0)) { sum, s in
                let (a, b, c) = high.corners(s.highTriangle)
                return sum + curvature[a] * s.highWeights.x + curvature[b] * s.highWeights.y + curvature[c] * s.highWeights.z
            } * share
            put(.curvature, saturate(0.5 + 0.5 * k * curvatureRadius))
        }
        if computed.contains(.id) {
            put(.id, identityColors[Int(identity[Int(high.triangleParts[hits[0].highTriangle])])])
        }
        if !computed.isDisjoint(with: [.color, .roughness, .metallic, .emission]) {
            var color = V3.zero, roughness: Float = 0, metallic: Float = 0, emission = V3.zero
            for s in hits {
                let material = high.parts[Int(high.triangleParts[s.highTriangle])].material
                let (a, b, c) = high.corners(s.highTriangle), w = s.highWeights
                let uv = high.uvs[a] * w.x + high.uvs[b] * w.y + high.uvs[c] * w.z
                let albedo = material.albedo.map { $0.sample(uv, lod: 0) } ?? V4(repeating: 1)
                color += material.color * V3(albedo.x, albedo.y, albedo.z)
                let orm = material.orm.map { $0.sample(uv, lod: 0) } ?? V4(repeating: 1)
                roughness += material.roughness * orm.y
                metallic += material.metallic * orm.z
                let glow = material.emissionMap.map { $0.sample(uv, lod: 0) } ?? V4(repeating: 1)
                emission += material.emission * V3(glow.x, glow.y, glow.z)
            }
            put(.color, color * share)
            put(.roughness, roughness * share)
            put(.metallic, metallic * share)
            put(.emission, emission * share)
        }
        let open = computed.contains(.occlusion) || computed.contains(.bentNormal)
        guard open || computed.contains(.cavity) || computed.contains(.thickness) else { return 0 }
        // The rays of a texel are shared out among its hits, each turned by
        // the same per-texel angle so neighbours do not repeat one pattern.
        let angle = Self.spin(x, y) * 2 * .pi, cosine = cosf(angle), sine = sinf(angle)
        var blocked = 0, shallow = 0, through: Float = 0, bent = V3.zero, traced = 0
        for (r, direction) in hemisphere.enumerated() {
            let s = hits[r % hits.count], n = s.highNormal
            let u = normalized(cross(abs(n.x) < 0.8 ? V3(1, 0, 0) : V3(0, 1, 0), n)), v = cross(n, u)
            let local = V3(direction.x * cosine - direction.y * sine, direction.x * sine + direction.y * cosine, direction.z)
            let d = u * local.x + v * local.y + n * local.z
            let face = dot(s.face, n) < 0 ? -s.face : s.face
            let start = s.hit + face * epsilon
            let tree = groups.trees[s.occluder]
            if open {
                traced += 1
                if tree.blocks(from: start, to: start + d * occlusionDistance, margin: epsilon) { blocked += 1 }
                else { bent += tangentSpace(d, s) }
            }
            if computed.contains(.cavity) {
                traced += 1
                if tree.blocks(from: start, to: start + d * cavityDistance, margin: epsilon) { shallow += 1 }
            }
            if computed.contains(.thickness) {
                traced += 1
                let inside = s.hit - face * epsilon
                through += min(thicknessDistance, tree.raycast(from: inside, direction: -d, within: thicknessDistance)?.distance
                               ?? thicknessDistance)
            }
        }
        let count = Float(hemisphere.count)
        put(.occlusion, 1 - Float(blocked) / count)
        put(.cavity, 1 - Float(shallow) / count)
        put(.thickness, through / (count * thicknessDistance))
        if computed.contains(.bentNormal) {
            let m = normalized(bent)
            put(.bentNormal, (m == .zero ? tangentSpace(hits[0].highNormal, hits[0]) : m) * 0.5 + V3(repeating: 0.5))
        }
        return traced
    }

    /// Fill, encode and report. Returns the requested maps.
    func finish(into report: inout DetailBakeReport) -> [DetailBakeMap: TexturePlane] {
        var total = Band()
        let cells = Self.regionCells
        var missedCells = [Int](repeating: 0, count: cells * cells), overlapCells = missedCells
        for band in bandResults {
            total.covered += band.covered
            total.missed += band.missed
            total.overlapped += band.overlapped
            total.rays += band.rays
            total.heightLow = min(total.heightLow, band.heightLow)
            total.heightHigh = max(total.heightHigh, band.heightHigh)
            for i in 0..<band.missedCells.count {
                missedCells[i] += Int(band.missedCells[i])
                overlapCells[i] += Int(band.overlapCells[i])
            }
        }
        func regions(_ counts: [Int]) -> [DetailBakeReport.Region] {
            let ranked = counts.indices.filter { counts[$0] > 0 }.sorted { counts[$0] > counts[$1] || (counts[$0] == counts[$1] && $0 < $1) }
            return ranked.prefix(8).map { i in
                let low = V2(Float(i % cells), Float(i / cells)) / Float(cells)
                return .init(low: low, high: low + V2(repeating: 1 / Float(cells)), texels: counts[i])
            }
        }
        report.coveredTexels = total.covered
        report.coverage = Float(total.covered) / Float(width * height)
        report.missedTexels = total.missed
        report.missed = total.covered > 0 ? Float(total.missed) / Float(total.covered) : 0
        report.missedRegions = regions(missedCells)
        report.overlapTexels = total.overlapped
        report.overlap = total.covered > 0 ? Float(total.overlapped) / Float(total.covered) : 0
        report.overlapRegions = regions(overlapCells)
        report.rays = total.rays
        if computed.contains(.id) { report.identities = identityReport }
        if computed.contains(.position) { report.positionBounds = [high.low, high.high] }
        DetailBakeFill.fill(planes: planes.keys.sorted { $0.rawValue < $1.rawValue }.map { planes[$0]! }, state: state,
                            width: width, height: height, margin: options.margin)
        if let plane = planes[.height] {
            let low = total.heightLow.isFinite ? total.heightLow : 0, high = total.heightHigh.isFinite ? total.heightHigh : 0
            let amount = 2 * max(abs(low), abs(high))
            report.heightRange = [low, high]
            report.heightAmount = amount
            let scale: Float = amount > 0 ? 1 / amount : 0
            nonisolated(unsafe) let state = state
            DetailBakeWork.each(height) { [width] y in
                for x in 0..<width {
                    let i = y * width + x
                    plane.channels[0][i] = state[i] == 0 ? 0.5 : 0.5 + plane.channels[0][i] * scale
                }
            }
        }
        DetailBakeFill.background(planes, state: state, width: width, height: height)
        var output: [DetailBakeMap: TexturePlane] = [:]
        for map in options.maps where map != .orm { output[map] = planes[map] }
        if options.maps.contains(.orm) {
            let orm = TexturePlane(width: width, height: height, channels: 3)
            let occlusion = planes[.occlusion], roughness = planes[.roughness]!, metallic = planes[.metallic]!
            DetailBakeWork.each(height) { [width] y in
                for x in 0..<width {
                    let i = y * width + x
                    orm.channels[0][i] = occlusion?.channels[0][i] ?? 1
                    orm.channels[1][i] = roughness.channels[0][i]
                    orm.channels[2][i] = metallic.channels[0][i]
                }
            }
            output[.orm] = orm
        }
        return output
    }
}
