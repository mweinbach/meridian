import Foundation

/// How a stroke refines and coarsens a sculpt's triangles under the brush.
public struct SculptDetail: Codable, Sendable, Equatable {
    /// How the target edge length is chosen for each dab.
    public enum Sizing: String, Codable, CaseIterable, Sendable {
        /// `size` in metres.
        case constant
        /// `size` as a share of the brush radius (0.01...2).
        case relative
        /// `sizes` gives the target edge length in metres for each dab; `size` is the fallback.
        case perDab
    }

    /// Which edges dynamic topology edits.
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// Only split edges longer than the detail size (and flip to improve shape).
        case refine
        /// Only collapse edges shorter than `detail * collapseRatio` (and flip to improve shape).
        case coarsen
        /// Split long edges, collapse short ones, and flip to improve shape.
        case both
    }

    /// When dynamic topology runs relative to a dab's displacement.
    public enum Timing: String, Codable, CaseIterable, Sendable {
        case before
        case after
        case both
    }

    public var sizing: Sizing
    /// Target edge length: metres (0.000001...1000000) for `constant` and `perDab`,
    /// or share of the brush radius (0.01...2) for `relative`.
    public var size: Float
    /// For `perDab`, one target edge length in metres per dab (up to `BrushStroke.maximumDabs`).
    /// Recorded automatically when drawing through `SculptSession` so replay matches.
    public var sizes: [Float]?
    public var mode: Mode
    public var timing: Timing
    /// Edges shorter than `detail * collapseRatio` are collapsed, 0.1...0.49.
    /// Kept below 0.5 so splitting an edge never immediately triggers its collapse.
    public var collapseRatio: Float

    public init(sizing: Sizing = .constant, size: Float = 0.01, sizes: [Float]? = nil, mode: Mode = .both,
                timing: Timing = .both, collapseRatio: Float = 0.4) {
        self.sizing = sizing
        self.size = size
        self.sizes = sizes
        self.mode = mode
        self.timing = timing
        self.collapseRatio = collapseRatio
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case sizing, size, sizes, mode, timing, collapseRatio }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "detail")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let sizing = try StrictKeys.optionalChoice(Sizing.self, in: c, forKey: .sizing, as: "detail sizing") ?? .constant
        let defaultSize: Float = sizing == .relative ? 0.2 : 0.01
        self.init(sizing: sizing,
                  size: try c.decodeIfPresent(Float.self, forKey: .size) ?? defaultSize,
                  sizes: try c.decodeIfPresent([Float].self, forKey: .sizes),
                  mode: try StrictKeys.optionalChoice(Mode.self, in: c, forKey: .mode, as: "detail mode") ?? .both,
                  timing: try StrictKeys.optionalChoice(Timing.self, in: c, forKey: .timing, as: "detail timing") ?? .both,
                  collapseRatio: try c.decodeIfPresent(Float.self, forKey: .collapseRatio) ?? 0.4)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if sizing != .constant { try c.encode(sizing, forKey: .sizing) }
        try c.encode(size, forKey: .size)
        try c.encodeIfPresent(sizes, forKey: .sizes)
        if mode != .both { try c.encode(mode, forKey: .mode) }
        if timing != .both { try c.encode(timing, forKey: .timing) }
        if collapseRatio != 0.4 { try c.encode(collapseRatio, forKey: .collapseRatio) }
    }

    public func validate() throws {
        switch sizing {
        case .constant, .perDab:
            guard (1e-6...1e6).contains(size) else { throw ModelingError("detail size must be 0.000001...1000000 m") }
        case .relative:
            guard (0.01...2).contains(size) else { throw ModelingError("relative detail size must be 0.01...2 radii") }
        }
        if let sizes {
            guard sizing == .perDab else { throw ModelingError("detail sizes is only used with sizing perDab") }
            guard sizes.count <= BrushStroke.maximumDabs else {
                throw ModelingError("detail sizes takes at most \(BrushStroke.maximumDabs) entries")
            }
            guard sizes.allSatisfy({ (1e-6...1e6).contains($0) }) else {
                throw ModelingError("every detail size must be 0.000001...1000000 m")
            }
        }
        guard (0.1...0.49).contains(collapseRatio) else {
            throw ModelingError("detail collapseRatio must be 0.1...0.49")
        }
    }

    /// Target edge length in metres for a dab of `radius`.
    func target(radius: Float, override: Float? = nil) -> Float {
        switch sizing {
        case .constant: return size
        case .relative: return max(1e-6, radius * size)
        case .perDab: return override ?? size
        }
    }
}

/// Result of turning dynamic topology on for a sculpt.
public struct SculptDynamicEntry: Sendable {
    /// Undo record returning to the sculpt before dynamic topology was entered.
    public let change: SculptChange
    /// Number of quads split into triangles on entry.
    public let quadsSplit: Int
    /// True when the sculpt carried texture coordinates that were dropped on entry.
    public let uvsDropped: Bool
    /// True when the sculpt was already in dynamic topology mode and nothing changed.
    public let alreadyEnabled: Bool
}

/// Bring the whole surface (or the masked/unhidden part of it) to one detail size.
public struct SculptDetailFlood: Codable, Sendable, Equatable {
    /// Target edge length in metres, 0.000001...1000000.
    public var size: Float
    public var mode: SculptDetail.Mode
    /// Edges shorter than `size * collapseRatio` are collapsed, 0.1...0.49.
    public var collapseRatio: Float
    /// Refinement/coarsening rounds, 1...16.
    public var passes: Int
    /// Mirror or radial symmetry to preserve.
    public var symmetry: BrushSymmetry
    /// Change only triangles in these face groups. Nil works every group.
    public var groups: [Int32]?
    /// Keep open border edges and vertices fixed in place.
    public var holdBorders: Bool

    public init(size: Float, mode: SculptDetail.Mode = .both, collapseRatio: Float = 0.4, passes: Int = 4,
                symmetry: BrushSymmetry = .none, groups: [Int32]? = nil, holdBorders: Bool = false) {
        self.size = size
        self.mode = mode
        self.collapseRatio = collapseRatio
        self.passes = passes
        self.symmetry = symmetry
        self.groups = groups
        self.holdBorders = holdBorders
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case size, mode, collapseRatio, passes, symmetry, groups, holdBorders }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "detail flood")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(size: try c.decode(Float.self, forKey: .size),
                  mode: try StrictKeys.optionalChoice(SculptDetail.Mode.self, in: c, forKey: .mode, as: "detail flood mode") ?? .both,
                  collapseRatio: try c.decodeIfPresent(Float.self, forKey: .collapseRatio) ?? 0.4,
                  passes: try c.decodeIfPresent(Int.self, forKey: .passes) ?? 4,
                  symmetry: try c.decodeIfPresent(BrushSymmetry.self, forKey: .symmetry) ?? .none,
                  groups: try c.decodeIfPresent([Int32].self, forKey: .groups),
                  holdBorders: try c.decodeIfPresent(Bool.self, forKey: .holdBorders) ?? false)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(size, forKey: .size)
        if mode != .both { try c.encode(mode, forKey: .mode) }
        if collapseRatio != 0.4 { try c.encode(collapseRatio, forKey: .collapseRatio) }
        if passes != 4 { try c.encode(passes, forKey: .passes) }
        if symmetry != .none { try c.encode(symmetry, forKey: .symmetry) }
        try c.encodeIfPresent(groups, forKey: .groups)
        if holdBorders { try c.encode(true, forKey: .holdBorders) }
    }

    public func validate() throws {
        guard (1e-6...1e6).contains(size) else { throw ModelingError("detailFlood size must be 0.000001...1000000 m") }
        guard (0.1...0.49).contains(collapseRatio) else { throw ModelingError("detailFlood collapseRatio must be 0.1...0.49") }
        guard (1...16).contains(passes) else { throw ModelingError("detailFlood passes must be 1...16") }
        try symmetry.validate()
        guard groups.map({ !$0.isEmpty && $0.allSatisfy { (0...1_048_575).contains($0) } }) != false else {
            throw ModelingError("detailFlood groups must name at least one group, each 0...1048575")
        }
    }
}

// MARK: Packed storage & incremental BVH

/// Three Int32 indices packed to 12 bytes (avoiding SIMD3's 16-byte stride).
struct SculptTri: BitwiseCopyable, Sendable, Equatable {
    var x, y, z: Int32
    static let dead = SculptTri(-1, -1, -1)

    @inline(__always) init(_ x: Int32, _ y: Int32, _ z: Int32) {
        self.x = x
        self.y = y
        self.z = z
    }

    @inline(__always) subscript(k: Int) -> Int32 {
        get { k == 0 ? x : (k == 1 ? y : z) }
        set {
            if k == 0 { x = newValue }
            else if k == 1 { y = newValue }
            else { z = newValue }
        }
    }
}

/// One node of a paged dynamic AABB tree over `Sculpt.pageSize` pages.
/// For a leaf, `left == -1` and `right` holds the page index.
struct SculptBVHNode: BitwiseCopyable, Sendable {
    var low, high: V3
    var left, right, parent, height: Int32

    static let empty = SculptBVHNode(low: V3(repeating: .infinity), high: V3(repeating: -.infinity),
                                     left: -1, right: -1, parent: -1, height: -1)

    @inline(__always) var isLeaf: Bool { left < 0 }
    @inline(__always) var isEmpty: Bool { low.x > high.x }
    @inline(__always) var bounds: RayBounds {
        get { RayBounds(low: low, high: high) }
        set { low = newValue.low; high = newValue.high }
    }
}

/// Incremental AABB tree over page indices `0..<pageCount`, stored in `SculptPages`
/// so copying or undoing a local edit copies only the nodes it touched.
struct SculptDynamicBVH: Sendable {
    var nodes: SculptPages<SculptBVHNode>
    /// Maps page index `p` to its leaf node index in `nodes`, or -1 if absent.
    var leafOf: SculptPages<Int32>
    var root: Int32

    var isEmpty: Bool { root < 0 }
    var rootBounds: (low: V3, high: V3) {
        guard root >= 0 else { return (V3(repeating: .infinity), V3(repeating: -.infinity)) }
        let n = nodes[Int(root)]
        return (n.low, n.high)
    }

    init() {
        nodes = SculptPages(count: 0, repeating: .empty)
        leafOf = SculptPages(count: 0, repeating: -1)
        root = -1
    }

    /// Build a balanced tree over pages `0..<boxes.count` in input order (already spatially grouped).
    init(boxes: [RayBounds]) {
        guard !boxes.isEmpty else {
            nodes = SculptPages(count: 0, repeating: .empty)
            leafOf = SculptPages(count: 0, repeating: -1)
            root = -1
            return
        }
        let n = boxes.count
        var raw = [SculptBVHNode](repeating: .empty, count: max(1, 2 * n - 1))
        var leaves = [Int32](repeating: -1, count: n)
        var cursor = 0
        func build(_ lo: Int, _ hi: Int, parent: Int32) -> Int32 {
            let idx = Int32(cursor)
            cursor += 1
            if hi - lo == 1 {
                let b = boxes[lo]
                raw[Int(idx)] = SculptBVHNode(low: b.low, high: b.high, left: -1, right: Int32(lo), parent: parent, height: 0)
                leaves[lo] = idx
                return idx
            }
            let mid = (lo + hi) >> 1
            let l = build(lo, mid, parent: idx)
            let r = build(mid, hi, parent: idx)
            let lb = raw[Int(l)], rb = raw[Int(r)]
            var box = lb.bounds
            box.include(rb.bounds)
            raw[Int(idx)] = SculptBVHNode(low: box.low, high: box.high, left: l, right: r, parent: parent,
                                          height: max(lb.height, rb.height) + 1)
            return idx
        }
        let r = build(0, n, parent: -1)
        let builtNodes = raw, builtLeaves = leaves
        nodes = SculptPages(count: cursor, padding: .empty) { builtNodes[$0] }
        leafOf = SculptPages(count: n, padding: -1) { builtLeaves[$0] }
        root = r
    }

    @inline(__always) private mutating func alloc(_ node: SculptBVHNode) -> Int32 {
        let idx = nodes.count
        nodes.resize(to: idx + 1, repeating: .empty)
        nodes[idx] = node
        return Int32(idx)
    }

    /// Update the bounding box of an existing page, or insert it if new.
    mutating func set(page: Int, box: RayBounds) {
        if page < leafOf.count, leafOf[page] >= 0 {
            let leaf = Int(leafOf[page])
            let cur = nodes[leaf]
            guard cur.low != box.low || cur.high != box.high else { return }
            nodes[leaf].low = box.low
            nodes[leaf].high = box.high
            refitUp(from: cur.parent)
        } else {
            insert(page: page, box: box)
        }
    }

    /// Insert a new page leaf using minimum surface-area increase, then refit and balance upward.
    mutating func insert(page: Int, box: RayBounds) {
        if page >= leafOf.count { leafOf.resize(to: page + 1, repeating: -1) }
        let leaf = alloc(SculptBVHNode(low: box.low, high: box.high, left: -1, right: Int32(page), parent: -1, height: 0))
        leafOf[page] = leaf
        guard root >= 0 else { root = leaf; return }
        // Find the sibling minimizing combined half-area + inherited increase (deterministic tie-break).
        let area: Float = box.low.x <= box.high.x ? box.halfArea : 0
        var best = root, bestCost = Float.infinity
        var stack: [(node: Int32, inherited: Float)] = [(root, 0)]
        let table = nodes.table
        while let top = stack.popLast() {
            let n = table[Int(top.node) >> 8][Int(top.node) & 255]
            var combined = n.bounds
            combined.include(box)
            let direct = combined.low.x <= combined.high.x ? combined.halfArea : 0
            let cost = direct + top.inherited
            if cost < bestCost || (cost == bestCost && top.node < best) {
                bestCost = cost
                best = top.node
            }
            let existing = n.isEmpty ? 0 : n.bounds.halfArea
            let nextInherited = top.inherited + direct - existing
            let lowerBound = area + nextInherited
            if lowerBound <= bestCost, !n.isLeaf {
                stack.append((n.right, nextInherited))
                stack.append((n.left, nextInherited))
            }
        }
        let sibling = Int(best), oldParent = nodes[sibling].parent
        let parent = alloc(SculptBVHNode(low: box.low, high: box.high, left: best, right: leaf, parent: oldParent,
                                         height: nodes[sibling].height + 1))
        var merged = nodes[sibling].bounds
        merged.include(box)
        nodes[Int(parent)].bounds = merged
        nodes[sibling].parent = parent
        nodes[Int(leaf)].parent = parent
        if oldParent >= 0 {
            if nodes[Int(oldParent)].left == best { nodes[Int(oldParent)].left = parent }
            else { nodes[Int(oldParent)].right = parent }
        } else {
            root = parent
        }
        refitUp(from: parent, balance: true)
    }

    private mutating func refitUp(from start: Int32, balance shouldBalance: Bool = false) {
        var cur = start
        while cur >= 0 {
            if shouldBalance { cur = balance(cur) }
            let n = nodes[Int(cur)]
            let l = nodes[Int(n.left)], r = nodes[Int(n.right)]
            var box = l.bounds
            box.include(r.bounds)
            let h = max(l.height, r.height) + 1
            if !shouldBalance, n.low == box.low, n.high == box.high, n.height == h { break }
            nodes[Int(cur)].low = box.low
            nodes[Int(cur)].high = box.high
            nodes[Int(cur)].height = h
            cur = n.parent
        }
    }

    private mutating func balance(_ a: Int32) -> Int32 {
        let na = nodes[Int(a)]
        guard !na.isLeaf, na.height >= 2 else { return a }
        let b = na.left, c = na.right
        let nb = nodes[Int(b)], nc = nodes[Int(c)]
        let diff = nc.height - nb.height
        if diff > 1 {
            let f = nc.left, g = nc.right
            let nf = nodes[Int(f)], ng = nodes[Int(g)]
            nodes[Int(c)].left = a
            nodes[Int(c)].parent = na.parent
            nodes[Int(a)].parent = c
            if na.parent >= 0 {
                if nodes[Int(na.parent)].left == a { nodes[Int(na.parent)].left = c }
                else { nodes[Int(na.parent)].right = c }
            } else { root = c }
            if nf.height > ng.height {
                nodes[Int(c)].right = f; nodes[Int(a)].right = g; nodes[Int(g)].parent = a
                syncNode(a); syncNode(c)
            } else {
                nodes[Int(c)].right = g; nodes[Int(a)].right = f; nodes[Int(f)].parent = a
                syncNode(a); syncNode(c)
            }
            return c
        }
        if diff < -1 {
            let d = nb.left, e = nb.right
            let nd = nodes[Int(d)], ne = nodes[Int(e)]
            nodes[Int(b)].left = a
            nodes[Int(b)].parent = na.parent
            nodes[Int(a)].parent = b
            if na.parent >= 0 {
                if nodes[Int(na.parent)].left == a { nodes[Int(na.parent)].left = b }
                else { nodes[Int(na.parent)].right = b }
            } else { root = b }
            if nd.height > ne.height {
                nodes[Int(b)].right = d; nodes[Int(a)].left = e; nodes[Int(e)].parent = a
                syncNode(a); syncNode(b)
            } else {
                nodes[Int(b)].right = e; nodes[Int(a)].left = d; nodes[Int(d)].parent = a
                syncNode(a); syncNode(b)
            }
            return b
        }
        return a
    }

    private mutating func syncNode(_ i: Int32) {
        let n = nodes[Int(i)], l = nodes[Int(n.left)], r = nodes[Int(n.right)]
        var box = l.bounds
        box.include(r.bounds)
        nodes[Int(i)].bounds = box
        nodes[Int(i)].height = max(l.height, r.height) + 1
    }

    /// Pages whose box comes within `radius` of `p`, ascending.
    func pages(within radius: Float, of p: V3) -> [Int] {
        guard root >= 0 else { return [] }
        let table = nodes.table, r2 = radius * radius
        var found: [Int] = [], stack: [Int32] = [root]
        while let idx = stack.popLast() {
            let n = table[Int(idx) >> 8][Int(idx) & 255]
            guard n.low.x <= n.high.x else { continue }
            let d = pointwiseMax(pointwiseMax(n.low - p, p - n.high), .zero)
            guard dot(d, d) <= r2 else { continue }
            if n.isLeaf { found.append(Int(n.right)); continue }
            stack.append(n.right)
            stack.append(n.left)
        }
        found.sort()
        return found
    }

    /// Pages whose box overlaps `box`, ascending.
    func pages(overlapping box: RayBounds) -> [Int] {
        guard root >= 0, box.low.x <= box.high.x else { return [] }
        let table = nodes.table
        var found: [Int] = [], stack: [Int32] = [root]
        while let idx = stack.popLast() {
            let n = table[Int(idx) >> 8][Int(idx) & 255]
            guard n.low.x <= n.high.x,
                  n.low.x <= box.high.x, n.high.x >= box.low.x,
                  n.low.y <= box.high.y, n.high.y >= box.low.y,
                  n.low.z <= box.high.z, n.high.z >= box.low.z else { continue }
            if n.isLeaf { found.append(Int(n.right)); continue }
            stack.append(n.right)
            stack.append(n.left)
        }
        found.sort()
        return found
    }
}

// MARK: Paged dynamic topology

/// Corner-table triangle connectivity stored in COW pages of 256 so local
/// splits, collapses, flips, undo and live display touch only affected pages.
struct SculptDynamic: Sendable {
    final class Identity: @unchecked Sendable {}

    let identity = Identity()
    /// Incremented whenever any triangle or vertex slot connectivity changes.
    var topologyVersion: UInt64 = 0
    /// Counterclockwise corners of each triangle slot; `x < 0` marks a dead slot.
    var faces: SculptPages<SculptTri>
    /// Opposite half-edge `3 * t + k` of each corner `3 * f + c`, or -1 on an open border.
    var twins: SculptPages<SculptTri>
    /// One outgoing half-edge `3 * f + c` with origin `v`, or -1 if dead.
    /// For an open-border vertex this is always the clockwise-most half-edge (`twin == -1`).
    var vertexCorner: SculptPages<Int32>
    /// Material part per face slot, or empty when all are 0.
    var parts: SculptPages<UInt16>
    /// Live slot counts per page of 256 vertices / faces.
    var vertexLive: SculptPages<UInt16>
    var triangleLive: SculptPages<UInt16>
    var liveVertexCount: Int
    var liveFaceCount: Int
    var faceBVH: SculptDynamicBVH
    var vertexBVH: SculptDynamicBVH
    let positionSnap: Double
    var areaSnap: Double
    var edgeLength: Float

    var vertexSlotCount: Int { vertexCorner.count }
    var faceSlotCount: Int { faces.count }
    var vertexPageCount: Int { vertexCorner.pages.count }
    var facePageCount: Int { faces.pages.count }
    var isCompact: Bool { liveVertexCount == vertexSlotCount && liveFaceCount == faceSlotCount }

    @inline(__always) static func next(_ h: Int32) -> Int32 {
        let k = Int(UInt32(bitPattern: h) % 3)
        return k == 2 ? h - 2 : h + 1
    }

    @inline(__always) static func prev(_ h: Int32) -> Int32 {
        let k = Int(UInt32(bitPattern: h) % 3)
        return k == 0 ? h + 2 : h - 1
    }

    @inline(__always) static func faceOf(_ h: Int32) -> Int { Int(UInt32(bitPattern: h) / 3) }
    @inline(__always) static func localOf(_ h: Int32) -> Int { Int(UInt32(bitPattern: h) % 3) }

    @inline(__always) func isVertexAlive(_ v: Int) -> Bool { v >= 0 && v < vertexCorner.count && vertexCorner[v] >= 0 }
    @inline(__always) func isFaceAlive(_ f: Int) -> Bool { f >= 0 && f < faces.count && faces[f].x >= 0 }

    @inline(__always) func origin(_ h: Int32) -> Int32 { faces[Self.faceOf(h)][Self.localOf(h)] }
    @inline(__always) func target(_ h: Int32) -> Int32 { origin(Self.next(h)) }
    @inline(__always) func opposite(_ h: Int32) -> Int32 { origin(Self.prev(h)) }
    @inline(__always) func twin(_ h: Int32) -> Int32 { twins[Self.faceOf(h)][Self.localOf(h)] }

    @inline(__always) func isBorder(_ v: Int) -> Bool {
        guard isVertexAlive(v) else { return false }
        return twin(vertexCorner[v]) < 0
    }

    /// Visit outgoing neighbors and faces counterclockwise around `v`, matching `SculptTopology.ring`/`spokes`.
    /// On an open border, the last entry yields the final border neighbor with face `-1`.
    func forEachNeighbor(_ v: Int, _ body: (Int32, Int32) -> Void) {
        let start = vertexCorner[v]
        guard start >= 0 else { return }
        var h = start
        while true {
            let f = Int32(Self.faceOf(h))
            let k = Self.localOf(h)
            let tri = faces[Int(f)]
            let nextV = tri[k == 2 ? 0 : k + 1]
            let prevK = k == 0 ? 2 : k - 1
            body(nextV, f)
            let n = twins[Int(f)][prevK]
            if n < 0 {
                body(tri[prevK], -1)
                return
            }
            if n == start { return }
            h = n
        }
    }

    func neighbors(_ v: Int) -> [Int] {
        guard isVertexAlive(v) else { return [] }
        var result: [Int] = []
        forEachNeighbor(v) { u, _ in result.append(Int(u)) }
        return result
    }

    func facesAround(_ v: Int) -> [Int] {
        guard isVertexAlive(v) else { return [] }
        var result: [Int] = []
        forEachNeighbor(v) { _, f in if f >= 0 { result.append(Int(f)) } }
        return result
    }

    /// The face across edge `k` (`k -> (k+1)%3`) of triangle `f`, or -1 at an open border.
    @inline(__always) func across(_ f: Int, _ k: Int) -> Int {
        let tw = twins[f][k]
        return tw < 0 ? -1 : Self.faceOf(tw)
    }

    /// Compute twin corners and one canonical outgoing corner per vertex from a manifold triangle array.
    /// Deterministic and O(n + m) using CSR buckets indexed by low vertex.
    static func buildConnectivity(vertexCount n: Int, faces list: [SculptTri]) throws -> (twins: [SculptTri], corners: [Int32]) {
        let m = list.count
        var count = [Int32](repeating: 0, count: n + 1)
        for t in list where t.x >= 0 {
            count[Int(min(t.x, t.y)) + 1] += 1
            count[Int(min(t.y, t.z)) + 1] += 1
            count[Int(min(t.z, t.x)) + 1] += 1
        }
        for v in 0..<n { count[v + 1] += count[v] }
        let total = Int(count[n])
        var entryHigh = [Int32](repeating: 0, count: total)
        var entryCorner = [Int32](repeating: 0, count: total)
        var cursor = count
        for (f, t) in list.enumerated() where t.x >= 0 {
            for k in 0..<3 {
                let a = t[k], b = t[k == 2 ? 0 : k + 1]
                let lo = Int(min(a, b)), hi = max(a, b)
                let slot = Int(cursor[lo])
                cursor[lo] += 1
                entryHigh[slot] = a < b ? hi : ~hi
                entryCorner[slot] = Int32(3 * f + k)
            }
        }
        var twins = [SculptTri](repeating: .dead, count: m)
        var corners = [Int32](repeating: -1, count: n)
        for (f, t) in list.enumerated() where t.x >= 0 {
            for k in 0..<3 {
                let v = Int(t[k])
                if corners[v] < 0 { corners[v] = Int32(3 * f + k) }
            }
        }
        for lo in 0..<n {
            let from = Int(count[lo]), to = Int(count[lo + 1])
            guard to - from > 0 else { continue }
            // Insertion sort tiny per-vertex bucket (typically 2...8 directed edges).
            if to - from > 1 {
                for i in (from + 1)..<to {
                    let kh = entryHigh[i], kc = entryCorner[i]
                    let key = kh < 0 ? ~kh : kh
                    var j = i - 1
                    while j >= from {
                        let jh = entryHigh[j]
                        let jk = jh < 0 ? ~jh : jh
                        if jk > key || (jk == key && jh > kh) {
                            entryHigh[j + 1] = jh
                            entryCorner[j + 1] = entryCorner[j]
                            j -= 1
                        } else { break }
                    }
                    entryHigh[j + 1] = kh
                    entryCorner[j + 1] = kc
                }
            }
            var i = from
            while i < to {
                let h0 = entryHigh[i], key = h0 < 0 ? ~h0 : h0
                var j = i + 1
                while j < to {
                    let hj = entryHigh[j]
                    if (hj < 0 ? ~hj : hj) != key { break }
                    j += 1
                }
                if j - i == 2 {
                    let h1 = entryHigh[i + 1]
                    guard (h0 < 0) != (h1 < 0) else {
                        throw ModelingError("Dynamic topology requires consistently oriented faces")
                    }
                    let c0 = entryCorner[i], c1 = entryCorner[i + 1]
                    twins[faceOf(c0)][localOf(c0)] = c1
                    twins[faceOf(c1)][localOf(c1)] = c0
                } else if j - i > 2 {
                    throw ModelingError("Dynamic topology requires a manifold surface (an edge joins \(j - i) faces)")
                } else {
                    // Open border half-edge: its origin's canonical corner starts right here.
                    let c0 = entryCorner[i]
                    let origin = list[faceOf(c0)][localOf(c0)]
                    corners[Int(origin)] = c0
                }
                i = j
            }
        }
        // Double-check border vertices always start on a half-edge with twin == -1.
        for v in 0..<n where corners[v] >= 0 {
            let start = corners[v]
            if twins[faceOf(start)][localOf(start)] < 0 { continue }
            var cur = start
            while true {
                let tw = twins[faceOf(cur)][localOf(cur)]
                if tw < 0 { corners[v] = cur; break }
                cur = next(tw)
                if cur == start { break }
            }
        }
        return (twins, corners)
    }

    /// Build `SculptDynamic` from plain arrays (all slots alive).
    static func build(positions: SculptPages<V4>, faces list: [SculptTri], parts: [UInt16],
                      positionSnap: Double? = nil, areaSnap: Double? = nil) throws -> SculptDynamic {
        let n = positions.count, m = list.count
        let (twinList, cornerList) = try buildConnectivity(vertexCount: n, faces: list)
        let vpCount = SculptPages<V4>.pageCount(n), fpCount = SculptPages<SculptTri>.pageCount(m)
        let facePages = SculptPages(count: m, padding: .dead) { list[$0] }
        let twinPages = SculptPages(count: m, padding: .dead) { twinList[$0] }
        let cornerPages = SculptPages(count: n, padding: -1) { cornerList[$0] }
        let partPages: SculptPages<UInt16> = parts.contains(where: { $0 != 0 })
            ? SculptPages(count: m, padding: 0) { parts[$0] }
            : SculptPages(count: 0, repeating: 0)
        var vLive = [UInt16](repeating: 0, count: vpCount)
        var fLive = [UInt16](repeating: 0, count: fpCount)
        var liveV = 0, liveF = 0
        for p in 0..<vpCount {
            var c: UInt16 = 0
            for v in (p << 8)..<min(n, (p + 1) << 8) where cornerList[v] >= 0 { c += 1 }
            vLive[p] = c; liveV += Int(c)
        }
        for p in 0..<fpCount {
            var c: UInt16 = 0
            for f in (p << 8)..<min(m, (p + 1) << 8) where list[f].x >= 0 { c += 1 }
            fLive[p] = c; liveF += Int(c)
        }
        let vBoxes = formParallelMap(vpCount, threads: sculptWorkers(vpCount)) { p -> RayBounds in
            var b = RayBounds()
            for v in (p << 8)..<min(n, (p + 1) << 8) where cornerPages[v] >= 0 { b.include(positions[v].xyz) }
            return b
        }
        let fBoxes = formParallelMap(fpCount, threads: sculptWorkers(fpCount)) { p -> (RayBounds, Double, Int) in
            var b = RayBounds(), edgeSum = 0.0, edgeCount = 0
            for f in (p << 8)..<min(m, (p + 1) << 8) {
                let t = facePages[f]
                guard t.x >= 0 else { continue }
                let pa = positions[Int(t.x)].xyz, pb = positions[Int(t.y)].xyz, pc = positions[Int(t.z)].xyz
                b.include(pa); b.include(pb); b.include(pc)
                let tw = twinPages[f]
                let h0 = Int32(3 * f)
                if tw.x < 0 || h0 < tw.x { let d = D3(pb) - D3(pa); edgeSum += (d * d).sum().squareRoot(); edgeCount += 1 }
                if tw.y < 0 || h0 + 1 < tw.y { let d = D3(pc) - D3(pb); edgeSum += (d * d).sum().squareRoot(); edgeCount += 1 }
                if tw.z < 0 || h0 + 2 < tw.z { let d = D3(pa) - D3(pc); edgeSum += (d * d).sum().squareRoot(); edgeCount += 1 }
            }
            return (b, edgeSum, edgeCount)
        }
        let totalEdge = fBoxes.reduce(0.0) { $0 + $1.1 }, totalCount = fBoxes.reduce(0) { $0 + $1.2 }
        let mean = totalCount > 0 ? totalEdge / Double(totalCount) : 1
        func power(_ x: Double) -> Double { x > 0 && x.isFinite ? Double(sign: .plus, exponent: x.exponent + 1, significand: 1) : 1 }
        var span: Float = 0
        for b in vBoxes where b.low.x <= b.high.x {
            span = max(span, abs(b.low.x), abs(b.low.y), abs(b.low.z), abs(b.high.x), abs(b.high.y), abs(b.high.z))
        }
        let pSnap = positionSnap ?? SculptSum.snap(unit: power(Double(span)) * 0x1p-42)
        let aSnap = areaSnap ?? SculptSum.snap(unit: power(mean * mean) * 0x1p-40)
        let vl = vLive, fl = fLive
        return SculptDynamic(
            faces: facePages, twins: twinPages, vertexCorner: cornerPages, parts: partPages,
            vertexLive: SculptPages(count: vpCount, padding: 0) { vl[$0] },
            triangleLive: SculptPages(count: fpCount, padding: 0) { fl[$0] },
            liveVertexCount: liveV, liveFaceCount: liveF,
            faceBVH: SculptDynamicBVH(boxes: fBoxes.map(\.0)),
            vertexBVH: SculptDynamicBVH(boxes: vBoxes),
            positionSnap: pSnap, areaSnap: aSnap, edgeLength: Float(mean)
        )
    }

    func vertexPageBox(_ p: Int, vertices: SculptPages<V4>) -> RayBounds {
        var b = RayBounds()
        let r = vertexCorner.range(p)
        guard !r.isEmpty else { return b }
        let c = vertexCorner.table[p], v = vertices.table[p]
        for i in 0..<r.count where c[i] >= 0 { b.include(v[i].xyz) }
        return b
    }

    func facePageBox(_ p: Int, vertices: SculptPages<V4>) -> RayBounds {
        var b = RayBounds()
        let r = faces.range(p)
        guard !r.isEmpty else { return b }
        let f = faces.table[p], vt = vertices.table
        for i in 0..<r.count {
            let t = f[i]
            guard t.x >= 0 else { continue }
            b.include(vt[Int(t.x) >> 8][Int(t.x) & 255].xyz)
            b.include(vt[Int(t.y) >> 8][Int(t.y) & 255].xyz)
            b.include(vt[Int(t.z) >> 8][Int(t.z) & 255].xyz)
        }
        return b
    }

    /// Face page indices containing at least one triangle incident to a vertex in `vertexPages`.
    func incidentFacePages(of vertexPages: [Int]) -> [Int] {
        let count = facePageCount
        guard count > 0 else { return [] }
        var seen = [UInt8](repeating: 0, count: count)
        var out: [Int] = []
        seen.withUnsafeMutableBufferPointer { buf in
            let pBase = buf.baseAddress!
            let cTable = vertexCorner.table, twTable = twins.table
            for vp in vertexPages {
                let r = vertexCorner.range(vp)
                let cs = cTable[vp]
                for i in 0..<r.count {
                    let start = cs[i]
                    guard start >= 0 else { continue }
                    var h = start
                    while true {
                        let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                        let fp = f >> 8
                        if pBase[fp] == 0 { pBase[fp] = 1; out.append(fp) }
                        let n = twTable[fp][f & 255][k == 0 ? 2 : k - 1]
                        if n < 0 || n == start { break }
                        h = n
                    }
                }
            }
        }
        out.sort()
        return out
    }

    /// Shell number per live vertex slot (-1 for dead), numbered by each shell's lowest slot.
    func shells() -> [Int32] {
        let n = vertexSlotCount
        var shell = [Int32](repeating: -1, count: n), count: Int32 = 0, stack: [Int32] = []
        for seed in 0..<n where vertexCorner[seed] >= 0 && shell[seed] < 0 {
            shell[seed] = count
            stack.append(Int32(seed))
            while let v = stack.popLast() {
                forEachNeighbor(Int(v)) { u, _ in
                    if shell[Int(u)] < 0 {
                        shell[Int(u)] = count
                        stack.append(u)
                    }
                }
            }
            count += 1
        }
        return shell
    }

    /// Reflection-invariant diagonal choice for splitting quad `(a, b, c, d)`:
    /// returns 0 for diagonal `(a, c)`, 1 for `(b, d)`, or 2 to split into 4 triangles at the centroid
    /// when the quad straddles an active mirror plane symmetrically.
    static func quadSplitChoice(_ pa: V3, _ pb: V3, _ pc: V3, _ pd: V3, symmetry: BrushSymmetry) -> Int {
        func dist2(_ u: V3, _ v: V3) -> Double {
            let dx = abs(Double(u.x) - Double(v.x)), dy = abs(Double(u.y) - Double(v.y)), dz = abs(Double(u.z) - Double(v.z))
            return dx * dx + dy * dy + dz * dz
        }
        let dac = dist2(pa, pc), dbd = dist2(pb, pd)
        if dac < dbd { return 0 }
        if dbd < dac { return 1 }
        let pivot = symmetry.pivot
        func key(_ p: V3, absX: Bool, absY: Bool, absZ: Bool) -> (Double, Double, Double) {
            let dx = Double(p.x) - Double(pivot.x), dy = Double(p.y) - Double(pivot.y), dz = Double(p.z) - Double(pivot.z)
            return (absX ? abs(dx) : dx, absY ? abs(dy) : dy, absZ ? abs(dz) : dz)
        }
        func less(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Bool {
            a.0 != b.0 ? a.0 < b.0 : (a.1 != b.1 ? a.1 < b.1 : a.2 < b.2)
        }
        func compare(absX: Bool, absY: Bool, absZ: Bool) -> Int {
            let ka = key(pa, absX: absX, absY: absY, absZ: absZ), kc = key(pc, absX: absX, absY: absY, absZ: absZ)
            let kb = key(pb, absX: absX, absY: absY, absZ: absZ), kd = key(pd, absX: absX, absY: absY, absZ: absZ)
            let ac = less(ka, kc) ? (ka, kc) : (kc, ka), bd = less(kb, kd) ? (kb, kd) : (kd, kb)
            if ac.0 != bd.0 { return less(ac.0, bd.0) ? 0 : 1 }
            if ac.1 != bd.1 { return less(ac.1, bd.1) ? 0 : 1 }
            return -1
        }
        let allAbs = compare(absX: true, absY: true, absZ: true)
        if allAbs >= 0 { return allAbs }
        // Tied under reflection across all three axes: check if an active mirror plane swaps the two diagonals.
        for axis in symmetry.mirror {
            let i = axis == "x" ? 0 : (axis == "y" ? 1 : 2)
            let lo = min(pa[i], pb[i], pc[i], pd[i]) - pivot[i]
            let hi = max(pa[i], pb[i], pc[i], pd[i]) - pivot[i]
            if lo < -1e-6 && hi > 1e-6 { return 2 }
        }
        // Break remaining ties preserving symmetry on each axis that stays un-straddled.
        for (ax, ay, az) in [(true, false, true), (true, true, false), (false, true, true), (false, false, false)] {
            let c = compare(absX: ax, absY: ay, absZ: az)
            if c >= 0 { return c }
        }
        return 0
    }
}

/// Raw-pointer view into `SculptDynamic` for hot inner loops (zero ARC per access).
final class SculptDynamicView: @unchecked Sendable {
    let faces: UnsafeMutablePointer<UnsafeMutablePointer<SculptTri>>
    let twins: UnsafeMutablePointer<UnsafeMutablePointer<SculptTri>>
    let corners: UnsafeMutablePointer<UnsafeMutablePointer<Int32>>
    private let keptFaces: SculptPages<SculptTri>
    private let keptTwins: SculptPages<SculptTri>
    private let keptCorners: SculptPages<Int32>
    let vertexCount: Int
    let faceCount: Int

    init(_ d: SculptDynamic) {
        keptFaces = d.faces
        keptTwins = d.twins
        keptCorners = d.vertexCorner
        vertexCount = d.vertexSlotCount
        faceCount = d.faceSlotCount
        faces = .allocate(capacity: max(1, d.faces.table.count))
        twins = .allocate(capacity: max(1, d.twins.table.count))
        corners = .allocate(capacity: max(1, d.vertexCorner.table.count))
        for (i, p) in d.faces.table.enumerated() { (faces + i).initialize(to: p) }
        for (i, p) in d.twins.table.enumerated() { (twins + i).initialize(to: p) }
        for (i, p) in d.vertexCorner.table.enumerated() { (corners + i).initialize(to: p) }
    }

    deinit {
        faces.deallocate()
        twins.deallocate()
        corners.deallocate()
    }

    @inline(__always) func corner(_ v: Int) -> Int32 { corners[v >> 8][v & 255] }
    @inline(__always) func isAlive(_ v: Int) -> Bool { corners[v >> 8][v & 255] >= 0 }
    @inline(__always) func tri(_ f: Int) -> SculptTri { faces[f >> 8][f & 255] }
    @inline(__always) func twin(_ h: Int32) -> Int32 {
        let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
        return twins[f >> 8][f & 255][k]
    }
    @inline(__always) func isBorder(_ v: Int) -> Bool {
        let c = corner(v)
        return c >= 0 && twin(c) < 0
    }
    @inline(__always) func forEachNeighbor(_ v: Int, _ body: (Int32, Int32) -> Void) {
        let start = corner(v)
        guard start >= 0 else { return }
        var h = start
        while true {
            let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
            let t = faces[f >> 8][f & 255]
            let prevK = k == 0 ? 2 : k - 1
            body(t[k == 2 ? 0 : k + 1], Int32(f))
            let n = twins[f >> 8][f & 255][prevK]
            if n < 0 {
                body(t[prevK], -1)
                return
            }
            if n == start { return }
            h = n
        }
    }
}

// MARK: Entering, leaving and compacting dynamic topology

extension Sculpt {
    /// Switch this sculpt into triangle-only dynamic topology mode. Quads are split
    /// symmetrically into triangles and UVs are dropped; the returned entry reports both
    /// along with a `SculptChange` that undoes back to the original sculpt.
    @discardableResult
    public mutating func enableDynamicTopology(symmetry: BrushSymmetry = .none) throws -> SculptDynamicEntry {
        try symmetry.validate()
        if dynamic != nil {
            return SculptDynamicEntry(change: SculptChange(emptyFor: self), quadsSplit: 0, uvsDropped: false, alreadyEnabled: true)
        }
        let before = self
        let t = topology, n = t.vertexCount, m = t.faceCount
        let uvsDropped = t.uvs.count > 0
        let hasParts = t.parts.count > 0
        let hasBase = storesBase
        var extraPositions: [V4] = [], extraBase: [V4] = []
        var triangles: [SculptTri] = []
        var triGroups: [Int32] = []
        var triParts: [UInt16] = []
        triangles.reserveCapacity(t.triangleCount)
        triGroups.reserveCapacity(t.triangleCount)
        if hasParts { triParts.reserveCapacity(t.triangleCount) }
        var quadsSplit = 0
        for f in 0..<m {
            let c = t.faces[f], g = groups[f], pt: UInt16 = hasParts ? t.parts[f] : 0
            if c.w < 0 {
                triangles.append(SculptTri(c.x, c.y, c.z))
                triGroups.append(g)
                if hasParts { triParts.append(pt) }
            } else {
                quadsSplit += 1
                let pa = vertices[Int(c.x)].xyz, pb = vertices[Int(c.y)].xyz
                let pc = vertices[Int(c.z)].xyz, pd = vertices[Int(c.w)].xyz
                let choice = SculptDynamic.quadSplitChoice(pa, pb, pc, pd, symmetry: symmetry)
                if choice == 0 {
                    triangles.append(SculptTri(c.x, c.y, c.z))
                    triangles.append(SculptTri(c.x, c.z, c.w))
                    triGroups.append(g); triGroups.append(g)
                    if hasParts { triParts.append(pt); triParts.append(pt) }
                } else if choice == 1 {
                    triangles.append(SculptTri(c.x, c.y, c.w))
                    triangles.append(SculptTri(c.y, c.z, c.w))
                    triGroups.append(g); triGroups.append(g)
                    if hasParts { triParts.append(pt); triParts.append(pt) }
                } else {
                    let centerIdx = Int32(n + extraPositions.count)
                    var cp = (pa + pb + pc + pd) * 0.25
                    for axis in symmetry.mirror {
                        let i = axis == "x" ? 0 : (axis == "y" ? 1 : 2)
                        let lo = min(pa[i], pb[i], pc[i], pd[i]) - symmetry.pivot[i]
                        let hi = max(pa[i], pb[i], pc[i], pd[i]) - symmetry.pivot[i]
                        if lo < -1e-6 && hi > 1e-6 { cp[i] = symmetry.pivot[i] }
                    }
                    let cm = (vertices[Int(c.x)].w + vertices[Int(c.y)].w + vertices[Int(c.z)].w + vertices[Int(c.w)].w) * 0.25
                    extraPositions.append(V4(cp, cm))
                    if hasBase {
                        let b = (base[Int(c.x)] + base[Int(c.y)] + base[Int(c.z)] + base[Int(c.w)]) * 0.25
                        extraBase.append(b)
                    }
                    triangles.append(SculptTri(c.x, c.y, centerIdx))
                    triangles.append(SculptTri(c.y, c.z, centerIdx))
                    triangles.append(SculptTri(c.z, c.w, centerIdx))
                    triangles.append(SculptTri(c.w, c.x, centerIdx))
                    for _ in 0..<4 {
                        triGroups.append(g)
                        if hasParts { triParts.append(pt) }
                    }
                }
            }
        }
        let totalV = n + extraPositions.count
        guard totalV <= Self.maximumVertices, triangles.count <= 2 * Self.maximumVertices else {
            throw ModelingError("Entering dynamic topology would exceed \(Self.maximumVertices) vertices")
        }
        var nextVertices = vertices
        var nextBase = base
        if !extraPositions.isEmpty {
            nextVertices.resize(to: totalV, repeating: .zero)
            for (i, v) in extraPositions.enumerated() { nextVertices[n + i] = v }
            if hasBase {
                nextBase.resize(to: totalV, repeating: .zero)
                for (i, v) in extraBase.enumerated() { nextBase[n + i] = v }
            } else {
                nextBase = nextVertices
            }
        }
        let dyn = try SculptDynamic.build(positions: nextVertices, faces: triangles, parts: triParts,
                                          positionSnap: t.positionSnap, areaSnap: t.areaSnap)
        let tg = triGroups
        let nextGroups = SculptPages(count: triangles.count, padding: 0) { tg[$0] }
        var next = Sculpt(dynamic: dyn, vertices: nextVertices, groups: nextGroups, base: nextBase)
        let change = SculptChange(from: before, to: &next)
        self = next
        return SculptDynamicEntry(change: change, quadsSplit: quadsSplit, uvsDropped: uvsDropped, alreadyEnabled: false)
    }

    /// Leave dynamic topology mode, compacting live vertices and triangles back into a plain `Sculpt`.
    @discardableResult
    public mutating func disableDynamicTopology() throws -> SculptChange {
        guard dynamic != nil else { return SculptChange(emptyFor: self) }
        let before = self
        var next = try compacted()
        let change = SculptChange(from: before, to: &next)
        self = next
        return change
    }

    /// Build a plain compacted `Sculpt` from a dynamic sculpt, stripping dead slots and keeping
    /// positions, masks, groups, parts and saved base. Preserves slot order except sorting faces
    /// by lowest vertex as the `.sculpt` file format requires.
    func compacted() throws -> Sculpt {
        guard let d = dynamic else { return self }
        let hasParts = d.parts.count > 0, hasBase = storesBase
        var list = SculptParts()
        list.positions.reserveCapacity(d.liveVertexCount)
        if hasBase { list.base.reserveCapacity(d.liveVertexCount) }
        var remap = [Int32](repeating: -1, count: d.vertexSlotCount)
        for v in 0..<d.vertexSlotCount where d.vertexCorner[v] >= 0 {
            remap[v] = Int32(list.positions.count)
            list.positions.append(vertices[v])
            if hasBase { list.base.append(base[v]) }
        }
        list.faces.reserveCapacity(d.liveFaceCount)
        list.groups.reserveCapacity(d.liveFaceCount)
        if hasParts { list.parts.reserveCapacity(d.liveFaceCount) }
        for f in 0..<d.faceSlotCount {
            let t = d.faces[f]
            guard t.x >= 0 else { continue }
            list.faces.append(SIMD4(remap[Int(t.x)], remap[Int(t.y)], remap[Int(t.z)], -1))
            list.groups.append(groups[f])
            if hasParts { list.parts.append(d.parts[f]) }
        }
        return try Sculpt.build(list).sculpt
    }
}
