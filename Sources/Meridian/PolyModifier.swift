import Foundation

/// Parameters of the modifier entries of a polygon stack. They are saved flat
/// in the edit's JSON beside the shared `PolyEdit` fields and are absent when
/// unused, so an older stack encodes exactly as before.
public struct PolyModifierFields: Codable, Sendable, Equatable {
    /// `boolean`: a shape, mesh asset or model asset, placed by `offset`, `rotation` and `scale`.
    public var operand: String?
    /// `boolean`: one part of a model operand, by index or material name.
    public var operandPart: ModelPartReference?
    /// `boolean`: merge the cut triangles of each source face back into polygons (default true).
    public var merge: Bool?
    /// `mirror`: cut away whatever lies across the plane before reflecting, so the halves meet cleanly.
    public var clip: Bool?
    /// `solidify`: where the shell sits, −1 entirely inside the surface (default) to 1 entirely outside.
    public var side: Float?
    /// `solidify`: hold the thickness constant across sharp corners.
    public var even: Bool?
    /// `solidify`: close open boundaries with rims (default true).
    public var rim: Bool?
    /// Angular extent in radians: `spin` (default 2π), radial `array` (default 2π), `deform` bend and twist.
    public var sweep: Float?
    /// `extrudeAlong`: offsets from each region's centroid, starting with the region's own position.
    public var path: [V3]?
    /// `displace` with mode `texture`: a texture asset sampled at each vertex's UV.
    public var texture: String?
    /// `displace` noise seed.
    public var seed: Int?
    /// `displace` noise feature size in meters (default 1); `voxelRemesh` voxel edge.
    public var size: Float?
    /// `displace`: the texture value that does not move (default 0.5) or the noise offset (default 0).
    public var midlevel: Float?
    /// `decimate`: fraction of triangles to keep.
    public var ratio: Float?
    /// `decimate`: keep open boundaries in place.
    public var lock: Bool?
    /// `decimate`: pair triangles back into quads where trisToQuads would, so curved quad surfaces stay quads.
    public var quads: Bool?
    /// `repair`: wind every shell outward (default true).
    public var orient: Bool?
    /// `unwrap`: modifier seams as pairs of vertex indices of the mesh at this step.
    public var seams: [[Int]]?
    /// `unwrap`: split a chart whose texture stretch exceeds this (default 1.15).
    public var stretch: Float?
    /// `unwrap`: texture width in texels (default 1024); `voxelRemesh`: voxels along the longest side.
    public var resolution: Int?
    /// `unwrap`: texels between charts (default 4).
    public var margin: Int?
    /// `quadRemesh`: 0...1, how much smaller quads get where the surface bends (default 0).
    public var adaptive: Float?
    /// `quadRemesh`: keep creases, marked sharp edges and part borders as edge lines (default true).
    public var sharp: Bool?
    /// `quadRemesh`: lines in object space the quads run along.
    public var guides: [QuadRemeshGuide]?
    /// `quadRemesh`: per vertex of the mesh at this step, how many times finer the quads are there.
    public var density: [Float]?
    /// `voxelRemesh`: pull toward the input, 0...1.
    public var project: Float?
    /// `voxelRemesh`: volume-keeping smoothing rounds, 0...100.
    public var smooth: Int?
    /// `voxelRemesh`: merge flat areas into larger quads, 0...1.
    public var adaptivity: Float?
    /// `voxelRemesh`: thickness for open sheets in meters; 0 closes every piece by winding number, so flat sheets vanish.
    public var shell: Float?
    /// `voxelRemesh` / `quadRemesh`: carry parts, UVs, sharp edges, creases and seams over from the input (default true for `voxelRemesh`, false for `quadRemesh`).
    public var transfer: Bool?
    /// `shrinkwrap`: vertices farther than this from their target point stay where they are.
    public var limit: Float?
    /// `shrinkwrap`: distance kept from the target surface, along its normal (default 0).
    public var gap: Float?
    /// `shrinkwrap` mode `project`: `both` ways along the direction (default), only `forward` or only `backward`.
    public var sides: String?
    /// `smooth`: open boundaries move `along` themselves (default), stay `fixed`, or move `free`ly.
    public var border: String?
    /// `smooth`: follow each shrinking step with an inflating one (Taubin), so the volume holds.
    public var preserve: Bool?
    /// `lattice`: control points along x, y and z, 2...16 each.
    public var grid: [Int]?
    /// `lattice`: corners of the box the grid spans; default the bounds of the selection.
    public var low: V3?
    public var high: V3?
    /// `lattice`: how far each control point moved, x fastest, then y, then z.
    public var offsets: [V3]?
    /// `curveDeform`: scale across the path at each path point.
    public var radii: [Float]?
    /// `array` mode `fit`: the length the copies fill.
    public var length: Float?
    /// `array`: a shape, mesh or model placed one step before the first copy.
    public var startCap: String?
    /// `array`: a shape, mesh or model placed one step after the last copy.
    public var endCap: String?
    /// Deforming kinds: fade the effect by position, between two points or around one.
    public var gradient: PolyGradient?
    /// `selection`: the name a selection is saved under, for the `named` selector.
    public var name: String?
    /// Retopology drawing: object-space points, laid on the target.
    public var points: [V3]?
    /// Retopology drawing: places in a picture, [0, 0] top left to [1, 1] bottom right, with the picture's `view`.
    public var pixels: [V2]?
    /// Retopology drawing: explicit normalized picture coordinates `[u, v]` in `0...1`.
    public var uv: [V2]?
    /// Retopology drawing: explicit image pixel coordinates `[x, y]`.
    public var imagePixels: [V2]?
    public var view: InspectionView?
    /// Retopology drawing: contact-sheet pictures returned by `previewAsset`.
    public var sheet: [PreviewPicture]?
    /// Retopology drawing: picture name within `sheet`.
    public var picture: String?
    /// `multires`: name of a multires sculpt asset holding the tangent-space displacements.
    public var sculpt: String?
    /// `multires`: subdivision level drawn in the viewport (0...8).
    public var level: Int?
    /// `multires`: subdivision level drawn for final renders (0...8, default `level`).
    public var renderLevel: Int?
    /// `spin`: copy selected geometry at each step without connecting walls (default `false`).
    public var duplicate: Bool?
    /// `spin`: weld coincident start/end vertices and remove internal duplicate caps (default `true` for full 2π).
    public var autoMerge: Bool?
    /// `spin`: weld tolerance in meters used by `autoMerge` (default `1e-5`).
    public var mergeDistance: Float?
    /// `extrudeAlongPath`: name of a `curve` shape in the scene's shape library.
    public var curve: String?
    /// `spin` / `extrudeAlongPath`: step count in `1...256`.
    public var steps: Int?
    /// `extrudeAlongPath`: total twist in radians along the path (default `0`).
    public var twist: Float?
    /// `extrudeAlongPath`: end cross-section scale in `0.01...10.0` (default `1.0`).
    public var taper: Float?
    /// `extrudeAlongPath`: reverse emitted face winding (default `false`).
    public var flipNormals: Bool?

    public init() {}

    enum CodingKeys: String, CodingKey, CaseIterable {
        case operand, operandPart, merge, clip, side, even, rim, sweep, path, texture, seed, size, midlevel, ratio, lock,
             orient, seams, stretch, resolution, margin, quads, limit, gap, sides, border, preserve, grid, low, high,
             offsets, radii, length, startCap, endCap, gradient, name
        case adaptive, sharp, guides, density, project, smooth, adaptivity, shell, transfer
        case points, pixels, uv, imagePixels, view, sheet, picture
        case sculpt, level, renderLevel
        case duplicate, autoMerge, mergeDistance, curve, steps, twist, taper, flipNormals
    }

    static let keys = CodingKeys.allCases.map(\.rawValue)

    var isEmpty: Bool { self == PolyModifierFields() }

    /// The modifier fields each kind reads; any other is refused so a typo cannot pass silently.
    static let accepted: [String: Set<CodingKeys>] = [
        "boolean": [.operand, .operandPart, .merge], "mirror": [.clip], "array": [.sweep],
        "solidify": [.side, .even, .rim], "spin": [.sweep, .duplicate, .autoMerge, .mergeDistance, .steps],
        "extrudeAlong": [.path, .sweep],
        "extrudeAlongPath": [.curve, .steps, .twist, .taper, .flipNormals, .sweep],
        "deform": [.sweep], "displace": [.texture, .seed, .size, .midlevel],
        "decimate": [.ratio, .lock, .quads], "repair": [.orient], "unwrap": [.seams, .stretch, .resolution, .margin],
        "quadRemesh": [.size, .adaptive, .sharp, .guides, .density, .sides, .transfer],
        "voxelRemesh": [.size, .resolution, .project, .smooth, .adaptivity, .shell, .transfer],
    ].merging(deformerAccepted) { a, b in a.union(b) }.merging(retopologyAccepted) { a, b in a.union(b) }
        .merging(multiresAccepted) { a, b in a.union(b) }

    func present() -> Set<CodingKeys> {
        let flags: [(CodingKeys, Bool)] = [
            (.operand, operand != nil), (.operandPart, operandPart != nil), (.merge, merge != nil), (.clip, clip != nil),
            (.side, side != nil), (.even, even != nil), (.rim, rim != nil), (.sweep, sweep != nil), (.path, path != nil),
            (.texture, texture != nil), (.seed, seed != nil), (.size, size != nil), (.midlevel, midlevel != nil),
            (.ratio, ratio != nil), (.lock, lock != nil), (.orient, orient != nil), (.seams, seams != nil),
            (.stretch, stretch != nil), (.resolution, resolution != nil), (.margin, margin != nil), (.quads, quads != nil),
            (.adaptive, adaptive != nil), (.sharp, sharp != nil), (.guides, guides != nil), (.density, density != nil),
            (.project, project != nil), (.smooth, smooth != nil), (.adaptivity, adaptivity != nil), (.shell, shell != nil),
            (.transfer, transfer != nil),
            (.limit, limit != nil), (.gap, gap != nil), (.sides, sides != nil), (.border, border != nil),
            (.preserve, preserve != nil), (.grid, grid != nil), (.low, low != nil), (.high, high != nil),
            (.offsets, offsets != nil), (.radii, radii != nil), (.length, length != nil), (.startCap, startCap != nil),
            (.endCap, endCap != nil), (.gradient, gradient != nil), (.name, name != nil),
            (.points, points != nil), (.pixels, pixels != nil), (.uv, uv != nil), (.imagePixels, imagePixels != nil),
            (.view, view != nil), (.sheet, sheet != nil), (.picture, picture != nil),
            (.sculpt, sculpt != nil), (.level, level != nil), (.renderLevel, renderLevel != nil),
            (.duplicate, duplicate != nil), (.autoMerge, autoMerge != nil), (.mergeDistance, mergeDistance != nil),
            (.curve, curve != nil), (.steps, steps != nil), (.twist, twist != nil), (.taper, taper != nil),
            (.flipNormals, flipNormals != nil),
        ]
        return Set(flags.filter(\.1).map(\.0))
    }
}

/// A part of a glTF model asset, by zero-based index or by material name.
public enum ModelPartReference: Codable, Sendable, Hashable, CustomStringConvertible {
    case index(Int)
    case name(String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { self = .index(i) }
        else { self = .name(try c.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .index(let i): try c.encode(i)
        case .name(let s): try c.encode(s)
        }
    }

    public var description: String {
        switch self {
        case .index(let i): "part \(i)"
        case .name(let s): "part \"\(s)\""
        }
    }

    static func label(index: Int, part: Model.Part) -> String {
        switch (part.nodeName, part.materialName) {
        case (let n?, let m?) where n != m: "\(index) \"\(n)\" (material: \"\(m)\")"
        case (let n?, _): "\(index) \"\(n)\""
        case (nil, let m?): "\(index) \"\(m)\""
        case (nil, nil): "\(index) (unnamed)"
        }
    }

    /// The matching part of a model, by zero-based index, glTF node name, or material name.
    public func resolve(in model: Model, named key: String) throws -> Int {
        let names = model.parts.enumerated().map { Self.label(index: $0.offset, part: $0.element) }
        switch self {
        case .index(let i) where model.parts.indices.contains(i): return i
        case .name(let s):
            let nodeHits = model.parts.indices.filter { model.parts[$0].nodeName == s }
            if nodeHits.count == 1 { return nodeHits[0] }
            let matHits = model.parts.indices.filter { model.parts[$0].materialName == s }
            if matHits.count == 1 { return matHits[0] }
            if nodeHits.count > 1 {
                throw ModelingError("Model \(key) has \(nodeHits.count) parts named \"\(s)\"; use an index: \(names.joined(separator: ", "))")
            }
            if matHits.count > 1 {
                throw ModelingError("Model \(key) has \(matHits.count) parts named \"\(s)\"; use an index: \(names.joined(separator: ", "))")
            }
        default: break
        }
        throw ModelingError("Model \(key) has no \(self); its parts are \(names.joined(separator: ", "))")
    }

    /// All matching part indices for `shape kind: "mesh"` extraction (merges primitives sharing a glTF node name).
    public func resolveIndices(in model: Model, named key: String) throws -> [Int] {
        if case .name(let s) = self {
            let nodeHits = model.parts.indices.filter { model.parts[$0].nodeName == s }
            if nodeHits.count > 1 { return nodeHits }
        }
        return [try resolve(in: model, named: key)]
    }
}

extension PolyEdit {
    /// Stack entries added by the modifier lane. They run like any other edit;
    /// `boolean` and texture `displace` read other assets through `PolyModifierInputs`.
    public static let modifierKinds = ["boolean", "decimate", "repair", "unwrap", "limitedDissolve", "spin",
                                       "extrudeAlong", "extrudeAlongPath", "deform", "displace", "quadRemesh", "voxelRemesh", "multires"] + deformerKinds
        + retopologyKinds

    /// One line per field a modifier kind reads, for editors and agents that list kinds generically.
    public static let modifierParameters: [String: [String: String]] = [
        "boolean": ["mode": "union | difference | intersection (default difference)",
                    "operand": "shape, mesh or model asset to combine with",
                    "operandPart": "model part index or material name", "offset": "operand translation",
                    "rotation": "operand XYZ Euler rotation", "scale": "operand scale",
                    "part": "part number for faces that come from the operand",
                    "merge": "merge cut triangles back into polygons, default true"],
        "decimate": ["ratio": "fraction of triangles to keep", "count": "or the triangle budget",
                     "amount": "maximum quadric error in meters", "angle": "also keep edges bent more than this",
                     "lock": "keep boundary vertices in place",
                     "quads": "pair triangles back into quads within trisToQuads' default limits, default false"],
        "repair": ["amount": "weld distance in meters, default 0", "count": "fill holes of at most this many edges, default 4096",
                   "orient": "wind every shell outward, default true"],
        "unwrap": ["mode": "charts | angle | seams", "select": "edge selector marking seams", "seams": "vertex index pairs marking seams",
                   "angle": "radians, crease or chart cone angle, default 60°", "stretch": "charts split above this stretch",
                   "count": "relaxation rounds", "resolution": "texture width in texels", "margin": "texels between charts"],
        "limitedDissolve": ["angle": "merge faces bent less than this, default 0.0873", "select": "faces that may merge"],
        "spin": ["select": "faces, vertices or open edges to sweep", "normal": "axis direction vector, default +Y",
                 "axis": "or x | y | z axis shorthand", "pivot": "a point on the axis",
                 "sweep": "total angle in radians, default 2π", "count": "steps (1...1024), default 12",
                 "steps": "steps alias (1...256)", "duplicate": "copy without connecting walls, default false",
                 "autoMerge": "weld coincident start/end vertices and drop internal caps (default true when |angle| is within 1e-5 of 2π)",
                 "mergeDistance": "weld tolerance in meters, default 1e-5"],
        "extrudeAlong": ["select": "faces to extrude", "path": "offsets from each region's centroid",
                         "sweep": "twist over the whole path", "amount": "scale at the end of the path, default 1"],
        "extrudeAlongPath": ["select": "faces to extrude", "curve": "named curve shape from the shape library",
                             "steps": "segments along the curve (1...256), default 16",
                             "twist": "total twist in radians, default 0",
                             "taper": "end scale factor (0.01...10.0), default 1.0",
                             "flipNormals": "reverse emitted face winding, default false"],
        "deform": ["mode": "bend | twist | taper", "axis": "x | y | z the deformation runs along", "sweep": "bend or twist angle",
                   "amount": "taper end scale", "normal": "bend direction", "pivot": "bend line", "select": "vertices to move"],
        "displace": ["mode": "noise | texture", "amount": "strength in meters", "size": "noise feature size", "seed": "noise seed",
                     "count": "noise octaves", "texture": "texture asset", "midlevel": "value that stays put", "select": "vertices to move"],
        "mirror": ["clip": "cut away what crosses the plane before reflecting"],
        "array": ["mode": "linear | radial", "scale": "scale step per copy", "sweep": "radial: total angle, default 2π",
                  "pivot": "radial center", "axis": "radial axis"],
        "solidify": ["side": "−1 inside … 1 outside", "even": "even thickness", "rim": "close open boundaries, default true"],
        "quadRemesh": PolyEdit.quadRemeshParameters,
        "voxelRemesh": ["size": "voxel edge in meters", "resolution": "or voxels along the longest side, default 128",
                        "count": "or about this many quads", "angle": "keep edges bent more than this crisp; absent gives a smooth skin",
                        "project": "pull toward the input, 0...1, default 0", "smooth": "smoothing rounds, default 0",
                        "adaptivity": "merge flat areas into larger quads, 0...1, default 0",
                        "axis": "x | y | z: mirror exactly across that plane through the origin",
                        "shell": "thickness for open sheets in meters, default 1.5 voxels; 0 closes every piece by winding number",
                        "transfer": "carry parts, UVs, sharp edges and creases from the input, default true"],
    ].merging(deformerParameters) { a, b in a.merging(b) { x, _ in x } }.merging(retopologyParameters) { a, _ in a }
        .merging(multiresParameters) { a, _ in a }

    static let modifierModes: [String: [String]] = [
        "boolean": MeshBooleanOperation.allCases.map(\.rawValue), "unwrap": MeshUnwrapOptions.Method.allCases.map(\.rawValue),
        "deform": ["bend", "twist", "taper", "stretch", "shear"], "displace": ["noise", "texture", "cell", "ridged", "billow"],
        "array": ["linear", "radial", "fit", "path"],
    ].merging(deformerModes) { a, _ in a }.merging(retopologyModes) { a, _ in a }

    /// Every kind's `mode` choices, base kinds and modifiers together.
    public static var editModes: [String: [String]] { modes.merging(modifierModes) { a, _ in a }.merging(uvModes) { a, _ in a } }

    /// Checks for modifier kinds, and for modifier fields on the kinds they extend.
    func validateModifier() throws {
        let used = modifier.present()
        if let unknown = used.subtracting(PolyModifierFields.accepted[kind] ?? []).map(\.rawValue).sorted().first {
            throw ModelingError("\(kind) does not use \(unknown)")
        }
        let e = modifier
        func range(_ x: Float?, _ r: ClosedRange<Float>, _ name: String) throws {
            if let x, !(x.isFinite && r.contains(x)) { throw ModelingError("\(kind) \(name) must be within \(r.lowerBound)...\(r.upperBound)") }
        }
        try range(e.sweep, -8 * .pi...8 * .pi, "sweep")
        try range(e.twist, -8 * .pi...8 * .pi, "twist")
        try range(e.taper, 0.01...10.0, "taper")
        try range(e.mergeDistance, 0...1e6, "mergeDistance")
        if let steps = e.steps, !(1...256).contains(steps) { throw ModelingError("\(kind) steps must be within 1...256") }
        try range(e.side, -1...1, "side")
        try range(e.size, 1e-6...1e6, "size")
        try range(e.midlevel, -1e6...1e6, "midlevel")
        try range(e.stretch, 1...1000, "stretch")
        if let ratio = e.ratio, !(ratio > 0 && ratio <= 1) { throw ModelingError("decimate ratio must be above 0 and at most 1") }
        if kind == "unwrap", let r = e.resolution, !(16...16384).contains(r) { throw ModelingError("unwrap resolution must be 16...16384") }
        if let m = e.margin, !(0...(e.resolution ?? 1024) / 4).contains(m) { throw ModelingError("unwrap margin must be 0...resolution/4") }
        if let seams = e.seams, !seams.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0 >= 0 } }) {
            throw ModelingError("unwrap seams must be pairs of vertex indices")
        }
        if let path = e.path {
            guard (2...4096).contains(path.count), path.allSatisfy({ max(abs($0.x), abs($0.y), abs($0.z)) <= 1e6 }) else {
                throw ModelingError("\(kind) path needs 2...4096 points within ±1000000 meters")
            }
        }
        if let name = e.operand ?? e.texture, name.trimmingCharacters(in: .whitespaces).isEmpty {
            throw ModelingError("\(kind) needs a non-empty asset name")
        }
        if case .index(let i)? = e.operandPart, i < 0 { throw ModelingError("operandPart must not be negative") }
        try validateDeformerFields()
        try validateRetopologyFields()
        guard Self.modifierKinds.contains(kind) else {
            if kind == "array", mode == "radial", count == nil { throw ModelingError("array needs a count") }
            if kind == "array", let s = scale, min(s.x, s.y, s.z) <= 0 { throw ModelingError("array scale step must be positive") }
            return
        }
        try select?.validate()
        func finite(_ v: V3?, _ limit: Float = 1e6) -> Bool { v.map { max(abs($0.x), abs($0.y), abs($0.z)) <= limit } != false }
        func size(_ x: Float?) -> Bool { x.map { $0.isFinite && abs($0) <= 1e6 } != false }
        guard size(amount), size(depth), size(radius), finite(offset), finite(pivot), finite(point), finite(normal),
              finite(rotation, 2 * .pi), finite(scale),
              angle.map({ kind == "spin" ? (-2 * Float.pi - 1e-5...2 * Float.pi + 1e-5).contains($0) : (0...Float.pi).contains($0) }) != false,
              part.map({ (0...65535).contains($0) }) != false, axis.map({ ["x", "y", "z"].contains($0) }) != false else {
            throw ModelingError("\(kind) has an out-of-range parameter")
        }
        if let mode, Self.modifierModes[kind]?.contains(mode) != true { throw ModelingError("\(kind) does not support mode \(mode)") }
        let counts: [String: ClosedRange<Int>] = ["decimate": 0...Int(Int32.max), "repair": 0...1_000_000, "unwrap": 0...1000,
                                                  "spin": 1...1024, "extrudeAlongPath": 1...256, "displace": 1...8,
                                                  "quadRemesh": QuadRemeshOptions.quadRange,
                                                  "voxelRemesh": 8...PolyMesh.maximumTriangles / 2]
            .merging(Self.deformerCounts) { a, _ in a }.merging(Self.retopologyCounts) { a, _ in a }
        if let count, counts[kind]?.contains(count) != true { throw ModelingError("\(kind) count is out of range") }
        switch kind {
        case "boolean":
            guard e.operand != nil else { throw ModelingError("boolean needs an operand") }
            guard scale.map({ min(abs($0.x), abs($0.y), abs($0.z)) >= 1e-6 }) != false else { throw ModelingError("boolean scale is too small") }
        case "decimate":
            guard e.ratio != nil || count != nil || amount != nil else { throw ModelingError("decimate needs ratio, count or amount") }
            guard e.ratio == nil || count == nil else { throw ModelingError("decimate takes ratio or count, not both") }
            guard amount.map({ $0 >= 0 }) != false else { throw ModelingError("decimate amount must not be negative") }
        case "repair": guard amount.map({ $0 >= 0 }) != false else { throw ModelingError("repair weld distance must not be negative") }
        case "spin":
            guard normal.map({ length($0) > 0 }) != false else { throw ModelingError("spin axis must not be zero") }
            guard angle == nil || e.sweep == nil else { throw ModelingError("spin takes sweep or angle, not both") }
            if let a = angle, a == 0 { throw ModelingError("spin angle must not be zero") }
        case "extrudeAlong": guard e.path != nil else { throw ModelingError("extrudeAlong needs a path") }
        case "extrudeAlongPath":
            guard let curve = e.curve, !curve.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ModelingError("extrudeAlongPath needs a curve shape name")
            }
        case "deform":
            guard let mode else { throw ModelingError("deform needs a mode: bend, twist or taper") }
            guard axis != nil else { throw ModelingError("deform needs an axis") }
            if ["taper", "stretch", "shear"].contains(mode) { guard amount != nil else { throw ModelingError("\(mode) needs an amount") } }
            else { guard e.sweep != nil else { throw ModelingError("\(mode) needs a sweep angle") } }
        case "displace":
            guard amount != nil else { throw ModelingError("displace needs an amount") }
            guard (mode == "texture") == (e.texture != nil) else { throw ModelingError("displace mode texture needs a texture, and only it") }
        case "quadRemesh": try validateQuadRemesh()
        case "voxelRemesh": try validateVoxelRemesh()
        case "multires": try validateMultires()
        case "drawFace", "drawStrip", "extendLoop", "fillPatch", "relaxOnSurface": try validateRetopology()
        default: try validateDeformer()
        }
    }
}

extension PolyMesh {
    /// Run a modifier kind, or an extended form of mirror, array or solidify.
    func modified(_ edit: PolyEdit, _ picked: PolySelection, inputs: PolyModifierInputs) throws -> PolyMesh {
        func as_(_ element: PolyElement) -> [Bool] { converting(picked, to: element).mask }
        switch edit.kind {
        case "boolean": return try boolean(edit, inputs: inputs)
        case "decimate": return try decimating(edit)
        case "repair": return try repairing(edit)
        case "unwrap": return try unwrapping(edit, seams: edit.select == nil ? nil : as_(.edge))
        case "limitedDissolve": return try dissolvingLimited(as_(.face), angle: edit.angle ?? 0.0873)
        case "spin":
            let extended = edit.modifier.duplicate != nil || edit.modifier.autoMerge != nil
                || edit.modifier.mergeDistance != nil || edit.modifier.steps != nil
                || edit.angle != nil || edit.axis != nil || picked.element == .vertex
            if extended { return try spinning(picked, edit) }
            if picked.element == .edge { return try sweeping(edges: picked.mask, edit) }
            return try sweeping(faces: as_(.face), edit)
        case "extrudeAlong":
            if picked.element == .edge { return try sweeping(edges: picked.mask, edit) }
            return try sweeping(faces: as_(.face), edit)
        case "extrudeAlongPath":
            return try extrudingAlongPath(as_(.face), edit, inputs: inputs)
        case "deform": return try faded(edit) { try $0.deformed(as_(.vertex), edit) }
        case "displace": return try faded(edit) { try $0.displaced(as_(.vertex), edit, inputs: inputs) }
        case "quadRemesh": return try quadRemeshing(edit, picked)
        case "voxelRemesh": return try voxelRemeshing(edit)
        case "multires": return try applyingMultires(edit, inputs: inputs)
        case "mirror": return try mirroredClipped(edit)
        case "array": return try arrayedModifier(edit, inputs: inputs)
        case "solidify": return try solidifiedShell(edit)
        default: return try deforming(edit, picked, inputs: inputs)
        }
    }
}

extension PolyEdit {
    /// Whether the modifier code runs this edit: a modifier kind, or mirror,
    /// array and solidify with a field only the extended forms read. Older
    /// stacks never take this path, so they rebuild exactly as before.
    var usesModifier: Bool {
        Self.modifierKinds.contains(kind) || !modifier.isEmpty || (kind == "array" && (mode != nil || scale != nil))
            || (kind == "triangulate" && mode != nil)
    }

    /// The shared fields in declaration order, as synthesis would write them, then the modifier fields.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(select, forKey: .select)
        try c.encodeIfPresent(amount, forKey: .amount)
        try c.encodeIfPresent(depth, forKey: .depth)
        try c.encodeIfPresent(count, forKey: .count)
        try c.encodeIfPresent(profile, forKey: .profile)
        try c.encodeIfPresent(offset, forKey: .offset)
        try c.encodeIfPresent(scale, forKey: .scale)
        try c.encodeIfPresent(rotation, forKey: .rotation)
        try c.encodeIfPresent(pivot, forKey: .pivot)
        try c.encodeIfPresent(radius, forKey: .radius)
        try c.encodeIfPresent(falloff, forKey: .falloff)
        try c.encodeIfPresent(point, forKey: .point)
        try c.encodeIfPresent(normal, forKey: .normal)
        try c.encodeIfPresent(axis, forKey: .axis)
        try c.encodeIfPresent(mode, forKey: .mode)
        try c.encodeIfPresent(part, forKey: .part)
        try c.encodeIfPresent(angle, forKey: .angle)
        try c.encodeIfPresent(fill, forKey: .fill)
        if disabled { try c.encode(true, forKey: .disabled) }
        if !modifier.isEmpty { try modifier.encode(to: encoder) }
        if !uv.isEmpty { try uv.encode(to: encoder) }
    }
}
