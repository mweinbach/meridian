import Foundation

extension BoxChart {
    /// The six charts numbered: twice the axis, plus one for the side facing down it.
    init(label: UInt8) {
        let sign: Float = label & 1 == 1 ? -1 : 1
        switch label >> 1 {
        case 0: self = .x(sign)
        case 1: self = .y(sign)
        default: self = .z(sign)
        }
    }

    var label: UInt8 {
        switch self {
        case .x(let sign): sign < 0 ? 1 : 0
        case .y(let sign): sign < 0 ? 3 : 2
        case .z(let sign): sign < 0 ? 5 : 4
        }
    }
}

/// Which chart of a box projection each triangle of a mesh takes.
///
/// A triangle's own normal picks its chart, which is all a mesh of flat
/// faces needs. On a rough or rounded surface that alone leaves the charts
/// in tatters wherever the surface leans halfway between two axes: one
/// triangle takes one chart and the next another, each with its own lie of
/// the texture, and the surface shows a patch for every triangle. So a
/// triangle that two charts suit nearly as well takes the chart of the
/// triangles round it, and the charts meet along a few clean lines.
///
/// It is done in two steps. First every triangle is offered the chart most
/// of the surface near it faces, counted over a coarse grid of the mesh's
/// box, and takes it if it leans far enough that way. Then each triangle in
/// turn joins the chart of its neighbours wherever that shortens the seams
/// by more than the lean it gives up. What is left in scraps of a few
/// triangles joins the chart round it, unless it faces nearly square to it,
/// and last the lines between charts are drawn straighter.
enum BoxCharts {
    /// Cells of the counting grid along the longest side of the mesh's box.
    static let grid = 12
    /// A triangle may take a chart its normal leans this far toward: within 60 degrees of the chart's axis.
    static let lean: Float = 0.5
    /// What each neighbour in another chart costs, against the lean given up to join it.
    static let seam: Float = 0.25
    /// A scrap of fewer triangles than this joins the chart round it, when every
    /// one of them leans at least `scrapLean` that way: within about 70 degrees.
    static let scrap = 8
    static let scrapLean: Float = 0.34
    /// Rounds of straightening the lines between charts.
    static let straightening = 16

    static func labels(_ positions: [V3], _ indices: [UInt32]) -> [UInt8] {
        let count = indices.count / 3
        var labels = [UInt8](repeating: 0, count: count), normals = [V3](repeating: .zero, count: count), contested = false
        for t in 0..<count {
            let a = positions[Int(indices[t * 3])], b = positions[Int(indices[t * 3 + 1])], c = positions[Int(indices[t * 3 + 2])]
            labels[t] = BoxChart(a, b, c).label
            let u = D3(b) - D3(a), v = D3(c) - D3(a)
            let n = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            let size = (n.x * n.x + n.y * n.y + n.z * n.z).squareRoot()
            if size > 0 { normals[t] = V3(Float(n.x / size), Float(n.y / size), Float(n.z / size)) }
            // The second-largest part of the normal says whether any other chart would do.
            let parts = [Swift.abs(normals[t].x), Swift.abs(normals[t].y), Swift.abs(normals[t].z)].sorted()
            if parts[1] >= lean || size == 0 { contested = true }
        }
        // A mesh of faces square to the axes has nothing to settle.
        guard contested, count > 1 else { return labels }
        let beside = neighbours(positions, indices)
        @inline(__always) func along(_ t: Int, _ label: UInt8) -> Float {
            let part = normals[t][Int(label >> 1)]
            return label & 1 == 1 ? -part : part
        }
        let offered = prevailing(positions, indices, normals)
        for t in 0..<count where normals[t] != .zero {
            let part = normals[t][Int(offered[t])]
            if Swift.abs(part) >= lean { labels[t] = offered[t] << 1 | (part < 0 ? 1 : 0) }
        }
        for _ in 0..<12 {
            var changed = false
            for t in 0..<count {
                let now = labels[t], flat = normals[t] == .zero
                var best = now, least = Float.infinity
                // Its own chart first, so a tie leaves it where it is.
                for k in -1..<3 {
                    var label = now
                    if k >= 0 {
                        guard beside[t * 3 + k] >= 0 else { continue }
                        label = labels[Int(beside[t * 3 + k])]
                        if label == now { continue }
                    }
                    let fit = flat ? 1 : along(t, label)
                    guard fit >= lean || label == now else { continue }
                    var cost = -fit
                    for j in 0..<3 where beside[t * 3 + j] >= 0 && labels[Int(beside[t * 3 + j])] != label { cost += seam }
                    if cost < least - 1e-6 { (best, least) = (label, cost) }
                }
                if best != now { labels[t] = best; changed = true }
            }
            if !changed { break }
        }
        for _ in 0..<2 { absorb(&labels, beside) { t, label in normals[t] == .zero ? 1 : along(t, label) } }
        straighten(&labels, beside) { t, label in normals[t] == .zero ? 1 : along(t, label) }
        absorb(&labels, beside) { t, label in normals[t] == .zero ? 1 : along(t, label) }
        return labels
    }

    /// Draw the lines between charts straighter. A rough surface leaves
    /// them stepping along its facets; here a triangle on a line joins the
    /// chart that most of the triangles within two edges of it have, if it
    /// leans that way at all, which wears the steps down a ring at a time.
    private static func straighten(_ labels: inout [UInt8], _ beside: [Int32], _ fit: (Int, UInt8) -> Float) {
        for _ in 0..<straightening {
            var changed = false
            for t in 0..<labels.count {
                let now = labels[t]
                var tally = [Int](repeating: 0, count: 6), total = 0, edge = false
                for k in 0..<3 {
                    let near = Int(beside[t * 3 + k])
                    guard near >= 0 else { continue }
                    tally[Int(labels[near])] += 1
                    total += 1
                    if labels[near] != now { edge = true }
                    for j in 0..<3 {
                        let far = Int(beside[near * 3 + j])
                        if far >= 0, far != t { tally[Int(labels[far])] += 1; total += 1 }
                    }
                }
                guard edge, let most = tally.max(), most * 2 > total, let label = tally.firstIndex(of: most).map(UInt8.init),
                      label != now, fit(t, label) >= scrapLean else { continue }
                labels[t] = label
                changed = true
            }
            if !changed { break }
        }
    }

    /// Give each scrap of a few triangles the chart most of its border faces.
    private static func absorb(_ labels: inout [UInt8], _ beside: [Int32], _ fit: (Int, UInt8) -> Float) {
        let count = labels.count
        var piece = [Int32](repeating: -1, count: count), stack: [Int] = [], members: [Int] = []
        for first in 0..<count where piece[first] < 0 {
            // Gather the piece, stopping once it is plainly no scrap.
            members.removeAll(keepingCapacity: true)
            stack.append(first)
            piece[first] = Int32(first)
            while let t = stack.popLast() {
                if members.count < scrap { members.append(t) }
                for k in 0..<3 {
                    let other = Int(beside[t * 3 + k])
                    if other >= 0, piece[other] < 0, labels[other] == labels[first] { piece[other] = Int32(first); stack.append(other) }
                }
                if members.count >= scrap { continue }
            }
            guard members.count < scrap else { continue }
            var border = [Int](repeating: 0, count: 6)
            for t in members {
                for k in 0..<3 {
                    let other = Int(beside[t * 3 + k])
                    if other >= 0, labels[other] != labels[first] { border[Int(labels[other])] += 1 }
                }
            }
            guard let most = border.max(), most > 0, let label = border.firstIndex(of: most).map(UInt8.init) else { continue }
            if members.allSatisfy({ fit($0, label) >= scrapLean }) { for t in members { labels[t] = label } }
        }
    }

    /// The axis most of the surface near each triangle faces, whichever way
    /// along it: each triangle adds its area, shared out by how far its
    /// normal leans to each axis, to the corners of the grid cell it sits in,
    /// and reads the sum back at its own middle.
    private static func prevailing(_ positions: [V3], _ indices: [UInt32], _ normals: [V3]) -> [UInt8] {
        var low = V3(repeating: .infinity), high = -low
        for p in positions { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        let size = high - low, step = max(size.x, size.y, size.z, 1e-6) / Float(grid)
        let nodes = SIMD3<Int>(Int(size.x / step) + 2, Int(size.y / step) + 2, Int(size.z / step) + 2)
        var sums = [V3](repeating: .zero, count: nodes.x * nodes.y * nodes.z)
        /// The eight grid corners round a point, and its share in each.
        func corners(_ p: V3, _ body: (Int, Float) -> Void) {
            // Held inside the grid: the middle of a face on the side of the box can round to just outside it.
            let last = V3(Float(nodes.x - 2), Float(nodes.y - 2), Float(nodes.z - 2))
            let g = pointwiseMin(pointwiseMax((p - low) / step, .zero), last), base = g.rounded(.down), f = g - base
            let i = Int(base.x), j = Int(base.y), k = Int(base.z)
            for c in 0..<8 {
                let a = c & 1, b = c >> 1 & 1, d = c >> 2
                let share = (a == 1 ? f.x : 1 - f.x) * (b == 1 ? f.y : 1 - f.y) * (d == 1 ? f.z : 1 - f.z)
                body(i + a + nodes.x * (j + b + nodes.y * (k + d)), share)
            }
        }
        let count = indices.count / 3
        var middles = [V3](repeating: .zero, count: count)
        for t in 0..<count {
            let a = positions[Int(indices[t * 3])], b = positions[Int(indices[t * 3 + 1])], c = positions[Int(indices[t * 3 + 2])]
            middles[t] = (a + b + c) / 3
            let n = normals[t], weight = length(cross(b - a, c - a)) * V3(n.x * n.x, n.y * n.y, n.z * n.z)
            corners(middles[t]) { at, share in sums[at] += weight * share }
        }
        return (0..<count).map { t in
            var sum = V3.zero
            corners(middles[t]) { at, share in sum += sums[at] * share }
            return sum.x >= max(sum.y, sum.z) ? 0 : sum.y >= sum.z ? 1 : 2
        }
    }

    /// The triangle across each edge of each triangle, or -1. Vertices at one
    /// place count as one, so a seam in the mesh's own coordinates or a
    /// crease in its shading does not part the triangles on its two sides.
    private static func neighbours(_ positions: [V3], _ indices: [UInt32]) -> [Int32] {
        var order = Array(0..<UInt32(positions.count))
        @inline(__always) func before(_ a: V3, _ b: V3) -> Bool {
            if a.x != b.x { return a.x < b.x }
            if a.y != b.y { return a.y < b.y }
            return a.z < b.z
        }
        order.sort { before(positions[Int($0)], positions[Int($1)]) }
        var place = [UInt32](repeating: 0, count: positions.count), next: UInt32 = 0
        for (i, v) in order.enumerated() {
            if i > 0, positions[Int(v)] != positions[Int(order[i - 1])] { next += 1 }
            place[Int(v)] = next
        }
        // Every side of every triangle, keyed by the two places it joins; equal keys end up side by side.
        var sides = [SIMD2<UInt64>](repeating: .zero, count: indices.count)
        for corner in 0..<indices.count {
            let a = place[Int(indices[corner])], b = place[Int(indices[corner / 3 * 3 + (corner + 1) % 3])]
            sides[corner] = SIMD2(UInt64(min(a, b)) << 32 | UInt64(max(a, b)), UInt64(corner))
        }
        sides.sort { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        var beside = [Int32](repeating: -1, count: indices.count)
        var i = 0
        while i < sides.count {
            var end = i + 1
            while end < sides.count, sides[end].x == sides[i].x { end += 1 }
            // Exactly two triangles on an edge are neighbours. More, and the surface forks there: no chart is carried across.
            if end - i == 2 {
                let a = Int(sides[i].y), b = Int(sides[i + 1].y)
                beside[a] = Int32(b / 3)
                beside[b] = Int32(a / 3)
            }
            i = end
        }
        return beside
    }
}
