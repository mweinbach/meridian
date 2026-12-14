import Foundation

/// Texture coordinates for the wood that run along each branch, so a tiling
/// bark texture follows the grain. `u` goes round the branch a whole number
/// of repeats, `v` along it by distance. Each triangle takes the coordinates
/// of the branch nearest it, so points are split where two branches meet
/// and where `u` wraps round.
struct GrowthBarkLayout: Sendable {
    let branches: [GrowthBranch]
    let floor: Float
    let tile: V2
    /// Repeats round each branch, from the girth at its base.
    let around: [Float]
    private let cell: Float
    private let buckets: [SIMD3<Int32>: [UInt32]]

    init(_ branches: [GrowthBranch], floor: Float, junction: Float, tile: V2) {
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
    }

    private static func key(_ p: V3, _ cell: Float) -> SIMD3<Int32> {
        SIMD3(Int32((p.x / cell).rounded(.down)), Int32((p.y / cell).rounded(.down)), Int32((p.z / cell).rounded(.down)))
    }

    /// Signed distance from a point to one segment's tapered capsule, and where along the segment it is nearest.
    private func capsule(_ p: V3, _ b: Int, _ s: Int) -> (distance: Float, t: Float, axis: Float) {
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

    /// Coordinates of a point measured on one branch.
    func uv(_ p: V3, on b: Int) -> V2 {
        let branch = branches[b]
        var best = Float.infinity, segment = 1, t: Float = 0
        for s in 1..<branch.points.count {
            let c = capsule(p, b, s)
            if c.axis < best { (best, segment, t) = (c.axis, s, c.t) }
        }
        let a = branch.points[segment - 1], e = branch.points[segment] - a
        let tangent = length(e) > 0 ? normalized(e) : V3(0, 1, 0)
        var normal = branch.normals[segment - 1] * (1 - t) + branch.normals[segment] * t
        normal = normalized(normal - tangent * dot(normal, tangent))
        let side = cross(tangent, normal), r = p - (a + e * t)
        let turn = atan2f(dot(r, side), dot(r, normal)) / (2 * .pi) + 0.5
        let along = branch.along[segment - 1] + (branch.along[segment] - branch.along[segment - 1]) * t
        return V2(turn * around[b], along / tile.y)
    }

    /// The shaded wood with bark coordinates, split along seams.
    func apply(_ vertices: [Vertex], _ indices: [UInt32], threads: Int) -> (vertices: [Vertex], indices: [UInt32]) {
        let count = indices.count / 3, portion = 8192
        let corners = formParallelMap((count + portion - 1) / portion, threads: threads) { job -> [(UInt32, V2, Bool)] in
            var result: [(UInt32, V2, Bool)] = []
            for t in job * portion..<min(count, (job + 1) * portion) {
                let p = (0..<3).map { vertices[Int(indices[3 * t + $0])].position }
                let b = owner((p[0] + p[1] + p[2]) / 3), k = around[b]
                var uvs = p.map { uv($0, on: b) }
                let wraps = (uvs.map(\.x).max()! - uvs.map(\.x).min()!) > k * 0.5
                for i in 0..<3 {
                    let lifted = wraps && uvs[i].x < k * 0.5
                    if lifted { uvs[i].x += k }
                    result.append((UInt32(b), uvs[i], lifted))
                }
            }
            return result
        }.flatMap { $0 }
        var place: [UInt64: UInt32] = [:], out: [Vertex] = [], result: [UInt32] = []
        place.reserveCapacity(vertices.count * 5 / 4)
        out.reserveCapacity(vertices.count * 5 / 4)
        result.reserveCapacity(indices.count)
        for (corner, (b, uv, lifted)) in corners.enumerated() {
            let v = indices[corner], key = UInt64(v) | UInt64(b) << 32 | (lifted ? 1 << 63 : 0)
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
