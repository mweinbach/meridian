import Foundation

/// Result of reversing one Catmull-Clark subdivision step on an all-quad mesh.
struct UnsubdivideStep: Sendable {
    let coarse: PolyMesh
    /// Dense vertex index (`V`) for each coarse vertex `0..<coarse.vertexCount`.
    let vertexMap: [Int]
    /// Dense vertex index (`F`) for each coarse face `0..<coarse.faceCount`.
    let faceMap: [Int]
    /// Dense vertex index (`E`) for each coarse edge `0..<coarse.edgeCount`.
    let edgeMap: [Int]
}

extension PolyMesh {
    /// Reverse one level of Catmull-Clark subdivision on an all-quad mesh.
    /// Each connected shell is solved independently by two-coloring its vertices
    /// into `{V, F}` and `{E}` and then two-coloring `{V, F}` across quad diagonals
    /// into original vertices `V` and face centers `F`. Triangles and n-gons in the
    /// original cage are recovered automatically.
    public func unsubdivided() throws -> PolyMesh {
        try unsubdividedStep().coarse
    }

    func unsubdividedStep() throws -> UnsubdivideStep {
        guard faceCount > 0 else { throw ModelingError("An empty mesh cannot be unsubdivided") }
        for f in 0..<faceCount {
            guard face(f).count == 4 else {
                throw ModelingError("Only an all-quad mesh can be unsubdivided; face \(f) has \(face(f).count) sides")
            }
        }
        let n = vertexCount, m = faceCount

        // Group faces into connected shells (in ascending order of first face).
        let faceShell = shells()
        let shellCount = (faceShell.max() ?? -1) + 1
        var shellFaces = [[Int]](repeating: [], count: shellCount)
        for f in 0..<m { shellFaces[faceShell[f]].append(f) }

        var allV: [Int] = []
        var allF: [Int] = []
        var allCoarseFaces: [[Int]] = []
        var allCoarseUVs: [[V2]] = []
        var allCoarseParts: [Int] = []
        var denseVToCoarse = [Int](repeating: -1, count: n)
        var denseEdgeToE: [EdgeKey: Int] = [:]

        var vertexVisited = [Int8](repeating: -1, count: n)
        var subVisited = [Int8](repeating: -1, count: n)
        var isVGlobal = [Bool](repeating: false, count: n)
        var isFGlobal = [Bool](repeating: false, count: n)
        var isEGlobal = [Bool](repeating: false, count: n)
        var valence = [Int](repeating: 0, count: n)
        var border = [Bool](repeating: false, count: n)
        for v in 0..<n where vertexCorners[v] >= 0 {
            valence[v] = vertexEdges(v).count
            border[v] = isBoundary(vertex: v)
        }

        struct Candidate {
            let vList: [Int]
            let fList: [Int]
            let eList: [Int]
            let faces: [[Int]]
            let uvs: [[V2]]
            let parts: [Int]
            let edges: [(Int, Int, Int)] // (coarseA, coarseB, denseE)
            let quadPenalty: Int
            let residual: Double
            let firstV: Int
        }

        for s in 0..<shellCount {
            let sFaces = shellFaces[s]
            var sVerts: [Int] = []
            var seen = Set<Int>()
            for f in sFaces {
                for h in face(f) {
                    let v = corners[h]
                    if seen.insert(v).inserted { sVerts.append(v) }
                }
            }
            sVerts.sort()
            guard sVerts.count >= 5 else {
                throw ModelingError("The mesh cannot be unsubdivided: its quads do not form a subdivision grid")
            }

            // 1. Two-color the shell's vertices into color 0 and color 1.
            var queue: [Int] = [sVerts[0]], head = 0
            vertexVisited[sVerts[0]] = 0
            while head < queue.count {
                let v = queue[head]; head += 1
                let nextColor: Int8 = 1 - vertexVisited[v]
                for u in neighbors(v) {
                    if vertexVisited[u] < 0 {
                        vertexVisited[u] = nextColor
                        queue.append(u)
                    } else if vertexVisited[u] != nextColor {
                        throw ModelingError("The mesh cannot be unsubdivided: its quads do not form a subdivision grid")
                    }
                }
            }

            var best: Candidate?
            for bColor: Int8 in [0, 1] {
                let aColor: Int8 = 1 - bColor
                var aVerts: [Int] = [], bVerts: [Int] = []
                var bValid = true
                for v in sVerts {
                    if vertexVisited[v] == bColor {
                        let expected = border[v] ? 3 : 4
                        if valence[v] != expected { bValid = false; break }
                        bVerts.append(v)
                    } else {
                        aVerts.append(v)
                    }
                }
                guard bValid, !aVerts.isEmpty, !bVerts.isEmpty else { continue }

                // 2. Two-color A across quad diagonals into sub-color 0 and 1.
                for v in aVerts { subVisited[v] = -1 }
                var diagOK = true
                for seed in aVerts where subVisited[seed] < 0 && diagOK {
                    subVisited[seed] = 0
                    var dq = [seed], dh = 0
                    while dh < dq.count && diagOK {
                        let v = dq[dh]; dh += 1
                        let nc: Int8 = 1 - subVisited[v]
                        for h in outgoing(v) {
                            let opp = corners[next(next(h))]
                            if subVisited[opp] < 0 {
                                subVisited[opp] = nc
                                dq.append(opp)
                            } else if subVisited[opp] != nc {
                                diagOK = false
                                break
                            }
                        }
                    }
                }
                guard diagOK else { continue }

                for vSub: Int8 in [0, 1] {
                    var vList: [Int] = [], fList: [Int] = []
                    var ok = true
                    for v in aVerts {
                        if subVisited[v] == vSub {
                            vList.append(v)
                        } else {
                            // Every face center must be strictly interior with at least 3 incident quads.
                            if border[v] || valence[v] < 3 { ok = false; break }
                            fList.append(v)
                        }
                    }
                    guard ok, vList.count >= 3, !fList.isEmpty else { continue }

                    // Every E vertex must have exactly 2 V neighbors and (1 border / 2 interior) F neighbors.
                    for e in bVerts {
                        var vc = 0, fc = 0
                        for u in neighbors(e) {
                            if vertexVisited[u] != aColor { ok = false; break }
                            if subVisited[u] == vSub { vc += 1 } else { fc += 1 }
                        }
                        if !ok || vc != 2 || fc != (border[e] ? 1 : 2) { ok = false; break }
                    }
                    guard ok else { continue }

                    var localV = [Int: Int](minimumCapacity: vList.count)
                    for (i, v) in vList.enumerated() { localV[v] = i }
                    var cFaces: [[Int]] = [], cUVs: [[V2]] = [], cParts: [Int] = []
                    var cEdges: [(Int, Int, Int)] = []
                    var edgeUse: [UInt64: Int] = [:]
                    var usedV = [Bool](repeating: false, count: vList.count)
                    var coveredQuads = 0, penalty = 0
                    cFaces.reserveCapacity(fList.count)
                    cUVs.reserveCapacity(fList.count)
                    cParts.reserveCapacity(fList.count)

                    for fv in fList {
                        let fan = outgoing(fv)
                        guard fan.count >= 3 else { ok = false; break }
                        coveredQuads += fan.count
                        penalty += abs(fan.count - 4)
                        var ringV: [Int] = [], ringUV: [V2] = [], ringE: [Int] = []
                        ringV.reserveCapacity(fan.count)
                        ringUV.reserveCapacity(fan.count)
                        ringE.reserveCapacity(fan.count)
                        for h in fan {
                            let vCorner = next(next(h))
                            let dv = corners[vCorner]
                            guard let cv = localV[dv], !ringV.contains(cv) else { ok = false; break }
                            ringV.append(cv)
                            ringUV.append(uvs[vCorner])
                            ringE.append(corners[prev(h)])
                            usedV[cv] = true
                        }
                        guard ok else { break }
                        for i in 0..<ringV.count {
                            let a = ringV[i], b = ringV[(i + 1) % ringV.count]
                            let ek = UInt64(UInt32(min(a, b))) << 32 | UInt64(UInt32(max(a, b)))
                            let count = (edgeUse[ek] ?? 0) + 1
                            if count > 2 { ok = false; break }
                            edgeUse[ek] = count
                            cEdges.append((a, b, ringE[i]))
                        }
                        guard ok else { break }
                        cFaces.append(ringV)
                        cUVs.append(ringUV)
                        cParts.append(parts[cornerFaces[fan[0]]])
                    }
                    guard ok, coveredQuads == sFaces.count, usedV.allSatisfy({ $0 }) else { continue }

                    // Verify PolyBuilder accepts the coarse shell topology.
                    let cPos = vList.map { positions[$0] }
                    var builder = PolyBuilder(positions: cPos)
                    for i in cFaces.indices { builder.face(cFaces[i], cUVs[i], part: cParts[i]) }
                    guard (try? builder.build(keepingUnused: false)) != nil else { continue }

                    // Score geometric alignment with Catmull-Clark face centers.
                    var res = 0.0
                    for (i, fv) in fList.enumerated() {
                        var mid = D3.zero
                        for cv in cFaces[i] { mid += D3(cPos[cv]) }
                        mid /= Double(cFaces[i].count)
                        let d = mid - D3(positions[fv])
                        res += multiresDot(d, d)
                    }
                    let cand = Candidate(vList: vList, fList: fList, eList: bVerts,
                                         faces: cFaces, uvs: cUVs, parts: cParts, edges: cEdges,
                                         quadPenalty: penalty, residual: res, firstV: vList[0])
                    if let cur = best {
                        let better = cand.quadPenalty < cur.quadPenalty
                            || (cand.quadPenalty == cur.quadPenalty && cand.residual < cur.residual * (1 - 1e-6))
                            || (cand.quadPenalty == cur.quadPenalty && abs(cand.residual - cur.residual) <= max(1e-18, cur.residual * 1e-6) && cand.firstV < cur.firstV)
                        if better { best = cand }
                    } else {
                        best = cand
                    }
                }
            }

            guard let chosen = best else {
                throw ModelingError("The mesh cannot be unsubdivided: its quads do not form a subdivision grid")
            }
            let base = allV.count
            for (i, dv) in chosen.vList.enumerated() {
                denseVToCoarse[dv] = base + i
                allV.append(dv)
                isVGlobal[dv] = true
            }
            for fv in chosen.fList { allF.append(fv); isFGlobal[fv] = true }
            for ev in chosen.eList { isEGlobal[ev] = true }
            for i in chosen.faces.indices {
                allCoarseFaces.append(chosen.faces[i].map { base + $0 })
                allCoarseUVs.append(chosen.uvs[i])
                allCoarseParts.append(chosen.parts[i])
            }
            for (a, b, de) in chosen.edges {
                denseEdgeToE[EdgeKey(base + a, base + b)] = de
            }
        }
        _ = (isVGlobal, isFGlobal, isEGlobal)

        // Assemble the combined coarse PolyMesh and fit positions with 1-step Catmull-Clark inversion.
        var builder = PolyBuilder(positions: allV.map { positions[$0] })
        for i in allCoarseFaces.indices {
            builder.face(allCoarseFaces[i], allCoarseUVs[i], part: allCoarseParts[i])
        }
        // Preserve full creases where both child half-edges were infinitely creased.
        let hasCreases = creases.contains { $0 >= 1 }
        var coarse = try builder.build(keepingUnused: false)
        if hasCreases {
            var cb = PolyBuilder(coarse, faces: true)
            for ce in 0..<coarse.edgeCount {
                let (ca, cbv) = coarse.edgeVertices(ce)
                guard let de = denseEdgeToE[EdgeKey(ca, cbv)] else { continue }
                let va = allV[ca], vb = allV[cbv]
                func edgeCrease(_ u: Int, _ w: Int) -> Float {
                    for e in vertexEdges(u) {
                        let (x, y) = edgeVertices(e)
                        if (x == u && y == w) || (x == w && y == u) { return creases[e] }
                    }
                    return 0
                }
                if edgeCrease(va, de) >= 1 && edgeCrease(vb, de) >= 1 {
                    var fl = cb.flag(ca, cbv)
                    fl.crease = 1
                    cb.setFlag(ca, cbv, fl)
                }
            }
            coarse = try cb.build(keepingUnused: false)
        }

        let target = allV.map { D3(positions[$0]) }
        let fitted = MultiresSculpt.fitCageDelta(cage: coarse, target: target, oneStep: true).map { V3($0) }
        if fitted.allSatisfy(PolyBuilder.valid) {
            coarse = try coarse.moving(fitted)
        }

        var edgeMap = [Int](repeating: 0, count: coarse.edgeCount)
        for ce in 0..<coarse.edgeCount {
            let (ca, cbv) = coarse.edgeVertices(ce)
            edgeMap[ce] = denseEdgeToE[EdgeKey(ca, cbv)] ?? 0
        }
        return UnsubdivideStep(coarse: coarse, vertexMap: allV, faceMap: allF, edgeMap: edgeMap)
    }
}

extension MultiresSculpt {
    /// Recover a multiresolution sculpt from a dense quad `PolyMesh` by reversing `levels`
    /// Catmull-Clark subdivisions. The original surface is preserved at `maxLevel` via
    /// tangent-space displacements.
    public static func unsubdivided(_ mesh: PolyMesh, levels: Int = 1) throws -> MultiresSculpt {
        guard (1...maximumLevel).contains(levels) else {
            throw ModelingError("unsubdivide count must be 1...\(maximumLevel), not \(levels)")
        }
        var result = try MultiresSculpt(cage: mesh, levels: 0)
        try result.unsubdivide(levels: levels)
        return result
    }

    /// Recover a multiresolution sculpt from a dense quad `Sculpt`, keeping its masks and face groups.
    public static func unsubdivided(_ sculpt: Sculpt, levels: Int = 1) throws -> MultiresSculpt {
        guard (1...maximumLevel).contains(levels) else {
            throw ModelingError("unsubdivide count must be 1...\(maximumLevel), not \(levels)")
        }
        let poly = try sculpt.polyMesh()
        var result = try MultiresSculpt(cage: poly, levels: 0)
        // Copy masks and face groups from `sculpt` into level 0 (mapped through BFS order).
        let mapV = result.hierarchy.sculptToCage
        let zeroM = zeroMaskPage
        var mPages = SculptPages<Float>(count: mapV.count, shared: zeroM)
        for p in 0..<mPages.pages.count {
            var page: SculptPages<Float>.Page?
            for v in mPages.range(p) {
                let w = sculpt.mask(Int(mapV[v]))
                if w != 0 {
                    if page == nil { page = SculptPages<Float>.Page(0) }
                    page!.base[v & 255] = w
                }
            }
            if let page { mPages.replace(p, with: page) }
        }
        let mapF = result.hierarchy.level0FaceToCage
        let zeroG = zeroGroupPage
        var gPages = SculptPages<Int32>(count: mapF.count, shared: zeroG)
        for p in 0..<gPages.pages.count {
            var page: SculptPages<Int32>.Page?
            for f in gPages.range(p) {
                let g = sculpt.group(Int(mapF[f]))
                if g != 0 {
                    if page == nil { page = SculptPages<Int32>.Page(0) }
                    page!.base[f & 255] = g
                }
            }
            if let page { gPages.replace(p, with: page) }
        }
        result.masks = mPages
        result.groups = gPages
        result.maskLevel = 0
        result.groupLevel = 0
        result.cache = MultiresCache()
        result.digests = MultiresDigests()
        try result.unsubdivide(levels: levels)
        return result
    }

    /// Reconstruct `levels` coarser cage level(s) below level 0, incrementing `maxLevel` and
    /// `activeLevel` and encoding the old cage as level 1's tangent-space displacement so no detail is lost.
    public mutating func unsubdivide(levels: Int = 1) throws {
        guard (1...Self.maximumLevel).contains(levels) else {
            throw ModelingError("unsubdivide count must be 1...\(Self.maximumLevel), not \(levels)")
        }
        guard maxLevel + levels <= Self.maximumLevel else {
            throw ModelingError("Unsubdividing \(levels) more would exceed \(Self.maximumLevel) levels; this already has \(maxLevel)")
        }
        var working = self
        for _ in 0..<levels {
            try working.unsubdivideOnce()
        }
        self = working
    }

    private mutating func unsubdivideOnce() throws {
        let step = try cage.unsubdividedStep()
        let oldMax = maxLevel
        // Evaluate all existing levels' positions before rebuilding hierarchy.
        var oldPositions: [SculptPages<V4>] = []
        for k in 0...oldMax { oldPositions.append(try evaluatePositions(at: k)) }

        let newHierarchy = try MultiresHierarchy(cage: step.coarse)
        let newL1 = try newHierarchy.level(1)

        // Build vertex bijection from newHierarchy[1] -> oldHierarchy[0] (used cage vertices).
        let vMap1 = SculptArray<Int32>(count: newL1.topology.vertexCount, -1)
        for sv in 0..<newHierarchy.sculptToCage.count {
            let cv = Int(newHierarchy.sculptToCage[sv])
            let oldCageV = step.vertexMap[cv]
            vMap1.base[Int(newL1.fromParentVertex[sv])] = hierarchy.cageToSculpt[oldCageV]
        }
        for ce in 0..<step.coarse.edgeCount {
            vMap1.base[Int(newL1.fromParentEdge[ce])] = hierarchy.cageToSculpt[step.edgeMap[ce]]
        }
        for cf in 0..<step.coarse.faceCount {
            vMap1.base[Int(newL1.fromParentFace[cf])] = hierarchy.cageToSculpt[step.faceMap[cf]]
        }
        let fMap1 = Self.matchFaces(newTopology: newL1.topology, oldTopology: hierarchy.level0, vMap: vMap1)

        // Propagate bijections up to newHierarchy[oldMax + 1] -> oldHierarchy[oldMax].
        var vMaps: [SculptArray<Int32>] = [SculptArray<Int32>([]), vMap1]
        var fMaps: [SculptArray<Int32>] = [SculptArray<Int32>([]), fMap1]
        if oldMax > 0 {
            for j in 2...(oldMax + 1) {
                let nl = try newHierarchy.level(j), ol = try hierarchy.level(j - 1)
                let prevV = vMaps[j - 1], prevF = fMaps[j - 1]
                let vMap = SculptArray<Int32>(count: nl.topology.vertexCount, -1)
                for nv in 0..<nl.fromParentVertex.count {
                    vMap.base[Int(nl.fromParentVertex[nv])] = ol.fromParentVertex[Int(prevV[nv])]
                }
                let prevNewTop = try newHierarchy.topology(at: j - 1)
                if j == 2 {
                    // oldHierarchy[0] uses `cage.edges` (not catmullClarkEdges).
                    var oldEdgeLookup: [UInt64: Int] = [:]
                    oldEdgeLookup.reserveCapacity(cage.edgeCount)
                    for oe in 0..<cage.edgeCount {
                        let (a, b) = cage.edgeVertices(oe)
                        let sa = hierarchy.cageToSculpt[a], sb = hierarchy.cageToSculpt[b]
                        oldEdgeLookup[UInt64(UInt32(min(sa, sb))) << 32 | UInt64(UInt32(max(sa, sb)))] = oe
                    }
                    for a in 0..<prevNewTop.vertexCount {
                        var ne = Int(nl.parentEdgeStarts[a])
                        for i in prevNewTop.neighbors(a) where Int(prevNewTop.ring[i]) > a {
                            let b = Int(prevNewTop.ring[i])
                            let oa = prevV[a], ob = prevV[b]
                            let ek = UInt64(UInt32(min(oa, ob))) << 32 | UInt64(UInt32(max(oa, ob)))
                            let oe = oldEdgeLookup[ek]!
                            vMap.base[Int(nl.fromParentEdge[ne])] = ol.fromParentEdge[oe]
                            ne += 1
                        }
                    }
                    for nf in 0..<prevNewTop.faceCount {
                        let oldCageFace = Int(hierarchy.level0FaceToCage[Int(prevF[nf])])
                        vMap.base[Int(nl.fromParentFace[nf])] = ol.fromParentFace[oldCageFace]
                    }
                } else {
                    let prevOldTop = try hierarchy.topology(at: j - 2)
                    for a in 0..<prevNewTop.vertexCount {
                        var ne = Int(nl.parentEdgeStarts[a])
                        for i in prevNewTop.neighbors(a) where Int(prevNewTop.ring[i]) > a {
                            let b = Int(prevNewTop.ring[i])
                            let oe = Int(prevOldTop.catmullClarkEdge(prevV[a], prevV[b], starts: ol.parentEdgeStarts))
                            vMap.base[Int(nl.fromParentEdge[ne])] = ol.fromParentEdge[oe]
                            ne += 1
                        }
                    }
                    for nf in 0..<prevNewTop.faceCount {
                        vMap.base[Int(nl.fromParentFace[nf])] = ol.fromParentFace[Int(prevF[nf])]
                    }
                }
                vMaps.append(vMap)
                fMaps.append(Self.matchFaces(newTopology: nl.topology, oldTopology: ol.topology, vMap: vMap))
            }
        }

        // Re-encode displacements at levels 1...(oldMax + 1) to match oldPositions[0...oldMax].
        var newDisplacements: [SculptPages<MultiresOffset>] = []
        let coarsePos = step.coarse.positions, map0 = newHierarchy.sculptToCage
        var prevNew = SculptPages<V4>(count: map0.count, padding: .zero) { V4(coarsePos[Int(map0[$0])], 0) }
        for j in 1...(oldMax + 1) {
            let lvl = try newHierarchy.level(j)
            let smooth = SculptPages<V4>(count: lvl.topology.vertexCount, repeating: .zero)
            if j == 1 {
                multiresSubdivideCage(step.coarse, cageToSculpt: newHierarchy.cageToSculpt, masks: nil, into: smooth, level1: lvl)
            } else {
                multiresSubdivideLevel(prevNew, prevTopology: try newHierarchy.topology(at: j - 1), into: smooth, level: lvl)
            }
            let oldP = oldPositions[j - 1], map = vMaps[j]
            let target = SculptPages<V4>(count: lvl.topology.vertexCount, padding: .zero) { oldP[Int(map[$0])] }
            newDisplacements.append(multiresExtractDisplacements(from: smooth, to: target, topology: lvl.topology))
            prevNew = target
        }

        let newMaskLevel = maskLevel + 1
        let newMasks = Self.remapMasks(masks, map: vMaps[newMaskLevel])
        let newGroupLevel = groupLevel + 1
        let newGroups = Self.remapGroups(groups, map: fMaps[newGroupLevel])

        cage = step.coarse
        hierarchy = newHierarchy
        activeLevel += 1
        displacements = newDisplacements
        maskLevel = newMaskLevel
        masks = newMasks
        groupLevel = newGroupLevel
        groups = newGroups
        cache = MultiresCache()
        digests = MultiresDigests()
    }
}
