import Foundation

extension MeshDecimation {
    /// Queue every edge of the current mesh once, in a fixed order.
    mutating func seed() {
        var keys: [UInt64] = []
        keys.reserveCapacity(triangles * 3)
        for t in alive.indices where alive[t] {
            for i in 0..<3 { keys.append(Self.key(point[t * 3 + i], point[t * 3 + (i + 1) % 3])) }
        }
        keys.sort()
        var previous = UInt64.max
        for key in keys where key != previous {
            previous = key
            consider(Int32(truncatingIfNeeded: key >> 32), Int32(truncatingIfNeeded: key))
        }
    }

    /// A point with no feature edge is free. A point on one feature line
    /// (two feature edges) may slide along it. Anything else is a corner.
    private mutating func consider(_ a: Int32, _ b: Int32) {
        let free = { (p: Int32, s: MeshDecimation) in s.featureDegree[Int(p)] == 0 && !s.locked[Int(p)] }
        if free(a, self) && free(b, self) {
            // Both interior: one candidate, placed where the summed quadric is least.
            let from = max(a, b), to = min(a, b), sum = quadric[Int(from)] + quadric[Int(to)]
            let p = position[Int(from)], q = position[Int(to)], span = ((q - p) * (q - p)).sum()
            let mid = (p + q) / 2
            var best = q, blend = -1.0, cost = sum.error(at: q)
            let pCost = sum.error(at: p)
            if pCost + Self.costTolerance(cost, weight: sum.weight) < cost { (best, blend, cost) = (p, 0, pCost) }
            let midCost = sum.error(at: mid)
            if midCost + Self.costTolerance(cost, weight: sum.weight) < cost { (best, blend, cost) = (mid, 0.5, midCost) }
            // An optimum far outside the edge comes from a nearly flat neighborhood. Ignore it.
            if let least = sum.minimum(near: mid), ((least - mid) * (least - mid)).sum() <= span {
                let leastCost = sum.error(at: least)
                if leastCost + Self.costTolerance(cost, weight: sum.weight) < cost {
                    (best, cost) = (least, leastCost)
                    blend = span > 0 ? min(1, max(0, ((least - p) * (q - p)).sum() / span)) : 1
                }
            }
            let cleaned = Self.cleanCost(cost, weight: sum.weight)
            queue.push(.init(cost: cleaned, from: from, to: to, stampFrom: stamp[Int(from)], stampTo: stamp[Int(to)], position: best, blend: blend))
            return
        }
        let isFeature = feature.contains(Self.key(a, b))
        for (from, to) in [(a, b), (b, a)] where !locked[Int(from)] {
            let degree = featureDegree[Int(from)]
            guard degree == 0 || (degree == 2 && isFeature) else { continue }
            let sum = quadric[Int(from)] + quadric[Int(to)]
            let cost = Self.cleanCost(sum.error(at: position[Int(to)]), weight: sum.weight)
            queue.push(.init(cost: cost, from: from, to: to, stampFrom: stamp[Int(from)], stampTo: stamp[Int(to)],
                             position: position[Int(to)], blend: -1))
        }
    }

    @inline(__always) private func isLive(_ entry: MeshDecimateQueue.Entry) -> Bool {
        let from = Int(entry.from), to = Int(entry.to)
        return !removed[from] && !removed[to] && stamp[from] == entry.stampFrom && stamp[to] == entry.stampTo
    }

    private mutating func peekLiveQueue() -> MeshDecimateQueue.Entry? {
        while let top = queue.peek {
            if isLive(top) { return top }
            _ = queue.pop()
        }
        return nil
    }

    /// Pop the next live candidate, grouping entries whose costs fall within
    /// the scale-invariant tie tolerance of the minimum and picking by index.
    private mutating func popLive() -> MeshDecimateQueue.Entry? {
        while true {
            if let top = peekLiveQueue() {
                if batch.isEmpty {
                    let first = queue.pop()!
                    let weight = quadric[Int(first.from)].weight + quadric[Int(first.to)].weight
                    let step = Self.costTolerance(first.cost, weight: weight)
                    guard let next = peekLiveQueue(), next.cost <= first.cost + step else { return first }
                    // Extend across adjacent ties while capped at maxCostTie so symmetric rings stay whole
                    // without sweeping distinct cost levels into one batch.
                    let cap = first.cost + Self.maxCostTolerance(first.cost, weight: weight)
                    batchFloor = first.cost
                    var ceiling = min(cap, first.cost + step)
                    batch.push(first)
                    while let item = peekLiveQueue(), item.cost <= ceiling {
                        _ = queue.pop()
                        batch.push(item)
                        let w = quadric[Int(item.from)].weight + quadric[Int(item.to)].weight
                        ceiling = min(cap, max(ceiling, item.cost + Self.costTolerance(item.cost, weight: w)))
                    }
                    batchCeiling = ceiling
                } else if top.cost <= batchCeiling {
                    let weight = quadric[Int(top.from)].weight + quadric[Int(top.to)].weight
                    if top.cost + Self.costTolerance(top.cost, weight: weight) < batchFloor {
                        while let item = batch.pop() {
                            if isLive(item) { queue.push(item) }
                        }
                        batchCeiling = -1
                        continue
                    }
                    while let next = peekLiveQueue(), next.cost <= batchCeiling {
                        batch.push(queue.pop()!)
                    }
                }
            }
            while let item = batch.pop() {
                if isLive(item) { return item }
            }
            batchCeiling = -1
            if queue.isEmpty { return nil }
        }
    }

    /// Collapse the cheapest valid edge until the target is met. Candidates
    /// rejected for geometry can become valid as their surroundings change,
    /// so when the queue runs dry after progress, every edge is offered again.
    mutating func run(target: Int, bound: Double?) {
        var progress = true
        while triangles > target && progress {
            progress = false
            while triangles > target, let entry = popLive() {
                let from = Int(entry.from), to = Int(entry.to)
                let weight = quadric[from].weight + quadric[to].weight
                let error = weight > 0 ? (entry.cost / weight).squareRoot() : 0
                let meters = error * scale
                if let bound, meters > bound { continue }
                guard let map = wedges(entry) else { continue }
                apply(entry, map)
                worst = max(worst, meters)
                progress = true
            }
            if triangles > target && progress { seed() }
        }
    }

    private mutating func sweep(_ p: Int) {
        if faces[p].contains(where: { !alive[Int($0)] }) { faces[p].removeAll { !alive[Int($0)] } }
    }

    /// Check a collapse and return, for each wedge at the removed point,
    /// the wedge at the kept point that takes over. Nil rejects it.
    private mutating func wedges(_ entry: MeshDecimateQueue.Entry) -> [(UInt32, UInt32)]? {
        let u = entry.from, v = entry.to
        // Features may have changed since the candidate was queued.
        let degree = featureDegree[Int(u)]
        guard !locked[Int(u)], degree == 0 || (degree == 2 && feature.contains(Self.key(u, v))),
              entry.blend < 0 || (featureDegree[Int(v)] == 0 && !locked[Int(v)]) else { return nil }
        sweep(Int(u))
        sweep(Int(v))
        let around = faces[Int(u)], kept = faces[Int(v)]
        var map: [(UInt32, UInt32)] = [], apexes: [Int32] = [], ring: [Int32] = []
        for t in around {
            let base = Int(t) * 3, i = (0..<3).first { point[base + $0] == u }!
            let b = point[base + (i + 1) % 3], c = point[base + (i + 2) % 3]
            for other in [b, c] where other != v && !ring.contains(other) { ring.append(other) }
            guard b == v || c == v else { continue }
            let apex = b == v ? c : b, pair = (wedge[base + i], wedge[base + (b == v ? (i + 1) % 3 : (i + 2) % 3)])
            if !apexes.contains(apex) { apexes.append(apex) }
            if let known = map.first(where: { $0.0 == pair.0 }) {
                guard known.1 == pair.1 else { return nil }
            } else { map.append(pair) }
        }
        guard !map.isEmpty else { return nil }
        // Link condition: the two points may share only the corners opposite
        // their common edge, or the surface would pinch.
        var shared = 0
        for t in kept {
            let base = Int(t) * 3
            for i in 0..<3 where point[base + i] != v && point[base + i] != u && ring.contains(point[base + i]) {
                ring.removeAll { $0 == point[base + i] }
                shared += 1
            }
        }
        guard shared == apexes.count else { return nil }
        // Never collapse a marked triangle onto another marked edge, or pull a seam onto a boundary edge.
        if !marks.isEmpty && markDegree[Int(u)] > 0 {
            for w in apexes {
                guard let flag = marks[Self.key(u, w)] else { continue }
                if marks[Self.key(v, w)] != nil { return nil }
                if flag.seam {
                    let incident = kept.reduce(0) { total, t in
                        let o = Int(t) * 3
                        return total + ((0..<3).contains(where: { point[o + $0] == w }) ? 1 : 0)
                    }
                    if incident <= 1 { return nil }
                }
            }
        }

        let target = entry.position
        func turns(_ t: Int32, moving p: Int32) -> Bool {
            let base = Int(t) * 3
            let i0 = point[base], i1 = point[base + 1], i2 = point[base + 2]
            let b0 = position[Int(i0)], b1 = position[Int(i1)], b2 = position[Int(i2)]
            let a0 = i0 == p ? target : b0, a1 = i1 == p ? target : b1, a2 = i2 == p ? target : b2
            let old = Self.cross(b1 - b0, b2 - b0), new = Self.cross(a1 - a0, a2 - a0)
            let size = (new * new).sum(), was = (old * old).sum()
            // Reject faces that lose their area or turn more than about 78 degrees.
            let e0 = a1 - a0, e1 = a2 - a0, e2 = a2 - a1
            let longest = max((e0 * e0).sum(), (e1 * e1).sum(), (e2 * e2).sum())
            if size <= 1e-12 * longest * longest { return true }
            return was > 0 && (old * new).sum() < 0.2 * (size * was).squareRoot()
        }
        // A face must keep its winding in the texture as well, or the layout folds over itself.
        let pair = map[0]
        var blended = vertices[Int(pair.1)].uv
        if entry.blend >= 0 { blended = vertices[Int(pair.0)].uv + (blended - vertices[Int(pair.0)].uv) * Float(entry.blend) }
        func mirrors(_ t: Int32, corner i: Int, taking w: UInt32) -> Bool {
            let base = Int(t) * 3
            let a = D2(vertices[Int(wedge[base + i])].uv), b = D2(vertices[Int(wedge[base + (i + 1) % 3])].uv)
            let c = D2(vertices[Int(wedge[base + (i + 2) % 3])].uv), moved = D2(w == pair.1 ? blended : vertices[Int(w)].uv)
            let was = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            let now = (b.x - moved.x) * (c.y - moved.y) - (b.y - moved.y) * (c.x - moved.x)
            let span = max((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y),
                           (c.x - a.x) * (c.x - a.x) + (c.y - a.y) * (c.y - a.y),
                           (c.x - b.x) * (c.x - b.x) + (c.y - b.y) * (c.y - b.y))
            // Ignore degenerate UV areas within Float32 rounding so a border vertex
            // landing on a straight UV edge agrees across scales.
            let eps = 1e-6 * span
            if abs(was) <= eps { return false }
            return was > 0 ? now < -eps : now > eps
        }
        for t in around {
            let base = Int(t) * 3
            if (0..<3).contains(where: { point[base + $0] == v }) { continue }
            let i = (0..<3).first { point[base + $0] == u }!
            guard let heir = map.first(where: { $0.0 == wedge[base + i] }), !turns(t, moving: u),
                  !mirrors(t, corner: i, taking: heir.1) else { return nil }
            // The moved face must not land on one that is already there.
            let b = point[base + (i + 1) % 3], c = point[base + (i + 2) % 3]
            for other in kept {
                let o = Int(other) * 3
                if (0..<3).allSatisfy({ point[o + $0] == v || point[o + $0] == b || point[o + $0] == c }) { return nil }
            }
        }
        if entry.blend >= 0 {
            for t in kept where !(0..<3).contains(where: { point[Int(t) * 3 + $0] == u }) {
                let i = (0..<3).first { point[Int(t) * 3 + $0] == v }!
                if turns(t, moving: v) || mirrors(t, corner: i, taking: wedge[Int(t) * 3 + i]) { return nil }
            }
        }
        return map
    }

    private mutating func apply(_ entry: MeshDecimateQueue.Entry, _ map: [(UInt32, UInt32)]) {
        let u = entry.from, v = entry.to
        // Feature edges of the removed point move to the kept one.
        if featureDegree[Int(u)] > 0 {
            var ring: [Int32] = []
            for t in faces[Int(u)] {
                for i in 0..<3 where point[Int(t) * 3 + i] != u && !ring.contains(point[Int(t) * 3 + i]) { ring.append(point[Int(t) * 3 + i]) }
            }
            for w in ring where feature.remove(Self.key(u, w)) != nil {
                featureDegree[Int(w)] -= 1
                if w != v && feature.insert(Self.key(v, w)).inserted {
                    featureDegree[Int(v)] += 1
                    featureDegree[Int(w)] += 1
                }
            }
            if !marks.isEmpty && markDegree[Int(u)] > 0 {
                for w in ring {
                    guard let flag = marks.removeValue(forKey: Self.key(u, w)) else { continue }
                    markDegree[Int(w)] -= 1
                    if w != v {
                        let dst = Self.key(v, w)
                        if let existing = marks[dst] {
                            marks[dst] = existing.merged(with: flag)
                        } else {
                            marks[dst] = flag
                            markDegree[Int(v)] += 1
                            markDegree[Int(w)] += 1
                        }
                    }
                }
                markDegree[Int(u)] = 0
            }
        }
        if entry.blend >= 0, let pair = map.first {
            // Both points are interior with one wedge each. Blend it toward the new place.
            let a = vertices[Int(pair.0)], b = vertices[Int(pair.1)], t = Float(entry.blend)
            let normal = a.normal + (b.normal - a.normal) * t, size = length(normal)
            if size > 0 { vertices[Int(pair.1)].normal = normal / size }
            vertices[Int(pair.1)].uv = a.uv + (b.uv - a.uv) * t
        }
        for t in faces[Int(u)] {
            let base = Int(t) * 3
            if (0..<3).contains(where: { point[base + $0] == v }) {
                alive[Int(t)] = false
                triangles -= 1
                continue
            }
            let i = (0..<3).first { point[base + $0] == u }!
            point[base + i] = v
            wedge[base + i] = map.first { $0.0 == wedge[base + i] }!.1
            faces[Int(v)].append(t)
        }
        faces[Int(u)] = []
        sweep(Int(v))
        position[Int(v)] = entry.position
        if entry.blend >= 0 { moved[Int(v)] = true }
        quadric[Int(v)] = quadric[Int(u)] + quadric[Int(v)]
        removed[Int(u)] = true
        stamp[Int(v)] &+= 1
        collapses += 1
        var ring: [Int32] = []
        for t in faces[Int(v)] {
            for i in 0..<3 where point[Int(t) * 3 + i] != v && !ring.contains(point[Int(t) * 3 + i]) { ring.append(point[Int(t) * 3 + i]) }
        }
        for w in ring { consider(v, w) }
    }
}
