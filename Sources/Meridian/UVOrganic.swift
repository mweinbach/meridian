import Foundation

/// Automatic organic seam placement and flattening for character and creature
/// polygon meshes. Cuts only along polygon edges (never splitting quads into
/// triangles), always preserves user-marked seams, and prefers concave creases
/// and less visible (back and underside) edges.
extension PolyMesh {
    /// Unwrap one user-seam-connected polygon chart using organic seam placement.
    /// Returns per-triangle UV coordinates indexed by `0..<(totalTriangles * 3)` in
    /// the same order as `chart`'s polygons in `triangleCorners()`, scaled to meters
    /// with downward `v` and islands separated horizontally so seam edges never weld.
    func unwrapOrganic(_ chart: [Int], triangles tc: [Int], relaxIterations: Int, totalArea: Double) throws -> (uvs: [D2], islands: Int) {
        let faceCount = chart.count
        var localFace = [Int](repeating: -1, count: self.faceCount)
        var faceNormal = [D3](repeating: .zero, count: faceCount)
        var faceCenter = [D3](repeating: .zero, count: faceCount)
        var fArea = [Double](repeating: 0, count: faceCount)
        var triStart = [Int](repeating: 0, count: faceCount + 1)
        var origTriangles: [Int] = []
        var chartArea = 0.0
        var low = D3(repeating: .infinity), high = -low

        for (i, f) in chart.enumerated() {
            localFace[f] = i
            var c = D3.zero
            let loop = face(f)
            for h in loop {
                let p = d3(corners[h])
                c += p
                low = pointwiseMin(low, p)
                high = pointwiseMax(high, p)
            }
            faceCenter[i] = c / Double(loop.count)
            let range = (faceStart[f] - 2 * f)..<(faceStart[f + 1] - 2 * (f + 1))
            var nSum = D3.zero, aSum = 0.0
            for t in range {
                origTriangles.append(t)
                let a = d3(corners[tc[3 * t]]), b = d3(corners[tc[3 * t + 1]]), d = d3(corners[tc[3 * t + 2]])
                let u = b - a, v = d - a
                let cross = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
                nSum += cross
                aSum += (cross * cross).sum().squareRoot() * 0.5
            }
            let nLen = (nSum * nSum).sum().squareRoot()
            faceNormal[i] = nLen > 0 ? nSum / nLen : D3(0, 1, 0)
            fArea[i] = aSum
            chartArea += aSum
            triStart[i + 1] = origTriangles.count
        }
        let refArea = max(totalArea, chartArea, 1e-18)
        let diag = max(((high - low) * (high - low)).sum().squareRoot(), 1e-9)
        let midX = (low.x + high.x) * 0.5

        // Build chart-local triangle mesh (preserving vertex identity across uncut edges).
        var (basePatch, _) = patch(chart, triangles: tc) { h, _ in !seams[edges[h]] }
        let flatMesh = Mesh(
            vertices: basePatch.members.map { Vertex(position: positions[corners[$0[0]]], normal: V3(0, 1, 0), uv: .zero) },
            indices: basePatch.triangles.map { UInt32($0) }
        )
        basePatch.members.removeAll()
        var baseSurface = try MeshUnwrapSurface(flatMesh)

        // Map polygon edges to their flat-surface triangle slots and precompute seam costs.
        var polyEdgeSlot = [[Int]](repeating: [], count: edgeCount)
        for i in 0..<faceCount {
            let range = triStart[i]..<triStart[i + 1]
            for ft in range {
                let ot = origTriangles[ft]
                let hc = (tc[3 * ot], tc[3 * ot + 1], tc[3 * ot + 2])
                let pairs = [(hc.0, hc.1, 0), (hc.1, hc.2, 1), (hc.2, hc.0, 2)]
                for (ha, hb, k) in pairs where next(ha) == hb {
                    polyEdgeSlot[edges[ha]].append(3 * ft + k)
                }
            }
        }
        for e in 0..<edgeCount where seams[e] {
            for slot in polyEdgeSlot[e] { baseSurface.cut(slot: slot) }
        }

        // Dual and seam-cost tables indexed by global polygon edge index `e`.
        var edgeCost = [Double](repeating: 0, count: edgeCount)
        var dualWeight = [Double](repeating: 1, count: edgeCount)
        var userOrBorder = [Bool](repeating: true, count: edgeCount)
        var dualAdj = [[(neighbor: Int, edge: Int)]](repeating: [], count: faceCount)
        var edgeSeen = [Bool](repeating: false, count: edgeCount)

        for i in 0..<faceCount {
            let f = chart[i]
            for h in face(f) {
                let e = edges[h]
                if edgeSeen[e] { continue }
                edgeSeen[e] = true
                let t = twins[h]
                let (va, vb) = edgeVertices(e)
                let pa = d3(va), pb = d3(vb)
                let len = max(((pb - pa) * (pb - pa)).sum().squareRoot(), 1e-12)
                guard t >= 0, localFace[cornerFaces[t]] >= 0, !seams[e] else {
                    edgeCost[e] = len
                    continue
                }
                let j = localFace[cornerFaces[t]]
                guard j != i else { edgeCost[e] = len; continue }
                userOrBorder[e] = false
                let nA = faceNormal[i], nB = faceNormal[j]
                let dotN = min(1.0, max(-1.0, (nA * nB).sum()))
                let angle = acos(dotN)
                let concave = ((faceCenter[j] - faceCenter[i]) * nA).sum() > 0
                let bend: Double
                if concave {
                    bend = max(0.12, 1.0 - 0.85 * min(1.0, angle / (0.65 * .pi)))
                } else if angle > 0.75 {
                    bend = 0.52
                } else {
                    bend = 1.0
                }
                var nAvg = nA + nB
                let nAvgLen = (nAvg * nAvg).sum().squareRoot()
                nAvg = nAvgLen > 1e-9 ? nAvg / nAvgLen : D3(0, 0, -1)
                // Characters typically face +Z with +Y up; prefer seams on back and underside.
                let vis = 0.50 + 0.65 * max(0.0, nAvg.z) + 0.25 * max(0.0, nAvg.y)
                let emid = (pa + pb) * 0.5
                let sym = abs(emid.x - midX) < 0.015 * diag && (nAvg.z < -0.15 || nAvg.y < -0.15) ? 0.75 : 1.0
                let factor = bend * vis * sym
                edgeCost[e] = len * factor
                let step = max(((faceCenter[j] - faceCenter[i]) * (faceCenter[j] - faceCenter[i])).sum().squareRoot(), 1e-12)
                // Slow geodesic growth across low-cost (concave/hidden) edges so cuts land there.
                dualWeight[e] = step / max(0.08, factor * factor)
                dualAdj[i].append((j, e))
                dualAdj[j].append((i, e))
            }
        }
        // Sort dual adjacency deterministically.
        for i in 0..<faceCount { dualAdj[i].sort { $0.neighbor < $1.neighbor } }

        // Global cut flags for permanent boundaries between separated islands (and user seams).
        var permCut = userOrBorder

        // Topology helper for a subset of local face indices under `isCut`.
        struct LocalTopology {
            var localOfFace: [Int: Int]
            var vertexCount: Int
            var cornerVertex: [Int: Int]
            var edgeCount: Int
            var loops: [[Int]]
            var loopOfVertex: [Int]
            var isPinched: Bool
            var chi: Int
            /// Primal adjacency of local vertices over uncut interior polygon edges.
            var adj: [[(to: Int, polyEdge: Int, cost: Double)]]
            /// All unique uncut interior edges in this piece: (u, v, polyEdge, fA, fB, cost).
            var interiorEdges: [(u: Int, v: Int, polyEdge: Int, fA: Int, fB: Int, cost: Double)]
        }

        var inPiece = [Bool](repeating: false, count: faceCount)
        func analyze(_ piece: [Int], cut: [Bool]) -> LocalTopology {
            for i in piece { inPiece[i] = true }
            defer { for i in piece { inPiece[i] = false } }

            // Collect all polygon corners in deterministic order.
            var pieceCorners: [Int] = []
            var cornerIndex: [Int: Int] = [:]
            for i in piece {
                for h in face(chart[i]) {
                    cornerIndex[h] = pieceCorners.count
                    pieceCorners.append(h)
                }
            }
            var uf = MeshRepairSets(count: pieceCorners.count)
            for i in piece {
                for h in face(chart[i]) {
                    let e = edges[h], t = twins[h]
                    guard !cut[e], t >= 0 else { continue }
                    let j = localFace[cornerFaces[t]]
                    guard j >= 0, inPiece[j] else { continue }
                    uf.union(cornerIndex[h]!, cornerIndex[next(t)]!)
                    uf.union(cornerIndex[next(h)]!, cornerIndex[t]!)
                }
            }
            var vOfRoot = [Int](repeating: -1, count: pieceCorners.count)
            var vCount = 0
            var cornerVertex: [Int: Int] = [:]
            cornerVertex.reserveCapacity(pieceCorners.count)
            for (ci, h) in pieceCorners.enumerated() {
                let r = uf.find(ci)
                if vOfRoot[r] < 0 { vOfRoot[r] = vCount; vCount += 1 }
                cornerVertex[h] = vOfRoot[r]
            }

            var outB = [Int](repeating: -1, count: vCount)
            var outBCount = [Int](repeating: 0, count: vCount)
            var isPinched = false
            var seenLocalEdge = Set<UInt64>()
            var adj = [[(to: Int, polyEdge: Int, cost: Double)]](repeating: [], count: vCount)
            var interiorEdges: [(u: Int, v: Int, polyEdge: Int, fA: Int, fB: Int, cost: Double)] = []
            var boundaryHalfEdges: [(Int, Int)] = []

            for i in piece {
                for h in face(chart[i]) {
                    let u = cornerVertex[h]!, v = cornerVertex[next(h)]!
                    let key = UInt64(min(u, v)) << 32 | UInt64(max(u, v))
                    let e = edges[h], t = twins[h]
                    let j = t >= 0 ? localFace[cornerFaces[t]] : -1
                    let isInterior = !cut[e] && j >= 0 && inPiece[j]
                    if !isInterior {
                        boundaryHalfEdges.append((u, v))
                        outBCount[u] += 1
                        if outBCount[u] > 1 { isPinched = true } else { outB[u] = v }
                    }
                    if seenLocalEdge.insert(key).inserted, isInterior {
                        let cost = edgeCost[e]
                        adj[u].append((v, e, cost))
                        adj[v].append((u, e, cost))
                        interiorEdges.append((u, v, e, i, j, cost))
                    }
                }
            }
            for u in 0..<vCount { adj[u].sort { $0.to != $1.to ? $0.to < $1.to : $0.polyEdge < $1.polyEdge } }

            // Trace boundary loops deterministically (if pinched, count connected components of boundary edges).
            var loops: [[Int]] = []
            var loopOfVertex = [Int](repeating: -1, count: vCount)
            if !isPinched {
                for start in 0..<vCount where outB[start] >= 0 && loopOfVertex[start] < 0 {
                    var loop: [Int] = []
                    var cur = start
                    while cur >= 0 && loopOfVertex[cur] < 0 {
                        loopOfVertex[cur] = loops.count
                        loop.append(cur)
                        cur = outB[cur]
                    }
                    loops.append(loop)
                }
            } else if !boundaryHalfEdges.isEmpty {
                var bAdj = [[Int]](repeating: [], count: vCount)
                for (u, v) in boundaryHalfEdges { bAdj[u].append(v); bAdj[v].append(u) }
                for start in 0..<vCount where !bAdj[start].isEmpty && loopOfVertex[start] < 0 {
                    var comp: [Int] = []
                    var stack = [start]
                    loopOfVertex[start] = loops.count
                    while let x = stack.popLast() {
                        comp.append(x)
                        for y in bAdj[x].sorted() where loopOfVertex[y] < 0 {
                            loopOfVertex[y] = loops.count
                            stack.append(y)
                        }
                    }
                    loops.append(comp)
                }
            }

            var localOfFace: [Int: Int] = [:]
            localOfFace.reserveCapacity(piece.count)
            for (li, f) in piece.enumerated() { localOfFace[f] = li }
            let chi = vCount - seenLocalEdge.count + piece.count
            return LocalTopology(
                localOfFace: localOfFace, vertexCount: vCount, cornerVertex: cornerVertex,
                edgeCount: seenLocalEdge.count, loops: loops, loopOfVertex: loopOfVertex,
                isPinched: isPinched, chi: chi, adj: adj, interiorEdges: interiorEdges
            )
        }

        /// Connected components of `piece` under `!cut`, each sorted ascending.
        func components(of piece: [Int], cut: [Bool]) -> [[Int]] {
            for i in piece { inPiece[i] = true }
            defer { for i in piece { inPiece[i] = false } }
            var visited: [Int: Bool] = [:]
            visited.reserveCapacity(piece.count)
            var result: [[Int]] = []
            for seed in piece where visited[seed] != true {
                var comp: [Int] = []
                var stack = [seed]
                visited[seed] = true
                while let x = stack.popLast() {
                    comp.append(x)
                    for nb in dualAdj[x] where !cut[nb.edge] && inPiece[nb.neighbor] && visited[nb.neighbor] != true {
                        visited[nb.neighbor] = true
                        stack.append(nb.neighbor)
                    }
                }
                comp.sort()
                result.append(comp)
            }
            result.sort { $0[0] < $1[0] }
            return result
        }

        /// Shortest primal path between two vertex sets using `edgeCost`.
        /// If `avoidOtherBoundary` is true, vertices with `loopOfVertex >= 0` outside sources/targets are skipped.
        func shortestPrimalPath(
            topo: LocalTopology,
            sources: [Int],
            isTarget: (Int) -> Bool,
            avoidBoundary: Bool
        ) -> [Int]? {
            let n = topo.vertexCount
            var dist = [Double](repeating: .infinity, count: n)
            var parentV = [Int](repeating: -1, count: n)
            var parentE = [Int](repeating: -1, count: n)
            var isSource = [Bool](repeating: false, count: n)
            var heap = MeshUnwrapHeap()
            for s in sources {
                dist[s] = 0
                isSource[s] = true
                heap.push(0, Int32(s), 0)
            }
            while let entry = heap.pop() {
                let u = Int(entry.face)
                guard entry.cost == dist[u] else { continue }
                if !isSource[u], isTarget(u) {
                    var path: [Int] = []
                    var cur = u
                    while parentE[cur] >= 0 {
                        path.append(parentE[cur])
                        cur = parentV[cur]
                    }
                    return path
                }
                for step in topo.adj[u] {
                    let v = step.to
                    if avoidBoundary, !isTarget(v), !isSource[v], topo.loopOfVertex[v] >= 0 { continue }
                    let nd = entry.cost + step.cost
                    if nd < dist[v] {
                        dist[v] = nd
                        parentV[v] = u
                        parentE[v] = step.polyEdge
                        heap.push(nd, Int32(v), 0)
                    }
                }
            }
            return nil
        }

        /// Tree-cotree cut to reduce genus by 1 on a connected surface with boundary.
        /// Keeps a dual spanning tree `T*` intact so the piece stays connected.
        func cutHandle(piece: [Int], topo: LocalTopology) -> [Int]? {
            let nV = topo.vertexCount, nF = piece.count
            guard nV > 0, nF > 1, let root = topo.loops.first?.first else { return nil }
            // Primal spanning tree T preferring highest-cost edges? Actually we want a cheap cut,
            // so build T as a shortest-path tree from all boundary vertices using `edgeCost`,
            // ensuring paths in T to the boundary are short and cheap.
            var parentV = [Int](repeating: -1, count: nV)
            var parentE = [Int](repeating: -1, count: nV)
            var dist = [Double](repeating: .infinity, count: nV)
            var heap = MeshUnwrapHeap()
            var hasBoundary = false
            for v in 0..<nV where topo.loopOfVertex[v] >= 0 {
                dist[v] = 0
                heap.push(0, Int32(v), 0)
                hasBoundary = true
            }
            if !hasBoundary {
                dist[root] = 0
                heap.push(0, Int32(root), 0)
            }
            while let entry = heap.pop() {
                let u = Int(entry.face)
                guard entry.cost == dist[u] else { continue }
                for step in topo.adj[u] {
                    let nd = entry.cost + step.cost
                    if nd < dist[step.to] {
                        dist[step.to] = nd
                        parentV[step.to] = u
                        parentE[step.to] = step.polyEdge
                        heap.push(nd, Int32(step.to), 0)
                    }
                }
            }
            var inT = Set<Int>()
            for v in 0..<nV where parentE[v] >= 0 { inT.insert(parentE[v]) }

            // Dual spanning tree T* over interior edges NOT in T, preferring high-cost edges so cheap ones stay leftover.
            let candidates = topo.interiorEdges.indices
                .filter { !inT.contains(topo.interiorEdges[$0].polyEdge) }
                .sorted {
                    let a = topo.interiorEdges[$0], b = topo.interiorEdges[$1]
                    return a.cost != b.cost ? a.cost > b.cost : a.polyEdge < b.polyEdge
                }
            var dualUF = MeshRepairSets(count: nF)
            var inDualT = Set<Int>()
            for idx in candidates {
                let e = topo.interiorEdges[idx]
                let a = topo.localOfFace[e.fA]!, b = topo.localOfFace[e.fB]!
                if dualUF.find(a) != dualUF.find(b) {
                    dualUF.union(a, b)
                    inDualT.insert(e.polyEdge)
                }
            }
            // Pick the leftover edge whose cycle + stems to boundary has the lowest total cost.
            var bestEdge: (u: Int, v: Int, polyEdge: Int, fA: Int, fB: Int, cost: Double)?
            var bestScore = Double.infinity
            for e in topo.interiorEdges where !inT.contains(e.polyEdge) && !inDualT.contains(e.polyEdge) {
                guard dist[e.u].isFinite, dist[e.v].isFinite else { continue }
                let score = e.cost + dist[e.u] + dist[e.v]
                if score < bestScore { bestScore = score; bestEdge = e }
            }
            guard let chosen = bestEdge else { return nil }
            var cutList: [Int] = [chosen.polyEdge]
            var seen = Set<Int>([chosen.polyEdge])
            for start in [chosen.u, chosen.v] {
                var cur = start
                while parentE[cur] >= 0 {
                    if seen.insert(parentE[cur]).inserted { cutList.append(parentE[cur]) }
                    cur = parentV[cur]
                }
            }
            return cutList
        }

        /// Check whether `side == target` inside `piece` forms one connected component under `!cut`.
        func isConnected(_ piece: [Int], localOf: [Int], side: [Int8], target: Int8, cut: [Bool], total: Int) -> Bool {
            guard total > 0 else { return false }
            guard let start = piece.first(where: { side[localOf[$0]] == target }) else { return false }
            var seen = [Bool](repeating: false, count: piece.count)
            var stack = [start]
            seen[localOf[start]] = true
            var count = 0
            while let x = stack.popLast() {
                count += 1
                for nb in dualAdj[x] where !cut[nb.edge] {
                    let lj = localOf[nb.neighbor]
                    guard lj >= 0, side[lj] == target, !seen[lj] else { continue }
                    seen[lj] = true
                    stack.append(nb.neighbor)
                }
            }
            return count == total
        }

        /// Split a connected polygon piece into two balanced, connected pieces preferring low-cost seams.
        func splitPiece(_ piece: [Int], cut: [Bool], hintFace: Int?) -> ([Int], [Int]) {
            let n = piece.count
            if n <= 2 { return ([piece[0]], Array(piece.dropFirst())) }
            var localOf = [Int](repeating: -1, count: faceCount)
            var pArea = 0.0
            for (li, f) in piece.enumerated() { localOf[f] = li; pArea += fArea[f] }

            // Multi-source dual Dijkstra returning order of settled local indices and final face.
            func dijkstra(sources: [Int]) -> (order: [Int], dist: [Double], owner: [Int32]) {
                var dist = [Double](repeating: .infinity, count: n)
                var owner = [Int32](repeating: -1, count: n)
                var heap = MeshUnwrapHeap()
                for (oi, s) in sources.enumerated() {
                    let ls = localOf[s]
                    dist[ls] = 0
                    heap.push(0, Int32(s), Int32(oi))
                }
                var order: [Int] = []
                order.reserveCapacity(n)
                while let entry = heap.pop() {
                    let f = Int(entry.face), li = localOf[f]
                    guard owner[li] < 0 else { continue }
                    owner[li] = entry.owner
                    order.append(li)
                    for nb in dualAdj[f] where !cut[nb.edge] {
                        let lj = localOf[nb.neighbor]
                        guard lj >= 0, owner[lj] < 0 else { continue }
                        let nd = entry.cost + dualWeight[nb.edge]
                        if nd < dist[lj] {
                            dist[lj] = nd
                            heap.push(nd, Int32(nb.neighbor), entry.owner)
                        }
                    }
                }
                return (order, dist, owner)
            }

            // Pick up to 6 extremal protrusion seeds via farthest-point sampling.
            let firstFar = piece[dijkstra(sources: [piece[0]]).order.last!]
            var seeds = [firstFar]
            let wantSeeds = min(6, max(2, n / 40 + 2))
            while seeds.count < wantSeeds {
                let res = dijkstra(sources: seeds)
                let next = piece[res.order.last!]
                if seeds.contains(next) { break }
                seeds.append(next)
            }
            if let hint = hintFace, localOf[hint] >= 0, !seeds.contains(hint) { seeds.append(hint) }

            let minFaces = max(1, min(8, n / 4))
            let minArea = min(0.015 * refArea, 0.2 * pArea)
            struct Candidate { var seed: Int; var k: Int; var score: Double }
            var candidates: [Candidate] = []
            var side = [Int8](repeating: 0, count: n)

            for seed in seeds {
                let order = dijkstra(sources: [seed]).order
                guard order.count == n else { continue }
                for i in 0..<n { side[i] = 1 }
                var inA = 0.0, cutC = 0.0
                var prevScore = Double.infinity
                var prevK = -1
                var bestForSeed: Candidate?
                for (k, li) in order.enumerated() {
                    let f = piece[li]
                    side[li] = 0
                    inA += fArea[f]
                    for nb in dualAdj[f] where !cut[nb.edge] {
                        let lj = localOf[nb.neighbor]
                        guard lj >= 0 else { continue }
                        if side[lj] == 1 { cutC += edgeCost[nb.edge] } else { cutC -= edgeCost[nb.edge] }
                    }
                    let countA = k + 1, countB = n - countA
                    let outA = pArea - inA
                    if countA >= minFaces, countB >= minFaces, min(inA, outA) >= minArea {
                        let denom = pow(max(1e-18, min(inA, outA)), 0.45)
                        let score = max(0, cutC) / denom
                        if bestForSeed == nil || score < bestForSeed!.score { bestForSeed = Candidate(seed: seed, k: k, score: score) }
                        if score < prevScore { prevScore = score; prevK = k }
                        else if prevK >= 0 && score > prevScore * 1.08 {
                            candidates.append(Candidate(seed: seed, k: prevK, score: prevScore))
                            prevK = -1
                            prevScore = Double.infinity
                        }
                    }
                }
                if let b = bestForSeed { candidates.append(b) }
            }

            candidates.sort { $0.score != $1.score ? $0.score < $1.score : ($0.seed != $1.seed ? $0.seed < $1.seed : $0.k < $1.k) }
            var chosenSide: [Int8]?
            var countA = 0
            // Check top 24 candidates for complement connectivity (prefix A is always connected).
            var lastSeed = -1, lastOrder: [Int] = []
            for cand in candidates.prefix(24) {
                if cand.seed != lastSeed {
                    lastOrder = dijkstra(sources: [cand.seed]).order
                    lastSeed = cand.seed
                }
                for i in 0..<n { side[i] = 1 }
                for t in 0...cand.k { side[lastOrder[t]] = 0 }
                let ca = cand.k + 1, cb = n - ca
                if isConnected(piece, localOf: localOf, side: side, target: 1, cut: cut, total: cb) {
                    chosenSide = side
                    countA = ca
                    break
                }
            }

            if chosenSide == nil {
                // Fallback: 2-seed Voronoi split from the farthest pair.
                let s0 = seeds[0], s1 = seeds.count > 1 ? seeds[1] : piece[n / 2]
                let owner = dijkstra(sources: [s0, s1]).owner
                var fallback = [Int8](repeating: 1, count: n)
                countA = 0
                for i in 0..<n where owner[i] == 0 { fallback[i] = 0; countA += 1 }
                if countA == 0 || countA == n {
                    fallback = [Int8](repeating: 1, count: n)
                    fallback[0] = 0
                    countA = 1
                }
                chosenSide = fallback
            }

            // Smooth the seam border to remove 1-polygon stair-steps that increase cut cost.
            var labels = chosenSide!
            for _ in 0..<4 {
                var moved = false
                for (li, f) in piece.enumerated() {
                    let cur = labels[li], other: Int8 = cur == 0 ? 1 : 0
                    var sameCost = 0.0, otherCost = 0.0, otherCount = 0
                    for nb in dualAdj[f] where !cut[nb.edge] {
                        let lj = localOf[nb.neighbor]
                        guard lj >= 0 else { continue }
                        if labels[lj] == cur { sameCost += edgeCost[nb.edge] }
                        else { otherCost += edgeCost[nb.edge]; otherCount += 1 }
                    }
                    guard otherCount > 0, sameCost + 1e-12 < otherCost else { continue }
                    let newCurCount = (cur == 0 ? countA : n - countA) - 1
                    guard newCurCount >= 1 else { continue }
                    labels[li] = other
                    if isConnected(piece, localOf: localOf, side: labels, target: cur, cut: cut, total: newCurCount) {
                        countA += (other == 0 ? 1 : -1)
                        moved = true
                    } else {
                        labels[li] = cur
                    }
                }
                if !moved { break }
            }

            var a: [Int] = [], b: [Int] = []
            for (li, f) in piece.enumerated() {
                if labels[li] == 0 { a.append(f) } else { b.append(f) }
            }
            if a.isEmpty || b.isEmpty { return ([piece[0]], Array(piece.dropFirst())) }
            return (a, b)
        }

        /// Build a Tutte (convex-circle boundary, uniform Laplacian) embedding for a simple-boundary disc.
        func tutte(_ c: inout MeshUnwrapChart, on surface: MeshUnwrapSurface) -> Bool {
            let vCount = c.points.count
            guard !c.boundary.isEmpty else { return false }
            var outB = [Int](repeating: -1, count: vCount)
            var start = vCount
            for edge in c.boundary {
                let a = Int(edge.x), b = Int(edge.y)
                guard outB[a] < 0 else { return false }
                outB[a] = b
                if a < start { start = a }
            }
            var loop: [Int] = []
            loop.reserveCapacity(c.boundary.count)
            var seen = [Bool](repeating: false, count: vCount)
            var cur = start
            while cur >= 0 && !seen[cur] {
                seen[cur] = true
                loop.append(cur)
                cur = outB[cur]
            }
            guard loop.count == c.boundary.count, loop.count >= 3 else { return false }
            var perimeter = 0.0
            var lengths: [Double] = []
            lengths.reserveCapacity(loop.count)
            for i in 0..<loop.count {
                let a = surface.position[Int(c.points[loop[i]])]
                let b = surface.position[Int(c.points[loop[(i + 1) % loop.count]])]
                let len = max(((b - a) * (b - a)).sum().squareRoot(), 1e-12)
                lengths.append(len)
                perimeter += len
            }
            var uv = [D2](repeating: .zero, count: vCount)
            var system = MeshUnwrapSystem(count: vCount, triangles: c.corners)
            var acc = 0.0
            for (i, v) in loop.enumerated() {
                let theta = 2.0 * .pi * acc / perimeter
                uv[v] = D2(cos(theta), sin(theta))
                system.pinned[v] = true
                acc += lengths[i]
            }
            let identity = SIMD4<Double>(1, 0, 0, 1)
            for t in stride(from: 0, to: c.corners.count, by: 3) {
                for k in 0..<3 {
                    let a = c.corners[t + k], b = c.corners[t + (k + 1) % 3]
                    system.add(a, a, identity)
                    system.add(b, b, identity)
                    system.add(a, b, -identity)
                    system.add(b, a, -identity)
                }
            }
            system.solve(&uv, tolerance: 1e-10, maximumIterations: min(4000, 4 * vCount + 200))
            c.uv = uv
            return surface.settle(&c)
        }

        /// Symmetric Dirichlet relaxation in small batches, keeping only states that pass `settle` (no flips or border crossings).
        func relaxSD(_ c: inout MeshUnwrapChart, on surface: MeshUnwrapSurface, total: Int, batch: Int, earlyStopTarget: Double) -> Double {
            var bestUV = c.uv
            var bestStretch = surface.stretch(c)
            guard total > 0, c.faces.count > 1 else { return bestStretch }
            var patch = UVPatch()
            patch.members = (0..<c.points.count).map { [$0] }
            patch.triangles = c.corners
            patch.fixed = [Bool](repeating: false, count: c.points.count)
            patch.rest.reserveCapacity(c.faces.count)
            patch.area.reserveCapacity(c.faces.count)
            for ft in c.faces {
                patch.rest.append(surface.reference(ft))
                patch.area.append(surface.area[Int(ft)])
            }
            var done = 0
            while done < total {
                let step = min(batch, total - done)
                var trialUV = bestUV
                relaxSymmetric(patch, &trialUV, sign: 1, scale: 1, iterations: step)
                var trial = c
                trial.uv = trialUV
                guard surface.settle(&trial) else { break }
                let s = surface.stretch(trial)
                let gain = bestStretch - s
                if s < bestStretch {
                    bestStretch = s
                    bestUV = trial.uv
                }
                done += step
                if bestStretch <= earlyStopTarget { break }
                if gain < 0.002 * bestStretch && (bestStretch > 1.8 * earlyStopTarget || gain < 0.0005) { break }
            }
            c.uv = bestUV
            _ = surface.settle(&c)
            return bestStretch
        }

        /// Try to flatten a disc chart (LSCM first, then Tutte + symmetric Dirichlet if needed).
        func flattenPiece(_ piece: [Int], cut: [Bool], limit: Double) -> (surface: MeshUnwrapSurface, chart: MeshUnwrapChart, stretch: Double)? {
            var sub = baseSurface
            var triFaces: [Int32] = []
            for i in piece {
                for ft in triStart[i]..<triStart[i + 1] { triFaces.append(Int32(ft)) }
                for h in face(chart[i]) {
                    let e = edges[h]
                    if cut[e] { for slot in polyEdgeSlot[e] { sub.cut(slot: slot) } }
                }
            }
            triFaces.sort()
            var lscm = sub.chart(triFaces)
            if triFaces.count == 1 {
                let z = sub.reference(triFaces[0])
                lscm.uv = [z.0, z.1, z.2]
                return (sub, lscm, 1.0)
            }
            var bestChart: MeshUnwrapChart?
            var bestStretch = Double.infinity
            let isLarge = triFaces.count > 1200
            let sdBudget = max(relaxIterations, isLarge ? 8 : 16)

            if sub.flatten(&lscm) {
                sub.relax(&lscm, iterations: isLarge ? 6 : 10)
                let s = relaxSD(&lscm, on: sub, total: sdBudget, batch: 6, earlyStopTarget: limit)
                bestChart = lscm
                bestStretch = s
                if s <= limit { return (sub, lscm, s) }
            }
            if triFaces.count <= 2500 {
                var tChart = sub.chart(triFaces)
                if tutte(&tChart, on: sub) {
                    sub.relax(&tChart, iterations: isLarge ? 6 : 12)
                    let tBudget = max(relaxIterations, isLarge ? 12 : 24)
                    let s = relaxSD(&tChart, on: sub, total: tBudget, batch: 8, earlyStopTarget: limit)
                    if s < bestStretch {
                        bestChart = tChart
                        bestStretch = s
                    }
                }
            }
            guard let chosen = bestChart else { return nil }
            return (sub, chosen, bestStretch)
        }

        /// Pick the polygon face inside `piece` with the worst triangle stretch, for relief slits / splits.
        func worstFace(in piece: [Int], surface: MeshUnwrapSurface, uvChart: MeshUnwrapChart) -> Int? {
            var triToLocal: [Int32: Int] = [:]
            for i in piece { for ft in triStart[i]..<triStart[i + 1] { triToLocal[Int32(ft)] = i } }
            var bestF: Int?, bestVal = 0.0
            for (ti, ft) in uvChart.faces.enumerated() {
                let s = surface.singular(
                    surface.reference(ft),
                    (uvChart.uv[Int(uvChart.corners[3 * ti])],
                     uvChart.uv[Int(uvChart.corners[3 * ti + 1])],
                     uvChart.uv[Int(uvChart.corners[3 * ti + 2])])
                )
                let st = min(1e4, (1 / max(1e-18, s.x * s.x) + 1 / max(1e-18, s.y * s.y)) * 0.5)
                if let f = triToLocal[ft], st > bestVal || (st == bestVal && f < (bestF ?? Int.max)) {
                    bestVal = st
                    bestF = f
                }
            }
            return bestF
        }

        /// Pick the interior local vertex farthest from the boundary (or touching `hintFace` if given).
        func slitTarget(topo: LocalTopology, hintFace: Int?) -> Int? {
            if let f = hintFace {
                var best: Int?
                for h in face(chart[f]) {
                    guard let v = topo.cornerVertex[h], topo.loopOfVertex[v] < 0 else { continue }
                    if best == nil || v < best! { best = v }
                }
                if let best { return best }
            }
            let n = topo.vertexCount
            var dist = [Double](repeating: .infinity, count: n)
            var heap = MeshUnwrapHeap()
            for v in 0..<n where topo.loopOfVertex[v] >= 0 {
                dist[v] = 0
                heap.push(0, Int32(v), 0)
            }
            var bestV: Int?, bestD = -1.0
            while let entry = heap.pop() {
                let u = Int(entry.face)
                guard entry.cost == dist[u] else { continue }
                if topo.loopOfVertex[u] < 0, entry.cost > bestD {
                    bestD = entry.cost
                    bestV = u
                }
                for step in topo.adj[u] {
                    let nd = entry.cost + step.cost
                    if nd < dist[step.to] {
                        dist[step.to] = nd
                        heap.push(nd, Int32(step.to), 0)
                    }
                }
            }
            return bestV
        }

        // Process queue of polygon pieces (LIFO on reversed sorted list for determinism).
        var pending = components(of: Array(0..<faceCount), cut: permCut)
        pending.reverse()
        var emitted: [(piece: [Int], surface: MeshUnwrapSurface, chart: MeshUnwrapChart)] = []

        func enqueueSplit(_ piece: [Int], hintFace: Int?) {
            let (a, b) = splitPiece(piece, cut: permCut, hintFace: hintFace)
            var mark = [Int8](repeating: 0, count: faceCount)
            for i in a { mark[i] = 1 }
            for i in b { mark[i] = 2 }
            for i in a {
                for nb in dualAdj[i] where mark[nb.neighbor] == 2 { permCut[nb.edge] = true }
            }
            let parts = (components(of: a, cut: permCut) + components(of: b, cut: permCut)).sorted { $0[0] > $1[0] }
            for part in parts { pending.append(part) }
        }

        while let piece = pending.popLast() {
            if piece.count == 1 {
                let f = piece[0]
                let tris = Array(triStart[f]..<triStart[f + 1]).map { Int32($0) }
                if let laid = flattenPiece(piece, cut: permCut, limit: .infinity) {
                    emitted.append((piece, laid.surface, laid.chart))
                } else {
                    var sub = baseSurface
                    var c = sub.chart(tris)
                    let z = sub.reference(tris[0])
                    c.uv = [D2](repeating: .zero, count: c.points.count)
                    for i in 0..<min(3, c.points.count) { c.uv[i] = i == 0 ? z.0 : i == 1 ? z.1 : z.2 }
                    emitted.append((piece, sub, c))
                }
                continue
            }

            let comps = components(of: piece, cut: permCut)
            if comps.count > 1 {
                for c in comps.reversed() { pending.append(c) }
                continue
            }

            var pArea = 0.0
            for i in piece { pArea += fArea[i] }
            let limit = piece.count <= 4 || pArea < 0.005 * refArea ? 1.18 : 1.07

            // Work on a local copy of `permCut` for internal slits; discard them if we end up splitting.
            var localCut = permCut
            var topo = analyze(piece, cut: localCut)

            // Closed piece: split off the best protrusion / neck first.
            if topo.loops.isEmpty {
                enqueueSplit(piece, hintFace: nil)
                continue
            }

            // Cut bridges between multiple boundary loops and non-separating handle loops until disc topology.
            var topoOK = true
            var guardSteps = 0
            while topo.loops.count != 1 || topo.chi != 1 {
                guardSteps += 1
                if guardSteps > 32 { topoOK = false; break }
                if topo.loops.count >= 2 {
                    let sources = topo.loops[0]
                    let path = shortestPrimalPath(topo: topo, sources: sources, isTarget: { topo.loopOfVertex[$0] > 0 }, avoidBoundary: true)
                        ?? shortestPrimalPath(topo: topo, sources: sources, isTarget: { topo.loopOfVertex[$0] > 0 }, avoidBoundary: false)
                    guard let path, !path.isEmpty else { topoOK = false; break }
                    for e in path { localCut[e] = true }
                } else if topo.chi != 1 {
                    guard let path = cutHandle(piece: piece, topo: topo), !path.isEmpty else { topoOK = false; break }
                    for e in path { localCut[e] = true }
                } else {
                    topoOK = false; break
                }
                let splitCheck = components(of: piece, cut: localCut)
                if splitCheck.count > 1 {
                    // Internal slit split the piece; promote those cuts and queue components.
                    permCut = localCut
                    for c in splitCheck.reversed() { pending.append(c) }
                    topoOK = false
                    break
                }
                let prevChi = topo.chi, prevLoops = topo.loops.count
                topo = analyze(piece, cut: localCut)
                if topo.chi == prevChi && topo.loops.count == prevLoops { topoOK = false; break }
            }
            if !topoOK {
                if components(of: piece, cut: localCut).count == 1 { enqueueSplit(piece, hintFace: nil) }
                continue
            }

            var best = flattenPiece(piece, cut: localCut, limit: limit)
            if let laid = best, laid.stretch <= limit {
                emitted.append((piece, laid.surface, laid.chart))
                continue
            }

            // Try up to 4 partial relief slits from the boundary to the worst-stretch / deepest interior vertex.
            if piece.count >= 6 {
                for _ in 0..<4 {
                    let hint = best.flatMap { worstFace(in: piece, surface: $0.surface, uvChart: $0.chart) }
                    guard let target = slitTarget(topo: topo, hintFace: hint) else { break }
                    let boundary = topo.loops[0]
                    guard let path = shortestPrimalPath(topo: topo, sources: boundary, isTarget: { $0 == target }, avoidBoundary: true),
                          !path.isEmpty else { break }
                    var trialCut = localCut
                    for e in path { trialCut[e] = true }
                    guard components(of: piece, cut: trialCut).count == 1 else { break }
                    if let trial = flattenPiece(piece, cut: trialCut, limit: limit) {
                        let prev = best?.stretch ?? .infinity
                        if trial.stretch <= limit || trial.stretch + 0.025 < prev || best == nil {
                            localCut = trialCut
                            best = trial
                            topo = analyze(piece, cut: localCut)
                            if trial.stretch <= limit { break }
                        } else {
                            break
                        }
                    } else {
                        break
                    }
                }
            }

            if let laid = best, laid.stretch <= limit {
                emitted.append((piece, laid.surface, laid.chart))
            } else {
                let hint = best.flatMap { worstFace(in: piece, surface: $0.surface, uvChart: $0.chart) }
                enqueueSplit(piece, hintFace: hint)
            }
        }

        // Write emitted islands into per-triangle UVs, offset horizontally so seam edges never accidentally weld.
        emitted.sort { $0.piece[0] < $1.piece[0] }
        var out = [D2](repeating: .zero, count: origTriangles.count * 3)
        var cursorX = 0.0
        for item in emitted {
            let c = item.chart
            var lo = D2(repeating: .infinity), hi = -lo
            for p in c.uv {
                let q = D2(p.x, -p.y)
                lo = pointwiseMin(lo, q)
                hi = pointwiseMax(hi, q)
            }
            if !lo.x.isFinite { lo = .zero; hi = .zero }
            let span = max(hi.x - lo.x, hi.y - lo.y)
            let gap = max(0.01, 0.08 * span)
            let shift = D2(cursorX - lo.x, -lo.y)
            for (ti, ft) in c.faces.enumerated() {
                for k in 0..<3 {
                    let p = c.uv[Int(c.corners[3 * ti + k])]
                    out[3 * Int(ft) + k] = D2(p.x, -p.y) + shift
                }
            }
            cursorX += (hi.x - lo.x) + gap
        }
        return (out, emitted.count)
    }
}
