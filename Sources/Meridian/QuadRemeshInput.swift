import Foundation

/// The source of a quad retopology as plain triangles in the remesher's own
/// coordinates: centered, scaled to a unit size, cut at the mirror plane.
struct QuadRemeshInput {
    /// The quads of every shell, numbered together, still in the remesher's coordinates.
    struct Built {
        var position: [D3] = []
        var faces: [[Int]] = []
        /// Edges to mark sharp, as vertex pairs.
        var sharp: [(Int, Int)] = []
        /// Vertices of the open border that lies on the mirror plane.
        var onPlane: [Bool] = []
        /// Reusable normalized source tree when a single unclipped, unflipped shell without filled holes was built.
        var tree: SurfaceTree?
    }

    /// What to build, in the remesher's coordinates.
    struct Request {
        /// Wanted number of quads over both halves of a mirrored surface, or nil when `edge` decides.
        var quads: Int?
        /// Wanted quad edge when `quads` is nil.
        var edge: Double?
        var adaptive = 0.0
        var sharp = true
        var sharpAngle = 40 * Double.pi / 180
        var guides: [QuadGuide] = []
        var threads = 1
    }

    /// Counts gathered while building.
    struct Tally {
        var repairedFaces = 0, shells = 0, droppedShells = 0, filledHoles = 0
        /// Middles of the repaired faces, of the feature lines left out, and of any unclosed sides, in the remesher's coordinates.
        var repairedPlaces: [D3] = [], droppedLines: [D3] = [], unclosedPlaces: [D3] = []
    }

    var position: [D3]
    var corner: [Int32]
    /// Per half-edge: a marked sharp edge or a part border of the source.
    var marked: [Bool]
    /// Per vertex, how many times coarser than elsewhere the quads are.
    var size: [Double]
    let center: D3
    let scale: Double
    let axis: Int?
    /// Whether the negative side of the mirror plane is the one kept, so the work was done on its reflection.
    var reflected = false
    /// Points of the kept source, for measuring how far the result strays.
    var keptSamples: [D3] = []

    /// Triangles already centered and scaled to a unit size. Points that coincide are joined and the surface is
    /// cut at the mirror plane.
    init(position: [D3], corner: [Int32], marked: [Bool], size: [Double], center: D3, scale: Double, axis: Int?) {
        (self.position, self.corner, self.marked, self.size) = (position, corner, marked, size)
        (self.center, self.scale, self.axis) = (center, scale, axis)
        // Imports that mark every edge sharp say nothing about where the creases are.
        if 4 * marked.filter({ $0 }).count > marked.count { self.marked = [Bool](repeating: false, count: marked.count) }
        joinShortEdges()
        if let axis { clip(axis) }
    }

    /// Join the two ends of every edge shorter than a millionth of the surface's size and drop the triangles that
    /// close up. Booleans and imports leave such pairs of points, with slivers between them that have no direction.
    private mutating func joinShortEdges() {
        var stands = Array(0..<position.count), joined = false
        func root(_ v: Int) -> Int {
            var v = v
            while stands[v] != v { v = stands[v] }
            return v
        }
        for h in corner.indices {
            let a = root(Int(corner[h])), b = root(Int(corner[QuadSurface.next(h)]))
            guard a != b, QuadMath.length(position[a] - position[b]) < 1e-6 else { continue }
            stands[max(a, b)] = min(a, b)
            joined = true
        }
        guard joined else { return }
        var corners: [Int32] = [], marks: [Bool] = []
        for t in 0..<corner.count / 3 {
            let kept = (0..<3).map { Int32(root(Int(corner[3 * t + $0]))) }
            guard kept[0] != kept[1], kept[1] != kept[2], kept[2] != kept[0] else { continue }
            corners += kept
            marks += marked[3 * t..<3 * t + 3]
        }
        (corner, marked) = (corners, marks)
    }

    /// Keep what lies on the positive side of the plane, cutting the triangles that cross it.
    private mutating func clip(_ axis: Int) {
        // Match `joinShortEdges` and the `onPlane` seam check (1e-6) so rounding or tiny tilt does not
        // slice a symmetry seam into sub-micron slivers along the mirror plane.
        for v in position.indices where abs(position[v][axis]) < 1e-6 { position[v][axis] = 0 }
        var cuts: [EdgeKey: Int32] = [:], corners: [Int32] = [], marks: [Bool] = []
        for t in 0..<corner.count / 3 {
            var ring: [(vertex: Int32, mark: Bool)] = []
            for i in 0..<3 {
                let h = 3 * t + i, a = Int(corner[h]), b = Int(corner[QuadSurface.next(h)])
                let da = position[a][axis], db = position[b][axis]
                if da >= 0 { ring.append((Int32(a), marked[h])) }
                guard da * db < 0 else { continue }
                var cut = cuts[EdgeKey(a, b)]
                if cut == nil {
                    // From the lower index to the higher, so both sides of the edge get the same point.
                    let (first, second) = a < b ? (a, b) : (b, a)
                    let s = position[first][axis] / (position[first][axis] - position[second][axis])
                    var p = position[first] + (position[second] - position[first]) * s
                    p[axis] = 0
                    cut = Int32(position.count)
                    position.append(p)
                    size.append(size[first] + (size[second] - size[first]) * s)
                    cuts[EdgeKey(a, b)] = cut
                }
                ring.append((cut!, da < 0 && marked[h]))
            }
            guard ring.count >= 3, ring.contains(where: { position[Int($0.vertex)][axis] > 0 }) else { continue }
            for j in 1..<(ring.count - 1) {
                corners += [ring[0].vertex, ring[j].vertex, ring[j + 1].vertex]
                marks += [j == 1 && ring[0].mark, ring[j].mark, j + 1 == ring.count - 1 && ring[j + 1].mark]
            }
        }
        (corner, marked) = (corners, marks)
    }

    /// Close border loops shorter than `limit` around with a fan about their middle.
    /// Loops on the mirror plane stay open: the other half closes them.
    private mutating func fillHoles(shorterThan limit: Double, area: Double, twin: [Int32]) -> Int {
        var leaving = [Int32](repeating: -1, count: position.count), tangled = [Bool](repeating: false, count: position.count)
        for h in corner.indices where twin[h] < 0 {
            let v = Int(corner[h])
            if leaving[v] >= 0 { tangled[v] = true }
            leaving[v] = Int32(h)
        }
        var seen = [Bool](repeating: false, count: corner.count), filled = 0
        for start in corner.indices where twin[start] < 0 && !seen[start] {
            var loop: [Int] = [], h = start, simple = true
            while !seen[h] {
                seen[h] = true
                loop.append(h)
                let v = Int(corner[QuadSurface.next(h)])
                if tangled[v] || leaving[v] < 0 { simple = false }
                guard leaving[v] >= 0 else { break }
                h = Int(leaving[v])
            }
            guard simple, h == start, loop.count >= 3 else { continue }
            var around = 0.0, middle = D3.zero, coarse = 0.0
            for h in loop {
                let a = position[Int(corner[h])]
                around += QuadMath.length(position[Int(corner[QuadSurface.next(h)])] - a)
                middle += a
                coarse += size[Int(corner[h])]
            }
            guard around < limit, around * around / (4 * .pi) < 0.02 * area else { continue }
            if let axis, loop.allSatisfy({ position[Int(corner[$0])][axis] == 0 }) { continue }
            let hub = Int32(position.count)
            position.append(middle / Double(loop.count))
            size.append(coarse / Double(loop.count))
            for h in loop {
                corner += [corner[QuadSurface.next(h)], corner[h], hub]
                marked += [false, false, false]
            }
            filled += 1
        }
        return filled
    }

    /// Give every fan of triangles around a vertex its own vertex, so that none is a pinch point.
    private mutating func separateFans(twin: [Int32]) -> Bool {
        var done = [Bool](repeating: false, count: corner.count), taken = [Bool](repeating: false, count: position.count)
        var split = false
        for seed in corner.indices where !done[seed] {
            let v = Int(corner[seed])
            var fan = [seed], h = seed
            // Counterclockwise to the border or back to the start, then the other way if a border stopped it.
            while true {
                let g = Int(twin[QuadSurface.prev(h)])
                if g < 0 || g == seed { h = g; break }
                fan.append(g)
                h = g
            }
            if h < 0 {
                h = seed
                while twin[h] >= 0 {
                    h = QuadSurface.next(Int(twin[h]))
                    fan.append(h)
                }
            }
            for h in fan { done[h] = true }
            if taken[v] {
                for h in fan { corner[h] = Int32(position.count) }
                position.append(position[v])
                size.append(size[v])
                split = true
            }
            taken[v] = true
        }
        return split
    }

    /// Remesh shell by shell and number the results together.
    mutating func run(_ request: Request, tally: inout Tally) throws -> Built {
        var area = 0.0
        for t in 0..<corner.count / 3 {
            let a = position[Int(corner[3 * t])], b = position[Int(corner[3 * t + 1])], c = position[Int(corner[3 * t + 2])]
            area += QuadMath.length(QuadMath.cross(b - a, c - a)) / 2
        }
        guard area > 0 else {
            throw ModelingError(axis == nil ? "The surface to retopologize has no area" : "Nothing lies on the positive side of the symmetry plane")
        }
        // With a mirror plane each half carries half the quads.
        let edge = request.quads.map { (area / (Double($0) / (axis == nil ? 1 : 2))).squareRoot() } ?? request.edge!
        guard area / (edge * edge) <= Double(QuadRemesher.maximumQuads) * (axis == nil ? 1 : 0.5) else {
            throw ModelingError("edgeLength \(Float(edge * scale)) asks for about \(Int(area / (edge * edge)) * (axis == nil ? 1 : 2)) quads; "
                + "at most \(QuadRemesher.maximumQuads) are built")
        }
        var twin = QuadSurface.twins(corner, vertices: position.count)
        tally.filledHoles = fillHoles(shorterThan: 4 * edge, area: area, twin: twin)
        if tally.filledHoles > 0 { twin = QuadSurface.twins(corner, vertices: position.count) }
        let didSplit = separateFans(twin: twin)

        // Closed shells that are inside out are turned for the work and turned back at the end.
        var whole = QuadSurface(position: position, corner: corner, size: size, twin: didSplit ? nil : twin)
        var turned: [Bool] = []
        var shellLists = whole.shells()
        for shell in shellLists {
            var volume = 0.0, closed = true
            for t in shell {
                let h = 3 * Int(t)
                if whole.twin[h] < 0 || whole.twin[h + 1] < 0 || whole.twin[h + 2] < 0 { closed = false }
                volume += QuadMath.dot(position[Int(corner[h])], QuadMath.cross(position[Int(corner[h + 1])], position[Int(corner[h + 2])]))
            }
            turned.append(closed && volume < 0)
            guard closed && volume < 0 else { continue }
            for t in shell {
                let h = 3 * Int(t)
                corner.swapAt(h + 1, h + 2)
                marked.swapAt(h, h + 2)
            }
        }
        if turned.contains(true) {
            whole = QuadSurface(position: position, corner: corner, size: size)
            shellLists = whole.shells()
        }
        if request.sharp { whole.markCreases(angle: request.sharpAngle, marked: marked, shortest: 1.5 * edge) }

        var built = Built(), singleTree: SurfaceTree?
        for (index, list) in shellLists.enumerated() {
            let shell = whole.extracting(list)
            let own = (0..<shell.triangleCount).reduce(0) { $0 + shell.area($1) }, wanted = own / (edge * edge)
            guard wanted >= 2 else {
                tally.droppedShells += 1
                continue
            }
            tally.shells += 1
            keptSamples.reserveCapacity(keptSamples.count + shell.vertexCount + shell.triangleCount)
            keptSamples.append(contentsOf: shell.position)
            let sp = shell.position, sc = shell.corner
            for t in 0..<shell.triangleCount {
                let p0 = sp[Int(sc[3 * t])], p1 = sp[Int(sc[3 * t + 1])], p2 = sp[Int(sc[3 * t + 2])]
                keptSamples.append((p0 + p1 + p2) / 3)
            }
            // A piece too small for the edge length still gets the fewest quads that close it.
            let least = axis == nil ? 6 : 3
            let plan = QuadPlan(quads: request.quads == nil && wanted >= Double(least) ? nil : max(least, Int(wanted.rounded())), edge: edge,
                                adaptive: request.adaptive, guides: request.guides, symmetryAxis: axis, threads: request.threads)
            let initial = try Self.attempt(shell, plan, number: index)
            var (outcome, dropped, shellTree) = (initial.0, initial.1, initial.2)
            if let axis, Self.hasOpenSymmetryEdge(outcome, shell: shell, axis: axis) {
                var repairPlan = plan
                repairPlan.closeSymmetry = true
                if let repaired = try? Self.attempt(shell, repairPlan, number: index, tree: shellTree, prepared: initial.3),
                   repaired.0.unclosedPlaces.count < Self.openSymmetryEdgeCount(outcome, shell: shell, axis: axis)
                    || (repaired.0.unclosedPlaces.isEmpty && !outcome.unclosedPlaces.isEmpty) {
                    (outcome, dropped, shellTree) = (repaired.0, repaired.1, repaired.2)
                }
            }
            if shellLists.count == 1 && axis == nil && !reflected && tally.filledHoles == 0 && !turned[index] { singleTree = shellTree }
            tally.repairedFaces += outcome.repaired
            tally.droppedLines += dropped
            tally.repairedPlaces += outcome.repairedPlaces
            tally.unclosedPlaces += outcome.unclosedPlaces
            let base = built.position.count
            built.position += outcome.position
            built.onPlane += [Bool](repeating: false, count: outcome.position.count)
            for (f, quad) in outcome.faces.enumerated() {
                let face = (0..<(quad[3] < 0 ? 3 : 4)).map { base + Int(quad[$0]) }
                for k in face.indices {
                    let a = face[k], b = face[(k + 1) % face.count], line = outcome.lines[f] >> UInt8(k)
                    if line & 17 == 1 { built.sharp.append((a, b)) }
                    if let axis, line & 16 != 0, abs(built.position[a][axis]) < 1e-6, abs(built.position[b][axis]) < 1e-6 {
                        (built.onPlane[a], built.onPlane[b]) = (true, true)
                    }
                }
                built.faces.append(turned[index] ? face.reversed() : face)
            }
        }
        guard !built.faces.isEmpty else { throw ModelingError("Every piece of the surface is smaller than two quads of that size") }
        built.tree = singleTree
        return built
    }

    /// One shell, with local crease retries while any face needs a repair, leaves an unclosed side, stays flipped, or
    /// is pinched beside a crease. Each retry clears only the short feature-line stretches near trouble while reusing
    /// the working mesh and source tree. If repairs or flips remain after creases were cleared, the working surface is rebuilt once or
    /// twice from the source so curvature hidden under the dropped creases is measured. When more than one face in 100
    /// (and more than 8) still needs a repair, a layout without any creases follows, then one with a few more quads.
    /// The fewest repaired, flipped, pinched faces win, then the fewest stretches left out.
    private static func attempt(_ shell: QuadSurface, _ plan: QuadPlan, number: Int,
                                tree existingTree: SurfaceTree? = nil,
                                prepared existingPrepared: QuadRemesher.Prepared? = nil)
        throws -> (QuadOutcome, [D3], SurfaceTree?, QuadRemesher.Prepared?) {
        var plain = shell
        let every = plain.droppingLines { _ in true }, creased = !every.isEmpty
        var best: (outcome: QuadOutcome, dropped: [D3], surface: QuadSurface, work: QuadSurface?)?, failure = ""
        var cachedTree: SurfaceTree? = existingTree, cachedPrepared: QuadRemesher.Prepared? = existingPrepared
        func score(_ outcome: QuadOutcome, _ dropped: [D3]) -> (Int, Int, Int, Int, Int, Int) {
            let unresolved = outcome.unclosedPlaces.count > 0 || outcome.repaired > 0 || outcome.flipped > 0
            return (outcome.unclosedPlaces.count, outcome.repaired, outcome.flipped,
                    unresolved ? 0 : outcome.pinched.count, dropped.count, outcome.pinched.count)
        }
        func enough() -> Bool {
            guard let b = best else { return false }
            return b.outcome.unclosedPlaces.isEmpty && b.outcome.repaired == 0 && b.outcome.flipped == 0 && b.outcome.pinched.isEmpty
        }
        func keep(_ outcome: QuadOutcome, _ dropped: [D3], _ surface: QuadSurface, work: QuadSurface? = nil) {
            if best == nil || score(outcome, dropped) < score(best!.outcome, best!.dropped) { best = (outcome, dropped, surface, work) }
        }
        func trial(_ surface: QuadSurface, _ plan: QuadPlan, prepared: QuadRemesher.Prepared? = nil) -> QuadOutcome? {
            do {
                let (outcome, prep) = try QuadRemesher.runPrepared(surface, plan: plan, tree: cachedTree, prepared: prepared)
                if cachedTree == nil { cachedTree = prep.tree }
                if prepared == nil && cachedPrepared == nil { cachedPrepared = prep }
                if clean(outcome) { return outcome }
                failure = "its quads did not close"
            } catch let error as ModelingError { failure = error.description } catch { failure = "\(error)" }
            return nil
        }
        let smallReach = 1.0, wideReach = 1.5, minPiece = 1.5 * plan.edge
        var surface = shell, workCopy: QuadSurface?
        var dropped: [D3] = [], lastOutcome: QuadOutcome?, prevBad: Int?, stalled = 0, extraReach = 0.0
        var triedFeatures: [[Bool]] = []
        for round in 0..<7 where !enough() {
            var prep: QuadRemesher.Prepared?
            if round > 0, let prev = lastOutcome, let prepBase = cachedPrepared {
                let primary: [D3]
                let isPinchOnly: Bool
                if !prev.repairedPlaces.isEmpty {
                    primary = prev.repairedPlaces
                    isPinchOnly = false
                } else if !prev.unclosedPlaces.isEmpty {
                    primary = prev.unclosedPlaces
                    isPinchOnly = false
                } else {
                    primary = prev.pinched + prev.flippedPlaces
                    isPinchOnly = true
                }
                let badCount = prev.repaired + prev.unclosedPlaces.count
                // Trim narrowly around a handful of repairs or a single pinched sliver; start wider when many faces failed.
                let baseReach = isPinchOnly || badCount < 12 ? smallReach : wideReach
                var work = workCopy ?? prepBase.work
                var usedPoints = primary
                var places: [D3] = []
                var chosenReach = (baseReach + extraReach) * plan.edge
                while extraReach <= 3.0 {
                    var candidate = workCopy ?? prepBase.work
                    chosenReach = (baseReach + extraReach) * plan.edge
                    var droppedHere = candidate.droppingStretches(near: primary, within: chosenReach, minimum: minPiece)
                    var pts = primary
                    if droppedHere.isEmpty && !isPinchOnly {
                        let fallback = prev.trouble + prev.unclosedPlaces
                        if !fallback.isEmpty {
                            droppedHere = candidate.droppingStretches(near: fallback, within: chosenReach, minimum: minPiece)
                            pts = fallback
                        }
                    }
                    if droppedHere.isEmpty { break }
                    if !triedFeatures.contains(candidate.feature) {
                        work = candidate
                        places = droppedHere
                        usedPoints = pts
                        break
                    }
                    extraReach += 0.5
                }
                guard !places.isEmpty else { break }
                // When many faces remain repaired and almost nothing is left to trim near them, skip straight to
                // rebuilding the working surface so bending beneath the dropped creases is measured.
                guard !(places.count <= 2 && badCount >= 12 && !dropped.isEmpty) else { break }
                triedFeatures.append(work.feature)
                workCopy = work
                let pins = QuadWorkingMesher(work, ratio: 0.5, threads: plan.threads, structured: prepBase.structured).pinned
                prep = QuadRemesher.Prepared(tree: prepBase.tree, work: work, frames: prepBase.frames, pinned: pins, structured: prepBase.structured)
                _ = surface.droppingStretches(near: usedPoints, within: chosenReach, minimum: minPiece)
                dropped += places
            }
            let prevScore = best.map { score($0.outcome, $0.dropped) }
            guard let outcome = trial(surface, plan, prepared: prep ?? (round == 0 ? cachedPrepared : nil)) else { break }
            if round == 0, let wf = cachedPrepared?.work.feature { triedFeatures.append(wf) }
            keep(outcome, dropped, surface, work: workCopy ?? cachedPrepared?.work)
            let bad = outcome.repaired + outcome.unclosedPlaces.count + outcome.pinched.count
            if let pr = prevBad, pr > 0, bad * 4 > pr * 3 {
                extraReach = min(3.0, extraReach + 0.5)
            }
            if let prevScore, score(outcome, dropped) >= prevScore {
                stalled += 1
                // Branch back from the best layout when a trim made things worse instead of stacking drops on it.
                let bestBad = best.map { $0.outcome.repaired + $0.outcome.unclosedPlaces.count + $0.outcome.pinched.count } ?? .max
                if let b = best, bad > bestBad {
                    (surface, workCopy, dropped, lastOutcome) = (b.surface, b.work, b.dropped, b.outcome)
                    prevBad = bestBad
                } else {
                    prevBad = bad
                    lastOutcome = outcome
                }
                if round >= 3 && stalled >= 3 { break }
            } else {
                stalled = 0
                prevBad = bad
                lastOutcome = outcome
            }
        }
        // When only a handful of repairs (or a pinched sliver) remain with no flips, try wider local stretch trims
        // on the best reused working surface before discarding it and rebuilding from the source.
        if let current = best, let prepBase = cachedPrepared, let baseWork = current.work,
           ((current.outcome.repaired > 0 && current.outcome.repaired <= 16)
            || (current.outcome.repaired == 0 && !current.outcome.pinched.isEmpty)),
           current.outcome.flipped == 0 && current.outcome.unclosedPlaces.isEmpty {
            for factor in [wideReach + 0.5, wideReach + 1.0, wideReach + 1.5] {
                var work = baseWork, surf = current.surface
                let pts = current.outcome.repairedPlaces.isEmpty ? current.outcome.pinched : current.outcome.repairedPlaces + current.outcome.pinched
                var places = work.droppingStretches(near: pts, within: factor * plan.edge, minimum: minPiece)
                var used = pts
                if places.isEmpty {
                    used = current.outcome.trouble
                    places = work.droppingStretches(near: used, within: factor * plan.edge, minimum: minPiece)
                }
                guard !places.isEmpty, !triedFeatures.contains(work.feature) else { continue }
                triedFeatures.append(work.feature)
                let pins = QuadWorkingMesher(work, ratio: 0.5, threads: plan.threads, structured: prepBase.structured).pinned
                let prep = QuadRemesher.Prepared(tree: prepBase.tree, work: work, frames: prepBase.frames, pinned: pins, structured: prepBase.structured)
                _ = surf.droppingStretches(near: used, within: factor * plan.edge, minimum: minPiece)
                guard let outcome = trial(surf, plan, prepared: prep) else { continue }
                keep(outcome, current.dropped + places, surf, work: work)
                if outcome.repaired == 0 && outcome.flipped == 0 && outcome.unclosedPlaces.isEmpty { break }
            }
        }
        // Dropping a crease exposes the real bending beneath it (such as a tight eye socket); when the reused working
        // surface still needs repairs, has unclosed openings, or has flipped faces after creases were cleared, rebuild
        // it from the source with any remaining whole feature lines near the trouble removed.
        if let current = best,
           (current.outcome.repaired > 0 || current.outcome.flipped > 0 || !current.outcome.unclosedPlaces.isEmpty),
           !current.dropped.isEmpty {
            var rebuiltSurface = current.surface
            let extra = rebuiltSurface.droppingLines(near: current.outcome.trouble + current.outcome.unclosedPlaces + current.outcome.flippedPlaces,
                                                     within: wideReach * plan.edge)
            var rebuiltDropped = current.dropped + extra
            for step in 0..<2 {
                guard let outcome = trial(rebuiltSurface, plan) else { break }
                keep(outcome, rebuiltDropped, rebuiltSurface)
                if outcome.repaired == 0 && outcome.flipped == 0 && outcome.unclosedPlaces.isEmpty {
                    if !outcome.pinched.isEmpty {
                        var tried = rebuiltSurface.feature
                        for factor in [0.75, wideReach] {
                            var trimmed = rebuiltSurface
                            let pinchPoints = trimmed.droppingStretches(near: outcome.pinched, within: factor * plan.edge, minimum: minPiece)
                            guard !pinchPoints.isEmpty, trimmed.feature != tried else { continue }
                            tried = trimmed.feature
                            guard let cleaner = trial(trimmed, plan) else { continue }
                            keep(cleaner, rebuiltDropped + pinchPoints, trimmed)
                            if cleaner.repaired == 0 && cleaner.flipped == 0 && cleaner.unclosedPlaces.isEmpty && cleaner.pinched.isEmpty { break }
                        }
                    }
                    break
                }
                guard step == 0 else { break }
                let more = rebuiltSurface.droppingLines(near: outcome.trouble + outcome.unclosedPlaces + outcome.flippedPlaces,
                                                        within: wideReach * plan.edge)
                guard !more.isEmpty else { break }
                rebuiltDropped += more
            }
        }
        func within(_ share: Int, _ least: Int) -> Bool {
            guard let best else { return false }
            return best.outcome.unclosedPlaces.isEmpty && best.outcome.repaired <= max(least, best.outcome.faces.count / share)
        }
        if creased && !within(100, 8), let outcome = trial(plain, plan) {
            keep(outcome, every, plain)
        }
        // On smooth/organic meshes, only if normal retries still leave repairs or flips, re-run with fold
        // untangling and nearby-scale rounding probes enabled (reusing the cached tree and working mesh) so
        // clean layouts stay unchanged while residual folds recover.
        if let current = best, !(cachedPrepared?.structured ?? false), !plan.rescue,
           current.outcome.unclosedPlaces.isEmpty,
           current.outcome.repaired > 0 || current.outcome.flipped > 0,
           current.outcome.repaired <= 16 {
            var rescuePlan = plan
            rescuePlan.rescue = true
            if let retried = try? Self.attempt(shell, rescuePlan, number: number, tree: cachedTree, prepared: cachedPrepared) {
                keep(retried.0, retried.1, shell)
                cachedTree = retried.2 ?? cachedTree
                cachedPrepared = retried.3 ?? cachedPrepared
            }
        }
        // When only a few repairs or flips remain after all crease trims (with no open sides), try a small
        // quad-count nudge within the 15% tolerance to escape an unlucky integer-rounding or dipole trap.
        if let current = best,
           current.outcome.unclosedPlaces.isEmpty,
           current.outcome.repaired > 0 || current.outcome.flipped > 0,
           current.outcome.repaired <= 8 {
            for factor in [1.04, 0.96, 1.08, 0.92, 1.02, 0.98, 1.06, 0.94] {
                var nudged = plan
                nudged.rescue = true
                nudged.quads = plan.quads.map { max(3, Int((Double($0) * factor).rounded())) }
                nudged.edge = plan.edge / factor.squareRoot()
                if let outcome = trial(current.surface, nudged) {
                    keep(outcome, current.dropped, current.surface)
                    if outcome.repaired == 0 && outcome.flipped == 0 && outcome.unclosedPlaces.isEmpty { break }
                }
            }
        }
        if creased, let current = best, current.outcome.flipped > 0, within(100, 8), let outcome = trial(plain, plan) {
            keep(outcome, every, plain)
        }
        if !within(100, 8) {
            var more = plan
            more.quads = plan.quads.map { $0 + max(2, $0 / 8) }
            more.edge = plan.edge / 1.06
            let from = best ?? (QuadOutcome(), [], shell, nil)
            if let outcome = trial(from.surface, more) { keep(outcome, from.dropped, from.surface) }
        }
        guard let best else { throw ModelingError("Piece \(number) of the surface could not be laid out in quads: \(failure). Try another quad count") }
        return (best.outcome, best.dropped, cachedTree, cachedPrepared)
    }

    private static func hasOpenSymmetryEdge(_ outcome: QuadOutcome, shell: QuadSurface, axis: Int) -> Bool {
        openSymmetryEdgeCount(outcome, shell: shell, axis: axis) > 0
    }

    /// Count unpaired sides on a symmetry half-mesh that would stay open after mirroring:
    /// non-border unpaired sides, plus (when the clipped shell only has borders on the mirror plane)
    /// any unpaired side that leaves the plane.
    private static func openSymmetryEdgeCount(_ outcome: QuadOutcome, shell: QuadSurface, axis: Int) -> Int {
        let planeOnly = !(0..<shell.corner.count).contains { h in
            guard shell.twin[h] < 0 else { return false }
            let a = Int(shell.corner[h]), b = Int(shell.corner[QuadSurface.next(h)])
            return abs(shell.position[a][axis]) >= 1e-5 || abs(shell.position[b][axis]) >= 1e-5
        }
        var used = Set<SIMD2<Int32>>()
        for quad in outcome.faces {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n { used.insert(SIMD2(quad[k], quad[(k + 1) % n])) }
        }
        var count = 0
        for (f, quad) in outcome.faces.enumerated() {
            let n = quad.w < 0 ? 3 : 4
            for k in 0..<n {
                let a = quad[k], b = quad[(k + 1) % n]
                guard !used.contains(SIMD2(b, a)) else { continue }
                let isBorder = outcome.lines[f] & UInt8(16 << k) != 0
                let offPlane = planeOnly && (abs(outcome.position[Int(a)][axis]) >= 1e-6 || abs(outcome.position[Int(b)][axis]) >= 1e-6)
                if !isBorder || offPlane { count += 1 }
            }
        }
        return count
    }

    /// Whether no side is used twice the same way and no face touches a vertex twice.
    private static func clean(_ outcome: QuadOutcome) -> Bool {
        guard !outcome.faces.isEmpty else { return false }
        var used = Set<SIMD2<Int32>>()
        for quad in outcome.faces {
            let count = quad[3] < 0 ? 3 : 4
            for k in 0..<count {
                let a = quad[k], b = quad[(k + 1) % count]
                if a == b || !used.insert(SIMD2(a, b)).inserted { return false }
            }
            if count == 4, quad[0] == quad[2] || quad[1] == quad[3] { return false }
        }
        return true
    }
}

extension QuadSurface {
    /// The feature lines off the open border, each running from one corner sharper than 60 degrees or junction to the
    /// next, or around a loop, as lists of half-edges.
    func featureLines() -> [[Int]] {
        var all: [Int] = [], first = [Int32](repeating: -1, count: vertexCount)
        var second = first, degree = [Int](repeating: 0, count: vertexCount)
        for h in corner.indices where feature[h] && (twin[h] < 0 || Int(twin[h]) > h) {
            for v in [Int(corner[h]), target(h)] {
                if degree[v] == 0 { first[v] = Int32(all.count) } else if degree[v] == 1 { second[v] = Int32(all.count) }
                degree[v] += 1
            }
            all.append(h)
        }
        var taken = [Bool](repeating: false, count: all.count), lines: [[Int]] = []
        func far(_ e: Int, from v: Int) -> Int { Int(corner[all[e]]) == v ? target(all[e]) : Int(corner[all[e]]) }
        for seed in all.indices where twin[all[seed]] >= 0 && !taken[seed] {
            taken[seed] = true
            var line = [seed]
            for (index, start) in [Int(corner[all[seed]]), target(all[seed])].enumerated() {
                var v = start, at = seed, part: [Int] = []
                while degree[v] == 2 {
                    let next = Int(first[v]) == at ? Int(second[v]) : Int(first[v])
                    guard !taken[next], twin[all[next]] >= 0 else { break }
                    let away = QuadMath.unit(position[far(next, from: v)] - position[v])
                    let behind = QuadMath.unit(position[far(at, from: v)] - position[v])
                    guard QuadMath.dot(away, behind) < -0.5 else { break }
                    taken[next] = true
                    part.append(next)
                    (v, at) = (far(next, from: v), next)
                }
                line = index == 0 ? Array(part.reversed()) + line : line + part
            }
            lines.append(line.map { all[$0] })
        }
        return lines
    }

    /// Clear the feature lines `chosen` picks, as `featureLines` divides them, and return the middle of each.
    mutating func droppingLines(_ chosen: ([Int]) -> Bool) -> [D3] {
        var places: [D3] = []
        for line in featureLines() where chosen(line) {
            for h in line {
                feature[h] = false
                feature[Int(twin[h])] = false
            }
            let h = line[line.count / 2]
            places.append((position[Int(corner[h])] + position[target(h)]) / 2)
        }
        if !places.isEmpty { refreshOutgoing() }
        return places
    }

    /// Clear the feature lines that pass within `reach` of any of `points`.
    mutating func droppingLines(near points: [D3], within reach: Double) -> [D3] {
        guard !points.isEmpty, reach > 0 else { return [] }
        func cell(_ p: D3) -> SIMD3<Int> { SIMD3(Int((p.x / reach).rounded(.down)), Int((p.y / reach).rounded(.down)), Int((p.z / reach).rounded(.down))) }
        var cells: [SIMD3<Int>: [D3]] = [:]
        for p in points { cells[cell(p), default: []].append(p) }
        let surface = self
        return droppingLines { line in
            line.contains { h in
                let middle = (surface.position[Int(surface.corner[h])] + surface.position[surface.target(h)]) / 2, home = cell(middle)
                for dx in -1...1 {
                    for dy in -1...1 {
                        for dz in -1...1 {
                            for p in cells[home &+ SIMD3(dx, dy, dz)] ?? [] where QuadMath.length(p - middle) < reach { return true }
                        }
                    }
                }
                return false
            }
        }
    }

    /// Clear only the stretches of feature lines within `reach` of any of `points`, plus any remaining piece of a
    /// touched line shorter than `minimum`. Returns the middle of each cleared stretch.
    mutating func droppingStretches(near points: [D3], within reach: Double, minimum: Double) -> [D3] {
        guard !points.isEmpty, reach > 0 else { return [] }
        func cell(_ p: D3) -> SIMD3<Int> { SIMD3(Int((p.x / reach).rounded(.down)), Int((p.y / reach).rounded(.down)), Int((p.z / reach).rounded(.down))) }
        var cells: [SIMD3<Int>: [D3]] = [:]
        for p in points { cells[cell(p), default: []].append(p) }
        func isNear(_ h: Int) -> Bool {
            let middle = (position[Int(corner[h])] + position[target(h)]) / 2, home = cell(middle)
            for dx in -1...1 {
                for dy in -1...1 {
                    for dz in -1...1 {
                        for p in cells[home &+ SIMD3(dx, dy, dz)] ?? [] where QuadMath.length(p - middle) < reach { return true }
                    }
                }
            }
            return false
        }
        func ends(_ h: Int) -> (Int, Int) { (Int(corner[h]), target(h)) }
        func isClosed(_ line: [Int]) -> Bool {
            let n = line.count
            guard n >= 2 else { return false }
            let (a0, b0) = ends(line[0]), (a1, b1) = ends(line[1])
            if n == 2 { return (a0 == a1 && b0 == b1) || (a0 == b1 && b0 == a1) }
            let first = (a0 == a1 || a0 == b1) ? b0 : a0
            let (ap, bp) = ends(line[n - 2]), (al, bl) = ends(line[n - 1])
            let last = (al == ap || al == bp) ? bl : al
            return first == last
        }
        var places: [D3] = []
        for line in featureLines() {
            let n = line.count
            var hit = line.map(isNear)
            guard hit.contains(true) else { continue }
            let lengths = line.map { QuadMath.length(position[target($0)] - position[Int(corner[$0])]) }
            let ordered: [Int]
            if isClosed(line), let start = (0..<n).first(where: { !hit[$0] && hit[($0 + n - 1) % n] }) {
                ordered = (0..<n).map { (start + $0) % n }
            } else {
                ordered = Array(0..<n)
            }
            // Drop any remaining kept piece shorter than `minimum` so no tiny dangling stub stays behind.
            var i = 0
            while i < n {
                guard !hit[ordered[i]] else { i += 1; continue }
                var j = i, span = 0.0
                while j < n && !hit[ordered[j]] {
                    span += lengths[ordered[j]]
                    j += 1
                }
                if span < minimum {
                    for k in i..<j { hit[ordered[k]] = true }
                }
                i = j
            }
            if hit.allSatisfy({ $0 }) {
                for h in line {
                    feature[h] = false
                    feature[Int(twin[h])] = false
                }
                let h = line[n / 2]
                places.append((position[Int(corner[h])] + position[target(h)]) / 2)
            } else {
                i = 0
                while i < n {
                    guard hit[ordered[i]] else { i += 1; continue }
                    var j = i
                    while j < n && hit[ordered[j]] {
                        let h = line[ordered[j]]
                        feature[h] = false
                        feature[Int(twin[h])] = false
                        j += 1
                    }
                    let h = line[ordered[(i + j) / 2]]
                    places.append((position[Int(corner[h])] + position[target(h)]) / 2)
                    i = j
                }
            }
        }
        if !places.isEmpty { refreshOutgoing() }
        return places
    }
}
