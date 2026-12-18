import Foundation

/// What a viewer has to bring up to date after an edit.
public struct SculptUpdate: Sendable, Equatable {
    /// Pages of `Sculpt.pageSize` vertices whose position, normal, mask or liveness changed; ascending.
    public internal(set) var vertexPages: [Int] = []
    /// Pages of `Sculpt.pageSize` faces whose group changed; ascending.
    public internal(set) var facePages: [Int] = []
    /// Pages of `Sculpt.pageSize` triangles whose corners or liveness changed (dynamic topology); ascending.
    public internal(set) var trianglePages: [Int] = []
    /// True when dynamic topology was entered/left or any triangle/vertex slot connectivity changed.
    public internal(set) var topologyChanged = false
    /// Box around the changed surface, before and after. Nil when nothing moved.
    public internal(set) var bounds: (low: V3, high: V3)?
    public internal(set) var moved = false

    public var isEmpty: Bool { vertexPages.isEmpty && facePages.isEmpty && trianglePages.isEmpty && !topologyChanged }

    /// Runs of vertices that changed, neighboring pages joined.
    public func vertexRanges(in sculpt: Sculpt) -> [Range<Int>] {
        let limit = sculpt.vertexSlotCount
        var result: [Range<Int>] = []
        for p in vertexPages {
            let lo = p << 8, hi = min(limit, (p + 1) << 8)
            guard lo < hi else { continue }
            let r = lo..<hi
            if let last = result.last, last.upperBound == r.lowerBound { result[result.count - 1] = last.lowerBound..<r.upperBound }
            else { result.append(r) }
        }
        return result
    }

    /// The same for the vertices of `Sculpt.mesh()`, whose seam copies follow the sculpt's own.
    public func meshRanges(in sculpt: Sculpt) -> [Range<Int>] {
        if sculpt.isDynamicTopology { return vertexRanges(in: sculpt) }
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
        if !other.trianglePages.isEmpty { trianglePages = (trianglePages + other.trianglePages).sorted().uniqued() }
        topologyChanged = topologyChanged || other.topologyChanged
        moved = moved || other.moved
        if let b = other.bounds {
            bounds = bounds.map { (pointwiseMin($0.low, b.low), pointwiseMax($0.high, b.high)) } ?? b
        }
    }

    public static func == (a: SculptUpdate, b: SculptUpdate) -> Bool {
        a.vertexPages == b.vertexPages && a.facePages == b.facePages && a.trianglePages == b.trianglePages
            && a.topologyChanged == b.topologyChanged && a.moved == b.moved
            && a.bounds?.low == b.bounds?.low && a.bounds?.high == b.bounds?.high
    }
}

/// Page-level diff between two `SculptPages` stores of the same type (which may differ in length).
private struct PageDiff<T: BitwiseCopyable & Sendable>: @unchecked Sendable {
    let oldCount, newCount: Int
    let oldPageCount, newPageCount: Int
    let indices: [Int]
    let oldPages: [SculptPages<T>.Page?]
    let newPages: [SculptPages<T>.Page?]

    var byteCount: Int {
        indices.count * SculptPages<T>.size * MemoryLayout<T>.stride * 2
    }

    init(from a: SculptPages<T>, to b: SculptPages<T>) {
        oldCount = a.count; newCount = b.count
        oldPageCount = a.pages.count; newPageCount = b.pages.count
        let total = max(a.pages.count, b.pages.count)
        var idx: [Int] = [], old: [SculptPages<T>.Page?] = [], new: [SculptPages<T>.Page?] = []
        for p in 0..<total {
            let ap = p < a.pages.count ? a.pages[p] : nil
            let bp = p < b.pages.count ? b.pages[p] : nil
            if ap !== bp {
                idx.append(p); old.append(ap); new.append(bp)
            }
        }
        indices = idx; oldPages = old; newPages = new
    }

    func matches(_ store: SculptPages<T>, backwards: Bool) -> Bool {
        let count = backwards ? newCount : oldCount
        let pageCount = backwards ? newPageCount : oldPageCount
        guard store.count == count, store.pages.count == pageCount else { return false }
        let expected = backwards ? newPages : oldPages
        for (i, p) in indices.enumerated() {
            let cur = p < store.pages.count ? store.pages[p] : nil
            if cur !== expected[i] { return false }
        }
        return true
    }

    func apply(to store: inout SculptPages<T>, backwards: Bool, padding: T) {
        let targetCount = backwards ? oldCount : newCount
        let target = backwards ? oldPages : newPages
        store.resize(to: targetCount, repeating: padding)
        for (i, p) in indices.enumerated() {
            if let page = target[i], p < store.pages.count { store.replace(p, with: page) }
        }
    }
}

private struct DynamicChange: Sendable {
    let identity: SculptDynamic.Identity
    let oldVersion, newVersion: UInt64
    let oldLiveV, newLiveV, oldLiveF, newLiveF: Int
    let oldEdge, newEdge: Float
    let vertices, base: PageDiff<V4>
    let normals: PageDiff<V3>
    let groups, corners: PageDiff<Int32>
    let faces, twins: PageDiff<SculptTri>
    let parts, vLive, fLive: PageDiff<UInt16>
    let faceNodes, vertexNodes: PageDiff<SculptBVHNode>
    let faceLeaves, vertexLeaves: PageDiff<Int32>
    let oldFaceRoot, newFaceRoot, oldVertexRoot, newVertexRoot: Int32

    var byteCount: Int {
        256 + vertices.byteCount + base.byteCount + normals.byteCount + groups.byteCount + corners.byteCount
            + faces.byteCount + twins.byteCount + parts.byteCount + vLive.byteCount + fLive.byteCount
            + faceNodes.byteCount + vertexNodes.byteCount + faceLeaves.byteCount + vertexLeaves.byteCount
    }
}

/// One finished edit of a sculpt: what changed, and the pages to take it back
/// or do it again. For edits within one static or dynamic sculpt it holds only
/// the pages the edit replaced.
public struct SculptChange: Sendable {
    public let update: SculptUpdate
    public var isEmpty: Bool { update.isEmpty }
    /// Estimated bytes retained exclusively by this undo record.
    public let memoryFootprint: Int

    private struct Side {
        var vertices: [SculptPages<V4>.Page] = []
        var normals: [SculptPages<V3>.Page] = []
        var groups: [SculptPages<Int32>.Page] = []
    }

    private enum Payload: Sendable {
        case empty
        case plain(topology: SculptTopology, old: Side, new: Side)
        case dynamic(DynamicChange)
        case swap(before: Sculpt, after: Sculpt, beforeKey: String, afterKey: String)
    }

    private let payload: Payload

    init(emptyFor _: Sculpt) {
        update = SculptUpdate()
        memoryFootprint = 64
        payload = .empty
    }

    init(from before: Sculpt, to after: inout Sculpt) {
        if let bd = before.dynamic, let ad = after.dynamic, bd.identity === ad.identity {
            let vDiff = PageDiff(from: before.vertices, to: after.vertices)
            let nDiff = PageDiff(from: before.normals, to: after.normals)
            let bDiff = PageDiff(from: before.base, to: after.base)
            let gDiff = PageDiff(from: before.groups, to: after.groups)
            let cDiff = PageDiff(from: bd.vertexCorner, to: ad.vertexCorner)
            let fDiff = PageDiff(from: bd.faces, to: ad.faces)
            let tDiff = PageDiff(from: bd.twins, to: ad.twins)
            let pDiff = PageDiff(from: bd.parts, to: ad.parts)
            let vlDiff = PageDiff(from: bd.vertexLive, to: ad.vertexLive)
            let flDiff = PageDiff(from: bd.triangleLive, to: ad.triangleLive)
            let fnDiff = PageDiff(from: bd.faceBVH.nodes, to: ad.faceBVH.nodes)
            let vnDiff = PageDiff(from: bd.vertexBVH.nodes, to: ad.vertexBVH.nodes)
            let flfDiff = PageDiff(from: bd.faceBVH.leafOf, to: ad.faceBVH.leafOf)
            let vlfDiff = PageDiff(from: bd.vertexBVH.leafOf, to: ad.vertexBVH.leafOf)
            var update = SculptUpdate()
            update.vertexPages = (vDiff.indices + nDiff.indices + cDiff.indices).filter { $0 < after.pageCount }.sorted().uniqued()
            update.facePages = gDiff.indices.filter { $0 < after.groups.pages.count }.sorted().uniqued()
            update.trianglePages = (fDiff.indices + tDiff.indices).filter { $0 < ad.facePageCount }.sorted().uniqued()
            update.topologyChanged = bd.topologyVersion != ad.topologyVersion
                || !fDiff.indices.isEmpty || !cDiff.indices.isEmpty
                || before.vertexSlotCount != after.vertexSlotCount || before.faceSlotCount != after.faceSlotCount
            update.moved = update.topologyChanged || !vDiff.indices.isEmpty
            if update.moved {
                var box = RayBounds()
                for p in update.vertexPages {
                    if p < bd.vertexPageCount { box.include(bd.vertexPageBox(p, vertices: before.vertices)) }
                    if p < ad.vertexPageCount { box.include(ad.vertexPageBox(p, vertices: after.vertices)) }
                }
                for p in update.trianglePages {
                    if p < bd.facePageCount { box.include(bd.facePageBox(p, vertices: before.vertices)) }
                    if p < ad.facePageCount { box.include(ad.facePageBox(p, vertices: after.vertices)) }
                }
                if box.low.x <= box.high.x { update.bounds = (box.low, box.high) }
            }
            self.update = update
            let dc = DynamicChange(
                identity: ad.identity, oldVersion: bd.topologyVersion, newVersion: ad.topologyVersion,
                oldLiveV: bd.liveVertexCount, newLiveV: ad.liveVertexCount,
                oldLiveF: bd.liveFaceCount, newLiveF: ad.liveFaceCount,
                oldEdge: bd.edgeLength, newEdge: ad.edgeLength,
                vertices: vDiff, base: bDiff, normals: nDiff, groups: gDiff, corners: cDiff,
                faces: fDiff, twins: tDiff, parts: pDiff, vLive: vlDiff, fLive: flDiff,
                faceNodes: fnDiff, vertexNodes: vnDiff, faceLeaves: flfDiff, vertexLeaves: vlfDiff,
                oldFaceRoot: bd.faceBVH.root, newFaceRoot: ad.faceBVH.root,
                oldVertexRoot: bd.vertexBVH.root, newVertexRoot: ad.vertexBVH.root
            )
            self.memoryFootprint = dc.byteCount
            self.payload = .dynamic(dc)
            after.digests.markDynamic(vertices: vDiff.indices, faces: fDiff.indices, groups: gDiff.indices)
            if !bDiff.indices.isEmpty { after.digests.base = nil }
            return
        }
        if before.dynamic == nil, after.dynamic == nil, before.topology === after.topology {
            let topology = after.topology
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
            self.memoryFootprint = 64 + update.vertexPages.count * Sculpt.pageSize * 32 + update.facePages.count * Sculpt.pageSize * 4
            self.payload = .plain(topology: topology, old: side(before), new: side(after))
            after.digests.mark(vertices: positions, groups: update.facePages)
            return
        }
        var bCopy = before
        let bKey = bCopy.contentKey(), aKey = after.contentKey()
        var update = SculptUpdate()
        if bKey != aKey || before.isDynamicTopology != after.isDynamicTopology {
            update.vertexPages = Array(0..<after.pageCount)
            update.facePages = Array(0..<after.groups.pages.count)
            update.trianglePages = after.dynamic.map { Array(0..<$0.facePageCount) } ?? []
            update.topologyChanged = true
            update.moved = true
            var box = RayBounds(low: before.bounds.low, high: before.bounds.high)
            box.include(RayBounds(low: after.bounds.low, high: after.bounds.high))
            if box.low.x <= box.high.x { update.bounds = (box.low, box.high) }
        }
        self.update = update
        self.memoryFootprint = 256 + (before.vertexCount + after.vertexCount) * 64 + (before.faceCount + after.faceCount) * 28
        self.payload = .swap(before: before, after: after, beforeKey: bKey, afterKey: aKey)
    }

    fileprivate func install(_ sculpt: inout Sculpt, backwards: Bool) throws {
        func mismatch() -> ModelingError {
            ModelingError("The sculpt has changed since this edit, so it cannot be \(backwards ? "undone" : "redone") on its own")
        }
        switch payload {
        case .empty:
            return
        case .plain(let topology, let old, let new):
            let from = backwards ? new : old, to = backwards ? old : new
            guard sculpt.dynamic == nil, sculpt.topology === topology,
                  zip(update.vertexPages, from.vertices).allSatisfy({ sculpt.vertices.pages[$0] === $1 }),
                  zip(update.facePages, from.groups).allSatisfy({ sculpt.groups.pages[$0] === $1 }) else {
                throw mismatch()
            }
            for (i, p) in update.vertexPages.enumerated() {
                sculpt.vertices.replace(p, with: to.vertices[i])
                sculpt.normals.replace(p, with: to.normals[i])
            }
            for (i, p) in update.facePages.enumerated() { sculpt.groups.replace(p, with: to.groups[i]) }
            if update.moved { sculpt.refit(sculpt.topology.reach(of: update.vertexPages)) }
            sculpt.digests.mark(vertices: update.vertexPages, groups: update.facePages)
        case .dynamic(let dc):
            guard var d = sculpt.dynamic, d.identity === dc.identity,
                  d.topologyVersion == (backwards ? dc.newVersion : dc.oldVersion),
                  dc.vertices.matches(sculpt.vertices, backwards: backwards),
                  dc.groups.matches(sculpt.groups, backwards: backwards),
                  dc.faces.matches(d.faces, backwards: backwards),
                  dc.twins.matches(d.twins, backwards: backwards),
                  dc.corners.matches(d.vertexCorner, backwards: backwards) else {
                throw mismatch()
            }
            dc.vertices.apply(to: &sculpt.vertices, backwards: backwards, padding: .zero)
            dc.base.apply(to: &sculpt.base, backwards: backwards, padding: .zero)
            dc.normals.apply(to: &sculpt.normals, backwards: backwards, padding: V3(0, 1, 0))
            dc.groups.apply(to: &sculpt.groups, backwards: backwards, padding: 0)
            dc.corners.apply(to: &d.vertexCorner, backwards: backwards, padding: -1)
            dc.faces.apply(to: &d.faces, backwards: backwards, padding: .dead)
            dc.twins.apply(to: &d.twins, backwards: backwards, padding: .dead)
            dc.parts.apply(to: &d.parts, backwards: backwards, padding: 0)
            dc.vLive.apply(to: &d.vertexLive, backwards: backwards, padding: 0)
            dc.fLive.apply(to: &d.triangleLive, backwards: backwards, padding: 0)
            dc.faceNodes.apply(to: &d.faceBVH.nodes, backwards: backwards, padding: .empty)
            dc.vertexNodes.apply(to: &d.vertexBVH.nodes, backwards: backwards, padding: .empty)
            dc.faceLeaves.apply(to: &d.faceBVH.leafOf, backwards: backwards, padding: -1)
            dc.vertexLeaves.apply(to: &d.vertexBVH.leafOf, backwards: backwards, padding: -1)
            d.faceBVH.root = backwards ? dc.oldFaceRoot : dc.newFaceRoot
            d.vertexBVH.root = backwards ? dc.oldVertexRoot : dc.newVertexRoot
            d.topologyVersion = backwards ? dc.oldVersion : dc.newVersion
            d.liveVertexCount = backwards ? dc.oldLiveV : dc.newLiveV
            d.liveFaceCount = backwards ? dc.oldLiveF : dc.newLiveF
            d.edgeLength = backwards ? dc.oldEdge : dc.newEdge
            sculpt.dynamic = d
            sculpt.digests.markDynamic(vertices: dc.vertices.indices, faces: dc.faces.indices, groups: dc.groups.indices)
            if !dc.base.indices.isEmpty { sculpt.digests.base = nil }
        case .swap(let before, let after, let beforeKey, let afterKey):
            guard sculpt.contentKey() == (backwards ? afterKey : beforeKey) else { throw mismatch() }
            sculpt = backwards ? before : after
        }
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
    private var faces: [StackDigest?] = []
    var base: StackDigest?
    var parts: StackDigest?
    var fileKey: String?

    mutating func mark(vertices v: [Int], groups g: [Int]) {
        if !vertices.isEmpty { for p in v where p < vertices.count { vertices[p] = nil } }
        if !groups.isEmpty { for p in g where p < groups.count { groups[p] = nil } }
        if !v.isEmpty || !g.isEmpty { fileKey = nil }
    }

    mutating func markDynamic(vertices v: [Int], faces f: [Int], groups g: [Int]) {
        if !vertices.isEmpty { for p in v where p < vertices.count { vertices[p] = nil } }
        if !faces.isEmpty { for p in f where p < faces.count { faces[p] = nil } }
        if !groups.isEmpty { for p in g where p < groups.count { groups[p] = nil } }
        if !f.isEmpty { parts = nil }
        if !v.isEmpty || !f.isEmpty || !g.isEmpty { fileKey = nil }
    }

    private static func fill<T>(_ list: inout [StackDigest?], _ pages: SculptPages<T>) -> StackDigest {
        if list.count != pages.pages.count {
            if list.count > pages.pages.count { list.removeLast(list.count - pages.pages.count) }
            else { list.append(contentsOf: repeatElement(nil, count: pages.pages.count - list.count)) }
        }
        let stale = list.indices.filter { list[$0] == nil }
        if !stale.isEmpty {
            let fresh = formParallelMap(stale.count, threads: stale.count > 64 ? ProcessInfo.processInfo.activeProcessorCount : 1) {
                SculptDigest.words(pages.bytes(stale[$0]))
            }
            for (i, p) in stale.enumerated() { list[p] = fresh[i] }
        }
        var digest = StackDigest()
        digest.mix(pages.count)
        for value in list { digest.mix(value!) }
        return digest
    }

    private static func fillPlain<T>(_ list: inout [StackDigest?], _ pages: SculptPages<T>) -> StackDigest {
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
        if let d = s.dynamic {
            var digest = StackDigest()
            digest.mix(UInt64(0x4459_4E54_4F50_4F31))
            digest.mix(d.liveVertexCount)
            digest.mix(d.liveFaceCount)
            digest.mix(Self.fill(&vertices, s.vertices))
            digest.mix(Self.fill(&faces, d.faces))
            digest.mix(Self.fill(&groups, s.groups))
            if parts == nil {
                var none: [StackDigest?] = []
                parts = Self.fill(&none, d.parts)
            }
            digest.mix(parts!)
            if base == nil {
                var none: [StackDigest?] = []
                base = Self.fill(&none, s.base)
            }
            digest.mix(base!)
            return digest
        }
        var digest = s.topology.digest
        digest.mix(Self.fillPlain(&vertices, s.vertices))
        digest.mix(Self.fillPlain(&groups, s.groups))
        if base == nil {
            var none: [StackDigest?] = []
            base = Self.fillPlain(&none, s.base)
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
