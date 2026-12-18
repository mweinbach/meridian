import Foundation

/// An outline moved inward by a distance, edge by edge, as a straight
/// skeleton does it: each edge slides along its normal, and an edge that
/// shrinks to nothing on the way is dropped so its neighbours meet. Every
/// original point keeps a node on the moved outline, so the two can be
/// joined by quads (triangles where an edge collapsed).
struct PlanarInset {
    var nodes: [D2]
    /// Node of each original point.
    var node: [Int]

    /// Inset a loop whose filled side is on its left by `distance` meters.
    init(_ loop: [D2], by distance: Double) throws {
        let n = loop.count
        guard distance > 0 else {
            nodes = loop
            node = Array(loop.indices)
            return
        }
        var direction: [D2] = [], normal: [D2] = []
        for i in 0..<n {
            let d = loop[(i + 1) % n] - loop[i], l = length2(d).squareRoot()
            let u = l > 0 ? d / l : D2(1, 0)
            direction.append(u)
            normal.append(D2(-u.y, u.x))
        }
        // Where the moved lines of edges a and b meet at time t.
        func meet(_ a: Int, _ b: Int, _ t: Double) -> D2 {
            let pa = loop[a] + normal[a] * t, pb = loop[b] + normal[b] * t
            let denominator = direction[a].x * direction[b].y - direction[a].y * direction[b].x
            if abs(denominator) < 1e-12 {
                return (pa + pb + direction[a] * length2(loop[(a + 1) % n] - loop[a]).squareRoot()) / 2
            }
            let q = pb - pa
            let s = (q.x * direction[b].y - q.y * direction[b].x) / denominator
            return pa + direction[a] * s
        }
        var active = Array(0..<n)
        while true {
            guard active.count >= 3 else { throw ModelingError("collapses") }
            let m = active.count
            var earliest: (time: Double, slot: Int)?
            for k in 0..<m {
                let before = active[(k + m - 1) % m], edge = active[k], after = active[(k + 1) % m]
                let length0 = ((meet(edge, after, 0) - meet(before, edge, 0)) * direction[edge]).sum()
                let lengthT = ((meet(edge, after, distance) - meet(before, edge, distance)) * direction[edge]).sum()
                guard lengthT < 0 else { continue }
                let time = length0 <= 0 ? 0 : distance * length0 / (length0 - lengthT)
                if earliest == nil || time < earliest!.time { earliest = (time, k) }
            }
            guard let (_, slot) = earliest else { break }
            active.remove(at: slot)
        }
        let m = active.count
        nodes = (0..<m).map { meet(active[($0 + m - 1) % m], active[$0], distance) }
        // Point j sits between edges j - 1 and j: its node is the one ending at the first active edge at or after j.
        var owner = [Int](repeating: 0, count: n), k = 0
        for j in 0..<n {
            while k < m && active[k] < j { k += 1 }
            owner[j] = k == m ? 0 : k
        }
        node = owner
    }
}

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

    public init(width: Float, depth: Float? = nil, segments: Int? = nil, round: Bool? = nil) {
        self.width = width
        self.depth = depth
        self.segments = segments
        self.round = round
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
struct PlanarSolid {
    var depth: Double
    var bevel: PlanarBevel?
    var caps: PlanarCaps
    /// Places a planar point at a height along the extrusion.
    var place: (D2, Double) -> V3 = { V3(Float($0.x), Float($0.y), Float($1)) }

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

    /// The widest bevel that keeps every inset outline clean, found by halving.
    static func widestBevel(_ areas: [PlanarArea], below width: Double) -> Double {
        var low = 0.0, high = width
        for _ in 0..<20 {
            let mid = (low + high) / 2
            if (try? check(areas, inset: mid)) != nil { low = mid } else { high = mid }
        }
        return low
    }

    /// Inset every loop of every area and confirm the results stay simple and apart.
    @discardableResult
    static func check(_ areas: [PlanarArea], inset: Double) throws -> [[PlanarInset]] {
        var result: [[PlanarInset]] = []
        for area in areas {
            var insets: [PlanarInset] = [], segments: [(D2, D2)] = []
            for loop in area.loops {
                let inset = try PlanarInset(loop.points, by: inset)
                let original = loop.doubledArea, moved = PlanarLoop(inset.nodes).doubledArea
                guard inset.nodes.count >= 3, (original > 0) == (moved > 0), abs(moved) > 1e-24 else { throw ModelingError("collapses") }
                let m = inset.nodes.count
                for k in 0..<m { segments.append((inset.nodes[k], inset.nodes[(k + 1) % m])) }
                insets.append(inset)
            }
            if inset > 0 {
                // Edges that touch only at their shared end are fine; any other meeting is a crossing.
                var start = 0, owners: [(Int, Int)] = []
                for inset in insets {
                    for k in 0..<inset.nodes.count { owners.append((start, k)) }
                    start += inset.nodes.count
                }
                for (i, j) in PlanarLoops.candidatePairs(segments) {
                    let a = segments[i], b = segments[j]
                    let hits = PlanarLoops.intersections(a.0, a.1, b.0, b.1, epsilon: 0)
                    for (t, u) in hits {
                        let atEnds = (t <= 1e-9 || t >= 1 - 1e-9) && (u <= 1e-9 || u >= 1 - 1e-9)
                        let adjacent = a.1 == b.0 || b.1 == a.0
                        if atEnds && adjacent { continue }
                        throw ModelingError("crosses")
                    }
                }
                // Without crossing, a grown hole may still have swallowed the outline or another hole.
                let loops = insets.map { PlanarLoop($0.nodes) }
                for h in loops.indices.dropFirst() {
                    guard loops[0].winding(loops[h].points[0]) != 0 else { throw ModelingError("leaves its outline") }
                    for other in loops.indices.dropFirst() where other != h && loops[other].winding(loops[h].points[0]) != 0 {
                        throw ModelingError("swallows a hole")
                    }
                }
            }
            result.append(insets)
        }
        return result
    }

    /// Add the solid's faces to `builder`, part 0. `scale` sets texture coordinates per meter.
    func build(_ areas: [PlanarArea], into builder: inout PolyBuilder, uvScale: Double) throws {
        let rings = try rings()
        var insetsByRing: [[[PlanarInset]]] = []
        var cache: [Double: [[PlanarInset]]] = [:]
        for ring in rings {
            if let hit = cache[ring.inset] { insetsByRing.append(hit); continue }
            do {
                let insets = try Self.check(areas, inset: ring.inset)
                cache[ring.inset] = insets
                insetsByRing.append(insets)
            } catch {
                let widest = Self.widestBevel(areas, below: ring.inset)
                throw ModelingError("A bevel \(Float(bevel?.width ?? 0)) m wide is too wide for this outline: it would cross itself or close a gap. The widest that fits is about \(Float(widest * 0.98)) m")
            }
        }
        for (a, area) in areas.enumerated() {
            let loops = area.loops
            // Vertex of each ring, loop and node.
            var ids: [[[Int]]] = []
            for (r, ring) in rings.enumerated() {
                ids.append(loops.indices.map { l in insetsByRing[r][a][l].nodes.map { builder.vertex(place($0, ring.z)) } })
            }
            // Walls and bevel rows.
            for (l, loop) in loops.enumerated() where rings.count > 1 {
                let n = loop.points.count
                var around = [0.0]
                for i in 0..<n { around.append(around[i] + length2(loop.points[(i + 1) % n] - loop.points[i]).squareRoot()) }
                for r in 0..<(rings.count - 1) {
                    let low = insetsByRing[r][a][l], high = insetsByRing[r + 1][a][l]
                    let v0 = Float((rings[r].z + depth / 2) * uvScale), v1 = Float((rings[r + 1].z + depth / 2) * uvScale)
                    for i in 0..<n {
                        let j = (i + 1) % n
                        let corners = [(ids[r][l][low.node[i]], V2(Float(around[i] * uvScale), v0)),
                                       (ids[r][l][low.node[j]], V2(Float(around[i + 1] * uvScale), v0)),
                                       (ids[r + 1][l][high.node[j]], V2(Float(around[i + 1] * uvScale), v1)),
                                       (ids[r + 1][l][high.node[i]], V2(Float(around[i] * uvScale), v1))]
                        var face: [(Int, V2)] = []
                        for c in corners where face.last?.0 != c.0 && !(face.count == 3 && face[0].0 == c.0) { face.append(c) }
                        if face.count > 1, face[0].0 == face[face.count - 1].0 { face.removeLast() }
                        guard face.count >= 3 else { continue }
                        builder.face(face.map(\.0), face.map(\.1), part: 0)
                    }
                    for i in 0..<n where loop.corners[i] {
                        let u = ids[r][l][low.node[i]], v = ids[r + 1][l][high.node[i]]
                        if u != v { builder.setFlag(u, v, EdgeFlags(sharp: true)) }
                    }
                    if rings[r].crease || rings[r + 1].crease {
                        for (ring, inset) in [(r, low), (r + 1, high)] where rings[ring].crease {
                            let m = inset.nodes.count
                            for k in 0..<m { builder.setFlag(ids[ring][l][k], ids[ring][l][(k + 1) % m], EdgeFlags(sharp: true)) }
                        }
                    }
                }
            }
            // Caps: the front faces +Z; the back, when there is depth, faces -Z.
            let capRings = depth > 0 ? [rings.count - 1, 0] : [0]
            for r in capRings {
                let insets = insetsByRing[r][a]
                var points: [D2] = [], vertex: [Int] = []
                var moved = PlanarArea(outer: PlanarLoop(insets[0].nodes), holes: [])
                for (l, inset) in insets.enumerated() {
                    points += inset.nodes
                    vertex += ids[r][l]
                    if l > 0 { moved.holes.append(PlanarLoop(inset.nodes)) }
                }
                let front = r == rings.count - 1
                func uv(_ p: D2) -> V2 { V2(Float(p.x * uvScale), Float((front ? p.y : -p.y) * uvScale)) }
                var faces: [[Int]]
                if caps == .ngons && moved.holes.isEmpty {
                    faces = [Array(points.indices)]
                } else {
                    var (all, triangles) = try PlanarTriangulation.triangles(moved)
                    var fixed = Set<SIMD2<Int>>(), start = 0
                    for loop in moved.loops {
                        let m = loop.points.count
                        for k in 0..<m { fixed.insert(SIMD2(min(start + k, start + (k + 1) % m), max(start + k, start + (k + 1) % m))) }
                        start += m
                    }
                    PlanarTriangulation.improve(&triangles, all, fixed: fixed)
                    faces = caps == .ngons ? PlanarTriangulation.convexPieces(triangles, all)
                        : stride(from: 0, to: triangles.count, by: 3).map { Array(triangles[$0..<($0 + 3)]) }
                    all = []
                }
                for face in faces {
                    let ordered = front ? face : face.reversed()
                    builder.face(ordered.map { vertex[$0] }, ordered.map { uv(points[$0]) }, part: 0)
                }
            }
        }
    }
}
