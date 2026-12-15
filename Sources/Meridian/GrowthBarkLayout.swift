import Foundation

/// Texture coordinates for the wood that run along each branch, so a tiling
/// bark texture follows the grain. `u` goes round the branch a whole number
/// of repeats, `v` along it by distance. Each triangle takes the coordinates
/// of the branch nearest it. Where a branch leaves its parent its
/// coordinates start as the parent's and ease into its own over `blend`
/// radii, so the bark runs on across the fork; see `GrowthBarkJoin`.
struct GrowthBarkLayout: Sendable {
    let branches: [GrowthBranch]
    let floor: Float
    let tile: V2
    /// Repeats round each branch, from the girth at its base.
    let around: [Float]
    /// The branches that grow from each branch.
    let children: [[Int]]
    /// A box round each branch's wood, to tell quickly that a point is far from it.
    let boxes: [(low: V3, high: V3)]
    /// Metres over which each branch's bark eases out of its parent's. Zero for a trunk, and everywhere when the join is hard.
    var reach: [Float]
    /// The turn round each branch at which its coordinates wrap, set to face the fork.
    var phase: [Float]
    /// -1 where a branch's coordinates are turned half round to run the way its parent's do.
    var sense: [Float]
    /// What is added to a branch's coordinates so they meet its parent's under the fork.
    var shift: [V2]
    /// The turn round the parent at which the branch leaves it.
    var anchor: [Float]
    private let cell: Float
    private let buckets: [SIMD3<Int32>: [UInt32]]

    init(_ branches: [GrowthBranch], floor: Float, junction: Float, tile: V2, blend: Float) {
        self.branches = branches
        self.floor = floor
        self.tile = tile
        around = branches.map { max(1, (2 * .pi * max($0.radii[0], floor) / tile.x).rounded()) }
        var low = V3(repeating: .infinity), high = -low
        for b in branches { for p in b.points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) } }
        let cell = max(floor * 4, (high - low).max() / 96, 1e-4)
        var buckets: [SIMD3<Int32>: [UInt32]] = [:]
        for (i, b) in branches.enumerated() {
            for s in 1..<b.points.count {
                // Wide enough to hold the fillet the junction blend adds.
                let reach = max(b.radii[s - 1], b.radii[s], floor) * (1.5 + junction) + floor * 2
                let lo = pointwiseMin(b.points[s - 1], b.points[s]) - V3(repeating: reach)
                let hi = pointwiseMax(b.points[s - 1], b.points[s]) + V3(repeating: reach)
                let a = GrowthBarkLayout.key(lo, cell), z = GrowthBarkLayout.key(hi, cell)
                for x in a.x...z.x { for y in a.y...z.y { for w in a.z...z.z { buckets[SIMD3(x, y, w), default: []].append(UInt32(i << 10 | s)) } } }
            }
        }
        self.cell = cell
        self.buckets = buckets
        var children = [[Int]](repeating: [], count: branches.count)
        for (i, b) in branches.enumerated() where b.parent >= 0 { children[b.parent].append(i) }
        self.children = children
        boxes = branches.map { b in
            let r = V3(repeating: max(b.radii.max() ?? 0, floor))
            return (b.points.reduce(b.points[0], pointwiseMin) - r, b.points.reduce(b.points[0], pointwiseMax) + r)
        }
        reach = [Float](repeating: 0, count: branches.count)
        phase = reach
        anchor = reach
        sense = [Float](repeating: 1, count: branches.count)
        shift = [V2](repeating: V2(0, 0), count: branches.count)
        // A parent always comes before its children, so each join finds its parent's already made.
        if blend > 0 { for i in branches.indices where branches[i].parent >= 0 { join(i, blend: blend) } }
    }

    private static func key(_ p: V3, _ cell: Float) -> SIMD3<Int32> {
        SIMD3(Int32((p.x / cell).rounded(.down)), Int32((p.y / cell).rounded(.down)), Int32((p.z / cell).rounded(.down)))
    }

    /// Signed distance from a point to one segment's tapered capsule, and where along the segment it is nearest.
    func capsule(_ p: V3, _ b: Int, _ s: Int) -> (distance: Float, t: Float, axis: Float) {
        let branch = branches[b], a = branch.points[s - 1], e = branch.points[s] - a
        let t = dot(e, e) > 0 ? max(0, min(1, dot(p - a, e) / dot(e, e))) : 0
        let axis = length(p - (a + e * t))
        return (axis - max(branch.radii[s - 1], floor) * (1 - t) - max(branch.radii[s], floor) * t, t, axis)
    }

    /// The branch whose surface lies nearest a point on the wood.
    func owner(_ p: V3) -> Int {
        var best = Float.infinity, pick = 0
        if let list = buckets[GrowthBarkLayout.key(p, cell)] {
            for code in list {
                let b = Int(code >> 10), s = Int(code & 1023), d = capsule(p, b, s).distance
                if d < best || (d == best && b < pick) { (best, pick) = (d, b) }
            }
            return pick
        }
        for b in branches.indices { for s in 1..<branches[b].points.count {
            let d = capsule(p, b, s).distance
            if d < best { (best, pick) = (d, b) }
        } }
        return pick
    }

    /// Where a point is on one branch: the turn round it from where its
    /// coordinates wrap, 0..<1, and the distance along it from its base.
    func place(_ p: V3, on b: Int) -> (turn: Float, along: Float) {
        let branch = branches[b]
        var best = Float.infinity, segment = 1, t: Float = 0
        for s in 1..<branch.points.count {
            let c = capsule(p, b, s)
            if c.axis < best { (best, segment, t) = (c.axis, s, c.t) }
        }
        let a = branch.points[segment - 1], e = branch.points[segment] - a
        // Below the base an eased branch counts on downward, where a hard join holds the base's value.
        if segment == 1, t == 0, reach[b] > 0, dot(e, e) > 0 { t = min(0, dot(p - a, e) / dot(e, e)) }
        let tangent = length(e) > 0 ? normalized(e) : V3(0, 1, 0), mix = max(0, t)
        var normal = branch.normals[segment - 1] * (1 - mix) + branch.normals[segment] * mix
        normal = normalized(normal - tangent * dot(normal, tangent))
        let side = cross(tangent, normal), r = p - (a + e * t)
        var turn = atan2f(dot(r, side), dot(r, normal)) / (2 * .pi) + 0.5 - phase[b]
        turn -= turn.rounded(.down)
        return (turn, branch.along[segment - 1] + (branch.along[segment] - branch.along[segment - 1]) * t)
    }

    /// The shaded wood with bark coordinates, split along seams.
    func apply(_ vertices: [Vertex], _ indices: [UInt32], threads: Int) -> (vertices: [Vertex], indices: [UInt32]) {
        struct Corner: Hashable { var vertex, branch, u, v: UInt32 }
        let count = indices.count / 3, portion = 8192
        let corners = formParallelMap((count + portion - 1) / portion, threads: threads) { job -> [(UInt32, V2)] in
            var result: [(UInt32, V2)] = []
            for t in job * portion..<min(count, (job + 1) * portion) {
                let p = (0..<3).map { vertices[Int(indices[3 * t + $0])].position }
                let b = owner((p[0] + p[1] + p[2]) / 3)
                for uv in mapped(p, on: b, via: -1) { result.append((UInt32(b), uv)) }
            }
            return result
        }.flatMap { $0 }
        var place: [Corner: UInt32] = [:], out: [Vertex] = [], result: [UInt32] = []
        place.reserveCapacity(vertices.count * 5 / 4)
        out.reserveCapacity(vertices.count * 5 / 4)
        result.reserveCapacity(indices.count)
        for (corner, (b, uv)) in corners.enumerated() {
            let v = indices[corner], key = Corner(vertex: v, branch: b, u: uv.x.bitPattern, v: uv.y.bitPattern)
            if let at = place[key] { result.append(at); continue }
            var vertex = vertices[Int(v)]
            vertex.uv = uv
            place[key] = UInt32(out.count)
            result.append(UInt32(out.count))
            out.append(vertex)
        }
        return (out, result)
    }
}
