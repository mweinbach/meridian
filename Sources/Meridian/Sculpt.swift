import Foundation

/// A dense surface for sculpting: triangles and quads with a position and a
/// mask per vertex and a group number per face. Copies share storage until
/// one of them changes, and then only the pages that differ are separate, so
/// keeping the state before every stroke is cheap.
///
/// Vertices and faces are numbered so that nearby ones are near in memory.
/// The order is fixed when the surface is built and is the order of
/// `polyMesh()`; `build` reports where each vertex came from.
public struct Sculpt: Sendable {
    public static let maximumVertices = 16_777_216
    /// Vertices per page. `SculptUpdate` reports changes in these.
    public static let pageSize = SculptPages<V4>.size

    let topology: SculptTopology
    /// Present while dynamic topology mode is active; then `topology` is `SculptTopology.empty`.
    var dynamic: SculptDynamic?
    /// Position, and the mask in `w`: 0 moves freely, 1 is held.
    var vertices: SculptPages<V4>
    /// Smooth unit normals, always current.
    var normals: SculptPages<V3>
    /// Group number of each face.
    var groups: SculptPages<Int32>
    /// Binary tree over pages in heap order: node `i` covers `2i` and `2i + 1`, page `p` is leaf `leafBase + p`.
    var boxes: SculptPages<RayBounds>
    let leafBase: Int
    /// The saved form that the `restore` brush returns to.
    var base: SculptPages<V4>
    var digests = SculptDigests()

    public var isDynamicTopology: Bool { dynamic != nil }
    public var vertexCount: Int { dynamic?.liveVertexCount ?? topology.vertexCount }
    public var faceCount: Int { dynamic?.liveFaceCount ?? topology.faceCount }
    /// Total vertex slot count (equals `vertexCount` when dynamic topology is off or compact).
    public var vertexSlotCount: Int { vertices.count }
    /// Total face slot count (equals `faceCount` when dynamic topology is off or compact).
    public var faceSlotCount: Int { dynamic?.faceSlotCount ?? topology.faceCount }
    public var pageCount: Int { vertices.pages.count }
    public var triangleCount: Int { dynamic?.liveFaceCount ?? topology.triangleCount }
    public var hasUVs: Bool { dynamic == nil && topology.uvs.count > 0 }
    public func isVertexAlive(_ v: Int) -> Bool { dynamic.map { $0.isVertexAlive(v) } ?? (v >= 0 && v < topology.vertexCount) }
    public func isFaceAlive(_ f: Int) -> Bool { dynamic.map { $0.isFaceAlive(f) } ?? (f >= 0 && f < topology.faceCount) }

    /// True when both sculpts belong to the same vertex/face slot storage (either the same static topology
    /// or the same dynamic-topology lineage, so `SculptChange` and `SculptUpdate` can diff page by page).
    public func sharesDynamicLineage(with other: Sculpt) -> Bool {
        if let a = dynamic, let b = other.dynamic { return a.identity === b.identity }
        return dynamic == nil && other.dynamic == nil && topology === other.topology
    }

    /// True when both sculpts have identical connectivity and vertex/face slot assignments (only positions/masks/groups may differ).
    func sharesTopology(with other: Sculpt) -> Bool {
        if let a = dynamic, let b = other.dynamic {
            return a.identity === b.identity && a.topologyVersion == b.topologyVersion
        }
        return dynamic == nil && other.dynamic == nil && topology === other.topology
    }

    init(topology: SculptTopology, vertices: SculptPages<V4>, groups: SculptPages<Int32>, base: SculptPages<V4>? = nil) {
        self.topology = topology
        self.dynamic = nil
        self.vertices = vertices
        self.groups = groups
        self.base = base ?? vertices
        normals = SculptPages(count: vertices.count, repeating: V3.zero)
        var leaves = 1
        while leaves < topology.pageCount { leaves *= 2 }
        leafBase = leaves
        boxes = SculptPages(count: 2 * leaves, repeating: RayBounds())
        let pages = Array(0..<topology.pageCount)
        updateNormals(pages)
        refit(pages)
    }

    init(dynamic: SculptDynamic, vertices: SculptPages<V4>, groups: SculptPages<Int32>, base: SculptPages<V4>? = nil) {
        self.topology = .empty
        self.dynamic = dynamic
        self.vertices = vertices
        self.groups = groups
        self.base = base ?? vertices
        self.normals = SculptPages(count: vertices.count, repeating: V3(0, 1, 0))
        self.leafBase = 1
        self.boxes = SculptPages(count: 0, repeating: RayBounds())
        updateNormals(Array(0..<vertices.pages.count))
    }

    // MARK: Reading

    public func position(_ v: Int) -> V3 { isVertexAlive(v) ? vertices[v].xyz : .zero }
    public func mask(_ v: Int) -> Float { isVertexAlive(v) ? vertices[v].w : 0 }
    public func normal(_ v: Int) -> V3 { isVertexAlive(v) ? normals[v] : V3(0, 1, 0) }
    public func group(_ f: Int) -> Int32 { isFaceAlive(f) ? groups[f] : 0 }
    public func part(_ f: Int) -> Int {
        if let d = dynamic { return d.isFaceAlive(f) && d.parts.count > 0 ? Int(d.parts[f]) : 0 }
        return topology.parts.count > 0 ? Int(topology.parts[f]) : 0
    }
    public var positions: [V3] {
        guard let d = dynamic, !d.isCompact else { return vertices.elements().map(\.xyz) }
        var out: [V3] = []
        out.reserveCapacity(d.liveVertexCount)
        for v in 0..<d.vertexSlotCount where d.vertexCorner[v] >= 0 { out.append(vertices[v].xyz) }
        return out
    }
    public var masks: [Float] {
        guard let d = dynamic, !d.isCompact else { return vertices.elements().map(\.w) }
        var out: [Float] = []
        out.reserveCapacity(d.liveVertexCount)
        for v in 0..<d.vertexSlotCount where d.vertexCorner[v] >= 0 { out.append(vertices[v].w) }
        return out
    }
    public var faceGroups: [Int32] {
        guard let d = dynamic, !d.isCompact else { return groups.elements() }
        var out: [Int32] = []
        out.reserveCapacity(d.liveFaceCount)
        for f in 0..<d.faceSlotCount where d.faces[f].x >= 0 { out.append(groups[f]) }
        return out
    }
    /// Corners of a face, counterclockwise from outside: three or four vertices (empty for a dead dynamic slot).
    public func corners(_ f: Int) -> [Int] {
        if let d = dynamic {
            guard d.isFaceAlive(f) else { return [] }
            let t = d.faces[f]
            return [Int(t.x), Int(t.y), Int(t.z)]
        }
        let c = topology.faces[f]
        return c.w < 0 ? [Int(c.x), Int(c.y), Int(c.z)] : [Int(c.x), Int(c.y), Int(c.z), Int(c.w)]
    }
    /// Vertices joined to `v` by an edge, counterclockwise.
    public func neighbors(_ v: Int) -> [Int] {
        if let d = dynamic { return d.neighbors(v) }
        return topology.neighbors(v).map { Int(topology.ring[$0]) }
    }
    /// Faces around `v`, counterclockwise.
    public func faces(around v: Int) -> [Int] {
        if let d = dynamic { return d.facesAround(v) }
        return topology.neighbors(v).compactMap { topology.spokes[$0] < 0 ? nil : Int(topology.spokes[$0]) }
    }
    public func isBorder(_ v: Int) -> Bool {
        if let d = dynamic { return d.isBorder(v) }
        return topology.isBorder(v)
    }

    public var bounds: (low: V3, high: V3) {
        if let d = dynamic { return d.faceBVH.rootBounds }
        return (boxes[1].low, boxes[1].high)
    }

    /// Signed volume of the closed shells; open ones add their cone to the origin.
    public var volume: Double {
        if let d = dynamic {
            let faces = d.faces, verts = vertices
            return formParallelMap(d.facePageCount, threads: ProcessInfo.processInfo.activeProcessorCount) { p in
                var sum = 0.0
                for f in faces.range(p) {
                    let t = faces[f]
                    guard t.x >= 0 else { continue }
                    let a = D3(verts[Int(t.x)].xyz), b = D3(verts[Int(t.y)].xyz), c = D3(verts[Int(t.z)].xyz)
                    sum += a.x * (b.y * c.z - b.z * c.y) + a.y * (b.z * c.x - b.x * c.z) + a.z * (b.x * c.y - b.y * c.x)
                }
                return sum / 6
            }.reduce(0, +)
        }
        let view = view
        return formParallelMap(pageCount, threads: ProcessInfo.processInfo.activeProcessorCount) { p in
            var sum = 0.0
            for f in view.facesOwned(p) {
                view.triangles(f) { a, b, c in
                    let a = D3(view.position(a)), b = D3(view.position(b)), c = D3(view.position(c))
                    sum += a.x * (b.y * c.z - b.z * c.y) + a.y * (b.z * c.x - b.x * c.z) + a.z * (b.x * c.y - b.y * c.x)
                }
            }
            return sum / 6
        }.reduce(0, +)
    }

    /// Map live-only index to slot index when dynamic topology has dead slots.
    func liveVertexMap() -> [Int32] {
        var map = [Int32](repeating: -1, count: vertexSlotCount)
        var cursor: Int32 = 0
        for v in 0..<vertexSlotCount where isVertexAlive(v) { map[v] = cursor; cursor += 1 }
        return map
    }

    func liveFaceMap() -> [Int32] {
        var map = [Int32](repeating: -1, count: faceSlotCount)
        var cursor: Int32 = 0
        for f in 0..<faceSlotCount where isFaceAlive(f) { map[f] = cursor; cursor += 1 }
        return map
    }

    // MARK: Plain edits

    /// Replace every position. The topology, masks and groups stay.
    @discardableResult
    public mutating func move(to positions: [V3]) throws -> SculptChange {
        guard positions.count == vertexCount, positions.allSatisfy(PolyBuilder.valid) else {
            throw ModelingError("Expected \(vertexCount) finite positions within ±1000000 meters")
        }
        if let d = dynamic, !d.isCompact {
            let map = liveVertexMap()
            return rewrite { v, old in let i = Int(map[v]); return i >= 0 ? V4(positions[i], old.w) : old }
        }
        return rewrite { v, old in V4(positions[v], old.w) }
    }

    /// Replace every mask value, clamped to 0...1.
    @discardableResult
    public mutating func setMasks(_ masks: [Float]) throws -> SculptChange {
        guard masks.count == vertexCount, masks.allSatisfy(\.isFinite) else { throw ModelingError("Expected \(vertexCount) finite mask values") }
        if let d = dynamic, !d.isCompact {
            let map = liveVertexMap()
            return rewrite { v, old in let i = Int(map[v]); return i >= 0 ? V4(old.xyz, saturate(masks[i])) : old }
        }
        return rewrite { v, old in V4(old.xyz, saturate(masks[v])) }
    }

    /// Replace every face group.
    @discardableResult
    public mutating func setGroups(_ groups: [Int32]) throws -> SculptChange {
        guard groups.count == faceCount else { throw ModelingError("Expected \(faceCount) face groups") }
        if let d = dynamic, !d.isCompact {
            let map = liveFaceMap()
            return regroup { f, old in let i = Int(map[f]); return i >= 0 ? groups[i] : old }
        }
        return regroup { f, _ in groups[f] }
    }

    /// Make the present form the one the `restore` brush returns to.
    public mutating func keepForm() {
        base = vertices
        digests.base = nil
    }

    // MARK: Whole-surface updates

    /// Compute every vertex anew from the present surface. Pages whose values
    /// come out the same stay shared with earlier states.
    mutating func rewrite(_ value: @Sendable (Int, V4) -> V4) -> SculptChange {
        let before = self
        let old = vertices
        let dyn = dynamic.map(SculptDynamicView.init)
        let changed = formParallelMap(pageCount, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { p -> SculptPages<V4>.Page? in
            let page = SculptPages<V4>.Page(copying: old.pages[p])
            var same = true
            for v in old.range(p) {
                if let dyn, !dyn.isAlive(v) { continue }
                let next = value(v, page.base[v & 255])
                if next != page.base[v & 255] { same = false }
                page.base[v & 255] = next
            }
            return same ? nil : page
        }
        var moved: [Int] = []
        for (p, page) in changed.enumerated() {
            guard let page else { continue }
            let source = old.table[p]
            if old.range(p).contains(where: { source[$0 & 255].xyz != page.base[$0 & 255].xyz }) { moved.append(p) }
            vertices.replace(p, with: page)
        }
        if !moved.isEmpty {
            let pages = reachPages(of: moved)
            updateNormals(pages)
            refit(pages)
        }
        return SculptChange(from: before, to: &self)
    }

    mutating func regroup(_ value: @Sendable (Int, Int32) -> Int32) -> SculptChange {
        let before = self, old = groups
        let dyn = dynamic.map(SculptDynamicView.init)
        let changed = formParallelMap(old.pages.count, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { p -> SculptPages<Int32>.Page? in
            let page = SculptPages<Int32>.Page(copying: old.pages[p])
            var same = true
            for f in old.range(p) {
                if let dyn, dyn.tri(f).x < 0 { continue }
                let next = value(f, page.base[f & 255])
                if next != page.base[f & 255] { same = false }
                page.base[f & 255] = next
            }
            return same ? nil : page
        }
        for (p, page) in changed.enumerated() { if let page { groups.replace(p, with: page) } }
        return SculptChange(from: before, to: &self)
    }

    /// `pages`, and every vertex page sharing a face or edge with them; ascending.
    func reachPages(of pages: [Int]) -> [Int] {
        guard let d = dynamic else { return topology.reach(of: pages) }
        let count = d.vertexPageCount
        guard count > 0 else { return [] }
        var seen = [UInt8](repeating: 0, count: count)
        var out: [Int] = []
        seen.withUnsafeMutableBufferPointer { buf in
            let pBase = buf.baseAddress!
            let cTable = d.vertexCorner.table, fTable = d.faces.table, twTable = d.twins.table
            for p in pages {
                if pBase[p] == 0 { pBase[p] = 1; out.append(p) }
            }
            for p in pages {
                let r = d.vertexCorner.range(p)
                let cs = cTable[p]
                for i in 0..<r.count {
                    let start = cs[i]
                    guard start >= 0 else { continue }
                    var h = start
                    while true {
                        let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                        let t = fTable[f >> 8][f & 255]
                        let up = Int(t[k == 2 ? 0 : k + 1]) >> 8
                        if pBase[up] == 0 { pBase[up] = 1; out.append(up) }
                        let prevK = k == 0 ? 2 : k - 1
                        let n = twTable[f >> 8][f & 255][prevK]
                        if n < 0 {
                            let lp = Int(t[prevK]) >> 8
                            if pBase[lp] == 0 { pBase[lp] = 1; out.append(lp) }
                            break
                        }
                        if n == start { break }
                        h = n
                    }
                }
            }
        }
        out.sort()
        return out
    }

    /// Recompute the normals of whole pages.
    mutating func updateNormals(_ pages: [Int]) {
        guard !pages.isEmpty else { return }
        normals.own(pages)
        let view = view, table = normals.table
        nonisolated(unsafe) let out = table
        sculptParallel(pages.count, grain: 4) { i in
            let p = pages[i]
            for v in view.range(p) where view.isAlive(v) { out[p][v & 255] = view.smoothNormal(v) }
        }
    }

    /// Bring the boxes of whole pages, and of every node above them, up to date.
    mutating func refit(_ pages: [Int]) {
        guard !pages.isEmpty else { return }
        if var d = dynamic {
            dynamic = nil
            let verts = vertices
            let facePages = d.incidentFacePages(of: pages)
            let (vBoxes, fBoxes): ([RayBounds], [RayBounds]) = {
                let snap = d
                let vb = pages.count > 32
                    ? formParallelMap(pages.count, threads: sculptWorkers(pages.count)) { snap.vertexPageBox(pages[$0], vertices: verts) }
                    : pages.map { snap.vertexPageBox($0, vertices: verts) }
                let fb = facePages.count > 32
                    ? formParallelMap(facePages.count, threads: sculptWorkers(facePages.count)) { snap.facePageBox(facePages[$0], vertices: verts) }
                    : facePages.map { snap.facePageBox($0, vertices: verts) }
                return (vb, fb)
            }()
            for i in pages.indices { d.vertexBVH.set(page: pages[i], box: vBoxes[i]) }
            for i in facePages.indices { d.faceBVH.set(page: facePages[i], box: fBoxes[i]) }
            dynamic = d
            return
        }
        boxes.own(pages.map { (leafBase + $0) >> SculptPages<RayBounds>.shift }.uniqued())
        let view = view, leaf = leafBase
        nonisolated(unsafe) let out = boxes.table
        sculptParallel(pages.count, grain: 16) { i in
            let node = leaf + pages[i]
            out[node >> 8][node & 255] = view.box(pages[i])
        }
        var nodes = pages.map { (leaf + $0) >> 1 }.uniqued()
        while let first = nodes.first, first > 0 {
            for node in nodes {
                var box = boxes[2 * node]
                box.include(boxes[2 * node + 1])
                boxes[node] = box
            }
            nodes = nodes.map { $0 >> 1 }.uniqued()
        }
    }

    var view: SculptView { SculptView(self) }
}

extension Array where Element == Int {
    /// Drops repeats from an ascending list.
    func uniqued() -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(count)
        for x in self where x != result.last { result.append(x) }
        return result
    }
}

extension SculptTopology {
    /// `pages`, and every page whose normals or boxes read their vertices; ascending.
    func reach(of pages: [Int]) -> [Int] {
        var list = pages
        for p in pages { for i in Int(adjacentStart[p])..<Int(adjacentStart[p + 1]) { list.append(Int(adjacent[i])) } }
        return list.sorted().uniqued()
    }
}

/// Raw addresses of a sculpt's arrays, read by the inner loops of one
/// operation. Valid while the sculpt it came from keeps its pages.
struct SculptView: @unchecked Sendable {
    let vertices: SculptPages<V4>
    let normals: SculptPages<V3>
    let topology: SculptTopology
    let dynamic: SculptDynamicView?
    private let v: UnsafeMutablePointer<UnsafeMutablePointer<V4>>
    private let n: UnsafeMutablePointer<UnsafeMutablePointer<V3>>
    private let tables: SculptTables
    let faces: UnsafeMutablePointer<SIMD4<Int32>>
    let ringStart, ring, spokes, pageFaces: UnsafeMutablePointer<Int32>
    let positionSnap, areaSnap: Double
    let count: Int

    init(_ s: Sculpt) {
        vertices = s.vertices
        normals = s.normals
        topology = s.topology
        dynamic = s.dynamic.map(SculptDynamicView.init)
        tables = SculptTables(s.vertices.table, s.normals.table)
        (v, n) = (tables.vertices, tables.normals)
        faces = s.topology.faces.base
        ringStart = s.topology.ringStart.base
        ring = s.topology.ring.base
        spokes = s.topology.spokes.base
        pageFaces = s.topology.pageFaces.base
        if let d = s.dynamic {
            (positionSnap, areaSnap) = (d.positionSnap, d.areaSnap)
            count = d.vertexSlotCount
        } else {
            (positionSnap, areaSnap) = (s.topology.positionSnap, s.topology.areaSnap)
            count = s.topology.vertexCount
        }
    }

    @inline(__always) func vertex(_ i: Int) -> V4 { v[i >> 8][i & 255] }
    @inline(__always) func position(_ i: Int) -> V3 { v[i >> 8][i & 255].xyz }
    @inline(__always) func normal(_ i: Int) -> V3 { n[i >> 8][i & 255] }
    @inline(__always) func isAlive(_ i: Int) -> Bool { dynamic.map { $0.isAlive(i) } ?? true }
    @inline(__always) func range(_ p: Int) -> Range<Int> { (p << 8)..<min(count, (p + 1) << 8) }
    @inline(__always) func facesOwned(_ p: Int) -> Range<Int> { Int(pageFaces[p])..<Int(pageFaces[p + 1]) }
    @inline(__always) func rings(_ i: Int) -> Range<Int> { Int(ringStart[i])..<Int(ringStart[i + 1]) }
    @inline(__always) func isBorder(_ i: Int) -> Bool {
        if let dynamic { return dynamic.isBorder(i) }
        return spokes[Int(ringStart[i + 1]) - 1] < 0
    }
    @inline(__always) func isBorderCorner(_ i: Int) -> Bool {
        guard isBorder(i) else { return false }
        if let dynamic {
            let start = dynamic.corner(i)
            guard start >= 0 else { return true }
            let f = Int(UInt32(bitPattern: start) / 3), k = Int(UInt32(bitPattern: start) % 3)
            return dynamic.twins[f >> 8][f & 255][k == 0 ? 2 : k - 1] < 0
        }
        return rings(i).count == 2
    }

    /// Visit outgoing `(neighbor, face)` pairs counterclockwise; border's final entry has `face == -1`.
    @inline(__always) func forEachNeighbor(_ i: Int, _ body: (Int32, Int32) -> Void) {
        if let dynamic {
            dynamic.forEachNeighbor(i, body)
            return
        }
        for k in rings(i) { body(ring[k], spokes[k]) }
    }

    @inline(__always) func triangles(_ f: Int, _ body: (Int, Int, Int) -> Void) {
        let c = faces[f]
        body(Int(c.x), Int(c.y), Int(c.z))
        if c.w >= 0 { body(Int(c.x), Int(c.z), Int(c.w)) }
    }

    /// Corner areas of the fan, summed without depending on where it starts.
    @inline(__always) func smoothNormal(_ i: Int) -> V3 {
        if let dynamic {
            let start = dynamic.corner(i)
            guard start >= 0 else { return n[i >> 8][i & 255] }
            let p = position(i)
            var sum = SculptSum(snap: areaSnap), h = start
            while true {
                let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                let t = dynamic.tri(f)
                let a = position(Int(t[k == 2 ? 0 : k + 1])) - p
                let b = position(Int(t[k == 0 ? 2 : k - 1])) - p
                sum.add(cross(a, b))
                let nxt = dynamic.twins[f >> 8][f & 255][k == 0 ? 2 : k - 1]
                if nxt < 0 || nxt == start { break }
                h = nxt
            }
            let total = sum.total, size = (total * total).sum()
            guard size > 0 else { return n[i >> 8][i & 255] }
            return V3(total / size.squareRoot())
        }
        let p = position(i), r = rings(i), open = spokes[r.upperBound - 1] < 0
        var sum = SculptSum(snap: areaSnap)
        var a = position(Int(ring[open ? r.lowerBound : r.upperBound - 1])) - p
        if !open, r.count == 2 {
            // Two faces that share both edges at this vertex: its neighbors alone span no area,
            // so each quad adds the corner across from it.
            for k in r {
                let c = faces[Int(spokes[k])], b = position(Int(ring[k == r.lowerBound ? k + 1 : r.lowerBound])) - p
                let a = position(Int(ring[k])) - p
                guard c.w >= 0 else { sum.add(cross(a, b)); continue }
                let at = c.x == Int32(i) ? 0 : c.y == Int32(i) ? 1 : c.z == Int32(i) ? 2 : 3
                let far = position(Int(c[(at + 2) & 3])) - p
                sum.add(cross(a, far))
                sum.add(cross(far, b))
            }
            let total = sum.total, size = (total * total).sum()
            guard size > 0 else { return n[i >> 8][i & 255] }
            return V3(total / size.squareRoot())
        }
        for k in (open ? r.lowerBound + 1 : r.lowerBound)..<r.upperBound {
            let b = position(Int(ring[k])) - p
            sum.add(cross(a, b))
            a = b
        }
        let total = sum.total, size = (total * total).sum()
        // Keep the old direction where the surface has folded to nothing.
        guard size > 0 else { return n[i >> 8][i & 255] }
        return V3(total / size.squareRoot())
    }

    /// Mean of the neighbors. A border vertex averages its two border
    /// neighbors only, so smoothing never pulls an opening inward, and a
    /// corner of a border, which has no others, answers with itself.
    @inline(__always) func average(_ i: Int) -> V3 {
        if let dynamic {
            let start = dynamic.corner(i)
            guard start >= 0 else { return position(i) }
            var sum = SculptSum(snap: positionSnap)
            if dynamic.twin(start) < 0 {
                let firstN = dynamic.tri(Int(UInt32(bitPattern: start) / 3))[(Int(UInt32(bitPattern: start) % 3) + 1) % 3]
                var h = start, faces = 0, lastN: Int32 = firstN
                while true {
                    faces += 1
                    let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                    let prevK = k == 0 ? 2 : k - 1
                    let nxt = dynamic.twins[f >> 8][f & 255][prevK]
                    if nxt < 0 { lastN = dynamic.tri(f)[prevK]; break }
                    if nxt == start { break }
                    h = nxt
                }
                if faces == 1 { return position(i) }
                sum.add(position(Int(firstN)))
                sum.add(position(Int(lastN)))
                return V3(sum.total * 0.5)
            }
            var h = start, count = 0
            while true {
                let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                sum.add(position(Int(dynamic.tri(f)[k == 2 ? 0 : k + 1])))
                count += 1
                let nxt = dynamic.twins[f >> 8][f & 255][k == 0 ? 2 : k - 1]
                if nxt < 0 || nxt == start { break }
                h = nxt
            }
            return count > 0 ? V3(sum.total / Double(count)) : position(i)
        }
        let r = rings(i)
        var sum = SculptSum(snap: positionSnap)
        if spokes[r.upperBound - 1] < 0 {
            if r.count == 2 { return position(i) }
            sum.add(position(Int(ring[r.lowerBound])))
            sum.add(position(Int(ring[r.upperBound - 1])))
            return V3(sum.total * 0.5)
        }
        for k in r { sum.add(position(Int(ring[k]))) }
        return V3(sum.total / Double(r.count))
    }

    /// Everything page `p` holds: its vertices and every corner of its faces.
    func box(_ p: Int) -> RayBounds {
        var box = RayBounds()
        for i in range(p) { box.include(position(i)) }
        for k in Int(topology.foreignStart[p])..<Int(topology.foreignStart[p + 1]) { box.include(position(Int(topology.foreign[k]))) }
        return box
    }
}

/// Copies of the page tables at a fixed address for the life of a view.
private final class SculptTables: @unchecked Sendable {
    let vertices: UnsafeMutablePointer<UnsafeMutablePointer<V4>>
    let normals: UnsafeMutablePointer<UnsafeMutablePointer<V3>>

    init(_ v: [UnsafeMutablePointer<V4>], _ n: [UnsafeMutablePointer<V3>]) {
        vertices = .allocate(capacity: max(1, v.count))
        normals = .allocate(capacity: max(1, n.count))
        for (i, p) in v.enumerated() { (vertices + i).initialize(to: p) }
        for (i, p) in n.enumerated() { (normals + i).initialize(to: p) }
    }

    deinit {
        vertices.deallocate()
        normals.deallocate()
    }
}
