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
        _ = try layoutArea(low)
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
        _ = try layoutArea(low)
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
        // Every computed map holds one float plane per channel; the packed ORM map is built at the end.
        let channels = computed.reduce(0) { $0 + $1.channels }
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
        // Measured on an M5 Ultra with 36 cores: 1.4 to 2.5 core-microseconds per ray against a million triangles,
        // growing with the log of the count; 0.3 s per million triangles to build the trees; 11 ns per texel to fill.
        let depth = max(1, log2(Double(max(highTriangles, 2)))) / 20
        let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        let seconds = rays * 2e-6 * depth / cores + Double(highTriangles + lowTriangles) * 3e-7 + Double(texels) * 1.1e-8
        return Estimate(bytes: planes + fill + trees, rays: Int(rays), seconds: seconds)
    }
}

extension DetailBake {
    /// The share of the image the low model's triangles cover in UV space. A
    /// model whose UVs cover nothing, as a generated form has before it is
    /// unwrapped, would bake to blank maps, so it is refused.
    static func layoutArea(_ low: [DetailBakePart]) throws -> Double {
        var area = 0.0
        for part in low {
            let v = part.mesh.vertices, i = part.mesh.indices
            for t in stride(from: 0, to: i.count - 2, by: 3) {
                let a = v[Int(i[t])].uv, b = v[Int(i[t + 1])].uv, c = v[Int(i[t + 2])].uv
                area += abs(Double((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))) / 2
            }
        }
        guard area > 1e-9 else {
            throw ModelingError("The low model has no texture layout: its UVs cover no area. Unwrap it first, with unwrapMesh or unwrap on generateForm")
        }
        return area
    }

    /// The estimate for these parts, with the coverage read from the low model's UV area.
    public static func estimate(high: [DetailBakePart], low: [DetailBakePart], options: DetailBakeOptions) throws -> Estimate {
        let area = try layoutArea(low)
        return try estimate(highTriangles: high.reduce(0) { $0 + $1.mesh.indices.count / 3 },
                            lowTriangles: low.reduce(0) { $0 + $1.mesh.indices.count / 3 }, options: options,
                            coverage: min(1, max(area, 0.01)))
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
    private let bins: [[Int32]]
    private let offsets: [V2]
    private let identity: [Int32]
    private let identityColors: [V3]
    private let kernel: DetailBakeKernel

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
        let bandCount = (height + Self.bandRows - 1) / Self.bandRows
        var bins = [[Int32]](repeating: [], count: bandCount)
        for (t, triangle) in triangles.enumerated() {
            guard let triangle, triangle.y1 >= triangle.y0, triangle.x1 >= triangle.x0 else { continue }
            for band in Int(triangle.y0) / Self.bandRows...Int(triangle.y1) / Self.bandRows { bins[band].append(Int32(t)) }
        }
        self.bins = bins
        let n = options.samples == 16 ? 4 : (options.samples == 4 ? 2 : 1)
        offsets = (0..<options.samples).map { V2((Float($0 % n) + 0.5) / Float(n), (Float($0 / n) + 0.5) / Float(n)) }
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
        kernel = DetailBakeKernel(high: high, low: low, groups: groups, cage: cage, options: options, planes: planes,
                                  identity: identity, colors: identityColors)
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
        // One copy per band: the loops below then read it without touching shared reference counts.
        let kernel = self.kernel
        var hits: [DetailBakeKernel.Sample] = []
        hits.reserveCapacity(samples)
        for y in top..<bottom {
            for x in 0..<width {
                let texel = (y - top) * width + x, index = y * width + x
                hits.removeAll(keepingCapacity: true)
                var covered = false
                for s in 0..<samples where owner[texel * samples + s] >= 0 {
                    covered = true
                    result.rays += 1
                    if let hit = kernel.sample(Int(owner[texel * samples + s]), lambda[texel * samples + s]) { hits.append(hit) }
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
                result.rays += kernel.write(hits, x: x, y: y, at: index, band: &result)
            }
        }
        return result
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
