import Foundation

/// Plain arrays that describe a surface before it becomes a sculpt.
struct SculptParts {
    var positions: [V4] = []
    var faces: [SIMD4<Int32>] = []
    var parts: [UInt16] = []
    /// Four per face, or empty.
    var uvs: [V2] = []
    var groups: [Int32] = []
    var base: [V4] = []
}

extension Sculpt {
    /// Build from polygons. Faces with more than four corners are cut into
    /// triangles. Creases and sharp edges do not carry over.
    public init(_ mesh: PolyMesh) throws { self = try Sculpt.build(mesh).sculpt }

    /// The same, with the vertex of `mesh` that each sculpt vertex came from.
    public static func build(_ mesh: PolyMesh) throws -> (sculpt: Sculpt, vertices: [Int]) { try build(parts(mesh).list) }

    /// The faces of `mesh` as a sculpt's, and where the faces made from each of its faces start.
    static func parts(_ mesh: PolyMesh) -> (list: SculptParts, start: [Int]) {
        var list = SculptParts()
        var start = [0]
        start.reserveCapacity(mesh.faceCount + 1)
        for f in 0..<mesh.faceCount {
            let sides = mesh.face(f).count
            start.append(start[f] + (sides <= 4 ? 1 : sides - 2))
        }
        let total = start[mesh.faceCount], textured = mesh.uvs.contains { $0 != .zero }
        list.faces = [SIMD4<Int32>](repeating: .zero, count: total)
        list.parts = [UInt16](repeating: 0, count: total)
        list.uvs = [V2](repeating: .zero, count: textured ? 4 * total : 0)
        list.faces.withUnsafeMutableBufferPointer { faces in
            list.parts.withUnsafeMutableBufferPointer { parts in
                list.uvs.withUnsafeMutableBufferPointer { uvs in
                    nonisolated(unsafe) let faces = faces, parts = parts, uvs = uvs
                    let start = start
                    sculptParallel((mesh.faceCount + 1023) / 1024, grain: 8) { block in
                        for f in (block * 1024)..<min(mesh.faceCount, (block + 1) * 1024) {
                            let range = mesh.face(f), first = range.lowerBound
                            func put(_ slot: Int, _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
                                faces[slot] = SIMD4(Int32(mesh.corners[a]), Int32(mesh.corners[b]), Int32(mesh.corners[c]), d < 0 ? -1 : Int32(mesh.corners[d]))
                                parts[slot] = UInt16(mesh.parts[f])
                                guard textured else { return }
                                uvs[4 * slot] = mesh.uvs[a]
                                uvs[4 * slot + 1] = mesh.uvs[b]
                                uvs[4 * slot + 2] = mesh.uvs[c]
                                if d >= 0 { uvs[4 * slot + 3] = mesh.uvs[d] }
                            }
                            if range.count == 3 { put(start[f], first, first + 1, first + 2, -1); continue }
                            if range.count == 4 { put(start[f], first, first + 1, first + 2, first + 3); continue }
                            var corner: [Int] = []
                            // A vertex with only two faces: cutting its ear off in both would make the
                            // same triangle twice, back to back. The later face fans out from it instead.
                            let pinned = range.first { h in
                                let g = mesh.twins[mesh.prev(h)]
                                guard g >= 0, mesh.twins[mesh.prev(g)] == h else { return false }
                                let other = mesh.cornerFaces[g], sides = mesh.face(other).count
                                return sides == 3 || (sides > 4 && other < f)
                            }
                            if let pinned {
                                var a = mesh.next(pinned)
                                for _ in 0..<(range.count - 2) {
                                    let b = mesh.next(a)
                                    corner += [pinned, a, b]
                                    a = b
                                }
                            } else {
                                mesh.triangulate(f, normal: mesh.faceNormal(f)) { corner.append($0) }
                            }
                            for t in 0..<(corner.count / 3) { put(start[f] + t, corner[3 * t], corner[3 * t + 1], corner[3 * t + 2], -1) }
                        }
                    }
                }
            }
        }
        list.positions = mesh.positions.map { V4($0, 0) }
        return (list, start)
    }

    /// Build from a render mesh. Coincident vertices weld within a millionth
    /// of the mesh's extent, texture seams survive, and triangles that
    /// collapse are dropped. Points where separate fans touch are split.
    public init(_ mesh: Mesh, part: Int = 0) throws { self = try Sculpt.build([(mesh, part)]) }

    /// Several meshes as one sculpt, each with its own part number. Only vertices of the same mesh weld.
    public static func build(_ meshes: [(mesh: Mesh, part: Int)]) throws -> Sculpt {
        var list = SculptParts()
        for (mesh, part) in meshes {
            guard (0...65535).contains(part) else { throw ModelingError("A part number must be 0...65535") }
            let weld = mesh.welded(), offset = Int32(list.positions.count)
            let source = mesh.vertices, index = mesh.indices
            let corners = weld.vertices
            var kept = 0
            for t in stride(from: 0, to: index.count, by: 3) {
                let r = (Int(index[t]), Int(index[t + 1]), Int(index[t + 2]))
                let a = corners[r.0], b = corners[r.1], c = corners[r.2]
                guard a != b, b != c, c != a else { continue }
                list.faces.append(SIMD4(a + offset, b + offset, c + offset, -1))
                list.uvs.append(source[r.0].uv)
                list.uvs.append(source[r.1].uv)
                list.uvs.append(source[r.2].uv)
                list.uvs.append(.zero)
                kept += 1
            }
            list.parts += [UInt16](repeating: UInt16(part), count: kept)
            list.positions += weld.positions.map { V4($0, 0) }
        }
        list.splitFans()
        return try build(list).sculpt
    }

    /// Number vertices and faces patch by patch, then index them.
    static func build(_ list: SculptParts) throws -> (sculpt: Sculpt, vertices: [Int]) {
        guard !list.faces.isEmpty else { throw ModelingError("A sculpt needs at least one face") }
        guard list.positions.allSatisfy({ PolyBuilder.valid($0.xyz) }) else {
            throw ModelingError("Positions must be finite and within ±1000000 meters")
        }
        guard list.uvs.allSatisfy({ abs($0.x) <= 1e6 && abs($0.y) <= 1e6 }) else { throw ModelingError("UVs must be finite and within ±1000000") }
        // Vertices without a face would have no neighbors and no normal.
        var used = [Bool](repeating: false, count: list.positions.count)
        for c in list.faces { for k in 0..<4 where c[k] >= 0 { used[Int(c[k])] = true } }
        let keep = used.indices.filter { used[$0] }
        guard keep.count <= maximumVertices, list.faces.count <= 2 * maximumVertices else {
            throw ModelingError("A sculpt holds at most \(maximumVertices) vertices; this has \(keep.count)")
        }
        let order = SculptOrder.patches(keep, list.positions)
        var slot = [Int32](repeating: -1, count: list.positions.count)
        for (i, v) in order.enumerated() { slot[v] = Int32(i) }
        // Counting sort by lowest vertex, stable so that it is the same everywhere.
        var renamed = [SIMD4<Int32>](repeating: .zero, count: list.faces.count), at = [Int32](repeating: 0, count: order.count + 1)
        for (f, c) in list.faces.enumerated() {
            let n = SIMD4(slot[Int(c.x)], slot[Int(c.y)], slot[Int(c.z)], c.w < 0 ? -1 : slot[Int(c.w)])
            renamed[f] = n
            at[Int(SculptTopology.lowest(n)) + 1] += 1
        }
        for v in 0..<order.count { at[v + 1] += at[v] }
        var place = [Int](repeating: 0, count: renamed.count), faces = renamed
        for (f, c) in renamed.enumerated() {
            let v = Int(SculptTopology.lowest(c))
            place[f] = Int(at[v])
            at[v] += 1
            faces[place[f]] = c
        }
        func sorted<T>(_ values: [T], _ width: Int) -> [T] {
            guard !values.isEmpty else { return [] }
            var result = values
            for f in place.indices { for k in 0..<width { result[width * place[f] + k] = values[width * f + k] } }
            return result
        }
        let positions = list.positions, base = list.base, groups = sorted(list.groups, 1)
        let vertices = SculptPages(count: order.count, padding: V4.zero) { positions[order[$0]] }
        let topology = try SculptTopology(positions: vertices, faces: faces, parts: sorted(list.parts, 1), uvs: sorted(list.uvs, 4))
        let sculpt = Sculpt(topology: topology, vertices: vertices,
                            groups: groups.isEmpty ? SculptPages(count: faces.count, repeating: Int32(0)) : SculptPages(count: faces.count, padding: 0) { groups[$0] },
                            base: base.isEmpty ? nil : SculptPages(count: order.count, padding: V4.zero) { base[order[$0]] })
        return (sculpt, order)
    }

    // MARK: Going back

    /// The surface as editable polygons, vertices and faces in the sculpt's
    /// own order. Masks and groups do not carry over.
    public func polyMesh() throws -> PolyMesh {
        if dynamic != nil { return try compacted().polyMesh() }
        guard triangleCount <= PolyMesh.maximumTriangles else {
            throw ModelingError("The sculpt has \(triangleCount) triangles; polygon edits take at most \(PolyMesh.maximumTriangles). Decimate it first")
        }
        let t = topology, m = faceCount
        var start = [Int](), corners = [Int](), uvs = [V2](), cornerFaces = [Int]()
        start.reserveCapacity(m + 1)
        corners.reserveCapacity(4 * m)
        uvs.reserveCapacity(4 * m)
        cornerFaces.reserveCapacity(4 * m)
        start.append(0)
        for f in 0..<m {
            let c = t.faces[f]
            for k in 0..<(c.w < 0 ? 3 : 4) {
                corners.append(Int(c[k]))
                uvs.append(hasUVs ? t.uvs[4 * f + k] : .zero)
                cornerFaces.append(f)
            }
            start.append(corners.count)
        }
        /// The half-edge of face `f` that leaves vertex `v`.
        func leaving(_ v: Int32, _ f: Int32) -> Int {
            let c = t.faces[Int(f)]
            return start[Int(f)] + (c.x == v ? 0 : c.y == v ? 1 : c.z == v ? 2 : 3)
        }
        var twins = [Int](repeating: -1, count: corners.count), vertexCorners = [Int](repeating: -1, count: vertexCount)
        for v in 0..<vertexCount {
            let r = t.neighbors(v), open = t.isBorder(v)
            vertexCorners[v] = leaving(Int32(v), t.spokes[r.lowerBound])
            for i in r where t.spokes[i] >= 0 {
                // The half-edge to neighbor i belongs to the face after it; the one back belongs to the face before it.
                guard i > r.lowerBound || !open else { continue }
                let before = t.spokes[i > r.lowerBound ? i - 1 : r.upperBound - 1]
                twins[leaving(Int32(v), t.spokes[i])] = leaving(t.ring[i], before)
            }
        }
        var edges = [Int](repeating: -1, count: corners.count), edgeCorners: [Int] = []
        for h in corners.indices where edges[h] < 0 {
            edges[h] = edgeCorners.count
            if twins[h] >= 0 { edges[twins[h]] = edgeCorners.count }
            edgeCorners.append(h)
        }
        return PolyMesh(positions: positions, faceStart: start, corners: corners, uvs: uvs, parts: (0..<m).map(part),
                        creases: [Float](repeating: 0, count: edgeCorners.count), sharp: [Bool](repeating: false, count: edgeCorners.count),
                        seams: [Bool](repeating: false, count: edgeCorners.count),
                        twins: twins, cornerFaces: cornerFaces, edges: edges, edgeCorners: edgeCorners, vertexCorners: vertexCorners)
    }

    /// The surface as triangles with smooth normals. Vertex `v` of the mesh is
    /// vertex `v` of the sculpt; copies for texture seams and part borders
    /// follow after `vertexCount`. Every mesh of one sculpt shares its triangles.
    public func mesh() -> Mesh {
        if let d = dynamic {
            let n = d.vertexSlotCount, m = d.faceSlotCount
            let verts = meshVertices(0..<n)
            var indices = [UInt32](repeating: 0, count: 3 * m)
            let ft = d.faces.table
            indices.withUnsafeMutableBufferPointer { buf in
                nonisolated(unsafe) let out = buf.baseAddress!
                for p in 0..<d.facePageCount {
                    let r = d.faces.range(p), page = ft[p]
                    for i in 0..<r.count {
                        let t = page[i], at = 3 * (r.lowerBound + i)
                        if t.x >= 0 {
                            out[at] = UInt32(t.x); out[at + 1] = UInt32(t.y); out[at + 2] = UInt32(t.z)
                        }
                    }
                }
            }
            return Mesh(vertices: verts, indices: indices, strandColumns: 0, polygonEdges: [UInt8](repeating: 7, count: m))
        }
        let layout = topology.layout
        return layout.mesh(meshVertices(0..<(vertexCount + layout.extras.count)))
    }

    /// Vertices of `mesh()` in one range, as `SculptUpdate.meshRanges` lists them.
    public func meshVertices(_ range: Range<Int>) -> [Vertex] {
        if dynamic != nil {
            let view = view
            return [Vertex](unsafeUninitializedCapacity: range.count) { buffer, done in
                nonisolated(unsafe) let out = buffer.baseAddress!
                sculptParallel((range.count + 4095) / 4096, grain: 4) { block in
                    for i in (block * 4096)..<min(range.count, (block + 1) * 4096) {
                        let v = range.lowerBound + i
                        let p = view.position(v)
                        let n = view.isAlive(v) ? view.normal(v) : V3(0, 1, 0)
                        (out + i).initialize(to: Vertex(position: p, normal: n, uv: .zero))
                    }
                }
                done = range.count
            }
        }
        let layout = topology.layout, view = view, n = vertexCount
        return [Vertex](unsafeUninitializedCapacity: range.count) { buffer, done in
            nonisolated(unsafe) let out = buffer.baseAddress
            sculptParallel((range.count + 4095) / 4096, grain: 4) { block in
                for i in (block * 4096)..<min(range.count, (block + 1) * 4096) {
                    let r = range.lowerBound + i, v = r < n ? r : Int(layout.extras[r - n])
                    (out! + i).initialize(to: Vertex(position: view.position(v), normal: view.normal(v), uv: layout.uvs[r]))
                }
            }
            done = range.count
        }
    }
}

extension SculptParts {
    /// Give each separate fan of faces around a shared point its own vertex.
    mutating func splitFans() {
        let n = positions.count
        var start = [Int32](repeating: 0, count: n + 1)
        for c in faces { for k in 0..<4 where c[k] >= 0 { start[Int(c[k]) + 1] += 1 } }
        for v in 0..<n { start[v + 1] += start[v] }
        var around = [Int32](repeating: 0, count: Int(start[n])), cursor = start
        for (f, c) in faces.enumerated() {
            for k in 0..<4 where c[k] >= 0 {
                around[Int(cursor[Int(c[k])])] = Int32(f)
                cursor[Int(c[k])] += 1
            }
        }
        func ends(_ f: Int32, _ v: Int32) -> (Int32, Int32) {
            let c = faces[Int(f)], count = c.w < 0 ? 3 : 4
            let k = (0..<count).first { c[$0] == v }!
            return (c[(k + 1) % count], c[(k + count - 1) % count])
        }
        for v in 0..<n {
            let list = Array(around[Int(start[v])..<Int(start[v + 1])])
            // Counting is enough for nearly every vertex: one fan has as many links as faces, or one fewer.
            guard list.count > 1 else { continue }
            let spokes = list.map { ends($0, Int32(v)) }
            var label = Array(list.indices)
            func root(_ i: Int) -> Int {
                var i = i
                while label[i] != i { i = label[i] }
                return i
            }
            var leading: [Int32: Int] = [:]
            if list.count > 16 { for (i, s) in spokes.enumerated() { leading[s.0] = i } }
            for (i, s) in spokes.enumerated() {
                guard let j = list.count > 16 ? leading[s.1] : spokes.firstIndex(where: { $0.0 == s.1 }) else { continue }
                let a = root(i), b = root(j)
                if a != b { label[max(a, b)] = min(a, b) }
            }
            var copy: [Int: Int32] = [0: Int32(v)]
            for i in list.indices {
                let r = root(i)
                if copy[r] == nil {
                    copy[r] = Int32(positions.count)
                    positions.append(positions[v])
                    if !base.isEmpty { base.append(base[v]) }
                }
                let name = copy[r]!
                guard name != v else { continue }
                var c = faces[Int(list[i])]
                for k in 0..<4 where c[k] == v { c[k] = name }
                faces[Int(list[i])] = c
            }
        }
    }
}

extension Mesh {
    /// One number per vertex, shared by vertices at the same place to within
    /// a millionth of the mesh's extent, and the position of each number.
    func welded() -> (vertices: [Int32], positions: [V3]) {
        let (low, high) = bounds
        let tolerance = max(1e-9, 1e-6 * max(high.x - low.x, high.y - low.y, high.z - low.z))
        let cell = Double(tolerance) * 2, n = vertices.count
        var capacity = 16
        while capacity < 2 * n { capacity *= 2 }
        // Open addressing by cell; every point of a cell is a chain from its slot.
        var heads = [Int32](repeating: -1, count: capacity), keys = [SIMD3<Int64>](repeating: .zero, count: capacity)
        var next: [Int32] = [], points: [V3] = [], result = [Int32](repeating: 0, count: n)
        next.reserveCapacity(n)
        points.reserveCapacity(n)
        func find(_ key: SIMD3<Int64>) -> Int {
            var hash = UInt64(bitPattern: key.x &* 0x9E37_79B9_7F4A_7C1 &+ key.y &* 0x1F12_3BB5_159A_55E5 &+ key.z &* 0x5851_F42D_4C95_7F2D)
            hash ^= hash >> 31
            var slot = Int(truncatingIfNeeded: hash) & (capacity - 1)
            while heads[slot] >= 0, keys[slot] != key { slot = (slot + 1) & (capacity - 1) }
            return slot
        }
        for (i, vertex) in vertices.enumerated() {
            let p = vertex.position, q = D3(p) / cell
            let home = SIMD3(Int64(q.x.rounded(.down)), Int64(q.y.rounded(.down)), Int64(q.z.rounded(.down)))
            // Only cells within reach: usually the point's own and at most one more per axis.
            var match = Int32.max
            func side(_ x: Double) -> ClosedRange<Int64> { x - x.rounded(.down) < 0.5 ? -1...0 : 0...1 }
            for dx in side(q.x) { for dy in side(q.y) { for dz in side(q.z) {
                var j = heads[find(home &+ SIMD3(dx, dy, dz))]
                while j >= 0 {
                    if j < match, length(points[Int(j)] - p) <= tolerance { match = j }
                    j = next[Int(j)]
                }
            } } }
            if match == .max {
                match = Int32(points.count)
                let slot = find(home)
                points.append(p)
                next.append(heads[slot])
                heads[slot] = match
                keys[slot] = home
            }
            result[i] = match
        }
        return (result, points)
    }
}

/// Numbers points so that each run of a page is a compact patch, and each
/// half of the pages is one side of a plane through the points.
enum SculptOrder {
    static func patches(_ list: [Int], _ positions: [V4]) -> [Int] {
        let size = SculptPages<V4>.size, n = list.count
        var items = list.map { V4(positions[$0].xyz, Float(bitPattern: UInt32($0))) }
        var span = size
        while span < n { span *= 2 }
        items.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let base = buffer.baseAddress!
            while span > size {
                let step = span
                sculptParallel((n + step - 1) / step, grain: 1) { i in
                    let low = i * step, high = min(n, low + step), middle = low + step / 2
                    if middle < high { split(base, low, high, middle) }
                }
                span /= 2
            }
            // Input order inside a page: it is usually coherent already.
            sculptParallel((n + size - 1) / size, grain: 16) { p in
                var page = UnsafeMutableBufferPointer(start: base + p * size, count: min(size, n - p * size))
                page.sort { $0.w.bitPattern < $1.w.bitPattern }
            }
        }
        return items.map { Int($0.w.bitPattern) }
    }

    /// Move the `middle - low` points with the smallest coordinate on the widest axis to the front.
    private static func split(_ p: UnsafeMutablePointer<V4>, _ low: Int, _ high: Int, _ middle: Int) {
        var box = RayBounds()
        for i in low..<high { box.include(p[i].xyz) }
        let d = box.high - box.low, axis = d.x >= d.y && d.x >= d.z ? 0 : d.y >= d.z ? 1 : 2
        // Equal coordinates are settled by index, so no two points tie.
        @inline(__always) func before(_ a: V4, _ b: V4) -> Bool { a[axis] < b[axis] || (a[axis] == b[axis] && a.w.bitPattern < b.w.bitPattern) }
        var lo = low, hi = high - 1, seed: UInt64 = 0x2545_F491_4F6C_DD1D
        while lo < hi {
            var picks = (p[0], p[0], p[0])
            func pick() -> V4 {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return p[lo + Int((seed >> 33) % UInt64(hi - lo + 1))]
            }
            picks = (pick(), pick(), pick())
            if before(picks.1, picks.0) { swap(&picks.0, &picks.1) }
            if before(picks.2, picks.1) { picks.1 = before(picks.2, picks.0) ? picks.0 : picks.2 }
            let pivot = picks.1
            var i = lo, j = hi
            while i <= j {
                while before(p[i], pivot) { i += 1 }
                while before(pivot, p[j]) { j -= 1 }
                if i <= j {
                    let t = p[i]
                    p[i] = p[j]
                    p[j] = t
                    i += 1
                    j -= 1
                }
            }
            if middle <= j { hi = j } else if middle >= i { lo = i } else { return }
        }
    }
}
