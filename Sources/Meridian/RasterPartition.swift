import Foundation

/// The camera axes expressed in the mesh's local coordinates. The same
/// support test applies to the whole draw and its individual index ranges.
struct RasterFrustum {
    let x, y, z, offset: V3
    let slopes: V2
    let orthographic: Bool
    let near, far, margin: Float

    init(_ draw: Draw, right: V3, up: V3, forward: V3, slopes: V2, near: Float, far: Float, orthographic: Bool = false) {
        x = draw.unrotate(right) * draw.scale
        y = draw.unrotate(up) * draw.scale
        z = draw.unrotate(forward) * draw.scale
        offset = V3(dot(draw.offset, right), dot(draw.offset, up), dot(draw.offset, forward))
        self.slopes = slopes
        self.orthographic = orthographic
        self.near = near
        self.far = far
        // Allow for cancellation on assets exported far from their pivot.
        margin = 0.000002 * max(1, draw.radius, length(draw.offset))
    }

    func coverage(_ bounds: (low: V3, high: V3)) -> (depth: Float, extent: V2, inside: Bool)? {
        let center = (bounds.high + bounds.low) * 0.5
        let half = (bounds.high - bounds.low) * 0.5
        let depth = dot(center, z) + offset.z
        let dz = dot(half, pointwiseMax(z, -z)) + margin
        let first = depth - dz, last = depth + dz
        guard last >= near, first <= far else { return nil }
        let p = V2(abs(dot(center, x) + offset.x), abs(dot(center, y) + offset.y))
        let d = V2(dot(half, pointwiseMax(x, -x)), dot(half, pointwiseMax(y, -y))) + margin
        let low = p - d, high = p + d
        let outsideLimit = orthographic ? slopes : last * slopes
        let insideLimit = orthographic ? slopes : first * slopes
        guard low.x <= outsideLimit.x, low.y <= outsideLimit.y else { return nil }
        let inside = first >= near && last <= far && high.x <= insideLimit.x && high.y <= insideLimit.y
        return (first, high, inside)
    }
}

/// A contiguous interval of the original triangle and vertex arrays.
/// Keep source index order and original triangle numbers for exact queries.
struct RasterSpan {
    var indices, vertices: Range<Int>

    init(_ mesh: Mesh) {
        indices = 0..<mesh.indexCount
        vertices = 0..<mesh.vertexCount
    }

    init(indices: Range<Int>, vertices: Range<Int>) {
        self.indices = indices
        self.vertices = vertices
    }
}

struct RasterPartition: Sendable {
    private static let blockSize = 256 * 3
    private static let groupSize = 32

    private struct Block: Sendable {
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        var first: UInt32 = .max, last: UInt32 = 0

        mutating func include(_ other: Block) {
            low = pointwiseMin(low, other.low)
            high = pointwiseMax(high, other.high)
            first = min(first, other.first)
            last = max(last, other.last)
        }
    }

    private let blocks, groups: [Block]

    static func storageBytes(indices: Int) -> Int {
        let count = (indices + blockSize - 1) / blockSize
        return (count + (count + groupSize - 1) / groupSize) * MemoryLayout<Block>.stride
    }

    init(_ mesh: Mesh) {
        let indices = mesh.indices
        var blocks = [Block]()
        blocks.reserveCapacity((indices.count + Self.blockSize - 1) / Self.blockSize)
        for start in stride(from: 0, to: indices.count, by: Self.blockSize) {
            var block = Block()
            for i in start..<min(start + Self.blockSize, indices.count) {
                let index = indices[i], p = mesh.vertices[Int(index)].position
                block.low = pointwiseMin(block.low, p)
                block.high = pointwiseMax(block.high, p)
                block.first = min(block.first, index)
                block.last = max(block.last, index)
            }
            blocks.append(block)
        }
        self.init(blocks: blocks)
    }

    /// Bounds already known for each run of 256 triangles, with the lowest
    /// and highest vertex it names, as a live mesh keeps them.
    init(_ pages: [(low: V3, high: V3, first: UInt32, last: UInt32)]) {
        self.init(blocks: pages.map { Block(low: $0.low, high: $0.high, first: $0.first, last: $0.last) })
    }

    private init(blocks: [Block]) {
        var groups = [Block]()
        groups.reserveCapacity((blocks.count + Self.groupSize - 1) / Self.groupSize)
        for (i, block) in blocks.enumerated() {
            if i.isMultiple(of: Self.groupSize) { groups.append(block) }
            else { groups[groups.count - 1].include(block) }
        }
        self.blocks = blocks
        self.groups = groups
    }

    /// A rigid pose keeps every triangle and vertex interval. Transform
    /// just the corners, even if the object is tilted differently each frame.
    func transformed(_ position: (V3) -> V3) -> RasterPartition {
        RasterPartition(blocks: blocks.map { block in
            var result = Block(first: block.first, last: block.last)
            for i in 0..<8 {
                let p = position(V3(i & 1 == 0 ? block.low.x : block.high.x,
                                    i & 2 == 0 ? block.low.y : block.high.y,
                                    i & 4 == 0 ? block.low.z : block.high.z))
                result.low = pointwiseMin(result.low, p)
                result.high = pointwiseMax(result.high, p)
            }
            return result
        })
    }

    func select(_ mesh: Mesh, view: RasterFrustum, into spans: inout [RasterSpan]) {
        selectBlocks(mesh, into: &spans) { bounds in
            guard let hit = view.coverage(bounds) else { return .outside }
            return hit.inside ? .inside : .partial
        }
    }

    /// Reuse the same hierarchy for other conservative, source-space
    /// broad-phase queries such as a local waterline intersection.
    func select(_ mesh: Mesh, into spans: inout [RasterSpan], intersects: ((low: V3, high: V3)) -> Bool) {
        selectBlocks(mesh, into: &spans) { intersects($0) ? .partial : .outside }
    }

    private enum Coverage { case outside, partial, inside }

    private func selectBlocks(_ mesh: Mesh, into spans: inout [RasterSpan],
                              coverage: ((low: V3, high: V3)) -> Coverage) {
        spans.removeAll(keepingCapacity: true)
        switch coverage(mesh.bounds) {
        case .outside: return
        case .inside: spans.append(RasterSpan(mesh)); return
        case .partial: break
        }
        func include(_ block: Block, _ range: Range<Int>) {
            let start = range.lowerBound * Self.blockSize
            let end = min(range.upperBound * Self.blockSize, mesh.indexCount)
            let lo = Int(block.first), hi = Int(block.last) + 1
            if let tail = spans.last, tail.indices.upperBound == start {
                let combined = min(tail.vertices.lowerBound, lo)..<max(tail.vertices.upperBound, hi)
                spans[spans.count - 1] = RasterSpan(indices: tail.indices.lowerBound..<end, vertices: combined)
            } else { spans.append(RasterSpan(indices: start..<end, vertices: lo..<hi)) }
        }
        for (i, group) in groups.enumerated() {
            let area = coverage((group.low, group.high))
            if area == .outside { continue }
            let start = i * Self.groupSize, range = start..<min(start + Self.groupSize, blocks.count)
            if area == .inside { include(group, range); continue }
            for j in range {
                let block = blocks[j]
                if coverage((block.low, block.high)) != .outside { include(block, j..<(j + 1)) }
            }
        }
        // Unordered scan indices can reference most of the mesh from each
        // block. Never transform more vertices than a single linear sweep.
        if spans.reduce(0, { $0 + $1.vertices.count }) > mesh.vertexCount {
            spans.removeAll(keepingCapacity: true)
            spans.append(RasterSpan(mesh))
        }
    }
}
