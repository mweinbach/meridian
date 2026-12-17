// Shared by the scene hierarchy (draws) and each mesh hierarchy (indexed triangles).
struct RayBounds: Sendable {
    var low = V3(repeating: .infinity)
    var high = V3(repeating: -.infinity)

    mutating func include(_ point: V3) {
        low = low.replacing(with: point, where: point .< low)
        high = high.replacing(with: point, where: point .> high)
    }

    mutating func include(_ other: RayBounds) {
        low = low.replacing(with: other.low, where: other.low .< low)
        high = high.replacing(with: other.high, where: other.high .> high)
    }

    var center: V3 { (low + high) * 0.5 }
    var halfArea: Float {
        let d = high - low
        return d.x * d.y + d.y * d.z + d.z * d.x
    }

    func transformed(_ draw: Draw) -> RayBounds {
        // Evaluate both extremes on each axis rather than transforming a sphere:
        // in particular, a thin wall should stay thin in the top-level tree.
        var result = RayBounds()
        for i in 0..<8 {
            let corner = V3(i & 1 == 0 ? low.x : high.x, i & 2 == 0 ? low.y : high.y,
                            i & 4 == 0 ? low.z : high.z)
            result.include(draw.transform(corner))
        }
        // The inverse transform of a ray rounds independently of these corners.
        let error = (absComponents(draw.offset) + absComponents(result.high) + absComponents(result.low))
            * (4 * Float.ulpOfOne)
        result.low -= error
        result.high += error
        return result
    }
}

private func absComponents(_ p: V3) -> V3 { V3(abs(p.x), abs(p.y), abs(p.z)) }

struct RaySlabs {
    let origin: V3
    private let inverse: V3
    private let negative: SIMDMask<SIMD3<Int32>>

    init(_ origin: V3, _ direction: V3) {
        self.origin = origin
        inverse = 1 / direction
        negative = inverse .< 0
    }

    @inline(__always)
    func entry(_ box: RayBounds, _ minimum: Float, _ maximum: Float) -> Float {
        let a = box.low.replacing(with: box.high, where: negative)
        let b = box.high.replacing(with: box.low, where: negative)
        var near = (a - origin) * inverse
        var far = (b - origin) * inverse
        // Parallel and *on* a slab: 0 * infinity imposes no restriction. This
        // also handles zero-thickness boxes and either sign of zero direction.
        near.replace(with: -.infinity, where: near .!= near)
        far.replace(with: .infinity, where: far .!= far)
        let first = max(minimum, near.max())
        let last = min(maximum, far.min() * (1 + 4 * Float.ulpOfOne))
        return first <= last ? first : .infinity
    }
}

struct RayPrimitive {
    let box: RayBounds
    let index: Int
}

struct RayBVH: Sendable {
    private struct Node: Sendable {
        var box: RayBounds
        // Children occupy adjacent slots. A nonzero count denotes a leaf.
        var start: Int
        var count: Int
    }

    private struct Bin {
        var box = RayBounds()
        var count = 0
        var prefixCost: Float = 0
    }

    private struct Pending {
        let index: Int
        let entry: Float
    }

    private static let depthLimit = 48
    private var nodes = [Node]()
    private let indices: [Int]
    var bounds: RayBounds? { nodes.first?.box }

    init(_ items: inout [RayPrimitive], leafSize: Int) {
        guard !items.isEmpty else { indices = []; return }
        var tree = [Node]()
        tree.reserveCapacity(max(1, 2 * items.count / leafSize))
        tree.append(Node(box: RayBounds(), start: 0, count: items.count))
        Self.build(&tree, 0, &items, leafSize, 0)
        nodes = tree
        indices = items.map(\.index)
    }

    private static func build(_ tree: inout [Node], _ node: Int, _ items: inout [RayPrimitive],
                              _ leafSize: Int, _ depth: Int) {
        let start = tree[node].start, count = tree[node].count
        let end = start + count
        var box = RayBounds(), centers = RayBounds()
        for i in start..<end {
            box.include(items[i].box)
            centers.include(items[i].box.center)
        }
        tree[node].box = box
        guard count > leafSize, depth < depthLimit else { return }
        let span = centers.high - centers.low
        let axis = span.x >= span.y && span.x >= span.z ? 0 : (span.y >= span.z ? 1 : 2)
        guard span[axis] > 0 else { return }
        let origin = centers.low[axis]
        let scale = 12 / span[axis]
        guard scale.isFinite, scale > 0 else { return }
        @inline(__always) func bin(_ item: RayPrimitive) -> Int {
            min(11, Int((item.box.center[axis] - origin) * scale))
        }

        // Binned surface area heuristic. Temporary bins are gone before the
        // recursive calls; no per-node arrays or sorted triangle copies.
        let cut = withUnsafeTemporaryAllocation(of: Bin.self, capacity: 12) { bins -> Int in
            bins.initialize(repeating: Bin())
            defer { bins.deinitialize() }
            for i in start..<end {
                let bucket = bin(items[i])
                bins[bucket].count += 1
                bins[bucket].box.include(items[i].box)
            }
            var left = RayBounds(), leftCount = 0
            for i in 0..<11 {
                left.include(bins[i].box)
                leftCount += bins[i].count
                bins[i].prefixCost = left.halfArea * Float(leftCount)
            }
            var best = -1, bestCost = Float.infinity
            var right = RayBounds(), rightCount = 0
            for i in stride(from: 11, through: 1, by: -1) {
                right.include(bins[i].box)
                rightCount += bins[i].count
                let cost = bins[i - 1].prefixCost + right.halfArea * Float(rightCount)
                if cost < bestCost { best = i; bestCost = cost }
            }
            if count <= leafSize * 2 && bestCost >= Float(count - 1) * box.halfArea { return -1 }
            return best
        }
        guard cut > 0 else { return }
        var split = start, tail = end
        while split < tail {
            if bin(items[split]) < cut { split += 1 }
            else { tail -= 1; items.swapAt(split, tail) }
        }
        guard split > start, split < end else { return }
        let child = tree.count
        tree[node].count = 0
        tree[node].start = child
        tree.append(Node(box: RayBounds(), start: start, count: split - start))
        tree.append(Node(box: RayBounds(), start: split, count: end - split))
        build(&tree, child, &items, leafSize, depth + 1)
        build(&tree, child + 1, &items, leafSize, depth + 1)
    }

    /// The visitor tightens the upper bound on a closest hit, or returns true
    /// to stop immediately for an occlusion query. Traverse near children first.
    @inline(__always)
    func visit(_ ray: RaySlabs, minimum: Float, maximum: inout Float,
               _ visitor: (Int, inout Float) -> Bool) -> Bool {
        guard let root = nodes.first, ray.entry(root.box, minimum, maximum).isFinite else { return false }
        return withUnsafeTemporaryAllocation(of: Pending.self, capacity: Self.depthLimit) { pending in
            var top = 0, current = 0
            while true {
                let node = nodes[current]
                if node.count > 0 {
                    for i in node.start..<(node.start + node.count) {
                        if visitor(indices[i], &maximum) { return true }
                    }
                } else {
                    let a = ray.entry(nodes[node.start].box, minimum, maximum)
                    let b = ray.entry(nodes[node.start + 1].box, minimum, maximum)
                    if a.isFinite || b.isFinite {
                        current = a <= b ? node.start : node.start + 1
                        if a.isFinite && b.isFinite {
                            pending[top] = Pending(index: a <= b ? node.start + 1 : node.start, entry: max(a, b))
                            top += 1
                        }
                        continue
                    }
                }
                repeat {
                    guard top != 0 else { return false }
                    top -= 1
                } while pending[top].entry > maximum
                current = pending[top].index
            }
        }
    }
}

extension RayBounds {
    /// Squared distance from a point to the box; zero inside.
    @inline(__always)
    func squaredDistance(to p: V3) -> Float {
        let d = pointwiseMax(pointwiseMax(low - p, p - high), .zero)
        return dot(d, d)
    }
}

extension RayBVH {
    /// Visit items whose boxes lie within `limit` (a squared distance) of a
    /// point, nearer children first. The visitor may tighten the limit. Items
    /// exactly at the limit are visited, so a tie can be settled by index.
    @inline(__always)
    func visit(near p: V3, limit: inout Float, _ visitor: (Int, inout Float) -> Void) {
        guard let root = nodes.first, root.box.squaredDistance(to: p) <= limit else { return }
        withUnsafeTemporaryAllocation(of: Pending.self, capacity: Self.depthLimit + 1) { pending in
            var top = 0, current = 0
            while true {
                let node = nodes[current]
                if node.count > 0 {
                    for i in node.start..<(node.start + node.count) { visitor(indices[i], &limit) }
                } else {
                    let a = nodes[node.start].box.squaredDistance(to: p), b = nodes[node.start + 1].box.squaredDistance(to: p)
                    let near = a <= b ? node.start : node.start + 1, far = a <= b ? node.start + 1 : node.start
                    if max(a, b) <= limit {
                        pending[top] = Pending(index: far, entry: max(a, b))
                        top += 1
                    }
                    if min(a, b) <= limit {
                        current = near
                        continue
                    }
                }
                repeat {
                    guard top != 0 else { return }
                    top -= 1
                } while pending[top].entry > limit
                current = pending[top].index
            }
        }
    }
}
