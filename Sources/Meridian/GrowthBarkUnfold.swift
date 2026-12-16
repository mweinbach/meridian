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

    /// Precomputed shape-inverse terms for one corner of one triangle in `unfold`.
    private struct StrainTerm {
        var sj, sk: Int32
        var offJ, offK: V2
        var c0, c1, sums: V2
        var invW: Float
    }

    /// The places on the wood, with the branch, where a corner keeps its own
    /// coordinates: where a triangle eases out of one branch's and a corner
    /// of it, left alone, would ease out of another's. Kept there in every
    /// triangle, the corner shows the same bark in each. `met` tells, for a
    /// corner and a branch, that the corner is on a vertex shared with the
    /// branch it eases out of, which never keeps its own.
    static func keeping(_ eased: [[(weight: Float, from: Int)]?], owners: [Int], places: [UInt32], indices: [UInt32],
                        initial: Set<UInt64> = [], met: (Int, Int) -> Bool) -> Set<UInt64> {
        var keeps = initial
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
    /// Any fold that cannot be removed keeps the branch's own coordinates alone.
    /// Returns the indices of any branches that still had a carried triangle fall back to its own set.
    @discardableResult
    static func unfold(_ corners: inout [Eased], vertices: [Vertex], tile: V2, places: [UInt32], indices: [UInt32]) -> Set<Int> {
        unfoldReport(&corners, vertices: vertices, tile: tile, places: places, indices: indices).branches
    }

    static func unfoldReport(_ corners: inout [Eased], vertices: [Vertex], tile: V2, places: [UInt32], indices: [UInt32])
        -> (branches: Set<Int>, count: Int) {
        guard !places.isEmpty else { return ([], 0) }
        // A place in one branch's coordinates: those it carries on from `from`, or its own where `from` is -1.
        struct Key: Hashable { var place: UInt32; var branch, from: Int32 }
        var slot: [Key: Int] = [:], value: [V2] = [], fixed: [Bool] = [], incCount: [Int] = []
        var mTri: [Int32] = [], mOwn: [Bool] = []
        var mSlots: [SIMD3<Int32>] = []
        var mOff: [(V2, V2, V2)] = []
        // Raw incidence lists flattened into CSR right after construction.
        var rawInc: [[(Int32, UInt8)]] = []

        func join(_ key: Key, _ at: V2, fixed pinned: Bool, member m: Int, corner i: Int) -> (Int32, V2) {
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
                incCount.append(0)
                rawInc.append([])
            }
            if pinned { fixed[s] = true }
            incCount[s] += 1
            rawInc[s].append((Int32(m), UInt8(i)))
            return (Int32(s), at - value[s])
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
            let m = mTri.count
            let p0 = places[Int(indices[3 * t])], p1 = places[Int(indices[3 * t + 1])], p2 = places[Int(indices[3 * t + 2])]
            let k0 = c.met[0] >= 0 ? Key(place: p0, branch: Int32(shown(p0, c.met[0])), from: -1) : Key(place: p0, branch: Int32(c.branch), from: Int32(c.from))
            let k1 = c.met[1] >= 0 ? Key(place: p1, branch: Int32(shown(p1, c.met[1])), from: -1) : Key(place: p1, branch: Int32(c.branch), from: Int32(c.from))
            let k2 = c.met[2] >= 0 ? Key(place: p2, branch: Int32(shown(p2, c.met[2])), from: -1) : Key(place: p2, branch: Int32(c.branch), from: Int32(c.from))
            let j0 = join(k0, under[0], fixed: false, member: m, corner: 0)
            let j1 = join(k1, under[1], fixed: false, member: m, corner: 1)
            let j2 = join(k2, under[2], fixed: false, member: m, corner: 2)
            mTri.append(Int32(t)); mOwn.append(false)
            mSlots.append(SIMD3(j0.0, j1.0, j2.0))
            mOff.append((j0.1, j1.1, j2.1))
        }
        // Fast-skip flag for places that appear on a seam.
        var seamPlace = [Bool](repeating: false, count: places.count)
        for (t, c) in corners.enumerated() {
            for i in 0..<3 where c.met[i] >= 0 { seamPlace[Int(places[Int(indices[3 * t + i])])] = true }
        }
        // The triangles whose own coordinates meet a branch that eases out of
        // them, all round each place where it does; their other corners are held still.
        var round: [(Int, Key, Key, Key)] = []
        for (t, c) in corners.enumerated() {
            let p0 = places[Int(indices[3 * t])], p1 = places[Int(indices[3 * t + 1])], p2 = places[Int(indices[3 * t + 2])]
            guard seamPlace[Int(p0)] || seamPlace[Int(p1)] || seamPlace[Int(p2)] else { continue }
            let b = Int32(c.branch)
            let k0 = Key(place: p0, branch: b, from: -1)
            let k1 = Key(place: p1, branch: b, from: -1)
            let k2 = Key(place: p2, branch: b, from: -1)
            if slot[k0] != nil || slot[k1] != nil || slot[k2] != nil { round.append((t, k0, k1, k2)) }
        }
        let carried = value.count
        for (t, k0, k1, k2) in round {
            let m = mTri.count, own = corners[t].own
            let j0 = join(k0, own[0], fixed: slot[k0].map { $0 >= carried } ?? true, member: m, corner: 0)
            let j1 = join(k1, own[1], fixed: slot[k1].map { $0 >= carried } ?? true, member: m, corner: 1)
            let j2 = join(k2, own[2], fixed: slot[k2].map { $0 >= carried } ?? true, member: m, corner: 2)
            mTri.append(Int32(t)); mOwn.append(true)
            mSlots.append(SIMD3(j0.0, j1.0, j2.0))
            mOff.append((j0.1, j1.1, j2.1))
        }

        let slotCount = value.count, memberCount = mTri.count
        guard memberCount > 0 else { return ([], 0) }

        // How each triangle should look: its 3D shape flattened isometrically and
        // scaled to tile units, so tip-cap triangles where `own` collapses never
        // turn degenerate or inflate relative to their neighbors.
        let invTile = 1 / max((tile.x * tile.y).squareRoot(), 1e-6)
        var shapes: [(V2, V2, V2)] = []
        shapes.reserveCapacity(memberCount)
        for m in 0..<memberCount {
            let t = Int(mTri[m])
            let p0 = vertices[Int(indices[3 * t])].position
            let p1 = vertices[Int(indices[3 * t + 1])].position
            let p2 = vertices[Int(indices[3 * t + 2])].position
            let e1 = p1 - p0, e2 = p2 - p0, e3 = p2 - p1
            let len1 = length(e1), dbl = length(cross(e1, e2))
            let span = max(dot(e1, e1), dot(e2, e2), dot(e3, e3))
            if len1 > 0 && dbl > span * 1e-6 {
                shapes.append((.zero, V2(len1 * invTile, 0), V2(dot(e2, e1) / len1 * invTile, dbl / len1 * invTile)))
            } else {
                let side = max(span.squareRoot() * invTile, 1e-3)
                shapes.append((.zero, V2(side, 0), V2(side * 0.5, side * 0.8660254)))
            }
        }

        // Flatten incidence into CSR arrays with precomputed strain terms.
        var slotStart = [Int](repeating: 0, count: slotCount + 1)
        for s in 0..<slotCount { slotStart[s + 1] = slotStart[s] + incCount[s] }
        let totalInc = slotStart[slotCount]
        var incMember = [Int32](repeating: 0, count: totalInc)
        var terms: [StrainTerm] = []
        terms.reserveCapacity(totalInc)
        @inline(__always) func cornerSlot(_ m: Int, _ c: Int) -> Int32 {
            c == 0 ? mSlots[m].x : (c == 1 ? mSlots[m].y : mSlots[m].z)
        }
        @inline(__always) func cornerOff(_ m: Int, _ c: Int) -> V2 {
            c == 0 ? mOff[m].0 : (c == 1 ? mOff[m].1 : mOff[m].2)
        }
        @inline(__always) func shapeCorner(_ r: (V2, V2, V2), _ c: Int) -> V2 {
            c == 0 ? r.0 : (c == 1 ? r.1 : r.2)
        }
        var write = 0
        for s in 0..<slotCount {
            for (m32, i8) in rawInc[s] {
                let m = Int(m32), i = Int(i8), j = (i + 1) % 3, k = (i + 2) % 3
                incMember[write] = m32
                write += 1
                let oi = cornerOff(m, i)
                let offJ = cornerOff(m, j) - oi, offK = cornerOff(m, k) - oi
                let r = shapes[m], ri = shapeCorner(r, i)
                let ra = shapeCorner(r, j) - ri, rb = shapeCorner(r, k) - ri
                let w = ra.x * rb.y - ra.y * rb.x
                let invW = 1 / w
                let c0 = V2(rb.y, -ra.y) * invW, c1 = V2(-rb.x, ra.x) * invW
                terms.append(StrainTerm(sj: cornerSlot(m, j), sk: cornerSlot(m, k), offJ: offJ, offK: offK,
                                        c0: c0, c1: c1, sums: V2(c0.x + c0.y, c1.x + c1.y), invW: invW))
            }
        }
        rawInc.removeAll()

        /// The carried coordinate read back after `Vertex.Fork` round-trip.
        @inline(__always) func storedFirst(_ under: V2, own: V2, weight: Float) -> V2? {
            guard let f = Vertex.Fork(difference: own - under, weight: weight) else { return nil }
            let kept = Vertex.Fork(f.stored)
            return kept.sets(under + kept.difference * kept.weight).first
        }

        /// Twice the signed area of the carried set after `Vertex.Fork` round-trip, or `nil` if unrepresentable.
        @inline(__always) func storedArea(_ t: Int, _ p0: V2, _ p1: V2, _ p2: V2) -> Float? {
            let c = corners[t]
            guard let s0 = storedFirst(p0, own: c.own[0], weight: c.weight[0]),
                  let s1 = storedFirst(p1, own: c.own[1], weight: c.weight[1]),
                  let s2 = storedFirst(p2, own: c.own[2], weight: c.weight[2]) else { return nil }
            return GrowthBarkLayout.area(s0, s1, s2)
        }

        @inline(__always) func mirrored(_ m: Int) -> Bool {
            let sl = mSlots[m], of = mOff[m]
            let p0 = value[Int(sl.x)] + of.0
            let p1 = value[Int(sl.y)] + of.1
            let p2 = value[Int(sl.z)] + of.2
            let x = p1 - p0, y = p2 - p0
            return x.x * y.y - x.y * y.x < 0
        }

        // Ignore own-set triangles that were already mirrored before unfolding so we do
        // not waste budget or sacrifice a carried triangle trying to repair them.
        var badOwn = [Bool](repeating: false, count: memberCount)
        for m in 0..<memberCount where mOwn[m] { badOwn[m] = mirrored(m) }
        // A carried triangle with a free corner at weight 1 can be untangled
        // privately at the end without affecting any neighbour's displayed bark.
        var privateFixable = [Bool](repeating: false, count: memberCount)
        for m in 0..<memberCount where !mOwn[m] {
            let c = corners[Int(mTri[m])]
            privateFixable[m] = (0..<3).contains { c.weight[$0] >= 1 && c.met[$0] < 0 }
        }
        @inline(__always) func isWrong(_ m: Int) -> Bool { !badOwn[m] && mirrored(m) }

        // Reusable scratch buffers (zero per-call heap allocations in the inner loop).
        var edgeBuf: [(from: V2, to: V2)] = []
        edgeBuf.reserveCapacity(16)
        var kernelBuf: [V2] = [], clipBuf: [V2] = []
        kernelBuf.reserveCapacity(32); clipBuf.reserveCapacity(32)
        var nbrBuf: [(aj: V2, bk: V2, idx: Int)] = []
        nbrBuf.reserveCapacity(16)

        // Moves a place into the kernel of its link, where every triangle round it is the right way up, if there is one.
        func open(_ s: Int, minHeight: Float = 0) {
            let range = slotStart[s]..<slotStart[s + 1]
            let start = value[s]
            edgeBuf.removeAll(keepingCapacity: true)
            var allIn = true
            var low = start, high = start
            for idx in range {
                if badOwn[Int(incMember[idx])] { continue }
                let term = terms[idx]
                let f = value[Int(term.sj)] + term.offJ
                let t = value[Int(term.sk)] + term.offK
                edgeBuf.append((f, t))
                let d = t - f, span = (d.x * d.x + d.y * d.y).squareRoot()
                if GrowthBarkLayout.area(f, t, start) <= span * minHeight { allIn = false }
                low = pointwiseMin(low, pointwiseMin(f, t))
                high = pointwiseMax(high, pointwiseMax(f, t))
            }
            if allIn { return }
            @inline(__always) func inside(_ p: V2, _ mh: Float) -> Bool {
                for e in edgeBuf {
                    if mh == 0 {
                        if GrowthBarkLayout.area(e.from, e.to, p) <= 0 { return false }
                    } else {
                        let d = e.to - e.from, span = (d.x * d.x + d.y * d.y).squareRoot()
                        if GrowthBarkLayout.area(e.from, e.to, p) <= span * mh { return false }
                    }
                }
                return true
            }
            let heights: [Float] = minHeight > 0 ? [minHeight, minHeight * 0.25, minHeight * 0.05, 0] : [0]
            for mh in heights {
                kernelBuf.removeAll(keepingCapacity: true)
                kernelBuf.append(low); kernelBuf.append(V2(high.x, low.y))
                kernelBuf.append(high); kernelBuf.append(V2(low.x, high.y))
                var valid = true
                for e in edgeBuf {
                    if kernelBuf.isEmpty { break }
                    let d = e.to - e.from, span = (d.x * d.x + d.y * d.y).squareRoot()
                    guard span > 0 else { valid = false; break }
                    let pad = max(span * 1e-3, mh)
                    clipBuf.removeAll(keepingCapacity: true)
                    let count = kernelBuf.count
                    for n in 0..<count {
                        let p = kernelBuf[n], q = kernelBuf[(n + 1) % count]
                        let sp = GrowthBarkLayout.area(e.from, e.to, p) / span - pad
                        let sq = GrowthBarkLayout.area(e.from, e.to, q) / span - pad
                        if sp >= 0 { clipBuf.append(p) }
                        if (sp >= 0) != (sq >= 0) { clipBuf.append(p + (q - p) * (sp / (sp - sq))) }
                    }
                    swap(&kernelBuf, &clipBuf)
                }
                guard valid, kernelBuf.count >= 3 else { continue }
                var sum = V2.zero
                for p in kernelBuf { sum += p }
                let target = sum / Float(kernelBuf.count)
                if mh > 0 && inside(target, mh) { value[s] = target; return }
                for f: Float in [0.25, 0.5, 0.75, 1] {
                    let cand = start + (target - start) * f
                    if inside(cand, mh) { value[s] = cand; return }
                }
                if mh > 0 && inside(target, 0) { value[s] = target; return }
            }
        }

        // Moves a place downhill on its regularised mean-ratio strain a few steps;
        // held, it never turns more of the triangles round it over.
        func ease(_ s: Int, held: Bool, relaxTiny: Bool, minDetFloor: Float = 1e-2) {
            let start = slotStart[s], end = slotStart[s + 1]
            let x0 = value[s]
            nbrBuf.removeAll(keepingCapacity: true)
            var reach2: Float = 0
            for idx in start..<end {
                if badOwn[Int(incMember[idx])] { continue }
                let term = terms[idx]
                let aj = value[Int(term.sj)] + term.offJ
                let bk = value[Int(term.sk)] + term.offK
                nbrBuf.append((aj, bk, idx))
                let da = aj - x0, db = bk - x0
                reach2 = max(reach2, max(da.x * da.x + da.y * da.y, db.x * db.x + db.y * db.y))
            }
            let reach = reach2.squareRoot()
            let count = nbrBuf.count
            guard count > 0 else { return }

            @inline(__always) func strainValue(_ x: V2, _ delta: Float) -> (value: Float, least: Float, turned: Int, neg: Int) {
                var e: Float = 0, least = Float.infinity, turned = 0, neg = 0
                let d4 = 4 * delta * delta
                for k in 0..<count {
                    let nb = nbrBuf[k], term = terms[nb.idx]
                    let a = nb.aj - x, b = nb.bk - x
                    let det = (a.x * b.y - a.y * b.x) * term.invW
                    if det < least { least = det }
                    if det <= 0 { turned += 1 }
                    if det < 0 { neg += 1 }
                    let root = (det * det + d4).squareRoot(), sigma = (det + root) * 0.5
                    guard sigma > 0 else { return (.infinity, least, turned, neg) }
                    let s00 = a.x * term.c0.x + b.x * term.c0.y, s01 = a.x * term.c1.x + b.x * term.c1.y
                    let s10 = a.y * term.c0.x + b.y * term.c0.y, s11 = a.y * term.c1.x + b.y * term.c1.y
                    let norm = s00 * s00 + s01 * s01 + s10 * s10 + s11 * s11
                    e += norm / (2 * sigma)
                }
                return (e, least, turned, neg)
            }

            @inline(__always) func strainGrad(_ x: V2, _ delta: Float) -> (value: Float, slope: V2) {
                var e: Float = 0, g = V2.zero
                let d4 = 4 * delta * delta
                for k in 0..<count {
                    let nb = nbrBuf[k], term = terms[nb.idx]
                    let a = nb.aj - x, b = nb.bk - x
                    let det = (a.x * b.y - a.y * b.x) * term.invW
                    let root = (det * det + d4).squareRoot(), sigma = (det + root) * 0.5
                    guard sigma > 0 else { return (.infinity, .zero) }
                    let s00 = a.x * term.c0.x + b.x * term.c0.y, s01 = a.x * term.c1.x + b.x * term.c1.y
                    let s10 = a.y * term.c0.x + b.y * term.c0.y, s11 = a.y * term.c1.x + b.y * term.c1.y
                    let norm = s00 * s00 + s01 * s01 + s10 * s10 + s11 * s11
                    let inv2s = 0.5 / sigma
                    e += norm * inv2s
                    let dNorm = V2(s00 * term.sums.x + s01 * term.sums.y, s10 * term.sums.x + s11 * term.sums.y) * -2
                    let dDet = V2(a.y - b.y, b.x - a.x) * term.invW
                    let dSigma = 0.5 * (1 + det / max(root, 1e-30))
                    g += dNorm * inv2s - dDet * (norm * dSigma * 2 * inv2s * inv2s)
                }
                return (e, g)
            }

            for _ in 0..<4 {
                let x = value[s]
                var least = Float.infinity, turned = 0, neg = 0
                for k in 0..<count {
                    let nb = nbrBuf[k], term = terms[nb.idx]
                    let a = nb.aj - x, b = nb.bk - x
                    let det = (a.x * b.y - a.y * b.x) * term.invW
                    if det < least { least = det }
                    if det <= 0 { turned += 1 }
                    if det < 0 { neg += 1 }
                }
                let floor = minDetFloor
                let delta: Float
                if turned > 0 {
                    delta = (floor * (floor - min(least, 0))).squareRoot()
                } else if relaxTiny && least < floor {
                    delta = (floor * (floor - least)).squareRoot()
                } else {
                    delta = 0
                }
                let here = strainGrad(x, delta)
                let len = (here.slope.x * here.slope.x + here.slope.y * here.slope.y).squareRoot()
                guard here.value.isFinite, len > 0 else { return }
                let dir = here.slope / len
                var step = reach * 0.5, moved = false
                for _ in 0..<12 {
                    let y = x - dir * step
                    let there = strainValue(y, delta)
                    if there.value < here.value, !held || (there.neg <= neg && there.turned <= turned) {
                        value[s] = y
                        moved = true
                        break
                    }
                    step *= 0.5
                }
                if !moved { return }
            }
        }

        // Integer-stamped BFS buffers (reused across all rounds and patches).
        var slotStamp = [Int](repeating: 0, count: slotCount), sMark = 0
        var triStamp = [Int](repeating: 0, count: memberCount), tMark = 0
        var bfsSlots: [Int] = []
        bfsSlots.reserveCapacity(1024)

        // First: fast global kernel-opening passes (fixes most folds in a few milliseconds).
        func runOpen(_ seed: inout [Int], minHeight: Float) {
            var fewestOpen = Int.max, calmOpen = 0
            for _ in 0..<64 where !seed.isEmpty {
                if seed.count < fewestOpen { (fewestOpen, calmOpen) = (seed.count, 0) } else { calmOpen += 1 }
                if calmOpen >= 4 { break }
                sMark &+= 1
                bfsSlots.removeAll(keepingCapacity: true)
                for m in seed {
                    let sl = mSlots[m]
                    for x in [Int(sl.x), Int(sl.y), Int(sl.z)] where !fixed[x] && slotStamp[x] != sMark {
                        slotStamp[x] = sMark
                        bfsSlots.append(x)
                    }
                }
                bfsSlots.sort()
                for s in bfsSlots { open(s, minHeight: minHeight) }
                tMark &+= 1
                var nextWrong: [Int] = []
                for m in seed where triStamp[m] != tMark {
                    triStamp[m] = tMark
                    if isWrong(m) { nextWrong.append(m) }
                }
                for s in bfsSlots {
                    for idx in slotStart[s]..<slotStart[s + 1] {
                        let m = Int(incMember[idx])
                        if triStamp[m] != tMark {
                            triStamp[m] = tMark
                            if isWrong(m) { nextWrong.append(m) }
                        }
                    }
                }
                seed = nextWrong
            }
        }
        var wrong = (0..<memberCount).filter(isWrong)
        runOpen(&wrong, minHeight: 0)

        // Second: solve remaining folds one local patch at a time, so a stalled
        // fork never burns iterations over unrelated forks.
        var inScope = [Int](repeating: 0, count: memberCount)
        if !wrong.isEmpty {
            var wrongFlag = [Bool](repeating: false, count: memberCount)
            for m in wrong { wrongFlag[m] = true }
            var assigned = [Bool](repeating: false, count: memberCount)
            var patches: [[Int]] = []
            var seedMark = 0
            for seed in wrong where !assigned[seed] {
                var patch = [seed]
                assigned[seed] = true
                var head = 0
                while head < patch.count {
                    let m = patch[head]; head += 1
                    seedMark &+= 1
                    bfsSlots.removeAll(keepingCapacity: true)
                    let sl = mSlots[m]
                    for x in [Int(sl.x), Int(sl.y), Int(sl.z)] where !fixed[x] && slotStamp[x] != seedMark {
                        slotStamp[x] = seedMark
                        bfsSlots.append(x)
                    }
                    // Group wrong triangles within 2 free rings of each other.
                    var ringStart = 0
                    for _ in 0..<2 {
                        let ringEnd = bfsSlots.count
                        for i in ringStart..<ringEnd {
                            let s = bfsSlots[i]
                            for idx in slotStart[s]..<slotStart[s + 1] {
                                let nm = Int(incMember[idx])
                                if wrongFlag[nm], !assigned[nm] {
                                    assigned[nm] = true
                                    patch.append(nm)
                                }
                                let nsl = mSlots[nm]
                                for x in [Int(nsl.x), Int(nsl.y), Int(nsl.z)] where !fixed[x] && slotStamp[x] != seedMark {
                                    slotStamp[x] = seedMark
                                    bfsSlots.append(x)
                                }
                            }
                        }
                        ringStart = ringEnd
                    }
                }
                patches.append(patch)
            }
            sMark = seedMark

            let stages: [(held: Bool, rings: Int, patience: Int, relaxTiny: Bool)] = [
                (false, 4, 32, false),
                (true, 4, 32, false),
                (false, 4, 40, true),
                (true, 4, 40, true),
                (false, 8, 40, true),
                (true, 8, 40, true),
                (false, 12, 24, true),
                (true, 12, 24, true),
            ]
            // Track all slots ever touched by a patch so its best snapshot stays tiny.
            var snapMark = [Int](repeating: 0, count: slotCount), pSnap = 0
            var patchSlots: [Int] = []
            var bestValues: [V2] = []
            var patchWrong: [Int] = []
            var patchCapMark = [Int](repeating: 0, count: memberCount)

            for initialPatch in patches {
                let alive = initialPatch.filter(isWrong)
                if alive.isEmpty { continue }
                pSnap &+= 1
                patchSlots.removeAll(keepingCapacity: true)
                bestValues.removeAll(keepingCapacity: true)
                patchWrong = []
                var bestCount = 0

                func snapshot() {
                    bestValues.removeAll(keepingCapacity: true)
                    bestValues.reserveCapacity(patchSlots.count)
                    for s in patchSlots { bestValues.append(value[s]) }
                    bestCount = patchWrong.count
                }
                func restore() {
                    for i in patchSlots.indices { value[patchSlots[i]] = bestValues[i] }
                }
                func recordSlots(_ list: [Int], _ fewest: inout Int) {
                    for s in list where snapMark[s] != pSnap {
                        snapMark[s] = pSnap
                        patchSlots.append(s)
                        bestValues.append(value[s])
                        for idx in slotStart[s]..<slotStart[s + 1] {
                            let m = Int(incMember[idx])
                            if inScope[m] != pSnap {
                                inScope[m] = pSnap
                                if isWrong(m) {
                                    bestCount += 1
                                    fewest += 1
                                    patchWrong.append(m)
                                }
                            }
                        }
                    }
                }
                var initFewest = 0
                var initSlots: [Int] = []
                for m in alive {
                    if inScope[m] != pSnap {
                        inScope[m] = pSnap
                        bestCount += 1
                        patchWrong.append(m)
                    }
                    let sl = mSlots[m]
                    for x in [Int(sl.x), Int(sl.y), Int(sl.z)] where !fixed[x] { initSlots.append(x) }
                }
                recordSlots(initSlots, &initFewest)
                if patchSlots.isEmpty { continue }

                var patchMembers: [Int] = []
                func refreshWrong() {
                    patchMembers.removeAll(keepingCapacity: true)
                    tMark &+= 1
                    for m in alive where patchCapMark[m] != tMark {
                        patchCapMark[m] = tMark
                        if isWrong(m) { patchMembers.append(m) }
                    }
                    for s in patchSlots {
                        for idx in slotStart[s]..<slotStart[s + 1] {
                            let m = Int(incMember[idx])
                            if patchCapMark[m] != tMark {
                                patchCapMark[m] = tMark
                                if isWrong(m) { patchMembers.append(m) }
                            }
                        }
                    }
                    patchWrong = patchMembers
                }

                let patchBudget = max(120_000, alive.count * 4_000)
                var patchMoves = 0
                for stage in stages {
                    if bestCount == 0 || patchMoves >= patchBudget { break }
                    restore()
                    refreshWrong()
                    if patchWrong.isEmpty { bestCount = 0; break }
                    if stage.rings >= 8 && patchWrong.allSatisfy({ privateFixable[$0] }) { break }
                    var fewest = patchWrong.count, calm = 0
                    let maxRounds = stage.rings > 8 ? 64 : (stage.rings > 4 ? 128 : 192)
                    for _ in 0..<maxRounds where !patchWrong.isEmpty && patchMoves < patchBudget {
                        if patchWrong.count < bestCount { snapshot() }
                        if patchWrong.count < fewest { (fewest, calm) = (patchWrong.count, 0) } else { calm += 1 }
                        if calm >= stage.patience { break }
                        sMark &+= 1
                        bfsSlots.removeAll(keepingCapacity: true)
                        for m in patchWrong {
                            let sl = mSlots[m]
                            for x in [Int(sl.x), Int(sl.y), Int(sl.z)] where !fixed[x] && slotStamp[x] != sMark {
                                slotStamp[x] = sMark
                                bfsSlots.append(x)
                            }
                        }
                        var ringStart = 0
                        for _ in 0..<stage.rings {
                            let ringEnd = bfsSlots.count
                            if ringStart == ringEnd { break }
                            for i in ringStart..<ringEnd {
                                let s = bfsSlots[i]
                                for idx in slotStart[s]..<slotStart[s + 1] {
                                    let nm = Int(incMember[idx])
                                    let nsl = mSlots[nm]
                                    for x in [Int(nsl.x), Int(nsl.y), Int(nsl.z)] where !fixed[x] && slotStamp[x] != sMark {
                                        slotStamp[x] = sMark
                                        bfsSlots.append(x)
                                    }
                                }
                            }
                            ringStart = ringEnd
                        }
                        recordSlots(bfsSlots, &fewest)
                        bfsSlots.sort()
                        patchMoves += bfsSlots.count
                        for s in bfsSlots { ease(s, held: stage.held, relaxTiny: stage.relaxTiny) }
                        tMark &+= 1
                        var nextWrong: [Int] = []
                        for m in patchWrong where patchCapMark[m] != tMark {
                            patchCapMark[m] = tMark
                            if isWrong(m) { nextWrong.append(m) }
                        }
                        for s in bfsSlots {
                            for idx in slotStart[s]..<slotStart[s + 1] {
                                let m = Int(incMember[idx])
                                if patchCapMark[m] != tMark {
                                    patchCapMark[m] = tMark
                                    if isWrong(m) { nextWrong.append(m) }
                                }
                            }
                        }
                        patchWrong = nextWrong
                        if patchWrong.count < bestCount { snapshot() }
                    }
                    if !patchWrong.isEmpty {
                        var opened = false
                        sMark &+= 1
                        bfsSlots.removeAll(keepingCapacity: true)
                        for m in patchWrong {
                            let sl = mSlots[m]
                            for x in [Int(sl.x), Int(sl.y), Int(sl.z)] where !fixed[x] && slotStamp[x] != sMark {
                                slotStamp[x] = sMark
                                bfsSlots.append(x)
                            }
                        }
                        recordSlots(bfsSlots, &fewest)
                        bfsSlots.sort()
                        for _ in 0..<8 where !bfsSlots.isEmpty {
                            var moved = false
                            for s in bfsSlots {
                                let prev = value[s]
                                open(s, minHeight: 0)
                                if value[s] != prev { moved = true; opened = true }
                            }
                            if !moved { break }
                        }
                        if opened { refreshWrong() }
                    }
                    if patchWrong.count < bestCount { snapshot() }
                }
                restore()
                if bestCount > 0 && patchMoves < patchBudget {
                    refreshWrong()
                    if !patchWrong.allSatisfy({ privateFixable[$0] }) {
                        // Escape symmetric local minima via local Laplacian smoothing followed by
                        // softly regularised easing and kernel opening; snapshots guard against regression.
                        for escapeRings in [3, 6] {
                            if bestCount == 0 || patchWrong.allSatisfy({ privateFixable[$0] }) || patchMoves >= patchBudget { break }
                            restore()
                            refreshWrong()
                            sMark &+= 1
                            bfsSlots.removeAll(keepingCapacity: true)
                            for m in patchWrong {
                                let sl = mSlots[m]
                                for x in [Int(sl.x), Int(sl.y), Int(sl.z)] where !fixed[x] && slotStamp[x] != sMark {
                                    slotStamp[x] = sMark
                                    bfsSlots.append(x)
                                }
                            }
                            var ringStart = 0
                            for _ in 0..<escapeRings {
                                let ringEnd = bfsSlots.count
                                if ringStart == ringEnd { break }
                                for i in ringStart..<ringEnd {
                                    let s = bfsSlots[i]
                                    for idx in slotStart[s]..<slotStart[s + 1] {
                                        let nsl = mSlots[Int(incMember[idx])]
                                        for x in [Int(nsl.x), Int(nsl.y), Int(nsl.z)] where !fixed[x] && slotStamp[x] != sMark {
                                            slotStamp[x] = sMark
                                            bfsSlots.append(x)
                                        }
                                    }
                                }
                                ringStart = ringEnd
                            }
                            var dummy = 0
                            recordSlots(bfsSlots, &dummy)
                            bfsSlots.sort()
                            var smoothed = [V2](repeating: .zero, count: bfsSlots.count)
                            for _ in 0..<6 {
                                for (bi, s) in bfsSlots.enumerated() {
                                    var sum = V2.zero, wSum: Float = 0
                                    for idx in slotStart[s]..<slotStart[s + 1] {
                                        if badOwn[Int(incMember[idx])] { continue }
                                        let term = terms[idx]
                                        sum += (value[Int(term.sj)] + term.offJ) + (value[Int(term.sk)] + term.offK)
                                        wSum += 2
                                    }
                                    smoothed[bi] = wSum > 0 ? sum / wSum : value[s]
                                }
                                for (bi, s) in bfsSlots.enumerated() { value[s] = smoothed[bi] }
                            }
                            for (held, floorVal, rounds) in [(false, Float(0.2), 16), (false, Float(0.01), 40), (true, Float(0.01), 40)] {
                                for _ in 0..<rounds where !patchWrong.isEmpty && patchMoves < patchBudget {
                                    for s in bfsSlots { ease(s, held: held, relaxTiny: true, minDetFloor: floorVal) }
                                    patchMoves += bfsSlots.count
                                    refreshWrong()
                                    if patchWrong.count < bestCount { snapshot() }
                                }
                            }
                            if !patchWrong.isEmpty {
                                for _ in 0..<8 {
                                    var moved = false
                                    for s in bfsSlots {
                                        let prev = value[s]
                                        open(s, minHeight: 0)
                                        if value[s] != prev { moved = true }
                                    }
                                    if !moved { break }
                                }
                                refreshWrong()
                                if patchWrong.count < bestCount { snapshot() }
                            }
                        }
                        restore()
                    }
                }
            }
        }

        // Third: monotonically widen any tiny-area carried triangles that flip
        // negative only after `Vertex.Fork` round-trip. Each vertex move is
        // reverted if it increases either exact or round-tripped negative count.
        @inline(__always) func storedOnlyMirrored(_ m: Int) -> Bool {
            guard !mOwn[m] else { return false }
            let sl = mSlots[m], of = mOff[m]
            let p0 = value[Int(sl.x)] + of.0, p1 = value[Int(sl.y)] + of.1, p2 = value[Int(sl.z)] + of.2
            let a = GrowthBarkLayout.area(p0, p1, p2)
            guard a >= 0 && a < 1e-4, let sa = storedArea(Int(mTri[m]), p0, p1, p2) else { return false }
            return sa < 0
        }
        @inline(__always) func incidentBad(_ s: Int) -> (neg: Int, storedNeg: Int) {
            var neg = 0, storedNeg = 0
            for idx in slotStart[s]..<slotStart[s + 1] {
                let m = Int(incMember[idx])
                if badOwn[m] { continue }
                let sl = mSlots[m], of = mOff[m]
                let p0 = value[Int(sl.x)] + of.0, p1 = value[Int(sl.y)] + of.1, p2 = value[Int(sl.z)] + of.2
                let a = GrowthBarkLayout.area(p0, p1, p2)
                if a < 0 { neg += 1; storedNeg += 1 }
                else if !mOwn[m] && a < 1e-4, let sa = storedArea(Int(mTri[m]), p0, p1, p2), sa < 0 { storedNeg += 1 }
            }
            return (neg, storedNeg)
        }
        var roundtripWrong = (0..<memberCount).filter(storedOnlyMirrored)
        for _ in 0..<16 where !roundtripWrong.isEmpty {
            sMark &+= 1
            bfsSlots.removeAll(keepingCapacity: true)
            for m in roundtripWrong {
                let sl = mSlots[m]
                for x in [Int(sl.x), Int(sl.y), Int(sl.z)] where !fixed[x] && slotStamp[x] != sMark {
                    slotStamp[x] = sMark
                    bfsSlots.append(x)
                }
            }
            var ringStart = 0
            for _ in 0..<2 {
                let ringEnd = bfsSlots.count
                for i in ringStart..<ringEnd {
                    let s = bfsSlots[i]
                    for idx in slotStart[s]..<slotStart[s + 1] {
                        let nm = Int(incMember[idx]), nsl = mSlots[nm]
                        for x in [Int(nsl.x), Int(nsl.y), Int(nsl.z)] where !fixed[x] && slotStamp[x] != sMark {
                            slotStamp[x] = sMark
                            bfsSlots.append(x)
                        }
                    }
                }
                ringStart = ringEnd
            }
            bfsSlots.sort()
            var anyMoved = false
            for s in bfsSlots {
                let saved = value[s]
                let before = incidentBad(s)
                if before.storedNeg > 0 {
                    open(s, minHeight: 2e-4)
                    let afterOpen = incidentBad(s)
                    if afterOpen.neg > before.neg || afterOpen.storedNeg > before.storedNeg {
                        value[s] = saved
                    } else if value[s] != saved {
                        anyMoved = true
                    }
                }
                let mid = value[s]
                let beforeEase = incidentBad(s)
                ease(s, held: true, relaxTiny: true)
                let afterEase = incidentBad(s)
                if afterEase.neg > beforeEase.neg || afterEase.storedNeg > beforeEase.storedNeg {
                    value[s] = mid
                } else if value[s] != mid {
                    anyMoved = true
                }
            }
            if !anyMoved { break }
            tMark &+= 1
            var nextWrong: [Int] = []
            for m in roundtripWrong where triStamp[m] != tMark {
                triStamp[m] = tMark
                if storedOnlyMirrored(m) { nextWrong.append(m) }
            }
            for s in bfsSlots {
                for idx in slotStart[s]..<slotStart[s + 1] {
                    let m = Int(incMember[idx])
                    if triStamp[m] != tMark {
                        triStamp[m] = tMark
                        if storedOnlyMirrored(m) { nextWrong.append(m) }
                    }
                }
            }
            roundtripWrong = nextWrong
        }

        for m in 0..<memberCount {
            let sl = mSlots[m], of = mOff[m]
            let moved = [value[Int(sl.x)] + of.0, value[Int(sl.y)] + of.1, value[Int(sl.z)] + of.2]
            if mOwn[m] { corners[Int(mTri[m])].own = moved } else { corners[Int(mTri[m])].under = moved }
        }
        // A fold left at a corner that shows its own coordinates alone takes,
        // there only, the point that gives the triangle its own shape: the bark
        // there reads its own coordinates whatever those it eases out of.
        for m in 0..<memberCount where !mOwn[m] {
            let t = Int(mTri[m]), c = corners[t]
            guard let under = c.under else { continue }
            let aNow = GrowthBarkLayout.area(under[0], under[1], under[2])
            let saNow = storedArea(t, under[0], under[1], under[2])
            if aNow >= 0 && (saNow == nil || saNow! >= 0) { continue }
            let sh = shapes[m], shape = [sh.0, sh.1, sh.2]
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
                    let sa = storedArea(t, trial[0], trial[1], trial[2])
                    if let sa, sa >= 0, a > most { (most, corners[t].under) = (a, trial) }
                    if let sa, sa >= 0, a > 1e-6 { break }
                }
            }
        }
        // Any triangle whose carried coordinates are still mirrored falls back
        // to the branch's own coordinates alone (weight 0, no fork data), so no
        // mirrored normal map shows.
        var fallbackBranches = Set<Int>(), fallbackCount = 0
        for m in 0..<memberCount where !mOwn[m] {
            let t = Int(mTri[m])
            guard let under = corners[t].under else { continue }
            if GrowthBarkLayout.area(under[0], under[1], under[2]) < 0 {
                fallbackBranches.insert(corners[t].branch)
                fallbackCount += 1
                corners[t].under = nil
                corners[t].weight = [0, 0, 0]
            }
        }
        return (fallbackBranches, fallbackCount)
    }

    /// Twice the signed area of a triangle of coordinates.
    static func area(_ a: V2, _ b: V2, _ c: V2) -> Float {
        let x = b - a, y = c - a
        return x.x * y.y - x.y * y.x
    }
}
