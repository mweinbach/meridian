import Foundation

/// The eye a `lasso` mask is drawn from, in the object's own space: a
/// viewport's camera, or the camera of a preview picture. It is data, so an
/// outline a person drags in Studio and one an agent reads off a picture
/// mask the same vertices.
public struct SculptLens: Codable, Sendable, Equatable {
    public var eye: V3
    /// The way the eye looks, and which way is up in its picture. Any lengths but zero, and not along each other.
    public var forward, up: V3
    /// Vertical field of view in radians, 0.01...3.13.
    public var fovY: Float
    /// World-space vertical span for parallel projection.
    public var orthographicHeight: Float?
    /// Width of the picture over its height, 0.01...100.
    public var aspect: Float
    /// The entity's per-axis scale when it is not uniform, so `forward` and `up`
    /// stay orthogonal in the entity's rotated frame while `(point - eye) * scale`
    /// matches world-space perspective. Omitted when nil or `(1, 1, 1)`.
    public var scale: V3?

    public init(eye: V3, forward: V3, up: V3 = V3(0, 1, 0), fovY: Float, aspect: Float, scale: V3? = nil, orthographicHeight: Float? = nil) {
        self.eye = eye
        self.forward = forward
        self.up = up
        self.fovY = fovY
        self.orthographicHeight = orthographicHeight
        self.aspect = aspect
        self.scale = scale == V3(repeating: 1) ? nil : scale
    }

    /// The lens of a preview picture.
    public init(_ view: InspectionView) {
        let camera = view.camera
        self.init(eye: view.eye, forward: camera.forward, up: camera.up, fovY: camera.fovY, aspect: view.aspect,
                  orthographicHeight: camera.orthographicHeight.map { $0 * view.size })
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case eye, forward, up, fovY, aspect, scale, orthographicHeight }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "lens")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(eye: try c.decode(V3.self, forKey: .eye), forward: try c.decode(V3.self, forKey: .forward),
                  up: try c.decodeIfPresent(V3.self, forKey: .up) ?? V3(0, 1, 0), fovY: try c.decode(Float.self, forKey: .fovY),
                  aspect: try c.decode(Float.self, forKey: .aspect),
                  scale: try c.decodeIfPresent(V3.self, forKey: .scale),
                  orthographicHeight: try c.decodeIfPresent(Float.self, forKey: .orthographicHeight))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(eye, forKey: .eye)
        try c.encode(forward, forKey: .forward)
        try c.encode(up, forKey: .up)
        try c.encode(fovY, forKey: .fovY)
        try c.encodeIfPresent(orthographicHeight, forKey: .orthographicHeight)
        try c.encode(aspect, forKey: .aspect)
        if let scale, scale != V3(repeating: 1) { try c.encode(scale, forKey: .scale) }
    }

    public func validate() throws {
        guard PolyBuilder.valid(eye), PolyBuilder.valid(forward), PolyBuilder.valid(up) else {
            throw ModelingError("lens eye, forward and up must be within ±1000000")
        }
        let side = cross(normalized(forward), normalized(up))
        guard forward != .zero, up != .zero, dot(side, side) > 1e-6 else {
            throw ModelingError("lens forward and up must be directions that do not lie along each other")
        }
        guard (0.01...3.13).contains(fovY) else { throw ModelingError("lens fovY must be 0.01...3.13 radians") }
        guard (0.01...100).contains(aspect) else { throw ModelingError("lens aspect must be 0.01...100") }
        if let orthographicHeight, !Camera.heightRange.contains(orthographicHeight) {
            throw ModelingError("Invalid lens orthographicHeight")
        }
        if let scale {
            guard (0..<3).allSatisfy({ scale[$0].isFinite && abs(scale[$0]) >= 1e-6 && abs(scale[$0]) <= 1e9 }) else {
                throw ModelingError("lens scale must be finite with magnitude 1e-6...1e9 on each axis")
            }
        }
    }

    /// The lens with its directions worked out once, for projecting many points.
    struct Frame: Sendable {
        let eye, right, up, forward, scale: V3
        let extent, aspect: Float
        let ortho: Bool

        /// Signed distance of an object-space point along `forward` in the scaled frame.
        @inline(__always) func depth(_ point: V3) -> Float {
            dot((point - eye) * scale, forward)
        }

        /// Where a point appears: [0, 0] is the top left of the picture and [1, 1] the bottom right. Nil behind the eye.
        @inline(__always) func project(_ point: V3) -> V2? {
            let offset = (point - eye) * scale, depth = dot(offset, forward)
            guard depth > 0 else { return nil }
            let reach = ortho ? extent : extent * depth
            return V2(0.5 + dot(offset, right) / (2 * reach * aspect), 0.5 - dot(offset, up) / (2 * reach))
        }

        /// The object-space point at a centered picture coordinate (`[-0.5, 0.5]`, `y` up) and scaled depth.
        @inline(__always) func unproject(centered: V2, depth: Float, scaleDepth: Float) -> V3 {
            let reach = ortho ? extent : extent * scaleDepth
            let offset = forward * depth + right * (centered.x * 2 * reach * aspect) + up * (centered.y * 2 * reach)
            return eye + offset / scale
        }
    }

    var frame: Frame {
        let ahead = normalized(forward), right = normalized(cross(ahead, up))
        return Frame(eye: eye, right: right, up: cross(right, ahead), forward: ahead,
                     scale: scale ?? V3(repeating: 1), extent: orthographicHeight.map { $0 * 0.5 } ?? tanf(fovY * 0.5),
                     aspect: aspect, ortho: orthographicHeight != nil)
    }

    /// Where an object-space point appears in the picture, [0, 0] top left to [1, 1] bottom right. Nil behind the eye.
    public func project(_ point: V3) -> V2? { frame.project(point) }

    /// Whether a place lies inside a closed outline, by the even-odd rule.
    @inline(__always) static func inside(_ p: V2, _ outline: [V2]) -> Bool {
        var inside = false, a = outline[outline.count - 1]
        for b in outline {
            if (a.y > p.y) != (b.y > p.y), p.x < a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x) { inside.toggle() }
            a = b
        }
        return inside
    }
}

extension Sculpt {
    /// Mean edge length of the surface when it was built, in meters.
    public var edgeLength: Float { dynamic?.edgeLength ?? topology.edgeLength }

    /// What a viewer that shows `other` must bring up to date to show this
    /// state: the pages the two do not share. Nil when they are different
    /// surfaces, with other vertices or faces, which a viewer takes whole.
    /// `bounds` is left out.
    public func update(since other: Sculpt) -> SculptUpdate? {
        if let d = dynamic, let od = other.dynamic, d.identity === od.identity {
            var update = SculptUpdate()
            let positions = vertices.replaced(since: other.vertices)
            let sh = normals.replaced(since: other.normals)
            let corners = d.vertexCorner.replaced(since: od.vertexCorner)
            update.vertexPages = (positions + sh + corners).filter { $0 < pageCount }.sorted().uniqued()
            let fDiff = d.faces.replaced(since: od.faces)
            let tDiff = d.twins.replaced(since: od.twins)
            update.trianglePages = (fDiff + tDiff).filter { $0 < d.facePageCount }.sorted().uniqued()
            update.facePages = groups.replaced(since: other.groups).filter { $0 < groups.pages.count }.sorted().uniqued()
            update.topologyChanged = d.topologyVersion != od.topologyVersion
                || !fDiff.isEmpty || !corners.isEmpty
                || vertexSlotCount != other.vertexSlotCount || faceSlotCount != other.faceSlotCount
            update.moved = update.topologyChanged || !positions.isEmpty
            return update
        }
        guard dynamic == nil, other.dynamic == nil, topology === other.topology else { return nil }
        var update = SculptUpdate()
        let positions = vertices.replaced(since: other.vertices)
        update.vertexPages = (positions + normals.replaced(since: other.normals)).sorted().uniqued()
        update.facePages = groups.replaced(since: other.groups)
        update.moved = !positions.isEmpty
        return update
    }

    /// The mask and the face group to show at each vertex of `mesh()` in one
    /// range, for a viewer that tints them. A vertex shows the highest
    /// group among the faces around it.
    public func meshPaint(_ range: Range<Int>) -> (masks: [Float], groups: [Int32]) {
        let view = view, groups = groups
        if dynamic != nil {
            var masks = [Float](repeating: 0, count: range.count), shown = [Int32](repeating: 0, count: range.count)
            for i in 0..<range.count {
                let v = range.lowerBound + i
                guard view.isAlive(v) else { continue }
                masks[i] = view.vertex(v).w
                var group: Int32 = 0
                view.forEachNeighbor(v) { _, f in if f >= 0 { group = max(group, groups[Int(f)]) } }
                shown[i] = group
            }
            return (masks, shown)
        }
        let layout = topology.layout, n = vertexCount
        var masks = [Float](repeating: 0, count: range.count), shown = [Int32](repeating: 0, count: range.count)
        masks.withUnsafeMutableBufferPointer { maskBuffer in
            shown.withUnsafeMutableBufferPointer { groupBuffer in
                nonisolated(unsafe) let maskOut = maskBuffer.baseAddress!, groupOut = groupBuffer.baseAddress!
                sculptParallel((range.count + 4095) / 4096, grain: 4) { block in
                    for i in (block * 4096)..<min(range.count, (block + 1) * 4096) {
                        let r = range.lowerBound + i, v = r < n ? r : Int(layout.extras[r - n])
                        maskOut[i] = view.vertex(v).w
                        var group: Int32 = 0
                        for k in view.rings(v) where view.spokes[k] >= 0 { group = max(group, groups[Int(view.spokes[k])]) }
                        groupOut[i] = group
                    }
                }
            }
        }
        return (masks, shown)
    }

    /// The triangles of `mesh()` in one run: three vertices each, and for
    /// each triangle the byte that says which of its sides are polygon
    /// edges, as `LiveMesh.updateTriangles` takes them. A triangle of a
    /// face whose group is in `hiding` names one vertex three times, which
    /// draws nothing.
    public func meshTriangles(_ range: Range<Int>, hiding: Set<Int32> = []) -> (indices: [UInt32], polygonEdges: [UInt8]) {
        if let d = dynamic {
            var indices = [UInt32](repeating: 0, count: 3 * range.count)
            let sides = [UInt8](repeating: 7, count: range.count)
            guard !range.isEmpty else { return (indices, sides) }
            let ft = d.faces.table
            for i in 0..<range.count {
                let f = range.lowerBound + i
                let t = ft[f >> 8][f & 255]
                guard t.x >= 0 else { continue }
                let at = 3 * i
                if !hiding.isEmpty, hiding.contains(groups[f]) {
                    let a = UInt32(t.x)
                    indices[at] = a; indices[at + 1] = a; indices[at + 2] = a
                } else {
                    indices[at] = UInt32(t.x); indices[at + 1] = UInt32(t.y); indices[at + 2] = UInt32(t.z)
                }
            }
            return (indices, sides)
        }
        let layout = topology.layout
        var indices = Array(layout.indices[(3 * range.lowerBound)..<(3 * range.upperBound)])
        let sides = Array(layout.sides[range])
        guard !hiding.isEmpty, !range.isEmpty else { return (indices, sides) }
        var f = meshFace(ofTriangle: range.lowerBound)
        while f < faceCount, Int(layout.faceTriangles[f]) < range.upperBound {
            if hiding.contains(groups[f]) {
                for t in max(range.lowerBound, Int(layout.faceTriangles[f]))..<min(range.upperBound, Int(layout.faceTriangles[f + 1])) {
                    let at = 3 * (t - range.lowerBound)
                    indices[at + 1] = indices[at]
                    indices[at + 2] = indices[at]
                }
            }
            f += 1
        }
        return (indices, sides)
    }

    /// The face a triangle of `mesh()` was cut from.
    public func meshFace(ofTriangle triangle: Int) -> Int {
        if dynamic != nil { return triangle }
        let starts = topology.layout.faceTriangles
        var low = 0, high = faceCount
        while high - low > 1 {
            let middle = (low + high) / 2
            if Int(starts[middle]) <= triangle { low = middle } else { high = middle }
        }
        return low
    }
}

extension SculptUpdate {
    /// Runs of the vertices of `Sculpt.mesh()` whose mask or shown face group
    /// may differ: the changed vertices, and the corners of the faces whose group changed.
    public func paintRanges(in sculpt: Sculpt) -> [Range<Int>] {
        if let d = sculpt.dynamic {
            guard !facePages.isEmpty || !trianglePages.isEmpty else { return meshRanges(in: sculpt) }
            var pages = Set(vertexPages)
            let touched = (facePages + trianglePages).sorted().uniqued()
            for p in touched where p < d.facePageCount {
                for f in d.faces.range(p) {
                    let t = d.faces[f]
                    guard t.x >= 0 else { continue }
                    pages.insert(Int(t.x) >> 8); pages.insert(Int(t.y) >> 8); pages.insert(Int(t.z) >> 8)
                }
            }
            var all = SculptUpdate()
            all.vertexPages = pages.filter { $0 < sculpt.pageCount }.sorted()
            return all.meshRanges(in: sculpt)
        }
        guard !facePages.isEmpty else { return meshRanges(in: sculpt) }
        var pages = Set(vertexPages)
        let faces = sculpt.topology.faces, shift = SculptPages<V4>.shift
        for p in facePages {
            for f in sculpt.groups.range(p) {
                let c = faces[f]
                for k in 0..<4 where c[k] >= 0 { pages.insert(Int(c[k]) >> shift) }
            }
        }
        var all = SculptUpdate()
        all.vertexPages = pages.sorted()
        return all.meshRanges(in: sculpt)
    }

    /// Runs of the triangles of `Sculpt.mesh()` cut from faces whose group or connectivity changed.
    public func triangleRanges(in sculpt: Sculpt) -> [Range<Int>] {
        if let d = sculpt.dynamic {
            let pages = (trianglePages + facePages).sorted().uniqued()
            let limit = d.faceSlotCount
            var result: [Range<Int>] = []
            for p in pages {
                let lo = p << 8, hi = min(limit, (p + 1) << 8)
                guard lo < hi else { continue }
                let run = lo..<hi
                if let last = result.last, last.upperBound == run.lowerBound { result[result.count - 1] = last.lowerBound..<run.upperBound }
                else { result.append(run) }
            }
            return result
        }
        let starts = sculpt.topology.layout.faceTriangles
        var result: [Range<Int>] = []
        for p in facePages {
            let faces = sculpt.groups.range(p), run = Int(starts[faces.lowerBound])..<Int(starts[faces.upperBound])
            if let last = result.last, last.upperBound == run.lowerBound { result[result.count - 1] = last.lowerBound..<run.upperBound }
            else { result.append(run) }
        }
        return result
    }
}
