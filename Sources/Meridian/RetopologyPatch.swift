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
        let candidates = try patchCandidates(border, edit, surface: surface)
        let border3D = border.map { positions[$0] }
        let part = parts[cornerFaces[loop[0]]]
        let symAxis = surface?.axis
        let symWeld = surface?.weld ?? 0
        let borderStraddles = symAxis.map { ax in
            border3D.contains { $0[ax] < -symWeld } && border3D.contains { $0[ax] > symWeld }
        } ?? false
        func symmetryCheck(_ settled: [V3], _ localFaces: [[Int]], _ firstNew: Int) -> (ok: Bool, seamAligned: Bool) {
            guard borderStraddles, let surface, let ax = symAxis else { return (true, true) }
            let m = border.count
            let localPts = border3D + settled[firstNew...]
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
            let lean = (firstNew..<settled.count).reduce(0.0) { $0 + Double(settled[$1][ax]) }
            guard let mirrored = try? patchMesh.symmetrized(on: surface, keepPositive: lean >= 0),
                  mirrored.flippedFaceCount(on: surface) == 0 else { return (false, false) }
            let open = (0..<mirrored.edgeCount).filter(mirrored.isBoundary(edge:)).count
            // A clean mirror closes the patch across the plane, leaving only the `m` outer border edges open.
            return (open <= m, seamAligned)
        }
        let maxAttempts = borderStraddles ? 256 : 64
        if let plane = RetopologyPatchPlane(border3D, surface: surface) {
            let m = border.count
            var borderSlot: [Int: Int] = [:]
            borderSlot.reserveCapacity(m)
            for (i, v) in border.enumerated() { borderSlot[v] = i }
            struct Accepted {
                let positions: [V3]; let faces: [[Int]]; let convex: Bool
                let minSin: Double; let cost: Int; let primary: Bool; let seamAligned: Bool
            }
            var best: Accepted?
            var primaryAttempts = 0, fallbackAttempts = 0
            for cand in candidates {
                if let b = best, b.primary, !cand.primary { break }
                if let b = best, b.convex, b.minSin >= 0.02, b.seamAligned, cand.cost > b.cost { break }
                var builder = PolyBuilder(self, faces: true)
                let firstNew = builder.positions.count
                let faces = patchFaces(border, cand.pattern, &builder)
                let totalVerts = m + (builder.positions.count - firstNew)
                let localFaces = faces.map { face in face.map { v in v >= firstNew ? m + (v - firstNew) : borderSlot[v]! } }
                // Skip patterns that already have a folded or degenerate boundary-only quad.
                var boundaryBad = false
                for q in localFaces where q[0] < m && q[1] < m && q[2] < m && q[3] < m {
                    let a = plane.border[q[0]], b = plane.border[q[1]], c = plane.border[q[2]], d = plane.border[q[3]]
                    let ac = retopoCross2(a, b, c) > 1e-12 && retopoCross2(a, c, d) > 1e-12
                    let bd = retopoCross2(b, c, d) > 1e-12 && retopoCross2(b, d, a) > 1e-12
                    if !ac && !bd { boundaryBad = true; break }
                }
                if boundaryBad { continue }
                if cand.primary { primaryAttempts += 1; if primaryAttempts > maxAttempts { continue } }
                else { fallbackAttempts += 1; if fallbackAttempts > maxAttempts { break } }
                guard let sol = solvePatch2D(plane: plane, totalVerts: totalVerts, localFaces: localFaces) else { continue }
                guard let settled = liftAndSettlePatch(positions: builder.positions, border: border, border3D: border3D,
                                                       firstNew: firstNew, faces: faces, plane: plane, solution: sol, surface: surface) else {
                    continue
                }
                let sym = symmetryCheck(settled, localFaces, firstNew)
                guard sym.ok else { continue }
                let accepted = Accepted(positions: settled, faces: faces, convex: sol.strictlyConvex, minSin: sol.minSin,
                                        cost: cand.cost, primary: cand.primary, seamAligned: sym.seamAligned)
                if let b = best {
                    let betterSeam = accepted.seamAligned && !b.seamAligned && accepted.convex
                    let sameSeam = accepted.seamAligned == b.seamAligned
                    let betterConvex = sameSeam && accepted.convex && !b.convex && accepted.cost <= b.cost + 4 && accepted.minSin >= 0.005
                    let escapesSliver = sameSeam && accepted.convex == b.convex && b.minSin < 0.02 && accepted.minSin > b.minSin * 2 && accepted.cost <= b.cost + 4
                    let cheaperTie = sameSeam && accepted.convex == b.convex && accepted.cost < b.cost && (accepted.minSin >= 0.02 || b.minSin < 0.02)
                    if betterSeam || betterConvex || escapesSliver || cheaperTie { best = accepted }
                } else {
                    best = accepted
                }
                if let b = best, b.primary, b.convex, b.minSin >= 0.02, b.seamAligned { break }
            }
            if let best {
                var builder = PolyBuilder(self, faces: true)
                builder.positions = best.positions
                for face in best.faces { builder.face(face, [V2](repeating: .zero, count: 4), part: part) }
                return try built(builder, edit.kind)
            }
        } else {
            // Border does not project cleanly to a single plane; fall back to 3D Coons only when fold-free.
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
