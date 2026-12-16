import Foundation

/// The two passes over the whole wood that keep the two sets of bark
/// coordinates near each fork whole: one keeps a corner on its own
/// coordinates where the branches it could ease out of change over, so no
/// edge shows one branch's bark on one side and another's on the other; the
/// other unfolds the coordinates carried on from the parent where the wood
/// is too coarse to follow them, so no triangle shows them mirrored.
extension GrowthBarkLayout {
    /// One triangle's corners as `corners` gives them, and which of them are
    /// on vertices it shares with a branch whose coordinates they take.
    struct Eased: Sendable {
        var branch, from: Int
        var own: [V2]
        var under: [V2]?
        var weight: [Float]
        /// For each corner on a vertex shared with the branch whose coordinates it takes there, that branch; else -1.
        var met: [Int]
    }

    /// The places on the wood, with the branch, where a corner keeps its own
    /// coordinates: where a triangle eases out of one branch's and a corner
    /// of it, left alone, would ease out of another's. Kept there in every
    /// triangle, the corner shows the same bark in each. `met` tells, for a
    /// corner and a branch, that the corner is on a vertex shared with the
    /// branch it eases out of, which never keeps its own.
    static func keeping(_ eased: [[(weight: Float, from: Int)]?], owners: [Int], places: [UInt32], indices: [UInt32],
                        met: (Int, Int) -> Bool) -> Set<UInt64> {
        var keeps = Set<UInt64>()
        guard !places.isEmpty else { return keeps }
        var changed = true
        while changed {
            changed = false
            for (t, e) in eased.enumerated() {
                guard let e else { continue }
                let b = owners[t]
                let keys = (0..<3).map { UInt64(places[Int(indices[3 * t + $0])]) << 32 | UInt64(b) }
                let now = (0..<3).map { keeps.contains(keys[$0]) ? (weight: Float(1), from: -1) : e[$0] }
                guard let most = now.min(by: { $0.weight < $1.weight }), most.weight < 1 else { continue }
                for i in 0..<3 where now[i].weight < 1 && now[i].from != most.from && !met(3 * t + i, b) {
                    keeps.insert(keys[i])
                    changed = true
                }
            }
        }
        return keeps
    }

    /// The coordinates each triangle eases out of, with those of every
    /// mirrored triangle moved until none is, as far as the wood allows. Each
    /// place is moved once for all the triangles round it, so they still
    /// agree. Where a branch meets the one whose coordinates it eases out of,
    /// the place takes that one's own coordinates; such a place moves with
    /// them, in that one's triangles too, so the bark still runs on across.
    static func unfold(_ corners: inout [Eased], places: [UInt32], indices: [UInt32]) {
        guard !places.isEmpty else { return }
        // A place in one branch's coordinates: those it carries on from `from`, or its own where `from` is -1.
        struct Key: Hashable { var place: UInt32; var branch, from: Int32 }
        var slot: [Key: Int] = [:], value: [V2] = [], fixed: [Bool] = [], incident: [[(Int, Int)]] = []
        var members: [(t: Int, own: Bool, slots: [Int], offsets: [V2])] = []
        func join(_ key: Key, _ at: V2, fixed pinned: Bool, corner i: Int, slots: inout [Int], offsets: inout [V2]) {
            let s: Int
            if let found = slot[key] {
                s = found
                // The same place must read the same, give or take whole repeats round, wherever it is used.
                let d = at - value[s], off = d - d.rounded(.toNearestOrAwayFromZero)
                if abs(off.x) > 1e-3 || abs(off.y) > 1e-3 { fixed[s] = true }
            } else {
                s = value.count
                slot[key] = s
                value.append(at)
                fixed.append(false)
                incident.append([])
            }
            if pinned { fixed[s] = true }
            incident[s].append((members.count, i))
            slots.append(s)
            offsets.append(at - value[s])
        }
        // At a place where a branch meets one whose coordinates it takes, it
        // shows what that one shows there: its own, or, where that one meets
        // another in turn, that other's.
        var meeting: [UInt64: Int] = [:]
        for (t, c) in corners.enumerated() {
            for i in 0..<3 where c.met[i] >= 0 { meeting[UInt64(places[Int(indices[3 * t + i])]) << 32 | UInt64(c.branch)] = c.met[i] }
        }
        func shown(_ place: UInt32, _ branch: Int) -> Int {
            var b = branch
            for _ in 0..<16 {
                guard let next = meeting[UInt64(place) << 32 | UInt64(b)] else { break }
                b = next
            }
            return b
        }
        for (t, c) in corners.enumerated() {
            guard let under = c.under else { continue }
            var slots: [Int] = [], offsets: [V2] = []
            for i in 0..<3 {
                let place = places[Int(indices[3 * t + i])]
                let key = c.met[i] >= 0 ? Key(place: place, branch: Int32(shown(place, c.met[i])), from: -1) : Key(place: place, branch: Int32(c.branch), from: Int32(c.from))
                join(key, under[i], fixed: false, corner: i, slots: &slots, offsets: &offsets)
            }
            members.append((t, false, slots, offsets))
        }
        // The triangles whose own coordinates meet a branch that eases out of
        // them, all round each place where it does; their other corners are held still.
        var round: [(Int, [Key])] = []
        for (t, c) in corners.enumerated() {
            let keys = (0..<3).map { Key(place: places[Int(indices[3 * t + $0])], branch: Int32(c.branch), from: -1) }
            if keys.contains(where: { slot[$0] != nil }) { round.append((t, keys)) }
        }
        let carried = value.count
        for (t, keys) in round {
            var slots: [Int] = [], offsets: [V2] = []
            for i in 0..<3 { join(keys[i], corners[t].own[i], fixed: slot[keys[i]].map { $0 >= carried } ?? true, corner: i, slots: &slots, offsets: &offsets) }
            members.append((t, true, slots, offsets))
        }
        func at(_ m: Int, _ i: Int) -> V2 { value[members[m].slots[i]] + members[m].offsets[i] }
        // Every branch's own coordinates turn the same way round the wood, whichever way they run.
        func mirrored(_ m: Int) -> Bool { GrowthBarkLayout.area(at(m, 0), at(m, 1), at(m, 2)) < 0 }
        // Each triangle round a place asks it to lie on one side of the edge
        // across from it: the place's link, as lines it must stay inside.
        func link(_ s: Int) -> [(from: V2, to: V2)] {
            incident[s].map { m, i in
                let j = (i + 1) % 3, k = (i + 2) % 3, shift = members[m].offsets[i]
                return (at(m, j) - shift, at(m, k) - shift)
            }
        }
        func inside(_ p: V2, _ edges: [(from: V2, to: V2)]) -> Bool {
            edges.allSatisfy { GrowthBarkLayout.area($0.from, $0.to, p) > 0 }
        }
        // Moves a place into the kernel of its link, where every triangle round it is the right way up, if there is one.
        func open(_ s: Int) {
            let edges = link(s)
            guard !inside(value[s], edges) else { return }
            var low = value[s], high = value[s]
            for e in edges { low = pointwiseMin(low, pointwiseMin(e.from, e.to)); high = pointwiseMax(high, pointwiseMax(e.from, e.to)) }
            var kernel = [low, V2(high.x, low.y), high, V2(low.x, high.y)]
            for e in edges where !kernel.isEmpty {
                let d = e.to - e.from, span = (d.x * d.x + d.y * d.y).squareRoot()
                guard span > 0 else { return }
                func side(_ p: V2) -> Float { GrowthBarkLayout.area(e.from, e.to, p) / span - span * 1e-3 }
                var clipped: [V2] = []
                for n in kernel.indices {
                    let p = kernel[n], q = kernel[(n + 1) % kernel.count], sp = side(p), sq = side(q)
                    if sp >= 0 { clipped.append(p) }
                    if (sp >= 0) != (sq >= 0) { clipped.append(p + (q - p) * (sp / (sp - sq))) }
                }
                kernel = clipped
            }
            guard kernel.count >= 3 else { return }
            // Toward the kernel's middle, no further than it must.
            let target = kernel.reduce(V2.zero, +) / Float(kernel.count), start = value[s]
            for t: Float in [0.25, 0.5, 0.75, 1] where inside(start + (target - start) * t, edges) {
                value[s] = start + (target - start) * t
                return
            }
        }
        // How each triangle should look: its branch's own coordinates, turned the right way.
        let shapes: [[V2]] = members.map { m in
            let own = corners[m.t].own
            let a = GrowthBarkLayout.area(own[0], own[1], own[2])
            let span = (0..<3).map { i -> Float in let d = own[(i + 1) % 3] - own[i]; return d.x * d.x + d.y * d.y }.max()!
            if !(abs(a) > span * 1e-3) { return [V2(0, 0), V2(1, 0), V2(0.5, 0.866)] }
            return a > 0 ? own : own.map { V2(-$0.x, $0.y) }
        }
        // How far the triangles round a place are from their shapes, were it
        // at `x` (the mean ratio of each map from shape to triangle), with its
        // slope; eased by `delta` so it stays finite as a triangle turns over
        // and so pulls it back the right way up.
        func strain(_ s: Int, _ x: V2, _ delta: Float) -> (value: Float, slope: V2, least: Float, turned: Int) {
            var e: Float = 0, g = V2.zero, least = Float.infinity, turned = 0
            for (m, i) in incident[s] {
                let j = (i + 1) % 3, k = (i + 2) % 3, shift = members[m].offsets[i]
                let a = at(m, j) - shift - x, b = at(m, k) - shift - x
                let r = shapes[m], ra = r[j] - r[i], rb = r[k] - r[i]
                let w = ra.x * rb.y - ra.y * rb.x
                // The map S = [a b] W⁻¹, W = [ra rb]; the columns of W⁻¹.
                let c0 = V2(rb.y, -ra.y) / w, c1 = V2(-rb.x, ra.x) / w
                let s00 = a.x * c0.x + b.x * c0.y, s01 = a.x * c1.x + b.x * c1.y
                let s10 = a.y * c0.x + b.y * c0.y, s11 = a.y * c1.x + b.y * c1.y
                let norm = s00 * s00 + s01 * s01 + s10 * s10 + s11 * s11
                let det = (a.x * b.y - a.y * b.x) / w
                least = min(least, det)
                if det <= 0 { turned += 1 }
                let root = (det * det + 4 * delta * delta).squareRoot(), sigma = (det + root) / 2
                guard sigma > 0 else { return (.infinity, .zero, least, turned) }
                e += norm / (2 * sigma)
                // Moving x moves both columns of [a b] the other way.
                let sums = V2(c0.x + c0.y, c1.x + c1.y)
                let dNorm = V2(s00 * sums.x + s01 * sums.y, s10 * sums.x + s11 * sums.y) * -2
                let dDet = V2(a.y - b.y, b.x - a.x) / w
                let dSigma = (1 + det / max(root, 1e-30)) / 2
                g += dNorm / (2 * sigma) - dDet * (norm * dSigma / (2 * sigma * sigma))
            }
            return (e, g, least, turned)
        }
        // Moves a place downhill on its strain a few steps; held, it never turns more of the triangles round it over.
        func ease(_ s: Int, held: Bool) {
            var reach: Float = 0
            for (m, i) in incident[s] {
                for j in 0..<3 where j != i { let d = at(m, j) - at(m, i); reach = max(reach, d.x * d.x + d.y * d.y) }
            }
            reach = reach.squareRoot()
            for _ in 0..<4 {
                let x = value[s], bare = strain(s, x, 0)
                let floor: Float = 1e-2
                let delta = bare.least < floor ? (floor * (floor - bare.least)).squareRoot() : 0
                let here = strain(s, x, delta)
                let length = (here.slope.x * here.slope.x + here.slope.y * here.slope.y).squareRoot()
                guard here.value.isFinite, length > 0 else { return }
                var step = reach / 2, moved = false
                for _ in 0..<12 {
                    let y = x - here.slope * (step / length), there = strain(s, y, delta)
                    if there.value < here.value, !held || there.turned <= bare.turned {
                        value[s] = y
                        moved = true
                        break
                    }
                    step /= 2
                }
                if !moved { return }
            }
        }
        // First each place on its own into its link's kernel. Where that
        // stalls, the places round the folds and a few rings beyond ease
        // together: freely, then held, over wider rings, each stage from the
        // fewest folds yet.
        let stages: [(held: Bool, rings: Int)] = [(false, 4), (true, 4), (false, 8), (true, 8)]
        var wrong = Set(members.indices.filter(mirrored))
        var best = value, fewestYet = wrong.count, stage = -1, fewest = Int.max, calm = 0
        // Easing costs: it stops after moving each place a few times over, on the whole.
        var budget = Int(ProcessInfo.processInfo.environment["BARK_BUDGET"] ?? "4")! * value.count
        if ProcessInfo.processInfo.environment["BARK_PROBE"] != nil { print("UNFOLD slots \(value.count) members \(members.count) wrong \(wrong.count)") }
        for _ in 0..<4096 where !wrong.isEmpty && budget > 0 {
            if wrong.count < fewestYet { (best, fewestYet) = (value, wrong.count) }
            if wrong.count < fewest { (fewest, calm) = (wrong.count, 0) } else { calm += 1 }
            if calm >= (stage < 0 ? 4 : 40) {
                stage += 1
                guard stage < stages.count else { break }
                (value, fewest, calm) = (best, Int.max, 0)
                wrong = Set(members.indices.filter(mirrored))
                continue
            }
            var moving = Set<Int>()
            for m in wrong { for s in members[m].slots where !fixed[s] { moving.insert(s) } }
            if stage >= 0 {
                for _ in 0..<stages[stage].rings {
                    for s in Array(moving) { for (m, _) in incident[s] { for x in members[m].slots where !fixed[x] { moving.insert(x) } } }
                }
            }
            if stage >= 0 { budget -= moving.count }
            for s in moving.sorted() { if stage < 0 { open(s) } else { ease(s, held: stages[stage].held) } }
            for s in moving { for (m, _) in incident[s] { if mirrored(m) { wrong.insert(m) } else { wrong.remove(m) } } }
        }
        if ProcessInfo.processInfo.environment["BARK_PROBE"] != nil { print("UNFOLD end wrong \(wrong.count) best \(fewestYet) budget left \(budget) stage \(stage)") }
        if wrong.count > fewestYet { value = best }
        for m in members.indices {
            let moved = (0..<3).map { at(m, $0) }
            if members[m].own { corners[members[m].t].own = moved } else { corners[members[m].t].under = moved }
        }
        // A fold left at a corner that shows its own coordinates alone takes,
        // there only, the point that gives the triangle its own shape: the bark
        // there reads its own coordinates whatever those it eases out of.
        for m in members.indices where !members[m].own && mirrored(m) {
            let t = members[m].t, c = corners[t], shape = shapes[m]
            guard let under = c.under else { continue }
            var most: Float = 0
            for i in 0..<3 where c.weight[i] >= 1 && c.met[i] < 0 {
                let j = (i + 1) % 3, k = (i + 2) % 3
                // The similarity taking the shape's j and k onto the triangle's.
                let rjk = shape[k] - shape[j], pjk = under[k] - under[j], ri = shape[i] - shape[j]
                let span = rjk.x * rjk.x + rjk.y * rjk.y
                guard span > 0 else { continue }
                let along = (ri.x * rjk.x + ri.y * rjk.y) / span, across = (rjk.x * ri.y - rjk.y * ri.x) / span
                let p = under[j] + pjk * along + V2(-pjk.y, pjk.x) * across
                // A whole number of steps from its own coordinates, so it eases to them exactly, where that keeps it the right way up.
                let d = c.own[i] - p, kept = c.own[i] - (d * Vertex.Fork.steps).rounded(.toNearestOrAwayFromZero) / Vertex.Fork.steps
                for q in [kept, p] {
                    var trial = under
                    trial[i] = q
                    let a = GrowthBarkLayout.area(trial[0], trial[1], trial[2])
                    if a > most { (most, corners[t].under) = (a, trial) }
                    if a > 0 { break }
                }
            }
        }
    }

    /// Twice the signed area of a triangle of coordinates.
    static func area(_ a: V2, _ b: V2, _ c: V2) -> Float {
        let x = b - a, y = c - a
        return x.x * y.y - x.y * y.x
    }
}
