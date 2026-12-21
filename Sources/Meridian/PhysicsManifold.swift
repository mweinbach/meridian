import Foundation

/// Identity of one manifold point within a pair of shapes. The narrow phase
/// names the two geometric features that produced the point, so the same
/// corner on the same face maps to the same value from one solve to the next.
/// The cache never interprets it. The low 32 bits belong to the feature pair;
/// the high 32 bits are reserved for a sub-shape such as one triangle of a mesh.
typealias ContactFeature = UInt64

/// Sustained load through one manifold point: newtons along the normal,
/// friction in newtons and rolling resistance in N·m, both in world axes.
/// A force survives a tick that continuous collision splits into unequal
/// slices; an impulse would have to be rescaled by a ratio of durations.
struct ContactLoad: Equatable {
    var feature: ContactFeature
    var normal: Double
    var friction = D3.zero
    var rolling = D3.zero

    var isZero: Bool { normal == 0 && friction == .zero && rolling == .zero }
}

/// Loads of every manifold solved in the latest slice, keyed by an ordered
/// pair of shape handles. A pair that stops touching is simply not stored
/// again. Points of one pair are contiguous, as the solver creates them.
struct ManifoldCache {
    private var spans = [UInt64: Range<Int>]()
    private(set) var loads = [ContactLoad]()
    private var open: (key: UInt64, start: Int)?

    static func key(_ i: Int, _ j: Int) -> UInt64 { UInt64(i) << 32 | UInt64(j) }

    var isEmpty: Bool { loads.isEmpty }

    /// Points of one pair from the previous solve, empty if it was apart.
    func loads(_ key: UInt64) -> ArraySlice<ContactLoad> {
        guard !loads.isEmpty, let span = spans[key] else { return [] }
        return loads[span]
    }

    mutating func removeAll() {
        spans.removeAll(keepingCapacity: true)
        loads.removeAll(keepingCapacity: true)
        open = nil
    }

    /// Append in solver order. Consecutive points with one key form a manifold.
    mutating func append(_ load: ContactLoad, to key: UInt64) {
        if let current = open, current.key != key { close() }
        if open == nil { open = (key, loads.count) }
        loads.append(load)
    }

    mutating func close() {
        guard let current = open else { return }
        // A pair split by other rows keeps its first run; the solver never
        // interleaves pairs, so this only guards a malformed saved cache.
        if spans[current.key] == nil { spans[current.key] = current.start..<loads.count }
        open = nil
    }

    /// Ascending keys, the order of the shape handles. Hash order must never
    /// reach a saved file.
    var manifolds: [(key: UInt64, loads: ArraySlice<ContactLoad>)] {
        spans.keys.sorted().map { ($0, loads[spans[$0]!]) }
    }

    /// Append every manifold from `other` in deterministic ascending key order.
    mutating func merge(_ other: ManifoldCache) {
        guard !other.isEmpty else { return }
        for (key, slice) in other.manifolds {
            for load in slice { append(load, to: key) }
        }
        close()
    }
}

/// Saved warm-start state. Shapes are named by entity, with the ordinal of
/// the collider when a fractured wall contributes several; terrain is the
/// empty name. Loads are exact doubles, so a reloaded world continues with
/// the same first guess as the one that kept running.
struct PhysicsCache: Codable, Equatable {
    struct Point: Codable, Equatable {
        var feature: ContactFeature
        var normal: Double
        var friction, rolling: D3?
    }

    struct Manifold: Codable, Equatable {
        var a, b: String
        var partA, partB: Int?
        var points: [Point]
    }

    var manifolds: [Manifold]?
    /// Newtons carried by each row of a joint, in the joint's own row order.
    var joints: [String: [Double]]?

    var isEmpty: Bool { manifolds?.isEmpty != false && joints?.isEmpty != false }

    func valid(in entities: [String: Entity], joints links: [String: DistanceJoint], mechanisms: Mechanisms = Mechanisms(),
               terrain: Bool) -> Bool {
        func bounded(_ v: D3?) -> Bool { v.map { $0.absolute.max() <= 1e18 } != false }
        func shape(_ id: String, _ part: Int?) -> Bool {
            guard (0..<65536).contains(part ?? 0), let e = entities[id], e.collides else { return false }
            return part == nil || e.fracture != nil
        }
        guard (manifolds?.count ?? 0) <= 1 << 20, (joints?.count ?? 0) <= 4096 else { return false }
        for m in manifolds ?? [] {
            guard shape(m.a, m.partA), m.b.isEmpty ? terrain && m.partB == nil : shape(m.b, m.partB),
                  (1...64).contains(m.points.count),
                  m.points.allSatisfy({ (0...1e18).contains($0.normal) && bounded($0.friction) && bounded($0.rolling) })
            else { return false }
        }
        for (name, rows) in joints ?? [:] {
            guard links[name] != nil || mechanisms.names(name), (1...16).contains(rows.count),
                  rows.allSatisfy({ abs($0) <= 1e18 })
            else { return false }
        }
        return true
    }

    /// Drop everything measured against a shape that an edit has since
    /// moved, resized or removed, and rows of joints that no longer exist.
    mutating func forget(_ ids: Set<String>, joints links: [String: DistanceJoint], mechanisms: Mechanisms = Mechanisms()) {
        if !ids.isEmpty { manifolds?.removeAll { ids.contains($0.a) || ids.contains($0.b) } }
        joints = joints?.filter { name, _ in
            if let link = links[name] { return !ids.contains(link.a) && link.b.map(ids.contains) != true }
            guard let ends = mechanisms.endpoints(name) else { return false }
            return !ends.contains(where: ids.contains)
        }
        if manifolds?.isEmpty == true { manifolds = nil }
        if joints?.isEmpty == true { joints = nil }
    }
}

/// Stable integer handles. Slot zero is the terrain; every other collider
/// takes the next slots in scene order, one per rigid shape. The numbering
/// depends only on which colliders exist, so it is the same in a world that
/// kept running and in one rebuilt from a save, and it changes only when a
/// collider is added, removed or re-fractured.
struct PhysicsLayout {
    private(set) var ids: [String] = []
    private(set) var spans: [Int32] = []
    /// First slot of each collider that has one.
    private(set) var first: [String: Int] = [:]
    /// For each slot, the first slot of its entity. Fracture runs of one
    /// wall report and filter as a single collider.
    private(set) var group: [Int] = [0]
    private var index: [Int] = [0]

    init() {}

    init(ids: [String], spans: [Int32]) {
        self.ids = ids
        self.spans = spans
        first.reserveCapacity(ids.count)
        for (n, id) in ids.enumerated() where spans[n] > 0 {
            first[id] = group.count
            let start = group.count
            for _ in 0..<spans[n] {
                group.append(start)
                index.append(n)
            }
        }
    }

    func matches(_ ids: [String], _ spans: [Int32]) -> Bool { self.ids == ids && self.spans == spans }

    func slot(_ id: String, part: Int?) -> Int? {
        if id.isEmpty { return part == nil ? 0 : nil }
        guard let start = first[id], let n = index.indices.contains(start) ? index[start] : nil,
              (0..<Int(spans[n])).contains(part ?? 0) else { return nil }
        return start + (part ?? 0)
    }

    func name(_ slot: Int) -> (id: String, part: Int?) {
        if slot == 0 { return ("", nil) }
        let part = slot - group[slot]
        return (ids[index[slot]], part == 0 ? nil : part)
    }
}
