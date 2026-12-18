import Foundation

/// Grid coordinates of every triangle corner as exact fixed-point numbers.
/// A corner's coordinates come from its vertex by quarter turns and whole
/// shifts, so both sides of every cut agree to the last bit and every test
/// below is exact.
struct QuadGrid {
    static let one: Int64 = 1 << 20
    let chart: QuadChart
    /// Two fixed-point numbers per vertex.
    var own: [Int64]
    /// Whole shift of every corner.
    let shift: [SIMD2<Int64>]
    /// Triangles a solve that ran away stretched over more of the grid than the exact tests below cover.
    /// They count as folded and give no quads.
    private(set) var wild: [Bool] = []

    init(_ chart: QuadChart, raw: [Int], real: [Double]) throws {
        self.chart = chart
        own = [Int64](repeating: 0, count: chart.real.count)
        for slot in own.indices {
            let r = Int(chart.real[slot])
            if r >= 0 {
                guard abs(real[r]) < 1e6 else { throw ModelingError("The quad layout of this surface did not settle") }
                own[slot] = Int64((real[r] * Double(Self.one)).rounded())
            } else {
                let whole = chart.whole[slot].value(raw)
                guard abs(whole) < 1_000_000 else { throw ModelingError("The quad layout of this surface did not settle") }
                own[slot] = Int64(whole) * Self.one
            }
        }
        shift = chart.cornerShift.map { SIMD2(Int64($0.u.value(raw)), Int64($0.v.value(raw))) &* Self.one }
        // Sides under 512 cells keep every product below in 64 bits; a sound layout has sides of a cell or two.
        let reach = UInt64(512) << 20
        wild = (0..<chart.mesh.triangleCount).map { t in
            let a = corner(3 * t), b = corner(3 * t + 1), c = corner(3 * t + 2)
            return [a &- b, b &- c, c &- a].contains { $0.x.magnitude > reach || $0.y.magnitude > reach }
        }
    }

    @inline(__always) static func turned(_ p: SIMD2<Int64>, _ quarters: Int) -> SIMD2<Int64> {
        switch quarters & 3 {
        case 0: p
        case 1: SIMD2(0 &- p.y, p.x)
        case 2: SIMD2(0 &- p.x, 0 &- p.y)
        default: SIMD2(p.y, 0 &- p.x)
        }
    }

    @inline(__always) func corner(_ h: Int) -> SIMD2<Int64> {
        let v = 2 * Int(chart.mesh.corner[h])
        return Self.turned(SIMD2(own[v], own[v + 1]), Int(chart.cornerTurn[h])) &+ shift[h]
    }

    @inline(__always) static func orient(_ a: SIMD2<Int64>, _ b: SIMD2<Int64>, _ p: SIMD2<Int64>) -> Int64 {
        (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
    }

    /// Twice the area of a triangle in the grid, in fixed-point units squared.
    func doubledArea(_ t: Int) -> Int64 { wild[t] ? 0 : Self.orient(corner(3 * t), corner(3 * t + 1), corner(3 * t + 2)) }

    var flipped: [Int] { (0..<chart.mesh.triangleCount).filter { doubledArea($0) <= 0 } }

    /// Quads the grid holds, by area.
    var quads: Double {
        (0..<chart.mesh.triangleCount).reduce(0) { $0 + Double(doubledArea($1)) } / (2 * Double(Self.one) * Double(Self.one))
    }

    /// Nudge only free (non-integer) coordinates around folded or flat triangles into the open kernel of their
    /// one-ring, leaving integer feature-line and cut constraints untouched. Every accepted move is checked in exact
    /// fixed-point arithmetic and strictly reduces the local folded count or lifts its worst signed area.
    @discardableResult
    mutating func untangle(rounds: Int = 8) -> Int {
        let mesh = chart.mesh, faces = mesh.triangleCount
        let reach = UInt64(512) << 20
        var active = Set<Int>()
        for t in 0..<faces where !wild[t] && doubledArea(t) <= 0 {
            for k in 0..<3 { active.insert(Int(mesh.corner[3 * t + k])) }
        }
        guard !active.isEmpty else { return 0 }
        // Gather incident half-edges directly from each vertex's fan instead of scanning the whole mesh.
        var ring: [Int: [Int]] = [:]
        func ensureRing(_ set: Set<Int>) {
            for v in set where ring[v] == nil {
                var list: [Int] = []
                mesh.forEachOutgoing(v) { list.append($0) }
                ring[v] = list
            }
        }
        ensureRing(active)

        func localEdge(_ h: Int) -> (SIMD2<Int64>, SIMD2<Int64>) {
            let t = h / 3, k = h % 3, inv = (4 - Int(chart.cornerTurn[h])) & 3, s = shift[h]
            let b = corner(3 * t + (k + 1) % 3), c = corner(3 * t + (k + 2) % 3)
            return (Self.turned(b &- s, inv), Self.turned(c &- s, inv))
        }
        func evaluate(_ p: SIMD2<Int64>, _ edges: [(SIMD2<Int64>, SIMD2<Int64>)]) -> (folds: Int, minArea: Int64, ok: Bool) {
            var folds = 0, minArea = Int64.max
            for (b, c) in edges {
                let d0 = p &- b, d1 = c &- p, d2 = b &- c
                if d0.x.magnitude > reach || d0.y.magnitude > reach || d1.x.magnitude > reach || d1.y.magnitude > reach
                    || d2.x.magnitude > reach || d2.y.magnitude > reach {
                    return (edges.count, Int64.min, false)
                }
                let a = Self.orient(p, b, c)
                if a <= 0 { folds += 1 }
                if a < minArea { minArea = a }
            }
            return (folds, minArea, true)
        }
        func clipHalfPlane(_ poly: [D2], _ b: D2, _ c: D2) -> [D2] {
            guard poly.count >= 3 else { return [] }
            // Keep points p with orient(p, b, c) = (b - p) x (c - p) >= 0.
            @inline(__always) func side(_ p: D2) -> Double { (b.x - p.x) * (c.y - p.y) - (b.y - p.y) * (c.x - p.x) }
            var out: [D2] = []
            out.reserveCapacity(poly.count + 1)
            var prev = poly[poly.count - 1], dp = side(prev)
            for cur in poly {
                let dc = side(cur)
                if dc >= 0 {
                    if dp < 0 {
                        let denom = dp - dc
                        if denom != 0 { out.append(prev + (cur - prev) * (dp / denom)) }
                    }
                    out.append(cur)
                } else if dp >= 0 {
                    let denom = dp - dc
                    if denom != 0 { out.append(prev + (cur - prev) * (dp / denom)) }
                }
                prev = cur
                dp = dc
            }
            return out
        }

        var movedTotal = 0
        var expanded = false
        for _ in 0..<rounds {
            var nextActive = Set<Int>(), moved = 0
            for v in active.sorted() {
                let freeX = chart.real[2 * v] >= 0, freeY = chart.real[2 * v + 1] >= 0
                guard freeX || freeY, let corners = ring[v], !corners.isEmpty else { continue }
                var edges: [(SIMD2<Int64>, SIMD2<Int64>)] = []
                edges.reserveCapacity(corners.count)
                var hasWild = false
                for h in corners {
                    if wild[h / 3] { hasWild = true; break }
                    edges.append(localEdge(h))
                }
                guard !hasWild else { continue }
                let cur = SIMD2(own[2 * v], own[2 * v + 1])
                let curEval = evaluate(cur, edges)
                guard curEval.folds > 0 || expanded else { continue }

                var candidates: [SIMD2<Int64>] = []
                // Relative to `cur` in Double to keep full 53-bit precision even at large grid coordinates.
                let origin = cur
                let rel = edges.map { (D2(Double($0.0.x - origin.x), Double($0.0.y - origin.y)),
                                       D2(Double($0.1.x - origin.x), Double($0.1.y - origin.y))) }
                if freeX && freeY {
                    var lo = D2(0, 0), hi = D2(0, 0)
                    for (b, c) in rel {
                        lo = pointwiseMin(lo, pointwiseMin(b, c))
                        hi = pointwiseMax(hi, pointwiseMax(b, c))
                    }
                    let pad = max(hi.x - lo.x, hi.y - lo.y, 1) * 0.25
                    lo -= D2(repeating: pad)
                    hi += D2(repeating: pad)
                    var poly = [D2(lo.x, lo.y), D2(hi.x, lo.y), D2(hi.x, hi.y), D2(lo.x, hi.y)]
                    for (b, c) in rel {
                        poly = clipHalfPlane(poly, b, c)
                        if poly.count < 3 { break }
                    }
                    if poly.count >= 3 {
                        var sum = D2(0, 0)
                        for pt in poly { sum += pt }
                        let center = sum / Double(poly.count)
                        // Kernel centroid first (maximizes minimum signed area), plus a damped half-step.
                        candidates.append(origin &+ SIMD2(Int64(center.x.rounded()), Int64(center.y.rounded())))
                        candidates.append(origin &+ SIMD2(Int64((center.x * 0.5).rounded()), Int64((center.y * 0.5).rounded())))
                    }
                    // Fallback: average of one-ring neighbors and a damped step.
                    var nsum = D2(0, 0)
                    for (b, c) in rel { nsum += b + c }
                    let navg = nsum / Double(2 * rel.count)
                    candidates.append(origin &+ SIMD2(Int64(navg.x.rounded()), Int64(navg.y.rounded())))
                    candidates.append(origin &+ SIMD2(Int64((navg.x * 0.5).rounded()), Int64((navg.y * 0.5).rounded())))
                    // Fallback: step along the sum of inward normals of folded edges.
                    var push = D2(0, 0), worstLen = 0.0
                    for (i, (b, c)) in rel.enumerated() where Self.orient(cur, edges[i].0, edges[i].1) <= 0 {
                        let e = c - b, l = (e.x * e.x + e.y * e.y).squareRoot()
                        if l > 0 { push += D2(e.y / l, -e.x / l); worstLen = max(worstLen, l) }
                    }
                    let pl = (push.x * push.x + push.y * push.y).squareRoot()
                    if pl > 0 && worstLen > 0 {
                        let dir = push / pl
                        for frac in [0.05, 0.2, 0.5] {
                            let step = dir * (worstLen * frac)
                            candidates.append(origin &+ SIMD2(Int64(step.x.rounded()), Int64(step.y.rounded())))
                        }
                    }
                } else {
                    // Sliding along the single free coordinate (the other is fixed to an integer line).
                    var lo = -Double.infinity, hi = Double.infinity
                    var nsum = 0.0
                    for (b, c) in rel {
                        // orient(p, b, c) = (b.y - c.y) * px + (c.x - b.x) * py + (b.x * c.y - b.y * c.x) >= 0
                        let coef = freeX ? (b.y - c.y) : (c.x - b.x)
                        let rhs = -(b.x * c.y - b.y * c.x)
                        if coef > 0 { lo = max(lo, rhs / coef) }
                        else if coef < 0 { hi = min(hi, rhs / coef) }
                        nsum += freeX ? (b.x + c.x) : (b.y + c.y)
                    }
                    if lo.isFinite && hi.isFinite && lo < hi {
                        for frac in [0.5, 0.25, 0.75] {
                            let d = Int64((lo + (hi - lo) * frac).rounded())
                            candidates.append(freeX ? SIMD2(origin.x &+ d, origin.y) : SIMD2(origin.x, origin.y &+ d))
                        }
                    }
                    let avg = nsum / Double(2 * rel.count)
                    for frac in [1.0, 0.5] {
                        let d = Int64((avg * frac).rounded())
                        candidates.append(freeX ? SIMD2(origin.x &+ d, origin.y) : SIMD2(origin.x, origin.y &+ d))
                    }
                }

                var bestP = cur, bestEval = curEval
                for cand in candidates where cand != cur {
                    let ev = evaluate(cand, edges)
                    guard ev.ok else { continue }
                    if ev.folds < bestEval.folds || (ev.folds == bestEval.folds && ev.minArea > bestEval.minArea) {
                        bestP = cand
                        bestEval = ev
                    }
                }
                if bestP != cur {
                    own[2 * v] = bestP.x
                    own[2 * v + 1] = bestP.y
                    moved += 1
                    movedTotal += 1
                    for h in corners {
                        let t = h / 3
                        if doubledArea(t) <= 0 {
                            for k in 0..<3 { nextActive.insert(Int(mesh.corner[3 * t + k])) }
                        } else if expanded {
                            let a = Int(mesh.corner[3 * t]), b = Int(mesh.corner[3 * t + 1]), c = Int(mesh.corner[3 * t + 2])
                            nextActive.insert(a); nextActive.insert(b); nextActive.insert(c)
                        }
                    }
                }
            }
            if moved == 0 {
                if expanded { break }
                // One ring-expansion pass: move a neighbor of a still-folded vertex to open room for it.
                var neighbors = Set<Int>()
                for v in active {
                    guard let corners = ring[v] else { continue }
                    for h in corners where !wild[h / 3] && doubledArea(h / 3) <= 0 {
                        let t = h / 3
                        for k in 0..<3 {
                            let u = Int(mesh.corner[3 * t + k])
                            mesh.forEachNeighbor(u) { nb, _ in neighbors.insert(nb) }
                        }
                    }
                }
                guard !neighbors.isEmpty else { break }
                ensureRing(neighbors)
                active = neighbors
                expanded = true
            } else {
                expanded = false
                if nextActive.isEmpty { break }
                ensureRing(nextActive)
                active = nextActive
            }
        }
        return movedTotal
    }
}

/// A quad mesh read off a grid.
struct QuadCage {
    /// How freely a vertex may move: anywhere on the surface, along a feature line, or not at all.
    enum Hold: UInt8 { case free, line, point }

    var position: [D3] = []
    var hold: [Hold] = []
    /// The working triangle each vertex came from.
    var triangle: [Int32] = []
    var quads: [SIMD4<Int32>] = []
    /// Bit k is set when side k, from corner k to the next, lies on a feature line;
    /// bit k + 4 when that line is an open border of the surface.
    var lines: [UInt8] = []
    /// Cells of the grid that did not close into a quad.
    var broken = 0
}

extension QuadGrid {
    private struct Place: Hashable { let x, y: Int64, at: Int32 }

    /// Read the quads off the grid: every unit cell is one quad, pieced
    /// together from the triangles it crosses.
    func cage(pinned: [Bool]) -> QuadCage {
        let mesh = chart.mesh, one = Self.one, faces = mesh.triangleCount
        var cage = QuadCage()
        var atVertex = [Int32](repeating: -1, count: mesh.vertexCount), onEdge: [Place: Int32] = [:], inFace: [Place: Int32] = [:]
        var start = [Int32](repeating: 0, count: faces + 1), cells: [SIMD2<Int64>] = [], named: [SIMD4<Int32>] = [], sides: [UInt8] = []

        func across(_ h: Int, _ p: SIMD2<Int64>) -> SIMD2<Int64> {
            let g = Int(mesh.twin[h]), r = Int(chart.turn[h])
            return Self.turned(p, r) &+ (corner(QuadSurface.next(g)) &- Self.turned(corner(h), r))
        }
        func vertex(_ t: Int, _ p: SIMD2<Int64>, _ c: (SIMD2<Int64>, SIMD2<Int64>, SIMD2<Int64>)) -> Int32 {
            let o = [Self.orient(c.0, c.1, p), Self.orient(c.1, c.2, p), Self.orient(c.2, c.0, p)]
            guard o[0] >= 0, o[1] >= 0, o[2] >= 0 else { return -1 }
            let all = Double(o[0]) + Double(o[1]) + Double(o[2])
            func make(_ hold: QuadCage.Hold) -> Int32 {
                let w = D3(Double(o[1]), Double(o[2]), Double(o[0])) / all
                // One term at a time: the sum in one expression is more than the Swift 6.3 type checker settles.
                var point: D3 = mesh.position[Int(mesh.corner[3 * t])] * w.x
                point += mesh.position[Int(mesh.corner[3 * t + 1])] * w.y
                point += mesh.position[Int(mesh.corner[3 * t + 2])] * w.z
                cage.position.append(point)
                cage.hold.append(hold)
                cage.triangle.append(Int32(t))
                return Int32(cage.position.count - 1)
            }
            for i in 0..<3 where o[i] == 0 && o[(i + 2) % 3] == 0 {
                // On corner i, where sides i - 1 and i meet.
                let v = Int(mesh.corner[3 * t + i])
                if atVertex[v] < 0 { atVertex[v] = make(pinned[v] ? .point : mesh.featureDegree(v) > 0 ? .line : .free) }
                return atVertex[v]
            }
            for i in 0..<3 where o[i] == 0 {
                let h = 3 * t + i, g = Int(mesh.twin[h])
                let q = g >= 0 && g < h ? across(h, p) : p, key = Place(x: q.x, y: q.y, at: Int32(g >= 0 ? min(g, h) : h))
                if let known = onEdge[key] { return known }
                let fresh = make(mesh.feature[h] ? .line : .free)
                onEdge[key] = fresh
                return fresh
            }
            let key = Place(x: p.x, y: p.y, at: Int32(t))
            if let known = inFace[key] { return known }
            let fresh = make(.free)
            inFace[key] = fresh
            return fresh
        }

        for t in 0..<faces {
            let c = (corner(3 * t), corner(3 * t + 1), corner(3 * t + 2))
            if doubledArea(t) > 0 {
                let low = pointwiseMin(c.0, pointwiseMin(c.1, c.2)), high = pointwiseMax(c.0, pointwiseMax(c.1, c.2))
                var y = (low.y >> 20) << 20
                while y < high.y {
                    var x = (low.x >> 20) << 20
                    while x < high.x {
                        let corners = [SIMD2(x, y), SIMD2(x + one, y), SIMD2(x + one, y + one), SIMD2(x, y + one)]
                        // The open cell meets the open triangle unless some side of the triangle parts them.
                        let meets = [(c.0, c.1), (c.1, c.2), (c.2, c.0)].allSatisfy { side in
                            corners.contains { Self.orient(side.0, side.1, $0) > 0 }
                        }
                        if meets {
                            cells.append(SIMD2(x, y))
                            named.append(SIMD4(vertex(t, corners[0], c), vertex(t, corners[1], c), vertex(t, corners[2], c), vertex(t, corners[3], c)))
                            var mask: UInt8 = 0
                            for h in 3 * t..<3 * t + 3 where mesh.feature[h] {
                                let a = corner(h), b = corner(QuadSurface.next(h))
                                for k in 0..<4 {
                                    let p = corners[k], q = corners[(k + 1) % 4], axis = k % 2
                                    if a[1 - axis] == p[1 - axis], b[1 - axis] == p[1 - axis],
                                       max(min(a[axis], b[axis]), min(p[axis], q[axis])) < min(max(a[axis], b[axis]), max(p[axis], q[axis])) {
                                        mask |= (mesh.twin[h] < 0 ? 17 : 1) << UInt8(k)
                                    }
                                }
                            }
                            sides.append(mask)
                        }
                        x += one
                    }
                    y += one
                }
            }
            start[t + 1] = Int32(cells.count)
        }

        // Join pieces of a cell across triangle edges, keeping track of how far each is turned.
        func find(_ t: Int, _ cell: SIMD2<Int64>) -> Int? { (Int(start[t])..<Int(start[t + 1])).first { cells[$0] == cell } }
        var seen = [Bool](repeating: false, count: cells.count), owner = [Int32](repeating: 0, count: cells.count)
        for t in 0..<faces { for i in Int(start[t])..<Int(start[t + 1]) { owner[i] = Int32(t) } }
        for seed in cells.indices where !seen[seed] {
            seen[seed] = true
            var queue = [(piece: seed, turn: 0)], head = 0
            var corners = SIMD4<Int32>(repeating: -1), mask: UInt8 = 0, sound = true
            while head < queue.count {
                let (piece, turn) = queue[head], t = Int(owner[piece]), cell = cells[piece]
                head += 1
                for k in 0..<4 {
                    // Corner k of this piece is corner k - turn of the quad.
                    let place = (k - turn + 4) & 3, name = named[piece][k]
                    if name >= 0 {
                        if corners[place] >= 0 && corners[place] != name { sound = false }
                        corners[place] = name
                    }
                    if sides[piece] & (1 << UInt8(k)) != 0 { mask |= 1 << UInt8(place) }
                    if sides[piece] & (16 << UInt8(k)) != 0 { mask |= 16 << UInt8(place) }
                }
                for h in 3 * t..<3 * t + 3 where mesh.twin[h] >= 0 {
                    let a = corner(h), b = corner(QuadSurface.next(h))
                    let low = pointwiseMin(a, b), high = pointwiseMax(a, b)
                    guard low.x < cell.x + one, high.x > cell.x, low.y < cell.y + one, high.y > cell.y else { continue }
                    let o = [cell, cell &+ SIMD2(one, 0), cell &+ SIMD2(one, one), cell &+ SIMD2(0, one)].map { Self.orient(a, b, $0) }
                    guard o.contains(where: { $0 > 0 }), o.contains(where: { $0 < 0 }) else { continue }
                    // The middle of the cell, doubled, moves across; its lower corner follows.
                    let r = Int(chart.turn[h]), middle = across(h, cell &+ SIMD2(one / 2, one / 2)) &- SIMD2(one / 2, one / 2)
                    guard let other = find(Int(mesh.twin[h]) / 3, middle) else {
                        sound = false
                        continue
                    }
                    if !seen[other] {
                        seen[other] = true
                        queue.append((other, (turn + r) & 3))
                    }
                }
            }
            let distinct = Set([corners.x, corners.y, corners.z, corners.w])
            if sound, distinct.count == 4, !distinct.contains(-1) {
                cage.quads.append(corners)
                cage.lines.append(mask)
            } else { cage.broken += 1 }
        }
        return cage
    }
}
