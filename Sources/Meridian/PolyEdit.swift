import Foundation

/// One step of a non-destructive modeling stack. Fields are shared between
/// kinds; each kind reads only the ones listed in `Docs/PolygonModeling.md`.
/// `select` defaults to everything. Distances are meters, angles radians.
public struct PolyEdit: Codable, Sendable, Equatable {
    public static let kinds = ["transform", "extrude", "inset", "bevel", "loopCut", "edgeSlide", "subdivideEdges",
                               "bisect", "knife", "delete", "dissolve", "fill", "gridFill", "bridge", "merge", "split",
                               "rip", "flip", "recalculateNormals", "triangulate", "trisToQuads", "mirror", "array",
                               "solidify", "subdivide", "sharp", "crease", "autoSmooth", "part"] + modifierKinds + uvKinds
    public static let maximumStack = 256
    /// Default largest bend, in radians, between two triangles that `trisToQuads` joins.
    static let quadAngle: Float = 0.7

    public var kind: String
    public var select: PolySelector?
    /// Distance, width, thickness, slide factor, crease or merge threshold, by kind.
    public var amount: Float?
    /// Inset depth along the face normal.
    public var depth: Float?
    /// Bevel segments, cuts, subdivision levels or array copies.
    public var count: Int?
    /// Bevel profile: 0 chamfer, 0.5 round, toward 1 square.
    public var profile: Float?
    public var offset: V3?
    public var scale: V3?
    /// Euler angles about X, then Y, then Z.
    public var rotation: V3?
    public var pivot: V3?
    /// Proportional editing radius for `transform`.
    public var radius: Float?
    /// smooth | linear | sharp | root | constant
    public var falloff: String?
    public var point: V3?
    public var normal: V3?
    public var axis: String?
    public var mode: String?
    public var part: Int?
    public var angle: Float?
    public var fill: Bool?
    /// Turned off: the stack skips this entry but keeps it, its values and its place.
    /// Saved only when true, so an older stack encodes exactly as before.
    public var disabled = false
    /// Fields of the modifier kinds, saved flat beside the ones above (see `PolyModifierFields`).
    public var modifier = PolyModifierFields()
    /// Fields of the texture layout kinds, saved flat beside the ones above (see `PolyUVFields`).
    public var uv = PolyUVFields()

    public init(kind: String, select: PolySelector? = nil, amount: Float? = nil, depth: Float? = nil,
                count: Int? = nil, profile: Float? = nil, offset: V3? = nil, scale: V3? = nil, rotation: V3? = nil,
                pivot: V3? = nil, radius: Float? = nil, falloff: String? = nil, point: V3? = nil, normal: V3? = nil,
                axis: String? = nil, mode: String? = nil, part: Int? = nil, angle: Float? = nil, fill: Bool? = nil) {
        self.kind = kind
        self.select = select
        self.amount = amount
        self.depth = depth
        self.count = count
        self.profile = profile
        self.offset = offset
        self.scale = scale
        self.rotation = rotation
        self.pivot = pivot
        self.radius = radius
        self.falloff = falloff
        self.point = point
        self.normal = normal
        self.axis = axis
        self.mode = mode
        self.part = part
        self.angle = angle
        self.fill = fill
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case kind, select, amount, depth, count, profile, offset, scale, rotation, pivot, radius, falloff, point,
             normal, axis, mode, part, angle, fill, disabled
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue) + PolyModifierFields.keys + PolyUVFields.keys, in: "edit")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try c.decode(String.self, forKey: .kind))
        select = try c.decodeIfPresent(PolySelector.self, forKey: .select)
        amount = try c.decodeIfPresent(Float.self, forKey: .amount)
        depth = try c.decodeIfPresent(Float.self, forKey: .depth)
        count = try c.decodeIfPresent(Int.self, forKey: .count)
        profile = try c.decodeIfPresent(Float.self, forKey: .profile)
        offset = try c.decodeIfPresent(V3.self, forKey: .offset)
        scale = try c.decodeIfPresent(V3.self, forKey: .scale)
        rotation = try c.decodeIfPresent(V3.self, forKey: .rotation)
        pivot = try c.decodeIfPresent(V3.self, forKey: .pivot)
        radius = try c.decodeIfPresent(Float.self, forKey: .radius)
        falloff = try c.decodeIfPresent(String.self, forKey: .falloff)
        point = try c.decodeIfPresent(V3.self, forKey: .point)
        normal = try c.decodeIfPresent(V3.self, forKey: .normal)
        axis = try c.decodeIfPresent(String.self, forKey: .axis)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        part = try c.decodeIfPresent(Int.self, forKey: .part)
        angle = try c.decodeIfPresent(Float.self, forKey: .angle)
        fill = try c.decodeIfPresent(Bool.self, forKey: .fill)
        disabled = try c.decodeIfPresent(Bool.self, forKey: .disabled) ?? false
        modifier = try PolyModifierFields(from: decoder)
        uv = try PolyUVFields(from: decoder)
    }

    static let modes: [String: [String]] = [
        "extrude": ["region", "individual"], "inset": ["region", "individual"],
        "bisect": ["split", "above", "below"], "merge": ["distance", "center", "collapse"],
        "recalculateNormals": ["outside", "inside"], "sharp": ["mark", "clear"], "array": ["linear", "radial", "fit", "path"],
        "triangulate": ["clip", "beauty", "shortest", "longest", "fan"],
    ]

    /// Ranges that need no mesh: sizes within ±1000 km, angles within ±2π,
    /// counts bounded per kind so a single step cannot explode the budget.
    public func validate() throws {
        guard Self.kinds.contains(kind) else { throw ModelingError("Unknown edit: \(kind)") }
        if Self.uvKinds.contains(kind) || !uv.isEmpty { return try validateUV() }
        if Self.modifierKinds.contains(kind) { return try validateModifier() }
        try select?.validate()
        func finite(_ v: V3?, _ limit: Float = 1e6) -> Bool { v.map { max(abs($0.x), abs($0.y), abs($0.z)) <= limit } != false }
        func size(_ x: Float?) -> Bool { x.map { $0.isFinite && abs($0) <= 1e6 } != false }
        guard size(amount), size(depth), size(radius), finite(offset), finite(pivot), finite(point),
              finite(normal), finite(rotation, 2 * .pi), finite(scale, 1e6),
              profile.map({ (0...1).contains($0) }) != false, angle.map({ (0...Float.pi).contains($0) }) != false,
              part.map({ (0...65535).contains($0) }) != false, radius.map({ $0 > 0 }) != false,
              axis.map({ ["x", "y", "z"].contains($0) }) != false,
              falloff.map({ ["smooth", "linear", "sharp", "root", "constant"].contains($0) }) != false else {
            throw ModelingError("\(kind) has an out-of-range parameter")
        }
        if let mode, Self.modes[kind]?.contains(mode) != true {
            throw ModelingError("\(kind) does not support mode \(mode)")
        }
        let counts: [String: ClosedRange<Int>] = [
            "bevel": 1...16, "loopCut": 1...64, "subdivideEdges": 1...64, "subdivide": 1...6,
            "array": 1...256, "bridge": 1...64, "gridFill": 1...4096,
        ]
        if let count, counts[kind]?.contains(count) != true { throw ModelingError("\(kind) count is out of range") }
        switch kind {
        case "bisect", "knife":
            guard let n = normal, length(n) > 0 else { throw ModelingError("\(kind) needs a plane normal") }
        case "mirror": guard axis != nil else { throw ModelingError("mirror needs an axis") }
        case "array": guard count != nil || mode == "fit" || mode == "path" else { throw ModelingError("array needs a count") }
        case "crease": guard let amount, (0...1).contains(amount) else { throw ModelingError("crease amount must be 0...1") }
        case "part": guard part != nil else { throw ModelingError("part edit needs a part") }
        case "autoSmooth": guard angle != nil else { throw ModelingError("autoSmooth needs an angle") }
        case "edgeSlide", "loopCut":
            guard amount.map({ abs($0) < 1 }) != false else { throw ModelingError("\(kind) slide must be within -1...1") }
        case "transform":
            guard scale.map({ min(abs($0.x), abs($0.y), abs($0.z)) >= 1e-6 }) != false else { throw ModelingError("transform scale is too small") }
        default: break
        }
        try validateModifier()
    }
}

extension PolyMesh {
    /// Apply one edit, then validate the result. A disabled edit leaves the mesh as it is.
    /// Under a retopology target, what the edit creates or moves lands on the target's surface.
    public func applying(_ edit: PolyEdit, inputs: PolyModifierInputs = .init()) throws -> PolyMesh {
        try edit.validate()
        if edit.disabled { return self }
        guard inputs.retopology == nil else { return try applyingUnsettled(edit, inputs).settled(after: edit, from: self, inputs) }
        return try applyingUnsettled(edit, inputs)
    }

    private func applyingUnsettled(_ edit: PolyEdit, _ inputs: PolyModifierInputs) throws -> PolyMesh {
        let all = PolySelection(.face, [Bool](repeating: true, count: faceCount))
        let picked = try edit.select.map(select) ?? all
        if PolyEdit.uvKinds.contains(edit.kind) { return try uvEdited(edit, picked, inputs: inputs) }
        if edit.usesModifier { return try modified(edit, picked, inputs: inputs) }
        func as_(_ element: PolyElement) -> [Bool] { converting(picked, to: element).mask }
        switch edit.kind {
        case "transform": return try transformed(as_(.vertex), edit)
        case "extrude":
            if picked.element == .edge { return try extrudingEdges(picked.mask, edit) }
            return try extruding(as_(.face), edit)
        case "inset": return try inset(as_(.face), edit)
        case "bevel":
            if picked.element == .vertex { return try bevelingVertices(picked.mask, edit) }
            return try bevelingEdges(as_(.edge), edit)
        case "loopCut": return try loopCut(as_(.edge), edit)
        case "edgeSlide": return try sliding(as_(.edge), edit)
        case "subdivideEdges": return try splittingEdges(as_(.edge), cuts: edit.count ?? 1)
        case "bisect", "knife": return try bisecting(as_(.face), edit)
        case "delete": return try deleting(picked)
        case "dissolve": return try dissolving(picked)
        case "fill": return try filling(picked.element == .face ? regionBoundary(picked.mask) : as_(.edge))
        case "gridFill": return try gridFilling(as_(.edge), edit)
        case "bridge": return try bridging(as_(.edge), edit)
        case "merge": return try merging(as_(.vertex), edit)
        case "split": return try ripped(regionBoundary(as_(.face)).enumerated().map { $1 && !isBoundary(edge: $0) })
        case "rip": return try ripped(as_(.edge))
        case "flip": return try flipped(as_(.face))
        case "recalculateNormals": return try orientingShells(as_(.face), inward: edit.mode == "inside")
        case "triangulate": return try triangulated(as_(.face))
        case "trisToQuads":
            return try joining(quadPairs(in: as_(.face), maximumAngle: edit.angle ?? PolyEdit.quadAngle, requireDiagonal: false))
        case "mirror": return try mirrored(edit)
        case "array": return try arrayed(edit)
        case "solidify": return try solidified(edit)
        case "subdivide": return try subdivided(levels: edit.count ?? 1)
        default: return try attributed(picked, edit)
        }
    }

    /// Apply edits in order. Errors name the failing step.
    public func applying(_ edits: [PolyEdit], inputs: PolyModifierInputs = .init()) throws -> PolyMesh {
        var mesh = self
        for (i, edit) in edits.enumerated() {
            do { mesh = try mesh.applying(edit, inputs: inputs) }
            catch { throw ModelingError("Edit \(i) (\(edit.kind)): \(error)") }
        }
        return mesh
    }

    /// Sharpness, crease, smoothing angle and part assignment.
    func attributed(_ picked: PolySelection, _ edit: PolyEdit) throws -> PolyMesh {
        var builder = PolyBuilder(self, faces: true)
        switch edit.kind {
        case "part":
            let faces = converting(picked, to: .face).mask
            for f in 0..<faceCount where faces[f] { builder.parts[f] = edit.part! }
        default:
            let chosen = edit.select == nil ? [Bool](repeating: true, count: edgeCount) : converting(picked, to: .edge).mask
            for e in 0..<edgeCount where chosen[e] {
                let (a, b) = edgeVertices(e)
                var value = builder.flag(a, b)
                switch edit.kind {
                case "sharp": value.sharp = edit.mode != "clear"
                case "crease": value.crease = edit.amount!
                default: value.sharp = (dihedral(e) ?? 0) > edit.angle!
                }
                builder.setFlag(a, b, value)
            }
        }
        return try builder.build(keepingUnused: true)
    }
}
