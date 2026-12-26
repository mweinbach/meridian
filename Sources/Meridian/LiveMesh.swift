import Foundation

/// A colour laid over one vertex of a live mesh and how much of it shows:
/// red, green, blue and strength, each 0...255. The colour is as displayed
/// (sRGB), so a mask, a face group or a weight reads the same in every
/// shading.
public struct VertexTint: Sendable, Equatable {
    public var red, green, blue, strength: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8, strength: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
        self.strength = strength
    }

    /// A displayed colour and a strength, each channel 0...1; values outside are clamped.
    public init(color: V3, strength: Float) {
        func byte(_ x: Float) -> UInt8 { UInt8((min(1, max(0, x.isNaN ? 0 : x)) * 255).rounded()) }
        self.init(red: byte(color.x), green: byte(color.y), blue: byte(color.z), strength: byte(strength))
    }

    public static let none = VertexTint(red: 0, green: 0, blue: 0, strength: 0)
}

/// The bounds of one page of vertices and how far its farthest one is from the origin, squared.
struct LiveBox: Sendable {
    var low = V3.zero, high = V3.zero
    var reach: Float = 0

    init(_ vertices: [Vertex]) {
        guard let first = vertices.first?.position else { return }
        low = first
        high = first
        for vertex in vertices {
            let p = vertex.position
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
            reach = max(reach, dot(p, p))
        }
    }
}

/// What one page of triangles refers to: its lowest and highest vertex and
/// the pages of vertices it touches. `pages` is empty for a page that
/// touches more than `LiveMesh.widest`, which is then bounded by the whole
/// mesh.
struct LiveReach: Sendable {
    var first: UInt32 = 0, last: UInt32 = 0
    var pages = [UInt32]()

    init(_ indices: [UInt32]) {
        guard var low = indices.first else { return }
        var high = low, wide = false
        for index in indices {
            low = min(low, index)
            high = max(high, index)
            guard !wide else { continue }
            let page = index >> LiveMesh.pageShift
            if !pages.contains(page) {
                if pages.count == LiveMesh.widest { wide = true } else { pages.append(page) }
            }
        }
        first = low
        last = high
        if wide { pages = [] } else { pages.sort() }
    }
}

/// The triangles of a live mesh at one moment, in pages of 256. Shared by
/// every snapshot taken while only vertices change.
final class LiveFaces: @unchecked Sendable {
    let pages: [[UInt32]]
    let versions: [UInt64]
    /// A byte a triangle as `Mesh.Topology.polygonEdges`; empty where the polygons are not known.
    let edges: [[UInt8]]
    let edgeVersions: [UInt64]
    let reach: [LiveReach]
    let triangleCount: Int
    var indexCount: Int { triangleCount * 3 }
    private let lock = NSLock()
    private var gathered: Mesh.Topology?

    init(pages: [[UInt32]], versions: [UInt64], edges: [[UInt8]], edgeVersions: [UInt64],
         reach: [LiveReach], triangleCount: Int) {
        self.pages = pages
        self.versions = versions
        self.edges = edges
        self.edgeVersions = edgeVersions
        self.reach = reach
        self.triangleCount = triangleCount
    }

    /// Every page in one array, made once and kept.
    var resolved: Mesh.Topology {
        lock.lock()
        defer { lock.unlock() }
        if let gathered { return gathered }
        var indices = [UInt32]()
        indices.reserveCapacity(indexCount)
        for page in pages { indices.append(contentsOf: page) }
        var sides: [UInt8]?
        if !edges.isEmpty {
            var all = [UInt8]()
            all.reserveCapacity(triangleCount)
            for page in edges { all.append(contentsOf: page) }
            sides = all
        }
        let made = Mesh.gatheredTopology(indices, polygonEdges: sides)
        gathered = made
        return made
    }
}

/// A live mesh at one moment. A renderer reads the pages in place and
/// uploads those whose version it has not seen; everything else may ask for
/// plain arrays, which are gathered once.
final class LiveSnapshot: @unchecked Sendable {
    let identity: LiveMesh.Identity
    let points: [[Vertex]]
    let versions: [UInt64]
    let boxes: [LiveBox]
    let vertexCount: Int
    /// A tint a vertex, in pages as the vertices; empty where none was set.
    let tints: [[VertexTint]]
    let tintVersions: [UInt64]
    let faces: LiveFaces
    /// The mesh as it was when the last stroke ended, for work too slow to
    /// repeat on every dab. Nil when this is that mesh.
    let settled: Mesh?
    let radius: Float
    let bounds: (low: V3, high: V3)
    private let lock = NSLock()
    private var gathered: Mesh?
    private var blocks: RasterPartition?

    init(identity: LiveMesh.Identity, points: [[Vertex]], versions: [UInt64], boxes: [LiveBox], vertexCount: Int,
         tints: [[VertexTint]], tintVersions: [UInt64], faces: LiveFaces, settled: Mesh?) {
        self.identity = identity
        self.points = points
        self.versions = versions
        self.boxes = boxes
        self.vertexCount = vertexCount
        self.tints = tints
        self.tintVersions = tintVersions
        self.faces = faces
        self.settled = settled
        var low = boxes.first?.low ?? .zero, high = boxes.first?.high ?? .zero
        var reach: Float = 0
        for box in boxes {
            low = pointwiseMin(low, box.low)
            high = pointwiseMax(high, box.high)
            reach = max(reach, box.reach)
        }
        radius = reach.squareRoot()
        bounds = (low, high)
    }

    /// Bounds of each page of triangles, from the bounds of the pages of
    /// vertices it touches. They hold every triangle of the page, a little
    /// loosely, and cost a few additions a page instead of 768 lookups.
    var partition: RasterPartition {
        lock.lock()
        defer { lock.unlock() }
        if let blocks { return blocks }
        let made = RasterPartition(faces.reach.map { reach in
            guard !reach.pages.isEmpty else { return (bounds.low, bounds.high, reach.first, reach.last) }
            var low = boxes[Int(reach.pages[0])].low, high = boxes[Int(reach.pages[0])].high
            for page in reach.pages.dropFirst() {
                low = pointwiseMin(low, boxes[Int(page)].low)
                high = pointwiseMax(high, boxes[Int(page)].high)
            }
            return (low, high, reach.first, reach.last)
        })
        blocks = made
        return made
    }

    /// The same surface as a plain mesh, gathered once and kept.
    var resolved: Mesh {
        let partition = partition
        lock.lock()
        defer { lock.unlock() }
        if let gathered { return gathered }
        var vertices = [Vertex]()
        vertices.reserveCapacity(vertexCount)
        for page in points { vertices.append(contentsOf: page) }
        let made = Mesh(gathered: vertices, topology: faces.resolved, radius: radius, bounds: bounds, partition: partition)
        gathered = made
        return made
    }
}

/// A dense mesh that changes in small parts many times a second.
///
/// Vertices are kept in pages of 256 and triangles in pages of 256, each
/// page with its bounds and a version. `update` replaces the vertices of
/// some ranges and touches only their pages; `mesh` is the surface as it
/// is, made without copying a vertex. The Metal renderers keep a copy of
/// the pages for each submission in flight and upload only the pages whose
/// version a copy has not seen, so a dab costs what it changed. Nothing is
/// done on a change that grows with the mesh: no detail levels, no
/// acceleration structure, no collider and no sound are made from a live
/// mesh until `settle` says a stroke has ended.
///
/// It is a value: a copy kept before a stroke is the undo of that stroke,
/// and shares every page the stroke did not touch.
public struct LiveMesh: Sendable {
    /// Vertices in a page, and triangles in a page.
    public static let pageSize = 256
    static let pageShift: UInt32 = 8
    /// The most pages of vertices a page of triangles is bounded by one by one.
    static let widest = 32
    public static let maximumVertices = 16_777_216
    public static let maximumTriangles = 33_554_432
    /// The farthest a vertex may lie from the origin on any axis, in metres.
    public static let maximumExtent: Float = 1_000_000

    /// Hands out versions. Copies of one live mesh share it, so two copies
    /// that went different ways never give one page the same version.
    final class Identity: @unchecked Sendable {
        private let lock = NSLock()
        private var last: UInt64 = 0

        func next() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            last += 1
            return last
        }
    }

    /// The snapshot of the mesh as it is, shared by copies until one changes.
    private final class Memo: @unchecked Sendable {
        let lock = NSLock()
        var mesh: Mesh?
    }

    private let identity: Identity
    private var memo = Memo()
    private var points: [[Vertex]]
    private var versions: [UInt64]
    private var boxes: [LiveBox]
    public private(set) var vertexCount: Int
    private var tints = [[VertexTint]]()
    private var tintVersions = [UInt64]()
    private var corners: [[UInt32]]
    private var cornerVersions: [UInt64]
    private var edges: [[UInt8]]
    private var edgeVersions: [UInt64]
    private var reach: [LiveReach]
    public private(set) var triangleCount: Int
    private var topology: Mesh.Topology
    private var settled: Mesh?

    /// Whether any vertex carries a tint.
    public var hasTints: Bool { !tints.isEmpty }
    /// Whether the sides of the triangles that are polygon edges are known.
    public var hasPolygonEdges: Bool { !edges.isEmpty }

    /// Takes a copy of `mesh` in pages. The polygon edges of a mesh made
    /// from polygons are kept. Fine hair, whose rows of vertices have a
    /// meaning of their own, is refused.
    public init(_ mesh: Mesh) throws {
        guard mesh.topology.strandColumns == 0 else {
            throw ModelingError("a live mesh cannot be made from strands; their rows of vertices cannot change one by one")
        }
        if let live = mesh.live {
            let faces = live.faces
            self.init(points: live.points, boxes: live.boxes, vertexCount: live.vertexCount, tints: live.tints,
                      corners: faces.pages, edges: faces.edges, reach: faces.reach, triangleCount: faces.triangleCount)
        } else {
            try self.init(vertices: mesh.vertices, indices: mesh.indices, polygonEdges: mesh.topology.polygonEdges)
        }
        settled = mesh
    }

    /// Takes triangles as three indices each, counter-clockwise from outside.
    public init(vertices: [Vertex], indices: [UInt32]) throws {
        try self.init(vertices: vertices, indices: indices, polygonEdges: nil)
    }

    init(vertices: [Vertex], indices: [UInt32], polygonEdges: [UInt8]?) throws {
        guard vertices.count <= Self.maximumVertices else {
            throw ModelingError("a live mesh holds at most \(Self.maximumVertices) vertices, not \(vertices.count)")
        }
        guard indices.count.isMultiple(of: 3), indices.count / 3 <= Self.maximumTriangles else {
            throw ModelingError("a live mesh takes three indices a triangle and at most \(Self.maximumTriangles) triangles")
        }
        try Self.check(vertices, from: 0)
        if let bad = indices.firstIndex(where: { Int($0) >= vertices.count }) {
            throw ModelingError("triangle \(bad / 3) names vertex \(indices[bad]) of \(vertices.count)")
        }
        let size = Self.pageSize, count = indices.count / 3
        let points = stride(from: 0, to: vertices.count, by: size).map { Array(vertices[$0..<min($0 + size, vertices.count)]) }
        let corners = stride(from: 0, to: indices.count, by: size * 3).map {
            Array(indices[$0..<min($0 + size * 3, indices.count)])
        }
        var edges = [[UInt8]]()
        if let polygonEdges, polygonEdges.count == count {
            edges = stride(from: 0, to: count, by: size).map { Array(polygonEdges[$0..<min($0 + size, count)]) }
        }
        self.init(points: points, boxes: points.map(LiveBox.init), vertexCount: vertices.count, tints: [],
                  corners: corners, edges: edges, reach: corners.map(LiveReach.init), triangleCount: count)
    }

    /// Pages already cut and measured, under a new identity.
    private init(points: [[Vertex]], boxes: [LiveBox], vertexCount: Int, tints: [[VertexTint]],
                 corners: [[UInt32]], edges: [[UInt8]], reach: [LiveReach], triangleCount: Int) {
        identity = Identity()
        let version = identity.next()
        self.points = points
        self.boxes = boxes
        self.vertexCount = vertexCount
        self.tints = tints
        self.corners = corners
        self.edges = edges
        self.reach = reach
        self.triangleCount = triangleCount
        versions = Array(repeating: version, count: points.count)
        tintVersions = Array(repeating: version, count: tints.count)
        cornerVersions = Array(repeating: version, count: corners.count)
        edgeVersions = Array(repeating: version, count: edges.count)
        topology = Self.faces(corners, cornerVersions, edges, edgeVersions, reach, triangleCount)
    }

    private static func faces(_ corners: [[UInt32]], _ versions: [UInt64], _ edges: [[UInt8]], _ edgeVersions: [UInt64],
                              _ reach: [LiveReach], _ count: Int) -> Mesh.Topology {
        Mesh.Topology(live: LiveFaces(pages: corners, versions: versions, edges: edges, edgeVersions: edgeVersions,
                                      reach: reach, triangleCount: count))
    }

    private static func check(_ vertices: [Vertex], from first: Int) throws {
        let limit = maximumExtent
        for (i, vertex) in vertices.enumerated() {
            let p = vertex.position
            // A comparison with a NaN is false, so this refuses those too.
            guard abs(p.x) <= limit, abs(p.y) <= limit, abs(p.z) <= limit else {
                throw ModelingError("vertex \(first + i) lies at \(p.x), \(p.y), \(p.z); each must be within ±\(Int(limit)) m")
            }
        }
    }

    private static func check(_ ranges: [Range<Int>], within count: Int, _ what: String) throws -> Int {
        var total = 0
        for range in ranges {
            guard range.lowerBound >= 0, range.upperBound <= count else {
                throw ModelingError("\(what) \(range.lowerBound)..<\(range.upperBound) are not all within 0..<\(count)")
            }
            total += range.count
        }
        return total
    }

    /// Before any change: keep the mesh the last stroke ended with, and let
    /// go of the snapshot of what is about to change.
    private mutating func begin() {
        if settled == nil { settled = mesh }
        memo = Memo()
    }

    /// Visits the part of each page that `ranges` cover, in order, with
    /// where that part starts in the page and in the values given.
    private static func pages(_ ranges: [Range<Int>], _ body: (_ page: Int, _ start: Int, _ count: Int, _ from: Int) -> Void) {
        var cursor = 0
        for range in ranges {
            var i = range.lowerBound
            while i < range.upperBound {
                let start = i % pageSize, count = min(range.upperBound - i, pageSize - start)
                body(i / pageSize, start, count, cursor)
                i += count
                cursor += count
            }
        }
    }

    /// Replaces the vertices of `range`.
    public mutating func update(_ range: Range<Int>, with vertices: [Vertex]) throws {
        try update([range], with: vertices)
    }

    /// Replaces the vertices of `ranges` with `vertices`, which holds those
    /// of the first range, then of the second, and so on. Only the pages
    /// the ranges touch are written, measured again and given a new version.
    /// Throws, changing nothing, when a range leaves the mesh, the counts
    /// differ or a position is not within ±1,000,000 m.
    public mutating func update(_ ranges: [Range<Int>], with vertices: [Vertex]) throws {
        let total = try Self.check(ranges, within: vertexCount, "vertices")
        guard total == vertices.count else {
            throw ModelingError("the ranges cover \(total) vertices but \(vertices.count) were given")
        }
        guard total > 0 else { return }
        try Self.check(vertices, from: ranges[0].lowerBound)
        begin()
        let version = identity.next()
        var touched = [Int]()
        vertices.withUnsafeBufferPointer { source in
            Self.pages(ranges) { page, start, count, from in
                points[page].withUnsafeMutableBufferPointer { target in
                    (target.baseAddress! + start).update(from: source.baseAddress! + from, count: count)
                }
                if versions[page] != version {
                    versions[page] = version
                    touched.append(page)
                }
            }
        }
        for page in touched { boxes[page] = LiveBox(points[page]) }
    }

    /// Replaces the triangles of `ranges`, counted in triangles, with
    /// `indices`, three each. `polygonEdges` gives a byte a triangle saying
    /// which sides are polygon edges (1 first to second corner, 2 second to
    /// third, 4 third to first); without it every side of a replaced
    /// triangle counts as one. A triangle that is not wanted can name one
    /// vertex three times. Throws, changing nothing, when a range leaves
    /// the mesh, the counts differ or an index names no vertex.
    public mutating func updateTriangles(_ ranges: [Range<Int>], with indices: [UInt32],
                                         polygonEdges: [UInt8]? = nil) throws {
        let total = try Self.check(ranges, within: triangleCount, "triangles")
        guard total * 3 == indices.count else {
            throw ModelingError("the ranges cover \(total) triangles but \(indices.count) indices were given, not \(total * 3)")
        }
        guard polygonEdges == nil || polygonEdges!.count == total else {
            throw ModelingError("polygonEdges takes one byte a triangle: \(total), not \(polygonEdges!.count)")
        }
        if let bad = indices.firstIndex(where: { Int($0) >= vertexCount }) {
            throw ModelingError("index \(bad) names vertex \(indices[bad]) of \(vertexCount)")
        }
        guard total > 0 else { return }
        begin()
        let version = identity.next()
        if polygonEdges != nil && edges.isEmpty {
            edges = corners.map { Array(repeating: 7, count: $0.count / 3) }
            edgeVersions = Array(repeating: version, count: edges.count)
        }
        var touched = [Int]()
        Self.pages(ranges) { page, start, count, from in
            corners[page].replaceSubrange((start * 3)..<((start + count) * 3), with: indices[(from * 3)..<((from + count) * 3)])
            if !edges.isEmpty {
                if let polygonEdges {
                    edges[page].replaceSubrange(start..<(start + count), with: polygonEdges[from..<(from + count)])
                } else {
                    for i in start..<(start + count) { edges[page][i] = 7 }
                }
                edgeVersions[page] = version
            }
            if cornerVersions[page] != version {
                cornerVersions[page] = version
                touched.append(page)
            }
        }
        for page in touched { reach[page] = LiveReach(corners[page]) }
        topology = Self.faces(corners, cornerVersions, edges, edgeVersions, reach, triangleCount)
    }

    /// Changes how many vertices and triangles there are. New vertices lie
    /// at the origin and new triangles name vertex 0 three times, which
    /// draws nothing, until they are updated. Throws, changing nothing,
    /// when a count is out of range or a remaining triangle names a vertex
    /// that would go.
    public mutating func resize(vertices: Int? = nil, triangles: Int? = nil) throws {
        let vertexTarget = vertices ?? vertexCount, triangleTarget = triangles ?? triangleCount
        guard (0...Self.maximumVertices).contains(vertexTarget) else {
            throw ModelingError("a live mesh holds 0...\(Self.maximumVertices) vertices, not \(vertexTarget)")
        }
        guard (0...Self.maximumTriangles).contains(triangleTarget) else {
            throw ModelingError("a live mesh holds 0...\(Self.maximumTriangles) triangles, not \(triangleTarget)")
        }
        guard triangleTarget <= triangleCount || vertexTarget > 0 else {
            throw ModelingError("triangles cannot be added to a live mesh with no vertices")
        }
        let size = Self.pageSize
        if vertexTarget < vertexCount {
            let kept = min(triangleTarget, triangleCount)
            for page in 0..<((kept + size - 1) / size) {
                let count = min(size, kept - page * size) * 3
                let whole = count == corners[page].count
                guard !(whole && Int(reach[page].last) < vertexTarget) else { continue }
                if let bad = corners[page].prefix(count).firstIndex(where: { Int($0) >= vertexTarget }) {
                    throw ModelingError("triangle \(page * size + bad / 3) names vertex \(corners[page][bad]), "
                                        + "which \(vertexTarget) vertices would not include")
                }
            }
        }
        guard vertexTarget != vertexCount || triangleTarget != triangleCount else { return }
        begin()
        let version = identity.next()
        if vertexTarget != vertexCount {
            let empty = Vertex(position: .zero, normal: .zero, uv: .zero)
            Self.resize(&points, &versions, to: vertexTarget, filling: empty, size: size, version: version)
            boxes.removeLast(max(0, boxes.count - points.count))
            while boxes.count < points.count { boxes.append(LiveBox([])) }
            if !tints.isEmpty {
                Self.resize(&tints, &tintVersions, to: vertexTarget, filling: .none, size: size, version: version)
            }
            // The pages at the old and the new end changed length.
            for page in Set([min(vertexCount, vertexTarget) / size, max(0, points.count - 1)]) where page < points.count {
                boxes[page] = LiveBox(points[page])
            }
            vertexCount = vertexTarget
        }
        if triangleTarget != triangleCount {
            let first = min(triangleCount, triangleTarget) / size
            Self.resize(&corners, &cornerVersions, to: triangleTarget * 3, filling: 0, size: size * 3, version: version)
            if !edges.isEmpty {
                Self.resize(&edges, &edgeVersions, to: triangleTarget, filling: 7, size: size, version: version)
            }
            reach.removeLast(max(0, reach.count - corners.count))
            while reach.count < corners.count { reach.append(LiveReach([])) }
            for page in first..<max(first, corners.count) { reach[page] = LiveReach(corners[page]) }
            triangleCount = triangleTarget
        }
        topology = Self.faces(corners, cornerVersions, edges, edgeVersions, reach, triangleCount)
    }

    /// Brings a list of pages to hold `count` values, and gives every page
    /// that changed length a new version.
    private static func resize<T>(_ pages: inout [[T]], _ versions: inout [UInt64], to count: Int, filling value: T,
                                  size: Int, version: UInt64) {
        let wanted = (count + size - 1) / size
        if pages.count > wanted {
            pages.removeLast(pages.count - wanted)
            versions.removeLast(versions.count - wanted)
        }
        if let last = pages.indices.last {
            let length = min(size, count - last * size)
            if pages[last].count > length {
                pages[last].removeLast(pages[last].count - length)
                versions[last] = version
            } else if pages[last].count < length {
                pages[last].append(contentsOf: repeatElement(value, count: length - pages[last].count))
                versions[last] = version
            }
        }
        while pages.count < wanted {
            pages.append(Array(repeating: value, count: min(size, count - pages.count * size)))
            versions.append(version)
        }
    }

    /// Lays `tints` over the vertices of `ranges`, in the order `update`
    /// takes vertices. Throws, changing nothing, when a range leaves the
    /// mesh or the counts differ.
    public mutating func tint(_ ranges: [Range<Int>], with values: [VertexTint]) throws {
        let total = try Self.check(ranges, within: vertexCount, "vertices")
        guard total == values.count else {
            throw ModelingError("the ranges cover \(total) vertices but \(values.count) tints were given")
        }
        guard total > 0 else { return }
        begin()
        let version = identity.next()
        if tints.isEmpty {
            tints = points.map { Array(repeating: .none, count: $0.count) }
            tintVersions = Array(repeating: version, count: tints.count)
        }
        Self.pages(ranges) { page, start, count, from in
            tints[page].replaceSubrange(start..<(start + count), with: values[from..<(from + count)])
            tintVersions[page] = version
        }
    }

    /// Takes every tint away.
    public mutating func clearTints() {
        guard !tints.isEmpty else { return }
        begin()
        tints = []
        tintVersions = []
    }

    /// Says a stroke has ended. Work that is too slow to repeat on every
    /// dab, such as the acceleration structures indirect light is traced
    /// through, keeps using the mesh as it was at the last call and moves
    /// to the mesh as it is now.
    public mutating func settle() {
        guard settled != nil else { return }
        settled = nil
        memo = Memo()
    }

    /// The surface as it is now. No vertex is copied, and the same object
    /// is returned until the next change, so anything kept by mesh identity
    /// is kept as long as the mesh stays as it is.
    public var mesh: Mesh {
        memo.lock.lock()
        defer { memo.lock.unlock() }
        if let made = memo.mesh { return made }
        let snapshot = LiveSnapshot(identity: identity, points: points, versions: versions, boxes: boxes,
                                    vertexCount: vertexCount, tints: tints, tintVersions: tintVersions,
                                    faces: topology.live!, settled: settled)
        let made = Mesh(live: snapshot, topology: topology)
        memo.mesh = made
        return made
    }

    public func vertex(_ index: Int) -> Vertex {
        points[index / Self.pageSize][index % Self.pageSize]
    }

    /// The vertices of `range`, which must lie within the mesh.
    public func vertices(_ range: Range<Int>) -> [Vertex] {
        var result = [Vertex]()
        result.reserveCapacity(range.count)
        Self.pages([range]) { page, start, count, _ in result.append(contentsOf: points[page][start..<(start + count)]) }
        return result
    }

    /// The three vertices triangle `index` names.
    public func triangle(_ index: Int) -> SIMD3<UInt32> {
        let page = corners[index / Self.pageSize], i = (index % Self.pageSize) * 3
        return SIMD3(page[i], page[i + 1], page[i + 2])
    }

    /// The tint of a vertex, `.none` where none was set.
    public func tint(_ index: Int) -> VertexTint {
        tints.isEmpty ? .none : tints[index / Self.pageSize][index % Self.pageSize]
    }

    /// The bounds of every vertex, without visiting one.
    public var bounds: (low: V3, high: V3) {
        var low = boxes.first?.low ?? .zero, high = boxes.first?.high ?? .zero
        for box in boxes {
            low = pointwiseMin(low, box.low)
            high = pointwiseMax(high, box.high)
        }
        return (low, high)
    }
}

extension Mesh {
    /// Whether this is a live mesh at one moment, whose pages the renderers read in place.
    public var isLive: Bool { live != nil }

    /// The same surface as plain arrays: this mesh, or a live mesh's pages
    /// gathered once. For work that reads many vertices by index.
    var resolved: Mesh { live?.resolved ?? self }

    /// The surface slow preparation should be made from: a live mesh as
    /// its last stroke left it, otherwise this mesh.
    var settled: Mesh {
        guard let live else { return self }
        return (live.settled ?? self).resolved
    }
}

extension Draw {
    /// This draw with the mesh `Mesh.settled` gives.
    var settled: Draw {
        guard mesh.live != nil else { return self }
        return replacing(mesh: mesh.settled)
    }
}

extension Draw {
    /// The most runs of indices one draw of a live mesh is split into.
    static let mostSpans = 32

    /// For a live mesh partly out of view, this draw with the runs of
    /// indices whose pages the view can see. Runs are joined across short
    /// gaps until few enough remain to be worth a draw call each.
    func windowed(camera: Camera, slopes: V2) -> Draw {
        guard let partition = mesh.live?.partition else { return self }
        let frustum = RasterFrustum(self, right: camera.right, up: camera.up, forward: camera.forward,
                                    slopes: slopes, near: camera.near, far: camera.far, orthographic: camera.isOrthographic)
        var found = [RasterSpan]()
        partition.select(mesh, view: frustum, into: &found)
        var runs = found.map(\.indices)
        guard runs.first != 0..<mesh.indexCount else { return self }
        var gap = LiveMesh.pageSize * 3
        while runs.count > Self.mostSpans {
            var joined = [Range<Int>]()
            for run in runs {
                if let last = joined.last, run.lowerBound - last.upperBound <= gap {
                    joined[joined.count - 1] = last.lowerBound..<run.upperBound
                } else {
                    joined.append(run)
                }
            }
            runs = joined
            gap *= 2
        }
        var result = self
        result.spans = runs
        return result
    }
}
