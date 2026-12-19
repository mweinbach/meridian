import Foundation

/// Turns any triangles into even, nearly equilateral ones of a chosen size
/// that still follow the source surface and its feature lines: long edges
/// split, short ones collapse, edges flip toward six neighbors, and vertices
/// spread along the surface. Every step is sequential in index order, or
/// reads only the previous positions, so thread count never shows.
struct QuadWorkingMesher {
    var mesh: QuadSurface
    /// Edge length as a share of `mesh.size`.
    var ratio: Double
    /// Vertices that must not move or disappear: ends, crossings and kinks of feature lines.
    private(set) var pinned: [Bool] = []
    private var degree: [UInt8] = []
    private(set) var preserveSmoothFeatures = false
    private var initialCollapseFactor: (Double, Bool)?
    let threads: Int

    init(_ mesh: QuadSurface, ratio: Double, threads: Int, structured: Bool? = nil, classifyNow: Bool = true) {
        self.mesh = mesh
        self.ratio = ratio
        self.threads = threads
        if let structured {
            self.preserveSmoothFeatures = structured
        } else if ratio <= 0.25 {
            let factor = stableCollapseFactor(scale: 1)
            self.initialCollapseFactor = factor
            self.preserveSmoothFeatures = factor.1
        }
        if classifyNow { classify() }
    }

    /// Cosine of the bend at which a feature line keeps its vertex.
    private static let kink = 0.82

    private mutating func classify() {
        pinned = [Bool](repeating: false, count: mesh.vertexCount)
        degree = [UInt8](repeating: 0, count: mesh.vertexCount)
        var onBorder = [Bool](repeating: false, count: mesh.vertexCount)
        for h in mesh.corner.indices where mesh.corner[h - h % 3] >= 0 && mesh.twin[h] < 0 {
            onBorder[Int(mesh.corner[h])] = true
            onBorder[mesh.target(h)] = true
        }
        var beside = [SIMD2<Int32>](repeating: SIMD2(-1, -1), count: mesh.vertexCount)
        for v in 0..<mesh.vertexCount where mesh.outgoing[v] >= 0 {
            var count = 0
            mesh.forEachNeighbor(v) { n, isFeature in
                guard isFeature else { return }
                if count < 2 { beside[v][count] = Int32(n) }
                count += 1
            }
            degree[v] = UInt8(min(255, count))
            pinned[v] = count > 0 && count != 2
        }
        // Open-border chains and smooth organic meshes keep discrete vertex walking with a relative tie-break;
        // interior creases on structured/CAD meshes interpolate at exact arc length so rounding never flips a step
        // across `reach`, and suppress spurious pins along uniformly curved loops such as narrow circular bores.
        func walk(_ v: Int, _ side: Int, _ visit: (Int) -> Void) -> D3 {
            var before = v, at = Int(beside[v][side]), length = self.length(v, at)
            let reach = 0.5 * mesh.size[v]
            while length < reach, degree[at] == 2 {
                visit(at)
                let onward = Int(beside[at].x) == before ? Int(beside[at].y) : Int(beside[at].x)
                guard onward != v else { break }
                length += self.length(at, onward)
                (before, at) = (at, onward)
            }
            return mesh.position[at]
        }
        func sample(_ v: Int, _ side: Int) -> (point: D3, stop: Int, hitJunction: Bool, visited: [Int]) {
            var before = v, at = Int(beside[v][side]), walked = 0.0
            let reach = 0.5 * mesh.size[v]
            var visited: [Int] = []
            while true {
                let step = self.length(before, at)
                if step > 0 && walked + step >= reach {
                    let t = (reach - walked) / step
                    let pt = mesh.position[before] + (mesh.position[at] - mesh.position[before]) * t
                    return (pt, at, degree[at] != 2, visited)
                }
                walked += step
                if degree[at] != 2 { return (mesh.position[at], at, true, visited) }
                visited.append(at)
                let onward = Int(beside[at].x) == before ? Int(beside[at].y) : Int(beside[at].x)
                if onward == v { return (mesh.position[at], at, false, visited) }
                (before, at) = (at, onward)
            }
        }
        var straight = [Double](repeating: 1, count: mesh.vertexCount)
        var walks0: [(stop: Int, hitJunction: Bool, visited: [Int])] = preserveSmoothFeatures
            ? Array(repeating: (-1, false, []), count: mesh.vertexCount) : []
        var walks1: [(stop: Int, hitJunction: Bool, visited: [Int])] = preserveSmoothFeatures
            ? Array(repeating: (-1, false, []), count: mesh.vertexCount) : []
        for v in 0..<mesh.vertexCount where degree[v] == 2 {
            if !preserveSmoothFeatures || onBorder[v] {
                let a = QuadMath.unit(mesh.position[v] - walk(v, 0) { _ in }), b = QuadMath.unit(walk(v, 1) { _ in } - mesh.position[v])
                straight[v] = QuadMath.dot(a, b)
            } else {
                let s0 = sample(v, 0), s1 = sample(v, 1)
                let a = QuadMath.unit(mesh.position[v] - s0.point), b = QuadMath.unit(s1.point - mesh.position[v])
                straight[v] = QuadMath.dot(a, b)
                walks0[v] = (s0.stop, s0.hitJunction, s0.visited)
                walks1[v] = (s1.stop, s1.hitJunction, s1.visited)
            }
        }
        for v in 0..<mesh.vertexCount where degree[v] == 2 && straight[v] < Self.kink {
            if !preserveSmoothFeatures || onBorder[v] {
                var sharpest = true
                for side in 0..<2 {
                    _ = walk(v, side) { other in
                        if straight[other] < straight[v] - 1e-6 || (abs(straight[other] - straight[v]) <= 1e-6 && other < v) { sharpest = false }
                    }
                }
                pinned[v] = sharpest
            } else {
                var sharpest = true, straightest = straight[v], nearJunction = false
                for w in [walks0[v], walks1[v]] {
                    for other in w.visited {
                        if straight[other] < straight[v] - 1e-6 || (abs(straight[other] - straight[v]) <= 1e-6 && other < v) { sharpest = false }
                        straightest = max(straightest, straight[other])
                    }
                    if w.hitJunction {
                        nearJunction = true
                    } else if w.stop >= 0, degree[w.stop] == 2 {
                        straightest = max(straightest, straight[w.stop])
                    }
                }
                // A uniformly curved loop (such as a narrow bore) bends evenly past `kink` at every vertex;
                // only pin a real corner where the bend is notably sharper than its neighbors or turns sharply at one vertex.
                let p0 = mesh.position[Int(beside[v].x)], pv = mesh.position[v], p1 = mesh.position[Int(beside[v].y)]
                let localTurn = QuadMath.dot(QuadMath.unit(pv - p0), QuadMath.unit(p1 - pv))
                let bend = 1 - straight[v], baseBend = 1 - straightest
                pinned[v] = sharpest && (nearJunction || localTurn < 0.25 || bend > 2.0 * baseBend + 0.05)
            }
        }
    }

    @inline(__always) private func wanted(_ a: Int, _ b: Int) -> Double { ratio * 0.5 * (mesh.size[a] + mesh.size[b]) }
    @inline(__always) private func length(_ a: Int, _ b: Int) -> Double { QuadMath.length(mesh.position[a] - mesh.position[b]) }

    /// Coarsen a dense surface to the wanted size, doubling the edge length
    /// each round so triangles stay well shaped on the way.
    mutating func coarsen() {
        mesh.refreshOutgoing()
        classify()
        var total = 0.0, count = 0
        for h in mesh.corner.indices where mesh.twin[h] < 0 || h < Int(mesh.twin[h]) {
            let a = Int(mesh.corner[h]), b = mesh.target(h)
            total += length(a, b) / wanted(a, b)
            count += 1
        }
        guard count > 0, total > 0 else { return }
        var scale = total / Double(count) * 1.6
        var ranIntermediate = false
        while scale < 0.75 {
            ranIntermediate = true
            collapse(scale: scale)
            flip()
            scale *= 1.8
        }
        let factor: Double
        if ratio <= 0.25 {
            let (chosen, structured) = (!ranIntermediate ? initialCollapseFactor : nil) ?? stableCollapseFactor(scale: 1)
            initialCollapseFactor = nil
            factor = chosen
            preserveSmoothFeatures = structured
        } else {
            factor = 0.8
        }
        collapse(scale: 1, factor: factor)
        mesh.compact()
        classify()
    }

    /// Pick the collapse cutoff near 0.8. When a narrow 0.002-wide band inside `[0.78, 0.86)` holds over 5%
    /// of all edges (a sharp uniform-grid diagonal spike from dual contouring), shift to the closest empty
    /// gap of width at least 0.005 in `[0.70, 1.02]`, or otherwise the quietest 0.01-wide valley just above
    /// the spike in `[0.86, 0.92]`. Sparse or smooth continuous meshes stay at 0.8. Returns `(factor, isStructured)`.
    private func stableCollapseFactor(scale: Double) -> (Double, Bool) {
        let lo = 0.70, hi = 1.02, binCount = 320 // width 0.001
        let invWidth = Double(binCount) / (hi - lo)
        var bins = [Int](repeating: 0, count: binCount)
        var liveEdges = 0
        for h in mesh.corner.indices where mesh.corner[h - h % 3] >= 0 && (mesh.twin[h] < 0 || h < Int(mesh.twin[h])) {
            let a = Int(mesh.corner[h]), b = mesh.target(h), want = scale * wanted(a, b)
            guard want > 0 else { continue }
            liveEdges += 1
            let r = length(a, b) / want
            if r >= lo && r < hi {
                bins[min(binCount - 1, Int((r - lo) * invWidth))] += 1
            }
        }
        guard liveEdges >= 4096 else { return (0.8, true) }
        // Check whether any 0.002-wide (2-bin) band in [0.78, 0.86) holds more than 5% of live edges.
        // A dual-contouring diagonal spike exceeds 13%; broad smooth sculpt distributions stay well under 3%.
        var maxSpike = 0
        for i in 80..<159 {
            let pair = bins[i] + bins[i + 1]
            if pair > maxSpike { maxSpike = pair }
        }
        guard maxSpike * 20 > liveEdges else { return (0.8, false) }
        // Prefer the closest truly empty run of at least 5 bins (width >= 0.005, >200x 3-ULP jitter).
        var bestMid = -1.0, bestDist = Double.infinity
        var runStart = -1
        for i in 0...binCount {
            if i < binCount && bins[i] == 0 {
                if runStart < 0 { runStart = i }
            } else if runStart >= 0 {
                let len = i - runStart
                if len >= 5 {
                    let mid = lo + (Double(runStart) + 0.5 * Double(len)) / invWidth
                    let dist = abs(mid - 0.8)
                    if dist < bestDist - 1e-12 {
                        bestDist = dist
                        bestMid = mid
                    }
                }
                runStart = -1
            }
        }
        if bestMid > 0 { return (bestMid, true) }
        // Otherwise pick the quietest 0.01-wide (10-bin) valley just above the spike in [0.86, 0.92).
        let vLo = 160, vHi = 220, win10 = 10
        var sum = 0
        for i in vLo..<(vLo + win10) { sum += bins[i] }
        var minSum = sum, minIdx = vLo
        for i in (vLo + win10)..<vHi {
            sum += bins[i] - bins[i - win10]
            if sum < minSum { minSum = sum; minIdx = i - win10 + 1 }
        }
        return (lo + (Double(minIdx) + 0.5 * Double(win10)) / invWidth, true)
    }

    mutating func refine(_ iterations: Int, onto project: (([D3], [D3]) -> [D3])) {
        func live() -> Int { (0..<mesh.corner.count / 3).filter { mesh.corner[3 * $0] >= 0 }.count }
        splitAll()
        // Coarse input cut in long strips takes more rounds to even out: go on while a round still changes the count much.
        var round = 0, changing = true
        while round < iterations || (changing && round < 4 * iterations) {
            let before = live()
            split(limit: 4.0 / 3)
            collapse(scale: 1)
            flip()
            relax(project)
            if round % 2 == 1 { mesh.compact(); classify() }
            changing = abs(live() - before) * 50 > before
            round += 1
        }
        mesh.compact()
        classify()
        delaunay()
    }

    // MARK: Splitting

    /// Cut very long edges in rounds, longest first, with flips in between so
    /// coarse input does not turn into fans.
    private mutating func splitAll() {
        var longest = 0.0
        for h in mesh.corner.indices where mesh.corner[h - h % 3] >= 0 {
            longest = max(longest, length(Int(mesh.corner[h]), mesh.target(h)) / wanted(Int(mesh.corner[h]), mesh.target(h)))
        }
        var limit = longest / 1.5
        while limit > 4.0 / 3 {
            split(limit: limit)
            delaunay()
            limit /= 1.5
        }
    }

    private mutating func split(limit: Double) {
        var t = 0
        while t * 3 < mesh.corner.count {
            let base = t * 3
            if mesh.corner[base] >= 0 {
                for k in 0..<3 {
                    let h = base + k
                    if mesh.corner[base] >= 0, mesh.twin[h] < 0 || h < Int(mesh.twin[h]) {
                        let a = Int(mesh.corner[h]), b = mesh.target(h), far = length(a, b)
                        // A triangle with no area has no inside to refine, and halving its edges would never end.
                        if far > limit * wanted(a, b), mesh.area(t) > 1e-9 * far * far { split(h) }
                    }
                }
            }
            t += 1
        }
    }

    private mutating func split(_ h: Int) {
        let a = mesh.corner[h], n = QuadSurface.next(h), p = QuadSurface.prev(h), b = mesh.corner[n], c = mesh.corner[p]
        let m = Int32(mesh.position.count), g = Int(mesh.twin[h]), isFeature = mesh.feature[h]
        mesh.position.append((mesh.position[Int(a)] + mesh.position[Int(b)]) * 0.5)
        mesh.size.append((mesh.size[Int(a)] + mesh.size[Int(b)]) * 0.5)
        pinned.append(false)
        degree.append(isFeature ? 2 : 0)
        // (a, b, c) becomes (a, m, c) in place and (m, b, c) at the end.
        let s = mesh.corner.count
        mesh.corner.append(m); mesh.corner.append(b); mesh.corner.append(c)
        mesh.twin.append(-1); mesh.twin.append(mesh.twin[n]); mesh.twin.append(Int32(n))
        mesh.feature.append(isFeature); mesh.feature.append(mesh.feature[n]); mesh.feature.append(false)
        if mesh.twin[n] >= 0 { mesh.twin[Int(mesh.twin[n])] = Int32(s + 1) }
        mesh.corner[n] = m
        mesh.twin[n] = Int32(s + 2)
        mesh.feature[n] = false
        mesh.outgoing.append(Int32(s))
        if mesh.outgoing[Int(b)] == Int32(n) { mesh.outgoing[Int(b)] = Int32(s + 1) }
        guard g >= 0 else {
            mesh.twin[h] = -1
            return
        }
        // (b, a, d) becomes (b, m, d) in place and (m, a, d) at the end.
        let gn = QuadSurface.next(g), d = mesh.corner[QuadSurface.prev(g)], r = mesh.corner.count
        mesh.corner.append(m); mesh.corner.append(a); mesh.corner.append(d)
        mesh.twin.append(Int32(h)); mesh.twin.append(mesh.twin[gn]); mesh.twin.append(Int32(gn))
        mesh.feature.append(isFeature); mesh.feature.append(mesh.feature[gn]); mesh.feature.append(false)
        if mesh.twin[gn] >= 0 { mesh.twin[Int(mesh.twin[gn])] = Int32(r + 1) }
        mesh.corner[gn] = m
        mesh.twin[gn] = Int32(r + 2)
        mesh.feature[gn] = false
        mesh.twin[h] = Int32(r)
        mesh.twin[g] = Int32(s)
        mesh.twin[s] = Int32(g)
        if mesh.outgoing[Int(a)] == Int32(gn) { mesh.outgoing[Int(a)] = Int32(r + 1) }
    }

    // MARK: Collapsing

    private mutating func collapse(scale: Double, factor: Double = 0.8) {
        let tCount = mesh.corner.count / 3
        let guardFactor = factor * 1.0001
        for t in 0..<tCount {
            let base = 3 * t
            guard mesh.corner[base] >= 0 else { continue }
            for k in 0..<3 {
                if mesh.corner[base] < 0 { break }
                let h = base + k
                let a = Int(mesh.corner[h]), b = mesh.target(h), want = scale * wanted(a, b)
                let hi = guardFactor * want
                let diff = mesh.position[a] - mesh.position[b]
                if QuadMath.dot(diff, diff) > hi * hi { continue }
                guard length(a, b) < factor * want else { continue }
                let reach = want * 4 / 3
                if !collapse(h, reach: reach), mesh.twin[h] >= 0 {
                    _ = collapse(Int(mesh.twin[h]), reach: reach)
                }
            }
        }
    }

    /// Move vertex a of half-edge a → b onto b, if the surface allows it.
    private mutating func collapse(_ h: Int, reach: Double) -> Bool {
        let a = Int(mesh.corner[h]), b = mesh.target(h), g = Int(mesh.twin[h])
        guard !pinned[a], degree[a] == 0 || (degree[a] == 2 && mesh.feature[h]) else { return false }
        // Do not collapse a smooth degree-2 feature edge into a sharp kink (e.g. a narrow circular bore),
        // which would trip the 60-degree feature-line averaging stop and introduce spurious singularities.
        if preserveSmoothFeatures && mesh.feature[h] && degree[a] == 2 && degree[b] == 2 {
            var prevA = -1, nextB = -1
            mesh.forEachNeighbor(a) { n, f in if f && n != b { prevA = n } }
            mesh.forEachNeighbor(b) { n, f in if f && n != a { nextB = n } }
            if prevA >= 0 && nextB >= 0 && prevA != nextB {
                let pp = mesh.position[prevA], pa = mesh.position[a], pb = mesh.position[b], pn = mesh.position[nextB]
                let u0 = QuadMath.unit(pa - pp), u1 = QuadMath.unit(pb - pa), u2 = QuadMath.unit(pn - pb)
                let oldA = QuadMath.dot(u0, u1), oldB = QuadMath.dot(u1, u2)
                if oldA > 0.75 && oldB > 0.75 {
                    let after = QuadMath.dot(QuadMath.unit(pb - pp), u2)
                    if after < 0.75 { return false }
                }
            }
        }
        let n = QuadSurface.next(h), p = QuadSurface.prev(h), c = Int(mesh.corner[p])
        var d = -1, gn = -1, gp = -1
        if g >= 0 {
            (gn, gp) = (QuadSurface.next(g), QuadSurface.prev(g))
            d = Int(mesh.corner[gp])
            guard c != d, !mesh.feature[gn] || !mesh.feature[h] else { return false }
        }
        guard !mesh.feature[p] || !mesh.feature[h] else { return false }
        // Both corners beside the edge lose a neighbor and need three left.
        guard keeps(c), d < 0 || keeps(d) else { return false }
        // Only the corners opposite the edge may neighbor both ends.
        var fits = true
        let target = mesh.position[b]
        let from = mesh.position[a]
        var start = Int(mesh.outgoing[a]), e = start
        repeat {
            let x = mesh.target(e), y = Int(mesh.corner[QuadSurface.prev(e)])
            if x != b && y != b {
                let px = mesh.position[x], py = mesh.position[y]
                let old = QuadMath.cross(px - from, py - from), new = QuadMath.cross(px - target, py - target)
                let was = QuadMath.length(old), now = QuadMath.length(new)
                let longest = max(QuadMath.length(px - target), QuadMath.length(py - target), QuadMath.length(px - py))
                // A thin triangle may stay thin, as in the long strips of a lathed or drafted surface, but not get thinner.
                let before = max(QuadMath.length(px - from), QuadMath.length(py - from), QuadMath.length(px - py))
                let wasDegenerate = was <= 1e-12 * before * before, nowDegenerate = now <= 1e-12 * longest * longest
                let thin = !wasDegenerate && (nowDegenerate || (now < 0.04 * longest * longest && now * before * before < was * longest * longest * (1 - 1e-9)))
                let turned = !wasDegenerate && !nowDegenerate && QuadMath.dot(old, new) < 0.5 * was * now
                if longest > reach || thin || turned { fits = false }
            }
            if x != b && x != c && x != d && shares(x, b) { fits = false }
            e = Int(mesh.twin[QuadSurface.prev(e)])
            if e < 0 && y != b && y != c && y != d && shares(y, b) { fits = false }
        } while fits && e >= 0 && e != start
        guard fits else { return false }
        start = Int(mesh.outgoing[a])
        e = start
        repeat {
            mesh.corner[e] = Int32(b)
            e = Int(mesh.twin[QuadSurface.prev(e)])
        } while e >= 0 && e != start
        let tn = Int(mesh.twin[n]), tp = Int(mesh.twin[p])
        let tgn = gn < 0 ? -1 : Int(mesh.twin[gn]), tgp = gp < 0 ? -1 : Int(mesh.twin[gp])
        join(tn, tp, mesh.feature[n] || mesh.feature[p])
        if g >= 0 { join(tgn, tgp, mesh.feature[gn] || mesh.feature[gp]) }
        mesh.corner[h - h % 3] = -1
        if g >= 0 { mesh.corner[g - g % 3] = -1 }
        mesh.outgoing[a] = -1
        if tn >= 0 { reseat(c, near: tn) }
        if tp >= 0 { reseat(c, near: tp) }
        if d >= 0 {
            if tgn >= 0 { reseat(d, near: tgn) }
            if tgp >= 0 { reseat(d, near: tgp) }
        }
        // b: any half-edge around it that survives.
        if tn >= 0 { reseat(b, near: tn) }
        else if tp >= 0 { reseat(b, near: tp) }
        else if tgn >= 0 { reseat(b, near: tgn) }
        else if tgp >= 0 { reseat(b, near: tgp) }
        return true
    }

    /// Whether a vertex can lose one neighbor and stay a proper fan.
    private func keeps(_ v: Int) -> Bool {
        if mesh.isBorder(v) { return true }
        var count = 0
        mesh.forEachOutgoing(v) { _ in count += 1 }
        return count > 3
    }

    /// Whether two vertices are neighbors.
    @inline(__always) private func shares(_ x: Int, _ b: Int) -> Bool {
        var found = false
        let start = Int(mesh.outgoing[x])
        var e = start
        repeat {
            if mesh.target(e) == b || Int(mesh.corner[QuadSurface.prev(e)]) == b { found = true }
            e = Int(mesh.twin[QuadSurface.prev(e)])
        } while !found && e >= 0 && e != start
        return found
    }

    private mutating func join(_ x: Int, _ y: Int, _ isFeature: Bool) {
        if x >= 0 {
            mesh.twin[x] = Int32(y)
            mesh.feature[x] = isFeature
        }
        if y >= 0 {
            mesh.twin[y] = Int32(x)
            mesh.feature[y] = isFeature
        }
    }

    /// Point `outgoing[v]` at a live half-edge of v, the open one on a border.
    private mutating func reseat(_ v: Int, near hint: Int) {
        var h = Int(mesh.corner[hint]) == v ? hint : QuadSurface.next(hint)
        guard Int(mesh.corner[h]) == v else { return }
        let start = h
        // Turn clockwise until the border or a full turn.
        while mesh.twin[h] >= 0 {
            let back = QuadSurface.next(Int(mesh.twin[h]))
            if back == start { break }
            h = back
        }
        mesh.outgoing[v] = Int32(h)
    }

    // MARK: Flipping

    @inline(__always) private func valence(_ v: Int) -> Int {
        var count = 0
        mesh.forEachNeighbor(v) { _, _ in count += 1 }
        return count
    }

    /// Flip edges where that brings the four corners nearer six neighbors, four on a line.
    private mutating func flip() {
        var valences = [Int32](repeating: 0, count: mesh.vertexCount)
        for h in mesh.corner.indices where mesh.corner[h - h % 3] >= 0 {
            valences[Int(mesh.corner[h])] += 1
            if mesh.twin[h] < 0 { valences[mesh.target(h)] += 1 }
        }
        let tCount = mesh.corner.count / 3
        for t in 0..<tCount {
            let base = 3 * t
            guard mesh.corner[base] >= 0 else { continue }
            for k in 0..<3 {
                let h = base + k
                let g = Int(mesh.twin[h])
                guard h < g, !mesh.feature[h] else { continue }
                let a = Int(mesh.corner[h]), b = mesh.target(h), c = Int(mesh.corner[QuadSurface.prev(h)]), d = Int(mesh.corner[QuadSurface.prev(g)])
                func ideal(_ v: Int) -> Int32 { degree[v] > 0 ? 4 : 6 }
                let before = abs(valences[a] - ideal(a)) + abs(valences[b] - ideal(b)) + abs(valences[c] - ideal(c)) + abs(valences[d] - ideal(d))
                let after = abs(valences[a] - 1 - ideal(a)) + abs(valences[b] - 1 - ideal(b)) + abs(valences[c] + 1 - ideal(c)) + abs(valences[d] + 1 - ideal(d))
                guard after < before, flip(h, slack: 0.7) else { continue }
                valences[a] -= 1
                valences[b] -= 1
                valences[c] += 1
                valences[d] += 1
            }
        }
    }

    /// Flip toward the Delaunay triangulation, which keeps the operators of later steps well conditioned.
    private mutating func delaunay() {
        let tCount = mesh.corner.count / 3
        for _ in 0..<8 {
            var flips = 0
            for t in 0..<tCount {
                let base = 3 * t
                guard mesh.corner[base] >= 0 else { continue }
                for k in 0..<3 {
                    let h = base + k
                    let g = Int(mesh.twin[h])
                    guard h < g, !mesh.feature[h] else { continue }
                    let a = mesh.position[Int(mesh.corner[h])], b = mesh.position[mesh.target(h)]
                    let c = mesh.position[Int(mesh.corner[QuadSurface.prev(h)])], d = mesh.position[Int(mesh.corner[QuadSurface.prev(g)])]
                    func cotangent(_ p: D3) -> Double {
                        let area = QuadMath.length(QuadMath.cross(a - p, b - p))
                        return QuadMath.dot(a - p, b - p) / max(area, 1e-30)
                    }
                    if cotangent(c) + cotangent(d) < -1e-6, flip(h, slack: 0.85) { flips += 1 }
                }
            }
            if flips == 0 { break }
        }
    }

    /// Replace edge ab of triangles abc and bad by cd, unless that folds the surface.
    private mutating func flip(_ h: Int, slack: Double) -> Bool {
        let g = Int(mesh.twin[h]), hn = QuadSurface.next(h), hp = QuadSurface.prev(h), gn = QuadSurface.next(g), gp = QuadSurface.prev(g)
        let a = mesh.corner[h], b = mesh.corner[hn], c = mesh.corner[hp], d = mesh.corner[gp]
        guard c != d, !shares(Int(c), Int(d)) else { return false }
        let pa = mesh.position[Int(a)], pb = mesh.position[Int(b)], pc = mesh.position[Int(c)], pd = mesh.position[Int(d)]
        let old0 = QuadMath.cross(pb - pa, pc - pa), old1 = QuadMath.cross(pa - pb, pd - pb)
        let new0 = QuadMath.cross(pd - pa, pc - pa), new1 = QuadMath.cross(pc - pb, pd - pb)
        let span = QuadMath.dot(pc - pd, pc - pd), l0 = QuadMath.length(old0), l1 = QuadMath.length(old1)
        // Across a crease the new edge would cut the corner off, so a crease stays even where nothing marks it.
        guard l0 > 1e-12 * span, l1 > 1e-12 * span, QuadMath.dot(old0, old1) > 0.5 * l0 * l1 else { return false }
        let mean = QuadMath.unit(old0 + old1), s0 = QuadMath.length(new0), s1 = QuadMath.length(new1)
        guard s0 > 0.02 * span, s1 > 0.02 * span, QuadMath.dot(new0, mean) > slack * s0, QuadMath.dot(new1, mean) > slack * s1 else { return false }
        // h: a→d, hn: d→c, hp: c→a. g: b→c, gn: c→d, gp: d→b.
        let bc = mesh.twin[hn], fbc = mesh.feature[hn], ad = mesh.twin[gn], fad = mesh.feature[gn]
        (mesh.corner[h], mesh.corner[hn], mesh.corner[hp]) = (a, d, c)
        (mesh.corner[g], mesh.corner[gn], mesh.corner[gp]) = (b, c, d)
        (mesh.twin[h], mesh.feature[h]) = (ad, fad)
        if ad >= 0 { mesh.twin[Int(ad)] = Int32(h) }
        (mesh.twin[g], mesh.feature[g]) = (bc, fbc)
        if bc >= 0 { mesh.twin[Int(bc)] = Int32(g) }
        (mesh.twin[hn], mesh.feature[hn]) = (Int32(gn), false)
        (mesh.twin[gn], mesh.feature[gn]) = (Int32(hn), false)
        reseat(Int(a), near: h)
        reseat(Int(b), near: g)
        reseat(Int(c), near: hp)
        reseat(Int(d), near: gp)
        return true
    }

    // MARK: Relaxing

    /// Spread free vertices along the surface, then set them back on the source.
    private mutating func relax(_ project: ([D3], [D3]) -> [D3]) {
        let block = 2048, count = mesh.vertexCount, source = mesh, degree = degree, ratio = ratio
        let moved = formParallelMap((count + block - 1) / block, threads: threads) { job -> [(D3, D3)] in
            (job * block..<min(count, (job + 1) * block)).map { v in
                let p = source.position[v]
                guard source.outgoing[v] >= 0, degree[v] == 0 else { return (p, .zero) }
                var sum = D3.zero, weight = 0.0, normal = D3.zero
                source.forEachOutgoing(v) { h in
                    let q = source.position[source.target(h)], r = source.position[Int(source.corner[QuadSurface.prev(h)])]
                    let n = QuadMath.cross(q - p, r - p), w = QuadMath.length(n) / (ratio * ratio * source.size[v] * source.size[v])
                    normal += n
                    sum += (p + q + r) / 3 * w
                    weight += w
                }
                let n = QuadMath.unit(normal)
                guard weight > 0, n != .zero else { return (p, .zero) }
                let shift = sum / weight - p
                return (p + (shift - n * QuadMath.dot(shift, n)) * 0.8, n)
            }
        }.flatMap { $0 }
        mesh.position = project(moved.map(\.0), moved.map(\.1))
    }
}

extension QuadSurface {
    /// The strongest bending at each vertex, as one over a radius, averaged a little.
    /// Feature lines count as flat: they are followed exactly anyway.
    func bending() -> [Double] {
        var normal = [D3](repeating: .zero, count: vertexCount)
        for t in 0..<triangleCount where corner[3 * t] >= 0 {
            let n = doubledNormal(t)
            for i in 0..<3 { normal[Int(corner[3 * t + i])] += n }
        }
        var bend = [Double](repeating: 0, count: vertexCount)
        for v in 0..<vertexCount where outgoing[v] >= 0 && featureDegree(v) == 0 {
            let n = QuadMath.unit(normal[v])
            forEachNeighbor(v) { other, _ in
                let d = position[other] - position[v], span = QuadMath.dot(d, d)
                if span > 0 { bend[v] = max(bend[v], -2 * QuadMath.dot(n, d) / span) }
            }
        }
        for _ in 0..<2 {
            var next = bend
            for v in 0..<vertexCount where outgoing[v] >= 0 && featureDegree(v) == 0 {
                var sum = bend[v], count = 1.0
                forEachNeighbor(v) { other, _ in
                    sum += bend[other]
                    count += 1
                }
                next[v] = sum / count
            }
            bend = next
        }
        return bend
    }

    /// Keep `size` from growing faster than `rate` per unit of distance.
    mutating func grade(_ rate: Double) {
        var size = self.size
        for _ in 0..<12 {
            var changed = false
            for pass in 0..<2 {
                for i in 0..<vertexCount {
                    let v = pass == 0 ? i : vertexCount - 1 - i
                    guard outgoing[v] >= 0 else { continue }
                    var best = size[v]
                    forEachNeighbor(v) { other, _ in
                        best = min(best, size[other] + rate * QuadMath.length(position[other] - position[v]))
                    }
                    if best < size[v] * 0.9999 {
                        size[v] = best
                        changed = true
                    }
                }
            }
            if !changed { break }
        }
        self.size = size
    }
}
