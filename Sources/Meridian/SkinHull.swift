import Foundation

// Deterministic incremental 3D convex hull used to form skin joint cages.

/// Incremental 3D convex hull with coplanar facet merging. Always produces a closed
/// manifold polygon mesh on non-degenerate 3D inputs, including coplanar symmetric rings.
struct SkinHull {
    var facets: [[Int]] = []
    var normals: [D3] = []
    var corner: [Bool]
    var closed = false

    private struct Tri {
        var a: Int, b: Int, c: Int
        var n: D3
        var alive = true
    }

    init(_ q: [D3]) {
        let n = q.count
        corner = [Bool](repeating: false, count: n)
        guard n >= 4 else { return }
        var centroid = D3.zero
        for v in q { centroid += v }
        centroid /= Double(n)
        var scale = 1e-12
        for v in q { scale = max(scale, ((v - centroid) * (v - centroid)).sum().squareRoot()) }
        let eps = 1e-9 * scale
        let tie = 1e-5 * scale

        // 1. Seed tetrahedron: pick 4 maximally spread non-coplanar vertices rotation-invariantly,
        //    breaking near-ties by vertex index so tiny rounding changes or turns cannot flip the seed.
        var i0 = 0, bestR = -1.0
        for i in 0..<n {
            let r = ((q[i] - centroid) * (q[i] - centroid)).sum().squareRoot()
            if r > bestR + tie { bestR = r; i0 = i }
        }
        var i1 = -1, bestD = -1.0
        for i in 0..<n where i != i0 {
            let d = ((q[i] - q[i0]) * (q[i] - q[i0])).sum().squareRoot()
            if d > bestD + tie { bestD = d; i1 = i }
        }
        guard i1 >= 0, bestD > eps else { return }
        let e01 = q[i1] - q[i0]
        var i2 = -1, bestA = -1.0
        let areaTie = tie * scale
        for i in 0..<n where i != i0 && i != i1 {
            let c = SkinMesher.cross(e01, q[i] - q[i0])
            let a = (c * c).sum().squareRoot()
            if a > bestA + areaTie { bestA = a; i2 = i }
        }
        guard i2 >= 0, bestA > eps * eps else { return }
        let baseN = SkinMesher.unit(SkinMesher.cross(e01, q[i2] - q[i0]))
        var i3 = -1, bestH = -1.0
        for i in 0..<n where i != i0 && i != i1 && i != i2 {
            let h = abs(SkinMesher.dot(baseN, q[i] - q[i0]))
            if h > bestH + tie { bestH = h; i3 = i }
        }
        guard i3 >= 0, bestH > eps else { return }

        let center = (q[i0] + q[i1] + q[i2] + q[i3]) * 0.25
        var tris: [Tri] = []
        tris.reserveCapacity(n * 3)
        @inline(__always) func makeTri(_ a: Int, _ b: Int, _ c: Int) -> Tri {
            let raw = SkinMesher.cross(q[b] - q[a], q[c] - q[a])
            let l = (raw * raw).sum().squareRoot()
            let norm = l > 0 ? raw / l : .zero
            if SkinMesher.dot(norm, center - q[a]) > 0 {
                return Tri(a: a, b: c, c: b, n: -norm)
            }
            return Tri(a: a, b: b, c: c, n: norm)
        }
        tris.append(makeTri(i0, i1, i2))
        tris.append(makeTri(i0, i1, i3))
        tris.append(makeTri(i1, i2, i3))
        tris.append(makeTri(i2, i0, i3))

        var used = [Bool](repeating: false, count: n)
        used[i0] = true; used[i1] = true; used[i2] = true; used[i3] = true
        var edgeTri = [Int](repeating: -1, count: n * n)
        var edgeStamp = [Int32](repeating: 0, count: n * n)
        var stamp: Int32 = 0
        var visible: [Bool] = []
        visible.reserveCapacity(n * 3)
        var horizon: [(Int, Int)] = []
        horizon.reserveCapacity(n)

        // 2. Repeatedly add the farthest strictly outside vertex.
        while true {
            var bestV = -1, bestDist = eps, seedT = -1
            for i in 0..<n where !used[i] {
                let qi = q[i]
                for t in tris.indices where tris[t].alive {
                    let d = SkinMesher.dot(tris[t].n, qi - q[tris[t].a])
                    if d > (bestV < 0 ? bestDist : bestDist + tie) {
                        bestDist = d; bestV = i; seedT = t
                    }
                }
            }
            guard bestV >= 0 else { break }
            used[bestV] = true
            let qp = q[bestV]

            // Map directed edge -> alive triangle index using a stamped flat table (zero per-step alloc).
            stamp += 1
            for t in tris.indices where tris[t].alive {
                let tr = tris[t]
                let e0 = tr.a * n + tr.b; edgeTri[e0] = t; edgeStamp[e0] = stamp
                let e1 = tr.b * n + tr.c; edgeTri[e1] = t; edgeStamp[e1] = stamp
                let e2 = tr.c * n + tr.a; edgeTri[e2] = t; edgeStamp[e2] = stamp
            }
            visible.removeAll(keepingCapacity: true)
            visible.append(contentsOf: repeatElement(false, count: tris.count))
            for t in tris.indices where tris[t].alive {
                let tr = tris[t]
                if t == seedT || SkinMesher.dot(tr.n, qp - q[tr.a]) > 1e-11 * scale { visible[t] = true }
            }
            @inline(__always) func isVisTwin(_ a: Int, _ b: Int) -> Bool {
                let key = a * n + b
                return edgeStamp[key] == stamp && visible[edgeTri[key]]
            }
            @inline(__always) func isDegenerateWith(_ a: Int, _ b: Int) -> Bool {
                let raw = SkinMesher.cross(q[b] - q[a], qp - q[a])
                let rl = (raw * raw).sum().squareRoot()
                return rl <= 1e-10 * scale * scale || SkinMesher.dot(raw, center - q[a]) >= -1e-12 * scale * scale * scale
            }
            // Keep every alive triangle with positive signed distance visible (exact for convex hull).
            // Absorb near-coplanar neighbor only if the new triangle on the horizon edge would be collinear/degenerate.
            var changed = true
            while changed {
                changed = false
                for t in tris.indices where tris[t].alive && !visible[t] {
                    let tr = tris[t]
                    let d = SkinMesher.dot(tr.n, qp - q[tr.a])
                    guard d > -1e-7 * scale else { continue }
                    if (isVisTwin(tr.b, tr.a) && isDegenerateWith(tr.b, tr.a))
                        || (isVisTwin(tr.c, tr.b) && isDegenerateWith(tr.c, tr.b))
                        || (isVisTwin(tr.a, tr.c) && isDegenerateWith(tr.a, tr.c)) {
                        visible[t] = true; changed = true
                    }
                }
            }
            // Collect horizon edges `(a, b)` of visible triangles whose twin is NOT visible.
            horizon.removeAll(keepingCapacity: true)
            for t in tris.indices where visible[t] {
                tris[t].alive = false
                let tr = tris[t]
                let k0 = tr.b * n + tr.a
                if edgeStamp[k0] == stamp && !visible[edgeTri[k0]] { horizon.append((tr.a, tr.b)) }
                let k1 = tr.c * n + tr.b
                if edgeStamp[k1] == stamp && !visible[edgeTri[k1]] { horizon.append((tr.b, tr.c)) }
                let k2 = tr.a * n + tr.c
                if edgeStamp[k2] == stamp && !visible[edgeTri[k2]] { horizon.append((tr.c, tr.a)) }
            }
            guard horizon.count >= 3 else { return }
            for (a, b) in horizon {
                tris.append(makeTri(a, b, bestV))
            }
        }

        // 3. Merge coplanar adjacent triangles into convex polygon facets.
        let alive = tris.filter(\.alive)
        let m = alive.count
        guard m >= 4 else { return }
        stamp += 1
        let ownerStamp = stamp
        for (i, tr) in alive.enumerated() {
            let e0 = tr.a * n + tr.b; edgeTri[e0] = i; edgeStamp[e0] = ownerStamp
            let e1 = tr.b * n + tr.c; edgeTri[e1] = i; edgeStamp[e1] = ownerStamp
            let e2 = tr.c * n + tr.a; edgeTri[e2] = i; edgeStamp[e2] = ownerStamp
        }
        var parent = Array(0..<m)
        func find(_ x: Int) -> Int {
            var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x
        }
        let coplanarCos = 1.0 - 1e-8
        @inline(__always) func mergeIfCoplanar(_ i: Int, _ ni: D3, _ a: Int, _ b: Int) {
            let key = a * n + b
            guard edgeStamp[key] == ownerStamp else { return }
            let j = edgeTri[key]
            guard j > i, SkinMesher.dot(ni, alive[j].n) >= coplanarCos else { return }
            let ri = find(i), rj = find(j)
            if ri != rj { parent[rj] = ri }
        }
        for (i, tr) in alive.enumerated() {
            mergeIfCoplanar(i, tr.n, tr.b, tr.a)
            mergeIfCoplanar(i, tr.n, tr.c, tr.b)
            mergeIfCoplanar(i, tr.n, tr.a, tr.c)
        }
        var groups: [Int: [Int]] = [:]
        for i in 0..<m { groups[find(i), default: []].append(i) }
        var strict = [Bool](repeating: true, count: n)
        for gid in groups.keys.sorted() {
            let members = groups[gid]!
            var nSum = D3.zero
            for i in members { nSum += alive[i].n }
            let outward = SkinMesher.unit(nSum)
            if members.count == 1 {
                let tr = alive[members[0]]
                facets.append([tr.a, tr.b, tr.c])
                normals.append(outward)
                continue
            }
            // Collect boundary directed edges of this coplanar group.
            let gset = Set(members)
            var nextMap: [Int: Int] = [:]
            var vertSet = Set<Int>()
            @inline(__always) func addBoundaryEdge(_ a: Int, _ b: Int) {
                let key = b * n + a
                if edgeStamp[key] == ownerStamp && gset.contains(edgeTri[key]) { return }
                nextMap[a] = b; vertSet.insert(a)
            }
            for i in members {
                let tr = alive[i]
                addBoundaryEdge(tr.a, tr.b)
                addBoundaryEdge(tr.b, tr.c)
                addBoundaryEdge(tr.c, tr.a)
            }
            guard let start = vertSet.min() else { return }
            var loop: [Int] = []
            var cur = start
            var steps = 0
            while true {
                loop.append(cur)
                guard let nxt = nextMap[cur] else { return }
                cur = nxt
                steps += 1
                if cur == start || steps > vertSet.count { break }
            }
            guard cur == start, loop.count == vertSet.count, loop.count >= 3 else { return }
            // Drop collinear vertices along polygon edges (they are not true corners).
            var cleaned: [Int] = []
            for k in loop.indices {
                let prev = loop[(k + loop.count - 1) % loop.count]
                let mid = loop[k]
                let nxt = loop[(k + 1) % loop.count]
                let e1 = SkinMesher.unit(q[mid] - q[prev])
                let e2 = SkinMesher.unit(q[nxt] - q[mid])
                if SkinMesher.dot(SkinMesher.cross(e1, e2), outward) <= 1e-8 {
                    strict[mid] = false
                } else {
                    cleaned.append(mid)
                }
            }
            guard cleaned.count >= 3 else { return }
            facets.append(cleaned)
            normals.append(outward)
        }
        // Canonicalize each facet to start at its smallest vertex index and sort lexicographically
        // so downstream pairing never depends on incremental insertion order or union-find roots.
        for i in facets.indices {
            let f = facets[i]
            var k0 = 0
            for k in 1..<f.count where f[k] < f[k0] { k0 = k }
            if k0 != 0 { facets[i] = Array(f[k0...] + f[..<k0]) }
        }
        let order = facets.indices.sorted { SkinMesher.lexLess(facets[$0], facets[$1]) }
        facets = order.map { facets[$0] }
        normals = order.map { normals[$0] }
        for facet in facets { for v in facet { corner[v] = strict[v] } }
        stamp += 1
        let sideStamp = stamp
        for facet in facets {
            let fc = facet.count
            for c in 0..<fc {
                let key = facet[c] * n + facet[(c + 1) % fc]
                if edgeStamp[key] == sideStamp {
                    edgeTri[key] += 1
                } else {
                    edgeStamp[key] = sideStamp
                    edgeTri[key] = 1
                }
            }
        }
        closed = true
        for facet in facets {
            let fc = facet.count
            for c in 0..<fc {
                let a = facet[c], b = facet[(c + 1) % fc]
                let k0 = a * n + b, k1 = b * n + a
                if edgeStamp[k0] != sideStamp || edgeTri[k0] != 1
                    || edgeStamp[k1] != sideStamp || edgeTri[k1] != 1 { closed = false; return }
            }
        }
    }
}
