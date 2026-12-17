import Foundation

/// What a viewer has to bring up to date after an edit.
public struct SculptUpdate: Sendable, Equatable {
    /// Pages of `Sculpt.pageSize` vertices whose position, normal or mask changed; ascending.
    public internal(set) var vertexPages: [Int] = []
    /// Pages of `Sculpt.pageSize` faces whose group changed; ascending.
    public internal(set) var facePages: [Int] = []
    /// Box around the changed surface, before and after. Nil when nothing moved.
    public internal(set) var bounds: (low: V3, high: V3)?
    public internal(set) var moved = false

    public var isEmpty: Bool { vertexPages.isEmpty && facePages.isEmpty }

    /// Runs of vertices that changed, neighboring pages joined.
    public func vertexRanges(in sculpt: Sculpt) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for p in vertexPages {
            let r = sculpt.vertices.range(p)
            if let last = result.last, last.upperBound == r.lowerBound { result[result.count - 1] = last.lowerBound..<r.upperBound }
            else { result.append(r) }
        }
        return result
    }

    /// The same for the vertices of `Sculpt.mesh()`, whose seam copies follow the sculpt's own.
    public func meshRanges(in sculpt: Sculpt) -> [Range<Int>] {
        let layout = sculpt.topology.layout, n = sculpt.vertexCount
        guard !layout.extras.isEmpty else { return vertexRanges(in: sculpt) }
        return vertexRanges(in: sculpt) + vertexPages.compactMap {
            let r = layout.extraStart[$0]..<layout.extraStart[$0 + 1]
            return r.isEmpty ? nil : (n + r.lowerBound)..<(n + r.upperBound)
        }
    }

    mutating func join(_ other: SculptUpdate) {
        if !other.vertexPages.isEmpty { vertexPages = (vertexPages + other.vertexPages).sorted().uniqued() }
        if !other.facePages.isEmpty { facePages = (facePages + other.facePages).sorted().uniqued() }
        moved = moved || other.moved
        if let b = other.bounds {
            bounds = bounds.map { (pointwiseMin($0.low, b.low), pointwiseMax($0.high, b.high)) } ?? b
        }
    }

    public static func == (a: SculptUpdate, b: SculptUpdate) -> Bool {
        a.vertexPages == b.vertexPages && a.facePages == b.facePages && a.moved == b.moved
            && a.bounds?.low == b.bounds?.low && a.bounds?.high == b.bounds?.high
    }
}

/// One finished edit of a sculpt: what changed, and the pages to take it back
/// or do it again. It holds only the pages the edit replaced.
public struct SculptChange: Sendable {
    public let update: SculptUpdate
    public var isEmpty: Bool { update.isEmpty }

    private struct Side {
        var vertices: [SculptPages<V4>.Page] = []
        var normals: [SculptPages<V3>.Page] = []
        var groups: [SculptPages<Int32>.Page] = []
    }
    private let topology: SculptTopology
    private let old, new: Side

    init(from before: Sculpt, to after: inout Sculpt) {
        topology = after.topology
        var update = SculptUpdate()
        let positions = after.vertices.replaced(since: before.vertices), shading = after.normals.replaced(since: before.normals)
        update.vertexPages = (positions + shading).sorted().uniqued()
        update.facePages = after.groups.replaced(since: before.groups)
        for p in positions {
            let a = before.vertices.table[p], b = after.vertices.table[p]
            guard after.vertices.range(p).contains(where: { a[$0 & 255].xyz != b[$0 & 255].xyz }) else { continue }
            update.moved = true
            var box = before.boxes[before.leafBase + p]
            box.include(after.boxes[after.leafBase + p])
            update.bounds = update.bounds.map { (pointwiseMin($0.low, box.low), pointwiseMax($0.high, box.high)) } ?? (box.low, box.high)
        }
        self.update = update
        func side(_ s: Sculpt) -> Side {
            Side(vertices: update.vertexPages.map { s.vertices.pages[$0] }, normals: update.vertexPages.map { s.normals.pages[$0] },
                 groups: update.facePages.map { s.groups.pages[$0] })
        }
        old = side(before)
        new = side(after)
        after.digests.mark(vertices: positions, groups: update.facePages)
    }

    fileprivate func install(_ sculpt: inout Sculpt, backwards: Bool) throws {
        let from = backwards ? new : old, to = backwards ? old : new
        guard sculpt.topology === topology,
              zip(update.vertexPages, from.vertices).allSatisfy({ sculpt.vertices.pages[$0] === $1 }),
              zip(update.facePages, from.groups).allSatisfy({ sculpt.groups.pages[$0] === $1 }) else {
            throw ModelingError("The sculpt has changed since this edit, so it cannot be \(backwards ? "undone" : "redone") on its own")
        }
        for (i, p) in update.vertexPages.enumerated() {
            sculpt.vertices.replace(p, with: to.vertices[i])
            sculpt.normals.replace(p, with: to.normals[i])
        }
        for (i, p) in update.facePages.enumerated() { sculpt.groups.replace(p, with: to.groups[i]) }
        if update.moved { sculpt.refit(sculpt.topology.reach(of: update.vertexPages)) }
        sculpt.digests.mark(vertices: update.vertexPages, groups: update.facePages)
    }
}

extension Sculpt {
    /// Take back an edit. It must be the last one still in effect on the pages it touched.
    public mutating func undo(_ change: SculptChange) throws { try change.install(&self, backwards: true) }
    /// Do an undone edit again.
    public mutating func redo(_ change: SculptChange) throws { try change.install(&self, backwards: false) }
}

/// Content keys per page, so that hashing after a stroke costs what the stroke touched.
struct SculptDigests: Sendable {
    private var vertices: [StackDigest?] = []
    private var groups: [StackDigest?] = []
    var base: StackDigest?

    mutating func mark(vertices v: [Int], groups g: [Int]) {
        if !vertices.isEmpty { for p in v { vertices[p] = nil } }
        if !groups.isEmpty { for p in g { groups[p] = nil } }
    }

    private static func fill<T>(_ list: inout [StackDigest?], _ pages: SculptPages<T>) -> StackDigest {
        if list.count != pages.pages.count { list = [StackDigest?](repeating: nil, count: pages.pages.count) }
        let stale = list.indices.filter { list[$0] == nil }
        let fresh = formParallelMap(stale.count, threads: stale.count > 64 ? ProcessInfo.processInfo.activeProcessorCount : 1) {
            SculptDigest.words(pages.bytes(stale[$0]))
        }
        for (i, p) in stale.enumerated() { list[p] = fresh[i] }
        var digest = StackDigest()
        for value in list { digest.mix(value!) }
        return digest
    }

    static func text(_ digest: StackDigest) -> String {
        func hex(_ x: UInt64) -> String {
            let text = String(x, radix: 16)
            return String(repeating: "0", count: 16 - text.count) + text
        }
        return hex(digest.a) + hex(digest.b)
    }

    mutating func all(_ s: Sculpt) -> StackDigest {
        var digest = s.topology.digest
        digest.mix(Self.fill(&vertices, s.vertices))
        digest.mix(Self.fill(&groups, s.groups))
        if base == nil {
            var none: [StackDigest?] = []
            base = Self.fill(&none, s.base)
        }
        digest.mix(base!)
        return digest
    }
}

extension Sculpt: Equatable {
    /// 32 hexadecimal digits naming the exact content: form, masks, groups,
    /// connections, coordinates and saved base. Equal keys mean equal bytes.
    public mutating func contentKey() -> String { SculptDigests.text(digests.all(self)) }

    public var key: String {
        var copy = self
        return copy.contentKey()
    }

    public static func == (a: Sculpt, b: Sculpt) -> Bool { a.key == b.key }
}
