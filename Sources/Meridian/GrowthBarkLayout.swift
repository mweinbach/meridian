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
    let blend: Float
    let multiRoot: Bool
    /// Index of the planar virtual cap covering a flat multi-stem base top, or -1.
    let cap: Int
    /// True during `apply` once the planar cap is seen owning at least one triangle.
    var useCap = false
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
    /// The point inside each branch's parent, on its axis, from which the parent's coordinates are carried on to it.
    var eye: [V3]
    /// The branches, neither its parent nor its siblings, that each branch touches and eases out of.
    var touches: [[Int]]
    /// The branches that ease out of each branch: its children and those that touch it.
    var followers: [[Int]]
    private let cell: Float
    private let buckets: [SIMD3<Int32>: [UInt32]]

    init(_ input: [GrowthBranch], floor: Float, junction: Float, tile: V2, blend: Float) {
        let roots = input.indices.filter { input[$0].parent < 0 }
        let multiRoot = blend > 0 && roots.count > 1
        self.multiRoot = multiRoot
        if multiRoot {
            let origin = roots.reduce(V3.zero) { $0 + input[$1].points[0] } / Float(roots.count)
            var sum = V3.zero
            for i in roots {
                let b = input[i]
                let e = b.points[min(1, b.points.count - 1)] - b.points[0]
                let len = length(e)
                if len > 1e-6 { sum += e / len }
            }
            let axis = length(sum) > 1e-4 ? normalized(sum) : V3(0, 1, 0)
            let meanRadius = roots.reduce(Float(0)) { $0 + max(input[$1].radii[0], floor) } / Float(roots.count)
            let extra = Float(roots.count - 1)
            // Match `GrowthWood.field`'s smooth-union swell where the root stems meet.
            let swell = junction * meanRadius * (extra <= 1 ? 0.25 * extra : 0.25 + 0.5 * (extra - 1) / (extra + 1))
            let maxOffset = roots.reduce(Float(0)) { max($0, length(input[$1].points[0] - origin)) }
            let baseRadius = max(meanRadius + swell, maxOffset + meanRadius * 0.5, floor)
            let minLength = roots.reduce(Float.infinity) { min($0, input[$1].length) }
            let stub = max(min(meanRadius * 0.05, minLength * 0.05), 1e-4)
            // Keep the cylindrical virtual trunk compact at the root origin so it ends
            // at the collar fillet instead of reaching level-1 forks or a flat top plateau.
            let trunk = GrowthBranch(level: 0, parent: -1, points: [origin, origin + axis * stub], radii: [baseRadius, baseRadius])
            var meanCos: Float = 0
            for i in roots {
                let b = input[i]
                let e = b.points[min(1, b.points.count - 1)] - b.points[0]
                let len = length(e)
                if len > 1e-6 { meanCos += max(-1, min(1, dot(e / len, axis))) }
            }
            meanCos /= Float(roots.count)
            let meanSin = max(0, 1 - meanCos * meanCos).squareRoot()
            let capOrigin = origin + axis * baseRadius
            let rootSet = Set(roots)
            // Keep the planar cap clear of level-1 forks so it covers only the shared top plateau.
            var capRadius = baseRadius * 0.70 * meanSin
            for b in input where b.level >= 0 && rootSet.contains(b.parent) {
                let clearance = length(b.points[0] - capOrigin) - max(b.radii[0], floor)
                if clearance > 0 { capRadius = min(capRadius, clearance * 0.78) }
            }
            capRadius = max(capRadius, floor)
            let topCap = GrowthBranch(level: 0, parent: -1, points: [capOrigin, capOrigin + axis * stub], radii: [capRadius, capRadius])
            self.cap = 1
            // Prepend the virtual trunk at 0 and planar top cap at 1 so every root stem
            // is a direct child of 0 and remains after both base charts.
            var shifted = [trunk, topCap]
            shifted.reserveCapacity(input.count + 2)
            for var b in input {
                b.parent = b.parent < 0 ? 0 : b.parent + 2
                shifted.append(b)
            }
            self.branches = shifted
        } else {
            self.cap = -1
            self.branches = input
        }
        let branches = self.branches, cap = self.cap
        self.floor = floor
        self.tile = tile
        self.blend = blend
        around = branches.enumerated().map { i, b in
            i == cap ? 1 : max(1, (2 * .pi * max(b.radii[0], floor) / tile.x).rounded())
        }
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
        eye = branches.map { $0.points[0] }
        sense = [Float](repeating: 1, count: branches.count)
        shift = [V2](repeating: V2(0, 0), count: branches.count)
        touches = [[Int]](repeating: [], count: branches.count)
        followers = touches
        // A parent always comes before its children, so each join finds its parent's already made.
        // Root stems after the first ease out of earlier stems they touch, keeping reach zero when none is near.
        if blend > 0 {
            for i in branches.indices {
                if branches[i].parent >= 0 {
                    join(i, blend: blend)
                } else if i > 0 {
                    reach[i] = blend * max(branches[i].radii[0], floor)
                }
            }
            touches = GrowthBarkLayout.touching(branches, reach: reach, floor: floor, boxes: boxes)
            if cap >= 0 {
                // Only engage the planar cap where it actually owns surface triangles touching a branch
                // (recorded in `apply`), so a buried cap inside narrow stems leaves them untouched.
                touches[cap] = []
                for i in (cap + 1)..<branches.count { touches[i].removeAll { $0 == cap } }
            }
            for i in branches.indices where branches[i].parent < 0 && touches[i].isEmpty {
                reach[i] = 0
            }
            followers = children
            for (b, list) in touches.enumerated() { for other in list { followers[other].append(b) } }
        }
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
        if b == cap {
            let a = branch.points[0], e = branch.points[1] - a
            let tangent = length(e) > 0 ? normalized(e) : V3(0, 1, 0)
            let normal = normalized(branch.normals[0] - tangent * dot(branch.normals[0], tangent))
            let side = cross(tangent, normal), r = p - a
            return (dot(r, normal) / tile.x, dot(r, side))
        }
        var best = Float.infinity, segment = 1, t: Float = 0
        for s in 1..<branch.points.count {
            let c = capsule(p, b, s)
            if c.axis < best { (best, segment, t) = (c.axis, s, c.t) }
        }
        let a = branch.points[segment - 1], e = branch.points[segment] - a
        // Below the base an eased branch (and root stems of a multi-stem growth) counts
        // on downward so a shared base cap does not collapse to a line; past the tip,
        // count on along the end segment so a rounded tip cap does not collapse either.
        if segment == 1, t == 0, (reach[b] > 0 || (branch.parent < 0 && multiRoot)), dot(e, e) > 0 {
            t = min(0, dot(p - a, e) / dot(e, e))
        }
        if segment == branch.points.count - 1, t == 1, dot(e, e) > 0 { t = max(1, dot(p - a, e) / dot(e, e)) }
        let tangent = length(e) > 0 ? normalized(e) : V3(0, 1, 0), mix = max(0, t)
        var normal = branch.normals[segment - 1] * (1 - mix) + branch.normals[segment] * mix
        normal = normalized(normal - tangent * dot(normal, tangent))
        let side = cross(tangent, normal), r = p - (a + e * t)
        var turn = atan2f(dot(r, side), dot(r, normal)) / (2 * .pi) + 0.5 - phase[b]
        turn -= turn.rounded(.down)
        var along = branch.along[segment - 1] + (branch.along[segment] - branch.along[segment - 1]) * t
        if segment == branch.points.count - 1, t > 1 {
            // Equal-area projection (`along = tip + z`) keeps thick branch tip caps
            // undistorted; on thin twigs where the single-repeat minimum wrap already
            // exceeds ~3.5x circumference density, scale the cap's axial advance so
            // tip-rim and cap triangles stay under the 4x strain threshold without
            // collapsing the cap to a line.
            let tipRadius = max(branch.radii[segment], floor)
            let circDensity = around[b] * tile.x / (2 * .pi * tipRadius)
            if circDensity > 3.5 {
                let tipAlong = branch.along[segment]
                along = tipAlong + (along - tipAlong) * (3.5 / circDensity)
            }
        }
        return (turn, along)
    }

    /// The shaded wood with bark coordinates, split along seams. `uv` holds
    /// the coordinates eased from the parent's into the branch's own, which
    /// is all a reader of one set sees. Near a fork each vertex also keeps
    /// the parent's coordinates and the branch's own apart, as a `Vertex.Fork`,
    /// for renderers that read the bark at both and mix it: the two eased
    /// into one slip in the crotch, where the branch's own coordinates wrap.
    func apply(_ vertices: [Vertex], _ indices: [UInt32], threads: Int) -> (vertices: [Vertex], indices: [UInt32]) {
        let result = applyCounted(vertices, indices, threads: threads)
        return (result.vertices, result.indices)
    }

    func applyMeasured(_ vertices: [Vertex], _ indices: [UInt32], threads: Int) -> (vertices: [Vertex], indices: [UInt32], unfoldFallbacks: Int, packFallbacks: Int) {
        let result = applyCounted(vertices, indices, threads: threads)
        return (result.vertices, result.indices, result.unfoldFallbacks, result.packFallbacks)
    }

    func applyReport(_ vertices: [Vertex], _ indices: [UInt32], threads: Int)
        -> (mesh: (vertices: [Vertex], indices: [UInt32]), fallbacks: Int) {
        let result = applyCounted(vertices, indices, threads: threads)
        return ((result.vertices, result.indices), result.fallbacks)
    }

    private func applyCounted(_ vertices: [Vertex], _ indices: [UInt32], threads: Int)
        -> (vertices: [Vertex], indices: [UInt32], unfoldFallbacks: Int, packFallbacks: Int, fallbacks: Int) {
        struct Corner: Hashable { var vertex, branch, u, v: UInt32; var fork: SIMD4<Int16> }
        let count = indices.count / 3, portion = 8192, jobs = (count + portion - 1) / portion
        let owners = formParallelMap(jobs, threads: threads) { job -> [Int] in
            (job * portion..<min(count, (job + 1) * portion)).map { t in
                owner((0..<3).reduce(V3.zero) { $0 + vertices[Int(indices[3 * t + $1])].position } / 3)
            }
        }.flatMap { $0 }
        // The branches at each place on the wood, the first four found: enough
        // to tell where a branch meets another. A crease splits a place into
        // several vertices, so they are gathered by position.
        var found = [SIMD4<Int32>](), spot = [UInt32](repeating: 0, count: (reach.contains { $0 > 0 } || multiRoot) ? vertices.count : 0)
        var layout = self
        if layout.cap >= 0 && owners.contains(layout.cap) { layout.useCap = true }
        if !spot.isEmpty {
            var welded: [SIMD3<UInt32>: UInt32] = [:]
            welded.reserveCapacity(vertices.count)
            for (i, v) in vertices.enumerated() {
                let key = SIMD3(v.position.x.bitPattern, v.position.y.bitPattern, v.position.z.bitPattern)
                if let at = welded[key] { spot[i] = at; continue }
                spot[i] = UInt32(welded.count)
                welded[key] = spot[i]
            }
            found = [SIMD4<Int32>](repeating: SIMD4(repeating: -1), count: welded.count)
            for (corner, index) in indices.enumerated() {
                let b = Int32(owners[corner / 3]), i = Int(spot[Int(index)])
                for k in 0..<4 {
                    if found[i][k] == b { break }
                    if found[i][k] < 0 { found[i][k] = b; break }
                }
            }
            // Wide junction fillets can bridge two branches whose capsules sit farther
            // apart than `reach`; record any non-sibling pair that shares a vertex.
            for here in found {
                for i in 0..<4 {
                    let a = Int(here[i])
                    if a < 0 { break }
                    for j in (i + 1)..<4 {
                        let c = Int(here[j])
                        if c < 0 { break }
                        let lo = min(a, c), hi = max(a, c)
                        let parent = layout.branches[hi].parent
                        guard lo != parent, parent < 0 || layout.branches[lo].parent != parent else { continue }
                        if !layout.touches[hi].contains(lo) {
                            layout.touches[hi].append(lo)
                            layout.followers[lo].append(hi)
                            if layout.reach[hi] == 0 {
                                layout.reach[hi] = blend * max(layout.branches[hi].radii[0], floor)
                            }
                        }
                    }
                }
            }
        }
        let active = layout, gathered = found, places = spot
        /// Where a vertex lies where a branch's wood meets its parent's, a
        /// sibling's, or that of a branch it touches and eases out of: whose
        /// coordinates it takes there. Direct parent comes first, then the
        /// earliest touching branch present at the vertex (so siblings meeting
        /// a third branch both match it), then the parent for a sibling alone.
        @Sendable func meets(_ v: UInt32, _ b: Int) -> Int {
            let parent = active.branches[b].parent
            guard !gathered.isEmpty, active.reach[b] > 0 else { return -1 }
            let here = gathered[Int(places[Int(v)])]
            var met = -1, hasSibling = false
            for k in 0..<4 where here[k] >= 0 && Int(here[k]) != b {
                let other = Int(here[k])
                if parent >= 0 && other == parent { return parent }
                if active.touches[b].contains(other) {
                    if met < 0 || other < met { met = other }
                } else if parent >= 0 && active.branches[other].parent == parent {
                    hasSibling = true
                }
            }
            if met >= 0 { return met }
            guard hasSibling else { return -1 }
            if parent == 0 && active.inCapZone(vertices[Int(v)].position) { return active.cap }
            return parent
        }
        // How far each corner has eased, and out of whose coordinates.
        let eased = formParallelMap(jobs, threads: threads) { job -> [[(weight: Float, from: Int)]?] in
            (job * portion..<min(count, (job + 1) * portion)).map { t in
                active.eases((0..<3).map { vertices[Int(indices[3 * t + $0])].position }, on: owners[t]) { i, branch in meets(indices[3 * t + i], branch) }
            }
        }.flatMap { $0 }
        var seededKeeps = Set<UInt64>()
        if active.multiRoot && !places.isEmpty {
            // Keep a branch on its own coordinates at any vertex where a follower meets it
            // directly, so shorter root-stem transitions near the virtual base never slip.
            for (t, e) in eased.enumerated() where e != nil {
                let b = owners[t]
                for i in 0..<3 {
                    let v = indices[3 * t + i]
                    guard meets(v, b) < 0 else { continue }
                    let here = gathered[Int(places[Int(v)])]
                    for k in 0..<4 where here[k] >= 0 && Int(here[k]) != b {
                        if meets(v, Int(here[k])) == b {
                            seededKeeps.insert(UInt64(places[Int(v)]) << 32 | UInt64(b))
                            break
                        }
                    }
                }
            }
        }
        let keeps = GrowthBarkLayout.keeping(eased, owners: owners, places: places, indices: indices, initial: seededKeeps) { meets(indices[$0], $1) >= 0 }
        func buildCorners(fullSight: Set<Int>) -> [Eased] {
            formParallelMap(jobs, threads: threads) { job -> [Eased] in
                (job * portion..<min(count, (job + 1) * portion)).map { t in
                    let p = (0..<3).map { vertices[Int(indices[3 * t + $0])].position }
                    let b = owners[t]
                    @Sendable func held(_ i: Int, _ branch: Int) -> Int {
                        let v = indices[3 * t + i], met = meets(v, branch)
                        return met < 0 && keeps.contains(UInt64(places.isEmpty ? 0 : places[Int(v)]) << 32 | UInt64(branch)) ? GrowthBarkLayout.keeps : met
                    }
                    let first = eased[t].map { e in (0..<3).map { held($0, b) == GrowthBarkLayout.keeps ? (Float(1), -1) : e[$0] } }
                    let c = active.corners(p, on: b, via: -1, meets: held, eased: first, fullSight: fullSight.contains(b))
                    return Eased(branch: b, from: c.from, own: c.own, under: c.under, weight: c.weight,
                                 met: (0..<3).map { meets(indices[3 * t + $0], b) })
                }
            }.flatMap { $0 }
        }
        var corners = buildCorners(fullSight: [])
        var unfoldResult = GrowthBarkLayout.unfoldReport(&corners, vertices: vertices, tile: tile, places: places, indices: indices)
        let retry = unfoldResult.branches.filter { active.branches[$0].parent >= 0 }
        if !retry.isEmpty {
            corners = buildCorners(fullSight: retry)
            unfoldResult = GrowthBarkLayout.unfoldReport(&corners, vertices: vertices, tile: tile, places: places, indices: indices)
        }
        var fallbacks = unfoldResult.count
        var place: [Corner: UInt32] = [:], out: [Vertex] = [], result: [UInt32] = []
        place.reserveCapacity(vertices.count * 5 / 4)
        out.reserveCapacity(vertices.count * 5 / 4)
        result.reserveCapacity(indices.count)
        var unfoldFallbacks = 0, packFallbacks = 0
        for t in 0..<count {
            let c = corners[t], b = UInt32(c.branch)
            var triUV = (c.own[0], c.own[1], c.own[2])
            var triFork = (SIMD4<Int16>.zero, SIMD4<Int16>.zero, SIMD4<Int16>.zero)
            if c.under == nil && c.weight == [0, 0, 0] {
                unfoldFallbacks += 1
            }
            if let under = c.under {
                if let f0 = Vertex.Fork(difference: c.own[0] - under[0], weight: c.weight[0]),
                   let f1 = Vertex.Fork(difference: c.own[1] - under[1], weight: c.weight[1]),
                   let f2 = Vertex.Fork(difference: c.own[2] - under[2], weight: c.weight[2]) {
                    let fs = (f0.stored, f1.stored, f2.stored)
                    let k0 = Vertex.Fork(fs.0), k1 = Vertex.Fork(fs.1), k2 = Vertex.Fork(fs.2)
                    // Eased by the difference and weight as kept, so the carried set reads back
                    // accurately: it is the one squeezed small, where rounding would turn it over.
                    var u0 = under[0] + k0.difference * k0.weight
                    var u1 = under[1] + k1.difference * k1.weight
                    var u2 = under[2] + k2.difference * k2.weight
                    @inline(__always) func firstArea(_ a: V2, _ b: V2, _ c: V2) -> Float {
                        GrowthBarkLayout.area(k0.sets(a).first, k1.sets(b).first, k2.sets(c).first)
                    }
                    var ok = firstArea(u0, u1, u2) >= 0
                    if !ok {
                        // A near-degenerate triangle can flip across zero from Float32 rounding in
                        // `uv - difference * weight`. Nudge a corner by a few ULPs before falling
                        // back to the branch's own set alone.
                        nudge: for steps in [2, 4, 8, 16] {
                            for i in 0..<3 {
                                let w = i == 0 ? k0.weight : (i == 1 ? k1.weight : k2.weight)
                                guard w > 0 else { continue }
                                let base = i == 0 ? u0 : (i == 1 ? u1 : u2)
                                let scale = max(abs(base.x), abs(base.y), 1) * Float.ulpOfOne
                                for (dx, dy) in [(steps, 0), (-steps, 0), (0, steps), (0, -steps),
                                                 (steps, steps), (steps, -steps), (-steps, steps), (-steps, -steps)] {
                                    let cand = V2(base.x + Float(dx) * scale, base.y + Float(dy) * scale)
                                    let a = i == 0 ? firstArea(cand, u1, u2)
                                          : (i == 1 ? firstArea(u0, cand, u2) : firstArea(u0, u1, cand))
                                    if a > 0 {
                                        if i == 0 { u0 = cand } else if i == 1 { u1 = cand } else { u2 = cand }
                                        ok = true
                                        break nudge
                                    }
                                }
                            }
                        }
                    }
                    if ok {
                        triUV = (u0, u1, u2)
                        triFork = fs
                    } else {
                        packFallbacks += 1
                        fallbacks += 1
                    }
                } else {
                    packFallbacks += 1
                    // A difference too large to keep leaves the triangle with the eased set alone.
                    triUV = (under[0] + (c.own[0] - under[0]) * c.weight[0],
                             under[1] + (c.own[1] - under[1]) * c.weight[1],
                             under[2] + (c.own[2] - under[2]) * c.weight[2])
                }
            }
            for i in 0..<3 {
                let uv = i == 0 ? triUV.0 : (i == 1 ? triUV.1 : triUV.2)
                let fork = i == 0 ? triFork.0 : (i == 1 ? triFork.1 : triFork.2)
                let v = indices[3 * t + i], key = Corner(vertex: v, branch: b, u: uv.x.bitPattern, v: uv.y.bitPattern, fork: fork)
                if let at = place[key] { result.append(at); continue }
                var vertex = vertices[Int(v)]
                vertex.uv = uv
                vertex.liquid = fork
                place[key] = UInt32(out.count)
                result.append(UInt32(out.count))
                out.append(vertex)
            }
        }
        return (out, result, unfoldFallbacks, packFallbacks, fallbacks)
    }
}
