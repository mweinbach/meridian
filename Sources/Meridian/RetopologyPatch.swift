import Foundation

/// How an open loop is closed with quads: its corners, one per side, and the
/// number of border edges along each side. Every pattern is made of grids,
/// so the patch holds quads alone.
///
/// - 4 sides: one grid. Opposite sides have equal counts.
/// - 2 sides: one grid whose two other corners lie on the sides, `rows` edges from the first corner.
/// - 3 and 5 sides: a centre vertex joined to a point on each side, and a grid at each corner.
///   Spoke `k` is `spokes[k]` edges long, and side `k` has `spokes[k - 1] + spokes[k + 1]` edges.
public struct PatchPattern: Equatable, Sendable {
    /// Border positions of the corners, ascending, in the patch's own winding.
    public var corners: [Int]
    public var sides: [Int]
    public var spokes: [Int]
    public var rows: Int

    /// Side counts each number of sides can take for a loop of `edges` edges, with the spokes or rows that make them.
    static func choices(sides n: Int, edges: Int, near guess: [Int]) -> [(sides: [Int], spokes: [Int], rows: Int)] {
        let half = edges / 2
        switch n {
        case 2: return [([half, half], [], 1)]
        case 4: return (1..<half).map { ([$0, half - $0, $0, half - $0], [], 0) }
        case 3:
            var found: [(sides: [Int], spokes: [Int], rows: Int)] = []
            for a in 1..<half { for b in 1..<half where half - a - b >= 1 {
                let t = [a, b, half - a - b]
                found.append(((0..<3).map { t[($0 + 2) % 3] + t[($0 + 1) % 3] }, t, 0))
            } }
            return found
        default:
            // Spokes near the ones the geometric corners ask for, summing to half the loop.
            let total = guess.reduce(0, +)
            let ideal = (0..<5).map { k in max(1, total / 2 - guess[(k + 2) % 5] - guess[(k + 3) % 5]) }
            var found: [(sides: [Int], spokes: [Int], rows: Int)] = []
            func visit(_ k: Int, _ t: [Int], _ left: Int) {
                if k == 4 {
                    guard left >= 1, abs(left - ideal[4]) <= 3 else { return }
                    let spokes = t + [left]
                    found.append(((0..<5).map { spokes[($0 + 4) % 5] + spokes[($0 + 1) % 5] }, spokes, 0))
                    return
                }
                for x in max(1, ideal[k] - 3)...max(1, ideal[k] + 3) where x < left { visit(k + 1, t + [x], left - x) }
            }
            visit(0, [], half)
            if found.isEmpty {
                let spokes = (0..<5).map { half / 5 + ($0 < half % 5 ? 1 : 0) }
                found.append(((0..<5).map { spokes[($0 + 4) % 5] + spokes[($0 + 1) % 5] }, spokes, 0))
            }
            return found
        }
    }
}

extension PolyMesh {
    /// Close one open loop with a patch of quads in one of the standard patterns, laid on the target.
    /// The loop is the one the selected edges touch, the one nearest `point`, or the only one.
    func fillingPatch(_ chosen: [Bool]?, _ edit: PolyEdit, surface: RetopologySurface?) throws -> PolyMesh {
        let loops = boundaryLoops()
        let loop: [Int]
        if let chosen {
            let touched = loops.filter { $0.contains { chosen[edges[$0]] } }
            guard touched.count == 1 else { throw ModelingError("fillPatch needs edges of exactly one open loop selected; \(touched.count) are") }
            loop = touched[0]
        } else if let p = edit.point {
            guard let nearest = loops.min(by: { a, b in
                a.map { length(positions[corners[$0]] - p) }.min()! < b.map { length(positions[corners[$0]] - p) }.min()!
            }) else { throw ModelingError("fillPatch needs an open loop; the mesh has none") }
            loop = nearest
        } else {
            guard loops.count == 1 else { throw ModelingError("fillPatch needs a selected edge or a point when the mesh has \(loops.count) open loops") }
            loop = loops[0]
        }
        // The patch winds against the loop's half-edges.
        let ring = loop.map { corners[$0] }, count = ring.count
        let border = (0..<count).map { ring[(count - $0) % count] }
        guard count >= 4, count.isMultiple(of: 2) else {
            throw ModelingError("A patch of quads needs an even number of border edges, at least 4; this loop has \(count). Split one border edge or add a quad beside it")
        }
        let border3D = border.map { positions[$0] }
        let part = parts[cornerFaces[loop[0]]]
        let symAxis = surface?.axis
        let symWeld = surface?.weld ?? 0
        let borderStraddles = symAxis.map { ax in
            border3D.contains { $0[ax] < -symWeld } && border3D.contains { $0[ax] > symWeld }
        } ?? false
        let borderSign: [Int8] = symAxis.map { ax in
            border3D.map { $0[ax] > symWeld ? 1 : ($0[ax] < -symWeld ? -1 : 0) }
        } ?? [Int8](repeating: 0, count: count)
        let zeroVerts = borderStraddles ? (0..<count).filter { borderSign[$0] == 0 } : []

        func isSymFriendly(_ localFaces: [[Int]]) -> Bool {
            guard borderStraddles else { return true }
            for f in localFaces {
                var pos = false, neg = false
                for v in f where v < count {
                    let s = borderSign[v]
                    if s > 0 { pos = true } else if s < 0 { neg = true }
                }
                if pos && neg { return false }
            }
            return true
        }

        func isExactSeamPattern(_ pat: PatchPattern) -> Bool {
            guard borderStraddles, zeroVerts.count == 2 else { return false }
            let z0 = zeroVerts[0], z1 = zeroVerts[1]
            if pat.corners.count == 4 {
                for k in 0..<2 {
                    let opp = k + 2
                    if pat.sides[k].isMultiple(of: 2) {
                        let m0 = (pat.corners[k] + pat.sides[k] / 2) % count
                        let m1 = (pat.corners[opp] + pat.sides[opp] / 2) % count
                        if (m0 == z0 && m1 == z1) || (m0 == z1 && m1 == z0) { return true }
                    }
                    if pat.sides[0] == pat.sides[1] {
                        let c0 = pat.corners[k], c1 = pat.corners[opp]
                        if (c0 == z0 && c1 == z1) || (c0 == z1 && c1 == z0) { return true }
                    }
                }
            } else if pat.corners.count == 2 {
                let c0 = pat.corners[0], c1 = pat.corners[1]
                if (c0 == z0 && c1 == z1) || (c0 == z1 && c1 == z0) { return true }
            }
            return false
        }

        func isSeamAligned2D(_ uv: [D2], _ localFaces: [[Int]], plane: RetopologyPatchPlane) -> Bool {
            guard borderStraddles, let ax = symAxis else { return true }
            var signs = borderSign
            signs.reserveCapacity(uv.count)
            for i in count..<uv.count {
                let c = plane.lift(uv[i], border3D: border3D)[ax]
                signs.append(c > symWeld ? 1 : (c < -symWeld ? -1 : 0))
            }
            for f in localFaces {
                var pos = false, neg = false
                for v in f {
                    let s = signs[v]
                    if s > 0 { pos = true } else if s < 0 { neg = true }
                }
                if pos && neg { return false }
            }
            return true
        }

        func symmetryCheck(_ interior3D: [V3], _ localFaces: [[Int]]) -> (ok: Bool, seamAligned: Bool) {
            guard borderStraddles, let surface, let ax = symAxis else { return (true, true) }
            let localPts = border3D + interior3D
            let seamAligned = localFaces.allSatisfy { f in
                var pos = false, neg = false
                for v in f {
                    if localPts[v][ax] > symWeld { pos = true }
                    if localPts[v][ax] < -symWeld { neg = true }
                }
                return !(pos && neg)
            }
            var pb = PolyBuilder(positions: localPts)
            for f in localFaces { pb.face(f, [V2](repeating: .zero, count: 4), part: 0) }
            guard let patchMesh = try? pb.build(keepingUnused: true, splittingFans: true) else { return (false, false) }
            let lean = interior3D.reduce(0.0) { $0 + Double($1[ax]) }
            guard let mirrored = try? patchMesh.symmetrized(on: surface, keepPositive: lean >= 0),
                  mirrored.flippedFaceCount(on: surface) == 0 else { return (false, false) }
            let open = (0..<mirrored.edgeCount).filter(mirrored.isBoundary(edge:)).count
            // A clean mirror closes the patch across the plane, leaving only the `count` outer border edges open.
            return (open <= count, seamAligned)
        }

        if let plane = RetopologyPatchPlane(border3D, surface: surface) {
            let m = count
            let explicitPoints = edit.modifier.points != nil
            let borderAngles = (0..<m).map { polygonInteriorAngle(plane.border, at: $0) }
            var topologies: [PatchTopology] = []
            topologies.reserveCapacity(96)
            var seen = Set<UInt64>()
            func appendUnique(_ topo: PatchTopology) {
                guard !topo.faces.isEmpty, !topo.hasBadBoundaryQuad(in: plane.border) else { return }
                let key = topo.signature ^ (UInt64(topo.vertexCount) &* 0x9e37_79b9_7f4a_7c15) ^ (UInt64(topo.faces.count) &* 0x517c_c1b7_2722_0a95)
                if seen.insert(key).inserted { topologies.append(topo) }
            }

            struct Solved2D {
                let topo: PatchTopology
                let sol: PatchSolution2D
                let quality: PatchQuality
                let seamAligned: Bool
                let refined: Bool
                let order: Int
            }
            var solved: [Solved2D] = []
            var seamFound = 0
            var exactSeamFound = 0
            var best2D: Solved2D?
            func makeSolved(_ topo: PatchTopology, _ sol: PatchSolution2D, refined: Bool, order: Int) -> Solved2D {
                let seam = isSeamAligned2D(sol.uv, topo.faces, plane: plane)
                let q = evaluatePatchQuality2D(uv: sol.uv, borderCount: m, faces: topo.faces,
                                               maxBoundaryFan: topo.maxBoundaryFan, innerPoles: topo.innerPoles,
                                               poleDefect: topo.poleDefect, cornerCost: topo.cost,
                                               reflexFanOnly: topo.reflexFanOnly)
                return Solved2D(topo: topo, sol: sol, quality: q, seamAligned: seam, refined: refined, order: order)
            }
            func updateBest(_ item: Solved2D) {
                if let cur = best2D {
                    if item.seamAligned != cur.seamAligned {
                        if item.seamAligned { best2D = item }
                    } else if item.quality.isBetter(than: cur.quality) {
                        best2D = item
                    }
                } else {
                    best2D = item
                }
            }

            // Fast path for large symmetric loops straddling the mirror plane with two opposite crossings:
            // screen the O(m) exact-seam pole-free grids first without enumerating thousands of 3/5-sided
            // or non-seam candidates when at least two valid seam-aligned grids stay strictly convex with corners at least 5°.
            var usedExactSeamFastPath = false
            if borderStraddles, zeroVerts.count == 2, !explicitPoints, edit.count == nil, m >= 24 {
                let z0 = zeroVerts[0], z1 = zeroVerts[1], half = m / 2
                if (z1 - z0 + m) % m == half {
                    var seamTopos: [(topo: PatchTopology, angleSum: Double)] = []
                    for s0 in stride(from: 2, to: half, by: 2) {
                        let s1 = half - s0
                        let c0 = (z0 - s0 / 2 + m) % m
                        let corners = [c0, (c0 + s0) % m, (c0 + half) % m, (c0 + half + s0) % m]
                        let pat = PatchPattern(corners: corners, sides: [s0, s1, s0, s1], spokes: [], rows: 0)
                        let topo = localPatternTopology(borderCount: m, pattern: pat, borderUV: plane.border,
                                                        cost: 0, primary: true, seamFriendly: true, priority: -2)
                        guard !topo.hasBadBoundaryQuad(in: plane.border) else { continue }
                        let angleSum = corners.reduce(0.0) { $0 + borderAngles[$1] }
                        seamTopos.append((topo, angleSum))
                    }
                    seamTopos.sort { $0.angleSum != $1.angleSum ? $0.angleSum < $1.angleSum : $0.topo.faces.count < $1.topo.faces.count }
                    for entry in seamTopos {
                        guard let sol = solvePatch2D(plane: plane, totalVerts: entry.topo.vertexCount,
                                                     localFaces: entry.topo.faces, seedUV: nil, refineQuality: false) else { continue }
                        let item = makeSolved(entry.topo, sol, refined: false, order: solved.count)
                        solved.append(item)
                        if item.seamAligned { seamFound += 1; exactSeamFound += 1 }
                        updateBest(item)
                    }
                    if exactSeamFound >= 2, let b = best2D, b.seamAligned, b.sol.strictlyConvex,
                       b.quality.maxBoundaryFan <= 2, b.quality.minAngle >= 5.0 {
                        usedExactSeamFastPath = true
                    } else {
                        solved.removeAll()
                        seamFound = 0
                        exactSeamFound = 0
                        best2D = nil
                    }
                }
            }

            var indexed: [PatchTopology] = []
            if !usedExactSeamFastPath {
                let candidates = try patchCandidates(border, edit, surface: surface)
                // Include extra uneven-side step-downs and concave splits first when not pinned to explicit points
                // so their seeded 2D layouts win deduplication over unseeded copies of the same topology.
                if !explicitPoints {
                    for topo in extraPatchTopologies(plane: plane, requestedSides: edit.count, isSymFriendly: isSymFriendly) {
                        appendUnique(topo)
                    }
                }

                let primaryCap = borderStraddles ? 256 : 36
                let fallbackCap = borderStraddles ? 96 : 36
                var primaryAdded = 0, fallbackAdded = 0
                for cand in candidates {
                    let exactSeam = isExactSeamPattern(cand.pattern)
                    if cand.primary {
                        if !exactSeam && primaryAdded >= primaryCap { continue }
                        primaryAdded += 1
                    } else {
                        if !exactSeam && fallbackAdded >= fallbackCap { continue }
                        fallbackAdded += 1
                    }
                    let prio = exactSeam ? -2 : (cand.primary ? 1 : 2)
                    var topo = localPatternTopology(borderCount: m, pattern: cand.pattern, borderUV: plane.border,
                                                    cost: cand.cost, primary: cand.primary, seamFriendly: true, priority: prio)
                    if borderStraddles {
                        let friendly = exactSeam || isSymFriendly(topo.faces)
                        topo = PatchTopology(borderCount: topo.borderCount, vertexCount: topo.vertexCount, faces: topo.faces,
                                             seedUV: topo.seedUV, cost: topo.cost, primary: topo.primary,
                                             seamFriendly: friendly, priority: friendly ? prio : prio + 3)
                    }
                    appendUnique(topo)
                }

                indexed = topologies.enumerated().sorted { a, b in
                    let ta = a.element, tb = b.element
                    if ta.seamFriendly != tb.seamFriendly { return ta.seamFriendly }
                    if ta.priority != tb.priority { return ta.priority < tb.priority }
                    let fa = ta.maxBoundaryFan <= PatchQuality.targetMaxBoundaryFan
                    let fb = tb.maxBoundaryFan <= PatchQuality.targetMaxBoundaryFan
                    if fa != fb { return fa }
                    if ta.primary != tb.primary { return ta.primary }
                    if ta.cost != tb.cost { return ta.cost < tb.cost }
                    if ta.innerPoles != tb.innerPoles { return ta.innerPoles < tb.innerPoles }
                    return a.offset < b.offset
                }.map(\.element)

                let max2D = borderStraddles ? 48 : (m >= 24 ? 36 : 64)
                var attempts = 0
                // Stage 1: fast screening across candidate topologies (Tutte / short untangle, no heavy polish).
                for topo in indexed {
                    if attempts >= max2D { break }
                    if borderStraddles && exactSeamFound >= 4 && topo.priority > -2 && attempts >= 16 { break }
                    if borderStraddles && seamFound >= 4 && !topo.seamFriendly { break }
                    if borderStraddles && seamFound >= 3 && topo.priority >= 2, let b = best2D, b.seamAligned, b.quality.meetsTarget { break }
                    if let b = best2D, b.seamAligned, b.quality.meetsTarget,
                       b.quality.innerPoles == 0, b.quality.minAngle >= 60.0, b.quality.maxEdgeRatio <= 1.8 {
                        break
                    }
                    if edit.count == 4, let b = best2D, b.seamAligned, b.quality.meetsTarget,
                       b.quality.innerPoles == 0, b.topo.cost == 0, b.quality.minAngle >= 45.0, b.quality.maxEdgeRatio <= 2.5 {
                        break
                    }
                    attempts += 1
                    guard let sol = solvePatch2D(plane: plane, totalVerts: topo.vertexCount, localFaces: topo.faces,
                                                 seedUV: topo.seedUV, refineQuality: false) else { continue }
                    let item = makeSolved(topo, sol, refined: false, order: solved.count)
                    solved.append(item)
                    if item.seamAligned {
                        seamFound += 1
                        if topo.priority == -2 { exactSeamFound += 1 }
                    }
                    updateBest(item)
                }

                // If fast screening found no valid embedding on a deeply concave border, run full untangling on the first 16.
                if solved.isEmpty {
                    for topo in indexed.prefix(16) {
                        guard let sol = solvePatch2D(plane: plane, totalVerts: topo.vertexCount, localFaces: topo.faces,
                                                     seedUV: topo.seedUV, refineQuality: true) else { continue }
                        let item = makeSolved(topo, sol, refined: true, order: solved.count)
                        solved.append(item)
                        updateBest(item)
                        if item.seamAligned && item.quality.meetsTarget { break }
                    }
                }
            }

            func sortSolved() {
                solved.sort { a, b in
                    if a.seamAligned != b.seamAligned { return a.seamAligned }
                    if a.quality.isBetter(than: b.quality) { return true }
                    if b.quality.isBetter(than: a.quality) { return false }
                    return a.order < b.order
                }
            }
            sortSolved()

            // Stage 2: run conformal + minimax polish only on the top-ranked candidates, reusing Stage 1 embeddings.
            let polishLimit = (borderStraddles && m >= 24) ? 2 : ((borderStraddles || m >= 18) ? 4 : (plane.isConvex ? 6 : 8))
            var polished = 0
            for i in solved.indices {
                if polished >= polishLimit { break }
                let item = solved[i]
                if item.refined { continue }
                if let b = best2D, b.seamAligned, !item.seamAligned { break }
                if item.quality.meetsTarget && item.quality.minAngle >= 55.0 && item.quality.maxEdgeRatio <= 2.2 { continue }
                polished += 1
                if let sol = solvePatch2D(plane: plane, totalVerts: item.topo.vertexCount, localFaces: item.topo.faces,
                                          seedUV: item.topo.seedUV, initial: item.sol, refineQuality: true) {
                    let next = makeSolved(item.topo, sol, refined: true, order: item.order)
                    solved[i] = next
                    updateBest(next)
                }
            }

            // Also try full untangling on up to 2 priority-0 concave splits that only failed fast screening
            // when no candidate has met the target yet.
            if !usedExactSeamFastPath, !plane.isConvex, best2D?.quality.meetsTarget != true {
                var extraRefined = 0
                let solvedSigs = Set(solved.map { $0.topo.signature ^ (UInt64($0.topo.faces.count) &* 0x517c_c1b7_2722_0a95) })
                for topo in indexed where topo.priority <= 0 && topo.maxBoundaryFan <= PatchQuality.targetMaxBoundaryFan {
                    if borderStraddles && best2D?.seamAligned == true && !topo.seamFriendly { continue }
                    if extraRefined >= 2 { break }
                    let key = topo.signature ^ (UInt64(topo.faces.count) &* 0x517c_c1b7_2722_0a95)
                    if solvedSigs.contains(key) { continue }
                    extraRefined += 1
                    if let sol = solvePatch2D(plane: plane, totalVerts: topo.vertexCount, localFaces: topo.faces,
                                              seedUV: topo.seedUV, refineQuality: true) {
                        let item = makeSolved(topo, sol, refined: true, order: solved.count)
                        solved.append(item)
                        updateBest(item)
                    }
                }
            }

            // When every border corner is blunt enough to split without dropping below 30 deg, the loop is not
            // an extreme thin slot, and adjacent border edges differ sharply, try pillowing the top candidate(s).
            if !explicitPoints, edit.count == nil, best2D?.quality.meetsTarget != true, !solved.isEmpty {
                let (minCornerDeg, maxAdjRatio, bboxAspect) = borderExtremes(plane.border)
                if minCornerDeg >= 60.0 && maxAdjRatio > 3.8 && bboxAspect <= 5.0 {
                    sortSolved()
                    let bases = Array(solved.prefix(m >= 18 ? 1 : 2))
                    for top in bases {
                        let pillowed = pillowedTopology(top.topo, borderUV: plane.border, priority: 3)
                        if let sol = solvePatch2D(plane: plane, totalVerts: pillowed.vertexCount, localFaces: pillowed.faces,
                                                  seedUV: nil, refineQuality: true) {
                            let item = makeSolved(pillowed, sol, refined: true, order: solved.count)
                            solved.append(item)
                            updateBest(item)
                        }
                    }
                }
            }

            // If a concave border still has no `fan <= 2` fill with corners >= 10°, screen and refine up to 12
            // reflex-corner splits whose only fan-3 vertices sit at > 210° reflex corners.
            if !usedExactSeamFastPath, !plane.isConvex, !explicitPoints, edit.count == nil,
               (best2D?.quality.tier ?? 3) >= 3 {
                let solvedSigs = Set(solved.map { $0.topo.signature ^ (UInt64($0.topo.faces.count) &* 0x517c_c1b7_2722_0a95) })
                var screened = 0
                for topo in indexed where topo.maxBoundaryFan == 3 && topo.reflexFanOnly {
                    if borderStraddles && best2D?.seamAligned == true && !topo.seamFriendly { continue }
                    if screened >= 12 { break }
                    let key = topo.signature ^ (UInt64(topo.faces.count) &* 0x517c_c1b7_2722_0a95)
                    if solvedSigs.contains(key) { continue }
                    screened += 1
                    if let sol = solvePatch2D(plane: plane, totalVerts: topo.vertexCount, localFaces: topo.faces,
                                              seedUV: topo.seedUV, refineQuality: false) {
                        let refinedSol = solvePatch2D(plane: plane, totalVerts: topo.vertexCount, localFaces: topo.faces,
                                                      seedUV: topo.seedUV, initial: sol, refineQuality: true) ?? sol
                        let item = makeSolved(topo, refinedSol, refined: true, order: solved.count)
                        solved.append(item)
                        updateBest(item)
                    }
                }
            }

            sortSolved()

            struct Accepted {
                let interior3D: [V3]
                let localFaces: [[Int]]
                let quality: PatchQuality
                let seamAligned: Bool
            }
            func tryLift(_ list: [Solved2D]) -> Accepted? {
                var best: Accepted?
                var liftedCount = 0
                for item in list.prefix(16) {
                    if let b = best, b.seamAligned, !item.seamAligned { break }
                    guard let interior3D = liftAndSettlePatch(border3D: border3D, localFaces: item.topo.faces,
                                                              plane: plane, solution: item.sol, surface: surface) else {
                        continue
                    }
                    let sym = symmetryCheck(interior3D, item.topo.faces)
                    guard sym.ok else { continue }
                    liftedCount += 1
                    let q3D = evaluatePatchQuality3D(faces: item.topo.faces, positions: border3D + interior3D,
                                                     isBorder: { $0 < m }, surface: surface, cornerCost: item.topo.cost,
                                                     reflexFanOnly: item.topo.reflexFanOnly)
                    let accepted = Accepted(interior3D: interior3D, localFaces: item.topo.faces,
                                            quality: q3D, seamAligned: sym.seamAligned)
                    if let b = best {
                        if accepted.seamAligned != b.seamAligned {
                            if accepted.seamAligned { best = accepted }
                        } else if accepted.quality.isBetter(than: b.quality) {
                            best = accepted
                        }
                    } else {
                        best = accepted
                    }
                    let liftCap = usedExactSeamFastPath ? 2 : (borderStraddles ? 1 : 3)
                    if let b = best, b.seamAligned, (b.quality.meetsTarget || liftedCount >= liftCap) { break }
                }
                return best
            }
            var best = tryLift(solved)
            if best == nil && usedExactSeamFastPath {
                // If every exact-seam 4-sided grid failed curved lifting or mirroring, fall back to the full search.
                let candidates = try patchCandidates(border, edit, surface: surface)
                var fallback: [Solved2D] = []
                for topo in extraPatchTopologies(plane: plane, requestedSides: edit.count, isSymFriendly: isSymFriendly) {
                    appendUnique(topo)
                }
                for cand in candidates.prefix(256) {
                    appendUnique(localPatternTopology(borderCount: m, pattern: cand.pattern, borderUV: plane.border,
                                                      cost: cand.cost, primary: cand.primary, seamFriendly: true, priority: cand.primary ? 1 : 2))
                }
                for topo in topologies.prefix(48) {
                    guard let sol = solvePatch2D(plane: plane, totalVerts: topo.vertexCount, localFaces: topo.faces,
                                                 seedUV: topo.seedUV, refineQuality: true) else { continue }
                    fallback.append(makeSolved(topo, sol, refined: true, order: fallback.count))
                }
                fallback.sort { a, b in
                    if a.seamAligned != b.seamAligned { return a.seamAligned }
                    if a.quality.isBetter(than: b.quality) { return true }
                    if b.quality.isBetter(than: a.quality) { return false }
                    return a.order < b.order
                }
                best = tryLift(fallback)
            }
            if let best {
                var builder = PolyBuilder(self, faces: true)
                let firstNew = builder.positions.count
                builder.positions.append(contentsOf: best.interior3D)
                for localFace in best.localFaces {
                    let face = localFace.map { $0 < m ? border[$0] : firstNew + ($0 - m) }
                    builder.face(face, [V2](repeating: .zero, count: 4), part: part)
                }
                return try built(builder, edit.kind)
            }
        } else {
            // Border does not project cleanly to a single plane; fall back to 3D Coons only when fold-free.
            let candidates = try patchCandidates(border, edit, surface: surface)
            var newell = V3.zero
            for i in 0..<count { newell += cross(border3D[i], border3D[(i + 1) % count]) }
            let fallbackUp = D3(length(newell) > 1e-12 ? normalized(newell) : V3(0, 1, 0))
            for cand in candidates.prefix(16) {
                var builder = PolyBuilder(self, faces: true)
                let firstNew = builder.positions.count
                let faces = patchFaces(border, cand.pattern, &builder)
                settlePatch(&builder, from: firstNew, faces: faces, surface: surface)
                let valid = faces.allSatisfy { face in
                    let c = (builder.positions[face[0]] + builder.positions[face[1]] + builder.positions[face[2]] + builder.positions[face[3]]) * 0.25
                    let up = surface.map { D3($0.nearest(c).normal) } ?? fallbackUp
                    return !retopoFaceFolded(face, builder.positions, up: up)
                }
                if valid {
                    for face in faces { builder.face(face, [V2](repeating: .zero, count: 4), part: part) }
                    return try built(builder, edit.kind)
                }
            }
        }
        if edit.modifier.points != nil {
            throw ModelingError("fillPatch cannot fill this loop without folding faces with the chosen corners. Choose other corners with points, draw a strip across the hole first, or use a different number of sides")
        }
        throw ModelingError("fillPatch cannot fill this loop without folding faces. Choose other corners with points, draw a strip across the hole first, or use more sides")
    }

    /// The corners and counts for the loop: the requested number of sides, or one per sharp turn, placed
    /// as near the loop's turns (or the given corner points) as counts that close with quads allow.
    func patchPattern(_ border: [Int], _ edit: PolyEdit, surface: RetopologySurface?) throws -> PatchPattern {
        try patchCandidates(border, edit, surface: surface)[0].pattern
    }

    /// Candidate patterns for `border`, ordered by how closely they match the requested or geometric corners.
    private func patchCandidates(_ border: [Int], _ edit: PolyEdit, surface: RetopologySurface?) throws -> [(pattern: PatchPattern, cost: Int, primary: Bool)] {
        let count = border.count, p = border.map { positions[$0] }
        var normal = V3.zero
        for i in 0..<count { normal += cross(p[i], p[(i + 1) % count]) }
        normal = length(normal) > 1e-12 ? normalized(normal) : V3(0, 1, 0)
        // How sharply the border turns toward the patch at each vertex.
        let turn = (0..<count).map { i -> Float in
            let up = surface?.nearest(p[i]).normal ?? normal
            func flat(_ d: V3) -> V3 { normalized(d - up * dot(d, up)) }
            let a = flat(p[i] - p[(i + count - 1) % count]), b = flat(p[(i + 1) % count] - p[i])
            return atan2f(dot(cross(a, b), up), dot(a, b))
        }
        let leastMap = [2: 4, 3: 6, 4: 4, 5: 10]
        func gap(_ a: Int, _ b: Int) -> Int { let d = abs(a - b) % count; return min(d, count - d) }
        struct Key: Hashable { let corners, sides, spokes: [Int]; let rows: Int }
        var seen = Set<Key>()
        func candidatesFor(wanted: [Int], primary: Bool, bestOnly: Bool) -> [(pattern: PatchPattern, cost: Int, primary: Bool)] {
            let n = wanted.count
            guard count >= leastMap[n]! else { return [] }
            let guess = (0..<n).map { k in (wanted[(k + 1) % n] - wanted[k] + count) % count }
            let span = bestOnly ? min(count / 2, 8) : count / 2
            var raw: [(pattern: PatchPattern, cost: Int, order: Int)] = []
            var order = 0
            for choice in PatchPattern.choices(sides: n, edges: count, near: guess) {
                for shift in -span...span {
                    var at = ((wanted[0] + shift) % count + count) % count, corners: [Int] = [], cost = 0
                    for k in 0..<n {
                        corners.append(at)
                        cost += gap(at, wanted[k])
                        at = (at + choice.sides[k]) % count
                    }
                    let base = PatchPattern(corners: corners, sides: choice.sides, spokes: choice.spokes, rows: choice.rows)
                    if n == 2 {
                        let preferred = lensRows(border, base)
                        let maxRows = max(1, count / 4)
                        let rowList = (1...maxRows).sorted {
                            let da = abs($0 - preferred), db = abs($1 - preferred)
                            return da != db ? da < db : $0 < $1
                        }
                        for r in rowList {
                            var pat = base; pat.rows = r
                            let key = Key(corners: pat.corners, sides: pat.sides, spokes: pat.spokes, rows: pat.rows)
                            if seen.insert(key).inserted {
                                raw.append((pat, cost + (bestOnly ? 0 : abs(r - preferred)), order))
                                order += 1
                            }
                        }
                    } else {
                        let key = Key(corners: base.corners, sides: base.sides, spokes: base.spokes, rows: base.rows)
                        if seen.insert(key).inserted {
                            raw.append((base, cost, order))
                            order += 1
                        }
                    }
                }
            }
            raw.sort { $0.cost != $1.cost ? $0.cost < $1.cost : $0.order < $1.order }
            if bestOnly, let minCost = raw.first?.cost {
                raw = raw.filter { $0.cost == minCost }
            }
            return raw.map { ($0.pattern, $0.cost, primary) }
        }
        if let marks = edit.modifier.points {
            var wanted = marks.map { m in (0..<count).min { length(p[$0] - m) < length(p[$1] - m) }! }
            guard Set(wanted).count == wanted.count else { throw ModelingError("fillPatch corner points must mark different border vertices") }
            wanted.sort()
            let n = wanted.count
            guard count >= leastMap[n]! else { throw ModelingError("A \(n)-sided patch needs at least \(leastMap[n]!) border edges; this loop has \(count)") }
            let found = candidatesFor(wanted: wanted, primary: true, bestOnly: true)
            guard !found.isEmpty else { throw ModelingError("No \(n)-sided pattern of quads fits a loop of \(count) edges") }
            return found
        }
        let sharp = turn.filter { $0 > 0.6 }.count
        var primarySides = edit.count ?? max(2, min(5, sharp))
        if sharp < 2, edit.count == nil { primarySides = 4 }
        if edit.count == nil, count < leastMap[primarySides]! { primarySides = 4 }
        guard count >= leastMap[primarySides]! else {
            throw ModelingError("A \(primarySides)-sided patch needs at least \(leastMap[primarySides]!) border edges; this loop has \(count)")
        }
        func topCorners(_ n: Int) -> [Int] {
            Array((0..<count).sorted { turn[$0] != turn[$1] ? turn[$0] > turn[$1] : $0 < $1 }.prefix(n)).sorted()
        }
        var all = candidatesFor(wanted: topCorners(primarySides), primary: true, bestOnly: false)
        if edit.count == nil {
            for s in [4, 3, 5, 2] where s != primarySides && count >= leastMap[s]! {
                all.append(contentsOf: candidatesFor(wanted: topCorners(s), primary: false, bestOnly: false))
            }
        }
        guard !all.isEmpty else { throw ModelingError("No \(primarySides)-sided pattern of quads fits a loop of \(count) edges") }
        return all
    }

    /// Rows across a two-sided patch: one for a slit, half its sides for a round opening.
    private func lensRows(_ border: [Int], _ pattern: PatchPattern) -> Int {
        let count = border.count, half = count / 2, start = pattern.corners[0]
        func at(_ k: Int) -> V3 { positions[border[(start + k) % count]] }
        let reach = length(at(half) - at(0))
        var width: Float = 0
        for j in 1..<half { width = max(width, length(at(j) - at(count - j))) }
        return max(1, min(half / 2, Int((Float(half) * width / max(1e-9, 2 * reach)).rounded())))
    }

    /// The quads of a pattern, with new vertices added to the builder where Coons blends of their sides put them.
    func patchFaces(_ border: [Int], _ pattern: PatchPattern, _ builder: inout PolyBuilder) -> [[Int]] {
        let count = border.count, n = pattern.corners.count
        func side(_ k: Int) -> [Int] { (0...pattern.sides[k]).map { border[(pattern.corners[k] + $0) % count] } }
        var faces: [[Int]] = []
        /// A Coons grid: bottom, right, top and left run around it in its winding, opposite ones of equal count.
        func grid(_ bottom: [Int], _ right: [Int], _ top: [Int], _ left: [Int]) {
            let a = bottom.count - 1, b = right.count - 1
            var cell = [[Int]](repeating: [Int](repeating: -1, count: b + 1), count: a + 1)
            for i in 0...a { cell[i][0] = bottom[i]; cell[i][b] = top[a - i] }
            for j in 0...b { cell[a][j] = right[j]; cell[0][j] = left[b - j] }
            func q(_ i: Int, _ j: Int) -> V3 { builder.positions[cell[i][j]] }
            if a > 1, b > 1 {
                for i in 1..<a { for j in 1..<b {
                    let u = Float(i) / Float(a), v = Float(j) / Float(b)
                    let rails = (q(i, 0) * (1 - v) + q(i, b) * v) + (q(0, j) * (1 - u) + q(a, j) * u)
                    let low = q(0, 0) * ((1 - u) * (1 - v)) + q(a, 0) * (u * (1 - v))
                    let high = q(0, b) * ((1 - u) * v) + q(a, b) * (u * v)
                    cell[i][j] = builder.vertex(rails - low - high)
                } }
            }
            for i in 0..<a { for j in 0..<b { faces.append([cell[i][j], cell[i + 1][j], cell[i + 1][j + 1], cell[i][j + 1]]) } }
        }
        switch n {
        case 4: grid(side(0), side(1), side(2), side(3))
        case 2:
            let r = pattern.rows, first = side(0), second = side(1)
            grid(Array(first[...r]), Array(first[r...]), Array(second[...r]), Array(second[r...]))
        default:
            // Centre at the mean of the border, spokes straight to each side's split point.
            var sum = V3.zero
            for v in border { sum += builder.positions[v] }
            let centre = builder.vertex(sum / Float(count))
            let t = pattern.spokes
            let foot = (0..<n).map { k in side(k)[t[(k + n - 1) % n]] }
            let spokes = (0..<n).map { k -> [Int] in
                let from = builder.positions[foot[k]], to = builder.positions[centre]
                return [foot[k]] + (1..<max(1, t[k])).map { builder.vertex(mix(from, to, Float($0) / Float(t[k]))) } + [centre]
            }
            for k in 0..<n {
                let before = (k + n - 1) % n, along = side(k), back = side(before)
                grid(Array(along[...t[before]]), spokes[k], Array(spokes[before].reversed()), Array(back[t[(before + n - 1) % n]...]))
            }
        }
        return faces
    }

    /// Lay a patch's new vertices on the target and even them out, its border held.
    func settlePatch(_ builder: inout PolyBuilder, from first: Int, faces: [[Int]], surface: RetopologySurface?) {
        let total = builder.positions.count
        guard total > first else { return }
        var rings = [Set<Int>](repeating: [], count: total - first)
        for face in faces {
            for k in face.indices {
                let a = face[k], b = face[(k + 1) % face.count]
                if a >= first { rings[a - first].insert(b) }
                if b >= first { rings[b - first].insert(a) }
            }
        }
        let order = rings.map { $0.sorted() }
        var p = builder.positions
        if let surface { for v in first..<total { p[v] = surface.nearest(p[v]).position } }
        for _ in 0..<20 {
            var next = p
            for v in first..<total where !order[v - first].isEmpty {
                let mean = order[v - first].reduce(V3.zero) { $0 + p[$1] } / Float(order[v - first].count)
                var step = (mean - p[v]) * 0.5
                if let surface {
                    let up = surface.nearest(p[v]).normal
                    step -= up * dot(step, up)
                    next[v] = surface.nearest(p[v] + step).position
                } else { next[v] = p[v] + step }
            }
            p = next
        }
        builder.positions = p
    }
}
