import Foundation

// Hub-quad quality measurement and flat/wide-patch Coons grid re-meshing for
// joints with four or more links. Replaces long thin sliver fans (such as a
// hand palm radiating from a single wrist or thumb corner) with balanced quads
// while preserving all-quad topology, ring edges, rotation invariance, and
// exact mirror symmetry.

extension SkinMesher {
    /// Worst-case corner angle and edge-length aspect ratio of a joint's hub quads.
    struct HubQuality {
        /// Smallest interior corner angle across all hub faces, in radians.
        var minAngle: Double = .pi
        /// Largest `maxEdge / minEdge` across all hub faces.
        var maxAspect: Double = 1.0
        /// Sum of squared sliver violations across all hub faces (0 when every face is sliver-free).
        /// Lets patch re-meshing accept an improvement even when an unrelated outside face holds the
        /// global minimum angle or maximum aspect ratio.
        var sliverPenalty: Double = 0.0

        static let targetAngle = 30.0 * .pi / 180.0
        static let targetAspect = 4.0

        var isSliverFree: Bool { minAngle >= Self.targetAngle && maxAspect <= Self.targetAspect }

        /// Higher is better; exceeds 1.0 once `minAngle >= 30°` and `maxAspect <= 4.0`.
        var score: Double {
            let ang = min(minAngle / Self.targetAngle, 1.5)
            let asp = min(Self.targetAspect / max(maxAspect, 1.0), 1.5)
            return min(ang, asp) + 0.15 * (ang + asp)
        }

        func isBetter(than other: HubQuality, tol: Double = 1e-4) -> Bool {
            if sliverPenalty < other.sliverPenalty - tol { return true }
            if other.sliverPenalty < sliverPenalty - tol { return false }
            return score > other.score + tol
        }

        func isTied(with other: HubQuality, tol: Double = 1e-4) -> Bool {
            abs(sliverPenalty - other.sliverPenalty) <= tol && abs(score - other.score) <= tol
        }

        @inline(__always) static func facePenalty(minAngle: Double, aspect: Double) -> Double {
            let angDef = max(0.0, 1.0 - minAngle / targetAngle)
            let aspDef = max(0.0, aspect / targetAspect - 1.0)
            return 4.0 * angDef * angDef + aspDef * aspDef
        }
    }

    /// Computes worst corner angle, edge aspect ratio, and summed sliver penalty over `faces`.
    static func hubQuality(faces: [[Int]], local: [D3]) -> HubQuality {
        var minAng = Double.pi
        var maxAsp = 1.0
        var penalty = 0.0
        for f in faces {
            let c = f.count
            guard c >= 3 else { continue }
            var minE = Double.infinity, maxE = 0.0, fMinAng = Double.pi
            for k in 0..<c {
                let o = local[f[k]]
                let a = local[f[(k + 1) % c]] - o
                let b = local[f[(k + c - 1) % c]] - o
                let la = (a * a).sum().squareRoot()
                let lb = (b * b).sum().squareRoot()
                if la < minE { minE = la }
                if la > maxE { maxE = la }
                if la > 1e-12 && lb > 1e-12 {
                    let ang = acos(max(-1.0, min(1.0, dot(a, b) / (la * lb))))
                    if ang < fMinAng { fMinAng = ang }
                } else {
                    fMinAng = 0
                }
            }
            let asp = minE > 1e-12 ? maxE / minE : 1e6
            if fMinAng < minAng { minAng = fMinAng }
            if asp > maxAsp { maxAsp = asp }
            penalty += HubQuality.facePenalty(minAngle: fMinAng, aspect: asp)
        }
        return HubQuality(minAngle: minAng, maxAspect: maxAsp, sliverPenalty: penalty)
    }

    /// Returns `true` when `face` uses three or more corners from the same ring (`0..<4*rings`).
    @inline(__always) static func hasThreeFromSameRing(_ face: [Int], rings: Int) -> Bool {
        guard rings > 0, face.count >= 3 else { return false }
        let limit = 4 * rings
        for i in 0..<face.count where face[i] < limit {
            let ri = face[i] / 4
            var cnt = 1
            for k in (i + 1)..<face.count where face[k] < limit && face[k] / 4 == ri { cnt += 1 }
            if cnt >= 3 { return true }
        }
        return false
    }

    /// Replaces near-coplanar sliver patches on an all-quad joint of 4+ links with
    /// Coons-patch (and optional single-ring inset) quad grids, plus optional even-count
    /// splits across long side-ribbon quads that bridge two flat patches.
    func deSliverHub(_ j: Int, _ joint: Joint, allowPillow: Bool = true) -> Joint {
        guard joint.rings.count >= 4, joint.triangles == 0 else { return joint }
        let corners = 4 * joint.rings.count
        let local = joint.rings.flatMap { $0.corners.map { $0 - p[j] } } + joint.extras.map { $0 - p[j] }
        let initialQ = Self.hubQuality(faces: joint.faces, local: local)
        guard !initialQ.isSliverFree else { return joint }

        let onPlaneMirror = mirror.flatMap { $0.map[j] == j ? $0 : nil }
        let vTwin: [Int]? = onPlaneMirror.flatMap { Self.pointMirror(local, mirror: $0) }
        if onPlaneMirror != nil && vTwin == nil { return joint }

        let faces = joint.faces.map(Self.canonicalCycle).sorted(by: Self.lexLess)
        var pinned = [Bool](repeating: false, count: local.count)
        for ei in joint.extras.indices where ei >= joint.pinnedExtraStart {
            pinned[corners + ei] = true
        }

        func reflectLocal(_ v: D3) -> D3 {
            onPlaneMirror.map { Self.mirrored(v, $0) } ?? v
        }
        func snapLocal(_ v: D3) -> D3 {
            onPlaneMirror.map { Self.snapDirToPlane(v, $0) } ?? v
        }
        func isRingEdge(_ u: Int, _ v: Int) -> Bool {
            u < corners && v < corners && u / 4 == v / 4 && (u - v + 4) % 4 != 2
        }
        func faceNormal(_ f: [Int], _ pts: [D3]) -> D3 {
            var n = D3.zero
            for i in f.indices { n += Self.cross(pts[f[i]], pts[f[(i + 1) % f.count]]) }
            return Self.unit(n)
        }
        func edgeLen(_ u: Int, _ v: Int, _ pts: [D3]) -> Double {
            let d = pts[v] - pts[u]
            return (d * d).sum().squareRoot()
        }
        func clampRoom(_ v: D3) -> D3? {
            let len = (v * v).sum().squareRoot()
            guard len > 1e-12 else { return nil }
            let dir = v / len
            let room = planeRoom(j, joint.rings, along: dir, margin: 0.94)
            if room < len {
                guard room > 0.35 * len else { return nil }
                return dir * room
            }
            return v
        }

        // Build adjacency and face twins.
        let nF = faces.count
        var owner = [UInt64: Int]()
        owner.reserveCapacity(nF * 4)
        var faceIndex = [[Int]: Int]()
        var fn = [D3](repeating: .zero, count: nF)
        let strideV = local.count + 1
        for (fi, f) in faces.enumerated() {
            faceIndex[f.sorted()] = fi
            fn[fi] = faceNormal(f, local)
            for e in f.indices { owner[Self.edgeCode(f[e], f[(e + 1) % f.count], stride: strideV)] = fi }
        }
        var faceTwin: [Int]? = nil
        if let vt = vTwin {
            let mapped = faces.map { f in faceIndex[f.map { vt[$0] }.sorted()] ?? -1 }
            guard mapped.allSatisfy({ $0 >= 0 }) else { return joint }
            faceTwin = mapped
        }

        // 1. Cluster adjacent near-coplanar quads into flat patches (symmetrically when mirrored).
        let cosThresh = 0.78
        var uf = Array(0..<nF)
        func find(_ x: Int) -> Int {
            var x = x
            while uf[x] != x { uf[x] = uf[uf[x]]; x = uf[x] }
            return x
        }
        func unite(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { uf[max(ra, rb)] = min(ra, rb) }
        }
        for fi in 0..<nF {
            let f = faces[fi]
            for e in f.indices {
                let u = f[e], v = f[(e + 1) % f.count]
                guard let gi = owner[Self.edgeCode(v, u, stride: strideV)], gi > fi else { continue }
                guard Self.dot(fn[fi], fn[gi]) >= cosThresh else { continue }
                if let ft = faceTwin {
                    guard Self.dot(fn[ft[fi]], fn[ft[gi]]) >= cosThresh else { continue }
                    unite(fi, gi)
                    unite(ft[fi], ft[gi])
                } else {
                    unite(fi, gi)
                }
            }
        }
        var rawGroups = [Int: [Int]]()
        for fi in 0..<nF { rawGroups[find(fi), default: []].append(fi) }

        struct Patch {
            var members: [Int]
            var loop: [Int]
            var normal: D3
            var quality: HubQuality
        }

        func extractSimpleLoop(_ members: [Int]) -> [Int]? {
            let mset = Set(members)
            var nextMap = [Int: Int]()
            var outDeg = [Int: Int]()
            var verts = Set<Int>()
            for fi in members {
                let f = faces[fi]
                for e in f.indices {
                    let u = f[e], v = f[(e + 1) % f.count]
                    if let gi = owner[Self.edgeCode(v, u, stride: strideV)], mset.contains(gi) { continue }
                    outDeg[u, default: 0] += 1
                    if outDeg[u]! > 1 { return nil }
                    nextMap[u] = v
                    verts.insert(u)
                    verts.insert(v)
                }
            }
            guard let start = verts.min(), verts.count >= 6, verts.count % 2 == 0, verts.count <= 24 else { return nil }
            var loop: [Int] = []
            loop.reserveCapacity(verts.count)
            var cur = start
            while true {
                loop.append(cur)
                guard let nxt = nextMap[cur] else { return nil }
                cur = nxt
                if cur == start || loop.count > verts.count { break }
            }
            guard cur == start, loop.count == verts.count else { return nil }
            return loop
        }

        var patches = [Int: Patch]() // keyed by patch id (sorted min member index)
        var facePatch = [Int](repeating: -1, count: nF)
        for gid in rawGroups.keys.sorted() {
            let members = rawGroups[gid]!.sorted()
            guard members.count >= 2 else { continue }
            var nSum = D3.zero
            for fi in members { nSum += fn[fi] }
            var meanN = Self.unit(nSum)
            if let ft = faceTwin, find(ft[members[0]]) == gid { meanN = Self.unit(snapLocal(nSum)) }
            guard meanN != .zero else { continue }
            guard members.allSatisfy({ Self.dot(fn[$0], meanN) >= 0.68 }) else { continue }
            let pq = Self.hubQuality(faces: members.map { faces[$0] }, local: local)
            guard !pq.isSliverFree else { continue }
            guard let loop = extractSimpleLoop(members) else { continue }
            patches[gid] = Patch(members: members, loop: loop, normal: meanN, quality: pq)
            for fi in members { facePatch[fi] = gid }
        }
        // Keep mirror symmetry of the candidate patch table: if one patch failed loop checks, drop its twin.
        if let ft = faceTwin {
            for gid in Array(patches.keys) {
                guard let pt = patches[gid] else { continue }
                let tg = find(ft[pt.members[0]])
                if patches[tg] == nil {
                    for fi in pt.members { facePatch[fi] = -1 }
                    patches.removeValue(forKey: gid)
                }
            }
        }
        guard !patches.isEmpty else {
            return finishHubPolish(j, joint, corners: corners, onPlaneMirror: onPlaneMirror, allowPillow: allowPillow)
        }

        /// Fills a single simple even-length boundary loop `loop` (of length `M >= 6`) with
        /// either a direct Coons quad grid or a 1-ring inset + Coons quad grid.
        func fillLoop(
            _ loop: [Int],
            patchNormal: D3,
            pts: [D3],
            vt: [Int]?,
            selfMirrored: Bool,
            forbiddenEdges: Set<EdgeKey>,
            allowInset: Bool
        ) -> (newPositions: [D3], faces: [[Int]], quality: HubQuality)? {
            let m = loop.count
            guard m >= 6, m % 2 == 0 else { return nil }
            let half = m / 2
            let baseCount = pts.count
            let maxNew = (half / 2) * (half / 2) + m
            var allNew = [D3]()
            allNew.reserveCapacity(maxNew)
            var outFaces = [[Int]]()
            outFaces.reserveCapacity(half * half + m)
            var gridId = [Int]()
            gridId.reserveCapacity((half + 1) * (half + 1))
            var gridPos = [D3]()
            gridPos.reserveCapacity((half + 1) * (half + 1))
            var nextPos = [D3]()
            nextPos.reserveCapacity((half + 1) * (half + 1))

            @inline(__always) func getPos(_ id: Int) -> D3 {
                id < baseCount ? pts[id] : allNew[id - baseCount]
            }

            func localQuality(_ fList: [[Int]]) -> HubQuality {
                var minAng = Double.pi, maxAsp = 1.0, penalty = 0.0
                for f in fList {
                    let p0 = getPos(f[0]), p1 = getPos(f[1]), p2 = getPos(f[2]), p3 = getPos(f[3])
                    let e0 = p1 - p0, e1 = p2 - p1, e2 = p3 - p2, e3 = p0 - p3
                    let l0 = (e0 * e0).sum().squareRoot(), l1 = (e1 * e1).sum().squareRoot()
                    let l2 = (e2 * e2).sum().squareRoot(), l3 = (e3 * e3).sum().squareRoot()
                    let mn = min(min(l0, l1), min(l2, l3)), mx = max(max(l0, l1), max(l2, l3))
                    if mn <= 1e-12 { return HubQuality(minAngle: 0, maxAspect: 1e6, sliverPenalty: 1e12) }
                    let asp = mx / mn
                    if asp > maxAsp { maxAsp = asp }
                    let a0 = acos(max(-1.0, min(1.0, -Self.dot(e3, e0) / (l3 * l0))))
                    let a1 = acos(max(-1.0, min(1.0, -Self.dot(e0, e1) / (l0 * l1))))
                    let a2 = acos(max(-1.0, min(1.0, -Self.dot(e1, e2) / (l1 * l2))))
                    let a3 = acos(max(-1.0, min(1.0, -Self.dot(e2, e3) / (l2 * l3))))
                    let fMinAng = min(min(a0, a1), min(a2, a3))
                    if fMinAng < minAng { minAng = fMinAng }
                    penalty += HubQuality.facePenalty(minAngle: fMinAng, aspect: asp)
                }
                return HubQuality(minAngle: minAng, maxAspect: maxAsp, sliverPenalty: penalty)
            }

            func chordParams(_ count: Int, _ at: (Int) -> D3) -> [Double] {
                var acc = [Double](repeating: 0, count: count)
                for i in 1..<count {
                    let d = at(i) - at(i - 1)
                    acc[i] = acc[i - 1] + (d * d).sum().squareRoot()
                }
                let total = acc[count - 1]
                guard total > 1e-12 else {
                    for i in 0..<count { acc[i] = Double(i) / Double(max(1, count - 1)) }
                    return acc
                }
                let inv = 1.0 / total
                for i in 0..<count { acc[i] *= inv }
                return acc
            }

            func evalCoons(
                boundary: [Int],
                boundarySet: Set<EdgeKey>,
                a: Int, b: Int, c0: Int,
                prefixNew: [D3],
                prefixFaces: [[Int]]
            ) -> (newPos: [D3], faces: [[Int]], quality: HubQuality, key: (Int, Int, Int))? {
                let bm = boundary.count
                let cols = b + 1
                @inline(__always) func bId(_ i: Int) -> Int { boundary[(c0 + i) % bm] }
                @inline(__always) func rId(_ k: Int) -> Int { boundary[(c0 + a + k) % bm] }
                @inline(__always) func tId(_ i: Int) -> Int { boundary[(c0 + a + b + (a - i)) % bm] }
                @inline(__always) func lId(_ k: Int) -> Int { boundary[(c0 + bm - k) % bm] }
                @inline(__always) func prePos(_ id: Int) -> D3 { id < baseCount ? pts[id] : prefixNew[id - baseCount] }

                let checkForbidden = (a == 1 || b == 1) && prefixFaces.isEmpty
                if checkForbidden {
                    if a == 1 {
                        for k in 1..<b {
                            let ek = EdgeKey(lId(k), rId(k))
                            if !boundarySet.contains(ek) && forbiddenEdges.contains(ek) { return nil }
                        }
                    } else {
                        for i in 1..<a {
                            let ek = EdgeKey(bId(i), tId(i))
                            if !boundarySet.contains(ek) && forbiddenEdges.contains(ek) { return nil }
                        }
                    }
                }

                allNew.removeAll(keepingCapacity: true)
                allNew.append(contentsOf: prefixNew)
                let gridCount = (a + 1) * cols
                gridId.removeAll(keepingCapacity: true)
                gridId.append(contentsOf: repeatElement(-1, count: gridCount))
                gridPos.removeAll(keepingCapacity: true)
                gridPos.append(contentsOf: repeatElement(.zero, count: gridCount))

                for i in 0...a {
                    let bi = bId(i), ti = tId(i)
                    gridId[i * cols] = bi; gridPos[i * cols] = prePos(bi)
                    gridId[i * cols + b] = ti; gridPos[i * cols + b] = prePos(ti)
                }
                for k in 0...b {
                    let li = lId(k), ri = rId(k)
                    gridId[k] = li; gridPos[k] = prePos(li)
                    gridId[a * cols + k] = ri; gridPos[a * cols + k] = prePos(ri)
                }
                if a >= 2 && b >= 2 {
                    let uB = chordParams(a + 1) { gridPos[$0 * cols] }
                    let uT = chordParams(a + 1) { gridPos[$0 * cols + b] }
                    let vL = chordParams(b + 1) { gridPos[$0] }
                    let vR = chordParams(b + 1) { gridPos[a * cols + $0] }
                    let p00 = gridPos[0], pa0 = gridPos[a * cols], p0b = gridPos[b], pab = gridPos[a * cols + b]
                    for i in 1..<a {
                        let s = 0.5 * (uB[i] + uT[i])
                        let pi0 = gridPos[i * cols], pib = gridPos[i * cols + b]
                        for k in 1..<b {
                            let t = 0.5 * (vL[k] + vR[k])
                            let loftU = gridPos[k] * (1 - s) + gridPos[a * cols + k] * s
                            let loftV = pi0 * (1 - t) + pib * t
                            let bilin = p00 * ((1 - s) * (1 - t)) + pa0 * (s * (1 - t))
                                + p0b * ((1 - s) * t) + pab * (s * t)
                            gridPos[i * cols + k] = loftU + loftV - bilin
                            gridId[i * cols + k] = baseCount + allNew.count
                            allNew.append(gridPos[i * cols + k])
                        }
                    }
                    // Smooth interior vertices with boundary-fixed Jacobi Laplacian updates.
                    nextPos = gridPos
                    for _ in 0..<8 {
                        for i in 1..<a {
                            let row = i * cols
                            for k in 1..<b {
                                let idx = row + k
                                let avg = (gridPos[idx - cols] + gridPos[idx + cols] + gridPos[idx - 1] + gridPos[idx + 1]) * 0.25
                                nextPos[idx] = gridPos[idx] * 0.4 + avg * 0.6
                            }
                        }
                        swap(&gridPos, &nextPos)
                    }
                    for i in 1..<a {
                        let row = i * cols
                        for k in 1..<b {
                            let idx = row + k
                            var pv = gridPos[idx]
                            if selfMirrored {
                                if 2 * k == b { pv = snapLocal(pv) }
                                else if k > b - k { pv = reflectLocal(gridPos[row + (b - k)]) }
                            }
                            guard let clamped = clampRoom(pv) else { return nil }
                            gridPos[idx] = clamped
                            allNew[gridId[idx] - baseCount] = clamped
                        }
                    }
                    if selfMirrored {
                        for i in 1..<a {
                            let row = i * cols
                            for k in 1..<b where k > b - k {
                                let rv = reflectLocal(gridPos[row + (b - k)])
                                gridPos[row + k] = rv
                                allNew[gridId[row + k] - baseCount] = rv
                            }
                        }
                    }
                }
                outFaces.removeAll(keepingCapacity: true)
                outFaces.append(contentsOf: prefixFaces)
                for i in 0..<a {
                    let row = i * cols, next = row + cols
                    for k in 0..<b {
                        let v0 = gridId[row + k], v1 = gridId[next + k], v2 = gridId[next + k + 1], v3 = gridId[row + k + 1]
                        if v0 == v1 || v0 == v2 || v0 == v3 || v1 == v2 || v1 == v3 || v2 == v3 { return nil }
                        outFaces.append([v0, v1, v2, v3])
                    }
                }
                // Reject any inverted, reflex, or badly folded quad relative to `patchNormal`.
                // Test all four corner cross products without normalizing near-zero collinear
                // triangles (such as 180-degree split ribbon edges), and check the larger-minimum-area
                // diagonal symmetrically so cyclic vertex rotation or floating-point noise cannot flip it.
                for f in outFaces {
                    let p0 = getPos(f[0]), p1 = getPos(f[1]), p2 = getPos(f[2]), p3 = getPos(f[3])
                    let c012 = Self.cross(p1 - p0, p2 - p0), l012 = (c012 * c012).sum().squareRoot()
                    let c023 = Self.cross(p2 - p0, p3 - p0), l023 = (c023 * c023).sum().squareRoot()
                    let c123 = Self.cross(p2 - p1, p3 - p1), l123 = (c123 * c123).sum().squareRoot()
                    let c130 = Self.cross(p3 - p1, p0 - p1), l130 = (c130 * c130).sum().squareRoot()
                    let totalArea = l012 + l023 + l123 + l130
                    guard totalArea > 1e-12 else { return nil }
                    let epsArea = 1e-3 * totalArea
                    if Self.dot(c012, patchNormal) < -epsArea || Self.dot(c023, patchNormal) < -epsArea
                        || Self.dot(c123, patchNormal) < -epsArea || Self.dot(c130, patchNormal) < -epsArea {
                        return nil
                    }
                    func diagOK(_ ca: D3, _ la: Double, _ cb: D3, _ lb: Double) -> Bool {
                        guard la > epsArea, lb > epsArea else { return false }
                        let n1 = ca / la, n2 = cb / lb
                        return Self.dot(n1, patchNormal) > 0.25 && Self.dot(n2, patchNormal) > 0.25
                            && Self.dot(n1, n2) > 0.35
                    }
                    let minA = min(l012, l023), minB = min(l123, l130)
                    let ok: Bool
                    if minA > minB + epsArea {
                        ok = diagOK(c012, l012, c023, l023)
                    } else if minB > minA + epsArea {
                        ok = diagOK(c123, l123, c130, l130)
                    } else {
                        ok = diagOK(c012, l012, c023, l023) || diagOK(c123, l123, c130, l130)
                    }
                    guard ok else { return nil }
                }
                let q = localQuality(outFaces)
                return (allNew, outFaces, q, (allNew.count, a, boundary[c0]))
            }

            func bestCoons(
                boundary: [Int], prefixNew: [D3], prefixFaces: [[Int]], curVt: [Int]?, skipThin: Bool
            ) -> (newPos: [D3], faces: [[Int]], quality: HubQuality, key: (Int, Int, Int))? {
                let boundarySet = Set((0..<m).map { EdgeKey(boundary[$0], boundary[($0 + 1) % m]) })
                var cands: [(newPos: [D3], faces: [[Int]], quality: HubQuality, key: (Int, Int, Int))] = []
                let minSide = (skipThin && half >= 4) ? 2 : 1
                for a in minSide...(half - minSide) {
                    let b = half - a
                    for c0 in 0..<m {
                        if selfMirrored {
                            guard let cvt = curVt else { continue }
                            let c1 = (c0 + a) % m, c2 = (c0 + a + b) % m, c3 = (c0 + m - b) % m
                            if cvt[boundary[c0]] != boundary[c3] || cvt[boundary[c1]] != boundary[c2] { continue }
                        }
                        if let cand = evalCoons(boundary: boundary, boundarySet: boundarySet, a: a, b: b, c0: c0,
                                                prefixNew: prefixNew, prefixFaces: prefixFaces) {
                            cands.append(cand)
                        }
                    }
                }
                guard let first = cands.first else { return nil }
                var bestPen = first.quality.sliverPenalty
                for c in cands where c.quality.sliverPenalty < bestPen { bestPen = c.quality.sliverPenalty }
                let penTol = max(2e-3, 1e-4 * bestPen)
                var bestScore = -Double.infinity
                for c in cands where c.quality.sliverPenalty <= bestPen + penTol {
                    if c.quality.score > bestScore { bestScore = c.quality.score }
                }
                let scoreTol = 2e-3
                var best: (newPos: [D3], faces: [[Int]], quality: HubQuality, key: (Int, Int, Int))?
                for c in cands where c.quality.sliverPenalty <= bestPen + penTol && c.quality.score >= bestScore - scoreTol {
                    if best == nil || c.key < best!.key { best = c }
                }
                return best
            }

            let direct = bestCoons(boundary: loop, prefixNew: [], prefixFaces: [], curVt: vt, skipThin: false)
            if let d = direct, d.quality.isSliverFree || d.quality.score >= 0.90 {
                return (d.newPos, d.faces, d.quality)
            }
            var winner = direct

            if allowInset && m >= 6 && m <= 14
                && (direct == nil || direct!.quality.minAngle < 22.0 * .pi / 180.0
                    || (direct!.quality.maxAspect > 4.2 && direct!.quality.maxAspect <= 25.0)) {
                // Build a single inward inset ring around `loop`, smoothed toward the patch center,
                // then fill the inset loop with the best Coons grid.
                var center = D3.zero
                for v in loop { center += pts[v] }
                center /= Double(m)
                if selfMirrored { center = snapLocal(center) }
                var meanR = 0.0
                for v in loop {
                    let d = pts[v] - center
                    meanR += (d * d).sum().squareRoot()
                }
                meanR /= Double(m)
                for frac in [0.25, 0.35] {
                    var insetPos = [D3]()
                    insetPos.reserveCapacity(m)
                    var ok = true
                    for k in 0..<m {
                        let prev = pts[loop[(k + m - 1) % m]]
                        let cur = pts[loop[k]]
                        let nxt = pts[loop[(k + 1) % m]]
                        let toC = center - cur
                        let toCLen = (toC * toC).sum().squareRoot()
                        let eP = ((cur - prev) * (cur - prev)).sum().squareRoot()
                        let eN = ((nxt - cur) * (nxt - cur)).sum().squareRoot()
                        let inP = Self.unit(Self.cross(patchNormal, cur - prev))
                        let inN = Self.unit(Self.cross(patchNormal, nxt - cur))
                        var inDir = Self.unit(inP + inN)
                        let toCFlat = Self.unit(toC - patchNormal * Self.dot(toC, patchNormal))
                        if inDir == .zero || Self.dot(inDir, toCFlat) < 0.25 { inDir = toCFlat }
                        let step = min(frac * meanR, 0.45 * toCLen, max(eP, eN) * 1.6)
                        let hTarget = Self.dot(cur, patchNormal) * 0.7 + Self.dot(center, patchNormal) * 0.3
                        let curH = Self.dot(cur, patchNormal)
                        let raw = cur + inDir * step + patchNormal * (hTarget - curH)
                        insetPos.append(raw)
                    }
                    // Smooth inset ring gently along itself and clamp to plane room.
                    var sm = insetPos
                    for _ in 0..<4 {
                        for k in 0..<m {
                            let avg = (insetPos[(k + m - 1) % m] + insetPos[(k + 1) % m]) * 0.5
                            sm[k] = insetPos[k] * 0.65 + avg * 0.35
                        }
                        insetPos = sm
                    }
                    if selfMirrored, let vt {
                        for k in 0..<m {
                            let tk = loop.firstIndex(of: vt[loop[k]])!
                            if tk == k {
                                insetPos[k] = snapLocal(insetPos[k])
                            } else if tk < k {
                                insetPos[k] = reflectLocal(insetPos[tk])
                            }
                        }
                    }
                    for k in 0..<m {
                        guard let cl = clampRoom(insetPos[k]) else { ok = false; break }
                        insetPos[k] = cl
                    }
                    guard ok else { continue }
                    if selfMirrored, let vt {
                        for k in 0..<m {
                            let tk = loop.firstIndex(of: vt[loop[k]])!
                            if tk == k { insetPos[k] = snapLocal(insetPos[k]) }
                            else if tk < k { insetPos[k] = reflectLocal(insetPos[tk]) }
                        }
                    }
                    let innerIds = (0..<m).map { baseCount + $0 }
                    var rimFaces = [[Int]]()
                    rimFaces.reserveCapacity(m)
                    for k in 0..<m {
                        let kn = (k + 1) % m
                        rimFaces.append([loop[k], loop[kn], innerIds[kn], innerIds[k]])
                    }
                    // Expand vt temporarily for the inset ring when self-mirrored.
                    var innerVt = vt
                    if selfMirrored, let vt {
                        var ext = [Int](repeating: -1, count: m)
                        for k in 0..<m {
                            guard let tk = loop.firstIndex(of: vt[loop[k]]) else { ok = false; break }
                            ext[k] = baseCount + tk
                        }
                        if ok { innerVt = vt + ext }
                    }
                    guard ok else { continue }
                    let bestInner = bestCoons(boundary: innerIds, prefixNew: insetPos, prefixFaces: rimFaces, curVt: innerVt, skipThin: true)
                    if let cand = bestInner {
                        if let cur = winner {
                            // Require a real gain before spending the extra vertices of an inset ring.
                            let bonus = cur.newPos.count < cand.newPos.count ? 0.50 : 1e-4
                            if cand.quality.isBetter(than: cur.quality, tol: bonus) { winner = cand }
                        } else {
                            winner = cand
                        }
                    }
                }
            }

            guard let winner else { return nil }
            return (winner.newPos, winner.faces, winner.quality)
        }

        // 2. Speculatively detect long non-ring side ribbons bridging two distinct flat patches,
        //    so a split of the ribbon adds +2k vertices (keeping loop parity even) to both patches.
        struct RibbonSplit {
            var faceIndex: Int
            var a: Int, b: Int, c: Int, d: Int
            var patchAB: Int
            var patchCD: Int
            var segs: Int // odd >= 3 (inserts segs - 1 even vertices per long edge)
        }
        var ribbons: [RibbonSplit] = []
        var ribbonUsed = Set<Int>()
        for fi in 0..<nF where facePatch[fi] < 0 && !ribbonUsed.contains(fi) {
            let f = faces[fi]
            guard f.count == 4 else { continue }
            for rot in 0..<2 {
                let a = f[rot], b = f[(rot + 1) % 4], c = f[(rot + 2) % 4], d = f[(rot + 3) % 4]
                if isRingEdge(a, b) || isRingEdge(c, d) { continue }
                let lAB = edgeLen(a, b, local), lCD = edgeLen(c, d, local)
                let lBC = edgeLen(b, c, local), lDA = edgeLen(d, a, local)
                let minShort = min(lBC, lDA), maxLong = max(lAB, lCD), minLong = min(lAB, lCD)
                guard minShort > 1e-12, minLong > 2.2 * minShort, maxLong / minShort > 3.6 else { continue }
                guard let nAB = owner[Self.edgeCode(b, a, stride: strideV)],
                      let nCD = owner[Self.edgeCode(d, c, stride: strideV)] else { continue }
                let pAB = facePatch[nAB], pCD = facePatch[nCD]
                guard pAB >= 0, pCD >= 0, pAB != pCD else { continue }
                let segs = 3
                if let ft = faceTwin, ft[fi] != fi {
                    let tf = ft[fi]
                    if ribbonUsed.contains(tf) || facePatch[tf] >= 0 { continue }
                    let g = faces[tf]
                    guard let vt = vTwin, let k0 = g.firstIndex(of: vt[b]),
                          g[(k0 + 1) % 4] == vt[a], g[(k0 + 2) % 4] == vt[d], g[(k0 + 3) % 4] == vt[c] else { continue }
                    guard let tnAB = owner[Self.edgeCode(vt[a], vt[b], stride: strideV)],
                          let tnCD = owner[Self.edgeCode(vt[c], vt[d], stride: strideV)] else { continue }
                    let tpAB = facePatch[tnAB]
                    let tpCD = facePatch[tnCD]
                    guard tpAB >= 0, tpCD >= 0, tpAB != tpCD else { continue }
                    ribbons.append(RibbonSplit(faceIndex: fi, a: a, b: b, c: c, d: d, patchAB: pAB, patchCD: pCD, segs: segs))
                    ribbons.append(RibbonSplit(faceIndex: tf, a: vt[b], b: vt[a], c: vt[d], d: vt[c], patchAB: tpAB, patchCD: tpCD, segs: segs))
                    ribbonUsed.insert(fi); ribbonUsed.insert(tf)
                } else {
                    ribbons.append(RibbonSplit(faceIndex: fi, a: a, b: b, c: c, d: d, patchAB: pAB, patchCD: pCD, segs: segs))
                    ribbonUsed.insert(fi)
                }
                break
            }
        }

        // Apply speculative ribbon splits to a working copy; if any touched patch fails to fill cleanly,
        // roll back that ribbon split so we never leave a T-junction or non-quad neighbor.
        func insertOnEdge(_ u: Int, _ v: Int, count k: Int, edgeMap: inout [UInt64: [Int]], workPts: inout [D3],
                          workPinned: inout [Bool], workVt: inout [Int]?, strideW: Int) -> [Int]? {
            let fwd = Self.edgeCode(u, v, stride: strideW)
            if let existing = edgeMap[fwd] { return existing }
            var ids: [Int] = []
            for s in 1...k {
                let t = Double(s) / Double(k + 1)
                let raw = workPts[u] * (1 - t) + workPts[v] * t
                guard let cl = clampRoom(raw) else { return nil }
                let id = workPts.count
                workPts.append(cl)
                workPinned.append(true)
                workVt?.append(id)
                ids.append(id)
            }
            edgeMap[fwd] = ids
            edgeMap[Self.edgeCode(v, u, stride: strideW)] = ids.reversed()
            return ids
        }

        func spliceLoop(_ loop: [Int], edgeMap: [UInt64: [Int]], strideW: Int) -> [Int] {
            var out: [Int] = []
            for i in loop.indices {
                let u = loop[i], v = loop[(i + 1) % loop.count]
                out.append(u)
                if let mids = edgeMap[Self.edgeCode(u, v, stride: strideW)] { out += mids }
            }
            return out
        }

        func runPatchRegrid(withRibbons useRibbons: [RibbonSplit]) -> (pts: [D3], faces: [[Int]], pinned: [Bool], quality: HubQuality)? {
            var workPts = local
            var workPinned = pinned
            var workVt = vTwin
            let strideW = local.count + 1
            var edgeMap = [UInt64: [Int]]()
            var removedFaces = Set<Int>()
            var addedFaces = [[Int]]()
            var ribbonTouchedPatches = Set<Int>()

            for rb in useRibbons {
                let k = rb.segs - 1
                guard let mAB = insertOnEdge(rb.a, rb.b, count: k, edgeMap: &edgeMap, workPts: &workPts,
                                             workPinned: &workPinned, workVt: &workVt, strideW: strideW),
                      let mCD = insertOnEdge(rb.c, rb.d, count: k, edgeMap: &edgeMap, workPts: &workPts,
                                             workPinned: &workPinned, workVt: &workVt, strideW: strideW) else { return nil }
                let chainAB = [rb.a] + mAB + [rb.b]
                let chainDC = [rb.d] + mCD.reversed() + [rb.c]
                for s in 0..<rb.segs {
                    addedFaces.append([chainAB[s], chainAB[s + 1], chainDC[s + 1], chainDC[s]])
                }
                removedFaces.insert(rb.faceIndex)
                ribbonTouchedPatches.insert(rb.patchAB)
                ribbonTouchedPatches.insert(rb.patchCD)
            }
            // Fix mirror twins for newly added ribbon vertices and re-symmetrize after clamping.
            if workVt != nil, let m = onPlaneMirror {
                guard let exact = Self.pointMirror(workPts, mirror: m) else { return nil }
                for k in local.count..<workPts.count {
                    if exact[k] == k { workPts[k] = snapLocal(workPts[k]) }
                    else if exact[k] < k { workPts[k] = reflectLocal(workPts[exact[k]]) }
                }
                workVt = exact
            }

            func buildForbidden(excluding exclude: Set<Int>) -> Set<EdgeKey> {
                var forbidden = Set<EdgeKey>()
                for (fi, f) in faces.enumerated() where !exclude.contains(fi) && !removedFaces.contains(fi) {
                    for e in f.indices { forbidden.insert(EdgeKey(f[e], f[(e + 1) % f.count])) }
                }
                for f in addedFaces {
                    for e in f.indices { forbidden.insert(EdgeKey(f[e], f[(e + 1) % f.count])) }
                }
                for ri in 0..<joint.rings.count {
                    let base = 4 * ri
                    for c in 0..<4 { forbidden.insert(EdgeKey(base + c, base + (c + 1) % 4)) }
                    // Also forbid ring diagonals so a grid chord cannot cut across a ring opening.
                    forbidden.insert(EdgeKey(base, base + 2))
                    forbidden.insert(EdgeKey(base + 1, base + 3))
                }
                return forbidden
            }

            var handled = Set<Int>()
            var changedAny = false
            for gid in patches.keys.sorted() where !handled.contains(gid) {
                guard let pt = patches[gid] else { continue }
                let loop = spliceLoop(pt.loop, edgeMap: edgeMap, strideW: strideW)
                guard loop.count % 2 == 0, loop.count <= 28 else {
                    if ribbonTouchedPatches.contains(gid) { return nil }
                    continue
                }
                let mustFill = ribbonTouchedPatches.contains(gid)
                let twinGid: Int? = faceTwin.map { find($0[pt.members[0]]) }
                let selfMirrored = twinGid == gid

                if let tg = twinGid, tg != gid {
                    guard !handled.contains(tg), let tpt = patches[tg] else {
                        if mustFill { return nil }
                        continue
                    }
                    let tLoop = spliceLoop(tpt.loop, edgeMap: edgeMap, strideW: strideW)
                    guard tLoop.count == loop.count else { return nil }
                    var exclude = Set(pt.members); exclude.formUnion(tpt.members)
                    let forbidden = buildForbidden(excluding: exclude)
                    guard let filled = fillLoop(loop, patchNormal: pt.normal, pts: workPts, vt: workVt,
                                                selfMirrored: false, forbiddenEdges: forbidden, allowInset: true) else {
                        if mustFill || ribbonTouchedPatches.contains(tg) { return nil }
                        continue
                    }
                    let patchBetter = (filled.quality.sliverPenalty < pt.quality.sliverPenalty - 1e-3
                                       && (filled.quality.minAngle >= pt.quality.minAngle - 2.0 * .pi / 180.0
                                           || filled.quality.sliverPenalty < pt.quality.sliverPenalty * 0.5))
                        || (pt.quality.sliverPenalty <= 1e-3 && filled.quality.score > pt.quality.score + 0.03)
                    guard mustFill || patchBetter else { continue }
                    let baseA = workPts.count
                    for pv in filled.newPositions { workPts.append(pv); workPinned.append(true) }
                    let baseB = workPts.count
                    for pv in filled.newPositions { workPts.append(reflectLocal(pv)); workPinned.append(true) }
                    if var vt = workVt {
                        for i in 0..<filled.newPositions.count { vt.append(baseB + i) }
                        for i in 0..<filled.newPositions.count { vt.append(baseA + i) }
                        workVt = vt
                    }
                    guard let vt = workVt else { return nil }
                    let mirroredFaces = filled.faces.map { f in f.reversed().map { vt[$0] } }
                    removedFaces.formUnion(pt.members)
                    removedFaces.formUnion(tpt.members)
                    addedFaces += filled.faces
                    addedFaces += mirroredFaces
                    handled.insert(gid); handled.insert(tg)
                    changedAny = true
                } else {
                    let forbidden = buildForbidden(excluding: Set(pt.members))
                    guard let filled = fillLoop(loop, patchNormal: pt.normal, pts: workPts, vt: workVt,
                                                selfMirrored: selfMirrored, forbiddenEdges: forbidden, allowInset: true) else {
                        if mustFill { return nil }
                        continue
                    }
                    let patchBetter = (filled.quality.sliverPenalty < pt.quality.sliverPenalty - 1e-3
                                       && (filled.quality.minAngle >= pt.quality.minAngle - 2.0 * .pi / 180.0
                                           || filled.quality.sliverPenalty < pt.quality.sliverPenalty * 0.5))
                        || (pt.quality.sliverPenalty <= 1e-3 && filled.quality.score > pt.quality.score + 0.03)
                    guard mustFill || patchBetter else { continue }
                    let baseA = workPts.count
                    for pv in filled.newPositions { workPts.append(pv); workPinned.append(true) }
                    if workVt != nil, let m = onPlaneMirror {
                        guard let exact = Self.pointMirror(workPts, mirror: m) else { return nil }
                        _ = baseA
                        workVt = exact
                    }
                    removedFaces.formUnion(pt.members)
                    addedFaces += filled.faces
                    handled.insert(gid)
                    changedAny = true
                }
            }
            guard changedAny else { return nil }
            let outFaces = (faces.indices.filter { !removedFaces.contains($0) }.map { faces[$0] } + addedFaces)
                .map(Self.canonicalCycle).sorted(by: Self.lexLess)
            // Verify manifoldness of the resulting hub (including ring faces) before accepting.
            var dirEdges = [UInt64: Int]()
            let st = workPts.count + 1
            for f in outFaces {
                guard f.count == 4 else { return nil }
                for e in 0..<4 {
                    let code = Self.edgeCode(f[e], f[(e + 1) % 4], stride: st)
                    dirEdges[code, default: 0] += 1
                    if dirEdges[code]! > 1 { return nil }
                }
            }
            for ri in 0..<joint.rings.count {
                for c in 0..<4 {
                    let u = 4 * ri + c, v = 4 * ri + (c + 1) % 4
                    // Ring face runs counter-clockwise around the link axis; the hub fills the opposite side.
                    if dirEdges[Self.edgeCode(v, u, stride: st)] == nil && dirEdges[Self.edgeCode(u, v, stride: st)] == nil {
                        return nil
                    }
                }
            }
            for (code, _) in dirEdges {
                let u = Int(code / UInt64(st)), v = Int(code % UInt64(st))
                if isRingEdge(u, v) { continue }
                if dirEdges[Self.edgeCode(v, u, stride: st)] != 1 { return nil }
            }
            let q = Self.hubQuality(faces: outFaces, local: workPts)
            return (workPts, outFaces, workPinned, q)
        }

        let withRibbon = ribbons.isEmpty ? nil : runPatchRegrid(withRibbons: ribbons)
        var chosen = withRibbon
        if chosen == nil || !chosen!.quality.isSliverFree {
            if let nr = runPatchRegrid(withRibbons: []) {
                if let wr = chosen {
                    if !wr.quality.isBetter(than: nr.quality, tol: 0.05) { chosen = nr }
                } else {
                    chosen = nr
                }
            }
        }
        var baseOut = joint
        if let result = chosen {
            let improved = (result.quality.sliverPenalty < initialQ.sliverPenalty - 1e-3
                            && (result.quality.minAngle >= initialQ.minAngle - 2.0 * .pi / 180.0
                                || result.quality.sliverPenalty < initialQ.sliverPenalty * 0.6))
                || (initialQ.sliverPenalty <= 1e-3 && result.quality.score > initialQ.score + 0.01)
            if improved {
                // Compact unused extra vertices (never dropping ring corners 0..<corners) and sort
                // unpinned extras before pinned extras so `pinnedExtraStart` stays a single split index.
                var used = [Bool](repeating: false, count: result.pts.count)
                for i in 0..<corners { used[i] = true }
                for f in result.faces { for v in f { used[v] = true } }
                var remap = [Int](repeating: -1, count: result.pts.count)
                for i in 0..<corners { remap[i] = i }
                var newExtras: [D3] = []
                for i in corners..<result.pts.count where used[i] && !result.pinned[i] {
                    remap[i] = corners + newExtras.count
                    newExtras.append(p[j] + result.pts[i])
                }
                let pinStart = newExtras.count
                for i in corners..<result.pts.count where used[i] && result.pinned[i] {
                    remap[i] = corners + newExtras.count
                    newExtras.append(p[j] + result.pts[i])
                }
                let finalFaces = result.faces.map { Self.canonicalCycle($0.map { remap[$0] }) }.sorted(by: Self.lexLess)
                baseOut.extras = newExtras
                baseOut.faces = finalFaces
                baseOut.triangles = 0
                baseOut.pinnedExtraStart = pinStart
                baseOut.quality = result.quality
            }
        }
        return finishHubPolish(j, baseOut, corners: corners, onPlaneMirror: onPlaneMirror, allowPillow: allowPillow)
    }

    /// Applies bounded tangential relaxation of extra vertices and optional 4-quad collar
    /// pillowing around rings participating in sliver faces when `joint` is still outside target.
    func finishHubPolish(_ j: Int, _ joint: Joint, corners: Int, onPlaneMirror: Mirror?, allowPillow: Bool = true) -> Joint {
        var cur = joint
        if !cur.quality.isSliverFree && !cur.extras.isEmpty && cur.quality.minAngle >= 9.0 * .pi / 180.0 {
            cur = relaxHubExtras(j, cur, corners: corners, onPlaneMirror: onPlaneMirror)
        }
        if allowPillow && !cur.quality.isSliverFree && cur.rings.count <= 8 {
            cur = pillowSliverRings(j, cur, corners: corners, onPlaneMirror: onPlaneMirror)
            if !cur.quality.isSliverFree && !cur.extras.isEmpty && cur.quality.minAngle >= 9.0 * .pi / 180.0 {
                cur = relaxHubExtras(j, cur, corners: corners, onPlaneMirror: onPlaneMirror)
            }
        }
        return cur
    }

    /// Tangentially relaxes a hub's extra vertices (`corners...`) while keeping their radial
    /// distance from `p[j]`, ring-plane clearance, and exact mirror symmetry.
    private func relaxHubExtras(_ j: Int, _ joint: Joint, corners: Int, onPlaneMirror: Mirror?) -> Joint {
        var local = joint.rings.flatMap { $0.corners.map { $0 - p[j] } } + joint.extras.map { $0 - p[j] }
        let nV = local.count
        guard nV > corners else { return joint }
        let vTwin: [Int]? = onPlaneMirror.flatMap { Self.pointMirror(local, mirror: $0) }
        if onPlaneMirror != nil && vTwin == nil { return joint }
        let faces = joint.faces
        var adj = [[Int]](repeating: [], count: nV)
        for f in faces {
            let c = f.count
            for k in 0..<c {
                let u = f[k], v = f[(k + 1) % c]
                if !adj[u].contains(v) { adj[u].append(v) }
                if !adj[v].contains(u) { adj[v].append(u) }
            }
        }
        var curQ = Self.hubQuality(faces: faces, local: local)
        var baseNormals = faces.map { f -> D3 in
            var n = D3.zero
            for k in f.indices { n += Self.cross(local[f[k]], local[f[(k + 1) % f.count]]) }
            return Self.unit(n)
        }
        let origRadii = local.map { ($0 * $0).sum().squareRoot() }
        let origDirs = local.map { Self.unit($0) }
        var changed = false
        for _ in 0..<10 {
            if curQ.isSliverFree { break }
            var next = local
            for v in corners..<nV {
                if let vt = vTwin, vt[v] < v { continue }
                let nbs = adj[v]
                guard !nbs.isEmpty else { continue }
                var avg = D3.zero
                for nb in nbs { avg += local[nb] }
                avg /= Double(nbs.count)
                let cur = local[v]
                let rad = origRadii[v]
                guard rad > 1e-12 else { continue }
                let dir = cur / rad
                let delta = avg - cur
                let tang = delta - dir * Self.dot(delta, dir)
                let stepLen = (tang * tang).sum().squareRoot()
                guard stepLen > 1e-9 * rad else { continue }
                var candDir = Self.unit(dir + tang * (0.28 / rad))
                // Bound total angular drift from initial direction so hull shape stays faithful.
                if Self.dot(candDir, origDirs[v]) < 0.96 {
                    let perp = Self.unit(candDir - origDirs[v] * Self.dot(candDir, origDirs[v]))
                    candDir = Self.unit(origDirs[v] * 0.96 + perp * (1.0 - 0.96 * 0.96).squareRoot())
                }
                if let m = onPlaneMirror, let vt = vTwin, vt[v] == v {
                    let snapped = Self.unit(Self.snapDirToPlane(candDir, m))
                    if snapped != .zero { candDir = snapped }
                }
                let room = planeRoom(j, joint.rings, along: candDir, margin: 0.94)
                guard room >= rad * 0.98 else { continue }
                next[v] = candDir * min(rad, room)
            }
            if let m = onPlaneMirror, let vt = vTwin {
                for v in corners..<nV where vt[v] < v {
                    next[v] = Self.mirrored(next[vt[v]], m)
                }
            }
            var valid = true
            var newNormals = [D3]()
            newNormals.reserveCapacity(faces.count)
            for (fi, f) in faces.enumerated() {
                var n = D3.zero
                for k in f.indices { n += Self.cross(next[f[k]], next[f[(k + 1) % f.count]]) }
                let nl = (n * n).sum().squareRoot()
                guard nl > 1e-14 else { valid = false; break }
                let un = n / nl
                if baseNormals[fi] != .zero && Self.dot(un, baseNormals[fi]) < 0.65 { valid = false; break }
                newNormals.append(un)
            }
            guard valid else { break }
            let nq = Self.hubQuality(faces: faces, local: next)
            let better = nq.sliverPenalty < curQ.sliverPenalty - 1e-4
                && nq.minAngle >= curQ.minAngle - 1e-4
                && nq.maxAspect <= max(curQ.maxAspect, HubQuality.targetAspect) + 1e-3
            if better {
                local = next; curQ = nq; baseNormals = newNormals; changed = true
            } else {
                break
            }
        }
        guard changed else { return joint }
        var out = joint
        out.extras = local[corners...].map { p[j] + $0 }
        out.quality = curQ
        return out
    }

    /// Inserts a 4-quad collar (pillow ring) around a joint ring (and its mirror twin when off-plane)
    /// whenever doing so cleanly relieves an acute angle or high aspect ratio without modifying any
    /// ring edge or breaking manifoldness or mirror symmetry.
    private func pillowSliverRings(_ j: Int, _ joint: Joint, corners: Int, onPlaneMirror: Mirror?) -> Joint {
        var workPts = joint.rings.flatMap { $0.corners.map { $0 - p[j] } } + joint.extras.map { $0 - p[j] }
        var workPinned = [Bool](repeating: false, count: workPts.count)
        for ei in joint.extras.indices where ei >= joint.pinnedExtraStart { workPinned[corners + ei] = true }
        var workVt: [Int]? = onPlaneMirror.flatMap { Self.pointMirror(workPts, mirror: $0) }
        if onPlaneMirror != nil && workVt == nil { return joint }
        var faces = joint.faces.map(Self.canonicalCycle).sorted(by: Self.lexLess)
        var curQ = Self.hubQuality(faces: faces, local: workPts)
        let ringCount = joint.rings.count
        var pillowed = [Bool](repeating: false, count: ringCount)
        var changedAny = false

        func isRingEdge(_ u: Int, _ v: Int) -> Bool {
            u < corners && v < corners && u / 4 == v / 4 && (u - v + 4) % 4 != 2
        }
        func reflectLocal(_ v: D3) -> D3 { onPlaneMirror.map { Self.mirrored(v, $0) } ?? v }
        func snapLocal(_ v: D3) -> D3 { onPlaneMirror.map { Self.snapDirToPlane(v, $0) } ?? v }

        let maxPasses = min(4, ringCount)
        let minHubRingR = joint.rings.map { min($0.radius, $0.radiusB) }.min() ?? r[j]
        for _ in 0..<maxPasses {
            if curQ.isSliverFree { break }
            // Gather rings touching any face outside target (30° or aspect 4.0).
            var candRings = Set<Int>()
            for f in faces {
                let q = Self.hubQuality(faces: [f], local: workPts)
                if q.isSliverFree { continue }
                for v in f where v < corners {
                    let ri = v / 4
                    if !pillowed[ri] {
                        let rep = workVt.map { min(ri, $0[4 * ri] / 4) } ?? ri
                        if !pillowed[rep] { candRings.insert(rep) }
                    }
                }
            }
            guard !candRings.isEmpty else { break }

            // Build current adjacency and directed edges once per pass.
            let nV = workPts.count
            var adj = [[Int]](repeating: [], count: nV)
            var hasDir = Set<UInt64>()
            hasDir.reserveCapacity(faces.count * 4)
            let curNormals = faces.map { f -> D3 in
                var n = D3.zero
                for k in f.indices { n += Self.cross(workPts[f[k]], workPts[f[(k + 1) % f.count]]) }
                return Self.unit(n)
            }
            for f in faces {
                for k in 0..<4 {
                    let u = f[k], v = f[(k + 1) % 4]
                    hasDir.insert(Self.edgeCode(u, v, stride: nV))
                    if !adj[u].contains(v) { adj[u].append(v) }
                    if !adj[v].contains(u) { adj[v].append(u) }
                }
            }

            var bestPts: [D3]?, bestPinned: [Bool]?, bestVt: [Int]?, bestFaces: [[Int]]?
            var bestQ = curQ
            var bestGroup: [Int] = []

            for ri in candRings.sorted() {
                let twinRi = workVt.map { $0[4 * ri] / 4 } ?? ri
                let group = twinRi == ri ? [ri] : [min(ri, twinRi), max(ri, twinRi)]
                guard group.allSatisfy({ !pillowed[$0] }) else { continue }
                for alpha in [0.35, 0.50] {
                    var pts = workPts
                    var pinned = workPinned
                    var vt = workVt
                    var replace = [Int: Int]()
                    var newCollar: [[Int]] = []
                    var ok = true

                    for gIdx in group {
                        let ring = joint.rings[gIdx]
                        let rCenter = ring.center - p[j]
                        let rDist = Self.dot(rCenter, ring.t)
                        let minRR = min(ring.radius, ring.radiusB)
                        guard rDist > 0.20 * r[j], minRR <= 1.8 * minHubRingR else { ok = false; break }
                        var newPos = [D3](repeating: .zero, count: 4)
                        if gIdx == twinRi && twinRi != ri, let curVt = workVt {
                            for c in 0..<4 {
                                let tc = curVt[4 * gIdx + c]
                                guard let repNew = replace[tc] else { ok = false; break }
                                newPos[c] = reflectLocal(pts[repNew])
                            }
                        } else {
                            for c in 0..<4 {
                                let oldId = 4 * gIdx + c
                                let hubNbs = adj[oldId].filter { $0 >= corners || $0 / 4 != gIdx }
                                guard !hubNbs.isEmpty else { ok = false; break }
                                var avg = D3.zero
                                for nb in hubNbs { avg += workPts[nb] }
                                avg /= Double(hubNbs.count)
                                var raw = workPts[oldId] * (1.0 - alpha) + avg * alpha
                                let ahead = Self.dot(raw - rCenter, ring.t)
                                if ahead > -0.08 * minRR {
                                    raw -= ring.t * (ahead + 0.16 * minRR)
                                }
                                let len = (raw * raw).sum().squareRoot()
                                guard len > 1e-12 else { ok = false; break }
                                let dir = raw / len
                                let room = planeRoom(j, joint.rings, along: dir, margin: 0.94)
                                guard room >= len * 0.98 else { ok = false; break }
                                let finalPos = room < len ? dir * room : raw
                                let step = finalPos - workPts[oldId]
                                guard (step * step).sum().squareRoot() > 0.22 * minRR else { ok = false; break }
                                let minSepSq = (0.16 * minRR) * (0.16 * minRR)
                                guard workPts.allSatisfy({ let d = $0 - finalPos; return (d * d).sum() > minSepSq }) else { ok = false; break }
                                newPos[c] = finalPos
                            }
                            if ok && twinRi == ri, let curVt = workVt {
                                for c in 0..<4 {
                                    let tc = curVt[4 * gIdx + c] % 4
                                    if tc == c { newPos[c] = snapLocal(newPos[c]) }
                                    else if tc < c { newPos[c] = reflectLocal(newPos[tc]) }
                                }
                            }
                        }
                        guard ok else { break }
                        var newIds = [Int](repeating: -1, count: 4)
                        for c in 0..<4 {
                            let id = pts.count
                            pts.append(newPos[c])
                            pinned.append(true)
                            vt?.append(id)
                            replace[4 * gIdx + c] = id
                            newIds[c] = id
                        }
                        let o0 = 4 * gIdx, o1 = 4 * gIdx + 1
                        let rev = hasDir.contains(Self.edgeCode(o1, o0, stride: nV))
                        let fwd = !rev && hasDir.contains(Self.edgeCode(o0, o1, stride: nV))
                        guard rev || fwd else { ok = false; break }
                        for c in 0..<4 {
                            let cn = (c + 1) % 4
                            let oc = 4 * gIdx + c, ocn = 4 * gIdx + cn
                            if rev { newCollar.append([ocn, oc, newIds[c], newIds[cn]]) }
                            else { newCollar.append([oc, ocn, newIds[cn], newIds[c]]) }
                        }
                    }
                    guard ok else { continue }
                    if vt != nil, let m = onPlaneMirror {
                        guard let exact = Self.pointMirror(pts, mirror: m) else { continue }
                        vt = exact
                    }
                    var candFaces: [[Int]] = []
                    candFaces.reserveCapacity(faces.count + newCollar.count)
                    for (fi, f) in faces.enumerated() {
                        let nf = f.map { replace[$0] ?? $0 }
                        if Set(nf).count != 4 { ok = false; break }
                        var n = D3.zero
                        for k in 0..<4 { n += Self.cross(pts[nf[k]], pts[nf[(k + 1) % 4]]) }
                        let nl = (n * n).sum().squareRoot()
                        guard nl > 1e-14 else { ok = false; break }
                        if curNormals[fi] != .zero && Self.dot(n / nl, curNormals[fi]) < 0.25 { ok = false; break }
                        candFaces.append(nf)
                    }
                    guard ok else { continue }
                    for cf in newCollar {
                        var n = D3.zero
                        var mid = D3.zero
                        for k in 0..<4 {
                            n += Self.cross(pts[cf[k]], pts[cf[(k + 1) % 4]])
                            mid += pts[cf[k]]
                        }
                        let nl = (n * n).sum().squareRoot()
                        guard nl > 1e-14, Self.dot(n / nl, Self.unit(mid * 0.25)) > -0.15 else { ok = false; break }
                        candFaces.append(cf)
                    }
                    guard ok else { continue }
                    // Verify manifoldness of the resulting hub.
                    let st = pts.count + 1
                    var dirEdges = [UInt64: Int]()
                    dirEdges.reserveCapacity(candFaces.count * 4)
                    for f in candFaces {
                        for e in 0..<4 {
                            let code = Self.edgeCode(f[e], f[(e + 1) % 4], stride: st)
                            dirEdges[code, default: 0] += 1
                            if dirEdges[code]! > 1 { ok = false; break }
                        }
                        if !ok { break }
                    }
                    guard ok else { continue }
                    for (code, _) in dirEdges {
                        let u = Int(code / UInt64(st)), v = Int(code % UInt64(st))
                        if isRingEdge(u, v) { continue }
                        if dirEdges[Self.edgeCode(v, u, stride: st)] != 1 { ok = false; break }
                    }
                    guard ok else { continue }
                    let nq = Self.hubQuality(faces: candFaces, local: pts)
                    // Keep a 1e-4 rad floor (matching hub relaxation) so a valence-3 ring corner moving
                    // collinearly along its lone hub edge cannot fail `>= curQ.minAngle` on 1-ULP rounding,
                    // and ramp smoothly up to 0.5° across 14.5°...15.5° to avoid a step at 15°.
                    let lowAng = 14.5 * .pi / 180.0, highAng = 15.5 * .pi / 180.0
                    let angT = max(0.0, min(1.0, (curQ.minAngle - lowAng) / (highAng - lowAng)))
                    let minAngTol = 1e-4 + angT * (0.5 * .pi / 180.0 - 1e-4)
                    let aspectCap = max(curQ.maxAspect, HubQuality.targetAspect) * 1.005
                    let strictlyBetter = nq.sliverPenalty < curQ.sliverPenalty * 0.90
                        && nq.minAngle >= curQ.minAngle - minAngTol
                        && nq.maxAspect <= aspectCap
                        && (nq.minAngle >= 10.0 * .pi / 180.0 || nq.minAngle >= curQ.minAngle + 2.0 * .pi / 180.0)
                    if strictlyBetter && (bestPts == nil || nq.sliverPenalty < bestQ.sliverPenalty - 1e-4) {
                        bestPts = pts; bestPinned = pinned; bestVt = vt; bestFaces = candFaces
                        bestQ = nq; bestGroup = group
                        if nq.isSliverFree { break }
                    }
                }
            }
            guard let np = bestPts, let npin = bestPinned, let nf = bestFaces else { break }
            workPts = np; workPinned = npin; workVt = bestVt
            faces = nf.map(Self.canonicalCycle).sorted(by: Self.lexLess)
            curQ = bestQ
            for gIdx in bestGroup { pillowed[gIdx] = true }
            changedAny = true
        }
        guard changedAny else { return joint }
        var remap = [Int](repeating: -1, count: workPts.count)
        for i in 0..<corners { remap[i] = i }
        var newExtras: [D3] = []
        for i in corners..<workPts.count where !workPinned[i] {
            remap[i] = corners + newExtras.count
            newExtras.append(p[j] + workPts[i])
        }
        let pinStart = newExtras.count
        for i in corners..<workPts.count where workPinned[i] {
            remap[i] = corners + newExtras.count
            newExtras.append(p[j] + workPts[i])
        }
        var out = joint
        out.extras = newExtras
        out.faces = faces.map { Self.canonicalCycle($0.map { remap[$0] }) }.sorted(by: Self.lexLess)
        out.pinnedExtraStart = pinStart
        out.quality = curQ
        return out
    }

    /// Bounded tangential relaxation of extra vertices on a fitted hub that still falls outside
    /// 30 degrees or aspect 4.0, keeping radial distances, ring-plane clearance, and symmetry intact.
    func relaxFittedHub(
        _ j: Int,
        built: Joint,
        hubFaces: [[Int]],
        extraVerts: [Int],
        positions: inout [D3]
    ) {
        guard !extraVerts.isEmpty else { return }
        let onPlaneMirror = mirror.flatMap { $0.map[j] == j ? $0 : nil }
        let localExtras = extraVerts.map { positions[$0] - p[j] }
        let eTwin: [Int]? = onPlaneMirror.flatMap { Self.pointMirror(localExtras, mirror: $0) }
        if onPlaneMirror != nil && eTwin == nil { return }
        var curQ = Self.hubQuality(faces: hubFaces, local: positions)
        guard !curQ.isSliverFree else { return }
        let extraIndex = Dictionary(uniqueKeysWithValues: extraVerts.enumerated().map { ($1, $0) })
        var adj = [[Int]](repeating: [], count: extraVerts.count)
        for f in hubFaces {
            let c = f.count
            for k in 0..<c {
                let u = f[k]
                guard let ei = extraIndex[u] else { continue }
                let vn = f[(k + 1) % c], vp = f[(k + c - 1) % c]
                if !adj[ei].contains(vn) { adj[ei].append(vn) }
                if !adj[ei].contains(vp) { adj[ei].append(vp) }
            }
        }
        var baseNormals = hubFaces.map { f -> D3 in
            var n = D3.zero
            for k in f.indices { n += Self.cross(positions[f[k]] - p[j], positions[f[(k + 1) % f.count]] - p[j]) }
            return Self.unit(n)
        }
        let origDirs = extraVerts.map { Self.unit(positions[$0] - p[j]) }
        let origRadii = extraVerts.map { v -> Double in
            let d = positions[v] - p[j]
            return (d * d).sum().squareRoot()
        }
        for _ in 0..<12 {
            if curQ.isSliverFree { break }
            var saved = [D3]()
            saved.reserveCapacity(extraVerts.count)
            for v in extraVerts { saved.append(positions[v]) }
            var nextLocal = extraVerts.map { positions[$0] - p[j] }
            for (ei, _) in extraVerts.enumerated() {
                if let et = eTwin, et[ei] < ei { continue }
                let nbs = adj[ei]
                guard !nbs.isEmpty else { continue }
                var avg = D3.zero
                for nb in nbs { avg += positions[nb] - p[j] }
                avg /= Double(nbs.count)
                let cur = nextLocal[ei]
                let rad = origRadii[ei]
                guard rad > 1e-12 else { continue }
                let dir = cur / rad
                let delta = avg - cur
                let tang = delta - dir * Self.dot(delta, dir)
                guard (tang * tang).sum().squareRoot() > 1e-9 * rad else { continue }
                var candDir = Self.unit(dir + tang * (0.25 / rad))
                if Self.dot(candDir, origDirs[ei]) < 0.96 {
                    let perp = Self.unit(candDir - origDirs[ei] * Self.dot(candDir, origDirs[ei]))
                    candDir = Self.unit(origDirs[ei] * 0.96 + perp * (1.0 - 0.96 * 0.96).squareRoot())
                }
                if let m = onPlaneMirror, let et = eTwin, et[ei] == ei {
                    let snapped = Self.unit(Self.snapDirToPlane(candDir, m))
                    if snapped != .zero { candDir = snapped }
                }
                let roomMargin = built.extraMargin ?? (isElliptical(j) ? 1.24 : 1.28)
                let room = planeRoom(j, built.rings, along: candDir, margin: roomMargin)
                guard room >= rad * 0.995 else { continue }
                nextLocal[ei] = candDir * rad
            }
            if let m = onPlaneMirror, let et = eTwin {
                for ei in extraVerts.indices where et[ei] < ei {
                    nextLocal[ei] = Self.mirrored(nextLocal[et[ei]], m)
                }
            }
            for (ei, v) in extraVerts.enumerated() { positions[v] = p[j] + nextLocal[ei] }
            var valid = true
            var newNormals: [D3] = []
            newNormals.reserveCapacity(hubFaces.count)
            for (fi, f) in hubFaces.enumerated() {
                var n = D3.zero
                for k in f.indices { n += Self.cross(positions[f[k]] - p[j], positions[f[(k + 1) % f.count]] - p[j]) }
                let nl = (n * n).sum().squareRoot()
                guard nl > 1e-14 else { valid = false; break }
                let un = n / nl
                if baseNormals[fi] != .zero && Self.dot(un, baseNormals[fi]) < 0.70 { valid = false; break }
                newNormals.append(un)
            }
            if !valid {
                for (ei, v) in extraVerts.enumerated() { positions[v] = saved[ei] }
                break
            }
            let nq = Self.hubQuality(faces: hubFaces, local: positions)
            let better = nq.sliverPenalty < curQ.sliverPenalty - 1e-4
                && nq.minAngle >= curQ.minAngle - 1e-4
                && nq.maxAspect <= max(curQ.maxAspect, HubQuality.targetAspect) + 1e-3
            if better {
                curQ = nq; baseNormals = newNormals
            } else {
                for (ei, v) in extraVerts.enumerated() { positions[v] = saved[ei] }
                break
            }
        }
    }
}
