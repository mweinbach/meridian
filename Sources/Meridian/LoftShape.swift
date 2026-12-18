import Foundation

/// Which ends of a loft get flat caps: `true`, `false`, or `[start, end]`.
public struct LoftCaps: Codable, Sendable, Equatable {
    public var start, end: Bool

    public init(start: Bool, end: Bool) {
        self.start = start
        self.end = end
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let both = try? c.decode(Bool.self) { (start, end) = (both, both); return }
        let pair = try c.decode([Bool].self)
        guard pair.count == 2 else { throw ModelingError("caps is true, false or [start, end]") }
        (start, end) = (pair[0], pair[1])
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if start == end { try c.encode(start) } else { try c.encode([start, end]) }
    }
}

/// A NURBS surface from a grid of control points: `points` holds rows,
/// each row runs along u and the rows run along v. Faces face along u × v.
public struct NURBSPatch: Codable, Sendable, Equatable {
    public var points: [[V3]]
    public var weights: [[Float]]?
    /// Order along u and v, 2...6 each. Default [4, 4].
    public var order: [Int]?
    public var knots: [Spline.Knots]?
    /// Wrap round along u and v. Default [false, false].
    public var closed: [Bool]?
    /// Faces per span along u and v, 1...64. Default [8, 8].
    public var resolution: [Int]?

    public init(points: [[V3]], weights: [[Float]]? = nil, order: [Int]? = nil, knots: [Spline.Knots]? = nil,
                closed: [Bool]? = nil, resolution: [Int]? = nil) {
        self.points = points
        self.weights = weights
        self.order = order
        self.knots = knots
        self.closed = closed
        self.resolution = resolution
    }

    func pair<T>(_ values: [T]?, _ fallback: T, _ name: String) throws -> (T, T) {
        guard let values else { return (fallback, fallback) }
        guard values.count == 2 else { throw ModelingError("Patch \(name) needs two values, for u and v") }
        return (values[0], values[1])
    }

    /// Spline along u for row `r`, or along v for column `c`, with the patch's weights.
    private func line(row r: Int? = nil, column c: Int? = nil) throws -> Spline {
        let (ou, ov) = try pair(order, 4, "order"), (ku, kv) = try pair(knots, .clamped, "knots"), (cu, cv) = try pair(closed, false, "closed")
        if let r {
            let pts = points[r].indices.map { c in SplinePoint(points[r][c], weight: weights.map { $0[r][c] }) }
            return Spline(.nurbs, points: pts, closed: cu, order: ou, knots: cu ? nil : ku)
        }
        let pts = points.indices.map { r in SplinePoint(points[r][c!], weight: weights.map { $0[r][c!] }) }
        return Spline(.nurbs, points: pts, closed: cv, order: ov, knots: cv ? nil : kv)
    }

    func polygons(into builder: inout PolyBuilder) throws {
        let rows = points.count, columns = points.first?.count ?? 0
        guard (2...1024).contains(rows), (2...1024).contains(columns), points.allSatisfy({ $0.count == columns }) else {
            throw ModelingError("A patch needs 2...1024 rows of 2...1024 points, every row as long")
        }
        if let weights, weights.count != rows || weights.contains(where: { $0.count != columns }) {
            throw ModelingError("Patch weights need one value per control point")
        }
        let (ru, rv) = try pair(resolution, 8, "resolution"), (cu, cv) = try pair(closed, false, "closed")
        guard (1...64).contains(ru), (1...64).contains(rv) else { throw ModelingError("Patch resolution must be 1...64 per span") }
        for c in 0..<columns { try line(column: c).validate("Patch column \(c)") }
        for r in 0..<rows { try line(row: r).validate("Patch row \(r)") }
        let columnCurves = try (0..<columns).map { SplineCurve(try line(column: $0)) }
        let vSpans = columnCurves[0].spans
        let vCount = vSpans * rv + (cv ? 0 : 1)
        let template = try line(row: 0)
        let uSpans = SplineCurve(template).spans, uCount = uSpans * ru + (cu ? 0 : 1)
        guard uCount * vCount * 2 <= PolyMesh.maximumTriangles else { throw ModelingError("The patch would have too many faces; lower its resolution") }
        var grid = [[Int]](), uvs = [[V2]]()
        for i in 0..<vCount {
            let v = Double(i) / Double(rv)
            // Each column evaluated at v becomes a control point of the row curve, keeping its weight.
            var row = template
            for c in 0..<columns {
                let h = columnCurves[c].homogeneous(v)
                row.points[c] = SplinePoint(V3(Float(h.x / h.w), Float(h.y / h.w), Float(h.z / h.w)), weight: Float(h.w))
            }
            let curve = SplineCurve(row)
            var ids: [Int] = [], coords: [V2] = []
            for j in 0..<uCount {
                let u = Double(j) / Double(ru)
                ids.append(builder.vertex(V3(curve.point(u))))
                coords.append(V2(Float(u / Double(uSpans)), Float(v / Double(vSpans))))
            }
            grid.append(ids)
            uvs.append(coords)
        }
        let quadsU = cu ? uCount : uCount - 1, quadsV = cv ? vCount : vCount - 1
        for i in 0..<quadsV {
            for j in 0..<quadsU {
                let i2 = (i + 1) % vCount, j2 = (j + 1) % uCount
                var uv = [uvs[i][j], uvs[i][j2], uvs[i2][j2], uvs[i2][j]]
                if j2 == 0 { uv[1].x = 1; uv[2].x = 1 }
                if i2 == 0 { uv[2].y = 1; uv[3].y = 1 }
                builder.face([grid[i][j], grid[i][j2], grid[i2][j2], grid[i2][j]], uv, part: 0)
            }
        }
    }
}

/// How a loft runs from one section to the next: `smooth` on a Catmull-Rom curve, which may swing past a section;
/// `monotone` on a curve that never passes beyond its two neighbouring sections, coordinate by coordinate;
/// `linear` straight.
public enum LoftInterpolation: String, Codable, Sendable, CaseIterable { case smooth, monotone, linear }

/// Shape kind `loft`: a surface through section curves, or a NURBS patch.
/// Sections may have different point counts; each is resampled evenly to
/// the same count and turned to line up with the one before. With a `rail`,
/// sections are drawn in their own XY plane and stood along the rail.
public struct LoftShape: Codable, Sendable, Equatable {
    public var sections: [Spline]?
    /// Points round each section after resampling, 3...4096. Default: what the most detailed section needs.
    public var points: Int?
    public var rail: Spline?
    /// Where each section stands on the rail, 0 at its start to 1 at its end, rising. Default evenly spread.
    public var at: [Float]?
    /// Rings between neighbouring sections, 0...256. Default 8.
    public var steps: Int?
    /// Pass through the sections on a smooth curve (default) or go straight from one to the next.
    public var smooth: Bool?
    /// How the surface runs between sections (default smooth); replaces `smooth`.
    public var interpolation: LoftInterpolation?
    /// Flat caps on the first and last closed sections. Default true.
    public var caps: LoftCaps?
    public var resolution: SplineResolution?
    public var patch: NURBSPatch?

    public init(sections: [Spline]? = nil, points: Int? = nil, rail: Spline? = nil, at: [Float]? = nil, steps: Int? = nil,
                smooth: Bool? = nil, caps: LoftCaps? = nil, resolution: SplineResolution? = nil, patch: NURBSPatch? = nil) {
        self.sections = sections
        self.points = points
        self.rail = rail
        self.at = at
        self.steps = steps
        self.smooth = smooth
        self.caps = caps
        self.resolution = resolution
        self.patch = patch
    }

    public func polygons() throws -> PolyMesh {
        var builder = PolyBuilder(positions: [])
        if let patch {
            guard sections == nil, rail == nil else { throw ModelingError("A loft takes sections or a patch, not both") }
            try patch.polygons(into: &builder)
            return try builder.build()
        }
        guard let sections, (2...256).contains(sections.count) else { throw ModelingError("A loft needs 2...256 sections, or a patch") }
        try Spline.validate(sections, label: "Section")
        let closed = sections[0].isClosed
        guard sections.allSatisfy({ $0.isClosed == closed }) else { throw ModelingError("Loft sections must all be closed or all be open") }
        let layout = resolution ?? SplineResolution(segments: 12)
        try layout.validate()
        let between = steps ?? 8
        guard (0...256).contains(between) else { throw ModelingError("Loft steps must be 0...256") }
        let count = points ?? min(4096, sections.map { $0.samples(layout).count - 1 }.max()! + (closed ? 0 : 1))
        guard (3...4096).contains(count) else { throw ModelingError("Loft points must be 3...4096") }
        guard smooth == nil || interpolation == nil else { throw ModelingError("Give a loft interpolation or smooth, not both") }
        let style = interpolation ?? (smooth == false ? .linear : .smooth)
        // Evenly resampled sections, each turned to start where the one before does.
        var rings = try sections.map { try $0.resampled(count: count).map(D3.init) }
        func centered(_ ring: [D3]) -> [D3] {
            let c = ring.reduce(D3.zero, +) / Double(ring.count)
            return ring.map { $0 - c }
        }
        if closed {
            for k in 1..<rings.count {
                let previous = centered(rings[k - 1]), current = centered(rings[k])
                var best = (cost: Double.infinity, shift: 0, reverse: false)
                for reverse in [false, true] {
                    let candidate = reverse ? [current[0]] + current.dropFirst().reversed() : current
                    for shift in 0..<count {
                        var cost = 0.0
                        for j in 0..<count {
                            let d = candidate[(j + shift) % count] - previous[j]
                            cost += (d * d).sum()
                        }
                        if cost < best.cost - 1e-12 { best = (cost, shift, reverse) }
                    }
                }
                let ring = best.reverse ? [rings[k][0]] + rings[k].dropFirst().reversed() : rings[k]
                rings[k] = (0..<count).map { ring[($0 + best.shift) % count] }
            }
        }
        // Section placement along the rail.
        var placed: (([D3], Double) -> [D3])?
        if let rail {
            try rail.validate("The rail")
            guard !rail.isClosed else { throw ModelingError("A loft rail must be open") }
            let stations: [Double]
            if let at {
                guard at.count == sections.count, at.allSatisfy({ (0...1).contains($0) }), zip(at, at.dropFirst()).allSatisfy({ $0 < $1 }) else {
                    throw ModelingError("at needs one rising value within 0...1 for each section")
                }
                stations = at.map(Double.init)
            } else { stations = (0..<sections.count).map { Double($0) / Double(sections.count - 1) } }
            let curve = SplineCurve(rail), table = curve.lengthTable(), total = table.s[table.s.count - 1]
            let railSamples = try (0...512).map { k -> SplineSample in
                let t = curve.parameters(atDistances: [total * Double(k) / 512], table: table)[0]
                guard t.isFinite else { throw ModelingError("The rail has no length") }
                return curve.sample(t)
            }
            let sides = CurveShape.frames(railSamples, closed: false)
            func frame(_ f: Double) -> (D3, D3, D3, D3) {
                let x = min(max(f, 0), 1) * 512, k = min(Int(x), 511), w = x - Double(k)
                let p = railSamples[k].position * (1 - w) + railSamples[k + 1].position * w
                var t = railSamples[k].tangent * (1 - w) + railSamples[k + 1].tangent * w
                t /= max((t * t).sum().squareRoot(), 1e-30)
                var s = sides[k] * (1 - w) + sides[k + 1] * w
                s -= t * (s * t).sum()
                s /= max((s * s).sum().squareRoot(), 1e-30)
                let u = D3(t.y * s.z - t.z * s.y, t.z * s.x - t.x * s.z, t.x * s.y - t.y * s.x)
                return (p, s, u, t)
            }
            placed = { ring, f in
                let (p, s, u, _) = frame(f)
                return ring.map { p + s * $0.x + u * $0.y }
            }
            // Interpolation happens in each section's own plane; stations map ring fractions to the rail.
            let interpolated = interpolate(rings, between: between, style: style)
            var result: [[D3]] = []
            for (k, ring) in interpolated.enumerated() {
                let segment = min(k / (between + 1), sections.count - 2), f = Double(k - segment * (between + 1)) / Double(between + 1)
                let station = stations[segment] + (stations[min(segment + 1, sections.count - 1)] - stations[segment]) * f
                result.append(placed!(ring, station))
            }
            try stitch(result, closed: closed, into: &builder)
            return try builder.build()
        }
        try stitch(interpolate(rings, between: between, style: style), closed: closed, into: &builder)
        return try builder.build()
    }

    /// Rings through the sections: `between` extra rings in each gap, on a Catmull-Rom curve, a monotone curve
    /// or straight lines.
    private func interpolate(_ sections: [[D3]], between: Int, style: LoftInterpolation) -> [[D3]] {
        var result: [[D3]] = []
        let last = sections.count - 1
        // Monotone slopes (Fritsch and Carlson, harmonic mean): zero where a coordinate turns at a section.
        var slopes: [[D3]] = []
        if style == .monotone {
            for k in 0...last {
                let before = k > 0 ? sections[k].indices.map { sections[k][$0] - sections[k - 1][$0] } : nil
                let after = k < last ? sections[k].indices.map { sections[k + 1][$0] - sections[k][$0] } : nil
                slopes.append(sections[k].indices.map { j in
                    guard let before, let after else { return before?[j] ?? after![j] }
                    var m = D3.zero
                    for axis in 0..<3 {
                        let p = before[j][axis], q = after[j][axis]
                        m[axis] = p * q > 0 ? 2 * p * q / (p + q) : 0
                    }
                    return m
                })
            }
        }
        for k in 0..<last {
            for step in 0...between {
                let t = Double(step) / Double(between + 1)
                if step == 0 { result.append(sections[k]); continue }
                let a = sections[max(k - 1, 0)], b = sections[k], c = sections[k + 1], d = sections[min(k + 2, last)]
                result.append(b.indices.map { j in
                    if style == .linear { return b[j] + (c[j] - b[j]) * t }
                    if style == .monotone {
                        let t2 = t * t, t3 = t2 * t
                        let h00 = 2 * t3 - 3 * t2 + 1, h10 = t3 - 2 * t2 + t, h01 = 3 * t2 - 2 * t3, h11 = t3 - t2
                        return b[j] * h00 + slopes[k][j] * h10 + c[j] * h01 + slopes[k + 1][j] * h11
                    }
                    let p0 = k == 0 ? b[j] * 2 - c[j] : a[j], p3 = k + 1 == last ? c[j] * 2 - b[j] : d[j]
                    let t2 = t * t, t3 = t2 * t
                    let first = b[j] * 2 + (c[j] - p0) * t
                    let second = (p0 * 2 - b[j] * 5 + c[j] * 4 - p3) * t2
                    let third = (b[j] * 3 - p0 - c[j] * 3 + p3) * t3
                    return (first + second + third) * 0.5
                })
            }
        }
        result.append(sections[last])
        return result
    }

    /// Quads between consecutive rings, wound outward for closed sections, and caps.
    private func stitch(_ rings: [[D3]], closed: Bool, into builder: inout PolyBuilder) throws {
        var rings = rings
        let n = rings[0].count
        if closed {
            // Sections wind anticlockwise about the direction of travel, so the walls face out.
            var normal = D3.zero
            for j in 0..<n {
                let a = rings[0][j], b = rings[0][(j + 1) % n]
                normal += D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
            }
            let centroid = { (ring: [D3]) in ring.reduce(D3.zero, +) / Double(ring.count) }
            let travel = centroid(rings[rings.count - 1]) - centroid(rings[0])
            let direction = (travel * travel).sum() > 1e-24 ? travel : centroid(rings[1]) - centroid(rings[0])
            if (normal * direction).sum() < 0 { rings = rings.map { [$0[0]] + $0.dropFirst().reversed() } }
        }
        let ids = rings.map { ring in ring.map { builder.vertex(V3($0)) } }
        let columns = closed ? n : n - 1
        for i in 0..<(rings.count - 1) {
            let v0 = Float(i) / Float(rings.count - 1), v1 = Float(i + 1) / Float(rings.count - 1)
            for j in 0..<columns {
                let j2 = (j + 1) % n
                let u0 = Float(j) / Float(columns), u1 = Float(j + 1) / Float(columns)
                builder.face([ids[i][j], ids[i][j2], ids[i + 1][j2], ids[i + 1][j]], [V2(u0, v0), V2(u1, v0), V2(u1, v1), V2(u0, v1)], part: 0)
            }
        }
        let ends = caps ?? LoftCaps(start: true, end: true)
        guard closed else { return }
        for (ring, facing, wanted) in [(0, false, ends.start), (rings.count - 1, true, ends.end)] where wanted {
            let order = facing ? Array(0..<n) : Array((0..<n).reversed())
            builder.face(order.map { ids[ring][$0] }, order.map { j in
                let angle = 2 * Float.pi * Float(j) / Float(n)
                return V2(0.5 + 0.5 * cosf(angle), 0.5 + 0.5 * sinf(angle))
            }, part: 0)
            for j in 0..<n { builder.setFlag(ids[ring][j], ids[ring][(j + 1) % n], EdgeFlags(sharp: true)) }
        }
    }
}
