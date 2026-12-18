import Foundation

// Fitting, exact local 2-level Catmull-Clark evaluation, and closed-form frustum
// intersection helpers used by `SkinMesher`.

/// Precomputed Catmull-Clark limit-point stencil in flat CSR form for fast, deterministic fitting.
struct SkinStencil {
    let n: Int
    let rowStart: [Int]
    let col: [Int]
    let weight: [Double]

    init(vertexCount n: Int, faces: [[Int]]) {
        self.n = n
        var vFaceCount = [Int](repeating: 0, count: n)
        for face in faces { for v in face { vFaceCount[v] += 1 } }
        var aroundStart = [Int](repeating: 0, count: n + 1)
        for v in 0..<n { aroundStart[v + 1] = aroundStart[v] + vFaceCount[v] }
        var around = [Int](repeating: 0, count: aroundStart[n])
        var fill = aroundStart
        for (f, face) in faces.enumerated() {
            for v in face { around[fill[v]] = f; fill[v] += 1 }
        }
        var rowStart = [Int](repeating: 0, count: n + 1)
        var col: [Int] = [], weight: [Double] = []
        col.reserveCapacity(n * 9); weight.reserveCapacity(n * 9)
        var acc: [(Int, Double)] = []
        for v in 0..<n {
            acc.removeAll(keepingCapacity: true)
            let f0 = aroundStart[v], f1 = aroundStart[v + 1]
            let m = f1 - f0
            guard m >= 3 else {
                col.append(v); weight.append(1.0); rowStart[v + 1] = col.count; continue
            }
            let md = Double(m), denom = 1.0 / (md * (md + 5.0))
            @inline(__always) func add(_ idx: Int, _ w: Double) {
                for i in acc.indices where acc[i].0 == idx { acc[i].1 += w; return }
                acc.append((idx, w))
            }
            add(v, (md * md - md) * denom)
            for fi in f0..<f1 {
                let face = faces[around[fi]], fc = face.count
                let share = 4.0 * denom / Double(fc)
                for k in 0..<fc {
                    let u = face[k]
                    add(u, share)
                    if u == v {
                        // Each undirected incident edge is seen twice across the two adjacent faces in a closed mesh,
                        // so add 1.0 * denom for each directed edge neighbour.
                        add(face[(k + 1) % fc], denom)
                        add(face[(k + fc - 1) % fc], denom)
                    }
                }
            }
            acc.sort { $0.0 < $1.0 }
            for (u, w) in acc { col.append(u); weight.append(w) }
            rowStart[v + 1] = col.count
        }
        self.rowStart = rowStart
        self.col = col
        self.weight = weight
    }

    func fit(_ x: inout [D3], scratch next: inout [D3], rays: [SkinMesher.Ray], size: Double) -> Bool {
        let tolSq = (1e-6 * size) * (1e-6 * size)
        let capSq = (10.0 * size) * (10.0 * size)
        return rowStart.withUnsafeBufferPointer { rs in
            col.withUnsafeBufferPointer { cs in
                weight.withUnsafeBufferPointer { ws in
                    rays.withUnsafeBufferPointer { rb in
                        for _ in 0..<400 {
                            var worstSq = 0.0
                            for v in 0..<n {
                                let ray = rb[v]
                                if ray.direction == .zero { next[v] = x[v]; continue }
                                var limit = D3.zero
                                let s = rs[v], e = rs[v + 1]
                                var i = s
                                while i < e {
                                    limit += x[cs[i]] * ws[i]
                                    i += 1
                                }
                                let target = ray.anchor + ray.direction * ray.distance
                                let miss = target - limit
                                if ray.slide {
                                    let along = (miss * ray.direction).sum()
                                    if ray.atLeast && along <= 0 { next[v] = x[v]; continue }
                                    let curD = ((x[v] - ray.anchor) * ray.direction).sum()
                                    let newD = min(ray.maxDist, max(ray.minDist, curD + along))
                                    let step = newD - curD
                                    next[v] = ray.anchor + ray.direction * newD
                                    let errSq = step * step
                                    if errSq > worstSq { worstSq = errSq }
                                } else {
                                    if ray.atLeast && (miss * ray.direction).sum() <= 0 { next[v] = x[v]; continue }
                                    let errSq = (miss * miss).sum()
                                    if errSq > worstSq { worstSq = errSq }
                                    next[v] = x[v] + miss
                                }
                            }
                            guard worstSq.isFinite && worstSq < capSq else { return false }
                            swap(&x, &next)
                            if worstSq < tolSq { break }
                        }
                        return true
                    }
                }
            }
        }
    }
}

/// Compact closed-manifold mesh topology used for exact local 2-level Catmull-Clark evaluation.
struct SkinTopo {
    let nV: Int, nF: Int, nE: Int, nC: Int
    let fStart: [Int]
    let fVerts: [Int]
    let fEdges: [Int]
    let cTwin: [Int]
    let eVertsA: [Int], eVertsB: [Int]
    let eFace0: [Int], eFace1: [Int]
    /// Corner indices of `a` and `b` in `f0` and `f1`.
    let eCA0: [Int], eCB0: [Int], eCA1: [Int], eCB1: [Int]
    let vFaceStart: [Int], vFaces: [Int], vCorner: [Int]
    let vEdgeStart: [Int], vEdges: [Int]

    init(vertexCount nV: Int, faces: [[Int]]) {
        self.nV = nV
        self.nF = faces.count
        var fStart = [Int](repeating: 0, count: nF + 1)
        for f in 0..<nF { fStart[f + 1] = fStart[f] + faces[f].count }
        let nC = fStart[nF]
        self.nC = nC
        var fVerts = [Int](repeating: 0, count: nC)
        var fEdges = [Int](repeating: -1, count: nC)
        var cTwin = [Int](repeating: -1, count: nC)
        var dirMap: [Int: Int] = [:]
        dirMap.reserveCapacity(nC)
        var vFaceCount = [Int](repeating: 0, count: nV)
        for f in 0..<nF {
            let face = faces[f], k = face.count, base = fStart[f]
            for i in 0..<k {
                let c = base + i, a = face[i], b = face[(i + 1) % k]
                fVerts[c] = a
                vFaceCount[a] += 1
                dirMap[a * nV + b] = c
            }
        }
        var eVertsA: [Int] = [], eVertsB: [Int] = []
        var eFace0: [Int] = [], eFace1: [Int] = []
        var eCA0: [Int] = [], eCB0: [Int] = [], eCA1: [Int] = [], eCB1: [Int] = []
        eVertsA.reserveCapacity(nC / 2); eVertsB.reserveCapacity(nC / 2)
        eFace0.reserveCapacity(nC / 2); eFace1.reserveCapacity(nC / 2)
        eCA0.reserveCapacity(nC / 2); eCB0.reserveCapacity(nC / 2); eCA1.reserveCapacity(nC / 2); eCB1.reserveCapacity(nC / 2)
        var cFace = [Int](repeating: 0, count: nC)
        var cNext = [Int](repeating: 0, count: nC)
        for f in 0..<nF {
            let s = fStart[f], e = fStart[f + 1]
            for c in s..<e { cFace[c] = f; cNext[c] = c + 1 == e ? s : c + 1 }
        }
        for c in 0..<nC {
            let a = fVerts[c], cn = cNext[c], b = fVerts[cn]
            if let tw = dirMap[b * nV + a] { cTwin[c] = tw }
            guard fEdges[c] < 0 else { continue }
            let e = eVertsA.count
            fEdges[c] = e
            let tw = cTwin[c]
            if tw >= 0 { fEdges[tw] = e }
            eVertsA.append(a); eVertsB.append(b)
            eFace0.append(cFace[c]); eFace1.append(tw >= 0 ? cFace[tw] : cFace[c])
            eCA0.append(c); eCB0.append(cn)
            if tw >= 0 { eCA1.append(cNext[tw]); eCB1.append(tw) }
            else { eCA1.append(c); eCB1.append(cn) }
        }
        let nE = eVertsA.count
        self.nE = nE
        var vFaceStart = [Int](repeating: 0, count: nV + 1)
        for v in 0..<nV { vFaceStart[v + 1] = vFaceStart[v] + vFaceCount[v] }
        var vFaces = [Int](repeating: 0, count: nC)
        var vCorner = [Int](repeating: 0, count: nC)
        var fill = vFaceStart
        for c in 0..<nC {
            let v = fVerts[c]
            vFaces[fill[v]] = cFace[c]
            vCorner[fill[v]] = c
            fill[v] += 1
        }
        var vEdgeCount = [Int](repeating: 0, count: nV)
        for e in 0..<nE { vEdgeCount[eVertsA[e]] += 1; vEdgeCount[eVertsB[e]] += 1 }
        var vEdgeStart = [Int](repeating: 0, count: nV + 1)
        for v in 0..<nV { vEdgeStart[v + 1] = vEdgeStart[v] + vEdgeCount[v] }
        var vEdges = [Int](repeating: 0, count: vEdgeStart[nV])
        var efill = vEdgeStart
        for e in 0..<nE {
            let a = eVertsA[e], b = eVertsB[e]
            vEdges[efill[a]] = e; efill[a] += 1
            vEdges[efill[b]] = e; efill[b] += 1
        }
        self.fStart = fStart; self.fVerts = fVerts; self.fEdges = fEdges; self.cTwin = cTwin
        self.eVertsA = eVertsA; self.eVertsB = eVertsB; self.eFace0 = eFace0; self.eFace1 = eFace1
        self.eCA0 = eCA0; self.eCB0 = eCB0; self.eCA1 = eCA1; self.eCB1 = eCB1
        self.vFaceStart = vFaceStart; self.vFaces = vFaces; self.vCorner = vCorner
        self.vEdgeStart = vEdgeStart; self.vEdges = vEdges
    }
}

/// Evaluates the exact twice-subdivided Catmull-Clark surface on selected level-0 faces using
/// generation-stamped caches, with zero `PolyMesh` or BVH construction.
struct SkinLocalSubdiv {
    let topo: SkinTopo
    var gen: Int = 0
    var f1: [D3], f1Gen: [Int]
    var e1: [D3], e1Gen: [Int]
    var v1: [D3], v1Gen: [Int]
    var f2: [D3], f2Gen: [Int]
    var v2v: [D3], v2vGen: [Int]
    var v2e: [D3], v2eGen: [Int]
    var v2f: [D3], v2fGen: [Int]
    private var triBuf: [(D3, Double)] = []

    init(topo: SkinTopo) {
        self.topo = topo
        f1 = [D3](repeating: .zero, count: topo.nF); f1Gen = [Int](repeating: 0, count: topo.nF)
        e1 = [D3](repeating: .zero, count: topo.nE); e1Gen = [Int](repeating: 0, count: topo.nE)
        v1 = [D3](repeating: .zero, count: topo.nV); v1Gen = [Int](repeating: 0, count: topo.nV)
        f2 = [D3](repeating: .zero, count: topo.nC); f2Gen = [Int](repeating: 0, count: topo.nC)
        v2v = [D3](repeating: .zero, count: topo.nV); v2vGen = [Int](repeating: 0, count: topo.nV)
        v2e = [D3](repeating: .zero, count: topo.nE); v2eGen = [Int](repeating: 0, count: topo.nE)
        v2f = [D3](repeating: .zero, count: topo.nF); v2fGen = [Int](repeating: 0, count: topo.nF)
        triBuf.reserveCapacity(64)
    }

    mutating func beginRound() { gen &+= 1; if gen == 0 { gen = 1 } }

    @inline(__always) private mutating func getF1(_ f: Int, _ pos: [D3]) -> D3 {
        if f1Gen[f] == gen { return f1[f] }
        let s = topo.fStart[f], e = topo.fStart[f + 1]
        var sum = D3.zero
        for c in s..<e { sum += pos[topo.fVerts[c]] }
        let val = sum / Double(e - s)
        f1[f] = val; f1Gen[f] = gen
        return val
    }

    @inline(__always) private mutating func getE1(_ e: Int, _ pos: [D3]) -> D3 {
        if e1Gen[e] == gen { return e1[e] }
        let val = (pos[topo.eVertsA[e]] + pos[topo.eVertsB[e]] + getF1(topo.eFace0[e], pos) + getF1(topo.eFace1[e], pos)) * 0.25
        e1[e] = val; e1Gen[e] = gen
        return val
    }

    @inline(__always) private mutating func getV1(_ v: Int, _ pos: [D3]) -> D3 {
        if v1Gen[v] == gen { return v1[v] }
        let fs = topo.vFaceStart[v], fe = topo.vFaceStart[v + 1]
        let es = topo.vEdgeStart[v], ee = topo.vEdgeStart[v + 1]
        let nf = Double(fe - fs), ne = Double(ee - es)
        guard ne > 0 else { v1[v] = pos[v]; v1Gen[v] = gen; return pos[v] }
        var q = D3.zero
        for i in fs..<fe { q += getF1(topo.vFaces[i], pos) }
        q /= nf
        var r = D3.zero
        for i in es..<ee {
            let e = topo.vEdges[i]
            r += (pos[topo.eVertsA[e]] + pos[topo.eVertsB[e]]) * 0.5
        }
        r /= ne
        let val = (q + 2.0 * r + (ne - 3.0) * pos[v]) / ne
        v1[v] = val; v1Gen[v] = gen
        return val
    }

    @inline(__always) private func cornerPrev(_ c: Int, face f: Int) -> Int {
        c == topo.fStart[f] ? topo.fStart[f + 1] - 1 : c - 1
    }

    @inline(__always) private func cornerNext(_ c: Int, face f: Int) -> Int {
        c + 1 == topo.fStart[f + 1] ? topo.fStart[f] : c + 1
    }

    @inline(__always) private mutating func getF2(_ c: Int, face f: Int, _ pos: [D3]) -> D3 {
        if f2Gen[c] == gen { return f2[c] }
        let cp = cornerPrev(c, face: f)
        let val = (getV1(topo.fVerts[c], pos) + getE1(topo.fEdges[c], pos) + getF1(f, pos) + getE1(topo.fEdges[cp], pos)) * 0.25
        f2[c] = val; f2Gen[c] = gen
        return val
    }

    private mutating func getV2V(_ v: Int, _ pos: [D3]) -> D3 {
        if v2vGen[v] == gen { return v2v[v] }
        let p0 = getV1(v, pos)
        let fs = topo.vFaceStart[v], fe = topo.vFaceStart[v + 1]
        let es = topo.vEdgeStart[v], ee = topo.vEdgeStart[v + 1]
        let m = Double(fe - fs)
        var q = D3.zero
        for i in fs..<fe { q += getF2(topo.vCorner[i], face: topo.vFaces[i], pos) }
        q /= m
        var r = D3.zero
        for i in es..<ee { r += (p0 + getE1(topo.vEdges[i], pos)) * 0.5 }
        r /= Double(ee - es)
        let val = (q + 2.0 * r + (m - 3.0) * p0) / m
        v2v[v] = val; v2vGen[v] = gen
        return val
    }

    private mutating func getV2E(_ e: Int, _ pos: [D3]) -> D3 {
        if v2eGen[e] == gen { return v2e[e] }
        let p0 = getE1(e, pos)
        let f0 = topo.eFace0[e], f1 = topo.eFace1[e]
        let q = (getF2(topo.eCA0[e], face: f0, pos) + getF2(topo.eCB0[e], face: f0, pos)
                 + getF2(topo.eCA1[e], face: f1, pos) + getF2(topo.eCB1[e], face: f1, pos)) * 0.25
        let r = (p0 * 4.0 + getV1(topo.eVertsA[e], pos) + getV1(topo.eVertsB[e], pos)
                 + getF1(f0, pos) + getF1(f1, pos)) * 0.125
        let val = (q + 2.0 * r + p0) * 0.25
        v2e[e] = val; v2eGen[e] = gen
        return val
    }

    private mutating func getV2F(_ f: Int, _ pos: [D3]) -> D3 {
        if v2fGen[f] == gen { return v2f[f] }
        let p0 = getF1(f, pos)
        let s = topo.fStart[f], e = topo.fStart[f + 1], k = Double(e - s)
        var q = D3.zero, r = D3.zero
        for c in s..<e {
            q += getF2(c, face: f, pos)
            r += (p0 + getE1(topo.fEdges[c], pos)) * 0.5
        }
        q /= k; r /= k
        let val = (q + 2.0 * r + (k - 3.0) * p0) / k
        v2f[f] = val; v2fGen[f] = gen
        return val
    }

    mutating func closestFace(to query: D3, face f: Int, positions pos: [D3]) -> (position: D3, distanceSq: Double) {
        var bestSq = Double.infinity, bestPos = D3.zero
        @inline(__always) func checkTri(_ a: D3, _ b: D3, _ c: D3) {
            let (q, dSq) = Self.closestTriSq(query, a, b, c)
            if dSq < bestSq { bestSq = dSq; bestPos = q }
        }
        let s = topo.fStart[f], e = topo.fStart[f + 1]
        let vf = getV2F(f, pos)
        let pF1 = getF1(f, pos)
        for c in s..<e {
            let cn = c + 1 == e ? s : c + 1
            let cp = c == s ? e - 1 : c - 1
            let v = topo.fVerts[c], ec = topo.fEdges[c], ep = topo.fEdges[cp]
            let p00 = getV2V(v, pos)
            let p20 = getV2E(ec, pos)
            let p22 = vf
            let p02 = getV2E(ep, pos)
            let p11 = getF2(c, face: f, pos)
            let pV1 = getV1(v, pos), pEc1 = getE1(ec, pos), pEp1 = getE1(ep, pos)
            let twc = topo.cTwin[c], twp = topo.cTwin[cp]
            let fc = topo.eFace0[ec] == f ? topo.eFace1[ec] : topo.eFace0[ec]
            let fp = topo.eFace0[ep] == f ? topo.eFace1[ep] : topo.eFace0[ep]
            let f2cTwin = twc >= 0 ? getF2(cornerNext(twc, face: fc), face: fc, pos) : p11
            let f2pTwin = twp >= 0 ? getF2(twp, face: fp, pos) : p11
            let p10 = (pV1 + pEc1 + p11 + f2cTwin) * 0.25
            let p21 = (pEc1 + pF1 + p11 + getF2(cn, face: f, pos)) * 0.25
            let p12 = (pF1 + pEp1 + p11 + getF2(cp, face: f, pos)) * 0.25
            let p01 = (pEp1 + pV1 + p11 + f2pTwin) * 0.25
            checkTri(p00, p10, p11); checkTri(p00, p11, p01)
            checkTri(p10, p20, p21); checkTri(p10, p21, p11)
            checkTri(p11, p21, p22); checkTri(p11, p22, p12)
            checkTri(p01, p11, p12); checkTri(p01, p12, p02)
        }
        return (bestPos, bestSq)
    }

    /// Appends every level-2 sub-triangle closest point on `face` whose distance is within
    /// `1 + band` of the face's minimum distance, avoiding floating-point tie-breaks when a
    /// face straddles a symmetry plane of an unmirrored planar graph.
    @discardableResult
    mutating func closestFaceHits(
        to query: D3, face f: Int, positions pos: [D3], band: Double,
        into out: inout [(position: D3, distanceSq: Double)]
    ) -> Double {
        triBuf.removeAll(keepingCapacity: true)
        var bestSq = Double.infinity
        @inline(__always) func checkTri(_ a: D3, _ b: D3, _ c: D3) {
            let (q, dSq) = Self.closestTriSq(query, a, b, c)
            if dSq < bestSq { bestSq = dSq }
            triBuf.append((q, dSq))
        }
        let s = topo.fStart[f], e = topo.fStart[f + 1]
        let vf = getV2F(f, pos)
        let pF1 = getF1(f, pos)
        for c in s..<e {
            let cn = c + 1 == e ? s : c + 1
            let cp = c == s ? e - 1 : c - 1
            let v = topo.fVerts[c], ec = topo.fEdges[c], ep = topo.fEdges[cp]
            let p00 = getV2V(v, pos)
            let p20 = getV2E(ec, pos)
            let p22 = vf
            let p02 = getV2E(ep, pos)
            let p11 = getF2(c, face: f, pos)
            let pV1 = getV1(v, pos), pEc1 = getE1(ec, pos), pEp1 = getE1(ep, pos)
            let twc = topo.cTwin[c], twp = topo.cTwin[cp]
            let fc = topo.eFace0[ec] == f ? topo.eFace1[ec] : topo.eFace0[ec]
            let fp = topo.eFace0[ep] == f ? topo.eFace1[ep] : topo.eFace0[ep]
            let f2cTwin = twc >= 0 ? getF2(cornerNext(twc, face: fc), face: fc, pos) : p11
            let f2pTwin = twp >= 0 ? getF2(twp, face: fp, pos) : p11
            let p10 = (pV1 + pEc1 + p11 + f2cTwin) * 0.25
            let p21 = (pEc1 + pF1 + p11 + getF2(cn, face: f, pos)) * 0.25
            let p12 = (pF1 + pEp1 + p11 + getF2(cp, face: f, pos)) * 0.25
            let p01 = (pEp1 + pV1 + p11 + f2pTwin) * 0.25
            checkTri(p00, p10, p11); checkTri(p00, p11, p01)
            checkTri(p10, p20, p21); checkTri(p10, p21, p11)
            checkTri(p11, p21, p22); checkTri(p11, p22, p12)
            checkTri(p01, p11, p12); checkTri(p01, p12, p02)
        }
        guard bestSq.isFinite else { return bestSq }
        let limit = bestSq * (1.0 + band) * (1.0 + band)
        for hit in triBuf where hit.1 <= limit { out.append((position: hit.0, distanceSq: hit.1)) }
        return bestSq
    }

    mutating func closest(to query: D3, faces: [Int], positions pos: [D3]) -> (position: D3, distance: Double)? {
        var bestSq = Double.infinity, bestPos = D3.zero
        for f in faces {
            let (q, dSq) = closestFace(to: query, face: f, positions: pos)
            if dSq < bestSq { bestSq = dSq; bestPos = q }
        }
        return bestSq.isFinite ? (bestPos, bestSq.squareRoot()) : nil
    }

    @inline(__always) static func closestTriSq(_ p: D3, _ a: D3, _ b: D3, _ c: D3) -> (D3, Double) {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = (ab * ap).sum(), d2 = (ac * ap).sum()
        if d1 <= 0 && d2 <= 0 { let d = p - a; return (a, (d * d).sum()) }
        let bp = p - b
        let d3 = (ab * bp).sum(), d4 = (ac * bp).sum()
        if d3 >= 0 && d4 <= d3 { let d = p - b; return (b, (d * d).sum()) }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 {
            let v = d1 / (d1 - d3); let q = a + ab * v; let d = p - q; return (q, (d * d).sum())
        }
        let cp = p - c
        let d5 = (ab * cp).sum(), d6 = (ac * cp).sum()
        if d6 >= 0 && d5 <= d6 { let d = p - c; return (c, (d * d).sum()) }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 {
            let w = d2 / (d2 - d6); let q = a + ac * w; let d = p - q; return (q, (d * d).sum())
        }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
            let w = (d4 - d3) / ((d4 - d3) + (d5 - d6)); let q = b + (c - b) * w; let d = p - q; return (q, (d * d).sum())
        }
        let denom = 1.0 / (va + vb + vc)
        let q = a + ab * (vb * denom) + ac * (vc * denom)
        let d = p - q
        return (q, (d * d).sum())
    }
}

/// A ball, or the frustum between two balls on a link, cut square at both ends.
struct SkinShape {
    let a: D3, ra: Double, b: D3, rb: Double

    init(_ a: D3, _ ra: Double, _ b: D3, _ rb: Double) {
        (self.a, self.ra, self.b, self.rb) = (a, ra, b, rb)
    }

    static func exit(_ shapes: [SkinShape], from origin: D3, along direction: D3) -> Double? {
        var spans: [(Double, Double)] = []
        spans.reserveCapacity(shapes.count)
        for s in shapes { if let sp = s.span(from: origin, along: direction) { spans.append(sp) } }
        spans.sort { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }
        var end = 0.0
        for (enter, leave) in spans {
            guard enter <= end + 1e-12 else { break }
            end = max(end, leave)
        }
        return end > 0 ? end : nil
    }

    /// Exact closed-form part of ray `o + t * d` (`t >= 0`) inside this sphere or frustum.
    func span(from o: D3, along d: D3) -> (Double, Double)? {
        let axis = b - a, length = (axis * axis).sum().squareRoot()
        let w = o - a
        if length < 1e-12 {
            let half = SkinMesher.dot(w, d), c = SkinMesher.dot(w, w) - ra * ra, disc = half * half - c
            guard disc >= 0 else { return nil }
            let root = disc.squareRoot(), leave = -half + root
            guard leave > 0 else { return nil }
            return (max(-half - root, 0), leave)
        }
        let u = axis / length, slope = (rb - ra) / length
        let s0 = SkinMesher.dot(w, u), ds = SkinMesher.dot(d, u)
        var low = 0.0, high = Double.infinity
        if abs(ds) < 1e-12 {
            guard s0 >= 0 && s0 <= length else { return nil }
        } else {
            let t0 = -s0 / ds, t1 = (length - s0) / ds
            low = max(low, min(t0, t1))
            high = min(high, max(t0, t1))
        }
        guard low <= high else { return nil }
        let wp = w - u * s0, dp = d - u * ds
        let r0 = ra + slope * s0, dr = slope * ds
        let A = SkinMesher.dot(dp, dp) - dr * dr
        let B = SkinMesher.dot(wp, dp) - r0 * dr
        let C = SkinMesher.dot(wp, wp) - r0 * r0
        let eps = 1e-18 * max(1.0, ra * ra + rb * rb)
        if abs(A) <= eps {
            if abs(B) <= eps {
                return (C <= 0 && high.isFinite) ? (low, high) : nil
            }
            let tRoot = -C / (2.0 * B)
            if B > 0 { high = min(high, tRoot) } else { low = max(low, tRoot) }
        } else {
            let disc = B * B - A * C
            if A > 0 {
                guard disc >= 0 else { return nil }
                let sq = disc.squareRoot()
                low = max(low, (-B - sq) / A)
                high = min(high, (-B + sq) / A)
            } else if disc > 0 {
                // Single positive-radius nappe of the double cone is convex, so [low, high] lies
                // strictly on one side of the apex tApex = -r0 / dr.
                let sq = disc.squareRoot()
                let t1 = (-B + sq) / A, t2 = (-B - sq) / A // t1 <= t2 since A < 0
                let tApex = -r0 / dr
                if high <= tApex { high = min(high, t1) } else { low = max(low, t2) }
            }
        }
        guard low <= high && high.isFinite else { return nil }
        return (low, high)
    }
}
