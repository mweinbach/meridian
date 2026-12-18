import Foundation

/// Merges quads in flat areas into larger quads, keeping the skin all-quad,
/// closed and manifold. A quad collapses along a diagonal: its two far
/// corners meet halfway and the quad disappears. A corner left with only two
/// quads then joins them into one. A collapse is made only when every quad it
/// changes stays convex, unfolded, no longer than the size limit and within
/// the flatness limit of the quad it started from, and when the merged point
/// stays on the input. Collapses go smallest quad first, in rounds, so the
/// result is the same on every run. Afterwards the free points slide within
/// the surface toward the middle of their quads, evening out shapes.
struct VoxelAdaptive {
    let finish: VoxelFinish

    private struct State {
        var positions: [V3]
        var quads: [SIMD4<Int32>]
        var alive: [Bool]
        var around: [[Int32]]
        var gone: [Bool]
        let feature: [Bool]
        var mirror: [Int32]
    }

    /// The changes one collapse makes, worked out before any is made.
    private struct Plan {
        var merged: Int
        var position: V3
        var quads: [Int: SIMD4<Int32>] = [:]
        var killedQuads: [Int] = []
        var killedVertices: [Int] = []
        /// Vertices whose quads change.
        var touched: [Int] = []
    }

    private struct Limits {
        let flat: Float
        let longest: Float
        let drift: Float
    }

    /// Merge flat quads. Returns how many quads were removed.
    func merge(_ skin: inout VoxelSkin, adaptivity: Float) -> Int {
        let h = finish.cell
        let limits = Limits(flat: cosf(adaptivity * 20 * .pi / 180), longest: (1 + 7 * adaptivity) * h, drift: 0.2 * h * (1 + 2 * adaptivity))
        var around = [[Int32]](repeating: [], count: skin.positions.count)
        for (f, q) in skin.quads.enumerated() { for i in 0..<4 { around[Int(q[i])].append(Int32(f)) } }
        var state = State(positions: skin.positions, quads: skin.quads, alive: [Bool](repeating: true, count: skin.quads.count),
                          around: around, gone: [Bool](repeating: false, count: skin.positions.count), feature: skin.feature,
                          mirror: skin.mirror)
        // Under symmetry only quads whose whole neighbourhood lies on the positive side collapse; each takes its mirror image along.
        var free = [Bool](repeating: true, count: skin.positions.count)
        if let a = finish.axis {
            let middle = finish.lattice.points[a] / 2 - 1
            for v in skin.positions.indices where skin.cells[v][a] <= middle + 2 { free[v] = false }
        }
        var removed = 0
        for _ in 0..<64 {
            var order: [(Float, Int)] = []
            for f in state.quads.indices where state.alive[f] {
                let q = state.quads[f]
                guard free[Int(q.x)], free[Int(q.y)], free[Int(q.z)], free[Int(q.w)] else { continue }
                order.append((length(VoxelFinish.area(state.positions, q)), f))
            }
            order.sort { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }
            var busy = [Bool](repeating: false, count: state.positions.count), changed = 0
            for (_, f) in order where state.alive[f] {
                let q = state.quads[f]
                guard !busy[Int(q.x)], !busy[Int(q.y)], !busy[Int(q.z)], !busy[Int(q.w)] else { continue }
                let n = normalized(VoxelFinish.area(state.positions, q))
                guard flatAround(state, q, n, limit: limits.flat) else { continue }
                // The shorter diagonal first.
                let d0 = length(state.positions[Int(q.z)] - state.positions[Int(q.x)])
                let d1 = length(state.positions[Int(q.w)] - state.positions[Int(q.y)])
                for corner in d0 <= d1 ? [q.x, q.y] : [q.y, q.x] {
                    guard var plans = plan(state, f, corner: Int(corner), normal: n, limits).map({ [$0] }) else { continue }
                    if let axis = finish.axis {
                        let image = SIMD4(state.mirror[Int(q.x)], state.mirror[Int(q.y)], state.mirror[Int(q.z)], state.mirror[Int(q.w)])
                        let wanted = Set([image.x, image.y, image.z, image.w])
                        guard let g = state.around[Int(image.x)].first(where: { Set(Self.corners(state.quads[Int($0)])) == wanted }) else { continue }
                        var m = n
                        m[axis] = -m[axis]
                        guard var other = plan(state, Int(g), corner: Int(state.mirror[Int(corner)]), normal: m, limits) else { continue }
                        // The mirror image's merged point is the exact mirror of this one.
                        var p = plans[0].position
                        p[axis] = -p[axis]
                        other.position = p
                        plans.append(other)
                    }
                    for plan in plans {
                        apply(plan, to: &state)
                        for v in plan.touched { busy[v] = true }
                        removed += plan.killedQuads.count
                    }
                    if plans.count == 2 {
                        state.mirror[plans[0].merged] = Int32(plans[1].merged)
                        state.mirror[plans[1].merged] = Int32(plans[0].merged)
                    }
                    changed += 1
                    break
                }
            }
            if changed == 0 { break }
        }
        if removed > 0 { relax(&state, free: free, drift: limits.drift, rounds: 8) }
        compact(&skin, state)
        return removed
    }

    static func corners(_ q: SIMD4<Int32>) -> [Int32] { [q.x, q.y, q.z, q.w] }

    static func rotated(_ q: SIMD4<Int32>, to v: Int) -> [Int32] {
        let c = corners(q), i = c.firstIndex(of: Int32(v))!
        return (0..<4).map { c[(i + $0) % 4] }
    }

    /// Every quad round the quad's corners faces within the flatness limit of it.
    private func flatAround(_ s: State, _ q: SIMD4<Int32>, _ n: V3, limit: Float) -> Bool {
        for i in 0..<4 {
            for g in s.around[Int(q[i])] where dot(normalized(VoxelFinish.area(s.positions, s.quads[Int(g)])), n) < limit { return false }
        }
        return true
    }

    private func neighbours(_ s: State, _ v: Int) -> Set<Int32> {
        var out = Set<Int32>()
        for g in s.around[v] {
            let r = Self.rotated(s.quads[Int(g)], to: v)
            out.insert(r[1])
            out.insert(r[3])
        }
        return out
    }

    /// The collapse of quad `f` along the diagonal from `corner`, or nil when it would break a rule.
    private func plan(_ s: State, _ f: Int, corner: Int, normal: V3, _ limits: Limits) -> Plan? {
        let q = Self.rotated(s.quads[f], to: corner)
        let a = Int(q[0]), b = Int(q[1]), c = Int(q[2]), d = Int(q[3])
        guard !s.feature[a], !s.feature[c] else { return nil }
        // Only b and d may join a and c, and no other quad may hold both.
        guard neighbours(s, a).intersection(neighbours(s, c)) == [Int32(b), Int32(d)] else { return nil }
        for g in s.around[a] where Int(g) != f && Self.corners(s.quads[Int(g)]).contains(Int32(c)) { return nil }
        let middle = (s.positions[a] + s.positions[c]) * 0.5
        guard finish.tree.closest(to: middle, within: limits.drift) != nil else { return nil }
        var plan = Plan(merged: a, position: middle)
        plan.killedQuads = [f]
        plan.killedVertices = [c]
        var valence: [Int: Int] = [a: s.around[a].count + s.around[c].count - 2, b: s.around[b].count - 1, d: s.around[d].count - 1]
        for g in s.around[c] where Int(g) != f {
            var quad = s.quads[Int(g)]
            for k in 0..<4 where quad[k] == Int32(c) { quad[k] = Int32(a) }
            plan.quads[Int(g)] = quad
        }
        func current(_ g: Int) -> SIMD4<Int32> { plan.quads[g] ?? s.quads[g] }
        var touched: Set<Int> = [a, b, c, d]
        for x in [b, d] where valence[x] == 2 {
            let pair = s.around[x].map(Int.init).filter { $0 != f && !plan.killedQuads.contains($0) }
            guard pair.count == 2 else { return nil }
            let r1 = Self.rotated(current(pair[0]), to: x), r2 = Self.rotated(current(pair[1]), to: x)
            guard r2[1] == r1[3], r2[3] == r1[1], !r1.contains(r2[2]) else { return nil }
            plan.quads[pair[0]] = SIMD4(r1[1], r1[2], r1[3], r2[2])
            plan.quads[pair[1]] = nil
            plan.killedQuads.append(pair[1])
            plan.killedVertices.append(x)
            for v in [Int(r1[1]), Int(r1[3])] {
                valence[v] = (valence[v] ?? s.around[v].count) - 1
                touched.insert(v)
            }
            touched.insert(Int(r2[2]))
        }
        for (v, count) in valence where !plan.killedVertices.contains(v) && !(3...6).contains(count) { return nil }
        // Every quad that changes shape: those round the moved point and those changed above.
        var check = Set(plan.quads.keys)
        for g in s.around[a] { check.insert(Int(g)) }
        for g in plan.killedQuads { check.remove(g) }
        let at = { (v: Int32) -> V3 in Int(v) == a ? middle : s.positions[Int(v)] }
        for g in check where !good(at, current(g), normal: normal, limits) { return nil }
        plan.touched = touched.sorted()
        return plan
    }

    private func apply(_ plan: Plan, to s: inout State) {
        s.positions[plan.merged] = plan.position
        for g in plan.killedQuads { s.alive[g] = false }
        for v in plan.killedVertices {
            s.gone[v] = true
            s.around[v] = []
        }
        for (g, quad) in plan.quads.sorted(by: { $0.key < $1.key }) { s.quads[g] = quad }
        // Rebuild the quad lists of every vertex whose quads changed.
        var candidates = Set(plan.quads.keys)
        for g in plan.killedQuads { candidates.insert(g) }
        for v in plan.touched where !s.gone[v] {
            var list = s.around[v].map(Int.init).filter { s.alive[$0] && Self.corners(s.quads[$0]).contains(Int32(v)) }
            for g in candidates where s.alive[g] && !list.contains(g) && Self.corners(s.quads[g]).contains(Int32(v)) { list.append(g) }
            s.around[v] = list.sorted().map(Int32.init)
        }
    }

    /// Convex, unfolded across both diagonals, within the flatness limit and the size limit, with corners
    /// between 30 and 150 degrees and no side more than three times another.
    private func good(_ p: (Int32) -> V3, _ q: SIMD4<Int32>, normal: V3, _ limits: Limits) -> Bool {
        let v = [p(q.x), p(q.y), p(q.z), p(q.w)]
        let n = cross(v[2] - v[0], v[3] - v[1]), size = length(n)
        guard size > 0, dot(n / size, normal) >= limits.flat else { return false }
        let sides = (0..<4).map { length(v[($0 + 1) % 4] - v[$0]) }
        guard sides.max()! <= limits.longest, sides.max()! <= 3 * sides.min()! else { return false }
        return Self.shapely(v, n, sine: 0.5)
    }

    /// Every corner turns the same way as `n`, with at least this sine.
    static func shapely(_ v: [V3], _ n: V3, sine: Float) -> Bool {
        var corner = [V3](repeating: .zero, count: 4)
        for i in 0..<4 {
            let e1 = v[(i + 1) % 4] - v[i], e2 = v[(i + 3) % 4] - v[i]
            corner[i] = cross(e1, e2)
            guard dot(corner[i], n) > 0, length(corner[i]) >= sine * length(e1) * length(e2) else { return false }
        }
        return dot(corner[1], corner[3]) > 0 && dot(corner[0], corner[2]) > 0
    }

    /// Slide each free point that is not on a feature toward the middle of its quads' centres within its
    /// tangent plane, then onto the input when that lies within `drift`. A move that would pinch a corner
    /// under about 15 degrees or fold a quad is skipped. Mirror images follow exactly.
    private func relax(_ s: inout State, free: [Bool], drift: Float, rounds: Int) {
        func quad(_ g: Int32) -> [V3] { Self.corners(s.quads[Int(g)]).map { s.positions[Int($0)] } }
        for _ in 0..<rounds {
            for v in s.positions.indices where free[v] && !s.gone[v] && !s.feature[v] && !s.around[v].isEmpty {
                var centre = V3.zero, normal = V3.zero
                for g in s.around[v] {
                    let c = quad(g)
                    centre += (c[0] + c[1] + c[2] + c[3]) * 0.25
                    normal += VoxelFinish.area(s.positions, s.quads[Int(g)])
                }
                guard length(normal) > 0 else { continue }
                let n = normalized(normal), old = s.positions[v], step = centre / Float(s.around[v].count) - old
                var target = old + step - n * dot(step, n)
                if let hit = finish.tree.closest(to: target, within: drift) { target = hit.position }
                s.positions[v] = target
                let fine = s.around[v].allSatisfy { g in
                    let c = quad(g)
                    return Self.shapely(c, cross(c[2] - c[0], c[3] - c[1]), sine: 0.25)
                }
                guard fine else {
                    s.positions[v] = old
                    continue
                }
                if let axis = finish.axis {
                    var image = target
                    image[axis] = -image[axis]
                    s.positions[Int(s.mirror[v])] = image
                }
            }
        }
    }

    /// Drop merged-away vertices and quads, keeping order.
    private func compact(_ skin: inout VoxelSkin, _ s: State) {
        var map = [Int32](repeating: -1, count: s.positions.count), next: Int32 = 0
        for v in s.positions.indices where !s.gone[v] {
            map[v] = next
            next += 1
        }
        let keep = s.positions.indices.filter { !s.gone[$0] }
        skin.positions = keep.map { s.positions[$0] }
        skin.fitted = keep.map { skin.fitted[$0] }
        skin.centres = keep.map { skin.centres[$0] }
        skin.feature = keep.map { s.feature[$0] }
        if !skin.planes.isEmpty { (skin.planes, skin.lines) = (keep.map { skin.planes[$0] }, keep.map { skin.lines[$0] }) }
        skin.cells = keep.map { skin.cells[$0] }
        if !skin.mirror.isEmpty { skin.mirror = keep.map { map[Int(s.mirror[$0])] } }
        var quads: [SIMD4<Int32>] = [], axes: [UInt8] = []
        for f in s.quads.indices where s.alive[f] {
            let q = s.quads[f]
            quads.append(SIMD4(map[Int(q.x)], map[Int(q.y)], map[Int(q.z)], map[Int(q.w)]))
            axes.append(skin.axes[f])
        }
        skin.quads = quads
        skin.axes = axes
    }
}
