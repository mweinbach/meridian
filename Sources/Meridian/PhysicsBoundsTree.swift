import Foundation

/// Bounding volume hierarchy over boxes in double precision, shared by the
/// broad phase and by triangle meshes. Items are ordered along a Morton curve
/// and split at range midpoints: one sort, a balanced tree, and the same tree
/// on every platform. The tree only prunes. Callers test the items it offers,
/// so its shape never reaches a result.
struct BoundsTree {
    private var low: [D3] = [], high: [D3] = []
    /// A leaf holds a run of `items`; an inner node its two children, adjacent.
    private var first: [Int32] = [], count: [Int32] = []
    private(set) var items: [Int32] = []

    var isEmpty: Bool { items.isEmpty }
    var bounds: (low: D3, high: D3)? { items.isEmpty ? nil : (low[0], high[0]) }

    init() {}

    init(low itemLow: [D3], high itemHigh: [D3]) {
        guard !itemLow.isEmpty else { return }
        var lower = itemLow[0], upper = itemHigh[0]
        for i in itemLow.indices {
            lower = pointwiseMin(lower, itemLow[i])
            upper = pointwiseMax(upper, itemHigh[i])
        }
        let size = upper - lower
        let scale = D3(size.x > 0 ? 1023 / size.x : 0, size.y > 0 ? 1023 / size.y : 0, size.z > 0 ? 1023 / size.z : 0)
        func spread(_ value: UInt64) -> UInt64 {
            var x = value & 0x3ff
            x = (x | x << 16) & 0x30000ff
            x = (x | x << 8) & 0x300f00f
            x = (x | x << 4) & 0x30c30c3
            x = (x | x << 2) & 0x9249249
            return x
        }
        var order = [UInt64]()
        order.reserveCapacity(itemLow.count)
        for i in itemLow.indices {
            let c = ((itemLow[i] + itemHigh[i]) * 0.5 - lower) * scale
            let code = spread(UInt64(c.x)) | spread(UInt64(c.y)) << 1 | spread(UInt64(c.z)) << 2
            order.append(code << 32 | UInt64(i))
        }
        order.sort()
        items = order.map { Int32(truncatingIfNeeded: $0) }
        let nodes = max(1, items.count / 2)
        low.reserveCapacity(nodes)
        high.reserveCapacity(nodes)
        grow(1)
        build(0, 0, items.count, itemLow, itemHigh)
    }

    private mutating func grow(_ nodes: Int) {
        for _ in 0..<nodes {
            low.append(.zero)
            high.append(.zero)
            first.append(0)
            count.append(0)
        }
    }

    private mutating func build(_ node: Int, _ start: Int, _ end: Int, _ itemLow: [D3], _ itemHigh: [D3]) {
        if end - start <= 4 {
            (first[node], count[node]) = (Int32(start), Int32(end - start))
            fit(node, itemLow, itemHigh)
            return
        }
        let left = low.count, middle = (start + end) / 2
        grow(2)
        build(left, start, middle, itemLow, itemHigh)
        build(left + 1, middle, end, itemLow, itemHigh)
        first[node] = Int32(left)
        fit(node, itemLow, itemHigh)
    }

    private mutating func fit(_ node: Int, _ itemLow: [D3], _ itemHigh: [D3]) {
        let start = Int(first[node])
        if count[node] == 0 {
            low[node] = pointwiseMin(low[start], low[start + 1])
            high[node] = pointwiseMax(high[start], high[start + 1])
            return
        }
        var lower = itemLow[Int(items[start])], upper = itemHigh[Int(items[start])]
        for i in (start + 1)..<(start + Int(count[node])) {
            lower = pointwiseMin(lower, itemLow[Int(items[i])])
            upper = pointwiseMax(upper, itemHigh[Int(items[i])])
        }
        low[node] = lower
        high[node] = upper
    }

    /// The same items have moved. Children always follow their parent, so
    /// one pass from the back fits every node after its children.
    mutating func refit(low itemLow: [D3], high itemHigh: [D3]) {
        for node in low.indices.reversed() { fit(node, itemLow, itemHigh) }
    }

    /// Offer every item in a leaf whose box meets the closed query box.
    func overlapping(_ lower: D3, _ upper: D3, _ body: (Int) -> Void) {
        guard !items.isEmpty else { return }
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: 96) { stack in
            var top = 0
            stack[0] = 0
            while top >= 0 {
                let node = Int(stack[top])
                top -= 1
                let a = low[node], b = high[node]
                guard a.x <= upper.x, b.x >= lower.x, a.y <= upper.y, b.y >= lower.y, a.z <= upper.z, b.z >= lower.z else { continue }
                if count[node] == 0 {
                    stack[top + 1] = first[node]
                    stack[top + 2] = first[node] + 1
                    top += 2
                    continue
                }
                for i in Int(first[node])..<Int(first[node] + count[node]) { body(Int(items[i])) }
            }
        }
    }

    /// Offer every item in a leaf whose box a segment from `origin` along
    /// `travel` can touch, the box widened by `margin`. `limit` returns the
    /// fraction of the segment still of interest, so a hit shortens the search.
    func along(_ origin: D3, _ travel: D3, margin: D3 = .zero, _ body: (Int) -> Void, limit: () -> Double = { 1 }) {
        guard !items.isEmpty else { return }
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: 96) { stack in
            var top = 0
            stack[0] = 0
            while top >= 0 {
                let node = Int(stack[top])
                top -= 1
                var near = 0.0, far = limit()
                let a = low[node] - margin - origin, b = high[node] + margin - origin
                for axis in 0..<3 {
                    if travel[axis] == 0 {
                        if a[axis] > 0 || b[axis] < 0 { near = 2 }
                        continue
                    }
                    let t = a[axis] / travel[axis], u = b[axis] / travel[axis]
                    near = max(near, min(t, u))
                    far = min(far, max(t, u))
                }
                guard near <= far else { continue }
                if count[node] == 0 {
                    stack[top + 1] = first[node]
                    stack[top + 2] = first[node] + 1
                    top += 2
                    continue
                }
                for i in Int(first[node])..<Int(first[node] + count[node]) { body(Int(items[i])) }
            }
        }
    }
}
