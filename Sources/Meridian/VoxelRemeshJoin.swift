import Foundation

extension VoxelSoup {
    /// Most points sampled along open sides; past it no sides are joined.
    static let maximumGapSamples = 8_000_000

    /// Find open sides that run alongside one another across a gap no wider
    /// than `gap`, as where a scan or a bad export left the faces of a solid
    /// apart. A side is sampled every half gap; a sample has a partner when
    /// another open side passes within the gap, roughly parallel, straight
    /// across from it rather than beyond its end, on the far side from the
    /// sample's own triangle, and not with its triangle on the same side,
    /// which is how the two edges of a sheet folded flat lie. Sheets that only
    /// cross or touch in their interiors have no open side there, so they
    /// stay apart. Pieces whose sides partner become one group, wound alike,
    /// the way most of the group's area faces.
    /// Returns how much of each open side has a partner, and each piece's group.
    mutating func join(gap: Float, threads: Int) -> (covered: [Double], group: [Int32]) {
        struct Side: Sendable {
            var a = V3.zero, b = V3.zero, direction = V3.zero, inward = V3.zero
            var length: Float = 0, samples = 0, first = 0
        }
        var sides = [Side](repeating: Side(), count: rims.count), total = 0
        var low = V3(repeating: .greatestFiniteMagnitude), high = -low
        for (k, (x, y, t)) in rims.enumerated() {
            // The side as the triangle now winds it.
            let tri = triangles[Int(t)]
            var (a, b, c) = (tri.x, tri.y, tri.z)
            if (b == x && c == y) || (b == y && c == x) { (a, b, c) = (b, c, a) }
            else if (c == x && a == y) || (c == y && a == x) { (a, b, c) = (c, a, b) }
            let pa = positions[Int(a)], pb = positions[Int(b)], pc = positions[Int(c)]
            let size = length(pb - pa)
            guard size > 1e-12 else { continue }
            let direction = (pb - pa) / size
            let across = (pc - pa) - direction * dot(pc - pa, direction)
            let samples = max(1, Int((size / (0.5 * gap)).rounded(.up)))
            sides[k] = Side(a: pa, b: pb, direction: direction, inward: length(across) > 0 ? normalized(across) : .zero,
                            length: size, samples: samples, first: total)
            total += samples
            low = pointwiseMin(low, pointwiseMin(pa, pb))
            high = pointwiseMax(high, pointwiseMax(pa, pb))
        }
        let none = ([Double](repeating: 0, count: rims.count), (0..<Int32(areas.count)).map { $0 })
        let bucket = 1.5 * gap, span = (high - low) / bucket, origin = low
        guard total > 0, total <= Self.maximumGapSamples, max(span.x, span.y, span.z) < Float(1 << 20) else { return none }
        @Sendable func cell(_ p: V3) -> SIMD3<Int32> {
            let l = (p - origin) / bucket
            return SIMD3(Int32(l.x.rounded(.down)), Int32(l.y.rounded(.down)), Int32(l.z.rounded(.down)))
        }
        @Sendable func key(_ c: SIMD3<Int32>) -> UInt64 {
            UInt64(UInt32(c.x + 1)) << 42 | UInt64(UInt32(c.y + 1)) << 21 | UInt64(UInt32(c.z + 1))
        }
        @Sendable func sample(_ s: Side, _ i: Int) -> V3 { s.a + (s.b - s.a) * ((Float(i) + 0.5) / Float(s.samples)) }
        var keyed = [(UInt64, UInt32)](repeating: (0, 0), count: total)
        for (k, s) in sides.enumerated() where s.samples > 0 {
            for i in 0..<s.samples { keyed[s.first + i] = (key(cell(sample(s, i))), UInt32(k)) }
        }
        radixSort(&keyed)
        let sorted = keyed, fixed = sides
        @Sendable func partner(_ e: Side, _ p: V3, _ f: Side) -> Bool {
            guard abs(dot(e.direction, f.direction)) >= 0.85, dot(e.inward, f.inward) < 0.95 else { return false }
            let t = min(max(dot(p - f.a, f.direction), 0), f.length)
            let d = f.a + f.direction * t - p, gapAt = length(d)
            guard gapAt <= gap else { return false }
            guard gapAt > 1e-3 * gap else { return true }
            return abs(dot(d, e.direction)) <= 0.5 * gapAt && dot(d, e.inward) <= 0.5 * gapAt && dot(-d, f.inward) <= 0.5 * gapAt
        }
        let portion = 256, jobs = (sides.count + portion - 1) / portion
        let found = formParallelMap(jobs, threads: threads) { job -> ([Double], [UInt64]) in
            var covered: [Double] = [], pairs: [UInt64] = [], near: [UInt32] = []
            for k in job * portion..<min(fixed.count, (job + 1) * portion) {
                let e = fixed[k]
                var hits = 0
                for i in 0..<e.samples {
                    let p = sample(e, i), at = cell(p)
                    near.removeAll(keepingCapacity: true)
                    for dz in Int32(-1)...1 { for dy in Int32(-1)...1 { for dx in Int32(-1)...1 {
                        let c = at &+ SIMD3(dx, dy, dz)
                        guard c.x >= -1, c.y >= -1, c.z >= -1 else { continue }
                        let want = key(c)
                        var lo = 0, hi = sorted.count
                        while lo < hi { let m = (lo + hi) / 2; if sorted[m].0 < want { lo = m + 1 } else { hi = m } }
                        while lo < sorted.count && sorted[lo].0 == want {
                            if Int(sorted[lo].1) != k { near.append(sorted[lo].1) }
                            lo += 1
                        }
                    } } }
                    near.sort()
                    var last: UInt32 = .max, any = false
                    for f in near where f != last {
                        last = f
                        guard partner(e, p, fixed[Int(f)]) else { continue }
                        any = true
                        // The pair, and whether the two sides run the same way, so that one piece's winding must turn.
                        let same: UInt64 = dot(e.direction, fixed[Int(f)].direction) > 0 ? 1 : 0
                        pairs.append(UInt64(min(UInt32(k), f)) << 33 | UInt64(max(UInt32(k), f)) << 1 | same)
                    }
                    if any { hits += 1 }
                }
                covered.append(e.samples > 0 ? Double(e.length) * Double(hits) / Double(e.samples) : 0)
            }
            pairs.sort()
            var unique: [UInt64] = []
            for p in pairs where unique.last != p { unique.append(p) }
            return (covered, unique)
        }
        let covered = found.flatMap(\.0)
        var pairs = found.flatMap(\.1)
        pairs.sort()
        // Groups of pieces, with each piece's winding relative to its group's first piece.
        var parent = (0..<Int32(areas.count)).map { $0 }, turn = [UInt8](repeating: 0, count: areas.count)
        func find(_ p: Int32) -> (Int32, UInt8) {
            var p = p, flip: UInt8 = 0
            while parent[Int(p)] != p {
                flip ^= turn[Int(p)]
                p = parent[Int(p)]
            }
            return (p, flip)
        }
        var last: UInt64 = .max
        for pair in pairs where pair >> 1 != last >> 1 {
            last = pair
            let e = Int(pair >> 33), f = Int(pair >> 1 & 0xFFFF_FFFF)
            let (a, fa) = find(piece[Int(rims[e].2)]), (b, fb) = find(piece[Int(rims[f].2)])
            guard a != b else { continue }
            let (keep, merge) = (min(a, b), max(a, b))
            parent[Int(merge)] = keep
            turn[Int(merge)] = fa ^ fb ^ UInt8(pair & 1)
        }
        var group = [Int32](repeating: 0, count: areas.count), flip = [UInt8](repeating: 0, count: areas.count)
        var size = [Int](repeating: 0, count: areas.count), facing = [(Double, Double)](repeating: (0, 0), count: areas.count)
        for p in areas.indices {
            (group[p], flip[p]) = find(Int32(p))
            size[Int(group[p])] += 1
            if flip[p] == 0 { facing[Int(group[p])].0 += areas[p] } else { facing[Int(group[p])].1 += areas[p] }
        }
        joinedPieces = size.reduce(0) { $0 + ($1 > 1 ? $1 : 0) }
        // Wind each group the way most of its area faces.
        for t in triangles.indices {
            let p = Int(piece[t]), g = Int(group[p])
            guard size[g] > 1, flip[p] == (facing[g].1 > facing[g].0 ? 0 : 1) else { continue }
            let i = triangles[t]
            triangles[t] = SIMD3(i.x, i.z, i.y)
        }
        return (covered, group)
    }
}
