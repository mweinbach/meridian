import Foundation

extension MeshUnwrapChart {
    /// Turn the chart so its smallest enclosing rectangle is upright and
    /// tall, and move that rectangle's corner to the origin.
    mutating func align() {
        // Convex hull by monotone chain. The best rectangle shares a side with it.
        let sorted = uv.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        func side(_ a: D2, _ b: D2, _ c: D2) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        var hull: [D2] = []
        for pass in 0..<2 {
            let base = hull.count
            for p in pass == 0 ? sorted : sorted.reversed() {
                while hull.count >= base + 2 && side(hull[hull.count - 2], hull[hull.count - 1], p) <= 0 { hull.removeLast() }
                hull.append(p)
            }
            hull.removeLast()
        }
        var best = D2(1, 0), least = Double.infinity
        for i in hull.indices where hull.count > 2 {
            var d = hull[(i + 1) % hull.count] - hull[i]
            let length = (d * d).sum().squareRoot()
            guard length > 0 else { continue }
            d /= length
            var low = D2(repeating: .infinity), high = -low
            for p in hull {
                let q = D2(p.x * d.x + p.y * d.y, p.y * d.x - p.x * d.y)
                low = pointwiseMin(low, q)
                high = pointwiseMax(high, q)
            }
            let extent = high - low
            if extent.x * extent.y < least * (1 - 1e-12) { (least, best) = (extent.x * extent.y, d) }
        }
        var low = D2(repeating: .infinity), high = -low
        for i in uv.indices {
            uv[i] = D2(uv[i].x * best.x + uv[i].y * best.y, uv[i].y * best.x - uv[i].x * best.y)
            low = pointwiseMin(low, uv[i])
            high = pointwiseMax(high, uv[i])
        }
        if high.x - low.x > high.y - low.y {
            // A quarter turn, which keeps the winding.
            for i in uv.indices { uv[i] = D2(-uv[i].y, uv[i].x) }
            (low, high) = (D2(-high.y, low.x), D2(-low.y, high.x))
        }
        for i in uv.indices { uv[i] -= low }
        size = high - low
    }
}

enum MeshUnwrapPacking {
    /// Bottom-left skyline packing into a strip one unit wide. Rectangles
    /// go in the order given; each takes the lowest place it fits, leftmost
    /// on ties. Returns nil when one is wider than the strip.
    static func place(_ sizes: [D2], order: [Int]) -> (origins: [D2], height: Double)? {
        var starts = [0.0], tops = [0.0]
        var origins = [D2](repeating: .zero, count: sizes.count), height = 0.0
        for index in order {
            let size = sizes[index]
            guard size.x <= 1 else { return nil }
            var best = -1, bestTop = Double.infinity
            for i in starts.indices {
                guard starts[i] + size.x <= 1 + 1e-12 else { break }
                var top = 0.0, j = i
                while j < starts.count && starts[j] < starts[i] + size.x {
                    top = max(top, tops[j])
                    j += 1
                }
                if top < bestTop { (best, bestTop) = (i, top) }
            }
            guard best >= 0 else { return nil }
            let left = starts[best], right = left + size.x
            origins[index] = D2(left, bestTop)
            height = max(height, bestTop + size.y)
            // Replace the skyline under the rectangle with its top edge.
            var last = best, resume = tops[best]
            while last < starts.count && starts[last] < right {
                resume = tops[last]
                last += 1
            }
            let end = last < starts.count ? starts[last] : 1
            starts.replaceSubrange(best..<last, with: right < end - 1e-12 ? [left, right] : [left])
            tops.replaceSubrange(best..<last, with: right < end - 1e-12 ? [bestTop + size.y, resume] : [bestTop + size.y])
        }
        return (origins, height)
    }

    /// Scale every chart by one factor, the largest that lets them all fit
    /// in the unit square with `margin` between them, and place them.
    /// Returns the factor: texture units per meter.
    static func pack(_ charts: inout [MeshUnwrapChart], margin: Double) throws -> Double {
        var area = 0.0, longest = 0.0
        for chart in charts {
            area += chart.size.x * chart.size.y
            longest = max(longest, chart.size.y)
        }
        guard area > 0, longest > 0 else { throw ModelingError("Mesh has no area to unwrap") }
        let order = charts.indices.sorted {
            charts[$0].size.y != charts[$1].size.y ? charts[$0].size.y > charts[$1].size.y
                : charts[$0].size.x != charts[$1].size.x ? charts[$0].size.x > charts[$1].size.x : $0 < $1
        }
        func attempt(_ scale: Double) -> [D2]? {
            guard let placed = place(charts.map { $0.size * scale + D2(repeating: margin) }, order: order), placed.height <= 1 else { return nil }
            return placed.origins
        }
        var high = min(1 / area.squareRoot(), 1 / longest), low = high * 1e-9
        guard var origins = attempt(low) else {
            throw ModelingError("\(charts.count) charts with this margin do not fit the texture. Use a smaller margin or a larger resolution.")
        }
        if let all = attempt(high) { (low, origins) = (high, all) }
        else {
            for _ in 0..<40 {
                let middle = (low + high) / 2
                if let fit = attempt(middle) { (low, origins) = (middle, fit) } else { high = middle }
                if high - low < 1e-4 * low { break }
            }
        }
        for i in charts.indices {
            for k in charts[i].uv.indices {
                let p = charts[i].uv[k] * low + origins[i] + D2(repeating: margin / 2)
                charts[i].uv[k] = D2(min(1, max(0, p.x)), min(1, max(0, p.y)))
            }
        }
        return low
    }
}
