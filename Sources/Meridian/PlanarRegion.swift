import Foundation

/// A closed outline in a plane, and which of its points are corners.
struct PlanarLoop: Equatable {
    var points: [D2]
    var corners: [Bool]

    init(_ points: [D2], corners: [Bool]? = nil) {
        self.points = points
        self.corners = corners ?? [Bool](repeating: false, count: points.count)
    }

    /// Twice the signed area: positive when wound anticlockwise.
    var doubledArea: Double {
        var sum = 0.0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            sum += a.x * b.y - a.y * b.x
        }
        return sum
    }

    /// Winding number of the loop about `p`; zero outside.
    func winding(_ p: D2) -> Int {
        var w = 0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            let side = (b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)
            if a.y <= p.y { if b.y > p.y && side > 0 { w += 1 } }
            else if b.y <= p.y && side < 0 { w -= 1 }
        }
        return w
    }
}

/// How overlapping outlines fill: wherever they wind round a point at all, or
/// only where they wind round it an odd number of times.
public enum PlanarFill: String, Codable, Sendable, CaseIterable {
    case nonzero, evenOdd

    func filled(_ winding: Int) -> Bool { self == .nonzero ? winding != 0 : winding & 1 != 0 }
}

/// A filled piece of a plane: one outer loop wound anticlockwise and the holes in it wound clockwise.
struct PlanarArea {
    var outer: PlanarLoop
    var holes: [PlanarLoop]
    var loops: [PlanarLoop] { [outer] + holes }
}

enum PlanarLoops {
    /// Pairs of segments whose boxes overlap, by a sweep along x.
    static func candidatePairs(_ segments: [(D2, D2)]) -> [(Int, Int)] {
        let order = segments.indices.sorted { min(segments[$0].0.x, segments[$0].1.x) < min(segments[$1].0.x, segments[$1].1.x) || (min(segments[$0].0.x, segments[$0].1.x) == min(segments[$1].0.x, segments[$1].1.x) && $0 < $1) }
        var active: [Int] = [], pairs: [(Int, Int)] = []
        for i in order {
            let s = segments[i], low = min(s.0.x, s.1.x)
            let lowY = min(s.0.y, s.1.y), highY = max(s.0.y, s.1.y)
            active.removeAll { max(segments[$0].0.x, segments[$0].1.x) < low }
            for j in active {
                let t = segments[j]
                if max(t.0.y, t.1.y) < lowY || min(t.0.y, t.1.y) > highY { continue }
                pairs.append(i < j ? (i, j) : (j, i))
            }
            active.append(i)
        }
        return pairs.sorted { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }
    }

    /// Where segment a-b meets c-d: parameters along each, or the overlap's ends when they are collinear.
    static func intersections(_ a: D2, _ b: D2, _ c: D2, _ d: D2, epsilon: Double) -> [(Double, Double)] {
        let r = b - a, s = d - c
        let denominator = r.x * s.y - r.y * s.x
        let qp = c - a
        let rr = (r * r).sum(), ss = (s * s).sum()
        guard rr > 0, ss > 0 else { return [] }
        let scale = (rr * ss).squareRoot()
        if abs(denominator) <= 1e-12 * scale {
            // Parallel: only collinear overlaps matter.
            let offset = abs(qp.x * r.y - qp.y * r.x) / rr.squareRoot()
            guard offset <= epsilon else { return [] }
            var result: [(Double, Double)] = []
            for (p, isC) in [(c, true), (d, true), (a, false), (b, false)] {
                let t = ((p - a) * r).sum() / rr, u = ((p - c) * s).sum() / ss
                if t >= -1e-12, t <= 1 + 1e-12, u >= -1e-12, u <= 1 + 1e-12 { result.append(isC ? (t, u) : (t, u)) }
            }
            return result
        }
        let t = (qp.x * s.y - qp.y * s.x) / denominator, u = (qp.x * r.y - qp.y * r.x) / denominator
        let slackT = epsilon / rr.squareRoot(), slackU = epsilon / ss.squareRoot()
        guard t >= -slackT, t <= 1 + slackT, u >= -slackU, u <= 1 + slackU else { return [] }
        return [(min(max(t, 0), 1), min(max(u, 0), 1))]
    }

    /// Cut away the loops a path makes where it crosses itself, keeping the
    /// longer way round at each crossing. Used to clean up offset curves.
    static func removingLoops(_ path: [D2], corners: [Bool], closed: Bool) -> (points: [D2], corners: [Bool]) {
        var points = path, marks = corners
        for _ in 0..<4096 {
            let n = points.count, edges = closed ? n : n - 1
            guard edges >= 3 else { break }
            let segments = (0..<edges).map { (points[$0], points[($0 + 1) % n]) }
            let extent = points.reduce(0.0) { max($0, abs($1.x), abs($1.y)) }
            var found: (Int, Int, D2)?
            for (i, j) in candidatePairs(segments) {
                if j == i + 1 || (closed && i == 0 && j == edges - 1) { continue }
                let hits = intersections(segments[i].0, segments[i].1, segments[j].0, segments[j].1, epsilon: 1e-12 * max(1, extent))
                guard let hit = hits.first else { continue }
                found = (i, j, segments[i].0 + (segments[i].1 - segments[i].0) * hit.0)
                break
            }
            guard let (i, j, crossing) = found else { break }
            // Points i+1 ... j form the loop between the crossing's two visits.
            let inner = j - i, outer = n - inner
            if !closed || inner <= outer {
                points.replaceSubrange((i + 1)...j, with: [crossing])
                marks.replaceSubrange((i + 1)...j, with: [true])
            } else {
                points = [crossing] + Array(points[(i + 1)...j])
                marks = [true] + Array(marks[(i + 1)...j])
            }
        }
        return (points, marks)
    }

    /// Resolve outlines that may overlap, touch or cross into clean areas
    /// under a fill rule. Points where outlines cross become corners.
    static func resolve(_ loops: [PlanarLoop], rule: PlanarFill) throws -> [PlanarArea] {
        try resolve(loops) { rule.filled($0) }
    }

    /// Resolve outlines into the areas whose winding number `filled` accepts.
    static func resolve(_ loops: [PlanarLoop], filled accept: (Int) -> Bool) throws -> [PlanarArea] {
        let usable = loops.filter { $0.points.count >= 3 }
        guard !usable.isEmpty else { return [] }
        var low = D2(repeating: .infinity), high = D2(repeating: -.infinity)
        for loop in usable { for p in loop.points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) } }
        let extent = max(high.x - low.x, high.y - low.y, 1e-12)
        let epsilon = extent * 1e-10

        // Welded vertices on a hash grid; dictionaries are only probed.
        var vertices: [D2] = [], corner: [Bool] = [], cells: [SIMD2<Int64>: [Int]] = [:]
        let cell = epsilon * 8
        func weld(_ p: D2, _ isCorner: Bool) -> Int {
            let key = SIMD2(Int64((p.x / cell).rounded(.down)), Int64((p.y / cell).rounded(.down)))
            var best = -1
            for dx in -1...1 { for dy in -1...1 {
                for v in cells[key &+ SIMD2(Int64(dx), Int64(dy))] ?? [] where length2(vertices[v] - p) <= (epsilon * 4) * (epsilon * 4) {
                    if best < 0 || v < best { best = v }
                }
            } }
            if best >= 0 { corner[best] = corner[best] || isCorner; return best }
            vertices.append(p)
            corner.append(isCorner)
            cells[key, default: []].append(vertices.count - 1)
            return vertices.count - 1
        }

        var segments: [(D2, D2)] = [], ends: [(Bool, Bool)] = []
        for loop in usable {
            let n = loop.points.count
            for i in 0..<n where loop.points[i] != loop.points[(i + 1) % n] {
                segments.append((loop.points[i], loop.points[(i + 1) % n]))
                ends.append((loop.corners[i], loop.corners[(i + 1) % n]))
            }
        }
        var cuts = [[(Double, D2)]](repeating: [], count: segments.count)
        for (i, j) in candidatePairs(segments) {
            let a = segments[i], b = segments[j]
            for (t, u) in intersections(a.0, a.1, b.0, b.1, epsilon: epsilon) {
                let p = a.0 + (a.1 - a.0) * t
                if t > 0 && t < 1 { cuts[i].append((t, p)) }
                if u > 0 && u < 1 { cuts[j].append((u, p)) }
            }
        }
        // Directed pieces summed per undirected edge: weight is (winding on the left) - (on the right).
        var edgeIndex: [SIMD2<Int>: Int] = [:], edges: [(a: Int, b: Int, weight: Int)] = []
        for (k, segment) in segments.enumerated() {
            var stops = [(0.0, segment.0)] + cuts[k].sorted { $0.0 < $1.0 } + [(1.0, segment.1)]
            stops = stops.enumerated().filter { $0.offset == 0 || $0.element.0 > stops[$0.offset - 1].0 }.map(\.element)
            var ids: [Int] = []
            for (n, stop) in stops.enumerated() {
                let isEnd = n == 0 || n == stops.count - 1
                let id = weld(stop.1, isEnd ? (n == 0 ? ends[k].0 : ends[k].1) : true)
                if ids.last != id { ids.append(id) }
            }
            for (u, v) in zip(ids, ids.dropFirst()) where u != v {
                let key = SIMD2(min(u, v), max(u, v)), sign = u < v ? 1 : -1
                if let e = edgeIndex[key] { edges[e].weight += sign }
                else {
                    edgeIndex[key] = edges.count
                    edges.append((key.x, key.y, sign))
                }
            }
        }
        edges.removeAll { $0.weight == 0 }
        guard !edges.isEmpty else { return [] }

        // Half-edges: 2e runs a to b, 2e+1 runs b to a.
        let halfCount = edges.count * 2
        func origin(_ h: Int) -> Int { h & 1 == 0 ? edges[h >> 1].a : edges[h >> 1].b }
        func target(_ h: Int) -> Int { origin(h ^ 1) }
        func delta(_ h: Int) -> Int { h & 1 == 0 ? edges[h >> 1].weight : -edges[h >> 1].weight }
        var outgoing = [[Int]](repeating: [], count: vertices.count)
        for h in 0..<halfCount { outgoing[origin(h)].append(h) }
        var angle = [Double](repeating: 0, count: halfCount), slot = [Int](repeating: 0, count: halfCount)
        for h in 0..<halfCount {
            let d = vertices[target(h)] - vertices[origin(h)]
            angle[h] = atan2(d.y, d.x)
        }
        for v in outgoing.indices {
            outgoing[v].sort { angle[$0] < angle[$1] || (angle[$0] == angle[$1] && $0 < $1) }
            for (k, h) in outgoing[v].enumerated() { slot[h] = k }
        }
        // The next half-edge round the face on the left: clockwise from the way back.
        func next(_ h: Int) -> Int {
            let back = h ^ 1, fan = outgoing[origin(back)]
            return fan[(slot[back] + fan.count - 1) % fan.count]
        }
        var face = [Int](repeating: -1, count: halfCount), faceArea: [Double] = [], faceFirst: [Int] = []
        for h in 0..<halfCount where face[h] < 0 {
            var e = h, area = 0.0, steps = 0
            repeat {
                face[e] = faceArea.count
                let a = vertices[origin(e)], b = vertices[target(e)]
                area += a.x * b.y - a.y * b.x
                e = next(e)
                steps += 1
            } while e != h && steps <= halfCount
            faceArea.append(area)
            faceFirst.append(h)
        }
        // Components of the edge graph, and each face's winding number.
        var component = [Int](repeating: -1, count: vertices.count), components = 0
        for start in 0..<vertices.count where component[start] < 0 && !outgoing[start].isEmpty {
            var stack = [start]
            component[start] = components
            while let v = stack.popLast() {
                for h in outgoing[v] where component[target(h)] < 0 {
                    component[target(h)] = components
                    stack.append(target(h))
                }
            }
            components += 1
        }
        var winding = [Int?](repeating: nil, count: faceArea.count)
        for c in 0..<components {
            // The component's lowest vertex lies on its outside face.
            let members = vertices.indices.filter { component[$0] == c }
            let lowest = members.min { vertices[$0].y < vertices[$1].y || (vertices[$0].y == vertices[$1].y && (vertices[$0].x < vertices[$1].x || (vertices[$0].x == vertices[$1].x && $0 < $1))) }!
            let p = vertices[lowest]
            var base = 0
            for e in edges where component[e.a] != c {
                let a = vertices[e.a], b = vertices[e.b]
                let side = (b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)
                if a.y <= p.y { if b.y > p.y && side > 0 { base += e.weight } }
                else if b.y <= p.y && side < 0 { base -= e.weight }
            }
            // The outside face holds the half-edge leaving the lowest vertex with the smallest angle below the horizontal.
            let fan = outgoing[lowest]
            var outsideFace = -1
            for h in fan where faceArea[face[h]] < 0 { outsideFace = face[h]; break }
            if outsideFace < 0 { outsideFace = face[fan[0]] }
            winding[outsideFace] = base
            var queue = [outsideFace], read = 0
            while read < queue.count {
                let f = queue[read]
                read += 1
                var e = faceFirst[f], steps = 0
                repeat {
                    let other = face[e ^ 1]
                    if winding[other] == nil {
                        winding[other] = winding[f]! - delta(e)
                        queue.append(other)
                    }
                    e = next(e)
                    steps += 1
                } while e != faceFirst[f] && steps <= halfCount
            }
        }
        func filled(_ f: Int) -> Bool { accept(winding[f] ?? 0) }
        var boundary = [Bool](repeating: false, count: halfCount)
        for h in 0..<halfCount where filled(face[h]) && !filled(face[h ^ 1]) { boundary[h] = true }
        // Trace each filled region's edge, turning as sharply right as possible at shared points.
        var used = [Bool](repeating: false, count: halfCount), result: [PlanarLoop] = []
        for h in 0..<halfCount where boundary[h] && !used[h] {
            var loop: [Int] = [], e = h
            repeat {
                used[e] = true
                loop.append(origin(e))
                let back = e ^ 1, fan = outgoing[origin(back)]
                var k = slot[back], found = -1
                for _ in 0..<fan.count {
                    k = (k + fan.count - 1) % fan.count
                    if boundary[fan[k]] { found = fan[k]; break }
                }
                guard found >= 0 else { break }
                e = found
            } while e != h && loop.count <= halfCount
            guard loop.count >= 3 else { continue }
            result.append(PlanarLoop(loop.map { vertices[$0] }, corners: loop.map { corner[$0] }))
        }
        return group(result, extent: extent)
    }

    /// Outer loops (anticlockwise) with the holes (clockwise) that sit directly inside them.
    static func group(_ loops: [PlanarLoop], extent: Double) -> [PlanarArea] {
        let areas = loops.map(\.doubledArea)
        var result: [PlanarArea] = [], owner: [Int: Int] = [:]
        for (i, loop) in loops.enumerated() where areas[i] > 0 {
            owner[i] = result.count
            result.append(PlanarArea(outer: loop, holes: []))
        }
        for (i, hole) in loops.enumerated() where areas[i] < 0 {
            // A point just into the material beside the hole's longest edge.
            let n = hole.points.count
            let k = (0..<n).max { length2(hole.points[($0 + 1) % n] - hole.points[$0]) < length2(hole.points[($1 + 1) % n] - hole.points[$1]) }!
            let a = hole.points[k], b = hole.points[(k + 1) % n], d = b - a, l = length2(d).squareRoot()
            let probe = (a + b) / 2 + D2(-d.y, d.x) / l * (extent * 1e-7)
            var best: Int?
            for (j, outer) in loops.enumerated() where areas[j] > 0 && outer.winding(probe) != 0 {
                if best == nil || areas[j] < areas[best!] { best = j }
            }
            if let best { result[owner[best]!].holes.append(hole) }
        }
        return result
    }
}

@inline(__always) func length2(_ v: D2) -> Double { (v * v).sum() }
