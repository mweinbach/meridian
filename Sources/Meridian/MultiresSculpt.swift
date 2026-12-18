import Foundation

/// Packed tangent-space displacement of one subdivided vertex, in metres.
/// Twelve bytes without padding so displacement layers match `Float32 × 3` on disk.
struct MultiresOffset: BitwiseCopyable, Sendable, Equatable {
    var x, y, z: Float

    static let zero = MultiresOffset(x: 0, y: 0, z: 0)
    /// Single immutable zero page shared by every untouched page of every layer.
    static let zeroPage = SculptPages<MultiresOffset>.Page(.zero)

    @inline(__always) var isZero: Bool { x == 0 && y == 0 && z == 0 }
    @inline(__always) var length: Float { (x * x + y * y + z * z).squareRoot() }

    @inline(__always) init(x: Float, y: Float, z: Float) {
        self.x = x == 0 ? 0 : x
        self.y = y == 0 ? 0 : y
        self.z = z == 0 ? 0 : z
    }
}

/// Counts and displacement storage of one subdivision level of a `MultiresSculpt`.
public struct MultiresLevelInfo: Sendable, Equatable, Encodable {
    public let level: Int
    public let vertices: Int
    public let faces: Int
    public let triangles: Int
    /// Pages of `Sculpt.pageSize` vertices holding at least one non-zero displacement (0 at level 0).
    public let nonZeroPages: Int
    public let pageCount: Int
    /// Bytes held by non-zero displacement pages (12 bytes per vertex in each populated page).
    public let displacementBytes: Int
    /// Largest displacement magnitude at this level, in metres.
    public let maxDisplacement: Float
    /// Mean displacement magnitude over all vertices at this level, in metres.
    public let meanDisplacement: Float
}

/// Element counts of a Catmull-Clark level predicted without building its topology.
struct MultiresCounts: Sendable, Equatable {
    /// Used vertices of the surface at this level.
    let vertices: Int
    /// Edges of the Catmull-Clark mesh at this level.
    let edges: Int
    /// Faces of the Catmull-Clark mesh at this level (original polygons at level 0, quads above).
    let faces: Int
    /// Corners of the Catmull-Clark mesh at this level.
    let corners: Int
    /// Faces of the `Sculpt` at this level (n-gons are fanned into triangles at level 0).
    let sculptFaces: Int
    /// Triangles when drawn.
    let triangles: Int
}

@inline(__always) func multiresCross(_ a: D3, _ b: D3) -> D3 {
    D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

@inline(__always) func multiresDot(_ a: D3, _ b: D3) -> Double {
    (a * b).sum()
}

/// An orthonormal right-handed tangent frame on a subdivided surface.
struct MultiresFrame: Sendable {
    let tangent, bitangent, normal: D3

    static let identity = MultiresFrame(tangent: D3(1, 0, 0), bitangent: D3(0, 1, 0), normal: D3(0, 0, 1))

    @inline(__always) func toWorld(_ d: MultiresOffset) -> D3 {
        tangent * Double(d.x) + bitangent * Double(d.y) + normal * Double(d.z)
    }

    @inline(__always) func toLocal(_ delta: D3) -> MultiresOffset {
        MultiresOffset(x: Float(multiresDot(delta, tangent)),
                       y: Float(multiresDot(delta, bitangent)),
                       z: Float(multiresDot(delta, normal)))
    }
}

/// Level-1 quad topology and BFS ordering derived purely from a cage's connectivity.
/// Because vertex indices come from `(orderedQuad, morton(ix, iy))` and never from
/// positions, bending or moving the cage never shifts a vertex number at any level.
final class MultiresBaseGrid: @unchecked Sendable {
    let quadCount: Int
    let vertexCount: Int
    let edgeCount: Int
    /// Corners of each BFS-ordered level-1 quad, in canonical level-1 vertex numbers `0..<vertexCount`.
    let quads: [SIMD4<Int32>]
    /// Opposite half-edge `otherQuad * 4 + otherSide` for each `(q, side)`, or -1 on an open border.
    let quadTwins: [SIMD4<Int32>]
    /// Cage face `0..<cage.faceCount` that produced each BFS-ordered level-1 quad.
    let quadCageFace: [Int32]
    /// Material part per BFS-ordered quad, or empty when all are 0.
    let quadParts: [UInt16]
    /// Four UVs per BFS-ordered quad, or empty when all are zero.
    let quadUVs: [V2]
    /// Decayed crease per `(q, side)` half-edge at level 1, or empty when all are 0.
    let sideCreases: [SIMD4<Float>]
    /// Lowest BFS quad touching each canonical level-1 vertex, and the corner (0...3) inside it.
    let vertexOwner: [Int32]
    let vertexOwnerCorner: [UInt8]
    let hasUVs: Bool
    let hasParts: Bool
    let hasCreases: Bool
    /// Cage vertex count (used only), edge count, and face count.
    let cageUsedCount: Int
    let cageEdgeCount: Int
    let cageFaceCount: Int
    /// Whether `cage` has any face with more than four corners.
    let cageHasNGons: Bool

    init(cage: PolyMesh, cageToSculpt: [Int32], usedCount: Int) {
        let m = cage.faceCount, eCount = cage.edgeCount, cCount = cage.cornerCount
        cageUsedCount = usedCount
        cageEdgeCount = eCount
        cageFaceCount = m
        quadCount = cCount
        vertexCount = usedCount + eCount + m
        edgeCount = 2 * eCount + cCount
        var nGon = false
        for f in 0..<m where cage.face(f).count > 4 { nGon = true; break }
        cageHasNGons = nGon

        let textured = cage.uvs.contains { $0 != .zero }
        let parted = cage.parts.contains { $0 != 0 }
        let creased = cage.creases.contains { $0 > 0 }
        hasUVs = textured
        hasParts = parted
        hasCreases = creased

        // Build raw level-1 quads in cage-corner order (one quad per corner h).
        var rawQuads = [SIMD4<Int32>](repeating: .zero, count: cCount)
        var rawFace = [Int32](repeating: 0, count: cCount)
        var rawParts = parted ? [UInt16](repeating: 0, count: cCount) : []
        var rawUVs = textured ? [V2](repeating: .zero, count: 4 * cCount) : []
        var rawCreases = creased ? [SIMD4<Float>](repeating: .zero, count: cCount) : []
        func decay(_ c: Float) -> Float { c >= 1 ? 1 : max(0, c - 0.1) }

        for f in 0..<m {
            let range = cage.face(f), sides = range.count
            var meanUV = V2.zero
            if textured {
                for h in range { meanUV += cage.uvs[h] }
                meanUV /= Float(sides)
            }
            let faceVert = Int32(usedCount + eCount + f)
            for h in range {
                let p = cage.prev(h), nx = cage.next(h)
                let v = cageToSculpt[cage.corners[h]]
                let eh = Int32(usedCount + cage.edges[h])
                let ep = Int32(usedCount + cage.edges[p])
                rawQuads[h] = SIMD4(v, eh, faceVert, ep)
                rawFace[h] = Int32(f)
                if parted { rawParts[h] = UInt16(cage.parts[f]) }
                if textured {
                    rawUVs[4 * h] = cage.uvs[h]
                    rawUVs[4 * h + 1] = (cage.uvs[h] + cage.uvs[nx]) * 0.5
                    rawUVs[4 * h + 2] = meanUV
                    rawUVs[4 * h + 3] = (cage.uvs[p] + cage.uvs[h]) * 0.5
                }
                if creased {
                    rawCreases[h] = SIMD4(decay(cage.creases[cage.edges[h]]), 0, 0, decay(cage.creases[cage.edges[p]]))
                }
            }
        }

        // Match twin half-edges among raw level-1 quads in O(cCount) via directed edge keys.
        var rawTwins = [SIMD4<Int32>](repeating: SIMD4(repeating: -1), count: cCount)
        var halfEdges: [UInt64: Int32] = [:]
        halfEdges.reserveCapacity(4 * cCount)
        @inline(__always) func key(_ a: Int32, _ b: Int32) -> UInt64 {
            UInt64(UInt32(bitPattern: a)) << 32 | UInt64(UInt32(bitPattern: b))
        }
        for q in 0..<cCount {
            let c = rawQuads[q]
            for s in 0..<4 {
                let a = c[s], b = c[(s + 1) & 3], me = Int32(q * 4 + s)
                if let twin = halfEdges[key(b, a)] {
                    rawTwins[q][s] = twin
                    rawTwins[Int(twin) >> 2][Int(twin) & 3] = me
                } else {
                    halfEdges[key(a, b)] = me
                }
            }
        }

        // Deterministic BFS order of level-1 quads across shared edges (covers all shells).
        var visited = [Bool](repeating: false, count: cCount)
        var order: [Int] = []
        order.reserveCapacity(cCount)
        var head = 0
        for seed in 0..<cCount where !visited[seed] {
            visited[seed] = true
            order.append(seed)
            while head < order.count {
                let q = order[head]
                head += 1
                let t = rawTwins[q]
                for s in 0..<4 where t[s] >= 0 {
                    let oq = Int(t[s]) >> 2
                    if !visited[oq] {
                        visited[oq] = true
                        order.append(oq)
                    }
                }
            }
        }
        var rawToBFS = [Int32](repeating: 0, count: cCount)
        for (bfs, raw) in order.enumerated() { rawToBFS[raw] = Int32(bfs) }

        var quads = [SIMD4<Int32>](repeating: .zero, count: cCount)
        var quadTwins = [SIMD4<Int32>](repeating: SIMD4(repeating: -1), count: cCount)
        var quadCageFace = [Int32](repeating: 0, count: cCount)
        var quadParts = parted ? [UInt16](repeating: 0, count: cCount) : []
        var quadUVs = textured ? [V2](repeating: .zero, count: 4 * cCount) : []
        var sideCreases = creased ? [SIMD4<Float>](repeating: .zero, count: cCount) : []
        for (bfs, raw) in order.enumerated() {
            quads[bfs] = rawQuads[raw]
            var tw = rawTwins[raw]
            for s in 0..<4 where tw[s] >= 0 {
                tw[s] = rawToBFS[Int(tw[s]) >> 2] * 4 + (tw[s] & 3)
            }
            quadTwins[bfs] = tw
            quadCageFace[bfs] = rawFace[raw]
            if parted { quadParts[bfs] = rawParts[raw] }
            if textured {
                for k in 0..<4 { quadUVs[4 * bfs + k] = rawUVs[4 * raw + k] }
            }
            if creased { sideCreases[bfs] = rawCreases[raw] }
        }

        // First BFS quad touching each canonical vertex owns it.
        var owner = [Int32](repeating: -1, count: vertexCount)
        var ownerCorner = [UInt8](repeating: 0, count: vertexCount)
        for q in 0..<cCount {
            let c = quads[q]
            for k in 0..<4 {
                let v = Int(c[k])
                if owner[v] < 0 {
                    owner[v] = Int32(q)
                    ownerCorner[v] = UInt8(k)
                }
            }
        }

        self.quads = quads
        self.quadTwins = quadTwins
        self.quadCageFace = quadCageFace
        self.quadParts = quadParts
        self.quadUVs = quadUVs
        self.sideCreases = sideCreases
        self.vertexOwner = owner
        self.vertexOwnerCorner = ownerCorner
    }

    @inline(__always) func ownsSide(_ q: Int, _ s: Int) -> Bool {
        let tw = quadTwins[q][s]
        if tw < 0 { return true }
        let oq = Int(tw) >> 2, os = Int(tw) & 3
        return q < oq || (q == oq && s < os)
    }

    @inline(__always) func ownsCorner(_ q: Int, _ c: Int) -> Bool {
        let v = Int(quads[q][c])
        return vertexOwner[v] == Int32(q) && vertexOwnerCorner[v] == UInt8(c)
    }

    /// Coordinate `(ix, iy)` along side `s` of a quad of span `span` at parameter `t` in `0...span`.
    @inline(__always) static func sideCoord(_ s: Int, _ t: Int, span: Int) -> (Int, Int) {
        switch s {
        case 0: return (t, 0)
        case 1: return (span, t)
        case 2: return (span - t, span)
        default: return (0, span - t)
        }
    }

    /// Interleave the lower 16 bits of `x` and `y` for compact 2D patch locality inside a quad.
    @inline(__always) static func morton(_ x: Int, _ y: Int) -> UInt32 {
        func split(_ v: UInt32) -> UInt32 {
            var v = v & 0xFFFF
            v = (v | (v << 8)) & 0x00FF_00FF
            v = (v | (v << 4)) & 0x0F0F_0F0F
            v = (v | (v << 2)) & 0x3333_3333
            v = (v | (v << 1)) & 0x5555_5555
            return v
        }
        return split(UInt32(x)) | (split(UInt32(y)) << 1)
    }

    /// Build the `(span + 1) × (span + 1)` vertex index grid for every BFS quad at `level >= 1`.
    func buildGrid(level: Int) -> SculptArray<Int32> {
        let span = 1 << (level - 1), stride = span + 1, cell = stride * stride, qCount = quadCount
        let interior = (span - 1) * (span - 1), sideLen = span - 1
        var ownedBase = [Int32](repeating: 0, count: qCount + 1)
        for q in 0..<qCount {
            var count = interior
            for s in 0..<4 where ownsSide(q, s) { count += sideLen }
            for c in 0..<4 where ownsCorner(q, c) { count += 1 }
            ownedBase[q + 1] = ownedBase[q] + Int32(count)
        }
        let bases = SculptArray(ownedBase)
        let grid = SculptArray<Int32>(count: qCount * cell, -1)
        let me = self

        // Pass 1: assign Morton-ordered indices to every owned slot of every quad.
        sculptParallel((qCount + 63) / 64, grain: 8) { block in
            var list: [(code: UInt32, local: Int)] = []
            list.reserveCapacity(cell)
            for q in (block * 64)..<min(qCount, (block + 1) * 64) {
                list.removeAll(keepingCapacity: true)
                for iy in 0...span {
                    for ix in 0...span {
                        let owned: Bool
                        if ix == 0 && iy == 0 { owned = me.ownsCorner(q, 0) }
                        else if ix == span && iy == 0 { owned = me.ownsCorner(q, 1) }
                        else if ix == span && iy == span { owned = me.ownsCorner(q, 2) }
                        else if ix == 0 && iy == span { owned = me.ownsCorner(q, 3) }
                        else if iy == 0 { owned = me.ownsSide(q, 0) }
                        else if ix == span { owned = me.ownsSide(q, 1) }
                        else if iy == span { owned = me.ownsSide(q, 2) }
                        else if ix == 0 { owned = me.ownsSide(q, 3) }
                        else { owned = true }
                        if owned { list.append((Self.morton(ix, iy), iy * stride + ix)) }
                    }
                }
                list.sort { $0.code < $1.code }
                let first = bases[q], dst = grid.base + q * cell
                for (rank, item) in list.enumerated() { dst[item.local] = first + Int32(rank) }
            }
        }

        // Pass 2: copy shared corner and side indices from each slot's owner quad.
        let cornerIdx = [0, span, span * stride + span, span * stride]
        sculptParallel((qCount + 63) / 64, grain: 8) { block in
            for q in (block * 64)..<min(qCount, (block + 1) * 64) {
                let dst = grid.base + q * cell
                let c = me.quads[q]
                for k in 0..<4 {
                    let v = Int(c[k]), oq = Int(me.vertexOwner[v]), oc = Int(me.vertexOwnerCorner[v])
                    if oq != q || oc != k { dst[cornerIdx[k]] = grid[oq * cell + cornerIdx[oc]] }
                }
                for s in 0..<4 where !me.ownsSide(q, s) {
                    let tw = Int(me.quadTwins[q][s]), oq = tw >> 2, os = tw & 3
                    let src = grid.base + oq * cell
                    for t in 1..<span {
                        let (ix, iy) = Self.sideCoord(s, t, span: span)
                        let (ox, oy) = Self.sideCoord(os, span - t, span: span)
                        dst[iy * stride + ix] = src[oy * stride + ox]
                    }
                }
            }
        }
        return grid
    }
}

/// Topological structure of one level `k >= 1` and its link to level `k - 1`.
final class MultiresLevel: @unchecked Sendable {
    let level: Int
    let topology: SculptTopology
    /// Output vertex index at `level` for each vertex of `level - 1` (used cage vertices when `level == 1`).
    let fromParentVertex: SculptArray<Int32>
    /// Output vertex index at `level` for each edge of `level - 1`.
    let fromParentEdge: SculptArray<Int32>
    /// Output vertex index at `level` for each face of `level - 1` (`cage` faces when `level == 1`).
    let fromParentFace: SculptArray<Int32>
    /// Edge starts on `level - 1`'s topology (empty at `level == 1`, where `cage.edges` is used).
    let parentEdgeStarts: SculptArray<Int32>
    let parentEdgeCount: Int
    /// Optional crease weights on `level - 1`'s edges for `level >= 2`.
    let parentCreases: SculptArray<Float>?
    /// Parent face index for each sorted face of `level` (`cage` face when `level == 1`, `level - 1` sculpt face above).
    let parentFace: SculptArray<Int32>
    /// For each `(q * span * span + iy * span + ix)` grid face, its sorted face index in `topology`.
    let gridFaceToSorted: SculptArray<Int32>

    init(level: Int, topology: SculptTopology,
         fromParentVertex: SculptArray<Int32>, fromParentEdge: SculptArray<Int32>, fromParentFace: SculptArray<Int32>,
         parentEdgeStarts: SculptArray<Int32>, parentEdgeCount: Int, parentCreases: SculptArray<Float>?,
         parentFace: SculptArray<Int32>, gridFaceToSorted: SculptArray<Int32>) {
        self.level = level
        self.topology = topology
        self.fromParentVertex = fromParentVertex
        self.fromParentEdge = fromParentEdge
        self.fromParentFace = fromParentFace
        self.parentEdgeStarts = parentEdgeStarts
        self.parentEdgeCount = parentEdgeCount
        self.parentCreases = parentCreases
        self.parentFace = parentFace
        self.gridFaceToSorted = gridFaceToSorted
    }
}

/// Shared, lazily constructed subdivision hierarchy for one cage topology and attribute set.
final class MultiresHierarchy: @unchecked Sendable {
    /// Cage topology and attributes (positions are kept at build time for `SculptTopology` snapping only).
    let cageTemplate: PolyMesh
    /// Analytical counts for levels `0...MultiresSculpt.maximumLevel` (stops once vertices exceed `maximumVertices`).
    let counts: [MultiresCounts]
    /// BFS mapping between `cage` vertices and level-0 `Sculpt` vertices (`-1` for unused cage vertices).
    let cageToSculpt: [Int32]
    let sculptToCage: [Int32]
    /// For each sorted level-0 `Sculpt` face, the `cage` face `0..<cage.faceCount` it came from.
    let level0FaceToCage: [Int32]
    /// Level-0 `SculptTopology` (n-gons fanned into triangles).
    let level0: SculptTopology
    let baseGrid: MultiresBaseGrid

    private let lock = NSLock()
    private var built: [Int: MultiresLevel] = [:]

    /// Predict counts of levels `0...upTo` without allocating any topology.
    static func predictCounts(cage: PolyMesh, upTo: Int) throws -> [MultiresCounts] {
        guard cage.faceCount > 0 else { throw ModelingError("A multires sculpt needs at least one face") }
        guard (0...MultiresSculpt.maximumLevel).contains(upTo) else {
            throw ModelingError("Multires level must be 0...\(MultiresSculpt.maximumLevel), not \(upTo)")
        }
        var used = 0
        for v in 0..<cage.vertexCount where cage.vertexCorners[v] >= 0 { used += 1 }
        var sculptFaces = 0
        for f in 0..<cage.faceCount {
            let s = cage.face(f).count
            sculptFaces += s <= 4 ? 1 : s - 2
        }
        guard used >= 3, used <= MultiresSculpt.maximumVertices else {
            throw ModelingError("A multires sculpt holds 3...\(MultiresSculpt.maximumVertices) vertices; this cage has \(used)")
        }
        var list = [MultiresCounts(vertices: used, edges: cage.edgeCount, faces: cage.faceCount,
                                   corners: cage.cornerCount, sculptFaces: sculptFaces, triangles: cage.triangleCount)]
        var v = Double(used), e = Double(cage.edgeCount), f = Double(cage.faceCount), c = Double(cage.cornerCount)
        if upTo > 0 {
            for level in 1...upTo {
                let nv = v + e + f
                let nf = c
                let ne = 2 * e + c
                let nc = 4 * nf
                guard nv <= Double(MultiresSculpt.maximumVertices) else {
                    let text = nv < 1e15 ? String(Int64(nv.rounded())) : String(format: "%.3g", nv)
                    throw ModelingError("Subdividing to level \(level) would give \(text) vertices; a multires sculpt holds at most "
                        + "\(MultiresSculpt.maximumVertices) (about \(MultiresSculpt.recommendedMaxQuads(for: level)) base quads at level \(level))")
                }
                list.append(MultiresCounts(vertices: Int(nv), edges: Int(ne), faces: Int(nf),
                                           corners: Int(nc), sculptFaces: Int(nf), triangles: Int(2 * nf)))
                (v, e, f, c) = (nv, ne, nf, nc)
            }
        }
        return list
    }

    init(cage: PolyMesh) throws {
        guard cage.faceCount > 0 else { throw ModelingError("A multires sculpt needs at least one face") }
        guard cage.positions.allSatisfy(PolyBuilder.valid) else {
            throw ModelingError("Positions must be finite and within ±1000000 meters")
        }
        guard cage.uvs.allSatisfy({ abs($0.x) <= 1e6 && abs($0.y) <= 1e6 }) else {
            throw ModelingError("UVs must be finite and within ±1000000")
        }
        cageTemplate = cage

        // Compute counts up to the highest level that fits in maximumVertices.
        var validCounts: [MultiresCounts] = []
        for level in 0...MultiresSculpt.maximumLevel {
            do { validCounts = try Self.predictCounts(cage: cage, upTo: level) }
            catch {
                if level == 0 { throw error }
                break
            }
        }
        counts = validCounts

        // Deterministic BFS order of used cage vertices.
        var visitedFace = [Bool](repeating: false, count: cage.faceCount)
        var cageToSculpt = [Int32](repeating: -1, count: cage.vertexCount)
        var sculptToCage: [Int32] = []
        sculptToCage.reserveCapacity(cage.vertexCount)
        var queue: [Int] = []
        queue.reserveCapacity(cage.faceCount)
        var head = 0
        for seed in 0..<cage.faceCount where !visitedFace[seed] {
            visitedFace[seed] = true
            queue.append(seed)
            while head < queue.count {
                let f = queue[head]
                head += 1
                for h in cage.face(f) {
                    let v = cage.corners[h]
                    if cageToSculpt[v] < 0 {
                        cageToSculpt[v] = Int32(sculptToCage.count)
                        sculptToCage.append(Int32(v))
                    }
                    let tw = cage.twins[h]
                    if tw >= 0 {
                        let of = cage.cornerFaces[tw]
                        if !visitedFace[of] {
                            visitedFace[of] = true
                            queue.append(of)
                        }
                    }
                }
            }
        }
        self.cageToSculpt = cageToSculpt
        self.sculptToCage = sculptToCage

        // Build level-0 SculptTopology with faces sorted by lowest BFS vertex.
        let (raw, starts) = Sculpt.parts(cage)
        let n0 = sculptToCage.count, m0 = raw.faces.count
        var renamed = [SIMD4<Int32>](repeating: .zero, count: m0)
        var rawToCageFace = [Int32](repeating: 0, count: m0)
        for cf in 0..<cage.faceCount {
            for sf in starts[cf]..<starts[cf + 1] { rawToCageFace[sf] = Int32(cf) }
        }
        var bucket = [Int32](repeating: 0, count: n0 + 1)
        for f in 0..<m0 {
            let c = raw.faces[f]
            let r = SIMD4(cageToSculpt[Int(c.x)], cageToSculpt[Int(c.y)], cageToSculpt[Int(c.z)],
                          c.w < 0 ? -1 : cageToSculpt[Int(c.w)])
            renamed[f] = r
            bucket[Int(SculptTopology.lowest(r)) + 1] += 1
        }
        for v in 0..<n0 { bucket[v + 1] += bucket[v] }
        var faces = renamed, faceToCage = [Int32](repeating: 0, count: m0)
        var parts = raw.parts, uvs = raw.uvs
        for f in 0..<m0 {
            let r = renamed[f], low = Int(SculptTopology.lowest(r)), dst = Int(bucket[low])
            bucket[low] += 1
            faces[dst] = r
            faceToCage[dst] = rawToCageFace[f]
            if !raw.parts.isEmpty { parts[dst] = raw.parts[f] }
            if !raw.uvs.isEmpty {
                for k in 0..<4 { uvs[4 * dst + k] = raw.uvs[4 * f + k] }
            }
        }
        let order = sculptToCage
        let positions = SculptPages<V4>(count: n0, padding: .zero) { V4(cage.positions[Int(order[$0])], 0) }
        level0 = try SculptTopology(positions: positions, faces: faces, parts: parts, uvs: uvs)
        level0FaceToCage = faceToCage
        baseGrid = MultiresBaseGrid(cage: cage, cageToSculpt: cageToSculpt, usedCount: n0)
    }

    /// The `SculptTopology` of any level `0...maxAllowed`. Built lazily and cached.
    func topology(at level: Int) throws -> SculptTopology {
        level == 0 ? level0 : try self.level(level).topology
    }

    func level(_ k: Int) throws -> MultiresLevel {
        precondition(k >= 1 && k < counts.count)
        lock.lock()
        if let existing = built[k] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        // Ensure level k - 1 is built first when k >= 2 (outside the lock).
        let prev = k >= 2 ? try self.level(k - 1) : nil
        let made = try buildLevel(k, prev: prev)

        lock.lock()
        defer { lock.unlock() }
        if let existing = built[k] { return existing }
        built[k] = made
        return made
    }

    /// Return the descendant vertex index at `level` of level-0 sculpt vertex `v0`.
    func descendantVertex(_ v0: Int, at level: Int) throws -> Int {
        var v = v0
        for k in 1...level {
            v = Int(try self.level(k).fromParentVertex[v])
        }
        return v
    }

    /// Build `MultiresLevel` for `k >= 1`.
    private func buildLevel(_ k: Int, prev: MultiresLevel?) throws -> MultiresLevel {
        let bg = baseGrid, qCount = bg.quadCount
        let span = 1 << (k - 1), stride = span + 1, cell = stride * stride, fCell = span * span
        let grid = bg.buildGrid(level: k)
        let n = counts[k].vertices, m = qCount * fCell

        // Build raw faces (and optional parts, UVs, parent faces) in parallel per BFS quad.
        let rawFaces = SculptArray<SIMD4<Int32>>(count: m, .zero)
        let rawParent = SculptArray<Int32>(count: m, 0)
        let hasParts = bg.hasParts, hasUVs = bg.hasUVs
        let rawParts = hasParts ? SculptArray<UInt16>(count: m, 0) : nil
        let rawUVs = hasUVs ? SculptArray<V2>(count: 4 * m, .zero) : nil
        let prevGridFace = prev?.gridFaceToSorted
        let prevSpan = span >> 1, prevFCell = prevSpan * prevSpan
        let invSpan = 1.0 / Float(span)

        sculptParallel((qCount + 31) / 32, grain: 8) { block in
            for q in (block * 32)..<min(qCount, (block + 1) * 32) {
                let g = grid.base + q * cell, fBase = q * fCell
                let part = hasParts ? bg.quadParts[q] : 0
                let uv0 = hasUVs ? bg.quadUVs[4 * q] : .zero
                let uv1 = hasUVs ? bg.quadUVs[4 * q + 1] : .zero
                let uv2 = hasUVs ? bg.quadUVs[4 * q + 2] : .zero
                let uv3 = hasUVs ? bg.quadUVs[4 * q + 3] : .zero
                let cageFace = bg.quadCageFace[q]
                for iy in 0..<span {
                    let row0 = iy * stride, row1 = row0 + stride
                    let v0 = Float(iy) * invSpan, v1 = Float(iy + 1) * invSpan
                    for ix in 0..<span {
                        let fi = fBase + iy * span + ix
                        rawFaces.base[fi] = SIMD4(g[row0 + ix], g[row0 + ix + 1], g[row1 + ix + 1], g[row1 + ix])
                        if let prevGridFace {
                            rawParent.base[fi] = prevGridFace[q * prevFCell + (iy >> 1) * prevSpan + (ix >> 1)]
                        } else {
                            rawParent.base[fi] = cageFace
                        }
                        if let rawParts { rawParts.base[fi] = part }
                        if let rawUVs {
                            let u0 = Float(ix) * invSpan, u1 = Float(ix + 1) * invSpan
                            @inline(__always) func bilerp(_ u: Float, _ v: Float) -> V2 {
                                V2.lerp(V2.lerp(uv0, uv1, u), V2.lerp(uv3, uv2, u), v)
                            }
                            rawUVs.base[4 * fi] = bilerp(u0, v0)
                            rawUVs.base[4 * fi + 1] = bilerp(u1, v0)
                            rawUVs.base[4 * fi + 2] = bilerp(u1, v1)
                            rawUVs.base[4 * fi + 3] = bilerp(u0, v1)
                        }
                    }
                }
            }
        }

        // Stable counting sort of faces by lowest vertex (required by SculptTopology).
        var bucket = [Int32](repeating: 0, count: n + 1)
        for f in 0..<m { bucket[Int(SculptTopology.lowest(rawFaces[f])) + 1] += 1 }
        for v in 0..<n { bucket[v + 1] += bucket[v] }
        var faces = [SIMD4<Int32>](repeating: .zero, count: m)
        let parentFace = SculptArray<Int32>(count: m, 0)
        let gridFaceToSorted = SculptArray<Int32>(count: m, 0)
        var parts = hasParts ? [UInt16](repeating: 0, count: m) : []
        var uvs = hasUVs ? [V2](repeating: .zero, count: 4 * m) : []
        for f in 0..<m {
            let c = rawFaces[f], low = Int(SculptTopology.lowest(c)), dst = Int(bucket[low])
            bucket[low] += 1
            faces[dst] = c
            parentFace.base[dst] = rawParent[f]
            gridFaceToSorted.base[f] = Int32(dst)
            if let rawParts { parts[dst] = rawParts[f] }
            if let rawUVs {
                uvs[4 * dst] = rawUVs[4 * f]
                uvs[4 * dst + 1] = rawUVs[4 * f + 1]
                uvs[4 * dst + 2] = rawUVs[4 * f + 2]
                uvs[4 * dst + 3] = rawUVs[4 * f + 3]
            }
        }

        // Build parent -> child vertex/edge/face maps.
        let fromParentVertex: SculptArray<Int32>
        let fromParentEdge: SculptArray<Int32>
        let fromParentFace: SculptArray<Int32>
        let parentEdgeStarts: SculptArray<Int32>
        let parentEdgeCount: Int
        let parentCreases: SculptArray<Float>?

        if k == 1 {
            fromParentVertex = SculptArray<Int32>(count: bg.cageUsedCount, -1)
            fromParentEdge = SculptArray<Int32>(count: bg.cageEdgeCount, -1)
            fromParentFace = SculptArray<Int32>(count: bg.cageFaceCount, -1)
            let cornerIdx = [0, 1, 3, 2]
            for v in 0..<bg.vertexCount {
                let oq = Int(bg.vertexOwner[v]), oc = Int(bg.vertexOwnerCorner[v])
                let mapped = grid[oq * 4 + cornerIdx[oc]]
                if v < bg.cageUsedCount {
                    fromParentVertex.base[v] = mapped
                } else if v < bg.cageUsedCount + bg.cageEdgeCount {
                    fromParentEdge.base[v - bg.cageUsedCount] = mapped
                } else {
                    fromParentFace.base[v - bg.cageUsedCount - bg.cageEdgeCount] = mapped
                }
            }
            parentEdgeStarts = SculptArray<Int32>([])
            parentEdgeCount = bg.cageEdgeCount
            parentCreases = nil
        } else {
            let prev = prev!, pt = prev.topology
            let (starts, eCount) = pt.catmullClarkEdges()
            parentEdgeStarts = starts
            parentEdgeCount = eCount
            fromParentVertex = SculptArray<Int32>(count: pt.vertexCount, -1)
            fromParentEdge = SculptArray<Int32>(count: eCount, -1)
            fromParentFace = SculptArray<Int32>(count: pt.faceCount, -1)
            let prevGrid = bg.buildGrid(level: k - 1)
            let pStride = prevSpan + 1, pCell = pStride * pStride

            // Check whether any decayed crease remains active on level k - 1 -> k.
            let decaySteps = Float(k - 2)
            let anyCrease = bg.hasCreases && bg.sideCreases.contains { s in
                for i in 0..<4 where s[i] >= 1 || s[i] - 0.1 * decaySteps > 0 { return true }
                return false
            }
            let creasesOut = anyCrease ? SculptArray<Float>(count: eCount, 0) : nil
            @Sendable func creaseAt(_ q: Int, _ side: Int) -> Float {
                let c = bg.sideCreases[q][side]
                return c >= 1 ? 1 : max(0, c - 0.1 * decaySteps)
            }

            sculptParallel((qCount + 31) / 32, grain: 8) { block in
                for q in (block * 32)..<min(qCount, (block + 1) * 32) {
                    let pg = prevGrid.base + q * pCell, g = grid.base + q * cell
                    let pfBase = q * prevFCell
                    let own0 = bg.ownsSide(q, 0), own1 = bg.ownsSide(q, 1), own2 = bg.ownsSide(q, 2), own3 = bg.ownsSide(q, 3)

                    // Vertex points (each written once by its owner quad).
                    for iy in 0...prevSpan {
                        for ix in 0...prevSpan {
                            let owned: Bool
                            if ix == 0 && iy == 0 { owned = bg.ownsCorner(q, 0) }
                            else if ix == prevSpan && iy == 0 { owned = bg.ownsCorner(q, 1) }
                            else if ix == prevSpan && iy == prevSpan { owned = bg.ownsCorner(q, 2) }
                            else if ix == 0 && iy == prevSpan { owned = bg.ownsCorner(q, 3) }
                            else if iy == 0 { owned = own0 }
                            else if ix == prevSpan { owned = own1 }
                            else if iy == prevSpan { owned = own2 }
                            else if ix == 0 { owned = own3 }
                            else { owned = true }
                            if owned {
                                let pv = Int(pg[iy * pStride + ix])
                                fromParentVertex.base[pv] = g[(2 * iy) * stride + (2 * ix)]
                            }
                        }
                    }

                    // Horizontal edge points (each written once by its owner quad).
                    for iy in 0...prevSpan {
                        if iy == 0 && !own0 { continue }
                        if iy == prevSpan && !own2 { continue }
                        let crease = anyCrease ? (iy == 0 ? creaseAt(q, 0) : iy == prevSpan ? creaseAt(q, 2) : 0) : 0
                        for ix in 0..<prevSpan {
                            let a = pg[iy * pStride + ix], b = pg[iy * pStride + ix + 1]
                            let e = Int(pt.catmullClarkEdge(a, b, starts: starts))
                            fromParentEdge.base[e] = g[(2 * iy) * stride + (2 * ix + 1)]
                            if let creasesOut, crease > 0 { creasesOut.base[e] = crease }
                        }
                    }

                    // Vertical edge points (each written once by its owner quad).
                    for ix in 0...prevSpan {
                        if ix == 0 && !own3 { continue }
                        if ix == prevSpan && !own1 { continue }
                        let crease = anyCrease ? (ix == 0 ? creaseAt(q, 3) : ix == prevSpan ? creaseAt(q, 1) : 0) : 0
                        for iy in 0..<prevSpan {
                            let a = pg[iy * pStride + ix], b = pg[(iy + 1) * pStride + ix]
                            let e = Int(pt.catmullClarkEdge(a, b, starts: starts))
                            fromParentEdge.base[e] = g[(2 * iy + 1) * stride + (2 * ix)]
                            if let creasesOut, crease > 0 { creasesOut.base[e] = crease }
                        }
                    }

                    // Face points (strictly inside q).
                    for iy in 0..<prevSpan {
                        for ix in 0..<prevSpan {
                            let pf = Int(prev.gridFaceToSorted[pfBase + iy * prevSpan + ix])
                            fromParentFace.base[pf] = g[(2 * iy + 1) * stride + (2 * ix + 1)]
                        }
                    }
                }
            }
            parentCreases = creasesOut
        }

        // Bilinearly interpolate cageTemplate's subdivided level-1 quads so SculptTopology gets
        // accurate edgeLength, positionSnap and areaSnap for this level without extra Catmull-Clark passes.
        let samplePositions = evaluateTemplatePositions(grid: grid, span: span)
        let topology = try SculptTopology(positions: samplePositions, faces: faces, parts: parts, uvs: uvs)
        return MultiresLevel(level: k, topology: topology,
                             fromParentVertex: fromParentVertex, fromParentEdge: fromParentEdge, fromParentFace: fromParentFace,
                             parentEdgeStarts: parentEdgeStarts, parentEdgeCount: parentEdgeCount, parentCreases: parentCreases,
                             parentFace: parentFace, gridFaceToSorted: gridFaceToSorted)
    }

    /// Bilinear position sample from `cageTemplate`'s level-1 quad corners, giving accurate scale
    /// and mean edge length when building `SculptTopology`.
    private func evaluateTemplatePositions(grid: SculptArray<Int32>, span: Int) -> SculptPages<V4> {
        let bg = baseGrid, cage = cageTemplate
        let nUsed = bg.cageUsedCount, nEdge = bg.cageEdgeCount, nFace = bg.cageFaceCount
        var l1 = [V3](repeating: .zero, count: bg.vertexCount)
        for sv in 0..<nUsed { l1[sv] = cage.positions[Int(sculptToCage[sv])] }
        for e in 0..<nEdge {
            let (a, b) = cage.edgeVertices(e)
            l1[nUsed + e] = (cage.positions[a] + cage.positions[b]) * 0.5
        }
        for f in 0..<nFace { l1[nUsed + nEdge + f] = cage.faceCenter(f) }
        let corners = SculptArray(l1)
        let stride = span + 1, cell = stride * stride, inv = 1.0 / Float(span), qCount = bg.quadCount
        let n = counts[span.trailingZeroBitCount + 1].vertices
        let out = SculptPages<V4>(count: n, repeating: .zero)
        nonisolated(unsafe) let table = out.table
        sculptParallel((qCount + 31) / 32, grain: 8) { block in
            for q in (block * 32)..<min(qCount, (block + 1) * 32) {
                let c = bg.quads[q]
                let p0 = corners[Int(c.x)], p1 = corners[Int(c.y)], p2 = corners[Int(c.z)], p3 = corners[Int(c.w)]
                let g = grid.base + q * cell
                for iy in 0...span {
                    let v = Float(iy) * inv, a = mix(p0, p3, v), b = mix(p1, p2, v)
                    for ix in 0...span {
                        let owned: Bool
                        if ix == 0 && iy == 0 { owned = bg.ownsCorner(q, 0) }
                        else if ix == span && iy == 0 { owned = bg.ownsCorner(q, 1) }
                        else if ix == span && iy == span { owned = bg.ownsCorner(q, 2) }
                        else if ix == 0 && iy == span { owned = bg.ownsCorner(q, 3) }
                        else if iy == 0 { owned = bg.ownsSide(q, 0) }
                        else if ix == span { owned = bg.ownsSide(q, 1) }
                        else if iy == span { owned = bg.ownsSide(q, 2) }
                        else if ix == 0 { owned = bg.ownsSide(q, 3) }
                        else { owned = true }
                        guard owned else { continue }
                        let idx = Int(g[iy * stride + ix])
                        table[idx >> 8][idx & 255] = V4(mix(a, b, Float(ix) * inv), 0)
                    }
                }
            }
        }
        return out
    }
}

/// Evaluate one Catmull-Clark step from a `PolyMesh` cage (supporting triangles, quads, n-gons and creases).
func multiresSubdivideCage(_ cage: PolyMesh, cageToSculpt: [Int32], masks: SculptPages<Float>?,
                           into out: SculptPages<V4>, level1: MultiresLevel) {
    typealias D4 = SIMD4<Double>
    let m = cage.faceCount, eCount = cage.edgeCount, vCount = cage.vertexCount
    let faceCenters = SculptArray<D4>(count: m, .zero)
    @Sendable @inline(__always) func at(_ cv: Int) -> D4 {
        let p = cage.positions[cv]
        let w: Double
        if let masks {
            let sv = Int(cageToSculpt[cv])
            w = sv >= 0 ? Double(masks[sv]) : 0
        } else { w = 0 }
        return D4(Double(p.x), Double(p.y), Double(p.z), w)
    }
    @Sendable @inline(__always) func stored(_ p: D4) -> V4 { V4(Float(p.x), Float(p.y), Float(p.z), saturate(Float(p.w))) }
    nonisolated(unsafe) let table = out.table
    let fromV = level1.fromParentVertex, fromE = level1.fromParentEdge, fromF = level1.fromParentFace

    sculptParallel((m + 1023) / 1024, grain: 8) { block in
        for f in (block * 1024)..<min(m, (block + 1) * 1024) {
            let range = cage.face(f)
            var sum = D4.zero
            for h in range { sum += at(cage.corners[h]) }
            let mid = sum / Double(range.count)
            faceCenters.base[f] = mid
            let dst = Int(fromF[f])
            table[dst >> 8][dst & 255] = stored(mid)
        }
    }
    sculptParallel((eCount + 1023) / 1024, grain: 8) { block in
        for e in (block * 1024)..<min(eCount, (block + 1) * 1024) {
            let (a, b) = cage.edgeVertices(e)
            let pa = at(a), pb = at(b), mid = (pa + pb) * 0.5
            let s = Double(cage.sharpness(e))
            let val: D4
            if s >= 1 {
                val = mid
            } else {
                let pair = cage.edgeFaces(e)
                let smooth = (pa + pb + faceCenters[pair[0]] + faceCenters[pair[1]]) * 0.25
                val = s > 0 ? smooth + (mid - smooth) * s : smooth
            }
            let dst = Int(fromE[e])
            table[dst >> 8][dst & 255] = stored(val)
        }
    }
    sculptParallel((vCount + 1023) / 1024, grain: 8) { block in
        for v in (block * 1024)..<min(vCount, (block + 1) * 1024) {
            let sv = Int(cageToSculpt[v])
            guard sv >= 0 else { continue }
            let p = at(v), around = cage.vertexEdges(v), n = Double(around.count)
            let faces = cage.vertexFaces(v)
            var q = D4.zero
            for f in faces { q += faceCenters[f] }
            q /= Double(faces.count)
            var r = D4.zero
            var creasedCount = 0, sharpSum = 0.0, sharpInf = false
            var endA = D4.zero, endB = D4.zero
            for e in around {
                let (a, b) = cage.edgeVertices(e), other = at(a == v ? b : a)
                r += (p + other) * 0.5
                let s = Double(cage.sharpness(e))
                if s > 0 {
                    if creasedCount == 0 { endA = other } else if creasedCount == 1 { endB = other }
                    creasedCount += 1
                    if s.isInfinite { sharpInf = true } else { sharpSum += s }
                }
            }
            r /= n
            let smooth = cage.isBoundary(vertex: v) ? p : (q + 2 * r + (n - 3) * p) / n
            let val: D4
            if creasedCount < 2 {
                val = smooth
            } else {
                let weight = sharpInf ? 1.0 : min(1.0, sharpSum / Double(creasedCount))
                let sharp = (creasedCount == 2 && faces.count > 1) ? (endA + 6 * p + endB) / 8 : p
                val = smooth + (sharp - smooth) * weight
            }
            let dst = Int(fromV[sv])
            table[dst >> 8][dst & 255] = stored(val)
        }
    }
}

/// Evaluate one Catmull-Clark step from level `k - 1` (`k >= 2`) reusing `SculptTopology.catmullClarkEvaluate`.
func multiresSubdivideLevel(_ prev: SculptPages<V4>, prevTopology: SculptTopology,
                            into out: SculptPages<V4>, level: MultiresLevel) {
    nonisolated(unsafe) let table = out.table
    let fromV = level.fromParentVertex, fromE = level.fromParentEdge, fromF = level.fromParentFace
    prevTopology.catmullClarkEvaluate(prev, starts: level.parentEdgeStarts, edges: level.parentEdgeCount,
                                      creases: level.parentCreases,
                                      writeVertex: { i, p in let d = Int(fromV[i]); table[d >> 8][d & 255] = p },
                                      writeEdge: { i, p in let d = Int(fromE[i]); table[d >> 8][d & 255] = p },
                                      writeFace: { i, p in let d = Int(fromF[i]); table[d >> 8][d & 255] = p })
}

/// Compute the orthonormal right-handed tangent frame `(tangent, bitangent, normal)` of vertex `v`
/// on the subdivided surface `smooth` (before adding `v`'s own displacement).
///
/// The frame depends only on `smooth` and the fixed ring order of `topology`:
/// - `normal`: unit sum of corner cross products around `v` in Double precision (with the opposite
///   quad corner split included for 2-face interior vertices). Falls back to identity if zero.
/// - `tangent`: projection onto `normal`'s plane of the symmetric discrete tangent:
///   for an interior valence-4 vertex, `ring[0] - ring[2]`; for valence 3, `2 ring[0] - ring[1] - ring[2]`;
///   for general interior valence `m`, `sum_j cos(2 pi j / m) (ring[j] - p)` using `SculptMath.sincos`;
///   for an open border vertex, `ring[first] - ring[last]` (or `ring[first] - p` at a 2-neighbor corner).
///   Falls back to the first non-collinear neighbor edge, then a deterministic axis orthogonal to `normal`.
/// - `bitangent`: `cross(normal, tangent)`.
@inline(__always)
func multiresTangentFrame(at v: Int, in smooth: SculptPages<V4>, topology: SculptTopology) -> MultiresFrame {
    let p = D3(smooth[v].xyz), r = topology.neighbors(v), m = r.count
    guard m >= 2 else { return .identity }
    let ring = topology.ring, spokes = topology.spokes
    let open = spokes[r.upperBound - 1] < 0
    @inline(__always) func pos(_ i: Int) -> D3 { D3(smooth[Int(ring[i])].xyz) }

    var nSum = D3.zero
    if !open && m == 2 {
        for k in r {
            let f = Int(spokes[k]), c = topology.faces[f]
            let a = pos(k) - p, b = pos(k == r.lowerBound ? k + 1 : r.lowerBound) - p
            guard c.w >= 0 else { nSum += multiresCross(a, b); continue }
            let at = c.x == Int32(v) ? 0 : c.y == Int32(v) ? 1 : c.z == Int32(v) ? 2 : 3
            let far = D3(smooth[Int(c[(at + 2) & 3])].xyz) - p
            nSum += multiresCross(a, far) + multiresCross(far, b)
        }
    } else {
        var a = pos(open ? r.lowerBound : r.upperBound - 1) - p
        for k in (open ? r.lowerBound + 1 : r.lowerBound)..<r.upperBound {
            let b = pos(k) - p
            nSum += multiresCross(a, b)
            a = b
        }
    }
    let nSq = multiresDot(nSum, nSum)
    guard nSq > 0 else { return .identity }
    let n = nSum / nSq.squareRoot()

    var raw = D3.zero
    if open {
        raw = m == 2 ? pos(r.lowerBound) - p : pos(r.lowerBound) - pos(r.upperBound - 1)
    } else if m == 4 {
        raw = pos(r.lowerBound) - pos(r.lowerBound + 2)
    } else if m == 3 {
        raw = 2 * pos(r.lowerBound) - pos(r.lowerBound + 1) - pos(r.lowerBound + 2)
    } else {
        let step = 2.0 * .pi / Double(m)
        for j in 0..<m {
            let w = SculptMath.sincos(step * Double(j)).cos
            raw += (pos(r.lowerBound + j) - p) * w
        }
    }

    var t = D3.zero
    var found = false
    let rSq = multiresDot(raw, raw)
    if rSq > 0 {
        let proj = raw - n * multiresDot(raw, n), pSq = multiresDot(proj, proj)
        if pSq > 1e-18 * rSq {
            t = proj / pSq.squareRoot()
            found = true
        }
    }
    if !found {
        for k in r {
            let e = pos(k) - p, eSq = multiresDot(e, e)
            guard eSq > 0 else { continue }
            let proj = e - n * multiresDot(e, n), pSq = multiresDot(proj, proj)
            if pSq > 1e-18 * eSq {
                t = proj / pSq.squareRoot()
                found = true
                break
            }
        }
    }
    if !found {
        let axis = abs(n.x) < 0.9 ? D3(1, 0, 0) : D3(0, 1, 0)
        let c = multiresCross(n, axis)
        t = c / multiresDot(c, c).squareRoot()
    }
    return MultiresFrame(tangent: t, bitangent: multiresCross(n, t), normal: n)
}

/// Apply tangent-space displacements `disp` onto `smooth`. Untouched pages are shared with `smooth`.
func multiresApplyDisplacements(_ smooth: SculptPages<V4>, _ disp: SculptPages<MultiresOffset>,
                                topology: SculptTopology) -> SculptPages<V4> {
    let pageCount = smooth.pages.count, n = smooth.count
    let zero = MultiresOffset.zeroPage
    let dirty = (0..<pageCount).filter { disp.pages[$0] !== zero }
    guard !dirty.isEmpty else { return smooth }
    let built = formParallelMap(dirty.count, threads: sculptWorkers(dirty.count)) { i -> SculptPages<V4>.Page in
        let p = dirty[i], page = SculptPages<V4>.Page(copying: smooth.pages[p])
        let dPtr = disp.table[p]
        for v in (p << 8)..<min(n, (p + 1) << 8) {
            let d = dPtr[v & 255]
            guard !d.isZero else { continue }
            let frame = multiresTangentFrame(at: v, in: smooth, topology: topology)
            let s = page.base[v & 255]
            let moved = D3(s.xyz) + frame.toWorld(d)
            page.base[v & 255] = V4(Float(moved.x), Float(moved.y), Float(moved.z), s.w)
        }
        return page
    }
    var out = smooth
    for (i, p) in dirty.enumerated() { out.replace(p, with: built[i]) }
    return out
}

/// Compute tangent-space displacements from `smooth` to `target` over all vertices (or `pages` when updating).
func multiresExtractDisplacements(from smooth: SculptPages<V4>, to target: SculptPages<V4>,
                                  into existing: SculptPages<MultiresOffset>? = nil,
                                  pages subset: [Int]? = nil,
                                  topology: SculptTopology) -> SculptPages<MultiresOffset> {
    let pageCount = target.pages.count, n = target.count
    let zero = MultiresOffset.zeroPage
    var out = existing ?? SculptPages<MultiresOffset>(count: n, shared: zero)
    let work = subset ?? Array(0..<pageCount)
    guard !work.isEmpty else { return out }
    let pages = formParallelMap(work.count, threads: sculptWorkers(work.count)) { i -> SculptPages<MultiresOffset>.Page in
        let p = work[i], sPtr = smooth.table[p], tPtr = target.table[p]
        let range = (p << 8)..<min(n, (p + 1) << 8)
        var any = false
        for v in range where sPtr[v & 255].xyz != tPtr[v & 255].xyz { any = true; break }
        guard any else { return zero }
        let page = SculptPages<MultiresOffset>.Page(.zero)
        for v in range {
            let s = sPtr[v & 255].xyz, t = tPtr[v & 255].xyz
            guard s != t else { continue }
            let frame = multiresTangentFrame(at: v, in: smooth, topology: topology)
            page.base[v & 255] = frame.toLocal(D3(t) - D3(s))
        }
        return page
    }
    for (i, p) in work.enumerated() { out.replace(p, with: pages[i]) }
    return out
}

/// Derived smooth/displaced vertex pages and built `Sculpt` snapshots for one immutable `MultiresSculpt` state.
/// Any mutation of a `MultiresSculpt` replaces its cache via `keeping(below:)` so copies never alias mutable caches.
final class MultiresCache: @unchecked Sendable {
    private let lock = NSLock()
    /// Subdivided positions before level `k`'s displacement (`k >= 1`). `w` is 0.
    private var smooth: [Int: SculptPages<V4>] = [:]
    /// Displaced positions at level `k` (`k >= 0`). `w` is 0.
    private var displaced: [Int: SculptPages<V4>] = [:]
    /// Built `Sculpt` with normals, BVH, masks and groups at level `k`.
    private var sculpts: [Int: Sculpt] = [:]

    init() {}

    func getSmooth(_ k: Int) -> SculptPages<V4>? { lock.lock(); defer { lock.unlock() }; return smooth[k] }
    func getDisplaced(_ k: Int) -> SculptPages<V4>? { lock.lock(); defer { lock.unlock() }; return displaced[k] }
    func getSculpt(_ k: Int) -> Sculpt? { lock.lock(); defer { lock.unlock() }; return sculpts[k] }

    func setSmooth(_ k: Int, _ pages: SculptPages<V4>) { lock.lock(); smooth[k] = pages; lock.unlock() }
    func setDisplaced(_ k: Int, _ pages: SculptPages<V4>) { lock.lock(); displaced[k] = pages; lock.unlock() }
    func setSculpt(_ k: Int, _ sculpt: Sculpt) { lock.lock(); sculpts[k] = sculpt; lock.unlock() }

    /// Copy cached entries strictly below `dirtyLevel` into a fresh cache.
    func keeping(below dirtyLevel: Int, dropSculpts: Bool = false) -> MultiresCache {
        let next = MultiresCache()
        lock.lock()
        for (k, v) in smooth where k < dirtyLevel { next.smooth[k] = v }
        for (k, v) in displaced where k < dirtyLevel { next.displaced[k] = v }
        if !dropSculpts {
            for (k, v) in sculpts where k < dirtyLevel { next.sculpts[k] = v }
        }
        lock.unlock()
        return next
    }

    /// Copy only the smooth/displaced entries needed to keep `level` fast without retaining other levels' `Sculpt`s.
    func trimmed(keeping level: Int) -> MultiresCache {
        let next = MultiresCache()
        lock.lock()
        if let s = sculpts[level] { next.sculpts[level] = s }
        if let sm = smooth[level] { next.smooth[level] = sm }
        if let d = displaced[level] { next.displaced[level] = d }
        lock.unlock()
        return next
    }
}

/// Multiresolution sculpt: a base `PolyMesh` cage with up to 8 Catmull-Clark
/// subdivision levels, each storing a `Float32` displacement per vertex in the
/// orthonormal tangent frame of the surface subdivided from the level below.
///
/// Moving, bending or re-UVing the cage carries all sculpted detail with it.
/// Displacements, masks and face groups live in copy-on-write pages of 256,
/// with untouched pages sharing one zero page, so keeping undo states costs
/// only what each edit changed.
///
/// Masks and face groups are stored at the level where they were last edited
/// (`maskLevel`, `groupLevel`) and resampled on demand when viewing another
/// level, so stepping down to edit broad form and stepping back up preserves
/// fine masks and face group boundaries without loss.
public struct MultiresSculpt: Sendable {
    public static let maximumLevel = 8
    /// Same limit as `Sculpt` and `LiveMesh`, since every level renders and sculpts through them.
    public static let maximumVertices = Sculpt.maximumVertices
    /// File extension when saved in the scene's sculpt library (magic `MRDNMRES`).
    public static let fileExtension = Sculpt.fileExtension
    static let fileMagic = Array("MRDNMRES".utf8)
    public static let fileHeader = 48
    /// Above this vertex count, interactive skinned draws drop to the highest level within it
    /// and bake a tangent-space normal map from `renderLevel` when the cage has UVs.
    public static let skinnedGeometryLimit = 524_288

    static let zeroMaskPage = SculptPages<Float>.Page(0)
    static let zeroGroupPage = SculptPages<Int32>.Page(0)

    /// Largest closed all-quad base cage that fits within `maximumVertices` at `level`.
    public static func recommendedMaxQuads(for level: Int) -> Int {
        guard (0...maximumLevel).contains(level) else { return 0 }
        let factor = 1 << (2 * level)
        return min(PolyMesh.maximumTriangles / 2, max(0, (maximumVertices - 2) / factor))
    }

    public internal(set) var cage: PolyMesh
    /// Currently selected editing level (`0...maxLevel`).
    public internal(set) var activeLevel: Int
    /// Highest subdivision level (`0...maximumLevel`).
    public var maxLevel: Int { displacements.count }

    var hierarchy: MultiresHierarchy
    /// Displacements for levels `1...maxLevel` (`displacements[k - 1]` is level `k`).
    var displacements: [SculptPages<MultiresOffset>]
    /// Level at which the canonical mask lives (`0...maxLevel`).
    public internal(set) var maskLevel: Int
    var masks: SculptPages<Float>
    /// Level at which the canonical face groups live (`0...maxLevel`).
    public internal(set) var groupLevel: Int
    var groups: SculptPages<Int32>

    var digests = MultiresDigests()
    var cache: MultiresCache

    /// Predict the vertex and face counts at `levels` above `cage` without building them.
    public static func predictedSize(of cage: PolyMesh, levels: Int) throws -> (vertices: Int, faces: Int) {
        let list = try MultiresHierarchy.predictCounts(cage: cage, upTo: levels)
        let last = list[levels]
        return (last.vertices, last.faces)
    }

    /// Create a multiresolution sculpt from a base `PolyMesh` cage and `levels` of Catmull-Clark subdivision (`0...8`).
    /// Triangles and n-gons in `cage` become quads at level 1.
    public init(cage: PolyMesh, levels: Int = 0) throws {
        let predicted = try MultiresHierarchy.predictCounts(cage: cage, upTo: levels)
        let hierarchy = try MultiresHierarchy(cage: cage)
        self.cage = cage
        self.hierarchy = hierarchy
        self.activeLevel = levels
        var disp: [SculptPages<MultiresOffset>] = []
        if levels > 0 {
            for k in 1...levels {
                disp.append(SculptPages<MultiresOffset>(count: predicted[k].vertices, shared: MultiresOffset.zeroPage))
            }
        }
        self.displacements = disp
        self.maskLevel = 0
        self.masks = SculptPages<Float>(count: predicted[0].vertices, shared: Self.zeroMaskPage)
        self.groupLevel = 0
        self.groups = SculptPages<Int32>(count: predicted[0].sculptFaces, shared: Self.zeroGroupPage)
        self.cache = MultiresCache()
    }

    init(cage: PolyMesh, hierarchy: MultiresHierarchy, activeLevel: Int,
         displacements: [SculptPages<MultiresOffset>],
         maskLevel: Int, masks: SculptPages<Float>,
         groupLevel: Int, groups: SculptPages<Int32>) {
        self.cage = cage
        self.hierarchy = hierarchy
        self.activeLevel = activeLevel
        self.displacements = displacements
        self.maskLevel = maskLevel
        self.masks = masks
        self.groupLevel = groupLevel
        self.groups = groups
        self.cache = MultiresCache()
    }

    // MARK: Info

    public func vertexCount(at level: Int) throws -> Int {
        try checkLevel(level)
        return hierarchy.counts[level].vertices
    }

    public func faceCount(at level: Int) throws -> Int {
        try checkLevel(level)
        return hierarchy.counts[level].sculptFaces
    }

    public func triangleCount(at level: Int) throws -> Int {
        try checkLevel(level)
        return hierarchy.counts[level].triangles
    }

    /// Summary of every level from `0` through `maxLevel`.
    public func levelInfos() -> [MultiresLevelInfo] {
        (0...maxLevel).map { k in
            let c = hierarchy.counts[k]
            guard k > 0 else {
                return MultiresLevelInfo(level: 0, vertices: c.vertices, faces: c.sculptFaces, triangles: c.triangles,
                                         nonZeroPages: 0, pageCount: SculptPages<V4>.pageCount(c.vertices),
                                         displacementBytes: 0, maxDisplacement: 0, meanDisplacement: 0)
            }
            let d = displacements[k - 1], zero = MultiresOffset.zeroPage
            var nonZero = 0, largest: Float = 0, sum = 0.0, bytes = 0
            for p in 0..<d.pages.count where d.pages[p] !== zero {
                nonZero += 1
                let r = d.range(p), ptr = d.table[p]
                bytes += r.count * MemoryLayout<MultiresOffset>.stride
                for i in r {
                    let len = ptr[i & 255].length
                    if len > largest { largest = len }
                    sum += Double(len)
                }
            }
            return MultiresLevelInfo(level: k, vertices: c.vertices, faces: c.sculptFaces, triangles: c.triangles,
                                     nonZeroPages: nonZero, pageCount: d.pages.count, displacementBytes: bytes,
                                     maxDisplacement: largest, meanDisplacement: c.vertices > 0 ? Float(sum / Double(c.vertices)) : 0)
        }
    }

    /// Estimated bytes that differ from `other` (for undo stack budgeting).
    public func changedBytes(from other: MultiresSculpt) -> Int {
        guard hierarchy === other.hierarchy else {
            return (levelInfos().reduce(0) { $0 + $1.displacementBytes } + other.levelInfos().reduce(0) { $0 + $1.displacementBytes })
                + (cage.vertexCount + other.cage.vertexCount) * 32 + 1024
        }
        var total = 256
        let shared = min(displacements.count, other.displacements.count)
        for k in 0..<shared {
            total += displacements[k].replaced(since: other.displacements[k]).count * Sculpt.pageSize * 12
        }
        for k in shared..<displacements.count {
            total += displacements[k].pages.filter { $0 !== MultiresOffset.zeroPage }.count * Sculpt.pageSize * 12
        }
        if masks.count == other.masks.count {
            total += masks.replaced(since: other.masks).count * Sculpt.pageSize * 4
        } else {
            total += masks.pages.filter { $0 !== Self.zeroMaskPage }.count * Sculpt.pageSize * 4
        }
        if groups.count == other.groups.count {
            total += groups.replaced(since: other.groups).count * Sculpt.pageSize * 4
        } else {
            total += groups.pages.filter { $0 !== Self.zeroGroupPage }.count * Sculpt.pageSize * 4
        }
        if cage.positions != other.cage.positions { total += cage.vertexCount * 12 }
        return total
    }

    /// A copy with its derived cache trimmed to `activeLevel`, suitable for shelves and undo checkpoints.
    func trimmedForStorage() -> MultiresSculpt {
        var copy = self
        copy.cache = cache.trimmed(keeping: activeLevel)
        return copy
    }

    func checkLevel(_ level: Int) throws {
        guard (0...maxLevel).contains(level) else {
            throw ModelingError("Level \(level) is out of range; this multires sculpt has levels 0...\(maxLevel)")
        }
    }

    // MARK: Evaluation

    /// Level-0 positions in level-0 `Sculpt` BFS order (`w` is 0).
    func level0Positions() -> SculptPages<V4> {
        let map = hierarchy.sculptToCage, positions = cage.positions
        return SculptPages<V4>(count: map.count, padding: .zero) { V4(positions[Int(map[$0])], 0) }
    }

    /// Evaluate subdivided (undisplaced) and displaced positions up through `target` (`0...maxLevel`).
    func evaluatePositions(at target: Int) throws -> SculptPages<V4> {
        try checkLevel(target)
        if let hit = cache.getDisplaced(target) { return hit }

        var k = target
        while k > 0 && cache.getDisplaced(k - 1) == nil { k -= 1 }
        if k == 0 {
            let p0 = level0Positions()
            cache.setDisplaced(0, p0)
            if target == 0 { return p0 }
            k = 1
        }
        while k <= target {
            let lvl = try hierarchy.level(k)
            let smooth = SculptPages<V4>(count: lvl.topology.vertexCount, repeating: .zero)
            if k == 1 {
                multiresSubdivideCage(cage, cageToSculpt: hierarchy.cageToSculpt, masks: nil, into: smooth, level1: lvl)
            } else {
                let prevPos = cache.getDisplaced(k - 1)!
                let prevTop = try hierarchy.topology(at: k - 1)
                multiresSubdivideLevel(prevPos, prevTopology: prevTop, into: smooth, level: lvl)
            }
            cache.setSmooth(k, smooth)
            let disp = multiresApplyDisplacements(smooth, displacements[k - 1], topology: lvl.topology)
            cache.setDisplaced(k, disp)
            k += 1
        }
        return cache.getDisplaced(target)!
    }

    /// Subdivided (undisplaced) positions at `level >= 1`.
    func smoothPositions(at level: Int) throws -> SculptPages<V4> {
        precondition(level >= 1 && level <= maxLevel)
        if let hit = cache.getSmooth(level) { return hit }
        _ = try evaluatePositions(at: level)
        return cache.getSmooth(level)!
    }

    /// Resample the canonical mask to `target`.
    func resampledMasks(at target: Int) throws -> SculptPages<Float> {
        try checkLevel(target)
        if target == maskLevel { return masks }
        let zero = Self.zeroMaskPage
        if masks.pages.allSatisfy({ $0 === zero }) {
            return SculptPages<Float>(count: hierarchy.counts[target].vertices, shared: zero)
        }
        var cur = masks, level = maskLevel
        while level < target {
            let nextLvl = try hierarchy.level(level + 1)
            let tmp = SculptPages<V4>(count: nextLvl.topology.vertexCount, repeating: .zero)
            if level == 0 {
                multiresSubdivideCage(cage, cageToSculpt: hierarchy.cageToSculpt, masks: cur, into: tmp, level1: nextLvl)
            } else {
                let prevTop = try hierarchy.topology(at: level)
                let prevMask = cur
                let src = SculptPages<V4>(count: prevMask.count, padding: .zero) { V4(0, 0, 0, prevMask[$0]) }
                multiresSubdivideLevel(src, prevTopology: prevTop, into: tmp, level: nextLvl)
            }
            cur = SculptPages<Float>(count: tmp.count, shared: zero)
            let built = formParallelMap(tmp.pages.count, threads: sculptWorkers(tmp.pages.count)) { p -> SculptPages<Float>.Page in
                let r = tmp.range(p), ptr = tmp.table[p]
                var any = false
                for i in r where ptr[i & 255].w != 0 { any = true; break }
                guard any else { return zero }
                let page = SculptPages<Float>.Page(0)
                for i in r {
                    let w = saturate(ptr[i & 255].w)
                    page.base[i & 255] = w == 0 ? 0 : w
                }
                return page
            }
            for (p, page) in built.enumerated() where page !== zero { cur.replace(p, with: page) }
            level += 1
        }
        while level > target {
            let childLvl = try hierarchy.level(level), childTop = childLvl.topology
            let fromV = childLvl.fromParentVertex
            let parentCount = hierarchy.counts[level - 1].vertices
            let prev = cur
            let built = formParallelMap(SculptPages<Float>.pageCount(parentCount), threads: 4) { p -> SculptPages<Float>.Page in
                let start = p << 8, end = min(parentCount, start + 256)
                var page: SculptPages<Float>.Page?
                for v in start..<end {
                    let cv = Int(fromV[v])
                    var sum = Double(prev[cv]) * 2.0, weight = 2.0
                    for i in childTop.neighbors(cv) {
                        sum += Double(prev[Int(childTop.ring[i])])
                        weight += 1.0
                    }
                    let val = saturate(Float(sum / weight))
                    if val != 0 {
                        if page == nil { page = SculptPages<Float>.Page(0) }
                        page!.base[v & 255] = val
                    }
                }
                return page ?? zero
            }
            cur = SculptPages<Float>(count: parentCount, shared: zero)
            for (p, page) in built.enumerated() where page !== zero { cur.replace(p, with: page) }
            level -= 1
        }
        return cur
    }

    /// Resample the canonical face groups to `target`.
    /// Stepping up copies each parent face's group to its children; stepping down takes
    /// the majority vote of each parent face's children (ties go to the lowest group number).
    func resampledGroups(at target: Int) throws -> SculptPages<Int32> {
        try checkLevel(target)
        if target == groupLevel { return groups }
        let zero = Self.zeroGroupPage
        if groups.pages.allSatisfy({ $0 === zero }) {
            return SculptPages<Int32>(count: hierarchy.counts[target].sculptFaces, shared: zero)
        }
        var cur = groups, level = groupLevel
        while level < target {
            let nextLvl = try hierarchy.level(level + 1)
            let pFace = nextLvl.parentFace
            let nextCount = nextLvl.topology.faceCount
            let prev = cur
            let cageToFirstSculpt: [Int32]?
            if level == 0 {
                var first = [Int32](repeating: 0, count: cage.faceCount)
                for (sf, cf) in hierarchy.level0FaceToCage.enumerated().reversed() { first[Int(cf)] = Int32(sf) }
                cageToFirstSculpt = first
            } else { cageToFirstSculpt = nil }
            let pages = formParallelMap(SculptPages<Int32>.pageCount(nextCount), threads: 8) { p -> SculptPages<Int32>.Page in
                let start = p << 8, end = min(nextCount, start + 256)
                var page: SculptPages<Int32>.Page?
                for f in start..<end {
                    let pf = Int(pFace[f])
                    let g = prev[cageToFirstSculpt.map { Int($0[pf]) } ?? pf]
                    if g != 0 {
                        if page == nil { page = SculptPages<Int32>.Page(0) }
                        page!.base[f & 255] = g
                    }
                }
                return page ?? zero
            }
            cur = SculptPages<Int32>(count: nextCount, shared: zero)
            for (p, page) in pages.enumerated() where page !== zero { cur.replace(p, with: page) }
            level += 1
        }
        while level > target {
            let childLvl = try hierarchy.level(level)
            let pFace = childLvl.parentFace
            let childCount = childLvl.topology.faceCount
            let parentBuckets = level == 1 ? cage.faceCount : hierarchy.counts[level - 1].sculptFaces
            var votes = [[Int32]](repeating: [], count: parentBuckets)
            for f in 0..<childCount {
                let g = cur[f]
                if g != 0 { votes[Int(pFace[f])].append(g) }
            }
            var totals = [Int](repeating: 0, count: parentBuckets)
            for f in 0..<childCount { totals[Int(pFace[f])] += 1 }
            func winner(_ list: [Int32], total: Int) -> Int32 {
                let zeros = total - list.count
                guard !list.isEmpty else { return 0 }
                var bestGroup: Int32 = 0, bestCount = zeros
                let sorted = list.sorted()
                var i = 0
                while i < sorted.count {
                    var j = i + 1
                    while j < sorted.count && sorted[j] == sorted[i] { j += 1 }
                    let count = j - i
                    if count > bestCount || (count == bestCount && sorted[i] < bestGroup) {
                        bestGroup = sorted[i]
                        bestCount = count
                    }
                    i = j
                }
                return bestGroup
            }
            let parentSculptCount = hierarchy.counts[level - 1].sculptFaces
            var chosen = [Int32](repeating: 0, count: parentBuckets)
            for b in 0..<parentBuckets { chosen[b] = winner(votes[b], total: totals[b]) }
            let next = SculptPages<Int32>(count: parentSculptCount, shared: zero)
            var out = next
            for p in 0..<out.pages.count {
                let start = p << 8, end = min(parentSculptCount, start + 256)
                var page: SculptPages<Int32>.Page?
                for f in start..<end {
                    let g = chosen[level == 1 ? Int(hierarchy.level0FaceToCage[f]) : f]
                    if g != 0 {
                        if page == nil { page = SculptPages<Int32>.Page(0) }
                        page!.base[f & 255] = g
                    }
                }
                if let page { out.replace(p, with: page) }
            }
            cur = out
            level -= 1
        }
        return cur
    }

    /// Build a `Sculpt` representing `level` (default `activeLevel`), with current positions, masks and face groups.
    public func sculpt(at level: Int? = nil) throws -> Sculpt {
        let target = level ?? activeLevel
        try checkLevel(target)
        if let hit = cache.getSculpt(target) { return hit }
        let positions = try evaluatePositions(at: target)
        let maskPages = try resampledMasks(at: target)
        let groupPages = try resampledGroups(at: target)
        let top = try hierarchy.topology(at: target)
        let zeroMask = Self.zeroMaskPage
        var verts = positions
        if maskPages.pages.contains(where: { $0 !== zeroMask }) {
            let built = formParallelMap(verts.pages.count, threads: sculptWorkers(verts.pages.count)) { p -> SculptPages<V4>.Page? in
                guard maskPages.pages[p] !== zeroMask else { return nil }
                let page = SculptPages<V4>.Page(copying: positions.pages[p])
                let mPtr = maskPages.table[p]
                for i in positions.range(p) { page.base[i & 255].w = mPtr[i & 255] }
                return page
            }
            for (p, page) in built.enumerated() { if let page { verts.replace(p, with: page) } }
        }
        let made = Sculpt(topology: top, vertices: verts, groups: groupPages)
        cache.setSculpt(target, made)
        return made
    }

    /// Take back an edited `Sculpt` from `level` (default `activeLevel`) and store the
    /// position difference as that level's tangent-space displacement. Only pages whose
    /// vertices changed are recomputed. Masks and face groups are kept at their previous
    /// level when untouched, so sculpting positions at a lower level does not blur a fine mask.
    public mutating func commit(_ edited: Sculpt, at level: Int? = nil) throws {
        let target = level ?? activeLevel
        try checkLevel(target)
        let top = try hierarchy.topology(at: target)
        guard edited.topology === top || edited.topology.digest == top.digest else {
            throw ModelingError("This sculpt does not match level \(target) of the multires")
        }
        let previous = try sculpt(at: target)
        let sameTopology = edited.topology === previous.topology
        let changedVertPages = sameTopology ? edited.vertices.replaced(since: previous.vertices) : Array(0..<edited.pageCount)
        let changedGroupPages = sameTopology ? edited.groups.replaced(since: previous.groups) : Array(0..<edited.groups.pages.count)
        guard !changedVertPages.isEmpty || !changedGroupPages.isEmpty else { return }

        var movedPages: [Int] = []
        var maskChangedPages: [Int] = []
        for p in changedVertPages {
            let oldPtr = previous.vertices.table[p], newPtr = edited.vertices.table[p]
            var moved = false, masked = false
            for v in edited.vertices.range(p) {
                let a = oldPtr[v & 255], b = newPtr[v & 255]
                if a.xyz != b.xyz { moved = true }
                if a.w != b.w { masked = true }
            }
            if moved { movedPages.append(p) }
            if masked { maskChangedPages.append(p) }
        }
        var groupsChanged = false
        for p in changedGroupPages {
            let oldPtr = previous.groups.table[p], newPtr = edited.groups.table[p]
            for f in edited.groups.range(p) where oldPtr[f & 255] != newPtr[f & 255] {
                groupsChanged = true
                break
            }
            if groupsChanged { break }
        }
        guard !movedPages.isEmpty || !maskChangedPages.isEmpty || groupsChanged else { return }

        let newCache = cache.keeping(below: target)
        var nextCache = newCache
        if !movedPages.isEmpty {
            if target == 0 {
                var pos = cage.positions
                let map = hierarchy.sculptToCage
                for p in movedPages {
                    let ptr = edited.vertices.table[p]
                    for v in edited.vertices.range(p) { pos[Int(map[v])] = ptr[v & 255].xyz }
                }
                cage = try cage.moving(pos)
                nextCache.setDisplaced(0, level0Positions())
                digests.cage = nil
            } else {
                let smooth = try smoothPositions(at: target)
                displacements[target - 1] = multiresExtractDisplacements(from: smooth, to: edited.vertices,
                                                                         into: displacements[target - 1],
                                                                         pages: movedPages, topology: top)
                digests.markDisplacements(level: target, pages: movedPages)
                var disp = try evaluatePositions(at: target)
                for p in movedPages {
                    let page = SculptPages<V4>.Page(.zero)
                    let ptr = edited.vertices.table[p]
                    for v in edited.vertices.range(p) { page.base[v & 255] = V4(ptr[v & 255].xyz, 0) }
                    disp.replace(p, with: page)
                }
                nextCache.setSmooth(target, smooth)
                nextCache.setDisplaced(target, disp)
            }
        } else {
            if target > 0, let sm = cache.getSmooth(target) { nextCache.setSmooth(target, sm) }
            if let dp = cache.getDisplaced(target) { nextCache.setDisplaced(target, dp) }
            // Preserve higher levels' smooth/displaced positions when only masks or groups changed.
            if target < maxLevel {
                for k in (target + 1)...maxLevel {
                    if let sm = cache.getSmooth(k) { nextCache.setSmooth(k, sm) }
                    if let dp = cache.getDisplaced(k) { nextCache.setDisplaced(k, dp) }
                }
            }
        }

        if !maskChangedPages.isEmpty {
            let zero = Self.zeroMaskPage
            var nextMasks = try resampledMasks(at: target)
            for p in maskChangedPages {
                let ptr = edited.vertices.table[p], r = edited.vertices.range(p)
                var any = false
                for v in r where ptr[v & 255].w != 0 { any = true; break }
                if !any {
                    nextMasks.replace(p, with: zero)
                } else {
                    let page = SculptPages<Float>.Page(0)
                    for v in r {
                        let w = saturate(ptr[v & 255].w)
                        page.base[v & 255] = w == 0 ? 0 : w
                    }
                    nextMasks.replace(p, with: page)
                }
            }
            maskLevel = target
            masks = nextMasks
            digests.mask = nil
            nextCache = nextCache.keeping(below: target + 1, dropSculpts: true)
            if movedPages.isEmpty, target < maxLevel {
                for k in (target + 1)...maxLevel {
                    if let sm = cache.getSmooth(k) { nextCache.setSmooth(k, sm) }
                    if let dp = cache.getDisplaced(k) { nextCache.setDisplaced(k, dp) }
                }
            }
        }

        if groupsChanged {
            let zero = Self.zeroGroupPage
            var nextGroups = edited.groups
            for p in changedGroupPages {
                let ptr = edited.groups.table[p], r = edited.groups.range(p)
                var any = false
                for f in r where ptr[f & 255] != 0 { any = true; break }
                if !any { nextGroups.replace(p, with: zero) }
            }
            groupLevel = target
            groups = nextGroups
            digests.groups = nil
            nextCache = nextCache.keeping(below: target + 1, dropSculpts: true)
            if movedPages.isEmpty, target < maxLevel {
                for k in (target + 1)...maxLevel {
                    if let sm = cache.getSmooth(k) { nextCache.setSmooth(k, sm) }
                    if let dp = cache.getDisplaced(k) { nextCache.setDisplaced(k, dp) }
                }
            }
        }

        if edited.topology === top { nextCache.setSculpt(target, edited) }
        cache = nextCache
    }

    // MARK: Level operations

    /// Switch the active editing level (`0...maxLevel`).
    public mutating func setLevel(_ level: Int) throws {
        try checkLevel(level)
        activeLevel = level
    }

    /// Add `levels` subdivision levels (`1...(8 - maxLevel)`) with zero displacements and switch to the new top level.
    public mutating func subdivide(levels: Int = 1) throws {
        guard levels >= 1 else { throw ModelingError("subdivide count must be 1...\(Self.maximumLevel)") }
        let target = maxLevel + levels
        guard target <= Self.maximumLevel else {
            throw ModelingError("A multires sculpt holds at most \(Self.maximumLevel) subdivision levels; this already has \(maxLevel)")
        }
        let predicted = try MultiresHierarchy.predictCounts(cage: cage, upTo: target)
        for k in (maxLevel + 1)...target {
            displacements.append(SculptPages<MultiresOffset>(count: predicted[k].vertices, shared: MultiresOffset.zeroPage))
        }
        activeLevel = target
        digests.resize(levels: target)
    }

    /// Discard all subdivision levels above `activeLevel`.
    public mutating func deleteHigher() throws {
        guard activeLevel < maxLevel else { return }
        if maskLevel > activeLevel {
            masks = try resampledMasks(at: activeLevel)
            maskLevel = activeLevel
            digests.mask = nil
        }
        if groupLevel > activeLevel {
            groups = try resampledGroups(at: activeLevel)
            groupLevel = activeLevel
            digests.groups = nil
        }
        displacements.removeSubrange(activeLevel..<displacements.count)
        cache = cache.keeping(below: activeLevel + 1)
        digests.resize(levels: maxLevel)
    }

    /// Bake `activeLevel` into a new base cage, removing levels below it while
    /// re-encoding every level above it so the finest sculpted surface is preserved.
    public mutating func deleteLower() throws {
        guard activeLevel > 0 else { return }
        let drop = activeLevel, remaining = maxLevel - drop
        let tris = hierarchy.counts[drop].triangles
        guard tris <= PolyMesh.maximumTriangles else {
            throw ModelingError("Level \(drop) has \(tris) triangles; a base cage holds at most \(PolyMesh.maximumTriangles)")
        }
        let baseSculpt = try sculpt(at: drop)
        let newCage = try baseSculpt.polyMesh()

        // Snapshot evaluated positions of remaining higher levels before rebuilding hierarchy.
        var oldPositions: [SculptPages<V4>] = []
        if drop < maxLevel {
            for k in (drop + 1)...maxLevel {
                oldPositions.append(try evaluatePositions(at: k))
            }
        }
        let oldMaskLevel = maskLevel < drop ? drop : maskLevel
        let oldMasks = maskLevel < drop ? try resampledMasks(at: drop) : masks
        let oldGroupLevel = groupLevel < drop ? drop : groupLevel
        let oldGroups = groupLevel < drop ? try resampledGroups(at: drop) : groups

        let newHierarchy = try MultiresHierarchy(cage: newCage)
        // Build vertex and face bijections from newHierarchy[j] -> oldHierarchy[drop + j].
        let (vMaps, fMaps) = try Self.buildBijections(newHierarchy: newHierarchy, oldHierarchy: hierarchy,
                                                      offset: drop, count: remaining)

        var newDisplacements: [SculptPages<MultiresOffset>] = []
        var prevNewPos = SculptPages<V4>(count: newHierarchy.level0.vertexCount, padding: .zero) {
            V4(newCage.positions[Int(newHierarchy.sculptToCage[$0])], 0)
        }
        if remaining > 0 {
            for j in 1...remaining {
                let lvl = try newHierarchy.level(j)
                let smooth = SculptPages<V4>(count: lvl.topology.vertexCount, repeating: .zero)
                if j == 1 {
                    multiresSubdivideCage(newCage, cageToSculpt: newHierarchy.cageToSculpt, masks: nil, into: smooth, level1: lvl)
                } else {
                    multiresSubdivideLevel(prevNewPos, prevTopology: try newHierarchy.topology(at: j - 1), into: smooth, level: lvl)
                }
                let oldP = oldPositions[j - 1], map = vMaps[j]
                let target = SculptPages<V4>(count: lvl.topology.vertexCount, padding: .zero) { oldP[Int(map[$0])] }
                newDisplacements.append(multiresExtractDisplacements(from: smooth, to: target, topology: lvl.topology))
                prevNewPos = target
            }
        }

        let newMaskLevel = oldMaskLevel - drop
        let newMasks = Self.remapMasks(oldMasks, map: vMaps[newMaskLevel])
        let newGroupLevel = oldGroupLevel - drop
        let newGroups = Self.remapGroups(oldGroups, map: fMaps[newGroupLevel])

        cage = newCage
        hierarchy = newHierarchy
        activeLevel = 0
        displacements = newDisplacements
        maskLevel = newMaskLevel
        masks = newMasks
        groupLevel = newGroupLevel
        groups = newGroups
        cache = MultiresCache()
        digests = MultiresDigests()
    }

    /// Move the base cage toward the finest sculpted surface so displacements shrink,
    /// keeping the finest evaluated surface unchanged (to float precision).
    public mutating func applyBase() throws {
        guard maxLevel > 0 else { return }
        let top = maxLevel
        // Capture current surfaces at every level.
        var oldP: [SculptPages<V4>] = []
        var oldS: [SculptPages<V4>?] = [nil]
        for k in 0...top {
            oldP.append(try evaluatePositions(at: k))
            if k >= 1 { oldS.append(try smoothPositions(at: k)) }
        }
        // Check if any displacement is non-zero.
        guard displacements.contains(where: { d in d.pages.contains { $0 !== MultiresOffset.zeroPage } }) else { return }

        // Evaluate the undisplaced subdivided cage at the top level.
        var baseTop = oldP[0]
        for k in 1...top {
            let lvl = try hierarchy.level(k)
            let next = SculptPages<V4>(count: lvl.topology.vertexCount, repeating: .zero)
            if k == 1 {
                multiresSubdivideCage(cage, cageToSculpt: hierarchy.cageToSculpt, masks: nil, into: next, level1: lvl)
            } else {
                multiresSubdivideLevel(baseTop, prevTopology: try hierarchy.topology(at: k - 1), into: next, level: lvl)
            }
            baseTop = next
        }

        // Restrict the top-level delta `(oldP[top] - baseTop)` down to level 0 via full-weighting.
        let nTop = hierarchy.counts[top].vertices
        let delta0 = SculptArray<V3>(count: nTop, .zero)
        let oldTop = oldP[top], zeroTop = baseTop
        sculptParallel((nTop + 1023) / 1024, grain: 8) { block in
            for v in (block * 1024)..<min(nTop, (block + 1) * 1024) {
                delta0.base[v] = oldTop[v].xyz - zeroTop[v].xyz
            }
        }
        var delta = delta0
        for k in stride(from: top, through: 1, by: -1) {
            let lvl = try hierarchy.level(k), ct = lvl.topology, fromV = lvl.fromParentVertex
            let pCount = hierarchy.counts[k - 1].vertices
            let prev = delta, next = SculptArray<V3>(count: pCount, .zero)
            sculptParallel((pCount + 1023) / 1024, grain: 8) { block in
                for v in (block * 1024)..<min(pCount, (block + 1) * 1024) {
                    let cv = Int(fromV[v])
                    var sum = D3(prev[cv]) * 2.0, weight = 2.0
                    for i in ct.neighbors(cv) {
                        sum += D3(prev[Int(ct.ring[i])])
                        weight += 1.0
                    }
                    next.base[v] = V3(sum / weight)
                }
            }
            delta = next
        }

        // Solve `limit(delta0) ≈ delta` (or 1-step Catmull-Clark when top == 1) via damped Jacobi.
        let nCage = cage.vertexCount
        let cageTarget: [D3] = (0..<nCage).map { cv in
            let sv = Int(hierarchy.cageToSculpt[cv])
            return sv >= 0 ? D3(delta[sv]) : .zero
        }
        let fitLimit = Self.fitCageDelta(cage: cage, target: cageTarget, oneStep: top == 1)
        let newPositions = (0..<nCage).map { cv in cage.positions[cv] + V3(fitLimit[cv]) }
        guard newPositions.allSatisfy(PolyBuilder.valid) else {
            throw ModelingError("Applying base would move a cage vertex outside ±1000000 meters")
        }
        guard newPositions != cage.positions else { return }

        let newCage = try cage.moving(newPositions)
        let map0 = hierarchy.sculptToCage
        var newP0 = SculptPages<V4>(count: map0.count, padding: .zero) { V4(newPositions[Int(map0[$0])], 0) }
        let newCache = MultiresCache()
        newCache.setDisplaced(0, newP0)

        var newDisplacements = displacements
        for k in 1...top {
            let lvl = try hierarchy.level(k)
            let w = SculptPages<V4>(count: lvl.topology.vertexCount, repeating: .zero)
            if k == 1 {
                multiresSubdivideCage(newCage, cageToSculpt: hierarchy.cageToSculpt, masks: nil, into: w, level1: lvl)
            } else {
                multiresSubdivideLevel(newP0, prevTopology: try hierarchy.topology(at: k - 1), into: w, level: lvl)
            }
            let target: SculptPages<V4>
            if k == top {
                // Keep the finest sculpted surface exact.
                target = oldP[top]
            } else {
                // Shrink level k's displacement along the portion the moved cage absorbed.
                let sOld = oldS[k]!, pOld = oldP[k]
                let built = formParallelMap(w.pages.count, threads: sculptWorkers(w.pages.count)) { p -> SculptPages<V4>.Page in
                    let page = SculptPages<V4>.Page(copying: w.pages[p])
                    let sPtr = sOld.table[p], pPtr = pOld.table[p]
                    for v in w.range(p) {
                        let s = D3(sPtr[v & 255].xyz), p0 = D3(pPtr[v & 255].xyz), wn = D3(page.base[v & 255].xyz)
                        let disp = p0 - s
                        if disp == .zero { continue }
                        let push = wn - s
                        let pSq = multiresDot(push, push)
                        let t = pSq > 1e-24 ? min(1.0, max(0.0, multiresDot(disp, push) / pSq)) : 0.0
                        let remain = disp - push * t
                        let moved = wn + remain
                        page.base[v & 255] = V4(Float(moved.x), Float(moved.y), Float(moved.z), 0)
                    }
                    return page
                }
                var out = w
                for (p, page) in built.enumerated() { out.replace(p, with: page) }
                target = out
            }
            newDisplacements[k - 1] = multiresExtractDisplacements(from: w, to: target, topology: lvl.topology)
            newCache.setSmooth(k, w)
            newCache.setDisplaced(k, target)
            newP0 = target
        }

        cage = newCage
        displacements = newDisplacements
        cache = newCache
        digests = MultiresDigests()
    }

    /// Replace the base cage with one of identical topology (new positions, UVs, parts or creases).
    /// All tangent-space displacements remain attached and ride on the updated cage.
    public mutating func setCage(_ newCage: PolyMesh) throws {
        guard newCage.vertexCount == cage.vertexCount,
              newCage.faceStart == cage.faceStart,
              newCage.corners == cage.corners else {
            throw ModelingError("The new cage has different topology (\(newCage.vertexCount) vertices, \(newCage.faceCount) faces "
                + "vs \(cage.vertexCount), \(cage.faceCount)); use reproject(from:) to carry detail onto a new cage")
        }
        guard newCage.positions.allSatisfy(PolyBuilder.valid) else {
            throw ModelingError("Positions must be finite and within ±1000000 meters")
        }
        let topologyAttrsChanged = newCage.uvs != cage.uvs || newCage.parts != cage.parts || newCage.creases != cage.creases
        cage = newCage
        if topologyAttrsChanged {
            // Rebuilds UV/part/crease arrays while preserving the exact BFS + Morton vertex ordering.
            hierarchy = try MultiresHierarchy(cage: newCage)
        }
        cache = MultiresCache()
        digests.cage = nil
    }

    /// Replace only the base cage's vertex positions, keeping all displacements, UVs and topology.
    public mutating func setCagePositions(_ positions: [V3]) throws {
        guard positions.count == cage.vertexCount else {
            throw ModelingError("Expected \(cage.vertexCount) cage positions, got \(positions.count)")
        }
        if positions == cage.positions { return }
        cage = try cage.moving(positions)
        cache = MultiresCache()
        digests.cage = nil
    }

    // MARK: Export and baking

    /// Render mesh of `level` (default `activeLevel`) with smooth normals and UVs.
    public func mesh(at level: Int? = nil) throws -> Mesh {
        try sculpt(at: level).mesh()
    }

    /// Polygon mesh of `level` (default `activeLevel`). Refuses above `PolyMesh.maximumTriangles`.
    public func polyMesh(at level: Int? = nil) throws -> PolyMesh {
        let target = level ?? activeLevel
        try checkLevel(target)
        if target == 0 { return cage }
        return try sculpt(at: target).polyMesh()
    }

    /// Build the `DetailBakeInput` transferring detail from `highLevel` onto `lowLevel`.
    public func bakeInput(from highLevel: Int, to lowLevel: Int = 0) throws -> DetailBakeInput {
        guard (0...maxLevel).contains(lowLevel), (0...maxLevel).contains(highLevel), lowLevel < highLevel else {
            throw ModelingError("Baking needs 0 <= lowLevel < highLevel <= \(maxLevel) (got \(lowLevel) and \(highLevel))")
        }
        return DetailBakeInput(high: [DetailBakePart(mesh: try mesh(at: highLevel))],
                               low: [DetailBakePart(mesh: try mesh(at: lowLevel))])
    }

    /// Bake normal, displacement (`height`) and any other detail maps from `highLevel` onto `lowLevel`
    /// using the engine's `DetailBake`.
    public func bakeMaps(from highLevel: Int, to lowLevel: Int = 0, options: DetailBakeOptions,
                         progress: DetailBake.Progress? = nil) throws -> DetailBakeResult {
        try DetailBake.bake(bakeInput(from: highLevel, to: lowLevel), options: options, progress: progress)
    }

    // MARK: Helpers

    /// Solve `operator(x) ≈ target` on `cage` with damped Jacobi, keeping the step with lowest residual.
    static func fitCageDelta(cage: PolyMesh, target: [D3], oneStep: Bool) -> [D3] {
        let n = cage.vertexCount
        var x = target
        var faceAvg = [D3](repeating: .zero, count: cage.faceCount)
        func apply(_ v: [D3]) -> [D3] {
            for f in 0..<cage.faceCount {
                let r = cage.face(f)
                var s = D3.zero
                for h in r { s += v[cage.corners[h]] }
                faceAvg[f] = s / Double(r.count)
            }
            var out = [D3](repeating: .zero, count: n)
            for i in 0..<n {
                guard cage.vertexCorners[i] >= 0 else { continue }
                let p = v[i], around = cage.vertexEdges(i), k = Double(around.count)
                let faces = cage.vertexFaces(i)
                var q = D3.zero
                for f in faces { q += faceAvg[f] }
                q /= Double(faces.count)
                var r = D3.zero
                var creased = 0, sharpSum = 0.0, sharpInf = false
                var endA = D3.zero, endB = D3.zero
                for e in around {
                    let (a, b) = cage.edgeVertices(e), other = v[a == i ? b : a]
                    r += (p + other) * 0.5
                    let s = Double(cage.sharpness(e))
                    if s > 0 {
                        if creased == 0 { endA = other } else if creased == 1 { endB = other }
                        creased += 1
                        if s.isInfinite { sharpInf = true } else { sharpSum += s }
                    }
                }
                r /= k
                let smooth: D3
                if cage.isBoundary(vertex: i) {
                    smooth = p
                } else if oneStep {
                    smooth = (q + 2 * r + (k - 3) * p) / k
                } else {
                    smooth = ((k - 3) * p + 4 * r + 4 * q) / (k + 5)
                }
                if creased < 2 {
                    out[i] = smooth
                } else {
                    let w = sharpInf ? 1.0 : min(1.0, sharpSum / Double(creased))
                    let sharp: D3
                    if creased == 2 && faces.count > 1 {
                        sharp = oneStep ? (endA + 6 * p + endB) / 8 : (endA + 4 * p + endB) / 6
                    } else { sharp = p }
                    out[i] = smooth + (sharp - smooth) * w
                }
            }
            return out
        }
        func error(_ y: [D3]) -> Double {
            var sum = 0.0
            for i in 0..<n { let d = y[i] - target[i]; sum += multiresDot(d, d) }
            return sum
        }
        var best = x, bestErr = error(apply(x))
        for _ in 0..<12 {
            let y = apply(x)
            var next = x
            for i in 0..<n { next[i] = x[i] + (target[i] - y[i]) * 0.75 }
            let e = error(apply(next))
            if e < bestErr {
                bestErr = e
                best = next
                x = next
            } else { break }
        }
        return best
    }

    /// Build vertex and face bijections from `newHierarchy[0...count]` to `oldHierarchy[offset...(offset+count)]`,
    /// where `newHierarchy`'s cage was created from `oldHierarchy[offset]`'s `polyMesh()` (same vertex and face order).
    static func buildBijections(newHierarchy: MultiresHierarchy, oldHierarchy: MultiresHierarchy,
                                offset: Int, count: Int) throws -> (vertices: [SculptArray<Int32>], faces: [SculptArray<Int32>]) {
        // Level 0 of newHierarchy maps directly to oldHierarchy[offset].
        let v0 = SculptArray(newHierarchy.sculptToCage)
        let f0 = SculptArray(newHierarchy.level0FaceToCage)
        var vMaps = [v0], fMaps = [f0]
        guard count > 0 else { return (vMaps, fMaps) }

        let oldBaseTop = try oldHierarchy.topology(at: offset)
        let newCage = newHierarchy.cageTemplate
        for j in 1...count {
            let nl = try newHierarchy.level(j), ol = try oldHierarchy.level(offset + j)
            let prevV = vMaps[j - 1], prevF = fMaps[j - 1]
            let vMap = SculptArray<Int32>(count: nl.topology.vertexCount, -1)
            for nv in 0..<nl.fromParentVertex.count {
                let ov = Int(prevV[nv])
                vMap.base[Int(nl.fromParentVertex[nv])] = ol.fromParentVertex[ov]
            }
            if j == 1 {
                for ne in 0..<newCage.edgeCount {
                    let (a, b) = newCage.edgeVertices(ne)
                    let oe = Int(oldBaseTop.catmullClarkEdge(Int32(a), Int32(b), starts: ol.parentEdgeStarts))
                    vMap.base[Int(nl.fromParentEdge[ne])] = ol.fromParentEdge[oe]
                }
                for nf in 0..<newCage.faceCount {
                    vMap.base[Int(nl.fromParentFace[nf])] = ol.fromParentFace[nf]
                }
            } else {
                let prevNewTop = try newHierarchy.topology(at: j - 1)
                let prevOldTop = try oldHierarchy.topology(at: offset + j - 1)
                for a in 0..<prevNewTop.vertexCount {
                    var ne = Int(nl.parentEdgeStarts[a])
                    for i in prevNewTop.neighbors(a) where Int(prevNewTop.ring[i]) > a {
                        let b = Int(prevNewTop.ring[i])
                        let oe = Int(prevOldTop.catmullClarkEdge(prevV[a], prevV[b], starts: ol.parentEdgeStarts))
                        vMap.base[Int(nl.fromParentEdge[ne])] = ol.fromParentEdge[oe]
                        ne += 1
                    }
                }
                for nf in 0..<prevNewTop.faceCount {
                    vMap.base[Int(nl.fromParentFace[nf])] = ol.fromParentFace[Int(prevF[nf])]
                }
            }
            vMaps.append(vMap)
            fMaps.append(Self.matchFaces(newTopology: nl.topology, oldTopology: ol.topology, vMap: vMap))
        }
        return (vMaps, fMaps)
    }

    /// Match each quad of `newTopology` to the quad of `oldTopology` sharing the same 4 mapped vertices.
    static func matchFaces(newTopology: SculptTopology, oldTopology: SculptTopology,
                           vMap: SculptArray<Int32>) -> SculptArray<Int32> {
        let m = oldTopology.faceCount
        @inline(__always) func key(_ c: SIMD4<Int32>) -> SIMD4<Int32> {
            var a = c.x, b = c.y, d = c.z, e = c.w
            if a > b { swap(&a, &b) }; if d > e { swap(&d, &e) }
            if a > d { swap(&a, &d) }; if b > e { swap(&b, &e) }
            if b > d { swap(&b, &d) }
            return SIMD4(a, b, d, e)
        }
        var lookup: [SIMD4<Int32>: Int32] = [:]
        lookup.reserveCapacity(m)
        for f in 0..<m { lookup[key(oldTopology.faces[f])] = Int32(f) }
        let out = SculptArray<Int32>(count: newTopology.faceCount, 0)
        for f in 0..<newTopology.faceCount {
            let c = newTopology.faces[f]
            let mapped = SIMD4(vMap[Int(c.x)], vMap[Int(c.y)], vMap[Int(c.z)], c.w < 0 ? -1 : vMap[Int(c.w)])
            out.base[f] = lookup[key(mapped)] ?? 0
        }
        return out
    }

    static func remapMasks(_ old: SculptPages<Float>, map: SculptArray<Int32>) -> SculptPages<Float> {
        let zero = zeroMaskPage
        guard old.pages.contains(where: { $0 !== zero }) else {
            return SculptPages<Float>(count: map.count, shared: zero)
        }
        var out = SculptPages<Float>(count: map.count, shared: zero)
        for p in 0..<out.pages.count {
            let r = out.range(p)
            var page: SculptPages<Float>.Page?
            for v in r {
                let w = old[Int(map[v])]
                if w != 0 {
                    if page == nil { page = SculptPages<Float>.Page(0) }
                    page!.base[v & 255] = w
                }
            }
            if let page { out.replace(p, with: page) }
        }
        return out
    }

    static func remapGroups(_ old: SculptPages<Int32>, map: SculptArray<Int32>) -> SculptPages<Int32> {
        let zero = zeroGroupPage
        guard old.pages.contains(where: { $0 !== zero }) else {
            return SculptPages<Int32>(count: map.count, shared: zero)
        }
        var out = SculptPages<Int32>(count: map.count, shared: zero)
        for p in 0..<out.pages.count {
            let r = out.range(p)
            var page: SculptPages<Int32>.Page?
            for f in r {
                let g = old[Int(map[f])]
                if g != 0 {
                    if page == nil { page = SculptPages<Int32>.Page(0) }
                    page!.base[f & 255] = g
                }
            }
            if let page { out.replace(p, with: page) }
        }
        return out
    }
}
