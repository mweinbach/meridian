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
