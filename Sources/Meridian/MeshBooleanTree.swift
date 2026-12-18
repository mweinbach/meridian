import Foundation

/// Bounding volume hierarchy over triangle boxes for overlap and axis-ray
/// queries. Items are ordered along a Morton curve and split at range
/// midpoints, which builds in one sort and is identical on every platform.
struct MeshBooleanTree {
    private var low: [V3] = [], high: [V3] = []
    /// Leaves hold a run of `items`; inner nodes hold their two children consecutively.
    private var first: [Int32] = [], count: [Int32] = []
    private var items: [Int32] = []
    private let itemLow: [V3], itemHigh: [V3]

    init(low itemLow: [V3], high itemHigh: [V3], include: (Int) -> Bool) {
        self.itemLow = itemLow
        self.itemHigh = itemHigh
        var lower = V3(repeating: .infinity), upper = -lower
        for i in itemLow.indices where include(i) {
            lower = pointwiseMin(lower, itemLow[i])
            upper = pointwiseMax(upper, itemHigh[i])
        }
        let size = upper - lower
        let scale = V3(size.x > 0 ? 1023 / size.x : 0, size.y > 0 ? 1023 / size.y : 0, size.z > 0 ? 1023 / size.z : 0)
        func spread(_ value: UInt64) -> UInt64 {
            var x = value & 0x3FF
            x = (x | x << 16) & 0x30000FF
            x = (x | x << 8) & 0x300F00F
            x = (x | x << 4) & 0x30C30C3
            x = (x | x << 2) & 0x9249249
            return x
        }
        var order: [UInt64] = []
        for i in itemLow.indices where include(i) {
            let c = ((itemLow[i] + itemHigh[i]) * 0.5 - lower) * scale
            let cx = UInt64(min(1023, max(0, Int(c.x)))), cy = UInt64(min(1023, max(0, Int(c.y)))), cz = UInt64(min(1023, max(0, Int(c.z))))
            let code = spread(cx) | spread(cy) << 1 | spread(cz) << 2
            order.append(code << 32 | UInt64(i))
        }
        order.sort()
        items = order.map { Int32(truncatingIfNeeded: $0) }
        guard !items.isEmpty else { return }
        let nodes = 2 * items.count
        low.reserveCapacity(nodes)
        high.reserveCapacity(nodes)
        grow(1)
        build(0, 0, items.count)
    }

    private mutating func grow(_ nodes: Int) {
        for _ in 0..<nodes {
            low.append(.zero)
            high.append(.zero)
            first.append(0)
            count.append(0)
        }
    }

    private mutating func build(_ node: Int, _ start: Int, _ end: Int) {
        if end - start <= 4 {
            var lower = V3(repeating: .infinity), upper = -lower
            for i in start..<end {
                lower = pointwiseMin(lower, itemLow[Int(items[i])])
                upper = pointwiseMax(upper, itemHigh[Int(items[i])])
            }
            (low[node], high[node], first[node], count[node]) = (lower, upper, Int32(start), Int32(end - start))
            return
        }
        let left = low.count, middle = (start + end) / 2
        grow(2)
        build(left, start, middle)
        build(left + 1, middle, end)
        low[node] = pointwiseMin(low[left], low[left + 1])
        high[node] = pointwiseMax(high[left], high[left + 1])
        first[node] = Int32(left)
    }

    /// Visit every item whose closed box meets the closed query box.
    func overlapping(_ lower: V3, _ upper: V3, _ body: (Int) -> Void) {
        guard !items.isEmpty else { return }
        var stack = [0]
        while let node = stack.popLast() {
            let a = low[node], b = high[node]
            guard a.x <= upper.x, b.x >= lower.x, a.y <= upper.y, b.y >= lower.y, a.z <= upper.z, b.z >= lower.z else { continue }
            if count[node] == 0 {
                stack.append(Int(first[node]))
                stack.append(Int(first[node]) + 1)
                continue
            }
            for i in Int(first[node])..<Int(first[node] + count[node]) {
                let item = Int(items[i]), p = itemLow[item], q = itemHigh[item]
                if p.x <= upper.x && q.x >= lower.x && p.y <= upper.y && q.y >= lower.y && p.z <= upper.z && q.z >= lower.z {
                    body(item)
                }
            }
        }
    }

    /// Visit every item a ray along +X from `origin` can reach. `slack`
    /// widens the boxes to cover the error of an approximate origin.
    func ahead(of origin: SIMD3<Double>, slack: Double, _ body: (Int) -> Void) {
        guard !items.isEmpty else { return }
        func reaches(_ a: V3, _ b: V3) -> Bool {
            Double(b.x) >= origin.x - slack && Double(a.y) <= origin.y + slack && Double(b.y) >= origin.y - slack
                && Double(a.z) <= origin.z + slack && Double(b.z) >= origin.z - slack
        }
        var stack = [0]
        while let node = stack.popLast() {
            guard reaches(low[node], high[node]) else { continue }
            if count[node] == 0 {
                stack.append(Int(first[node]))
                stack.append(Int(first[node]) + 1)
                continue
            }
            for i in Int(first[node])..<Int(first[node] + count[node]) where reaches(itemLow[Int(items[i])], itemHigh[Int(items[i])]) {
                body(Int(items[i]))
            }
        }
    }
}
