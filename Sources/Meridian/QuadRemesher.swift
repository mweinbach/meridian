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
        let plain: Double
        if let existing {
            (tree, work, frames, pinned) = (existing.tree, existing.work, existing.frames, existing.pinned)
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
            var mesher = QuadWorkingMesher(first, ratio: 0.2, threads: threads)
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
            note("working surface \(work.triangleCount) triangles")
            guard work.triangleCount >= 4 else { throw ModelingError("The surface is too small for quads of that size") }
            frames = QuadFrames(work)
        }
        let prepared = Prepared(tree: tree, work: work, frames: frames, pinned: pinned)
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
        let grid = try layout(chart, quads: plan.quads, threads: threads, note: note)
        var cage = grid.cage(pinned: pinned)
        note("\(cage.quads.count) quads, \(cage.broken) cells open")
        var repaired = cage.close()
        let planeOnly: Bool
        if let axis = plan.symmetryAxis, plan.closeSymmetry {
            planeOnly = !(0..<source.corner.count).contains { h in
                guard source.twin[h] < 0 else { return false }
                let a = Int(source.corner[h]), b = Int(source.corner[QuadSurface.next(h)])
                return abs(source.position[a][axis]) >= 1e-5 || abs(source.position[b][axis]) >= 1e-5
            }
            cage.normalizeSymmetryBorders(axis: axis, planeOnly: planeOnly)
            repaired += cage.close()
            cage.normalizeSymmetryBorders(axis: axis, planeOnly: planeOnly)
            repaired += cage.closeSymmetryNotches(axis: axis) { p in
                var q = p
                for _ in 0..<4 {
                    q[axis] = 0
                    if let hit = tree.closest(to: V3(q)) { q = D3(hit.position) }
                }
                q[axis] = 0
                return q
            }
            cage.lockSymmetryBorders(axis: axis)
        } else {
            planeOnly = false
        }
        note("\(repaired) repaired")
        let patched = cage.quads.suffix(min(repaired, cage.quads.count)).map { quad -> D3 in
            let corners = (0..<(quad[3] < 0 ? 3 : 4)).map { cage.position[Int(quad[$0])] }
            return corners.reduce(D3.zero, +) / Double(corners.count)
        }
        let folded = grid.flipped.map { t in (0..<3).reduce(D3.zero) { $0 + work.position[Int(work.corner[3 * t + $1])] } / 3 }
        cage.untangle()
        let cancelled = cage.cancelIrregularPairs()
        note("\(cancelled) irregular pairs cancelled")
        cage.settle(rounds: 4, threads: threads, onto: onSource)
        let turned = cage.unfold(rounds: 8, nearest: nearest)
        note("\(turned) faces against the surface")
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
        let unclosed = cage.unclosedPlaces(symmetryAxis: plan.closeSymmetry ? plan.symmetryAxis : nil, planeOnly: planeOnly)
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
                    if gap < nearest { (nearest, along) = (gap, d) }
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

    /// Solve for the grid, round it, and where the result folds over itself
    /// weigh the folded triangles more and try again. The fewest folds win.
    private static func layout(_ chart: QuadChart, quads: Int?, threads: Int, note: (String) -> Void) throws -> QuadGrid {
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
        var scale = 1.0, separation: QuadSeparation?, symbolic: QuadFactor.Symbolic?
        var best: (grid: QuadGrid, folds: Int, off: Bool)?
        var stalled = 0, prevFolded: [Int] = [], prevDemands = -1
        for pass in 0..<6 {
            let solve = QuadSolve(chart, stiff: stiff, threads: threads, symbolic: symbolic)
            symbolic = solve.symbolic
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
            let folded = grid!.flipped
            let off = quads.map { abs(grid!.quads / Double($0) - 1) > 0.08 } ?? false
            note("pass \(pass): \(grid!.quads) quads, \(folded.count) folded")
            if best == nil || (folded.count, off ? 1 : 0) < (best!.folds, best!.off ? 1 : 0) {
                best = (grid!, folded.count, off)
                stalled = 0
            } else {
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
        return best!.grid
    }
}
