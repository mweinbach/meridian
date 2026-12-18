import Foundation

/// Cut a closed sculpt with a box or lasso swept along the view direction and
/// close the cut. Uses exact boolean intersection so the cut edge stays crisp.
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
    /// Nil keeps the crisp minimal cap triangles, or refines to the sculpt's edge length when `refineCap` is used.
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

extension Sculpt {
    /// Cut this closed sculpt with a swept box or lasso and close the cut.
    /// Keeps masks (interpolated along cut edges), face groups, material parts and dynamic-topology state.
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
        // Validate and triangulate the 2D simple polygon (using right = u - 0.5, up = 0.5 - v).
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
        let before = self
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
        let centerZ = max(span * 1e-3, dot((box.low + box.high) * 0.5 - frame.eye, frame.forward))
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
        var cutterIndices: [UInt32] = []
        cutterIndices.reserveCapacity(2 * capIndices.count + 6 * k)
        // Near cap faces -forward; since polygon is CCW in (right, up) and right x up = -forward, keep winding as-is.
        cutterIndices.append(contentsOf: capIndices)
        // Far cap faces +forward: reverse winding.
        for t in stride(from: 0, to: capIndices.count, by: 3) {
            cutterIndices.append(UInt32(k) + capIndices[t])
            cutterIndices.append(UInt32(k) + capIndices[t + 2])
            cutterIndices.append(UInt32(k) + capIndices[t + 1])
        }
        // Side walls.
        for i in 0..<k {
            let j = (i + 1) % k
            let n0 = UInt32(i), n1 = UInt32(j), f0 = UInt32(k + i), f1 = UInt32(k + j)
            cutterIndices.append(contentsOf: [n0, f0, f1, n0, f1, n1])
        }
        // Ensure cutter has strictly positive signed volume (outward normals).
        if Self.signedVolume(vertices: cutterVerts, indices: cutterIndices) < 0 {
            for t in stride(from: 0, to: cutterIndices.count, by: 3) { cutterIndices.swapAt(t + 1, t + 2) }
        }
        let cutter = Mesh(vertices: cutterVerts, indices: cutterIndices)

        // Build clean compacted triangle mesh of the sculpt, recording source triangle -> face/corners for attribute transfer.
        let source = isDynamicTopology ? try compacted() : self
        let wasDynamic = isDynamicTopology
        let srcCount = source.vertexCount
        var srcVerts: [Vertex] = []
        srcVerts.reserveCapacity(srcCount)
        for v in 0..<srcCount { srcVerts.append(Vertex(position: source.position(v), normal: source.normal(v), uv: .zero)) }
        var srcIndices: [UInt32] = []
        var srcTriFace: [Int] = []
        var srcTriCorners: [SIMD3<Int32>] = []
        srcIndices.reserveCapacity(source.triangleCount * 3)
        srcTriFace.reserveCapacity(source.triangleCount)
        srcTriCorners.reserveCapacity(source.triangleCount)
        let flipSource = source.volume < 0
        for f in 0..<source.faceCount {
            let c = source.topology.faces[f]
            func emit(_ a: Int32, _ b: Int32, _ d: Int32) {
                if flipSource {
                    srcIndices.append(contentsOf: [UInt32(a), UInt32(d), UInt32(b)])
                    srcTriCorners.append(SIMD3(a, d, b))
                } else {
                    srcIndices.append(contentsOf: [UInt32(a), UInt32(b), UInt32(d)])
                    srcTriCorners.append(SIMD3(a, b, d))
                }
                srcTriFace.append(f)
            }
            emit(c.x, c.y, c.z)
            if c.w >= 0 { emit(c.x, c.z, c.w) }
        }
        let sourceMesh = Mesh(vertices: srcVerts, indices: srcIndices)

        let op: MeshBooleanOperation = trim.mode == .remove ? .difference : .intersection
        let result: MeshBooleanResult
        do { result = try sourceMesh.boolean(op, with: cutter) }
        catch { throw ModelingError("Trim failed: \(error)") }

        guard !result.mesh.indices.isEmpty else {
            throw ModelingError("The trim would remove the entire sculpt")
        }
        // If nothing intersected and every face stayed from the sculpt, nothing changed.
        if result.statistics.intersectingPairs == 0, result.statistics.coplanarPairs == 0,
           result.operand.count == srcTriFace.count, result.operand.allSatisfy({ $0 == 0 }) {
            return SculptChange(emptyFor: self)
        }

        // Weld boolean output vertices and transfer masks, groups, parts and base.
        let weld = result.mesh.welded()
        let outVCount = weld.positions.count
        let outTCount = result.operand.count
        let hasBase = source.storesBase
        let hasParts = source.topology.parts.count > 0
        let capGroup = trim.group ?? ((source.faceGroups.max() ?? 0) + 1)

        var outPos = weld.positions.map { V4($0, 0) }
        var outBase = hasBase ? outPos : []
        var maskSet = [Bool](repeating: false, count: outVCount)
        var outFaces: [SIMD4<Int32>] = []
        var outGroups: [Int32] = []
        var outParts: [UInt16] = []
        outFaces.reserveCapacity(outTCount)
        outGroups.reserveCapacity(outTCount)
        if hasParts { outParts.reserveCapacity(outTCount) }
        let rIdx = result.mesh.indices
        let wMap = weld.vertices

        for t in 0..<outTCount {
            let a = wMap[Int(rIdx[3 * t])], b = wMap[Int(rIdx[3 * t + 1])], c = wMap[Int(rIdx[3 * t + 2])]
            guard a != b, b != c, c != a else { continue }
            if flipSource { outFaces.append(SIMD4(a, c, b, -1)) }
            else { outFaces.append(SIMD4(a, b, c, -1)) }
            if result.operand[t] == 0 {
                let st = Int(result.sourceTriangle[t])
                let sf = srcTriFace[st], sc = srcTriCorners[st]
                outGroups.append(source.group(sf))
                if hasParts { outParts.append(UInt16(source.part(sf))) }
                let pa = source.position(Int(sc.x)), pb = source.position(Int(sc.y)), pc = source.position(Int(sc.z))
                for ov in [a, b, c] where !maskSet[Int(ov)] {
                    let p = outPos[Int(ov)].xyz
                    let (bw, _) = TriangleGrid.closest(p, pa, pb, pc)
                    let m = source.mask(Int(sc.x)) * bw.x + source.mask(Int(sc.y)) * bw.y + source.mask(Int(sc.z)) * bw.z
                    outPos[Int(ov)].w = saturate(m)
                    if hasBase {
                        let ba = source.base[Int(sc.x)], bb = source.base[Int(sc.y)], bc = source.base[Int(sc.z)]
                        outBase[Int(ov)] = V4(ba.xyz * bw.x + bb.xyz * bw.y + bc.xyz * bw.z, saturate(m))
                    }
                    maskSet[Int(ov)] = true
                }
            } else {
                outGroups.append(capGroup)
                if hasParts { outParts.append(0) }
            }
        }
        guard !outFaces.isEmpty else {
            throw ModelingError("The trim would remove the entire sculpt")
        }
        var parts = SculptParts()
        parts.positions = outPos
        parts.faces = outFaces
        parts.groups = outGroups
        parts.parts = outParts
        parts.base = outBase
        parts.splitFans()
        var next = try Sculpt.build(parts).sculpt

        // Optionally retriangulate the cut cap so it can be sculpted immediately without long radial fans.
        let capDetail = trim.detail ?? (wasDynamic ? max(edgeLength, span / 256) : nil)
        if wasDynamic || capDetail != nil {
            _ = try next.enableDynamicTopology()
            if let capDetail, capDetail > 0 {
                let nb = next.bounds, nc = (nb.low + nb.high) * 0.5, nr = length(nb.high - nc) + capDetail * 2
                let capRegion = SculptRemeshRegion(
                    spheres: [(nc, nr, .zero)],
                    detailSize: capDetail,
                    collapseSize: capDetail * 0.4,
                    mode: .both,
                    symmetry: .none,
                    openGroups: nil,
                    homeGroups: nil,
                    holdBorders: false,
                    frontOnly: false,
                    maxRounds: 8,
                    flipPasses: 4,
                    recordEvents: false,
                    onlyGroup: capGroup
                )
                _ = try SculptDynamicRemesher.remesh(&next, region: capRegion, scratch: SculptDynamicScratch())
            }
            if !wasDynamic { _ = try next.disableDynamicTopology() }
        }
        let change = SculptChange(from: before, to: &next)
        self = next
        return change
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
