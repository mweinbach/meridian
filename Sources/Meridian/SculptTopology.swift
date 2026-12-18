import Foundation

/// How a sculpt's vertices and faces connect. It never changes while the
/// surface is sculpted, so every copy and every undo state shares one.
///
/// Vertices are numbered so that each run of 256 is a compact patch, and each
/// patch is a leaf of a binary tree. Faces follow the patch of their lowest
/// vertex. A brush therefore reads and writes a few whole pages.
final class SculptTopology: @unchecked Sendable {
    let vertexCount, faceCount, triangleCount: Int
    /// Corners counterclockwise from outside; `w` is -1 for a triangle.
    let faces: SculptArray<SIMD4<Int32>>
    /// Material part of each face, or empty when all are 0.
    let parts: SculptArray<UInt16>
    /// Four texture coordinates per face, or empty.
    let uvs: SculptArray<V2>

    /// `ring[ringStart[v]..<ringStart[v + 1]]` are the neighbors of a vertex,
    /// counterclockwise. On an open border the first and last are the border's own.
    let ringStart, ring: SculptArray<Int32>
    /// The face between a neighbor and the next, aligned with `ring`; -1 after a border's last.
    let spokes: SculptArray<Int32>

    var pageCount: Int { SculptPages<V4>.pageCount(vertexCount) }
    /// Faces owned by page `p`: `pageFaces[p]..<pageFaces[p + 1]`.
    let pageFaces: SculptArray<Int32>
    /// Vertices of a page's faces that live in other pages.
    let foreignStart, foreign: SculptArray<Int32>
    /// Pages that share an edge or a face with a page, ascending.
    let adjacentStart, adjacent: SculptArray<Int32>

    /// Rounding units for order-free sums of positions and of corner areas.
    let positionSnap, areaSnap: Double
    /// Mean edge length when the surface was built.
    let edgeLength: Float
    let digest: StackDigest

    private let lock = NSLock()
    private var cachedLayout: SculptLayout?
    private var cachedShells: [Int32]?

    /// Shared empty topology stored on a `Sculpt` while dynamic topology owns its connectivity.
    static let empty = SculptTopology(empty: ())

    private init(empty: Void) {
        vertexCount = 0
        faceCount = 0
        triangleCount = 0
        faces = SculptArray([])
        parts = SculptArray([])
        uvs = SculptArray([])
        ringStart = SculptArray([0])
        ring = SculptArray([])
        spokes = SculptArray([])
        pageFaces = SculptArray([0])
        foreignStart = SculptArray([0])
        foreign = SculptArray([])
        adjacentStart = SculptArray([0])
        adjacent = SculptArray([])
        positionSnap = SculptSum.snap(unit: 0x1p-42)
        areaSnap = SculptSum.snap(unit: 0x1p-40)
        edgeLength = 0
        digest = StackDigest()
    }

    /// Takes vertices already in page order and faces already sorted by lowest vertex.
    init(positions: SculptPages<V4>, faces list: [SIMD4<Int32>], parts: [UInt16], uvs: [V2]) throws {
        let n = positions.count, m = list.count
        vertexCount = n
        faceCount = m
        triangleCount = list.reduce(0) { $0 + ($1.w < 0 ? 1 : 2) }
        faces = SculptArray(list)
        self.parts = SculptArray(parts.contains { $0 != 0 } ? parts : [])
        self.uvs = SculptArray(uvs.contains { $0 != .zero } ? uvs : [])

        // Corners around each vertex, then each ring put in order by following shared neighbors.
        var start = [Int32](repeating: 0, count: n + 1)
        for f in list {
            start[Int(f.x) + 1] += 1
            start[Int(f.y) + 1] += 1
            start[Int(f.z) + 1] += 1
            if f.w >= 0 { start[Int(f.w) + 1] += 1 }
        }
        for v in 0..<n { start[v + 1] += start[v] }
        // (next, previous, face) of every corner, grouped by its vertex.
        let corners = SculptArray<SIMD4<Int32>>(count: Int(start[n]), .zero)
        var cursor = start
        for (f, c) in list.enumerated() {
            let count = c.w < 0 ? 3 : 4
            for k in 0..<count {
                let v = Int(c[k])
                corners.base[Int(cursor[v])] = SIMD4(c[(k + 1) % count], c[(k + count - 1) % count], Int32(f), 0)
                cursor[v] += 1
            }
        }
        let offsets = SculptArray(start)
        // First pass: order each fan in place and learn whether it is open. 0 closed, 1 open, 2 broken.
        let kind = SculptArray<UInt8>(count: n, 0)
        sculptParallel((n + 1023) / 1024, grain: 8) { block in
            for v in (block * 1024)..<min(n, (block + 1) * 1024) {
                let from = Int(offsets[v]), count = Int(offsets[v + 1]) - from
                kind.base[v] = count == 0 ? 2 : Self.order(corners.base + from, count)
            }
        }
        for v in 0..<n where kind[v] == 2 {
            let p = positions[v]
            throw ModelingError("The surface is not a clean skin at (\(p.x), \(p.y), \(p.z)): an edge joins more than two faces, "
                + "two faces wind opposite ways, or separate pieces meet in one point. Repair it first")
        }
        var ringOffsets = start
        var extra: Int32 = 0
        for v in 0..<n {
            ringOffsets[v] += extra
            if kind[v] == 1 { extra += 1 }
        }
        ringOffsets[n] += extra
        let ringStart = SculptArray(ringOffsets), total = Int(ringOffsets[n])
        let ring = SculptArray<Int32>(count: total, 0), spokes = SculptArray<Int32>(count: total, -1)
        sculptParallel((n + 1023) / 1024, grain: 8) { block in
            for v in (block * 1024)..<min(n, (block + 1) * 1024) {
                let from = Int(offsets[v]), count = Int(offsets[v + 1]) - from, to = Int(ringStart[v])
                for k in 0..<count {
                    ring.base[to + k] = corners[from + k].x
                    spokes.base[to + k] = corners[from + k].z
                }
                if kind[v] == 1 { ring.base[to + count] = corners[from + count - 1].y }
            }
        }
        (self.ringStart, self.ring, self.spokes) = (ringStart, ring, spokes)

        let pages = SculptPages<V4>.pageCount(n), shift = SculptPages<V4>.shift
        var owned = [Int32](repeating: 0, count: pages + 1)
        for f in list { owned[Int(Self.lowest(f)) >> shift + 1] += 1 }
        for p in 0..<pages { owned[p + 1] += owned[p] }
        pageFaces = SculptArray(owned)
        let faces = faces, pageFaces = pageFaces
        let borders = formParallelMap(pages, threads: SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount) { p -> ([Int32], [Int32]) in
            var outside: [Int32] = [], near: [Int32] = []
            for f in Int(pageFaces[p])..<Int(pageFaces[p + 1]) {
                let c = faces[f]
                for k in 0..<4 where c[k] >= 0 && Int(c[k]) >> shift != p { outside.append(c[k]) }
            }
            for v in (p << shift)..<min(n, (p + 1) << shift) {
                for i in Int(ringStart[v])..<Int(ringStart[v + 1]) {
                    if Int(ring[i]) >> shift != p { near.append(ring[i] >> Int32(shift)) }
                    // The far corner of a quad is no neighbor, but the face's box reads this vertex,
                    // and so does that corner's normal when only two faces meet there.
                    let f = Int(spokes[i])
                    if f >= 0 {
                        let c = faces[f]
                        for k in 0..<4 where c[k] >= 0 && Int(c[k]) >> shift != p { near.append(c[k] >> Int32(shift)) }
                    }
                }
            }
            return (Self.unique(&outside), Self.unique(&near))
        }
        (foreignStart, foreign) = Self.packed(borders.map(\.0))
        (adjacentStart, adjacent) = Self.packed(borders.map(\.1))

        var span: Float = 0, edges = 0.0, counted = 0
        for v in 0..<n {
            let p = positions[v]
            span = max(span, abs(p.x), abs(p.y), abs(p.z))
            for i in Int(ringStart[v])..<Int(ringStart[v + 1]) where ring[i] > v {
                let d = D3(positions[Int(ring[i])].xyz) - D3(p.xyz)
                edges += (d * d).sum().squareRoot()
                counted += 1
            }
        }
        let mean = counted > 0 ? edges / Double(counted) : 1
        edgeLength = Float(mean)
        // Whole powers of two, so the grid is the same wherever it is computed.
        func power(_ x: Double) -> Double { x > 0 && x.isFinite ? Double(sign: .plus, exponent: x.exponent + 1, significand: 1) : 1 }
        positionSnap = SculptSum.snap(unit: power(Double(span)) * 0x1p-42)
        areaSnap = SculptSum.snap(unit: power(mean * mean) * 0x1p-40)

        var digest = StackDigest()
        digest.mix(n)
        digest.mix(m)
        digest.mix(SculptDigest.of(faces.bytes))
        digest.mix(SculptDigest.of(self.parts.bytes))
        digest.mix(SculptDigest.of(self.uvs.bytes))
        self.digest = digest
    }

    static func lowest(_ f: SIMD4<Int32>) -> Int32 { min(f.x, f.y, f.w < 0 ? f.z : min(f.z, f.w)) }

    private static func unique(_ list: inout [Int32]) -> [Int32] {
        list.sort()
        var result: [Int32] = []
        for x in list where x != result.last { result.append(x) }
        return result
    }

    private static func packed(_ lists: [[Int32]]) -> (SculptArray<Int32>, SculptArray<Int32>) {
        var start: [Int32] = [0]
        start.reserveCapacity(lists.count + 1)
        for list in lists { start.append(start[start.count - 1] + Int32(list.count)) }
        return (SculptArray(start), SculptArray(lists.flatMap { $0 }))
    }

    /// Put the corners of one vertex in fan order: each corner's previous
    /// vertex is the next corner's next. Returns 0 for a closed fan, 1 for an
    /// open one and 2 when the corners do not form a single fan.
    private static func order(_ c: UnsafeMutablePointer<SIMD4<Int32>>, _ count: Int) -> UInt8 {
        guard count > 64 else {
            // An open fan begins where no other corner leads in.
            var first = -1
            for i in 0..<count {
                var fed = false
                for j in 0..<count where j != i {
                    if c[j].x == c[i].x || c[j].y == c[i].y { return 2 }
                    if c[j].y == c[i].x { fed = true }
                }
                if !fed, c[i].x != c[i].y || count > 1 {
                    guard first < 0 else { return 2 }
                    first = i
                }
            }
            if first > 0 { swap(c, 0, first) }
            for i in 1..<max(1, count) {
                var next = i
                while next < count, c[next].x != c[i - 1].y { next += 1 }
                guard next < count else { return 2 }
                if next != i { swap(c, i, next) }
            }
            return first < 0 ? 0 : 1
        }
        // The hub of a large fan, such as the pole of a fine sphere.
        var byNext: [Int32: Int] = [:], previous = Set<Int32>()
        for i in 0..<count {
            guard byNext.updateValue(i, forKey: c[i].x) == nil, previous.insert(c[i].y).inserted else { return 2 }
        }
        let starts = (0..<count).filter { !previous.contains(c[$0].x) }
        guard starts.count < 2 else { return 2 }
        var ordered: [SIMD4<Int32>] = [], at: Int? = starts.first ?? 0
        while let i = at, ordered.count < count {
            ordered.append(c[i])
            at = byNext[c[i].y]
        }
        guard ordered.count == count, (at == nil) == !starts.isEmpty else { return 2 }
        for i in 0..<count { c[i] = ordered[i] }
        return starts.isEmpty ? 0 : 1
    }

    private static func swap(_ c: UnsafeMutablePointer<SIMD4<Int32>>, _ a: Int, _ b: Int) {
        let t = c[a]
        c[a] = c[b]
        c[b] = t
    }

    @inline(__always) func neighbors(_ v: Int) -> Range<Int> { Int(ringStart[v])..<Int(ringStart[v + 1]) }
    /// Whether a vertex lies on an open border.
    @inline(__always) func isBorder(_ v: Int) -> Bool { spokes[Int(ringStart[v + 1]) - 1] < 0 }

    /// The shell of every vertex, numbered by each shell's lowest vertex.
    var shells: [Int32] {
        lock.lock()
        defer { lock.unlock() }
        if let cachedShells { return cachedShells }
        var shell = [Int32](repeating: -1, count: vertexCount), count: Int32 = 0, stack: [Int32] = []
        for seed in 0..<vertexCount where shell[seed] < 0 {
            shell[seed] = count
            stack.append(Int32(seed))
            while let v = stack.popLast() {
                for i in neighbors(Int(v)) where shell[Int(ring[i])] < 0 {
                    shell[Int(ring[i])] = count
                    stack.append(ring[i])
                }
            }
            count += 1
        }
        cachedShells = shell
        return shell
    }

    /// How render vertices map to the sculpt's own; see `SculptLayout`.
    var layout: SculptLayout {
        lock.lock()
        defer { lock.unlock() }
        if let cachedLayout { return cachedLayout }
        let layout = SculptLayout(self)
        cachedLayout = layout
        return layout
    }
}

/// The render mesh of a sculpt: which vertex each render vertex copies, its
/// texture coordinate, and the triangles. Render vertex `v` below the vertex
/// count is sculpt vertex `v`; the copies that seams and part borders need
/// follow, in order of the vertex they copy, so one page's copies are one run.
final class SculptLayout: @unchecked Sendable {
    /// Sculpt vertex of each extra render vertex, ascending.
    let extras: [Int32]
    let uvs: [V2]
    let indices: [UInt32]
    /// A byte a triangle saying which of its sides are edges of its face, as `Mesh.Topology.polygonEdges`.
    let sides: [UInt8]
    /// First triangle of each face, and one past the last triangle at the end.
    let faceTriangles: [Int32]
    /// Extra copies of page `p`'s vertices: `extraStart[p]..<extraStart[p + 1]`, counted from the first extra.
    let extraStart: [Int]
    private let lock = NSLock()
    private var template: Mesh?

    fileprivate init(_ t: SculptTopology) {
        let n = t.vertexCount, hasUV = t.uvs.count > 0, hasParts = t.parts.count > 0
        var index = [UInt32](repeating: 0, count: hasUV || hasParts ? 4 * t.faceCount : 0)
        var extras: [Int32] = [], coordinates = [V2](repeating: .zero, count: n), more: [V2] = []
        if hasUV || hasParts {
            // Walk vertices in order so the copies come out grouped by vertex.
            var seen: [(uv: V2, part: UInt16, index: UInt32)] = []
            for v in 0..<n {
                seen.removeAll(keepingCapacity: true)
                for i in t.neighbors(v) where t.spokes[i] >= 0 {
                    let f = Int(t.spokes[i]), c = t.faces[f]
                    let k = c.x == v ? 0 : c.y == v ? 1 : c.z == v ? 2 : 3
                    let uv = hasUV ? t.uvs[4 * f + k] : .zero, part = hasParts ? t.parts[f] : 0
                    if let match = seen.first(where: { $0.uv == uv && $0.part == part }) { index[4 * f + k] = match.index; continue }
                    let slot: UInt32
                    if seen.isEmpty {
                        slot = UInt32(v)
                        coordinates[v] = uv
                    } else {
                        slot = UInt32(n + extras.count)
                        extras.append(Int32(v))
                        more.append(uv)
                    }
                    seen.append((uv, part, slot))
                    index[4 * f + k] = slot
                }
            }
        }
        var triangles: [UInt32] = [], sides: [UInt8] = [], first = [Int32](repeating: 0, count: t.faceCount + 1)
        triangles.reserveCapacity(6 * t.faceCount)
        sides.reserveCapacity(2 * t.faceCount)
        for f in 0..<t.faceCount {
            first[f] = Int32(sides.count)
            let c = t.faces[f], plain = index.isEmpty
            let a = plain ? UInt32(c.x) : index[4 * f], b = plain ? UInt32(c.y) : index[4 * f + 1]
            let d = plain ? UInt32(c.z) : index[4 * f + 2]
            triangles.append(a)
            triangles.append(b)
            triangles.append(d)
            sides.append(c.w >= 0 ? 3 : 7)
            if c.w >= 0 {
                triangles.append(a)
                triangles.append(d)
                triangles.append(plain ? UInt32(c.w) : index[4 * f + 3])
                sides.append(6)
            }
        }
        first[t.faceCount] = Int32(sides.count)
        (self.sides, faceTriangles) = (sides, first)
        var start = [Int](repeating: 0, count: t.pageCount + 1)
        for v in extras { start[Int(v) >> SculptPages<V4>.shift + 1] += 1 }
        for p in 0..<t.pageCount { start[p + 1] += start[p] }
        (self.extras, uvs, indices, extraStart) = (extras, coordinates + more, triangles, start)
    }

    /// A mesh of these triangles. All of them share one index buffer.
    func mesh(_ vertices: [Vertex]) -> Mesh {
        lock.lock()
        defer { lock.unlock() }
        if let template { return Mesh(deforming: template, vertices: vertices) }
        let mesh = Mesh(vertices: vertices, indices: indices, strandColumns: 0, polygonEdges: sides)
        template = mesh
        return mesh
    }
}

/// Content keys of raw blocks, hashed in fixed pieces so that large ones use every core.
enum SculptDigest {
    static func of(_ bytes: UnsafeRawBufferPointer) -> StackDigest {
        let piece = 1 << 16, count = (bytes.count + piece - 1) / piece
        nonisolated(unsafe) let raw = bytes
        let parts = formParallelMap(count, threads: count > 4 ? ProcessInfo.processInfo.activeProcessorCount : 1) { i in
            words(UnsafeRawBufferPointer(rebasing: raw[(i * piece)..<min(raw.count, (i + 1) * piece)]))
        }
        var digest = StackDigest()
        digest.mix(bytes.count)
        for part in parts { digest.mix(part) }
        return digest
    }

    /// One block, read as little-endian words.
    static func words(_ bytes: UnsafeRawBufferPointer) -> StackDigest {
        var digest = StackDigest()
        let whole = bytes.count & ~7
        var i = 0
        while i < whole {
            digest.mix(UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt64.self)))
            i += 8
        }
        var last: UInt64 = 0
        while i < bytes.count {
            last = last << 8 | UInt64(bytes[i])
            i += 1
        }
        digest.mix(last)
        return digest
    }
}

extension V4 {
    @inline(__always) var xyz: V3 { V3(x, y, z) }
}
