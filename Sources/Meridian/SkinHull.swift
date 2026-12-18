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
        var scale = 1e-12
        for v in q { scale = max(scale, (v * v).sum().squareRoot()) }
        let eps = 1e-9 * scale
        let tie = 1e-5 * scale

        // 1. Seed tetrahedron: pick 4 maximally spread non-coplanar vertices deterministically,
        //    breaking near-ties by vertex index so tiny rounding changes cannot flip the seed.
        var i0 = 0
        for i in 1..<n {
            let dx = q[i].x - q[i0].x
            if dx < -tie { i0 = i; continue }
            if abs(dx) <= tie {
                let dy = q[i].y - q[i0].y
                if dy < -tie { i0 = i; continue }
                if abs(dy) <= tie && q[i].z < q[i0].z - tie { i0 = i }
            }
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

            // Map directed edge -> alive triangle index for adjacency.
            var edgeTri: [Int: Int] = [:]
            edgeTri.reserveCapacity(tris.count * 3)
            for t in tris.indices where tris[t].alive {
                let tr = tris[t]
                edgeTri[tr.a * n + tr.b] = t
                edgeTri[tr.b * n + tr.c] = t
                edgeTri[tr.c * n + tr.a] = t
            }
            var visible = [Bool](repeating: false, count: tris.count)
            for t in tris.indices where tris[t].alive {
                let tr = tris[t]
                if t == seedT || SkinMesher.dot(tr.n, qp - q[tr.a]) > 1e-11 * scale { visible[t] = true }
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
                    let n0 = edgeTri[tr.b * n + tr.a].map { visible[$0] } ?? false
                    let n1 = edgeTri[tr.c * n + tr.b].map { visible[$0] } ?? false
                    let n2 = edgeTri[tr.a * n + tr.c].map { visible[$0] } ?? false
                    let pairs = [(n0, tr.b, tr.a), (n1, tr.c, tr.b), (n2, tr.a, tr.c)]
                    for (isVis, a, b) in pairs where isVis {
                        let raw = SkinMesher.cross(q[b] - q[a], qp - q[a])
                        let rl = (raw * raw).sum().squareRoot()
                        if rl <= 1e-10 * scale * scale || SkinMesher.dot(raw, center - q[a]) >= -1e-12 * scale * scale * scale {
                            visible[t] = true; changed = true; break
                        }
                    }
                }
            }
            // Collect horizon edges `(a, b)` of visible triangles whose twin is NOT visible.
            var horizon: [(Int, Int)] = []
            for t in tris.indices where visible[t] {
                tris[t].alive = false
                let tr = tris[t]
                for (a, b) in [(tr.a, tr.b), (tr.b, tr.c), (tr.c, tr.a)] {
                    if let nb = edgeTri[b * n + a], !visible[nb] { horizon.append((a, b)) }
                }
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
        var edgeOwner: [Int: Int] = [:]
        edgeOwner.reserveCapacity(m * 3)
        for (i, tr) in alive.enumerated() {
            edgeOwner[tr.a * n + tr.b] = i
            edgeOwner[tr.b * n + tr.c] = i
            edgeOwner[tr.c * n + tr.a] = i
        }
        var parent = Array(0..<m)
        func find(_ x: Int) -> Int {
            var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x
        }
        let coplanarCos = 1.0 - 1e-8
        for (i, tr) in alive.enumerated() {
            for (a, b) in [(tr.b, tr.a), (tr.c, tr.b), (tr.a, tr.c)] {
                guard let j = edgeOwner[a * n + b], j > i else { continue }
                if SkinMesher.dot(tr.n, alive[j].n) >= coplanarCos {
                    let ri = find(i), rj = find(j)
                    if ri != rj { parent[rj] = ri }
                }
            }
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
            for i in members {
                let tr = alive[i]
                for (a, b) in [(tr.a, tr.b), (tr.b, tr.c), (tr.c, tr.a)] {
                    if let nb = edgeOwner[b * n + a], gset.contains(nb) { continue }
                    nextMap[a] = b; vertSet.insert(a)
                }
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
        var sides: [Int: Int] = [:]
        for facet in facets { for c in facet.indices { sides[facet[c] * n + facet[(c + 1) % facet.count], default: 0] += 1 } }
        closed = true
        for facet in facets {
            for c in facet.indices {
                let a = facet[c], b = facet[(c + 1) % facet.count]
                if sides[a * n + b] != 1 || sides[b * n + a] != 1 { closed = false; return }
            }
        }
    }
}
