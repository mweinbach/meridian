import Foundation

/// Cut a closed sculpt with a box or lasso swept along the view direction and
/// close the cut. Uses exact boolean intersection restricted to the cut zone so
/// untouched faces keep their exact vertices, dynamic lineage and attributes.
public struct SculptTrim: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// Remove everything inside the swept outline (difference).
        case remove
        /// Keep only what lies inside the swept outline (intersection).
        case keep
    }

    /// Closed outline in the picture, [0, 0] top left to [1, 1] bottom right, 3...4096 corners.
    public var outline: [V2]
    /// The eye the outline was drawn from. Give `lens` or `view`.
    public var lens: SculptLens?
    /// Or the preview picture the outline was read from.
    public var view: InspectionView?
    /// Remove the swept volume (default) or keep only what lies inside it.
    public var mode: Mode
    /// When true, sweep parallel to the view's forward direction through the plane of the sculpt's
    /// bounds center (so a horizontal edge makes a flat cut perpendicular to the view plane).
    /// When false (default), sweep along the lens's perspective frustum rays to match the screen outline.
    public var orthographic: Bool
    /// Target edge length in metres to retriangulate the cut cap (0.000001...1000000).
    /// Nil keeps the minimal cap triangles on plain sculpts, or matches the sculpt's edge length when dynamic.
    public var detail: Float?
    /// Face group assigned to the cut cap. Nil assigns one above the highest group in use.
    public var group: Int32?

    public init(outline: [V2], lens: SculptLens? = nil, view: InspectionView? = nil,
                mode: Mode = .remove, orthographic: Bool = false, detail: Float? = nil, group: Int32? = nil) {
        self.outline = outline
        self.lens = lens
        self.view = view
        self.mode = mode
        self.orthographic = orthographic
        self.detail = detail
        self.group = group
    }

    /// Convenience four-corner rectangle from two opposite corners in [0, 0]...[1, 1].
    public static func box(from a: V2, to b: V2, lens: SculptLens? = nil, view: InspectionView? = nil,
                           mode: Mode = .remove, orthographic: Bool = false, detail: Float? = nil, group: Int32? = nil) -> SculptTrim {
        let lo = pointwiseMin(a, b), hi = pointwiseMax(a, b)
        return SculptTrim(outline: [lo, V2(hi.x, lo.y), hi, V2(lo.x, hi.y)],
                          lens: lens, view: view, mode: mode, orthographic: orthographic, detail: detail, group: group)
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case outline, lens, view, mode, orthographic, detail, group }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "sculpt trim")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(outline: try c.decode([V2].self, forKey: .outline),
                  lens: try c.decodeIfPresent(SculptLens.self, forKey: .lens),
                  view: try c.decodeIfPresent(InspectionView.self, forKey: .view),
                  mode: try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .remove,
                  orthographic: try c.decodeIfPresent(Bool.self, forKey: .orthographic) ?? false,
                  detail: try c.decodeIfPresent(Float.self, forKey: .detail),
                  group: try c.decodeIfPresent(Int32.self, forKey: .group))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(outline, forKey: .outline)
        try c.encodeIfPresent(lens, forKey: .lens)
        try c.encodeIfPresent(view, forKey: .view)
        if mode != .remove { try c.encode(mode, forKey: .mode) }
        if orthographic { try c.encode(true, forKey: .orthographic) }
        try c.encodeIfPresent(detail, forKey: .detail)
        try c.encodeIfPresent(group, forKey: .group)
    }

    public func validate() throws {
        guard (3...4096).contains(outline.count),
              outline.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 16 && abs($0.y) <= 16 }) else {
            throw ModelingError("trim outline needs 3...4096 corners, each within ±16 pictures")
        }
        guard (lens == nil) != (view == nil) else {
            throw ModelingError("trim needs either lens or view")
        }
        try lens?.validate()
        try view?.validate()
        guard detail.map({ (1e-6...1e6).contains($0) }) != false else {
            throw ModelingError("trim detail must be 0.000001...1000000 m")
        }
        guard group.map({ (0...1_048_575).contains($0) }) != false else {
            throw ModelingError("trim group must be 0...1048575")
        }
    }
}

private struct TrimPatchTri {
    var a, b, c: Int32
    var group: Int32
    var part: UInt16
    /// Cutter plane index (`>= 0`) for cap triangles, or `-1` for side-0 cut triangles.
    var capPlane: Int
}

private struct TrimOpenEdge {
    var u, v: Int32
    /// Half-edge index `3 * f + k` on the surviving uncut dynamic face (`-1` for plain sculpts).
    var halfEdge: Int32
}

private struct TrimPatch {
    var triangles: [TrimPatchTri]
    var newPositions: [V4]
    var newBase: [V4]
}

extension Sculpt {
    /// Cut this closed sculpt with a swept box or lasso and close the cut.
    /// Keeps masks (interpolated along cut edges), face groups, material parts, untouched
    /// vertex positions, and (when active) dynamic-topology lineage.
    @discardableResult
    public mutating func apply(_ trim: SculptTrim) throws -> SculptChange {
        try trim.validate()
        guard isClosedSurface else {
            throw ModelingError("Trim needs a closed sculpt to close the cut; this one has open borders. Remesh it first, which closes them")
        }
        let cleaned = Self.cleanTrimOutline(trim.outline)
        guard cleaned.count >= 3 else {
            throw ModelingError("trim outline collapses to a line or point; draw an area with at least three distinct corners")
        }
        // Validate and triangulate the 2D simple polygon (right = u - 0.5, up = 0.5 - v).
        var polygon = cleaned.enumerated().map { i, uv in
            ProjectedCorner(x: Double(uv.x) - 0.5, y: 0.5 - Double(uv.y), index: UInt32(i))
        }
        do { try ProjectedCorner.validate(polygon) }
        catch { throw ModelingError("trim outline must be a simple non-self-intersecting polygon: \(error)") }
        var area2 = 0.0
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            area2 += a.x * b.y - b.x * a.y
        }
        guard abs(area2) > 1e-10 else {
            throw ModelingError("trim outline has zero area")
        }
        if area2 < 0 {
            polygon.reverse()
            for i in polygon.indices { polygon[i] = ProjectedCorner(x: polygon[i].x, y: polygon[i].y, index: UInt32(i)) }
        }
        var capIndices: [UInt32] = []
        var workPoly = polygon
        do { try ProjectedCorner.triangulate(&workPoly, into: &capIndices) }
        catch { throw ModelingError("trim outline could not be triangulated: \(error)") }
        guard capIndices.count == 3 * (polygon.count - 2) else {
            throw ModelingError("trim outline could not be triangulated cleanly")
        }

        let lens = trim.lens ?? SculptLens(trim.view!)
        let frame = lens.frame
        let box = bounds
        let boxCenter = (box.low + box.high) * 0.5
        let span = max((box.high - box.low).max(), 1e-4)
        var minZ = Float.infinity, maxZ = -Float.infinity
        for sx in 0..<2 {
            for sy in 0..<2 {
                for sz in 0..<2 {
                    let c = V3(sx == 0 ? box.low.x : box.high.x, sy == 0 ? box.low.y : box.high.y, sz == 0 ? box.low.z : box.high.z)
                    let z = dot(c - frame.eye, frame.forward)
                    minZ = min(minZ, z)
                    maxZ = max(maxZ, z)
                }
            }
        }
        if !trim.orthographic && maxZ <= 0 {
            if trim.mode == .keep { throw ModelingError("The trim would remove the entire sculpt") }
            return SculptChange(emptyFor: self)
        }
        let pad = max(span * 0.25, 1e-3)
        let zNear = trim.orthographic ? (minZ - pad) : max(span * 1e-3, minZ - pad)
        let zFar = maxZ + pad
        guard zFar > zNear else {
            if trim.mode == .keep { throw ModelingError("The trim would remove the entire sculpt") }
            return SculptChange(emptyFor: self)
        }
        let centerZ = max(span * 1e-3, dot(boxCenter - frame.eye, frame.forward))
        let k = polygon.count
        var cutterVerts: [Vertex] = []
        cutterVerts.reserveCapacity(2 * k)
        func point(for corner: ProjectedCorner, depth: Float) -> V3 {
            let scaleDepth = trim.orthographic ? centerZ : depth
            let reach = frame.extent * scaleDepth
            let offset = frame.right * (Float(corner.x) * 2 * reach * frame.aspect) + frame.up * (Float(corner.y) * 2 * reach)
            return frame.eye + frame.forward * depth + offset
        }
        for c in polygon { cutterVerts.append(Vertex(position: point(for: c, depth: zNear), normal: -frame.forward, uv: .zero)) }
        for c in polygon { cutterVerts.append(Vertex(position: point(for: c, depth: zFar), normal: frame.forward, uv: .zero)) }
        let capTriCount = capIndices.count / 3
        var cutterIndices: [UInt32] = []
        var cutterPlane: [Int] = []
        cutterIndices.reserveCapacity(2 * capIndices.count + 6 * k)
        cutterPlane.reserveCapacity(2 * capTriCount + 2 * k)
        cutterIndices.append(contentsOf: capIndices)
        cutterPlane.append(contentsOf: repeatElement(0, count: capTriCount))
        for t in stride(from: 0, to: capIndices.count, by: 3) {
            cutterIndices.append(UInt32(k) + capIndices[t])
            cutterIndices.append(UInt32(k) + capIndices[t + 2])
            cutterIndices.append(UInt32(k) + capIndices[t + 1])
            cutterPlane.append(1)
        }
        for i in 0..<k {
            let j = (i + 1) % k
            let n0 = UInt32(i), n1 = UInt32(j), f0 = UInt32(k + i), f1 = UInt32(k + j)
            cutterIndices.append(contentsOf: [n0, f0, f1, n0, f1, n1])
            cutterPlane.append(2 + i)
            cutterPlane.append(2 + i)
        }
        if Self.signedVolume(vertices: cutterVerts, indices: cutterIndices) < 0 {
            for t in stride(from: 0, to: cutterIndices.count, by: 3) { cutterIndices.swapAt(t + 1, t + 2) }
        }
        let cutter = Mesh(vertices: cutterVerts, indices: cutterIndices)

        // Build compact triangle array while keeping a direct map back to original vertex and face slots.
        let before = self
        let wasDynamic = isDynamicTopology
        let origVSlotCount = vertexSlotCount
        let origFSlotCount = faceSlotCount
        let hasBase = storesBase
        let hasParts = dynamic.map { $0.parts.count > 0 } ?? (topology.parts.count > 0)
        let flipSource = volume < 0
        var compactOf = [Int32](repeating: -1, count: origVSlotCount)
        var srcVerts: [Vertex] = []
        srcVerts.reserveCapacity(vertexCount)
        for v in 0..<origVSlotCount where isVertexAlive(v) {
            compactOf[v] = Int32(srcVerts.count)
            srcVerts.append(Vertex(position: position(v), normal: normal(v), uv: .zero))
        }
        var srcIndices: [UInt32] = []
        var srcTriFace: [Int] = []
        var srcTriOrigCorners: [SIMD3<Int32>] = []
        var faceFirstTri = [Int32](repeating: -1, count: origFSlotCount)
        var faceTriCount = [UInt8](repeating: 0, count: origFSlotCount)
        srcIndices.reserveCapacity(triangleCount * 3)
        srcTriFace.reserveCapacity(triangleCount)
        srcTriOrigCorners.reserveCapacity(triangleCount)
        var maxGroup: Int32 = 0
        for f in 0..<origFSlotCount where isFaceAlive(f) {
            let g = group(f)
            if g > maxGroup { maxGroup = g }
            faceFirstTri[f] = Int32(srcTriFace.count)
            func emit(_ a: Int32, _ b: Int32, _ c: Int32) {
                let ca = UInt32(compactOf[Int(a)]), cb = UInt32(compactOf[Int(b)]), cc = UInt32(compactOf[Int(c)])
                if flipSource { srcIndices.append(contentsOf: [ca, cc, cb]) }
                else { srcIndices.append(contentsOf: [ca, cb, cc]) }
                srcTriFace.append(f)
                srcTriOrigCorners.append(SIMD3(a, b, c))
            }
            if let d = dynamic {
                let t = d.faces[f]
                emit(t.x, t.y, t.z)
                faceTriCount[f] = 1
            } else {
                let c = topology.faces[f]
                emit(c.x, c.y, c.z)
                if c.w >= 0 {
                    emit(c.x, c.z, c.w)
                    faceTriCount[f] = 2
                } else {
                    faceTriCount[f] = 1
                }
            }
        }
        let sourceMesh = Mesh(vertices: srcVerts, indices: srcIndices)
        let capGroup = trim.group ?? (maxGroup + 1)

        func selfCrossError(at p: V3) -> ModelingError {
            ModelingError("The sculpt crosses itself where the trim passes near (\(p.x), \(p.y), \(p.z)). Smooth or voxel-remesh that area first, or move the trim line away from it")
        }
        func mapBooleanError(_ error: Error, point: V3?) -> ModelingError {
            let text = "\(error)"
            if text.contains("intersects itself") || text.contains("overlaps") || text.contains("zero-area") || text.contains("not closed") {
                return selfCrossError(at: point ?? boxCenter)
            }
            return ModelingError("Trim failed: \(text)")
        }

        let arrangement: MeshBooleanArrangement
        do {
            arrangement = try MeshBooleanArrangement(sourceMesh, cutter, allowDegenerateFirst: true)
        } catch {
            throw mapBooleanError(error, point: nil)
        }
        do {
            arrangement.intersect()
            try arrangement.refine()
            try arrangement.classify()
        } catch {
            throw mapBooleanError(error, point: arrangement.failurePoint)
        }

        let state0 = arrangement.sides[0], state1 = arrangement.sides[1]
        let srcTriCount = srcTriFace.count
        @inline(__always) func keeps(_ side: Int, _ standing: MeshBooleanStanding) -> Bool {
            switch (trim.mode, side, standing) {
            case (.remove, 0, .outside), (.remove, 0, .opposed), (.remove, 1, .inside): return true
            case (.keep, 0, .inside), (.keep, 0, .shared), (.keep, 1, .inside): return true
            default: return false
            }
        }

        if arrangement.statistics.intersectingPairs == 0 && arrangement.statistics.coplanarPairs == 0 {
            var anyKept = false, anyDropped = false
            for t in 0..<srcTriCount where !state0.topology.isDegenerate(t) && state0.alive[t] {
                if keeps(0, state0.standing[t]) { anyKept = true } else { anyDropped = true }
            }
            if !anyDropped && anyKept { return SculptChange(emptyFor: self) }
            if !anyKept { throw ModelingError("The trim would remove the entire sculpt") }
        }

        // Classify each source triangle: 0 = uncutKept, 1 = uncutDropped, 2 = cut, 3 = degenerate, 4 = degenerateCut.
        var triKind = [UInt8](repeating: 1, count: srcTriCount)
        for t in 0..<srcTriCount {
            if state0.topology.isDegenerate(t) { triKind[t] = 3 }
            else if state0.alive[t] { triKind[t] = keeps(0, state0.standing[t]) ? 0 : 1 }
            else { triKind[t] = 2 }
        }

        // Helper: 2D point-in-cutter test for purely degenerate shells.
        func insideCutter(_ p: V3) -> Bool {
            let rel = p - frame.eye
            let z = dot(rel, frame.forward)
            guard z >= zNear && z <= zFar else { return false }
            let scaleDepth = trim.orthographic ? centerZ : z
            let reach = frame.extent * scaleDepth
            guard reach > 0 else { return false }
            let x = Double(dot(rel, frame.right) / (2 * reach * frame.aspect))
            let y = Double(dot(rel, frame.up) / (2 * reach))
            var w = 0
            for i in polygon.indices {
                let a = polygon[i], b = polygon[(i + 1) % polygon.count]
                if a.y <= y {
                    if b.y > y && (b.x - a.x) * (y - a.y) - (x - a.x) * (b.y - a.y) > 0 { w += 1 }
                } else if b.y <= y && (b.x - a.x) * (y - a.y) - (x - a.x) * (b.y - a.y) < 0 {
                    w -= 1
                }
            }
            return w != 0
        }

        // Classify degenerate untouched triangles (e.g. two distinct original vertex slots sharing
        // bit-identical coordinates far from the cut) using combinatorial adjacency, never position welding.
        var hasDegenerate = false
        for knd in triKind where knd == 3 { hasDegenerate = true; break }
        if hasDegenerate {
            // Check whether any degenerate triangle's non-zero welded edge received a cut point.
            var splitEdgeKeys = Set<UInt64>()
            for (edgeIdx, pts) in state0.edgePoints where !pts.isEmpty {
                let slot = Int(state0.topology.slots(of: Int(edgeIdx)).first!)
                let a = arrangement.points.resolved(Int32(state0.topology.corners[slot]))
                let b = arrangement.points.resolved(Int32(state0.topology.corners[state0.topology.next(slot)]))
                splitEdgeKeys.insert(MeshBooleanArrangement.edgeKey(a, b))
            }
            for t in 0..<srcTriCount where triKind[t] == 3 {
                let c = srcTriOrigCorners[t]
                let p0 = arrangement.points.resolved(Int32(state0.topology.pointOfVertex[Int(compactOf[Int(c.x)])]))
                let p1 = arrangement.points.resolved(Int32(state0.topology.pointOfVertex[Int(compactOf[Int(c.y)])]))
                let p2 = arrangement.points.resolved(Int32(state0.topology.pointOfVertex[Int(compactOf[Int(c.z)])]))
                if (p0 != p1 && splitEdgeKeys.contains(MeshBooleanArrangement.edgeKey(p0, p1))) ||
                   (p1 != p2 && splitEdgeKeys.contains(MeshBooleanArrangement.edgeKey(p1, p2))) ||
                   (p2 != p0 && splitEdgeKeys.contains(MeshBooleanArrangement.edgeKey(p2, p0))) {
                    triKind[t] = 4
                }
            }
            // Build combinatorial edge adjacency only touching degenerate triangles.
            var edgeToTris: [UInt64: [Int]] = [:]
            func eKey(_ a: Int32, _ b: Int32) -> UInt64 { UInt64(UInt32(min(a, b))) << 32 | UInt64(UInt32(max(a, b))) }
            for t in 0..<srcTriCount where triKind[t] == 3 {
                let c = srcTriOrigCorners[t]
                for (a, b) in [(c.x, c.y), (c.y, c.z), (c.z, c.x)] { edgeToTris[eKey(a, b), default: []].append(t) }
            }
            for t in 0..<srcTriCount where triKind[t] != 3 {
                let c = srcTriOrigCorners[t]
                for (a, b) in [(c.x, c.y), (c.y, c.z), (c.z, c.x)] {
                    let key = eKey(a, b)
                    if edgeToTris[key] != nil { edgeToTris[key]!.append(t) }
                }
            }
            var queue: [Int] = []
            for t in 0..<srcTriCount where triKind[t] == 3 {
                let c = srcTriOrigCorners[t]
                var seed: UInt8?
                for (a, b) in [(c.x, c.y), (c.y, c.z), (c.z, c.x)] {
                    for nb in edgeToTris[eKey(a, b)] ?? [] where triKind[nb] == 0 || triKind[nb] == 1 {
                        seed = triKind[nb]
                        break
                    }
                    if seed != nil { break }
                }
                if let seed {
                    triKind[t] = seed
                    queue.append(t)
                }
            }
            var head = 0
            while head < queue.count {
                let t = queue[head]; head += 1
                let kind = triKind[t]
                let c = srcTriOrigCorners[t]
                for (a, b) in [(c.x, c.y), (c.y, c.z), (c.z, c.x)] {
                    for nb in edgeToTris[eKey(a, b)] ?? [] where triKind[nb] == 3 {
                        triKind[nb] = kind
                        queue.append(nb)
                    }
                }
            }
            // Any remaining degenerate triangle (all-degenerate shell or touching only cut faces): probe centroid.
            for t in 0..<srcTriCount where triKind[t] == 3 {
                let c = srcTriOrigCorners[t]
                let mid = (position(Int(c.x)) + position(Int(c.y)) + position(Int(c.z))) / 3
                let inside = insideCutter(mid)
                triKind[t] = (trim.mode == .remove ? !inside : inside) ? 0 : 1
            }
        }

        // Determine which original faces survive completely untouched (preserving quads on plain sculpts).
        var uncutFace = [Bool](repeating: false, count: origFSlotCount)
        var extraKeptSrcTris: [Int] = []
        for f in 0..<origFSlotCount where faceTriCount[f] > 0 {
            let t0 = Int(faceFirstTri[f])
            if faceTriCount[f] == 1 {
                uncutFace[f] = triKind[t0] == 0
            } else {
                let t1 = t0 + 1
                if triKind[t0] == 0 && triKind[t1] == 0 {
                    uncutFace[f] = true
                } else {
                    if triKind[t0] == 0 { extraKeptSrcTris.append(t0) }
                    if triKind[t1] == 0 { extraKeptSrcTris.append(t1) }
                }
            }
        }

        // Collect directed boundary half-edges of the surviving uncut region.
        var openBorder: [TrimOpenEdge] = []
        if let d = dynamic {
            for f in 0..<origFSlotCount where uncutFace[f] {
                let t = d.faces[f], tw = d.twins[f]
                for k in 0..<3 {
                    let g = tw[k]
                    if g < 0 || !uncutFace[SculptDynamic.faceOf(g)] {
                        openBorder.append(TrimOpenEdge(u: t[k], v: t[k == 2 ? 0 : k + 1], halfEdge: Int32(3 * f + k)))
                    }
                }
            }
        } else {
            var dirEdges = Set<UInt64>()
            for f in 0..<origFSlotCount where uncutFace[f] {
                let c = topology.faces[f], cnt = c.w < 0 ? 3 : 4
                for k in 0..<cnt {
                    dirEdges.insert(UInt64(UInt32(c[k])) << 32 | UInt64(UInt32(c[(k + 1) % cnt])))
                }
            }
            for f in 0..<origFSlotCount where uncutFace[f] {
                let c = topology.faces[f], cnt = c.w < 0 ? 3 : 4
                for k in 0..<cnt {
                    let u = c[k], v = c[(k + 1) % cnt]
                    if !dirEdges.contains(UInt64(UInt32(v)) << 32 | UInt64(UInt32(u))) {
                        openBorder.append(TrimOpenEdge(u: u, v: v, halfEdge: -1))
                    }
                }
            }
        }

        // Precompute exact boolean point ID -> original vertex slots touching the cut zone.
        var pidToOrig: [Int32: [Int32]] = [:]
        var origBitsToSlot: [SIMD3<UInt32>: Int32] = [:]
        func registerOrig(_ ov: Int32) {
            let pid = arrangement.points.resolved(Int32(state0.topology.pointOfVertex[Int(compactOf[Int(ov)])]))
            if var list = pidToOrig[pid] {
                if !list.contains(ov) { list.append(ov); pidToOrig[pid] = list }
            } else {
                pidToOrig[pid] = [ov]
            }
            let p = position(Int(ov)) + V3.zero
            let key = SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)
            if let existing = origBitsToSlot[key] {
                if existing != ov { origBitsToSlot[key] = -1 }
            } else {
                origBitsToSlot[key] = ov
            }
        }
        for e in openBorder { registerOrig(e.u); registerOrig(e.v) }
        for t in 0..<srcTriCount where triKind[t] == 2 {
            guard let range = state0.pieces[Int32(t)] else { continue }
            let origC = srcTriOrigCorners[t]
            let srcC = flipSource ? SIMD3(origC.x, origC.z, origC.y) : origC
            for face in range where state0.alive[face] && keeps(0, state0.standing[face]) {
                for i in 0..<3 {
                    let tag = Int(state0.faceTags[face * 3 + i])
                    if tag < 3 { registerOrig(srcC[tag]) }
                }
            }
        }
        for t in extraKeptSrcTris {
            let c = srcTriOrigCorners[t]
            registerOrig(c.x); registerOrig(c.y); registerOrig(c.z)
        }
        for t in 0..<srcTriCount where triKind[t] == 4 {
            let c = srcTriOrigCorners[t]
            registerOrig(c.x); registerOrig(c.y); registerOrig(c.z)
        }

        // Assemble local patch triangles (side-0 cut pieces + side-1 cap pieces), merging only
        // newly created vertices that round to bit-identical floats; fall back to exact point IDs
        // if rounding merges an edge into a non-manifold configuration.
        let reverseCap = (trim.mode == .remove) != flipSource
        let baseSlot = Int32(origVSlotCount)
        func assemble(mergeBitIdentical: Bool) -> (patch: TrimPatch, badPoint: V3?) {
            var newPos: [V4] = [], newBase: [V4] = [], maskSet: [Bool] = []
            var pidToVert: [Int32: Int32] = [:]
            var newBitsToVert: [SIMD3<UInt32>: Int32] = [:]
            func posOf(_ vid: Int32) -> V3 { vid < baseSlot ? position(Int(vid)) : newPos[Int(vid - baseSlot)].xyz }
            func resolveVertex(side: Int, srcTri: Int, tag: Int, pid: Int32, srcC: SIMD3<Int32>) -> Int32 {
                if side == 0 && tag < 3 { return srcC[tag] }
                if let ovs = pidToOrig[pid], ovs.count == 1 { return ovs[0] }
                if let existing = pidToVert[pid] {
                    if side == 0 && existing >= baseSlot && !maskSet[Int(existing - baseSlot)] {
                        interpolate(existing, from: srcTri)
                    }
                    return existing
                }
                let p = V3(arrangement.points.approximate[Int(pid)]) + V3.zero
                let key = SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)
                if mergeBitIdentical {
                    if let ov = origBitsToSlot[key], ov >= 0 {
                        pidToVert[pid] = ov
                        return ov
                    }
                    if let nv = newBitsToVert[key] {
                        pidToVert[pid] = nv
                        if side == 0 && nv >= baseSlot && !maskSet[Int(nv - baseSlot)] {
                            interpolate(nv, from: srcTri)
                        }
                        return nv
                    }
                }
                let vid = baseSlot + Int32(newPos.count)
                newPos.append(V4(p, 0))
                if hasBase { newBase.append(V4(p, 0)) }
                maskSet.append(false)
                pidToVert[pid] = vid
                if mergeBitIdentical { newBitsToVert[key] = vid }
                if side == 0 { interpolate(vid, from: srcTri) }
                return vid
            }
            func interpolate(_ vid: Int32, from srcTri: Int) {
                let idx = Int(vid - baseSlot)
                let p = newPos[idx].xyz
                let c = srcTriOrigCorners[srcTri]
                let pa = position(Int(c.x)), pb = position(Int(c.y)), pc = position(Int(c.z))
                let (bw, _) = TriangleGrid.closest(p, pa, pb, pc)
                let m = saturate(mask(Int(c.x)) * bw.x + mask(Int(c.y)) * bw.y + mask(Int(c.z)) * bw.z)
                newPos[idx].w = m
                if hasBase {
                    let ba = base[Int(c.x)], bb = base[Int(c.y)], bc = base[Int(c.z)]
                    newBase[idx] = V4(ba.xyz * bw.x + bb.xyz * bw.y + bc.xyz * bw.z, m)
                }
                maskSet[idx] = true
            }

            var tris: [TrimPatchTri] = []
            for t in extraKeptSrcTris {
                let c = srcTriOrigCorners[t], sf = srcTriFace[t]
                tris.append(TrimPatchTri(a: c.x, b: c.y, c: c.z, group: group(sf), part: hasParts ? UInt16(part(sf)) : 0, capPlane: -1))
            }
            for t in 0..<srcTriCount where triKind[t] == 2 {
                guard let range = state0.pieces[Int32(t)] else { continue }
                let origC = srcTriOrigCorners[t], sf = srcTriFace[t]
                let srcC = flipSource ? SIMD3(origC.x, origC.z, origC.y) : origC
                let g = group(sf), pt: UInt16 = hasParts ? UInt16(part(sf)) : 0
                for face in range where state0.alive[face] && keeps(0, state0.standing[face]) {
                    let v0 = resolveVertex(side: 0, srcTri: t, tag: Int(state0.faceTags[face * 3]), pid: state0.faceCorners[face * 3], srcC: srcC)
                    let v1 = resolveVertex(side: 0, srcTri: t, tag: Int(state0.faceTags[face * 3 + 1]), pid: state0.faceCorners[face * 3 + 1], srcC: srcC)
                    let v2 = resolveVertex(side: 0, srcTri: t, tag: Int(state0.faceTags[face * 3 + 2]), pid: state0.faceCorners[face * 3 + 2], srcC: srcC)
                    guard v0 != v1, v1 != v2, v2 != v0 else { continue }
                    if flipSource { tris.append(TrimPatchTri(a: v0, b: v2, c: v1, group: g, part: pt, capPlane: -1)) }
                    else { tris.append(TrimPatchTri(a: v0, b: v1, c: v2, group: g, part: pt, capPlane: -1)) }
                }
            }
            for t in 0..<srcTriCount where triKind[t] == 4 {
                let c = srcTriOrigCorners[t], sf = srcTriFace[t]
                let p0 = arrangement.points.resolved(Int32(state0.topology.pointOfVertex[Int(compactOf[Int(c.x)])]))
                let p1 = arrangement.points.resolved(Int32(state0.topology.pointOfVertex[Int(compactOf[Int(c.y)])]))
                let p2 = arrangement.points.resolved(Int32(state0.topology.pointOfVertex[Int(compactOf[Int(c.z)])]))
                let degPair: (Int32, Int32, Int32, Int32)? =
                    p0 == p1 ? (c.x, c.y, p0, p2) : (p1 == p2 ? (c.y, c.z, p1, p0) : (p2 == p0 ? (c.z, c.x, p2, p1) : nil))
                guard let (va, vb, pPair, pApex) = degPair, pPair != pApex else { continue }
                let eKey = MeshBooleanArrangement.edgeKey(pPair, pApex)
                var splitPids: [Int32] = []
                for (edgeIdx, pts) in state0.edgePoints where !pts.isEmpty {
                    let slot = Int(state0.topology.slots(of: Int(edgeIdx)).first!)
                    let a = arrangement.points.resolved(Int32(state0.topology.corners[slot]))
                    let b = arrangement.points.resolved(Int32(state0.topology.corners[state0.topology.next(slot)]))
                    if MeshBooleanArrangement.edgeKey(a, b) == eKey { splitPids.append(contentsOf: pts) }
                }
                guard !splitPids.isEmpty else { continue }
                let dir = arrangement.points.lexicographic(pPair, pApex)
                splitPids.sort { arrangement.points.lexicographic($0, $1) * dir < 0 }
                if let vp = pidToVert[splitPids[0]] ?? (pidToOrig[splitPids[0]]?.count == 1 ? pidToOrig[splitPids[0]]![0] : nil),
                   vp != va, vp != vb {
                    let inside = insideCutter(position(Int(va)))
                    if trim.mode == .remove ? !inside : inside {
                        tris.append(TrimPatchTri(a: va, b: vb, c: vp, group: group(sf), part: hasParts ? UInt16(part(sf)) : 0, capPlane: -1))
                    }
                }
            }
            for face in 0..<state1.alive.count where state1.alive[face] && keeps(1, state1.standing[face]) {
                let st = Int(state1.faceSource[face])
                let v0 = resolveVertex(side: 1, srcTri: st, tag: Int(state1.faceTags[face * 3]), pid: state1.faceCorners[face * 3], srcC: .zero)
                let v1 = resolveVertex(side: 1, srcTri: st, tag: Int(state1.faceTags[face * 3 + 1]), pid: state1.faceCorners[face * 3 + 1], srcC: .zero)
                let v2 = resolveVertex(side: 1, srcTri: st, tag: Int(state1.faceTags[face * 3 + 2]), pid: state1.faceCorners[face * 3 + 2], srcC: .zero)
                guard v0 != v1, v1 != v2, v2 != v0 else { continue }
                let plane = cutterPlane[st]
                if reverseCap { tris.append(TrimPatchTri(a: v0, b: v2, c: v1, group: capGroup, part: 0, capPlane: plane)) }
                else { tris.append(TrimPatchTri(a: v0, b: v1, c: v2, group: capGroup, part: 0, capPlane: plane)) }
            }
            // Cancel opposite-wound duplicate triangle pairs introduced by float rounding.
            tris = Self.cancelOppositeDuplicates(tris)
            let bad = Self.firstUnmatchedEdgePoint(openBorder: openBorder, patch: tris, position: posOf)
            return (TrimPatch(triangles: tris, newPositions: newPos, newBase: newBase), bad)
        }

        var assembled = assemble(mergeBitIdentical: true)
        if assembled.badPoint != nil {
            let exact = assemble(mergeBitIdentical: false)
            if exact.badPoint == nil {
                assembled = exact
            } else {
                throw selfCrossError(at: assembled.badPoint!)
            }
        }
        var patch = assembled.patch
        let anyUncut = uncutFace.contains(true)
        guard anyUncut || !patch.triangles.isEmpty else {
            throw ModelingError("The trim would remove the entire sculpt")
        }

        // Split any vertex whose surviving incident faces break into multiple disconnected fans
        // (for example, a cut kissing a saddle vertex from two sides).
        var faceCornerOverrides: [Int: SIMD3<Int32>] = [:]
        var borderEdges = openBorder
        if wasDynamic {
            splitPinchedPatchVertices(patch: &patch, uncutFace: uncutFace, openBorder: &borderEdges,
                                      overrides: &faceCornerOverrides, baseSlot: baseSlot, hasBase: hasBase)
        }

        // Refine planar caps to even equilateral-lattice triangles matching `capDetail`.
        let capDetail = trim.detail ?? (wasDynamic ? max(edgeLength, span / 256) : nil)
        if let capDetail, capDetail > 0, patch.triangles.contains(where: { $0.capPlane >= 0 }) {
            // Collapse grazing tiny cap-boundary edges and subdivide very long ones before meshing.
            Self.collapseShortCapBoundary(patch: &patch, openBorder: borderEdges, detail: capDetail,
                                          baseSlot: baseSlot, hasBase: hasBase,
                                          origVert: { vertices[Int($0)] }, origBase: { base[Int($0)] },
                                          origNeighbors: { self.neighbors(Int($0)).map(Int32.init) })
            Self.subdivideLongCapBoundary(patch: &patch, openBorder: borderEdges, detail: capDetail,
                                          baseSlot: baseSlot, hasBase: hasBase,
                                          origVert: { vertices[Int($0)] }, origBase: { base[Int($0)] })
            let planeCount = 2 + k
            var byPlane = [[SIMD3<Int32>]](repeating: [], count: planeCount)
            var keptNonCap: [TrimPatchTri] = []
            keptNonCap.reserveCapacity(patch.triangles.count)
            for t in patch.triangles {
                if t.capPlane >= 0 { byPlane[t.capPlane].append(SIMD3(t.a, t.b, t.c)) }
                else { keptNonCap.append(t) }
            }
            for p in 0..<planeCount where !byPlane[p].isEmpty {
                let budget = max(0, Self.maximumVertices - (vertexCount + patch.newPositions.count))
                let nextId = baseSlot + Int32(patch.newPositions.count)
                let newPosSnapshot = patch.newPositions
                let refined = try SculptTrimCap.refine(
                    triangles: byPlane[p],
                    position: { $0 < baseSlot ? self.position(Int($0)) : newPosSnapshot[Int($0 - baseSlot)].xyz },
                    detail: capDetail,
                    nextVertex: nextId,
                    maxNewVertices: budget
                )
                if let refined {
                    for pos in refined.addedPositions {
                        patch.newPositions.append(V4(pos, 0))
                        if hasBase { patch.newBase.append(V4(pos, 0)) }
                    }
                    for rt in refined.triangles {
                        keptNonCap.append(TrimPatchTri(a: rt.x, b: rt.y, c: rt.z, group: capGroup, part: 0, capPlane: p))
                    }
                } else {
                    for ot in byPlane[p] {
                        keptNonCap.append(TrimPatchTri(a: ot.x, b: ot.y, c: ot.z, group: capGroup, part: 0, capPlane: p))
                    }
                }
            }
            patch.triangles = keptNonCap
        }

        // Apply the validated patch.
        var next: Sculpt
        if wasDynamic {
            next = try applyDynamicTrimPatch(patch: patch, uncutFace: uncutFace, openBorder: borderEdges,
                                             overrides: faceCornerOverrides, baseSlot: baseSlot, hasBase: hasBase, hasParts: hasParts)
        } else {
            var parts = SculptParts()
            parts.positions.reserveCapacity(origVSlotCount + patch.newPositions.count)
            for v in 0..<origVSlotCount { parts.positions.append(vertices[v]) }
            parts.positions.append(contentsOf: patch.newPositions)
            if hasBase {
                parts.base.reserveCapacity(origVSlotCount + patch.newBase.count)
                for v in 0..<origVSlotCount { parts.base.append(base[v]) }
                parts.base.append(contentsOf: patch.newBase)
            }
            for f in 0..<origFSlotCount where uncutFace[f] {
                parts.faces.append(topology.faces[f])
                parts.groups.append(group(f))
                if hasParts { parts.parts.append(UInt16(part(f))) }
            }
            for t in patch.triangles {
                parts.faces.append(SIMD4(t.a, t.b, t.c, -1))
                parts.groups.append(t.group)
                if hasParts { parts.parts.append(t.part) }
            }
            guard !parts.faces.isEmpty else {
                throw ModelingError("The trim would remove the entire sculpt")
            }
            parts.splitFans()
            next = try Sculpt.build(parts).sculpt
        }
        let change = SculptChange(from: before, to: &next)
        self = next
        return change
    }

    // MARK: Local patch helpers

    /// Cancel opposite-wound duplicate triangle pairs (same 3 vertices, opposite orientation).
    private static func cancelOppositeDuplicates(_ tris: [TrimPatchTri]) -> [TrimPatchTri] {
        guard tris.count > 1 else { return tris }
        struct Key {
            var x, y, z: Int32
            var flipped: Bool
            var index: Int
        }
        var keys: [Key] = []
        keys.reserveCapacity(tris.count)
        for (i, t) in tris.enumerated() {
            var a = t.a, b = t.b, c = t.c
            var flip = false
            if a > b { swap(&a, &b); flip.toggle() }
            if b > c { swap(&b, &c); flip.toggle() }
            if a > b { swap(&a, &b); flip.toggle() }
            keys.append(Key(x: a, y: b, z: c, flipped: flip, index: i))
        }
        keys.sort {
            if $0.x != $1.x { return $0.x < $1.x }
            if $0.y != $1.y { return $0.y < $1.y }
            if $0.z != $1.z { return $0.z < $1.z }
            if $0.flipped != $1.flipped { return !$0.flipped }
            return $0.index < $1.index
        }
        var drop = [Bool](repeating: false, count: tris.count)
        var i = 0, dropped = 0
        while i < keys.count {
            var j = i + 1
            while j < keys.count && keys[j].x == keys[i].x && keys[j].y == keys[i].y && keys[j].z == keys[i].z { j += 1 }
            if j - i >= 2 {
                var lo = i, hi = j - 1
                while lo < hi && !keys[lo].flipped && keys[hi].flipped {
                    drop[keys[lo].index] = true
                    drop[keys[hi].index] = true
                    dropped += 2
                    lo += 1; hi -= 1
                }
            }
            i = j
        }
        guard dropped > 0 else { return tris }
        return tris.indices.compactMap { drop[$0] ? nil : tris[$0] }
    }

    /// Returns the midpoint of the first unmatched or non-manifold edge in `openBorder ∪ patch`, or nil if valid.
    private static func firstUnmatchedEdgePoint(openBorder: [TrimOpenEdge], patch: [TrimPatchTri], position: (Int32) -> V3) -> V3? {
        var edges: [(low: Int32, high: Int32, forward: Bool)] = []
        edges.reserveCapacity(openBorder.count + patch.count * 3)
        for e in openBorder { edges.append(e.u < e.v ? (e.u, e.v, true) : (e.v, e.u, false)) }
        for t in patch {
            for (u, v) in [(t.a, t.b), (t.b, t.c), (t.c, t.a)] {
                edges.append(u < v ? (u, v, true) : (v, u, false))
            }
        }
        edges.sort {
            if $0.low != $1.low { return $0.low < $1.low }
            if $0.high != $1.high { return $0.high < $1.high }
            return $0.forward && !$1.forward
        }
        var i = 0
        while i < edges.count {
            var j = i + 1
            while j < edges.count && edges[j].low == edges[i].low && edges[j].high == edges[i].high { j += 1 }
            if j - i != 2 || edges[i].forward == edges[i + 1].forward {
                return (position(edges[i].low) + position(edges[i].high)) * 0.5
            }
            i = j
        }
        return nil
    }

    /// Collapse very short cap-boundary edges (`< 0.4 * detail`) created where the cut plane
    /// barely grazes a sculpt triangle, keeping original sculpt vertices, sharp cap corners and
    /// multi-plane crease vertices fixed so the rim stays crisp without sliver triangles.
    private static func collapseShortCapBoundary(patch: inout TrimPatch, openBorder: [TrimOpenEdge], detail: Float,
                                                 baseSlot: Int32, hasBase: Bool,
                                                 origVert: (Int32) -> V4, origBase: (Int32) -> V4,
                                                 origNeighbors: (Int32) -> [Int32]) {
        let minLen = detail * 0.4
        let minLen2 = Double(minLen) * Double(minLen)
        let maxLen2 = Double(detail * detail) * 1.96
        guard minLen2 > 0 else { return }
        func getV(_ id: Int32) -> V4 { id < baseSlot ? origVert(id) : patch.newPositions[Int(id - baseSlot)] }
        func getB(_ id: Int32) -> V4 { id < baseSlot ? origBase(id) : patch.newBase[Int(id - baseSlot)] }
        @inline(__always) func crossD(_ a: D3, _ b: D3) -> D3 {
            D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        }

        // Fixed neighbor sets from `openBorder` (original vertices only).
        var borderNeighbors: [Int32: Set<Int32>] = [:]
        var borderEdgeSet = Set<UInt64>()
        for e in openBorder {
            borderNeighbors[e.u, default: []].insert(e.v)
            borderNeighbors[e.v, default: []].insert(e.u)
            borderEdgeSet.insert(UInt64(UInt32(min(e.u, e.v))) << 32 | UInt64(UInt32(max(e.u, e.v))))
        }

        for _ in 0..<2 {
            let m = patch.triangles.count
            var alive = [Bool](repeating: true, count: m)
            var halfMap: [UInt64: Int] = [:]
            var incident: [Int32: [Int]] = [:]
            var planeNormal: [Int: D3] = [:]
            var planeTriCount: [Int: Int] = [:]
            var vertPlanes: [Int32: Int] = [:] // plane index, or -2 if vertex touches multiple cap planes
            halfMap.reserveCapacity(m * 6)
            for ti in 0..<m {
                let t = patch.triangles[ti]
                halfMap[UInt64(UInt32(t.a)) << 32 | UInt64(UInt32(t.b))] = ti
                halfMap[UInt64(UInt32(t.b)) << 32 | UInt64(UInt32(t.c))] = ti
                halfMap[UInt64(UInt32(t.c)) << 32 | UInt64(UInt32(t.a))] = ti
                incident[t.a, default: []].append(ti)
                incident[t.b, default: []].append(ti)
                incident[t.c, default: []].append(ti)
                if t.capPlane >= 0 {
                    let pa = D3(getV(t.a).xyz), pb = D3(getV(t.b).xyz), pc = D3(getV(t.c).xyz)
                    planeNormal[t.capPlane, default: .zero] += crossD(pb - pa, pc - pa)
                    planeTriCount[t.capPlane, default: 0] += 1
                    for vid in [t.a, t.b, t.c] {
                        if let prev = vertPlanes[vid] {
                            if prev != t.capPlane { vertPlanes[vid] = -2 }
                        } else {
                            vertPlanes[vid] = t.capPlane
                        }
                    }
                }
            }
            var candidates: [(u: Int32, v: Int32, len2: Double, key: SIMD3<Double>)] = []
            for ti in 0..<m where patch.triangles[ti].capPlane >= 0 {
                let t = patch.triangles[ti]
                for (u, v) in [(t.a, t.b), (t.b, t.c), (t.c, t.a)] {
                    guard u >= baseSlot || v >= baseSlot else { continue }
                    guard vertPlanes[u] == t.capPlane && vertPlanes[v] == t.capPlane else { continue }
                    let uKey = UInt64(UInt32(min(u, v))) << 32 | UInt64(UInt32(max(u, v)))
                    guard !borderEdgeSet.contains(uKey) else { continue }
                    guard let opp = halfMap[UInt64(UInt32(v)) << 32 | UInt64(UInt32(u))],
                          patch.triangles[opp].capPlane < 0 else { continue }
                    let pu = D3(getV(u).xyz), pv = D3(getV(v).xyz), d = pv - pu
                    let l2 = (d * d).sum()
                    guard l2 < minLen2 else { continue }
                    let mid = (pu + pv) * 0.5
                    candidates.append((u, v, l2, SIMD3(abs(mid.x), mid.y, mid.z)))
                }
            }
            guard !candidates.isEmpty else { break }
            candidates.sort {
                if $0.len2 != $1.len2 { return $0.len2 < $1.len2 }
                if $0.key.x != $1.key.x { return $0.key.x < $1.key.x }
                if $0.key.y != $1.key.y { return $0.key.y < $1.key.y }
                if $0.key.z != $1.key.z { return $0.key.z < $1.key.z }
                return min($0.u, $0.v) < min($1.u, $1.v)
            }

            func opposite(_ ti: Int, _ a: Int32, _ b: Int32) -> Int32? {
                let t = patch.triangles[ti]
                if t.a == a && t.b == b { return t.c }
                if t.b == a && t.c == b { return t.a }
                if t.c == a && t.a == b { return t.b }
                return nil
            }
            func neighborsOf(_ x: Int32) -> Set<Int32> {
                var s = borderNeighbors[x] ?? Set<Int32>()
                if x < baseSlot { s.formUnion(origNeighbors(x)) }
                for ti in incident[x] ?? [] where alive[ti] {
                    let t = patch.triangles[ti]
                    if t.a != x { s.insert(t.a) }
                    if t.b != x { s.insert(t.b) }
                    if t.c != x { s.insert(t.c) }
                }
                return s
            }
            func boundaryTurnSharp(_ x: Int32, plane: Int) -> Bool {
                var incoming: Int32 = -1, outgoing: Int32 = -1
                for ti in incident[x] ?? [] where alive[ti] && patch.triangles[ti].capPlane == plane {
                    let t = patch.triangles[ti]
                    for (a, b) in [(t.a, t.b), (t.b, t.c), (t.c, t.a)] {
                        guard let opp = halfMap[UInt64(UInt32(b)) << 32 | UInt64(UInt32(a))],
                              alive[opp], patch.triangles[opp].capPlane < 0 else { continue }
                        if a == x { outgoing = b }
                        if b == x { incoming = a }
                    }
                }
                guard incoming >= 0 && outgoing >= 0 && incoming != outgoing else { return true }
                let px = D3(getV(x).xyz), d0 = px - D3(getV(incoming).xyz), d1 = D3(getV(outgoing).xyz) - px
                let l0 = (d0 * d0).sum(), l1 = (d1 * d1).sum()
                guard l0 > 0 && l1 > 0 else { return false }
                let dp = (d0 * d1).sum()
                return dp <= 0 || dp * dp < 0.75 * l0 * l1 // turning > 30 degrees
            }

            var collapsed = 0
            for cand in candidates {
                let u = cand.u, v = cand.v
                guard let tCap = halfMap[UInt64(UInt32(u)) << 32 | UInt64(UInt32(v))], alive[tCap],
                      let tSide = halfMap[UInt64(UInt32(v)) << 32 | UInt64(UInt32(u))], alive[tSide],
                      let wCap = opposite(tCap, u, v), let wSide = opposite(tSide, v, u), wCap != wSide else { continue }
                let plane = patch.triangles[tCap].capPlane
                guard plane >= 0, (planeTriCount[plane] ?? 0) > 1, patch.triangles[tSide].capPlane < 0 else { continue }
                guard let pNorm = planeNormal[plane], (pNorm * pNorm).sum() > 0 else { continue }
                let pu = D3(getV(u).xyz), pv = D3(getV(v).xyz), d = pv - pu
                guard (d * d).sum() < minLen2 else { continue }
                let uSharp = boundaryTurnSharp(u, plane: plane), vSharp = boundaryTurnSharp(v, plane: plane)
                let uPinned = u < baseSlot || uSharp, vPinned = v < baseSlot || vSharp
                guard !(uPinned && vPinned) else { continue }
                // Link condition: N(u) ∩ N(v) == {wCap, wSide}.
                let nu = neighborsOf(u), nv = neighborsOf(v)
                var shared = 0, linkOk = true
                for x in nv where nu.contains(x) {
                    if x != wCap && x != wSide { linkOk = false; break }
                    shared += 1
                }
                guard linkOk && shared == 2 else { continue }
                // Ensure opposite vertices keep at least one incident face after collapse.
                guard (incident[wCap]?.contains { alive[$0] && $0 != tCap } ?? false) || wCap < baseSlot else { continue }
                guard (incident[wSide]?.contains { alive[$0] && $0 != tSide } ?? false) || wSide < baseSlot else { continue }

                // Choose kept vertex and target position (original vertices and sharp corners never move).
                let keep: Int32, drop: Int32, targetV: V4, targetB: V4
                let vu = getV(u), vv = getV(v)
                let bu = hasBase ? getB(u) : .zero, bv = hasBase ? getB(v) : .zero
                if uPinned {
                    (keep, drop, targetV, targetB) = (u, v, vu, bu)
                } else if vPinned {
                    (keep, drop, targetV, targetB) = (v, u, vv, bv)
                } else {
                    (keep, drop) = (u, v)
                    targetV = V4((vu.xyz + vv.xyz) * 0.5, saturate((vu.w + vv.w) * 0.5))
                    targetB = hasBase ? V4((bu.xyz + bv.xyz) * 0.5, saturate((bu.w + bv.w) * 0.5)) : .zero
                }
                let pNew = D3(targetV.xyz)
                // Validate that incident side-0 and cap triangles remain unflipped and not over-stretched.
                var geomOk = true
                for vid in [u, v] where geomOk {
                    for ti in incident[vid] ?? [] where alive[ti] && ti != tCap && ti != tSide {
                        let t = patch.triangles[ti]
                        let oa = D3(getV(t.a).xyz), ob = D3(getV(t.b).xyz), oc = D3(getV(t.c).xyz)
                        let na = (t.a == u || t.a == v) ? pNew : oa
                        let nb = (t.b == u || t.b == v) ? pNew : ob
                        let nc = (t.c == u || t.c == v) ? pNew : oc
                        if t.capPlane < 0 {
                            let nOld = crossD(ob - oa, oc - oa), nNew = crossD(nb - na, nc - na)
                            let aOld = (nOld * nOld).sum(), aNew = (nNew * nNew).sum()
                            if aNew <= 1e-24 { geomOk = false; break }
                            if aOld > 1e-24 {
                                let dp = (nOld * nNew).sum()
                                if dp <= 0 || dp * dp < 0.25 * aOld * aNew { geomOk = false; break }
                            }
                        } else {
                            let nNew = crossD(nb - na, nc - na)
                            let aNew = (nNew * nNew).sum()
                            if aNew <= 1e-24 || (nNew * pNorm).sum() <= 0 { geomOk = false; break }
                            // Keep cap-boundary edge from growing past 1.4 * detail.
                            for (a, b) in [(t.a, t.b), (t.b, t.c), (t.c, t.a)] where a == vid || b == vid {
                                if let opp = halfMap[UInt64(UInt32(b)) << 32 | UInt64(UInt32(a))],
                                   alive[opp], patch.triangles[opp].capPlane < 0 {
                                    let other = a == vid ? b : a
                                    let e = D3(getV(other).xyz) - pNew
                                    if (e * e).sum() > maxLen2 { geomOk = false; break }
                                }
                            }
                        }
                    }
                }
                guard geomOk else { continue }

                // Execute collapse: remove tCap and tSide, redirect drop -> keep in surviving triangles.
                alive[tCap] = false
                alive[tSide] = false
                planeTriCount[plane, default: 1] -= 1
                for dead in [tCap, tSide] {
                    let t = patch.triangles[dead]
                    halfMap.removeValue(forKey: UInt64(UInt32(t.a)) << 32 | UInt64(UInt32(t.b)))
                    halfMap.removeValue(forKey: UInt64(UInt32(t.b)) << 32 | UInt64(UInt32(t.c)))
                    halfMap.removeValue(forKey: UInt64(UInt32(t.c)) << 32 | UInt64(UInt32(t.a)))
                }
                if keep >= baseSlot {
                    patch.newPositions[Int(keep - baseSlot)] = targetV
                    if hasBase { patch.newBase[Int(keep - baseSlot)] = targetB }
                }
                for ti in incident[drop] ?? [] where alive[ti] {
                    var t = patch.triangles[ti]
                    halfMap.removeValue(forKey: UInt64(UInt32(t.a)) << 32 | UInt64(UInt32(t.b)))
                    halfMap.removeValue(forKey: UInt64(UInt32(t.b)) << 32 | UInt64(UInt32(t.c)))
                    halfMap.removeValue(forKey: UInt64(UInt32(t.c)) << 32 | UInt64(UInt32(t.a)))
                    if t.a == drop { t.a = keep }
                    if t.b == drop { t.b = keep }
                    if t.c == drop { t.c = keep }
                    patch.triangles[ti] = t
                    halfMap[UInt64(UInt32(t.a)) << 32 | UInt64(UInt32(t.b))] = ti
                    halfMap[UInt64(UInt32(t.b)) << 32 | UInt64(UInt32(t.c))] = ti
                    halfMap[UInt64(UInt32(t.c)) << 32 | UInt64(UInt32(t.a))] = ti
                    incident[keep, default: []].append(ti)
                }
                incident.removeValue(forKey: drop)
                collapsed += 1
            }
            guard collapsed > 0 else { break }
            patch.triangles = (0..<m).compactMap { alive[$0] ? patch.triangles[$0] : nil }
        }
    }

    /// Subdivide cap-boundary edges longer than `1.45 * detail` that join a cap face to a side-0 cut face,
    /// splitting both adjacent triangles equally so no T-junction is introduced.
    private static func subdivideLongCapBoundary(patch: inout TrimPatch, openBorder: [TrimOpenEdge], detail: Float,
                                                 baseSlot: Int32, hasBase: Bool,
                                                 origVert: (Int32) -> V4, origBase: (Int32) -> V4) {
        let maxLen = detail * 1.45
        let stepLen = detail * 1.15
        let maxLen2 = maxLen * maxLen
        func getV(_ id: Int32) -> V4 { id < baseSlot ? origVert(id) : patch.newPositions[Int(id - baseSlot)] }
        func getB(_ id: Int32) -> V4 { id < baseSlot ? origBase(id) : patch.newBase[Int(id - baseSlot)] }
        var borderSet = Set<UInt64>()
        for e in openBorder {
            borderSet.insert(UInt64(UInt32(min(e.u, e.v))) << 32 | UInt64(UInt32(max(e.u, e.v))))
        }
        // Build directed half-edge -> (triangle index, local corner) map for patch triangles.
        var halfMap: [UInt64: Int] = [:]
        halfMap.reserveCapacity(patch.triangles.count * 6)
        for (ti, t) in patch.triangles.enumerated() {
            halfMap[UInt64(UInt32(t.a)) << 32 | UInt64(UInt32(t.b))] = ti
            halfMap[UInt64(UInt32(t.b)) << 32 | UInt64(UInt32(t.c))] = ti
            halfMap[UInt64(UInt32(t.c)) << 32 | UInt64(UInt32(t.a))] = ti
        }
        var work: [(Int32, Int32)] = []
        for t in patch.triangles where t.capPlane >= 0 {
            for (u, v) in [(t.a, t.b), (t.b, t.c), (t.c, t.a)] {
                let uKey = UInt64(UInt32(min(u, v))) << 32 | UInt64(UInt32(max(u, v)))
                guard !borderSet.contains(uKey) else { continue }
                guard let opp = halfMap[UInt64(UInt32(v)) << 32 | UInt64(UInt32(u))],
                      patch.triangles[opp].capPlane < 0 else { continue }
                let d = getV(v).xyz - getV(u).xyz
                if dot(d, d) > maxLen2 { work.append((u, v)) }
            }
        }
        guard !work.isEmpty else { return }
        work.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        func splitTri(_ ti: Int, edge u: Int32, _ v: Int32, mids: [Int32]) {
            let t = patch.triangles[ti]
            let w: Int32
            if t.a == u && t.b == v { w = t.c }
            else if t.b == u && t.c == v { w = t.a }
            else if t.c == u && t.a == v { w = t.b }
            else { return }
            halfMap.removeValue(forKey: UInt64(UInt32(u)) << 32 | UInt64(UInt32(v)))
            var chain = [u]
            chain.append(contentsOf: mids)
            chain.append(v)
            for s in 0..<(chain.count - 1) {
                let nt = TrimPatchTri(a: chain[s], b: chain[s + 1], c: w, group: t.group, part: t.part, capPlane: t.capPlane)
                let idx: Int
                if s == 0 {
                    idx = ti
                    patch.triangles[ti] = nt
                } else {
                    idx = patch.triangles.count
                    patch.triangles.append(nt)
                }
                halfMap[UInt64(UInt32(nt.a)) << 32 | UInt64(UInt32(nt.b))] = idx
                halfMap[UInt64(UInt32(nt.b)) << 32 | UInt64(UInt32(nt.c))] = idx
                halfMap[UInt64(UInt32(nt.c)) << 32 | UInt64(UInt32(nt.a))] = idx
            }
        }
        for (u, v) in work {
            let fwdKey = UInt64(UInt32(u)) << 32 | UInt64(UInt32(v))
            let revKey = UInt64(UInt32(v)) << 32 | UInt64(UInt32(u))
            guard let tCap = halfMap[fwdKey], let tSide = halfMap[revKey] else { continue }
            let vu = getV(u), vv = getV(v)
            let len = length(vv.xyz - vu.xyz)
            let steps = min(1024, max(2, Int((len / stepLen).rounded(.up))))
            guard patch.newPositions.count + steps - 1 < Self.maximumVertices else { break }
            let bu = hasBase ? getB(u) : .zero, bv = hasBase ? getB(v) : .zero
            var mids: [Int32] = []
            mids.reserveCapacity(steps - 1)
            for s in 1..<steps {
                let frac = Float(s) / Float(steps)
                let vid = baseSlot + Int32(patch.newPositions.count)
                patch.newPositions.append(V4(mix(vu.xyz, vv.xyz, frac), saturate(vu.w + (vv.w - vu.w) * frac)))
                if hasBase { patch.newBase.append(V4(mix(bu.xyz, bv.xyz, frac), saturate(bu.w + (bv.w - bu.w) * frac))) }
                mids.append(vid)
            }
            splitTri(tCap, edge: u, v, mids: mids)
            splitTri(tSide, edge: v, u, mids: mids.reversed())
        }
    }

    /// Split any vertex touched by `patch` whose combined uncut + patch incident faces form multiple fans.
    private func splitPinchedPatchVertices(patch: inout TrimPatch, uncutFace: [Bool], openBorder: inout [TrimOpenEdge],
                                           overrides: inout [Int: SIMD3<Int32>], baseSlot: Int32, hasBase: Bool) {
        guard let d = dynamic else { return }
        var patchVerts: [Int32: [Int]] = [:]
        for (ti, t) in patch.triangles.enumerated() {
            patchVerts[t.a, default: []].append(ti)
            patchVerts[t.b, default: []].append(ti)
            patchVerts[t.c, default: []].append(ti)
        }
        let sortedVerts = patchVerts.keys.sorted()
        for v in sortedVerts {
            struct Spoke { var isPatch: Bool; var id: Int; var next: Int32; var prev: Int32 }
            var spokes: [Spoke] = []
            if let pList = patchVerts[v] {
                for ti in pList {
                    let t = patch.triangles[ti]
                    if t.a == v { spokes.append(Spoke(isPatch: true, id: ti, next: t.b, prev: t.c)) }
                    else if t.b == v { spokes.append(Spoke(isPatch: true, id: ti, next: t.c, prev: t.a)) }
                    else if t.c == v { spokes.append(Spoke(isPatch: true, id: ti, next: t.a, prev: t.b)) }
                }
            }
            if v < baseSlot && d.isVertexAlive(Int(v)) {
                d.forEachNeighbor(Int(v)) { _, f in
                    guard f >= 0, uncutFace[Int(f)] else { return }
                    let tri = overrides[Int(f)] ?? {
                        let t = d.faces[Int(f)]; return SIMD3(t.x, t.y, t.z)
                    }()
                    if tri.x == v { spokes.append(Spoke(isPatch: false, id: Int(f), next: tri.y, prev: tri.z)) }
                    else if tri.y == v { spokes.append(Spoke(isPatch: false, id: Int(f), next: tri.z, prev: tri.x)) }
                    else if tri.z == v { spokes.append(Spoke(isPatch: false, id: Int(f), next: tri.x, prev: tri.y)) }
                }
            }
            guard spokes.count > 1 else { continue }
            var parent = Array(spokes.indices)
            func find(_ x: Int) -> Int {
                var x = x
                while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
                return x
            }
            for i in spokes.indices {
                for j in spokes.indices where j != i && spokes[i].prev == spokes[j].next {
                    let ri = find(i), rj = find(j)
                    if ri != rj { parent[max(ri, rj)] = min(ri, rj) }
                }
            }
            var roots = Set<Int>()
            for i in spokes.indices { roots.insert(find(i)) }
            guard roots.count > 1 else { continue }
            // Keep the fan containing the most surviving uncut faces (ties -> lowest root) on `v`.
            let orderedRoots = roots.sorted { a, b in
                let ua = spokes.indices.filter { find($0) == a && !spokes[$0].isPatch }.count
                let ub = spokes.indices.filter { find($0) == b && !spokes[$0].isPatch }.count
                return ua != ub ? ua > ub : a < b
            }
            let keepRoot = orderedRoots[0]
            let srcV = v < baseSlot ? vertices[Int(v)] : patch.newPositions[Int(v - baseSlot)]
            let srcB = hasBase ? (v < baseSlot ? base[Int(v)] : patch.newBase[Int(v - baseSlot)]) : .zero
            var copyOf: [Int: Int32] = [keepRoot: v]
            var edgeFaceOf: [Int: Int32] = [:]
            for r in orderedRoots.dropFirst() {
                let nv = baseSlot + Int32(patch.newPositions.count)
                patch.newPositions.append(srcV)
                if hasBase { patch.newBase.append(srcB) }
                copyOf[r] = nv
                for i in spokes.indices where find(i) == r && !spokes[i].isPatch { edgeFaceOf[spokes[i].id] = nv }
            }
            for i in spokes.indices {
                let nv = copyOf[find(i)]!
                guard nv != v else { continue }
                if spokes[i].isPatch {
                    var t = patch.triangles[spokes[i].id]
                    if t.a == v { t.a = nv }
                    if t.b == v { t.b = nv }
                    if t.c == v { t.c = nv }
                    patch.triangles[spokes[i].id] = t
                } else {
                    let f = spokes[i].id
                    var tri = overrides[f] ?? { let t = d.faces[f]; return SIMD3(t.x, t.y, t.z) }()
                    if tri.x == v { tri.x = nv }
                    if tri.y == v { tri.y = nv }
                    if tri.z == v { tri.z = nv }
                    overrides[f] = tri
                }
            }
            if !edgeFaceOf.isEmpty {
                for bi in openBorder.indices {
                    let f = SculptDynamic.faceOf(openBorder[bi].halfEdge)
                    if let nv = edgeFaceOf[f] {
                        if openBorder[bi].u == v { openBorder[bi].u = nv }
                        if openBorder[bi].v == v { openBorder[bi].v = nv }
                    }
                }
            }
        }
    }

    /// Patch `SculptDynamic` in place, keeping its identity and leaving untouched vertex/face pages shared.
    private func applyDynamicTrimPatch(patch: TrimPatch, uncutFace: [Bool], openBorder: [TrimOpenEdge],
                                       overrides: [Int: SIMD3<Int32>], baseSlot: Int32,
                                       hasBase: Bool, hasParts: Bool) throws -> Sculpt {
        guard var d = dynamic else { return self }
        var verts = vertices, norms = normals, grps = groups
        var basePages = hasBase ? base : SculptPages(count: 0, repeating: .zero)
        let origVCount = d.vertexSlotCount, origFCount = d.faceSlotCount

        var dirtyV = Set<Int>(), dirtyF = Set<Int>()
        @inline(__always) func ownV(_ p: Int) {
            guard dirtyV.insert(p).inserted else { return }
            verts.own(p); norms.own(p); d.vertexCorner.own(p)
            if hasBase { basePages.own(p) }
            d.vertexLive.own(p >> 8)
        }
        @inline(__always) func ownF(_ p: Int) {
            guard dirtyF.insert(p).inserted else { return }
            d.faces.own(p); d.twins.own(p); grps.own(p)
            if hasParts { d.parts.own(p) }
            d.triangleLive.own(p >> 8)
        }

        // Before killing any face, record one surviving uncut outgoing half-edge for each vertex of a killed face.
        var killedFaces: [Int] = []
        for f in 0..<origFCount where d.isFaceAlive(f) && !uncutFace[f] { killedFaces.append(f) }
        var touchedOrig = Set<Int32>()
        for f in killedFaces {
            let t = d.faces[f]
            touchedOrig.insert(t.x); touchedOrig.insert(t.y); touchedOrig.insert(t.z)
        }
        for (f, _) in overrides {
            let t = d.faces[f]
            touchedOrig.insert(t.x); touchedOrig.insert(t.y); touchedOrig.insert(t.z)
        }
        var survivingCorner: [Int32: Int32] = [:]
        survivingCorner.reserveCapacity(touchedOrig.count)
        for v in touchedOrig {
            let start = d.vertexCorner[Int(v)]
            guard start >= 0 else { continue }
            var h = start
            while true {
                let f = SculptDynamic.faceOf(h), k = SculptDynamic.localOf(h)
                if uncutFace[f] && overrides[f] == nil {
                    survivingCorner[v] = h
                    break
                }
                let n = d.twins[f][k == 0 ? 2 : k - 1]
                if n < 0 || n == start { break }
                h = n
            }
        }

        // Check vertex/face limits before mutating storage.
        var usedByPatch = Set<Int32>()
        for t in patch.triangles { usedByPatch.insert(t.a); usedByPatch.insert(t.b); usedByPatch.insert(t.c) }
        for (_, tri) in overrides { usedByPatch.insert(tri.x); usedByPatch.insert(tri.y); usedByPatch.insert(tri.z) }
        var orphanCount = 0
        for v in touchedOrig where survivingCorner[v] == nil && !usedByPatch.contains(v) { orphanCount += 1 }
        var usedNewCount = 0
        for i in 0..<patch.newPositions.count where usedByPatch.contains(baseSlot + Int32(i)) { usedNewCount += 1 }
        let finalLiveV = d.liveVertexCount - orphanCount + usedNewCount
        let finalLiveF = d.liveFaceCount - killedFaces.count + patch.triangles.count
        guard finalLiveV <= Self.maximumVertices else {
            throw ModelingError("Trim would produce \(finalLiveV) vertices; a sculpt holds at most \(Self.maximumVertices)")
        }
        guard finalLiveF <= 2 * Self.maximumVertices else {
            throw ModelingError("Trim would produce \(finalLiveF) triangles; a sculpt holds at most \(2 * Self.maximumVertices)")
        }

        // Kill cut and discarded faces, detaching their surviving uncut neighbors.
        for f in killedFaces {
            let tw = d.twins[f]
            for k in 0..<3 {
                let g = tw[k]
                if g >= 0 {
                    let gf = SculptDynamic.faceOf(g), gk = SculptDynamic.localOf(g)
                    if uncutFace[gf] {
                        ownF(gf >> 8)
                        d.twins.table[gf >> 8][gf & 255][gk] = -1
                    }
                }
            }
            let fp = f >> 8
            ownF(fp)
            d.faces.table[fp][f & 255] = .dead
            d.twins.table[fp][f & 255] = .dead
            d.triangleLive.table[fp >> 8][fp & 255] -= 1
            d.liveFaceCount -= 1
        }

        // Kill orphaned vertices (keep their coordinates in place so LiveMesh page bounds stay tight).
        var freeVSlots: [Int32] = []
        for v in touchedOrig.sorted() where survivingCorner[v] == nil && !usedByPatch.contains(v) {
            let i = Int(v), vp = i >> 8
            ownV(vp)
            d.vertexCorner.table[vp][i & 255] = -1
            verts.table[vp][i & 255].w = 0
            d.vertexLive.table[vp >> 8][vp & 255] -= 1
            d.liveVertexCount -= 1
            freeVSlots.append(v)
        }
        // Gather any additional dead vertex/face slots if needed to stay under slot caps.
        if origVCount + max(0, patch.newPositions.count - freeVSlots.count) > Self.maximumVertices {
            freeVSlots.removeAll(keepingCapacity: true)
            for v in 0..<origVCount where d.vertexCorner[v] < 0 { freeVSlots.append(Int32(v)) }
        }
        var freeFSlots = killedFaces.sorted()
        if origFCount + max(0, patch.triangles.count - freeFSlots.count) > 2 * Self.maximumVertices {
            freeFSlots.removeAll(keepingCapacity: true)
            for f in 0..<origFCount where d.faces[f].x < 0 { freeFSlots.append(f) }
        }

        // Allocate slots for new patch vertices.
        var newVSlot = [Int32](repeating: -1, count: patch.newPositions.count)
        var freeVCursor = 0
        for i in 0..<patch.newPositions.count {
            guard usedByPatch.contains(baseSlot + Int32(i)) else { continue }
            let val = patch.newPositions[i]
            let bVal = hasBase ? patch.newBase[i] : .zero
            if freeVCursor < freeVSlots.count {
                let slot = Int(freeVSlots[freeVCursor]); freeVCursor += 1
                let vp = slot >> 8
                ownV(vp)
                verts.table[vp][slot & 255] = val
                norms.table[vp][slot & 255] = V3(0, 1, 0)
                if hasBase { basePages.table[vp][slot & 255] = bVal }
                d.vertexLive.table[vp >> 8][vp & 255] += 1
                d.liveVertexCount += 1
                newVSlot[i] = Int32(slot)
            } else {
                let slot = d.vertexSlotCount, vp = slot >> 8, isNew = (slot & 255) == 0
                if !isNew { ownV(vp) }
                _ = verts.appendOwned(val, padding: .zero)
                _ = norms.appendOwned(V3(0, 1, 0), padding: V3(0, 1, 0))
                _ = d.vertexCorner.appendOwned(-1, padding: -1)
                if hasBase { _ = basePages.appendOwned(bVal, padding: .zero) }
                if isNew {
                    d.vertexLive.resize(to: vp + 1, repeating: 0)
                    d.vertexLive.own(vp >> 8)
                    dirtyV.insert(vp)
                }
                d.vertexLive.table[vp >> 8][vp & 255] += 1
                d.liveVertexCount += 1
                newVSlot[i] = Int32(slot)
            }
        }
        @inline(__always) func mapV(_ id: Int32) -> Int32 { id < baseSlot ? id : newVSlot[Int(id - baseSlot)] }

        // Apply rare corner relabels on surviving uncut faces (from saddle fan-splitting).
        var normalSeeds = Set<Int32>()
        for f in overrides.keys.sorted() {
            let tri = overrides[f]!, fp = f >> 8
            ownF(fp)
            let mt = SculptTri(mapV(tri.x), mapV(tri.y), mapV(tri.z))
            d.faces.table[fp][f & 255] = mt
            for k in 0..<3 {
                let mv = mt[k], vp = Int(mv) >> 8
                ownV(vp)
                d.vertexCorner.table[vp][Int(mv) & 255] = Int32(3 * f + k)
                normalSeeds.insert(mv)
            }
        }

        // Allocate face slots and write patch triangles.
        var stitch: [(low: Int32, high: Int32, forward: Bool, h: Int32)] = []
        stitch.reserveCapacity(openBorder.count + patch.triangles.count * 3)
        for e in openBorder {
            let u = mapV(e.u), v = mapV(e.v)
            stitch.append(u < v ? (u, v, true, e.halfEdge) : (v, u, false, e.halfEdge))
        }
        var freeFCursor = 0
        for t in patch.triangles {
            let a = mapV(t.a), b = mapV(t.b), c = mapV(t.c)
            let nf: Int
            if freeFCursor < freeFSlots.count {
                nf = freeFSlots[freeFCursor]; freeFCursor += 1
                let fp = nf >> 8
                ownF(fp)
                grps.table[fp][nf & 255] = t.group
                if hasParts { d.parts.table[fp][nf & 255] = t.part }
                d.triangleLive.table[fp >> 8][fp & 255] += 1
                d.liveFaceCount += 1
            } else {
                nf = d.faceSlotCount
                let fp = nf >> 8, isNew = (nf & 255) == 0
                if !isNew { ownF(fp) }
                _ = d.faces.appendOwned(.dead, padding: .dead)
                _ = d.twins.appendOwned(.dead, padding: .dead)
                _ = grps.appendOwned(t.group, padding: 0)
                if hasParts { _ = d.parts.appendOwned(t.part, padding: 0) }
                if isNew {
                    d.triangleLive.resize(to: fp + 1, repeating: 0)
                    d.triangleLive.own(fp >> 8)
                    dirtyF.insert(fp)
                }
                d.triangleLive.table[fp >> 8][fp & 255] += 1
                d.liveFaceCount += 1
            }
            let fp = nf >> 8
            d.faces.table[fp][nf & 255] = SculptTri(a, b, c)
            d.twins.table[fp][nf & 255] = .dead
            let h0 = Int32(3 * nf)
            stitch.append(a < b ? (a, b, true, h0) : (b, a, false, h0))
            stitch.append(b < c ? (b, c, true, h0 + 1) : (c, b, false, h0 + 1))
            stitch.append(c < a ? (c, a, true, h0 + 2) : (a, c, false, h0 + 2))
            for (k, mv) in [(0, a), (1, b), (2, c)] {
                let vp = Int(mv) >> 8
                ownV(vp)
                d.vertexCorner.table[vp][Int(mv) & 255] = h0 + Int32(k)
                normalSeeds.insert(mv)
            }
        }

        // Refresh vertexCorner for surviving untouched vertices that touched a killed face but not the patch.
        for (v, h) in survivingCorner {
            let vp = Int(v) >> 8, cur = d.vertexCorner[Int(v)]
            if cur < 0 || !d.isFaceAlive(SculptDynamic.faceOf(cur)) {
                ownV(vp)
                d.vertexCorner.table[vp][Int(v) & 255] = h
            }
            normalSeeds.insert(v)
        }

        // Stitch twins deterministically across the patch and the open border of surviving uncut faces.
        stitch.sort {
            if $0.low != $1.low { return $0.low < $1.low }
            if $0.high != $1.high { return $0.high < $1.high }
            if $0.forward != $1.forward { return $0.forward }
            return $0.h < $1.h
        }
        var si = 0
        while si + 1 < stitch.count {
            let e0 = stitch[si], e1 = stitch[si + 1]
            let f0 = SculptDynamic.faceOf(e0.h), k0 = SculptDynamic.localOf(e0.h)
            let f1 = SculptDynamic.faceOf(e1.h), k1 = SculptDynamic.localOf(e1.h)
            ownF(f0 >> 8); ownF(f1 >> 8)
            d.twins.table[f0 >> 8][f0 & 255][k0] = e1.h
            d.twins.table[f1 >> 8][f1 & 255][k1] = e0.h
            si += 2
        }

        // Recompute smooth unit normals for touched vertices and their 1-ring of alive neighbors.
        var normalVerts = Set<Int32>()
        normalVerts.reserveCapacity(normalSeeds.count * 4)
        for v in normalSeeds where d.isVertexAlive(Int(v)) {
            normalVerts.insert(v)
            d.forEachNeighbor(Int(v)) { u, _ in normalVerts.insert(u) }
        }
        let areaSnap = d.areaSnap
        for v in normalVerts.sorted() where d.isVertexAlive(Int(v)) {
            let i = Int(v), vp = i >> 8
            ownV(vp)
            let p = verts.table[vp][i & 255].xyz
            var sum = SculptSum(snap: areaSnap)
            let start = d.vertexCorner[i]
            var h = start
            while true {
                let f = SculptDynamic.faceOf(h), k = SculptDynamic.localOf(h)
                let t = d.faces[f]
                let a = verts[Int(t[k == 2 ? 0 : k + 1])].xyz - p
                let b = verts[Int(t[k == 0 ? 2 : k - 1])].xyz - p
                sum.add(cross(a, b))
                let n = d.twins[f][k == 0 ? 2 : k - 1]
                if n < 0 || n == start { break }
                h = n
            }
            let total = sum.total, sz = (total * total).sum()
            if sz > 0 { norms.table[vp][i & 255] = V3(total / sz.squareRoot()) }
        }

        // Refit BVHs for modified and newly allocated pages only.
        let sortedDirtyV = dirtyV.sorted()
        let sortedDirtyF = dirtyF.sorted()
        for p in sortedDirtyV { d.vertexBVH.set(page: p, box: d.vertexPageBox(p, vertices: verts)) }
        for p in sortedDirtyF { d.faceBVH.set(page: p, box: d.facePageBox(p, vertices: verts)) }
        d.topologyVersion &+= 1

        var next = self
        next.dynamic = d
        next.vertices = verts
        next.normals = norms
        next.groups = grps
        next.base = hasBase ? basePages : verts
        next.digests.markDynamic(vertices: sortedDirtyV, faces: sortedDirtyF, groups: sortedDirtyF)
        if hasBase { next.digests.base = nil }
        return next
    }

    private var isClosedSurface: Bool {
        if let d = dynamic {
            for v in 0..<d.vertexSlotCount where d.vertexCorner[v] >= 0 {
                if d.isBorder(v) { return false }
            }
            return d.liveFaceCount > 0
        }
        return (0..<vertexCount).allSatisfy { !topology.isBorder($0) }
    }

    private static func cleanTrimOutline(_ raw: [V2]) -> [V2] {
        var out: [V2] = []
        out.reserveCapacity(raw.count)
        let eps2: Float = 1e-10
        for p in raw {
            if let last = out.last {
                let d = p - last
                if d.x * d.x + d.y * d.y <= eps2 { continue }
            }
            out.append(p)
        }
        if out.count >= 2 {
            let d = out[out.count - 1] - out[0]
            if d.x * d.x + d.y * d.y <= eps2 { out.removeLast() }
        }
        return out
    }

    private static func signedVolume(vertices: [Vertex], indices: [UInt32]) -> Double {
        var sum = 0.0
        for t in stride(from: 0, to: indices.count, by: 3) {
            let a = D3(vertices[Int(indices[t])].position)
            let b = D3(vertices[Int(indices[t + 1])].position)
            let c = D3(vertices[Int(indices[t + 2])].position)
            sum += a.x * (b.y * c.z - b.z * c.y) + a.y * (b.z * c.x - b.x * c.z) + a.z * (b.x * c.y - b.y * c.x)
        }
        return sum / 6
    }
}
