import Foundation

/// A line the quads should run along, as points on or near the surface.
struct QuadGuide {
    var points: [D3]
    /// 0...1: how firmly the quads follow it against the surface's own bending.
    var strength: Double
}

/// What to build, in the surface's own units.
struct QuadPlan {
    /// Wanted number of quads, or nil when `edge` decides.
    var quads: Int?
    /// Wanted quad edge length when `quads` is nil.
    var edge = 0.0
    /// 0...1: how much smaller quads get where the surface bends.
    var adaptive = 0.0
    var guides: [QuadGuide] = []
    var symmetryAxis: Int? = nil
    /// Normalize symmetry-plane borders, close open notches touching the plane, and lock on-plane
    /// seam vertices. Enabled automatically when the plain layout leaves an unclosed symmetry opening.
    var closeSymmetry = false
    /// Enable fold untangling and nearby-scale rounding probes during layout. Always on for structured meshes;
    /// enabled as a fallback on smooth/organic meshes only when normal retries still leave repairs or flips.
    var rescue = false
    var threads = 1
}

/// The quads of one connected surface.
struct QuadOutcome {
    var position: [D3] = []
    /// Four corners counterclockwise; the fourth is -1 in the rare triangle a repair needed.
    var faces: [SIMD4<Int32>] = []
    /// Per face, bit k set when side k lies on a feature line and bit k + 4 when on an open border.
    var lines: [UInt8] = []
    /// Faces a repair added where the grid did not close.
    var repaired = 0
    /// Faces still facing against the source after unfolding.
    var flipped = 0
    /// Middles of the repaired faces, and those and the middles of the working triangles the grid folded over.
    var repairedPlaces: [D3] = [], trouble: [D3] = []
    /// Middles of quads pinched into slivers alongside an interior feature line, of faces left flipped, and of
    /// non-border sides that `close()` could not pair up.
    var pinched: [D3] = [], flippedPlaces: [D3] = [], unclosedPlaces: [D3] = []
    /// Changes the cleanup made to cancel irregular vertices.
    var cancelled = 0
}

/// The remesher proper, on one connected surface held as plain arrays:
/// working triangles, cross field, whole-number grid, quads.
enum QuadRemesher {
    /// Triangles the working surface may have: about nine per quad.
    static let maximumQuads = 120_000

    /// Working triangles prepared once for a shell so local crease retries can reuse them and the source tree.
    struct Prepared {
        let tree: SurfaceTree
        let work: QuadSurface
        let frames: QuadFrames
        let pinned: [Bool]
        let structured: Bool
    }

    static func run(_ source: QuadSurface, plan: QuadPlan, tree existingTree: SurfaceTree? = nil,
                    prepared: Prepared? = nil, note: (String) -> Void = { _ in }) throws -> QuadOutcome {
        let (outcome, _) = try runPrepared(source, plan: plan, tree: existingTree, prepared: prepared, note: note)
        return outcome
    }

    static func runPrepared(_ source: QuadSurface, plan: QuadPlan, tree existingTree: SurfaceTree? = nil,
                            prepared existing: Prepared? = nil, note: (String) -> Void = { _ in }) throws -> (QuadOutcome, Prepared) {
        let threads = max(1, plan.threads)
        let tree: SurfaceTree
        let work: QuadSurface
        let frames: QuadFrames
        let pinned: [Bool]
        let structured: Bool
        let plain: Double
        if let existing {
            (tree, work, frames, pinned, structured) = (existing.tree, existing.work, existing.frames, existing.pinned, existing.structured)
            plain = plan.edge
        } else {
            let area = (0..<source.triangleCount).reduce(0) { $0 + source.area($1) }
            guard area > 0 else { throw ModelingError("The surface to retopologize has no area") }
            plain = plan.quads.map { (area / Double($0)).squareRoot() } ?? plan.edge
            guard area / (plain * plain) <= Double(maximumQuads) * 1.5 else {
                throw ModelingError("That edge length asks for about \(Int(area / (plain * plain))) quads; at most \(maximumQuads) are built at once")
            }
            if let existingTree {
                tree = existingTree
            } else {
                tree = SurfaceTree(positions: source.position.map { V3($0) },
                                   triangles: (0..<source.triangleCount).map { SIMD3(source.corner[3 * $0], source.corner[3 * $0 + 1], source.corner[3 * $0 + 2]) })
            }
            func project(_ points: [D3], _ normals: [D3]) -> [D3] {
                let block = 512
                return formParallelMap((points.count + block - 1) / block, threads: threads) { job -> [D3] in
                    (job * block..<min(points.count, (job + 1) * block)).map { i in
                        guard normals[i] != .zero, let hit = tree.closest(to: V3(points[i])) else { return points[i] }
                        return QuadMath.dot(D3(hit.normal), normals[i]) > 0 ? D3(hit.position) : points[i]
                    }
                }.flatMap { $0 }
            }
            // A first pass at a fifth of the quad size measures bending free of the input's noise.
            var first = source
            // The surface's own sizes say how many times coarser than elsewhere the quads are at each vertex.
            for v in 0..<first.vertexCount { first.size[v] = plain * max(0.1, min(10, source.size[v])) }
            var mesher = QuadWorkingMesher(first, ratio: 0.2, threads: threads, classifyNow: false)
            mesher.coarsen()
            note("measured on \(mesher.mesh.triangleCount) triangles")
            let bend = mesher.mesh.bending(), share = mesher.mesh.size.map { $0 / plain }
            // Quads shrink where the surface bends, by choice (`adaptive`) and by need: none spans more
            // than `reach` radii of a bulge, so a limb however thin still gets four quads around.
            let adaptive = plan.adaptive
            func size(_ v: Int, _ edge: Double, _ reach: Double) -> Double {
                let turn = 3 * adaptive * bend[v] * plain
                return max(edge * share[v] / 6, min(edge * share[v] / (1 + turn * turn).squareRoot(), reach / max(bend[v], 1e-300)))
            }
            var edge = plain, reach = 1.5
            if let quads = plan.quads {
                let measured = mesher.mesh
                func count(_ edge: Double) -> Double {
                    var total = 0.0
                    for t in 0..<measured.triangleCount {
                        var mean = 0.0
                        for i in 0..<3 { mean += size(Int(measured.corner[3 * t + i]), edge, reach) / 3 }
                        total += measured.area(t) / (mean * mean)
                    }
                    return total
                }
                // The plain edge gives too many quads once some shrink; widen it until the count fits.
                while count(8 * plain) > Double(quads) && reach < 1e6 { reach *= 1.5 }
                var low = plain / 8, high = 8 * plain
                for _ in 0..<40 {
                    let middle = (low * high).squareRoot()
                    if count(middle) > Double(quads) { low = middle } else { high = middle }
                }
                edge = high
            }
            for v in 0..<mesher.mesh.vertexCount { mesher.mesh.size[v] = size(v, edge, reach) }
            mesher.mesh.grade(0.3)
            mesher.ratio = 0.5
            mesher.coarsen()
            mesher.refine(5, onto: project)
            work = mesher.mesh
            pinned = mesher.pinned
            structured = mesher.preserveSmoothFeatures
            note("working surface \(work.triangleCount) triangles")
            guard work.triangleCount >= 4 else { throw ModelingError("The surface is too small for quads of that size") }
            frames = QuadFrames(work)
        }
        let prepared = Prepared(tree: tree, work: work, frames: frames, pinned: pinned, structured: structured)
        func onSource(_ points: [D3], _ normals: [D3]) -> [D3] {
            let block = 512
            return formParallelMap((points.count + block - 1) / block, threads: threads) { job -> [D3] in
                (job * block..<min(points.count, (job + 1) * block)).map { i in
                    guard normals[i] != .zero, let hit = tree.closest(to: V3(points[i])) else { return points[i] }
                    return QuadMath.dot(D3(hit.normal), normals[i]) > 0 ? D3(hit.position) : points[i]
                }
            }.flatMap { $0 }
        }
        func nearest(_ points: [D3]) -> [(point: D3, normal: D3)] {
            let block = 512
            return formParallelMap((points.count + block - 1) / block, threads: threads) { job -> [(point: D3, normal: D3)] in
                (job * block..<min(points.count, (job + 1) * block)).map { i in
                    guard let hit = tree.closest(to: V3(points[i])) else { return (points[i], .zero) }
                    return (D3(hit.position), D3(hit.normal))
                }
            }.flatMap { $0 }
        }

        var lines = 0, pins = 0
        for h in work.corner.indices where work.feature[h] && work.twin[h] > Int32(h) { lines += 1 }
        for v in 0..<work.vertexCount where pinned[v] { pins += 1 }
        note("\(lines) feature edges, \(pins) pinned vertices")
        var pulls = QuadField.bending(work, frames, rounds: 4)
        for t in pulls.indices {
            let local = (0..<3).reduce(0) { $0 + work.size[Int(work.corner[3 * t + $1])] } / 3
            pulls[t].weight = min(1, pulls[t].weight * local)
        }
        follow(plan.guides, on: work, frames, &pulls)
        let field = QuadField(work, frames, pulls: pulls, threads: threads)
        let chart = try QuadChart(work, frames, field)
        note("chart: \(chart.unknowns) raw whole unknowns, \(chart.realCount) real")
        let laid = try layout(chart, quads: plan.quads, rescue: structured || plan.rescue, blocked: structured, threads: threads, note: note)
        let grid = laid.grid
        var cage = grid.cage(pinned: pinned)
        note("\(cage.quads.count) quads, \(cage.broken) cells open")
        let planeOnly: Bool
        if let axis = plan.symmetryAxis, plan.closeSymmetry {
            planeOnly = !(0..<source.corner.count).contains { h in
                guard source.twin[h] < 0 else { return false }
                let a = Int(source.corner[h]), b = Int(source.corner[QuadSurface.next(h)])
                return abs(source.position[a][axis]) >= 1e-5 || abs(source.position[b][axis]) >= 1e-5
            }
        } else {
            planeOnly = false
        }
        func closeAndClean(_ c: inout QuadCage) -> Int {
            var rep = c.close()
            if let axis = plan.symmetryAxis, plan.closeSymmetry {
                c.normalizeSymmetryBorders(axis: axis, planeOnly: planeOnly)
                rep += c.close()
                c.normalizeSymmetryBorders(axis: axis, planeOnly: planeOnly)
                rep += c.closeSymmetryNotches(axis: axis) { p in
                    var q = p
                    for _ in 0..<4 {
                        q[axis] = 0
                        if let hit = tree.closest(to: V3(q)) { q = D3(hit.position) }
                    }
                    q[axis] = 0
                    return q
                }
                c.lockSymmetryBorders(axis: axis)
            }
            return rep
        }
        var repaired = closeAndClean(&cage)
        var laidScale = laid.scale
        // When a structured mesh is left with only a handful of repaired faces after closing, probe nearby
        // scales on the already-factored solve before falling back to further crease drops or full rebuilds.
        if structured && repaired > 0 && repaired <= 6 && grid.flipped.count <= 64,
           let wantedQuads = plan.quads, let solve = laid.solve, let sep = laid.separation {
            for fresh in [false, true] where repaired > 0 {
                for factor in [1.01, 0.99, 1.02, 0.98, 1.03, 0.97, 1.04, 0.96, 1.05, 0.95, 1.005, 0.995] {
                    var local = fresh ? QuadSeparation(solve) : sep
                    let s = laid.scale * factor
                    guard let values = try? solve.rounded(scale: s, keeping: &local) else { continue }
                    let (_, real) = solve.coordinates(values.map(Double.init), scale: s)
                    guard var candGrid = try? QuadGrid(chart, raw: solve.raw(values), real: real) else { continue }
                    guard abs(candGrid.quads / Double(wantedQuads) - 1) <= 0.12 else { continue }
                    if !candGrid.flipped.isEmpty && candGrid.flipped.count <= 128 { _ = candGrid.untangle() }
                    guard candGrid.flipped.count <= 16 else { continue }
                    var cand = candGrid.cage(pinned: pinned)
                    // Only swap to a nearby scale if it eliminates all repairs; taking a partial-repair cage
                    // from another scale moves `repairedPlaces` off `laid.scale` and stalls later trim rounds.
                    if closeAndClean(&cand) == 0 {
                        cage = cand
                        repaired = 0
                        laidScale = s
                        break
                    }
                }
            }
        }
        note("\(repaired) repaired")
        let patched = cage.quads.suffix(min(repaired, cage.quads.count)).map { quad -> D3 in
            let corners = (0..<(quad[3] < 0 ? 3 : 4)).map { cage.position[Int(quad[$0])] }
            return corners.reduce(D3.zero, +) / Double(corners.count)
        }
        let folded = grid.flipped.map { t in (0..<3).reduce(D3.zero) { $0 + work.position[Int(work.corner[3 * t + $1])] } / 3 }
        cage.untangle()
        var cancelled = cage.cancelIrregularPairs()
        note("\(cancelled) irregular pairs cancelled")
        cage.settle(rounds: 4, threads: threads, onto: onSource)
        let turned = cage.unfold(rounds: 8, nearest: nearest)
        note("\(turned) faces against the surface")
        func polishLines(_ c: inout QuadCage) {
            let saved = c.position
            c.evenLines(rounds: 6)
            if c.position != saved {
                c.settle(rounds: 2, threads: threads, onto: onSource)
                c.evenLines(rounds: 4)
                if c.unfold(rounds: 4, nearest: nearest) > 0 { c.position = saved }
            }
            if source.triangleCount >= 4096 {
                let beforeRelax = c.position
                c.relaxStretched(above: 2.4, rounds: 8, onto: onSource)
                if c.position != beforeRelax && c.unfold(rounds: 2, nearest: nearest) > 0 { c.position = beforeRelax }
            }
        }
        let unclosed = cage.unclosedPlaces(symmetryAxis: plan.closeSymmetry ? plan.symmetryAxis : nil, planeOnly: planeOnly)
        let totalSrc = source.vertexCount + source.triangleCount
        let srcStep = max(1, totalSrc / 20_000)
        func surfaceSamples() -> [V3] {
            stride(from: 0, to: totalSrc, by: srcStep).map { i in
                if i < source.vertexCount { return V3(source.position[i]) }
                let t = i - source.vertexCount
                let p0 = source.position[Int(source.corner[3 * t])]
                let p1 = source.position[Int(source.corner[3 * t + 1])]
                let p2 = source.position[Int(source.corner[3 * t + 2])]
                return V3((p0 + p1 + p2) / 3)
            }
        }
        struct Fit { let bwd, vMax, minAlign: Double; let irreg: Int; let aspect: Double }
        func measureFit(_ c: QuadCage, samples: [V3]) -> Fit {
            let me = max(c.meanEdgeLength(), 1e-20), vBlock = 512
            let vn = c.position.count, fn = c.quads.count
            let vMax = formParallelMap((vn + vBlock - 1) / vBlock, threads: threads) { job -> Double in
                var far = 0.0
                for i in job * vBlock..<min(vn, (job + 1) * vBlock) {
                    if let hit = tree.closest(to: V3(c.position[i])) { far = max(far, Double(hit.distance)) }
                }
                return far
            }.reduce(0, max) / me
            let minAlign = formParallelMap((fn + vBlock - 1) / vBlock, threads: threads) { job -> Double in
                var lo = 1.0
                for f in job * vBlock..<min(fn, (job + 1) * vBlock) {
                    let q = c.quads[f], n = q.w < 0 ? 3 : 4
                    let center = (0..<n).reduce(D3.zero) { $0 + c.position[Int(q[$1])] } / Double(n)
                    var nn = D3.zero
                    for k in 0..<n {
                        let a = D3(V3(c.position[Int(q[k])])), b = D3(V3(c.position[Int(q[(k + 1) % n])]))
                        nn += D3((a.y - b.y) * (a.z + b.z), (a.z - b.z) * (a.x + b.x), (a.x - b.x) * (a.y + b.y))
                    }
                    let nl = QuadMath.length(nn)
                    if nl > 1e-20, let hit = tree.closest(to: V3(center)) {
                        lo = min(lo, QuadMath.dot(nn / nl, D3(hit.normal)))
                    }
                }
                return lo
            }.reduce(1, min)
            var tris: [SIMD3<Int32>] = []
            tris.reserveCapacity(fn * 2)
            for q in c.quads {
                if q.w < 0 {
                    tris.append(SIMD3(q.x, q.y, q.z))
                } else {
                    tris.append(SIMD3(q.x, q.y, q.z))
                    tris.append(SIMD3(q.x, q.z, q.w))
                }
            }
            let resTree = SurfaceTree(positions: c.position.map { V3($0) }, triangles: tris)
            let sn = samples.count
            let bwd = formParallelMap((sn + vBlock - 1) / vBlock, threads: threads) { job -> Double in
                var far = 0.0
                for i in job * vBlock..<min(sn, (job + 1) * vBlock) {
                    if let hit = resTree.closest(to: samples[i]) { far = max(far, Double(hit.distance)) }
                }
                return far
            }.reduce(0, max) / me
            return Fit(bwd: bwd, vMax: vMax, minAlign: minAlign, irreg: c.irregularCount(), aspect: c.worstAspect())
        }
        // On structured/CAD inputs, even smooth crease lines before checking for pinched quads so grid-crossing
        // stretch is resolved in place without dropping the crease. If a dense structured mesh still has a
        // heavily stretched quad (e.g. locked between creases) or bridges a fine feature (>= 0.60 mean edge),
        // probe nearby scales on the already-factored solve.
        if structured && repaired == 0 && turned == 0 && unclosed.isEmpty {
            polishLines(&cage)
            if source.triangleCount >= 4096, let wantedQuads = plan.quads,
               let solve = laid.solve, let sep = laid.separation {
                let baseSharp = cage.sharpEdgeCount()
                var bestWorst = cage.worstAspect()
                if bestWorst > 2.85 {
                    for fresh in [false, true] where bestWorst > 2.85 {
                        for factor in [1.02, 0.98, 1.04, 0.96, 1.01, 0.99, 1.06, 0.94] {
                            var local = fresh ? QuadSeparation(solve) : sep
                            let s = laid.scale * factor
                            guard let values = try? solve.rounded(scale: s, keeping: &local) else { continue }
                            let (_, real) = solve.coordinates(values.map(Double.init), scale: s)
                            guard var candGrid = try? QuadGrid(chart, raw: solve.raw(values), real: real) else { continue }
                            guard abs(candGrid.quads / Double(wantedQuads) - 1) <= 0.12 else { continue }
                            if !candGrid.flipped.isEmpty && candGrid.flipped.count <= 32 { _ = candGrid.untangle() }
                            guard candGrid.flipped.isEmpty else { continue }
                            var cand = candGrid.cage(pinned: pinned)
                            guard closeAndClean(&cand) == 0 else { continue }
                            guard cand.sharpEdgeCount() >= baseSharp else { continue }
                            cand.untangle()
                            let candCancelled = cand.cancelIrregularPairs()
                            cand.settle(rounds: 4, threads: threads, onto: onSource)
                            guard cand.unfold(rounds: 8, nearest: nearest) == 0 else { continue }
                            guard cand.unclosedPlaces(symmetryAxis: plan.closeSymmetry ? plan.symmetryAxis : nil, planeOnly: planeOnly).isEmpty else { continue }
                            polishLines(&cand)
                            let cw = cand.worstAspect()
                            if cw < bestWorst - 1e-4 {
                                cage = cand
                                cancelled = candCancelled
                                bestWorst = cw
                                if bestWorst <= 2.80 { break }
                            }
                        }
                    }
                }
                if bestWorst > 3.0 {
                    let extraFactors = [0.995, 1.005, 0.985, 1.015, 0.97, 1.03, 0.95, 1.05, 0.93, 1.07, 0.92, 0.90, 0.88]
                    var bestFound: (cage: QuadCage, cancelled: Int, aspect: Double, sharp: Int)?
                    for keepRatio in [0.96, 0.92] {
                        let sharpFloor = Int((Double(baseSharp) * keepRatio).rounded(.down))
                        for fresh in [false, true] {
                            for factor in extraFactors {
                                var local = fresh ? QuadSeparation(solve) : sep
                                let s = laidScale * factor
                                guard let values = try? solve.rounded(scale: s, keeping: &local) else { continue }
                                let (_, real) = solve.coordinates(values.map(Double.init), scale: s)
                                guard var candGrid = try? QuadGrid(chart, raw: solve.raw(values), real: real) else { continue }
                                guard abs(candGrid.quads / Double(wantedQuads) - 1) <= 0.12 else { continue }
                                if !candGrid.flipped.isEmpty && candGrid.flipped.count <= 32 { _ = candGrid.untangle() }
                                guard candGrid.flipped.count <= 4 else { continue }
                                var cand = candGrid.cage(pinned: pinned)
                                guard closeAndClean(&cand) == 0 else { continue }
                                let cs = cand.sharpEdgeCount()
                                guard cs >= sharpFloor else { continue }
                                cand.untangle()
                                let candCancelled = cand.cancelIrregularPairs()
                                cand.settle(rounds: 4, threads: threads, onto: onSource)
                                guard cand.unfold(rounds: 8, nearest: nearest) == 0 else { continue }
                                guard cand.unclosedPlaces(symmetryAxis: plan.closeSymmetry ? plan.symmetryAxis : nil, planeOnly: planeOnly).isEmpty else { continue }
                                polishLines(&cand)
                                let cw = cand.worstAspect()
                                guard cw < bestWorst - 1e-4 else { continue }
                                let better: Bool
                                if let prev = bestFound {
                                    let nowOk = cw <= 2.95, prevOk = prev.aspect <= 2.95
                                    if nowOk != prevOk { better = nowOk }
                                    else if nowOk { better = cs > prev.sharp || (cs == prev.sharp && cw < prev.aspect - 1e-4) }
                                    else { better = cw < prev.aspect - 1e-4 }
                                } else {
                                    better = true
                                }
                                if better { bestFound = (cand, candCancelled, cw, cs) }
                                if cw <= 2.90 && cs >= baseSharp { break }
                            }
                            if let found = bestFound, found.aspect <= 2.95 { break }
                        }
                        if let found = bestFound, found.aspect <= 3.0 { break }
                    }
                    if let found = bestFound, found.aspect < bestWorst - 1e-4 {
                        cage = found.cage
                        cancelled = found.cancelled
                        bestWorst = found.aspect
                    }
                }
                let samples = surfaceSamples()
                let baseFit = measureFit(cage, samples: samples)
                let fitSharpFloor = max(baseSharp, cage.sharpEdgeCount())
                if baseFit.bwd >= 0.60 {
                    var bestFit = baseFit
                    let aspectCap = max(baseFit.aspect, 2.85)
                    let irregCap = baseFit.irreg + 4
                    for fresh in [false, true] where bestFit.bwd >= 0.60 {
                        for factor in [1.01, 0.99, 1.02, 0.98, 1.03, 0.97, 1.04, 0.96, 1.05, 0.95, 1.06, 0.94, 1.005, 0.995] {
                            var local = fresh ? QuadSeparation(solve) : sep
                            let s = laid.scale * factor
                            guard let values = try? solve.rounded(scale: s, keeping: &local) else { continue }
                            let (_, real) = solve.coordinates(values.map(Double.init), scale: s)
                            guard var candGrid = try? QuadGrid(chart, raw: solve.raw(values), real: real) else { continue }
                            guard abs(candGrid.quads / Double(wantedQuads) - 1) <= 0.12 else { continue }
                            if !candGrid.flipped.isEmpty && candGrid.flipped.count <= 32 { _ = candGrid.untangle() }
                            guard candGrid.flipped.count <= 4 else { continue }
                            var cand = candGrid.cage(pinned: pinned)
                            guard closeAndClean(&cand) == 0 else { continue }
                            guard cand.sharpEdgeCount() >= fitSharpFloor else { continue }
                            cand.untangle()
                            let candCancelled = cand.cancelIrregularPairs()
                            cand.settle(rounds: 4, threads: threads, onto: onSource)
                            guard cand.unfold(rounds: 8, nearest: nearest) == 0 else { continue }
                            guard cand.unclosedPlaces(symmetryAxis: plan.closeSymmetry ? plan.symmetryAxis : nil, planeOnly: planeOnly).isEmpty else { continue }
                            polishLines(&cand)
                            let fit = measureFit(cand, samples: samples)
                            if fit.aspect <= aspectCap && fit.irreg <= irregCap && fit.minAlign >= 0.01 && fit.bwd < bestFit.bwd - 1e-3 {
                                cage = cand
                                cancelled = candCancelled
                                bestFit = fit
                                if bestFit.bwd <= 0.55 { break }
                            }
                        }
                    }
                }
            }
        }
        let pinchRatio = 6.0, pinchThin = 0.2 * plain
        var pinched: [D3] = []
        for (f, q) in cage.quads.enumerated() where q.w >= 0 {
            let p0 = cage.position[Int(q.x)], p1 = cage.position[Int(q.y)], p2 = cage.position[Int(q.z)], p3 = cage.position[Int(q.w)]
            let a = (QuadMath.length(p1 - p0) + QuadMath.length(p3 - p2)) * 0.5
            let b = (QuadMath.length(p2 - p1) + QuadMath.length(p0 - p3)) * 0.5
            let lo = min(a, b), hi = max(a, b)
            guard lo < pinchThin, hi > pinchRatio * max(lo, 1e-20) else { continue }
            // Only flag slivers pinned beside an interior feature line (not pure open borders).
            let onInteriorLine = (0..<4).contains { k in
                let bit = UInt8(1 << k)
                return (cage.lines[f] & bit) != 0 && (cage.lines[f] & (bit << 4)) == 0
            } || (cage.lines[f] & 0xF0 == 0 && (0..<4).contains { cage.hold[Int(q[$0])] != .free })
            if onInteriorLine { pinched.append((p0 + p1 + p2 + p3) * 0.25) }
        }
        var flippedPlaces: [D3] = []
        if turned > 0 {
            let centers = cage.quads.map { q -> D3 in
                let n = q.w < 0 ? 3 : 4
                return (0..<n).reduce(D3.zero) { $0 + cage.position[Int(q[$1])] } / Double(n)
            }
            let src = nearest(centers)
            for (f, q) in cage.quads.enumerated() {
                let a = cage.position[Int(q.x)], b = cage.position[Int(q.y)], c = cage.position[Int(q.z)]
                let n = q.w < 0 ? QuadMath.cross(b - a, c - a) : QuadMath.cross(c - a, cage.position[Int(q.w)] - b)
                if QuadMath.dot(n, src[f].normal) < 0 { flippedPlaces.append(centers[f]) }
            }
        }
        // On dense smooth surfaces, if rounding landed on a grid phase that bridges a narrow groove or ridge
        // (>= 0.90 mean edge), lifts a vertex far off the surface during unfolding (>= 0.20 mean edge), or leaves
        // a face grazing the tangent plane (< 0.01 cosine, vulnerable to Float truncation), probe nearby scales
        // on the already-factored solve and keep the cleanest phase that stays tight to the surface.
        if !structured && source.triangleCount >= 4096 && repaired == 0 && turned == 0 && unclosed.isEmpty && pinched.isEmpty,
           let wantedQuads = plan.quads, let solve = laid.solve, let sep = laid.separation {
            let samples = surfaceSamples()
            let baseFit = measureFit(cage, samples: samples)
            let aspectCap = max(baseFit.aspect, 5.8)
            func isTight(_ m: Fit) -> Bool { m.bwd < 0.90 && m.vMax < 0.20 && m.minAlign >= 0.01 && m.aspect <= aspectCap }
            func rank(_ m: Fit) -> (Int, Int, Double, Int) {
                if isTight(m) { return (0, m.irreg, max(m.bwd, m.vMax), 0) }
                return (m.minAlign >= 0.01 ? 1 : 2, 0, max(m.bwd, m.vMax), m.irreg)
            }
            if !isTight(baseFit) {
                var bestFit = baseFit
                let factors = [1.01, 0.99, 1.02, 0.98, 1.03, 0.97, 1.04, 0.96, 1.005, 0.995, 1.015, 0.985, 1.025, 0.975, 1.05, 0.95, 1.06, 0.94]
                for fresh in [false, true] where !isTight(bestFit) {
                    for factor in factors {
                        var local = fresh ? QuadSeparation(solve) : sep
                        let s = laidScale * factor
                        guard let values = try? solve.rounded(scale: s, keeping: &local) else { continue }
                        let (_, real) = solve.coordinates(values.map(Double.init), scale: s)
                        guard var candGrid = try? QuadGrid(chart, raw: solve.raw(values), real: real) else { continue }
                        guard abs(candGrid.quads / Double(wantedQuads) - 1) <= 0.12 else { continue }
                        if !candGrid.flipped.isEmpty && candGrid.flipped.count <= 32 { _ = candGrid.untangle() }
                        guard candGrid.flipped.count <= 4 else { continue }
                        var cand = candGrid.cage(pinned: pinned)
                        guard closeAndClean(&cand) == 0 else { continue }
                        cand.untangle()
                        let candCancelled = cand.cancelIrregularPairs()
                        cand.settle(rounds: 4, threads: threads, onto: onSource)
                        guard cand.unfold(rounds: 8, nearest: nearest) == 0 else { continue }
                        guard cand.unclosedPlaces(symmetryAxis: plan.closeSymmetry ? plan.symmetryAxis : nil, planeOnly: planeOnly).isEmpty else { continue }
                        if cand.worstAspect() > aspectCap {
                            let saved = cand.position
                            cand.relaxStretched(above: 3.5, rounds: 8, onto: onSource)
                            if cand.position != saved && cand.unfold(rounds: 2, nearest: nearest) > 0 { cand.position = saved }
                        }
                        let fit = measureFit(cand, samples: samples)
                        if rank(fit) < rank(bestFit) {
                            cage = cand
                            cancelled = candCancelled
                            bestFit = fit
                            if isTight(bestFit) && bestFit.irreg <= baseFit.irreg - 2 && bestFit.bwd <= 0.85 { break }
                        }
                    }
                }
            }
        }
        let outcome = QuadOutcome(position: cage.position, faces: cage.quads, lines: cage.lines, repaired: repaired,
                                  flipped: turned, repairedPlaces: patched, trouble: patched + folded,
                                  pinched: pinched, flippedPlaces: flippedPlaces, unclosedPlaces: unclosed,
                                  cancelled: cancelled)
        return (outcome, prepared)
    }

    /// Add each guide's direction to the pull of the triangles within a quad and a half of it.
    private static func follow(_ guides: [QuadGuide], on work: QuadSurface, _ frames: QuadFrames, _ pulls: inout [QuadPull]) {
        for guide in guides where guide.points.count >= 2 && guide.strength > 0 {
            var low = guide.points[0], high = guide.points[0]
            for p in guide.points { (low, high) = (pointwiseMin(low, p), pointwiseMax(high, p)) }
            for t in 0..<work.triangleCount {
                let corners = (0..<3).map { Int(work.corner[3 * t + $0]) }
                let center = (work.position[corners[0]] + work.position[corners[1]] + work.position[corners[2]]) / 3
                let reach = 1.5 * (work.size[corners[0]] + work.size[corners[1]] + work.size[corners[2]]) / 3
                guard pointwiseMin(center - low + D3(repeating: reach), high - center + D3(repeating: reach)).min() >= 0 else { continue }
                var nearest = Double.infinity, along = D3.zero
                for i in 1..<guide.points.count {
                    let a = guide.points[i - 1], d = guide.points[i] - a, span = QuadMath.dot(d, d)
                    guard span > 0 else { continue }
                    let s = max(0, min(1, QuadMath.dot(center - a, d) / span)), gap = QuadMath.length(center - (a + d * s))
                    if gap < nearest - 1e-9 * reach { (nearest, along) = (gap, d) }
                }
                guard nearest < reach else { continue }
                let angle = frames.angle(t, of: along), fade = 1 - nearest / reach
                let weight = 8 * guide.strength * fade * fade
                let sum = pulls[t].direction * pulls[t].weight + D2(cos(4 * angle), sin(4 * angle)) * weight
                let size = (sum * sum).sum().squareRoot()
                pulls[t] = size > 0 ? QuadPull(direction: sum / size, weight: size) : QuadPull()
            }
        }
    }

    private struct LayoutResult {
        let grid: QuadGrid
        let solve: QuadSolve?
        let scale: Double
        let separation: QuadSeparation?
    }

    /// Solve for the grid, round it, and where the result folds over itself
    /// weigh the folded triangles more and try again. The fewest folds win.
    private static func layout(_ chart: QuadChart, quads: Int?, rescue: Bool, blocked: Bool, threads: Int, note: (String) -> Void) throws -> LayoutResult {
        let work = chart.mesh
        func spread(from seeds: [Int], _ factors: [Double], into stiff: inout [Double]) {
            var ring = [Int](repeating: factors.count, count: work.vertexCount)
            for v in seeds { ring[v] = 0 }
            for level in 0..<(factors.count - 1) {
                var next = ring
                for v in 0..<work.vertexCount where ring[v] == level {
                    work.forEachNeighbor(v) { other, _ in next[other] = min(next[other], level + 1) }
                }
                ring = next
            }
            for t in 0..<work.triangleCount {
                let nearest = (0..<3).map { ring[Int(work.corner[3 * t + $0])] }.min()!
                if nearest < factors.count { stiff[t] *= factors[nearest] }
            }
        }
        // Triangles at a singular vertex are the first to fold, so they start out firmer.
        var stiff = [Double](repeating: 1, count: work.triangleCount)
        spread(from: (0..<work.vertexCount).filter { chart.isSingular[$0] }, [4, 2], into: &stiff)
        var scale = 1.0, separation: QuadSeparation?, cache: QuadSolve.Cache?
        var best: (grid: QuadGrid, overCap: Bool, folds: Int, off: Bool, solve: QuadSolve, scale: Double)?
        var stalled = 0, prevFolded: [Int] = [], prevDemands = -1
        func isOff(_ g: QuadGrid) -> Bool { quads.map { abs(g.quads / Double($0) - 1) > 0.08 } ?? false }
        func isOverCap(_ g: QuadGrid) -> Bool { quads.map { abs(g.quads / Double($0) - 1) > 0.12 } ?? false }
        func tryScale(_ solve: QuadSolve, _ s: Double, fresh: Bool, from sep: QuadSeparation) throws -> (QuadGrid, Int, Bool, QuadSeparation) {
            var local = fresh ? QuadSeparation(solve) : sep
            let values = try solve.rounded(scale: s, keeping: &local)
            let (_, real) = solve.coordinates(values.map(Double.init), scale: s)
            let g = try QuadGrid(chart, raw: solve.raw(values), real: real)
            return (g, g.flipped.count, isOff(g), local)
        }
        for pass in 0..<6 {
            let solve = QuadSolve(chart, stiff: stiff, threads: threads, cache: cache, blocked: blocked)
            cache = solve.cache
            note("pass \(pass): solved, \(solve.free.count) free whole unknowns")
            if separation == nil { separation = QuadSeparation(solve) }
            var grid: QuadGrid?
            for _ in 0..<3 {
                let values = try solve.rounded(scale: scale, keeping: &separation!)
                let (_, real) = solve.coordinates(values.map(Double.init), scale: scale)
                grid = try QuadGrid(chart, raw: solve.raw(values), real: real)
                if grid!.flipped.count * 40 > work.triangleCount { break }
                guard let quads else { break }
                let ratio = max(0.25, min(4, Double(quads) / max(grid!.quads, 1)))
                if abs(ratio - 1) < 0.04 { break }
                scale *= ratio.squareRoot()
            }
            // A single unlucky greedy rounding can cascade into many folded triangles, whose negative signed
            // area also makes `grid.quads` look artificially close to the target. Probe nearby scales first;
            // rank non-catastrophic grids ahead of quad-count closeness, and if the initial scale was still
            // uncalibrated (all clean candidates outside 12%), retarget from the first clean candidate's true
            // quad count so we do not abort the pass and drop intact feature lines near bogus folds.
            if rescue, let wanted = quads, let current = grid, current.flipped.count * 40 > work.triangleCount {
                let thresh = work.triangleCount / 40
                func catKey(_ g: QuadGrid, _ folds: Int, _ off: Bool) -> (Int, Int, Int, Int) {
                    (folds > thresh ? 1 : 0, isOverCap(g) ? 1 : 0, off ? 1 : 0, folds)
                }
                var bestHere = (current, current.flipped.count, isOff(current), scale, separation!)
                let baseSep = separation!
                var firstNonCat: (scale: Double, quads: Double)?
                func consider(_ s: Double) -> Bool {
                    guard let cand = try? tryScale(solve, s, fresh: true, from: baseSep) else { return false }
                    let nonCat = cand.1 <= thresh
                    if nonCat && firstNonCat == nil { firstNonCat = (s, cand.0.quads) }
                    if catKey(cand.0, cand.1, cand.2) < catKey(bestHere.0, bestHere.1, bestHere.2) {
                        bestHere = (cand.0, cand.1, cand.2, s, cand.3)
                        return nonCat && !cand.2
                    }
                    return false
                }
                var rescued = false
                for factor in [1.02, 0.98, 1.04, 0.96, 1.06, 0.94] {
                    if consider(scale * factor) { rescued = true; break }
                }
                if !rescued, isOverCap(bestHere.0) || bestHere.1 > thresh, let nc = firstNonCat {
                    let ratio = max(0.25, min(4, Double(wanted) / max(nc.quads, 1)))
                    let target = nc.scale * ratio.squareRoot()
                    for factor in [1.0, 0.98, 1.02, 0.96, 1.04] {
                        if consider(target * factor) { break }
                    }
                }
                if bestHere.1 <= thresh && bestHere.2 {
                    let ratio = max(0.25, min(4, Double(wanted) / max(bestHere.0.quads, 1)))
                    bestHere.3 *= ratio.squareRoot()
                }
                (grid, scale, separation) = (bestHere.0, bestHere.3, bestHere.4)
            }
            let folded = grid!.flipped
            let off = isOff(grid!)
            let overCap = rescue && isOverCap(grid!)
            let thresh = work.triangleCount / 40
            note("pass \(pass): \(grid!.quads) quads, \(folded.count) folded")
            if best == nil || (overCap ? 1 : 0, folded.count, off ? 1 : 0) < (best!.overCap ? 1 : 0, best!.folds, best!.off ? 1 : 0) {
                best = (grid!, overCap, folded.count, off, solve, scale)
                stalled = 0
            } else if !overCap || folded.count > thresh {
                stalled += 1
            }
            if folded.isEmpty && !off { break }
            // A layout folded all over, as under more crease lines than the quads can follow,
            // is not one that more weight irons out.
            if folded.count * 40 > work.triangleCount { break }
            let demands = separation!.demands.count
            if stalled >= 3 || (stalled >= 2 && demands == prevDemands && folded == prevFolded) { break }
            prevFolded = folded
            prevDemands = demands
            var seeds: [Int] = []
            for t in folded { for i in 0..<3 { seeds.append(Int(work.corner[3 * t + i])) } }
            spread(from: seeds, [2, 1.5, 1.2], into: &stiff)
        }
        var chosen = best!.grid
        if rescue && !chosen.flipped.isEmpty && chosen.flipped.count * 20 <= work.triangleCount {
            _ = chosen.untangle()
        }
        // When only a handful of folded triangles remain (typically integer-locked), probe nearby scales on the
        // already-factored solve with the accumulated separation demands before spending another full round.
        if rescue, quads != nil, let b = best, !chosen.flipped.isEmpty && chosen.flipped.count <= 32 {
            var bestCount = chosen.flipped.count, bestOff = isOff(chosen)
            func probe(_ factors: [Double], fresh: Bool) {
                for factor in factors {
                    guard var cand = try? tryScale(b.solve, b.scale * factor, fresh: fresh, from: separation!) else { continue }
                    if !cand.0.flipped.isEmpty && cand.0.flipped.count <= 128 { _ = cand.0.untangle() }
                    let cf = cand.0.flipped.count, co = isOff(cand.0)
                    guard !co else { continue }
                    if cf < bestCount || (bestOff && cf <= bestCount) {
                        chosen = cand.0
                        bestCount = cf
                        bestOff = co
                        if cf == 0 { return }
                    }
                }
            }
            probe([1.01, 0.99, 1.02, 0.98, 1.03, 0.97], fresh: false)
            if bestCount > 0 && bestCount <= 8 {
                probe([1.005, 0.995, 1.015, 0.985, 1.04, 0.96], fresh: false)
            }
            if bestCount > 0 && bestCount <= 8 {
                probe([1.01, 0.99, 1.025, 0.975], fresh: true)
            }
        }
        return LayoutResult(grid: chosen, solve: best?.solve, scale: best?.scale ?? scale, separation: separation)
    }
}
