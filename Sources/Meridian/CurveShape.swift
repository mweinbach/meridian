import Foundation

/// A section carried along every spline of a curve shape: a circle of
/// `radius` meters, a polygon `profile`, or a `curve` drawn in the XY plane.
/// The profile and curve are in meters; every section is scaled by the
/// radius of the spline at that point and turned by its tilt.
public struct CurveBevel: Codable, Sendable, Equatable {
    public var radius: Float?
    /// Sides of a round section, 3...256. Default 16.
    public var sides: Int?
    public var profile: SweepProfile?
    /// A section of any shape, open or closed, laid out at the shape's resolution.
    public var curve: Spline?
    /// Close the ends of open splines with flat faces when the section is closed. Default true.
    public var caps: Bool?

    public init(radius: Float? = nil, sides: Int? = nil, profile: SweepProfile? = nil, curve: Spline? = nil, caps: Bool? = nil) {
        self.radius = radius
        self.sides = sides
        self.profile = profile
        self.curve = curve
        self.caps = caps
    }

    /// The section's points and whether it closes, wound anticlockwise when closed.
    func section(_ resolution: SplineResolution) throws -> (points: [D2], closed: Bool, corners: [Bool]) {
        let given = [radius != nil, profile != nil, curve != nil].filter { $0 }.count
        guard given == 1 else { throw ModelingError("A bevel takes one of radius, profile or curve") }
        if let radius {
            guard radius.isFinite, (0.000001...1_000_000).contains(radius) else { throw ModelingError("Bevel radius must be 0.000001...1000000 meters") }
            let count = sides ?? 16
            guard (3...256).contains(count) else { throw ModelingError("Bevel sides must be 3...256") }
            let points = (0..<count).map { k -> D2 in
                let a = 2 * Double.pi * Double(k) / Double(count)
                return D2(cos(a), sin(a)) * Double(radius)
            }
            return (points, true, [Bool](repeating: false, count: count))
        }
        guard sides == nil else { throw ModelingError("sides belongs to a round bevel") }
        if let profile {
            guard (3...SweepRecipe.maximumProfilePoints).contains(profile.points.count),
                  profile.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 1e4 && abs($0.y) <= 1e4 }) else {
                throw ModelingError("A bevel profile needs 3...\(SweepRecipe.maximumProfilePoints) corners within ±10000 meters")
            }
            var points = profile.points.map { D2(Double($0.x), Double($0.y)) }
            if PlanarLoop(points).doubledArea < 0 { points = [points[0]] + points.dropFirst().reversed() }
            let n = points.count
            let corners = (0..<n).map { j -> Bool in
                let a = points[(j + n - 1) % n], b = points[j], c = points[(j + 1) % n]
                let d1 = b - a, d2 = c - b
                return abs(atan2(d1.x * d2.y - d1.y * d2.x, (d1 * d2).sum())) > .pi / 6
            }
            return (points, true, corners)
        }
        let spline = curve!
        try spline.validate("The bevel curve")
        let samples = spline.samples(resolution)
        var points = samples.map { D2($0.position.x, $0.position.y) }, corners = samples.map(\.corner)
        if spline.isClosed { points.removeLast(); corners.removeLast() }
        if spline.isClosed, PlanarLoop(points).doubledArea < 0 {
            points = [points[0]] + points.dropFirst().reversed()
            corners = [corners[0]] + corners.dropFirst().reversed()
        }
        return (points, spline.isClosed, corners)
    }
}

/// Closed splines in the XY plane filled into faces, with holes where one
/// lies inside another, optionally extruded along Z and bevelled.
public struct CurveFill: Codable, Sendable, Equatable {
    /// Which overlaps fill. Default nonzero.
    public var rule: PlanarFill?
    /// Total thickness along Z, centered on the splines' plane. Default 0: a flat sheet facing +Z.
    public var depth: Float?
    public var bevel: PlanarBevel?
    public var caps: PlanarCaps?
    /// The part each spline fills into, one per spline, 0...65535 (default all 0). Each part fills on its own,
    /// so parts may touch but do not merge.
    public var parts: [Int]?

    public init(rule: PlanarFill? = nil, depth: Float? = nil, bevel: PlanarBevel? = nil, caps: PlanarCaps? = nil, parts: [Int]? = nil) {
        self.rule = rule
        self.depth = depth
        self.bevel = bevel
        self.caps = caps
        self.parts = parts
    }

    func validate() throws {
        guard (depth ?? 0).isFinite, (0...1_000_000).contains(depth ?? 0) else { throw ModelingError("Fill depth must be 0...1000000 meters") }
        try bevel?.validate()
        if let bevel, bevel.width > 0, (depth ?? 0) == 0 { throw ModelingError("A bevelled fill needs depth") }
    }
}

/// Shape kind `curve`: splines that become geometry. A `bevel` is carried
/// along each spline with rotation-minimising frames; a `fill` turns the
/// closed splines of the XY plane into faces. The result is an ordinary
/// polygon shape, so a modifier stack continues from it.
public struct CurveShape: Codable, Sendable, Equatable {
    public var splines: [Spline]
    /// Pieces per span, or the largest distance from the curve in meters. Default 12 per span.
    public var resolution: SplineResolution?
    public var bevel: CurveBevel?
    public var fill: CurveFill?

    public init(splines: [Spline], resolution: SplineResolution? = nil, bevel: CurveBevel? = nil, fill: CurveFill? = nil) {
        self.splines = splines
        self.resolution = resolution
        self.bevel = bevel
        self.fill = fill
    }

    var layout: SplineResolution { resolution ?? SplineResolution(segments: 12) }

    func validate() throws {
        guard !splines.isEmpty else { throw ModelingError("A curve shape needs at least one spline") }
        try Spline.validate(splines)
        try layout.validate()
        guard bevel != nil || fill != nil else {
            throw ModelingError("A curve shape needs a bevel to carry along its splines or a fill for its closed ones")
        }
        try fill?.validate()
        if let parts = fill?.parts {
            guard parts.count == splines.count, parts.allSatisfy({ (0...65535).contains($0) }) else {
                throw ModelingError("Fill parts needs one part, 0...65535, for each of the \(splines.count) splines")
            }
        }
    }

    /// The splines of each fill part, by part.
    var fillGroups: [(part: Int, splines: Set<Int>)] {
        guard let parts = fill?.parts else { return [(0, Set(splines.indices))] }
        return Set(parts).sorted().map { part in (part, Set(splines.indices.filter { parts[$0] == part })) }
    }

    /// The polygons this curve makes.
    public func polygons() throws -> PolyMesh {
        try validate()
        var builder = PolyBuilder(positions: [])
        if let bevel {
            let section = try bevel.section(layout)
            for (i, spline) in splines.enumerated() {
                do { try Self.tube(spline, section: section, caps: bevel.caps ?? true, resolution: layout, into: &builder) }
                catch let error as ModelingError { throw ModelingError("Spline \(i): \(error.description)") }
            }
        }
        if let fill {
            let groups = try fillGroups.compactMap { group -> (Int, [PlanarArea], Double)? in
                guard splines.indices.contains(where: { group.splines.contains($0) && splines[$0].isClosed }) else { return nil }
                let (areas, z) = try fillAreas(rule: fill.rule ?? .nonzero, only: group.splines)
                return (group.part, areas, z)
            }
            guard !groups.isEmpty else { throw ModelingError("A fill needs at least one closed spline") }
            var low = D2(repeating: .infinity), high = D2(repeating: -.infinity)
            for (_, areas, _) in groups {
                for area in areas { for p in area.outer.points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) } }
            }
            guard groups.allSatisfy({ abs($0.2 - groups[0].2) <= 1e-5 * max(1, abs(groups[0].2)) }) else {
                throw ModelingError("The fill's parts lie at different heights; a fill needs all its splines flat at one height")
            }
            for (part, areas, z) in groups {
                var solid = PlanarSolid(depth: Double(fill.depth ?? 0), bevel: fill.bevel, caps: fill.caps ?? .ngons) { p, h in
                    V3(Float(p.x), Float(p.y), Float(z + h))
                }
                solid.part = part
                try solid.build(areas, into: &builder, uvScale: 1 / max(high.x - low.x, high.y - low.y, 1e-9))
            }
        }
        guard builder.faceCount > 0 else { throw ModelingError("The curve makes no faces") }
        return try builder.build()
    }

    /// The narrowest the fill's bevel becomes where the outline is too thin for its full width, or nil when it keeps its width.
    public func bevelNarrowest() throws -> Double? {
        guard let fill, fill.bevel != nil else { return nil }
        try validate()
        let solid = PlanarSolid(depth: Double(fill.depth ?? 0), bevel: fill.bevel, caps: fill.caps ?? .ngons)
        var result: Double?
        for group in fillGroups where group.splines.contains(where: { splines[$0].isClosed }) {
            let (areas, _) = try fillAreas(rule: fill.rule ?? .nonzero, only: group.splines)
            if let n = try solid.narrowest(areas) { result = min(result ?? n, n) }
        }
        return result
    }

    /// The closed splines as clean areas in their shared XY plane, and that plane's height.
    func fillAreas(rule: PlanarFill, only: Set<Int>? = nil) throws -> ([PlanarArea], Double) {
        var loops: [PlanarLoop] = [], z: Double?
        for (i, spline) in splines.enumerated() where spline.isClosed && only?.contains(i) != false {
            let samples = spline.samples(layout).dropLast()
            for s in samples {
                if z == nil { z = s.position.z }
                guard abs(s.position.z - z!) <= 1e-5 * max(1, abs(z!)) else {
                    throw ModelingError("Spline \(i) leaves the XY plane of the first closed spline; a fill needs all its splines flat at one height")
                }
            }
            loops.append(PlanarLoop(samples.map { D2($0.position.x, $0.position.y) }, corners: samples.map(\.corner)))
        }
        guard let z else { throw ModelingError("A fill needs at least one closed spline") }
        let areas = try PlanarLoops.resolve(loops, rule: rule)
        guard !areas.isEmpty else { throw ModelingError("The closed splines enclose no area") }
        return (areas, z)
    }

    /// Rotation-minimising frames along samples: unit side (section x) at each.
    /// A closed run spreads the turn it gains on the way round evenly along its length.
    static func frames(_ samples: [SplineSample], closed: Bool) -> [D3] {
        func unit(_ v: D3) -> D3 { let l = (v * v).sum().squareRoot(); return l > 0 ? v / l : .zero }
        func cross(_ a: D3, _ b: D3) -> D3 { D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
        let t0 = samples[0].tangent
        let up = abs(t0.z) < 0.999 ? D3(0, 0, 1) : D3(0, 1, 0)
        var side = unit(cross(up, t0)), result = [side]
        for k in 1..<samples.count {
            // Double reflection (Wang et al.) carries the side along without twisting it.
            let v1 = samples[k].position - samples[k - 1].position, c1 = (v1 * v1).sum()
            guard c1 > 1e-30 else { result.append(side); continue }
            let rl = side - v1 * (2 / c1 * (v1 * side).sum())
            let tl = samples[k - 1].tangent - v1 * (2 / c1 * (v1 * samples[k - 1].tangent).sum())
            let v2 = samples[k].tangent - tl, c2 = (v2 * v2).sum()
            side = unit(c2 > 1e-30 ? rl - v2 * (2 / c2 * (v2 * rl).sum()) : rl)
            side = unit(side - samples[k].tangent * (side * samples[k].tangent).sum())
            result.append(side)
        }
        if closed, samples.count > 2 {
            // Carry once more across the seam, then unwind the gap evenly by distance.
            let last = samples.count - 1
            let v1 = samples[0].position - samples[last].position, c1 = (v1 * v1).sum()
            var home = result[last]
            if c1 > 1e-30 {
                let rl = home - v1 * (2 / c1 * (v1 * home).sum())
                let tl = samples[last].tangent - v1 * (2 / c1 * (v1 * samples[last].tangent).sum())
                let v2 = samples[0].tangent - tl, c2 = (v2 * v2).sum()
                home = unit(c2 > 1e-30 ? rl - v2 * (2 / c2 * (v2 * rl).sum()) : rl)
            }
            let drift = atan2((cross(home, result[0]) * t0).sum(), (home * result[0]).sum())
            var along = [0.0]
            for k in 1..<samples.count {
                let d = samples[k].position - samples[k - 1].position
                along.append(along[k - 1] + (d * d).sum().squareRoot())
            }
            let total = along[last] + (v1 * v1).sum().squareRoot()
            for k in 1..<samples.count {
                let angle = drift * along[k] / total, t = samples[k].tangent, s = result[k]
                result[k] = s * cos(angle) + cross(t, s) * sin(angle) + t * ((t * s).sum() * (1 - cos(angle)))
            }
        }
        return result
    }

    /// One spline swept with the section: rings of vertices, quads between them, caps at open ends.
    static func tube(_ spline: Spline, section: (points: [D2], closed: Bool, corners: [Bool]), caps: Bool,
                     resolution: SplineResolution, into builder: inout PolyBuilder) throws {
        let curve = SplineCurve(spline)
        var samples = curve.samples(resolution)
        let closed = spline.isClosed
        if closed { samples.removeLast() }
        guard samples.count >= 2 else { throw ModelingError("is too short to carry a bevel") }
        let sides = section.points, n = sides.count
        let frames = frames(samples, closed: closed)
        func cross(_ a: D3, _ b: D3) -> D3 { D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
        func unit(_ v: D3) -> D3 { let l = (v * v).sum().squareRoot(); return l > 0 ? v / l : .zero }
        var perimeter = 0.0
        for j in 0..<(section.closed ? n : n - 1) { perimeter += length2(sides[(j + 1) % n] - sides[j]).squareRoot() }
        var along = [0.0]
        for k in 1..<samples.count {
            let d = samples[k].position - samples[k - 1].position
            along.append(along[k - 1] + (d * d).sum().squareRoot())
        }
        if closed {
            let d = samples[0].position - samples[samples.count - 1].position
            along.append(along[along.count - 1] + (d * d).sum().squareRoot())
        }
        let scaleV = 1 / max(perimeter, 1e-9)
        var rings: [[Int]] = []
        for (k, s) in samples.enumerated() {
            let t = s.tangent
            var side = frames[k]
            var mitre: (D3, Double)?
            if s.corner {
                let before = curve.tangent(s.t - 1e-7 < 0 ? Double(curve.spans) - 1e-7 : s.t - 1e-7)
                let bisector = unit(before + t)
                guard (before * t).sum() > -0.95 else { throw ModelingError("turns back on itself at parameter \(s.t); round the corner or add points") }
                // Sections at a corner lie in the plane halfway between the spans and stretch across it.
                side = unit(side - bisector * (side * bisector).sum())
                let across = t - before
                if (across * across).sum() > 1e-18 { mitre = (unit(across), 1 / (before * bisector).sum() - 1) }
            }
            let axis = s.corner ? unit(curve.tangent(s.t - 1e-7 < 0 ? Double(curve.spans) - 1e-7 : s.t - 1e-7) + t) : t
            let up = cross(axis, side)
            let c = cos(s.tilt), sn = sin(s.tilt)
            let x = side * c + up * sn, y = up * c - side * sn
            if s.radius <= 1e-9 {
                rings.append([builder.vertex(V3(s.position))])
                continue
            }
            var ring: [Int] = []
            for j in 0..<n {
                let q = sides[j] * s.radius
                var offset = x * q.x + y * q.y
                if let (direction, stretch) = mitre { offset += direction * ((offset * direction).sum() * stretch) }
                ring.append(builder.vertex(V3(s.position + offset)))
            }
            rings.append(ring)
        }
        var aroundU = [0.0]
        for j in 0..<n { aroundU.append(aroundU[j] + length2(sides[(j + 1) % n] - sides[j]).squareRoot()) }
        let spans = closed ? samples.count : samples.count - 1, columns = section.closed ? n : n - 1
        for k in 0..<spans {
            let a = rings[k], b = rings[(k + 1) % samples.count]
            let v0 = Float(along[k] * scaleV), v1 = Float(along[k + 1] * scaleV)
            for j in 0..<columns {
                let j2 = (j + 1) % n
                let u0 = Float(aroundU[j] / max(aroundU[n], 1e-12)), u1 = Float(aroundU[j + 1] / max(aroundU[n], 1e-12))
                var face: [(Int, V2)] = []
                let corners = [(a.count == 1 ? a[0] : a[j], V2(u0, v0)), (a.count == 1 ? a[0] : a[j2], V2(u1, v0)),
                               (b.count == 1 ? b[0] : b[j2], V2(u1, v1)), (b.count == 1 ? b[0] : b[j], V2(u0, v1))]
                for c in corners where face.last?.0 != c.0 { face.append(c) }
                if face.count > 1, face[0].0 == face[face.count - 1].0 { face.removeLast() }
                guard face.count >= 3 else { continue }
                builder.face(face.map(\.0), face.map(\.1), part: 0)
            }
            if samples[k].corner, a.count > 1 {
                for j in 0..<columns { builder.setFlag(a[j], a[(j + 1) % n], EdgeFlags(sharp: true)) }
            }
        }
        for j in 0..<n where section.corners[j] {
            for k in 0..<spans {
                let a = rings[k], b = rings[(k + 1) % samples.count]
                if a.count > 1, b.count > 1 { builder.setFlag(a[j], b[j], EdgeFlags(sharp: true)) }
            }
        }
        if !closed, caps, section.closed {
            for (k, facing) in [(0, -1.0), (samples.count - 1, 1.0)] where rings[k].count > 1 {
                let ring = facing > 0 ? rings[k] : rings[k].reversed()
                let uvs = (facing > 0 ? Array(sides) : sides.reversed()).map { V2(Float($0.x * scaleV + 0.5), Float($0.y * scaleV + 0.5)) }
                builder.face(ring, uvs, part: 0)
                for j in 0..<n { builder.setFlag(rings[k][j], rings[k][(j + 1) % n], EdgeFlags(sharp: true)) }
            }
        }
    }
}
