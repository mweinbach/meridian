import Foundation

// Deterministic ordering helpers, symmetric triangle-pair mending support, and
// midpoint dual-path quadification used when convex-hull pairing and diagonal
// ladders still leave leftover triangles on a skin joint.

extension SkinMesher {
    @inline(__always) static func lexLess(_ a: [Int], _ b: [Int]) -> Bool {
        let m = min(a.count, b.count)
        for i in 0..<m where a[i] != b[i] { return a[i] < b[i] }
        return a.count < b.count
    }

    @inline(__always) static func canonicalCycle(_ f: [Int]) -> [Int] {
        guard f.count > 1 else { return f }
        var k0 = 0
        for k in 1..<f.count where f[k] < f[k0] { k0 = k }
        return k0 == 0 ? f : Array(f[k0...] + f[..<k0])
    }

    @inline(__always) static func edgeCode(_ u: Int, _ v: Int, stride: Int) -> UInt64 {
        UInt64(u) &* UInt64(stride) &+ UInt64(v)
    }

    /// Rounds `x` to the nearest integer, pulling values within `1e-3` of a
    /// half-integer toward zero so tiny rounding jitter never flips a tie and
    /// mirror-symmetric angles `±x` stay exact negatives.
    @inline(__always) static func roundHalfZero(_ x: Double) -> Double {
        let k = (abs(x) + 0.5 - 1e-3).rounded(.down)
        return x >= 0 ? k : -k
    }

    /// Shortest simple symmetric chain of non-ring faces connecting a triangle
    /// `start` (with `faceTwin[start] != start`) to its mirror twin, passing
    /// only through quads and crossing the mirror plane across either a single
    /// mirror-crossing edge or a single self-mirrored quad.
    static func shortestMirrorPairChain(
        from start: Int, faces: [[Int]], owner: [UInt64: Int], stride: Int, faceTwin: [Int], maxHalf: Int
    ) -> [Int]? {
        let nF = faces.count
        let target = faceTwin[start]
        guard target != start, target >= 0 else { return nil }
        var parent = [Int](repeating: -1, count: nF)
        var depth = [Int](repeating: -1, count: nF)
        parent[start] = start
        depth[start] = 0
        var queue = [start], head = 0
        func halfPath(to f: Int) -> [Int] {
            var path = [f]
            while path.last! != start { path.append(parent[path.last!]) }
            path.reverse()
            return path
        }
        var best: [Int]?
        while head < queue.count {
            let f = queue[head]
            head += 1
            let d = depth[f]
            if let best, 2 * (d + 1) > best.count { break }
            let fv = faces[f], fc = fv.count
            for e in 0..<fc {
                let u = fv[e], v = fv[(e + 1) % fc]
                guard let g = owner[edgeCode(v, u, stride: stride)] else { continue }
                let gt = faceTwin[g]
                if g == faceTwin[f] {
                    // Direct mirror-crossing edge between `f` and its twin.
                    let half = halfPath(to: f)
                    let cand = half + half.reversed().map { faceTwin[$0] }
                    if best == nil || cand.count < best!.count { best = cand }
                } else if faces[g].count == 4 && gt == g {
                    // Single self-mirrored quad bridges `f` and `faceTwin[f]`.
                    let half = halfPath(to: f)
                    let cand = half + [g] + half.reversed().map { faceTwin[$0] }
                    if best == nil || cand.count < best!.count { best = cand }
                } else if d + 1 < maxHalf && faces[g].count == 4 && gt != g && parent[g] < 0 && parent[gt] < 0 {
                    parent[g] = f
                    depth[g] = d + 1
                    queue.append(g)
                }
            }
        }
        return best
    }

    /// Shortest simple chain of self-mirrored faces connecting two distinct
    /// self-mirrored triangles along self-mirrored edges.
    static func shortestSelfMirroredChain(
        from start: Int, faces: [[Int]], owner: [UInt64: Int], stride: Int,
        vertexTwin: [Int], faceTwin: [Int], maxLen: Int
    ) -> [Int]? {
        let nF = faces.count
        var parent = [Int](repeating: -1, count: nF)
        var depth = [Int](repeating: -1, count: nF)
        parent[start] = start
        depth[start] = 0
        var queue = [start], head = 0
        while head < queue.count {
            let f = queue[head]
            head += 1
            let d = depth[f]
            if d + 1 >= maxLen { continue }
            let fv = faces[f], fc = fv.count
            for e in 0..<fc {
                let u = fv[e], v = fv[(e + 1) % fc]
                guard vertexTwin[u] == v else { continue }
                guard let g = owner[edgeCode(v, u, stride: stride)], parent[g] < 0, faceTwin[g] == g else { continue }
                if faces[g].count == 3 && g != start {
                    var path = [g, f]
                    while path.last! != start { path.append(parent[path.last!]) }
                    path.reverse()
                    return path
                }
                if faces[g].count == 4 {
                    parent[g] = f
                    depth[g] = d + 1
                    queue.append(g)
                }
            }
        }
        return nil
    }

    /// Shortest simple chain of faces connecting `start` to another triangle.
    /// When `faceTwin` is present, stays strictly on one side of the mirror so
    /// the returned chain and its mirror image are face- and edge-disjoint.
    static func shortestTriangleChain(
        from start: Int, faces: [[Int]], owner: [UInt64: Int], stride: Int,
        faceTwin: [Int]?, maxLen: Int
    ) -> [Int]? {
        let nF = faces.count
        var parent = [Int](repeating: -1, count: nF)
        var depth = [Int](repeating: -1, count: nF)
        parent[start] = start
        depth[start] = 0
        var queue = [start], head = 0
        while head < queue.count {
            let f = queue[head]
            head += 1
            let d = depth[f]
            if d + 1 >= maxLen { continue }
            let fv = faces[f], fc = fv.count
            for e in 0..<fc {
                let u = fv[e], v = fv[(e + 1) % fc]
                guard let g = owner[edgeCode(v, u, stride: stride)], parent[g] < 0 else { continue }
                if let ft = faceTwin {
                    let gt = ft[g]
                    if gt == g || g == ft[f] || parent[gt] >= 0 { continue }
                }
                if faces[g].count == 3 && g != start {
                    var path = [g, f]
                    while path.last! != start { path.append(parent[path.last!]) }
                    path.reverse()
                    return path
                }
                if faces[g].count == 4 {
                    parent[g] = f
                    depth[g] = d + 1
                    queue.append(g)
                }
            }
        }
        return nil
    }

    /// Eliminates leftover triangle pairs on a joint by splitting the interior
    /// non-ring edges along shortest dual paths of quads: each end triangle
    /// gains one midpoint vertex (becoming a quad), opposite-edge quads split
    /// into two quads, and turning quads split into three quads around a center
    /// vertex. Never modifies ring edges, and preserves mirror symmetry when
    /// the joint lies on the mirror plane.
    func quadifyRemaining(_ j: Int, _ joint: Joint) -> Joint {
        guard joint.triangles > 0 else { return joint }
        let corners = 4 * joint.rings.count
        var local = joint.rings.flatMap { $0.corners.map { $0 - p[j] } } + joint.extras.map { $0 - p[j] }
        let onPlaneMirror = mirror.flatMap { $0.map[j] == j ? $0 : nil }
        var vTwin = onPlaneMirror.flatMap { Self.pointMirror(local, mirror: $0) }
        var faces = joint.faces.map(Self.canonicalCycle).sorted(by: Self.lexLess)

        func reflectLocal(_ v: D3) -> D3 {
            onPlaneMirror.map { Self.mirrored(v, $0) } ?? v
        }
        func faceNormal(_ f: [Int]) -> D3 {
            var n = D3.zero
            for i in f.indices { n += Self.cross(local[f[i]], local[f[(i + 1) % f.count]]) }
            return Self.unit(n)
        }
        func clampedOutward(_ base: D3, normal: D3, push: Double) -> D3 {
            let n = normal != .zero ? normal : Self.unit(base)
            var pos = base + n * push
            let len = (pos * pos).sum().squareRoot()
            guard len > 1e-12 else { return base }
            let dir = pos / len
            let room = planeRoom(j, joint.rings, along: dir, margin: 0.96)
            let baseLen = (base * base).sum().squareRoot()
            if room < len {
                pos = room > 0.25 * baseLen ? dir * room : base
            }
            return pos
        }
        func appendVertex(_ pos: D3, selfMirrored: Bool = false) -> Int {
            var pos = pos
            if selfMirrored, let m = onPlaneMirror { pos = Self.snapDirToPlane(pos, m) }
            let id = local.count
            local.append(pos)
            vTwin?.append(id)
            return id
        }
        func appendMirrorPair(_ pos: D3) -> (Int, Int) {
            let a = local.count
            local.append(pos)
            let b = local.count
            local.append(reflectLocal(pos))
            vTwin?.append(b)
            vTwin?.append(a)
            return (a, b)
        }
        func sharedEdge(_ fA: [Int], _ fB: [Int]) -> (Int, Int)? {
            for i in fA.indices {
                let u = fA[i], v = fA[(i + 1) % fA.count]
                for k in fB.indices where fB[k] == v && fB[(k + 1) % fB.count] == u { return (u, v) }
            }
            return nil
        }

        /// Replaces `chain` with all quads using pre-allocated edge midpoints
        /// `mids` (length `chain.count - 1`) and optional quad centers
        /// `centers` (indexed by `chain` slot, `-1` when not needed).
        func emitSplit(_ chain: [Int], _ edges: [(Int, Int)], _ mids: [Int], _ centers: [Int]) -> [[Int]]? {
            var out: [[Int]] = []
            let k = edges.count
            // Start triangle
            let f0 = faces[chain[0]], (u0, v0) = edges[0]
            guard let w0 = f0.first(where: { $0 != u0 && $0 != v0 }) else { return nil }
            out.append([u0, mids[0], v0, w0])
            // Intermediate quads
            for i in 1..<k {
                let fq = faces[chain[i]], inA = edges[i - 1].1, inB = edges[i - 1].0
                let (outU, outV) = edges[i]
                guard let posA = fq.firstIndex(where: { $0 == inA }) else { return nil }
                let a = fq[posA], b = fq[(posA + 1) % 4], c = fq[(posA + 2) % 4], d = fq[(posA + 3) % 4]
                guard b == inB else { return nil }
                let mIn = mids[i - 1], mOut = mids[i]
                if outU == c && outV == d {
                    out.append([a, mIn, mOut, d])
                    out.append([mIn, b, c, mOut])
                } else if outU == b && outV == c {
                    let cc = centers[i]
                    out.append([mIn, b, mOut, cc])
                    out.append([a, mIn, cc, d])
                    out.append([cc, mOut, c, d])
                } else if outU == d && outV == a {
                    let cc = centers[i]
                    out.append([a, mIn, cc, mOut])
                    out.append([mIn, b, c, cc])
                    out.append([mOut, cc, c, d])
                } else {
                    return nil
                }
            }
            // End triangle
            let fk = faces[chain[k]], (uk, vk) = edges[k - 1]
            guard let wk = fk.first(where: { $0 != uk && $0 != vk }) else { return nil }
            out.append([vk, mids[k - 1], uk, wk])
            return out
        }

        func needsCenter(_ f: [Int], inEdge: (Int, Int), outEdge: (Int, Int)) -> Bool {
            guard let posA = f.firstIndex(of: inEdge.1) else { return false }
            let c = f[(posA + 2) % 4], d = f[(posA + 3) % 4]
            return !(outEdge.0 == c && outEdge.1 == d)
        }

        func midpointPos(_ fA: Int, _ fB: Int, _ u: Int, _ v: Int) -> D3 {
            let mid = (local[u] + local[v]) * 0.5
            let eLen = ((local[v] - local[u]) * (local[v] - local[u])).sum().squareRoot()
            let nAvg = Self.unit(faceNormal(faces[fA]) + faceNormal(faces[fB]))
            return clampedOutward(mid, normal: nAvg, push: 0.04 * eLen)
        }

        func centerPos(_ f: Int) -> D3 {
            let fv = faces[f]
            let mid = (local[fv[0]] + local[fv[1]] + local[fv[2]] + local[fv[3]]) * 0.25
            var eSum = 0.0
            for i in 0..<4 {
                let d = local[fv[(i + 1) % 4]] - local[fv[i]]
                eSum += (d * d).sum().squareRoot()
            }
            return clampedOutward(mid, normal: faceNormal(fv), push: 0.03 * (eSum * 0.25))
        }

        var progress = true
        while progress, faces.contains(where: { $0.count == 3 }) {
            progress = false
            let nV = local.count
            var owner: [UInt64: Int] = [:]
            owner.reserveCapacity(faces.count * 4)
            var faceIndex: [[Int]: Int] = [:]
            for (fi, f) in faces.enumerated() {
                faceIndex[f.sorted()] = fi
                for e in f.indices { owner[Self.edgeCode(f[e], f[(e + 1) % f.count], stride: nV)] = fi }
            }
            var faceTwin: [Int]?
            if let vt = vTwin {
                let mapped = faces.map { f in faceIndex[f.map { vt[$0] }.sorted()] ?? -1 }
                if mapped.allSatisfy({ $0 >= 0 }) { faceTwin = mapped }
            }

            let maxLen = faces.count + 1
            if let ft = faceTwin, let vt = vTwin {
                // 1. Pair an off-plane triangle with its mirror twin along a self-mirrored chain.
                var applied = false
                for t in faces.indices where faces[t].count == 3 && ft[t] > t {
                    guard let chain = Self.shortestMirrorPairChain(
                        from: t, faces: faces, owner: owner, stride: nV, faceTwin: ft, maxHalf: maxLen
                    ) else { continue }
                    let k = chain.count - 1
                    var edges: [(Int, Int)] = []
                    for i in 0..<k {
                        guard let e = sharedEdge(faces[chain[i]], faces[chain[i + 1]]) else { edges = []; break }
                        edges.append(e)
                    }
                    guard edges.count == k else { continue }
                    let savedN = local.count
                    var mids = [Int](repeating: -1, count: k)
                    for i in 0..<(k / 2) {
                        let (a, b) = appendMirrorPair(midpointPos(chain[i], chain[i + 1], edges[i].0, edges[i].1))
                        mids[i] = a; mids[k - 1 - i] = b
                    }
                    if k % 2 == 1 {
                        let mid = k / 2
                        mids[mid] = appendVertex(midpointPos(chain[mid], chain[mid + 1], edges[mid].0, edges[mid].1), selfMirrored: true)
                    }
                    var centers = [Int](repeating: -1, count: chain.count)
                    for i in 1..<((chain.count) / 2) where needsCenter(faces[chain[i]], inEdge: edges[i - 1], outEdge: edges[i]) {
                        let (a, b) = appendMirrorPair(centerPos(chain[i]))
                        centers[i] = a; centers[chain.count - 1 - i] = b
                    }
                    if chain.count % 2 == 1 {
                        let mid = chain.count / 2
                        if mid >= 1 && needsCenter(faces[chain[mid]], inEdge: edges[mid - 1], outEdge: edges[mid]) {
                            centers[mid] = appendVertex(centerPos(chain[mid]), selfMirrored: true)
                        }
                    }
                    guard let replacement = emitSplit(chain, edges, mids, centers) else {
                        local.removeSubrange(savedN...); vTwin?.removeSubrange(savedN...); continue
                    }
                    let removed = Set(chain)
                    faces = (faces.indices.filter { !removed.contains($0) }.map { faces[$0] } + replacement)
                        .map(Self.canonicalCycle).sorted(by: Self.lexLess)
                    applied = true; progress = true; break
                }
                if applied { continue }

                // 2. Pair two self-mirrored triangles along self-mirrored edges.
                for t in faces.indices where faces[t].count == 3 && ft[t] == t {
                    guard let chain = Self.shortestSelfMirroredChain(
                        from: t, faces: faces, owner: owner, stride: nV, vertexTwin: vt, faceTwin: ft, maxLen: maxLen
                    ) else { continue }
                    let k = chain.count - 1
                    var edges: [(Int, Int)] = []
                    for i in 0..<k {
                        guard let e = sharedEdge(faces[chain[i]], faces[chain[i + 1]]) else { edges = []; break }
                        edges.append(e)
                    }
                    guard edges.count == k else { continue }
                    let savedN = local.count
                    let mids = (0..<k).map { i in
                        appendVertex(midpointPos(chain[i], chain[i + 1], edges[i].0, edges[i].1), selfMirrored: true)
                    }
                    let centers = (0..<chain.count).map { i in
                        (i >= 1 && i < k && needsCenter(faces[chain[i]], inEdge: edges[i - 1], outEdge: edges[i]))
                            ? appendVertex(centerPos(chain[i]), selfMirrored: true) : -1
                    }
                    guard let replacement = emitSplit(chain, edges, mids, centers) else {
                        local.removeSubrange(savedN...); vTwin?.removeSubrange(savedN...); continue
                    }
                    let removed = Set(chain)
                    faces = (faces.indices.filter { !removed.contains($0) }.map { faces[$0] } + replacement)
                        .map(Self.canonicalCycle).sorted(by: Self.lexLess)
                    applied = true; progress = true; break
                }
                if applied { continue }

                // 3. Pair two off-plane triangles with a chain disjoint from its mirror image.
                for t in faces.indices where faces[t].count == 3 && ft[t] > t {
                    guard let chain = Self.shortestTriangleChain(
                        from: t, faces: faces, owner: owner, stride: nV, faceTwin: ft, maxLen: maxLen
                    ) else { continue }
                    let mChain = chain.map { ft[$0] }
                    let k = chain.count - 1
                    var edges: [(Int, Int)] = [], mEdges: [(Int, Int)] = []
                    for i in 0..<k {
                        guard let e = sharedEdge(faces[chain[i]], faces[chain[i + 1]]),
                              let me = sharedEdge(faces[mChain[i]], faces[mChain[i + 1]]) else { edges = []; break }
                        edges.append(e); mEdges.append(me)
                    }
                    guard edges.count == k else { continue }
                    let savedN = local.count
                    var mids: [Int] = [], mMids: [Int] = []
                    for i in 0..<k {
                        let (a, b) = appendMirrorPair(midpointPos(chain[i], chain[i + 1], edges[i].0, edges[i].1))
                        mids.append(a); mMids.append(b)
                    }
                    var centers = [Int](repeating: -1, count: chain.count)
                    var mCenters = [Int](repeating: -1, count: chain.count)
                    for i in 1..<k where needsCenter(faces[chain[i]], inEdge: edges[i - 1], outEdge: edges[i]) {
                        let (a, b) = appendMirrorPair(centerPos(chain[i]))
                        centers[i] = a; mCenters[i] = b
                    }
                    guard let rA = emitSplit(chain, edges, mids, centers),
                          let rB = emitSplit(mChain, mEdges, mMids, mCenters) else {
                        local.removeSubrange(savedN...); vTwin?.removeSubrange(savedN...); continue
                    }
                    var removed = Set(chain); removed.formUnion(mChain)
                    faces = (faces.indices.filter { !removed.contains($0) }.map { faces[$0] } + rA + rB)
                        .map(Self.canonicalCycle).sorted(by: Self.lexLess)
                    applied = true; progress = true; break
                }
                if !applied { break }
            } else {
                guard let t = faces.firstIndex(where: { $0.count == 3 }),
                      let chain = Self.shortestTriangleChain(
                        from: t, faces: faces, owner: owner, stride: nV, faceTwin: nil, maxLen: maxLen
                      ) else { break }
                let k = chain.count - 1
                var edges: [(Int, Int)] = []
                for i in 0..<k {
                    guard let e = sharedEdge(faces[chain[i]], faces[chain[i + 1]]) else { edges = []; break }
                    edges.append(e)
                }
                guard edges.count == k else { break }
                let savedN = local.count
                let mids = (0..<k).map { i in appendVertex(midpointPos(chain[i], chain[i + 1], edges[i].0, edges[i].1)) }
                let centers = (0..<chain.count).map { i in
                    (i >= 1 && i < k && needsCenter(faces[chain[i]], inEdge: edges[i - 1], outEdge: edges[i]))
                        ? appendVertex(centerPos(chain[i])) : -1
                }
                guard let replacement = emitSplit(chain, edges, mids, centers) else {
                    local.removeSubrange(savedN...); vTwin?.removeSubrange(savedN...); break
                }
                let removed = Set(chain)
                faces = (faces.indices.filter { !removed.contains($0) }.map { faces[$0] } + replacement)
                    .map(Self.canonicalCycle).sorted(by: Self.lexLess)
                progress = true
            }
        }

        let remaining = faces.filter { $0.count == 3 }.count
        guard remaining < joint.triangles else { return joint }
        var out = joint
        out.extras = local[corners...].map { p[j] + $0 }
        out.faces = faces
        out.triangles = remaining
        if remaining == 0 && joint.rings.count >= 4 {
            out.quality = Self.hubQuality(faces: faces, local: local)
        }
        return out
    }
}
