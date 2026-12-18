import Foundation

/// How an extruded outline's edges are rounded or cut.
public struct PlanarBevel: Codable, Sendable, Equatable {
    /// How far the bevel reaches in from the outline, meters.
    public var width: Float
    /// How far it reaches along the extrusion, meters. Default `width`.
    public var depth: Float?
    /// Rows of faces across the bevel, 1...32. Default 4 when round, 1 when straight.
    public var segments: Int?
    /// A quarter round (default) or a straight cut.
    public var round: Bool?
    /// Narrow the bevel where the outline is too thin for its full width (default true);
    /// false refuses such an outline instead, naming the widest bevel that fits.
    public var clamp: Bool?

    public init(width: Float, depth: Float? = nil, segments: Int? = nil, round: Bool? = nil, clamp: Bool? = nil) {
        self.width = width
        self.depth = depth
        self.segments = segments
        self.round = round
        self.clamp = clamp
    }

    var isRound: Bool { round ?? true }
    var rows: Int { segments ?? (isRound ? 4 : 1) }
    var rise: Float { depth ?? width }

    func validate() throws {
        guard width.isFinite, (0...1_000_000).contains(width) else { throw ModelingError("Bevel width must be 0...1000000 meters") }
        guard rise.isFinite, (0...1_000_000).contains(rise) else { throw ModelingError("Bevel depth must be 0...1000000 meters") }
        guard (1...32).contains(rows) else { throw ModelingError("Bevel segments must be 1...32") }
    }
}

/// How a flat face is cut into polygons: one n-gon per area without holes
/// and convex n-gons around holes, or all triangles.
public enum PlanarCaps: String, Codable, Sendable, CaseIterable { case ngons, triangles }

/// Builds a closed solid (or a flat sheet when `depth` is 0) from planar
/// areas: the areas as caps at the back and front, straight walls between,
/// and bevel rows rounding or cutting the edges where they meet.
///
/// The bevel stands on the area's straight skeleton (`PlanarSkeleton`): it is
/// the requested width wherever the outline has room, and where a stroke or a
/// neck between a hole and its outline is thinner than twice the width, the
/// bevels of its two sides meet in a ridge instead.
struct PlanarSolid {
    var depth: Double
    var bevel: PlanarBevel?
    var caps: PlanarCaps
    /// Places a planar point at a height along the extrusion.
    var place: (D2, Double) -> V3 = { V3(Float($0.x), Float($0.y), Float($1)) }
    /// The part every face goes into.
    var part = 0

    /// Rings from the back cap to the front cap: inset and height.
    func rings() throws -> [(inset: Double, z: Double, crease: Bool)] {
        let half = depth / 2
        guard let bevel, bevel.width > 0, depth > 0 else {
            return depth > 0 ? [(0, -half, true), (0, half, true)] : [(0, 0, true)]
        }
        let w = Double(bevel.width), h = Double(bevel.rise), s = bevel.rows
        guard depth >= 2 * h - 1e-12 else {
            throw ModelingError("Depth \(depth) m is less than twice the bevel depth \(h) m")
        }
        var profile: [(Double, Double)] = []
        for k in 0...s {
            let f = Double(k) / Double(s)
            if bevel.isRound { profile.append((w * (1 - cos(f * .pi / 2)), h * sin(f * .pi / 2))) }
            else { profile.append((w * f, h * f)) }
        }
        let straight = !bevel.isRound
        var result: [(Double, Double, Bool)] = []
        for k in stride(from: s, through: 0, by: -1) {
            result.append((profile[k].0, -half + h - profile[k].1, straight && (k == 0 || k == s)))
        }
        for k in 0...s {
            if k == 0, half - h <= -half + h + 1e-12 { continue }
            result.append((profile[k].0, half - h + profile[k].1, straight && (k == 0 || k == s)))
        }
        return result
    }

    /// The bevel's insets from the wall (0) to the cap (its width), one per row boundary.
    static func insets(_ bevel: PlanarBevel) -> [Double] {
        let s = bevel.rows, w = Double(bevel.width)
        return (0...s).map { k -> Double in
            let f = Double(k) / Double(s)
            return bevel.isRound ? w * (1 - cos(f * .pi / 2)) : w * f
        }
    }

    /// The narrowest the bevel becomes on `areas`, or nil when it keeps its full width everywhere.
    func narrowest(_ areas: [PlanarArea]) throws -> Double? {
        guard let bevel, bevel.width > 0, depth > 0 else { return nil }
        let levels = Array(Self.insets(bevel).dropFirst())
        return try areas.compactMap { try PlanarSkeleton($0, levels: levels).narrowest }.min()
    }

    /// Add the solid's faces to `builder`, in `part`. `uvScale` sets texture coordinates per meter.
    /// Returns the narrowest the bevel became, when the outline was too thin for its full width somewhere.
    @discardableResult
    func build(_ areas: [PlanarArea], into builder: inout PolyBuilder, uvScale: Double) throws -> Double? {
        let rings = try rings()
        guard let bevel, bevel.width > 0, depth > 0 else {
            try buildPlain(areas, rings: rings, into: &builder, uvScale: uvScale)
            return nil
        }
        // The profile from the wall up to the cap: insets (the skeleton's levels) and heights above the wall.
        let s = bevel.rows, half = depth / 2, h = Double(bevel.rise), base = half - h
        let allLevels = Self.insets(bevel)
        let fullHeights = (0...s).map { k -> Double in
            let f = Double(k) / Double(s)
            return bevel.isRound ? h * sin(f * .pi / 2) : h * f
        }
        let levels = Array(allLevels.dropFirst())
        var skeletons: [PlanarSkeleton] = []
        skeletons.reserveCapacity(areas.count)
        for (index, area) in areas.enumerated() {
            do { skeletons.append(try PlanarSkeleton(area, levels: levels)) }
            catch { throw Self.bevelError(outline: index + 1, area: area, bevel: bevel) }
        }
        let narrowest = skeletons.compactMap(\.narrowest).min()
        if let narrowest, bevel.clamp == false {
            throw ModelingError("A bevel \(bevel.width) m wide is too wide for this outline: it would cross itself or close a gap. "
                                + "The widest that fits is about \(Float(narrowest * 0.98)) m")
        }
        /// Height above the wall at inset `t`, along the profile.
        func rise(_ t: Double) -> Double {
            if t <= 0 { return 0 }
            for k in 1..<allLevels.count where t <= allLevels[k] {
                let f = (t - allLevels[k - 1]) / (allLevels[k] - allLevels[k - 1])
                return fullHeights[k - 1] + (fullHeights[k] - fullHeights[k - 1]) * f
            }
            return fullHeights[s]
        }
        let shared = base <= 1e-12
        let straight = !bevel.isRound
        for (areaIndex, skeleton) in skeletons.enumerated() {
            let loops = skeleton.loops
            var frontIDs = [Int](repeating: -1, count: skeleton.points.count), backIDs = frontIDs
            func top(_ p: Int) -> Int {
                if frontIDs[p] < 0 { frontIDs[p] = builder.vertex(place(skeleton.points[p], base + rise(skeleton.times[p]))) }
                return frontIDs[p]
            }
            func bottom(_ p: Int) -> Int {
                if shared && skeleton.times[p] <= 0 { return top(p) }
                if backIDs[p] < 0 { backIDs[p] = builder.vertex(place(skeleton.points[p], -base - rise(skeleton.times[p]))) }
                return backIDs[p]
            }
            /// Planar texture coordinates of a cap point; the back mirrors V.
            func uv(_ p: D2, _ side: Double) -> V2 { V2(Float(p.x * uvScale), Float(side * p.y * uvScale)) }
            // Distance along each loop to each of its points, for texture coordinates.
            let around = loops.map { loop -> [Double] in
                let n = loop.points.count
                var result = [0.0]
                for i in 0..<n { result.append(result[i] + length2(loop.points[(i + 1) % n] - loop.points[i]).squareRoot()) }
                return result
            }
            // Walls.
            if !shared {
                let v0 = Float((-base + half) * uvScale), v1 = Float((base + half) * uvScale)
                for (l, loop) in loops.enumerated() {
                    let n = loop.points.count
                    for i in 0..<n {
                        let j = (i + 1) % n, a = skeleton.start[l][i], b = skeleton.start[l][j]
                        builder.face([bottom(a), bottom(b), top(b), top(a)],
                                     [V2(Float(around[l][i] * uvScale), v0), V2(Float(around[l][i + 1] * uvScale), v0),
                                      V2(Float(around[l][i + 1] * uvScale), v1), V2(Float(around[l][i] * uvScale), v1)], part: part)
                        if loop.corners[i] { builder.setFlag(bottom(a), top(a), EdgeFlags(sharp: true)) }
                    }
                }
            }
            // Bevel faces, front and back.
            for face in skeleton.faces {
                let loop = loops[face.loop], i = face.edge, origin = loop.points[i]
                let next = loop.points[(i + 1) % loop.points.count]
                let direction = (next - origin) / length2(next - origin).squareRoot()
                func uv(_ p: Int, _ z: Double) -> V2 {
                    V2(Float((around[face.loop][i] + ((skeleton.points[p] - origin) * direction).sum()) * uvScale), Float((z + half) * uvScale))
                }
                builder.face(face.points.map(top), face.points.map { uv($0, base + rise(skeleton.times[$0])) }, part: part)
                let reversed = Array(face.points.reversed())
                builder.face(reversed.map(bottom), reversed.map { uv($0, -base - rise(skeleton.times[$0])) }, part: part)
            }
            for (a, b) in skeleton.creases {
                builder.setFlag(top(a), top(b), EdgeFlags(sharp: true))
                builder.setFlag(bottom(a), bottom(b), EdgeFlags(sharp: true))
            }
            if straight {
                for loop in skeleton.start + skeleton.top {
                    for k in loop.indices {
                        let a = loop[k], b = loop[(k + 1) % loop.count]
                        builder.setFlag(top(a), top(b), EdgeFlags(sharp: true))
                        builder.setFlag(bottom(a), bottom(b), EdgeFlags(sharp: true))
                    }
                }
            }
            // Caps over what is left of the outline at full width.
            for (outer, holes) in Self.nest(skeleton.top, skeleton.points) {
                let ids = [outer] + holes
                var area = PlanarArea(outer: PlanarLoop(outer.map { skeleton.points[$0] }),
                                      holes: holes.map { PlanarLoop($0.map { skeleton.points[$0] }) })
                area.outer.corners = [Bool](repeating: false, count: outer.count)
                let pieces: [[Int]]
                do { pieces = try capFaces(area) }
                catch { throw Self.bevelError(outline: areaIndex + 1, area: areas[areaIndex], bevel: bevel) }
                let all = ids.flatMap { $0 }
                for face in pieces {
                    builder.face(face.map { top(all[$0]) }, face.map { uv(skeleton.points[all[$0]], 1) }, part: part)
                    let reversed = Array(face.reversed())
                    builder.face(reversed.map { bottom(all[$0]) }, reversed.map { uv(skeleton.points[all[$0]], -1) }, part: part)
                }
            }
        }
        return narrowest
    }

    /// Actionable message when a bevel cannot be closed on an outline, estimating the widest width that builds.
    static func bevelError(outline: Int, area: PlanarArea, bevel: PlanarBevel) -> ModelingError {
        var low = 0.0, high = Double(bevel.width)
        for _ in 0..<18 {
            let mid = (low + high) / 2
            var probe = bevel
            probe.width = Float(mid)
            let levels = Array(insets(probe).dropFirst())
            guard let last = levels.last, last > 0 else { low = mid; continue }
            if (try? PlanarSkeleton(area, levels: levels)) != nil { low = mid } else { high = mid }
        }
        if low > 0 {
            return ModelingError("Outline \(outline): bevel \(bevel.width) m wide could not be built. "
                                 + "The widest that fits is about \(Float(low * 0.98)) m")
        }
        return ModelingError("Outline \(outline): bevel \(bevel.width) m wide could not be built. Try a smaller bevel width")
    }

    /// Outer loops (anticlockwise) with the holes (clockwise) directly inside them, as point indices.
    static func nest(_ loops: [[Int]], _ points: [D2]) -> [(outer: [Int], holes: [[Int]])] {
        let shapes = loops.map { PlanarLoop($0.map { points[$0] }) }
        let areas = shapes.map(\.doubledArea)
        var result: [(outer: [Int], holes: [[Int]])] = [], owner: [Int: Int] = [:]
        for i in loops.indices where areas[i] > 0 {
            owner[i] = result.count
            result.append((loops[i], []))
        }
        var low = D2(repeating: .infinity), high = D2(repeating: -.infinity)
        for p in points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        let extent = max(high.x - low.x, high.y - low.y, 1e-12)
        for i in loops.indices where areas[i] < 0 {
            let hole = shapes[i].points, n = hole.count
            let k = (0..<n).max { length2(hole[($0 + 1) % n] - hole[$0]) < length2(hole[($1 + 1) % n] - hole[$1]) }!
            let a = hole[k], b = hole[(k + 1) % n], d = b - a, l = length2(d).squareRoot()
            let probe = (a + b) / 2 + D2(-d.y, d.x) / max(l, 1e-300) * (extent * 1e-9)
            var best: Int?
            for j in loops.indices where areas[j] > 0 && shapes[j].winding(probe) != 0 {
                if best == nil || areas[j] < areas[best!] { best = j }
            }
            if let best { result[owner[best]!].holes.append(loops[i]) }
        }
        return result
    }

    /// The polygons of a flat face: index lists into the outer loop's points followed by each hole's.
    func capFaces(_ area: PlanarArea) throws -> [[Int]] {
        let count = area.loops.reduce(0) { $0 + $1.points.count }
        if caps == .ngons && area.holes.isEmpty { return [Array(0..<count)] }
        let (all, triangles0) = try PlanarTriangulation.triangles(area)
        var triangles = triangles0
        var fixed = Set<SIMD2<Int>>(), start = 0
        for loop in area.loops {
            let m = loop.points.count
            for k in 0..<m { fixed.insert(SIMD2(min(start + k, start + (k + 1) % m), max(start + k, start + (k + 1) % m))) }
            start += m
        }
        PlanarTriangulation.improve(&triangles, all, fixed: fixed)
        return caps == .ngons ? PlanarTriangulation.convexPieces(triangles, all)
            : stride(from: 0, to: triangles.count, by: 3).map { Array(triangles[$0..<($0 + 3)]) }
    }

    /// Caps and straight walls without a bevel, or a single sheet when there is no depth.
    private func buildPlain(_ areas: [PlanarArea], rings: [(inset: Double, z: Double, crease: Bool)],
                            into builder: inout PolyBuilder, uvScale: Double) throws {
        for area in areas {
            let loops = area.loops
            let ids = rings.map { ring in loops.map { loop in loop.points.map { builder.vertex(place($0, ring.z)) } } }
            for (l, loop) in loops.enumerated() where rings.count > 1 {
                let n = loop.points.count
                var around = [0.0]
                for i in 0..<n { around.append(around[i] + length2(loop.points[(i + 1) % n] - loop.points[i]).squareRoot()) }
                let v0 = Float((rings[0].z + depth / 2) * uvScale), v1 = Float((rings[1].z + depth / 2) * uvScale)
                for i in 0..<n {
                    let j = (i + 1) % n
                    builder.face([ids[0][l][i], ids[0][l][j], ids[1][l][j], ids[1][l][i]],
                                 [V2(Float(around[i] * uvScale), v0), V2(Float(around[i + 1] * uvScale), v0),
                                  V2(Float(around[i + 1] * uvScale), v1), V2(Float(around[i] * uvScale), v1)], part: part)
                    if loop.corners[i] { builder.setFlag(ids[0][l][i], ids[1][l][i], EdgeFlags(sharp: true)) }
                }
                for r in 0..<2 {
                    for k in 0..<n { builder.setFlag(ids[r][l][k], ids[r][l][(k + 1) % n], EdgeFlags(sharp: true)) }
                }
            }
            // Caps: the front faces +Z; the back, when there is depth, faces -Z.
            let capRings = depth > 0 ? [rings.count - 1, 0] : [0]
            let vertexOrder = rings.map { $0 }.indices.map { r in ids[r].flatMap { $0 } }
            let points = loops.flatMap(\.points)
            let faces = try capFaces(area)
            for r in capRings {
                let front = r == rings.count - 1
                func uv(_ p: D2) -> V2 { V2(Float(p.x * uvScale), Float((front ? p.y : -p.y) * uvScale)) }
                for face in faces {
                    let ordered = front ? face : face.reversed()
                    builder.face(ordered.map { vertexOrder[r][$0] }, ordered.map { uv(points[$0]) }, part: part)
                }
            }
        }
    }
}
