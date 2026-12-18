import Foundation

/// Fields of the texture layout entries of a polygon stack, saved flat in the
/// edit's JSON beside the shared `PolyEdit` fields and absent when unused, so
/// an older stack encodes exactly as before. `uvPack`, `uvUnwrap` and
/// `uvDensity` also read the modifier fields `resolution` and `margin`.
public struct PolyUVFields: Codable, Sendable, Equatable {
    /// `uvTransform`, `uvSplit`: translation in texture units.
    public var uvOffset: V2?
    /// `uvTransform`: scale about the pivot; a negative component mirrors.
    public var uvScale: V2?
    /// `uvTransform`: radians from +u toward +v, clockwise in a picture whose v runs down.
    public var uvRotation: Float?
    /// `uvTransform`: the point that scaling and rotation keep still.
    public var uvPivot: V2?
    /// Faces whose corners may change; default every face. Picks one copy of a vertex on a seam.
    public var within: PolySelector?
    /// `uvUnwrap`, `uvRelax`: vertices whose texture coordinates stay where they are.
    public var pins: PolySelector?
    /// `uvPack`: faces whose islands stay where they are and keep their space.
    public var locked: PolySelector?
    /// `uvPack`: none, right (quarter turns) or any (smallest bounding rectangle first, then quarter turns).
    public var rotate: String?
    /// `uvPack`: texture tiles in a row along u, from u = 0 (default 1).
    public var tiles: Int?
    /// `uvProject`: fit the projection into the unit square (default true); false keeps one unit per meter.
    public var fit: Bool?
    /// `uvProject` planar: the direction that runs up the picture, default +Y (or -Z looking along Y).
    public var up: V3?

    public init() {}

    enum CodingKeys: String, CodingKey, CaseIterable {
        case uvOffset, uvScale, uvRotation, uvPivot, within, pins, locked, rotate, tiles, fit, up
    }

    static let keys = CodingKeys.allCases.map(\.rawValue)

    var isEmpty: Bool { self == PolyUVFields() }

    func present() -> Set<CodingKeys> {
        let flags: [(CodingKeys, Bool)] = [
            (.uvOffset, uvOffset != nil), (.uvScale, uvScale != nil), (.uvRotation, uvRotation != nil), (.uvPivot, uvPivot != nil),
            (.within, within != nil), (.pins, pins != nil), (.locked, locked != nil), (.rotate, rotate != nil),
            (.tiles, tiles != nil), (.fit, fit != nil), (.up, up != nil),
        ]
        return Set(flags.filter(\.1).map(\.0))
    }

    /// The texture layout fields each kind reads; any other is refused so a typo cannot pass silently.
    static let accepted: [String: Set<CodingKeys>] = [
        "seam": [], "uvProject": [.fit, .up, .within], "uvUnwrap": [.pins], "uvRelax": [.pins],
        "uvTransform": [.uvOffset, .uvScale, .uvRotation, .uvPivot, .within], "uvAlign": [.within], "uvStraighten": [.within],
        "uvStitch": [], "uvSplit": [.uvOffset], "uvWeld": [.within], "uvPack": [.locked, .rotate, .tiles], "uvDensity": [],
    ]

    /// Modifier fields the texture layout kinds share.
    static let modifierFields: [String: Set<PolyModifierFields.CodingKeys>] = [
        "uvPack": [.resolution, .margin], "uvUnwrap": [.resolution, .margin], "uvDensity": [.resolution],
    ]
}

extension PolyEdit {
    /// Stack entries that lay out texture coordinates. They change UVs and
    /// seams only; positions, faces and the other edge attributes stay as they are.
    public static let uvKinds = ["seam", "uvProject", "uvUnwrap", "uvRelax", "uvTransform", "uvAlign", "uvStraighten",
                                 "uvStitch", "uvSplit", "uvWeld", "uvPack", "uvDensity"]

    public static let uvModes: [String: [String]] = [
        "seam": ["mark", "clear", "islands", "sharp"],
        "uvProject": ["planar", "box", "cylinder", "sphere", "quads"],
        "uvUnwrap": ["seams", "charts", "organic"],
        "uvTransform": ["selection", "islands"],
        "uvAlign": ["u", "v", "auto"],
        "uvStitch": ["island", "average"],
        "uvWeld": ["vertices", "point"],
        "uvPack": ["equal", "keep"],
    ]

    /// One line per field a texture layout kind reads, for editors and agents that list kinds generically.
    public static let uvParameters: [String: [String: String]] = [
        "seam": ["mode": "mark | clear | islands (mark where UVs already split) | sharp (mark sharp edges)", "select": "edges"],
        "uvProject": ["mode": "planar | box | cylinder | sphere | quads", "select": "faces, default all",
                      "normal": "planar: the direction looked along is -normal, default the faces' mean normal",
                      "up": "planar: direction up the picture", "axis": "cylinder, sphere: x | y | z, default y",
                      "pivot": "cylinder, sphere: center, default the faces' bounds center",
                      "point": "quads: start from the selected face nearest this point",
                      "fit": "fit into the unit square, default true"],
        "uvUnwrap": ["select": "faces to unwrap, default all", "pins": "vertices that keep their UVs",
                     "mode": "seams (cut only at marked seams) | charts (also cut by facing) | organic (automatic seams along concave and less visible edges); default seams when any edge is marked",
                     "count": "symmetric Dirichlet relaxation rounds after the conformal map, 0...1000, default 0",
                     "resolution": "texture width, when the whole mesh is packed", "margin": "texels between packed islands"],
        "uvRelax": ["select": "faces whose UVs may move", "pins": "vertices that stay", "count": "rounds, 1...1000, default 20"],
        "uvTransform": ["uvOffset": "move [u,v]", "uvScale": "scale [u,v]; negative mirrors", "uvRotation": "radians, +u toward +v",
                        "uvPivot": "center, default the selection's UV bounds center", "mode": "selection | islands (each about its own center)",
                        "within": "faces whose corners may move"],
        "uvAlign": ["mode": "u (one u, a vertical line) | v | auto", "within": "faces whose corners may move"],
        "uvStraighten": ["select": "edges of an open chain, or quads to lay out as a rectangle grid"],
        "uvStitch": ["select": "seam edges to close", "mode": "island (move the smaller island onto the larger) | average"],
        "uvSplit": ["select": "faces to separate from their island", "uvOffset": "where they go, default beside the island"],
        "uvWeld": ["mode": "vertices (each vertex's corners meet) | point (every selected corner meets)", "within": "faces"],
        "uvPack": ["select": "faces whose islands are packed, default all", "mode": "equal (one texel density) | keep (keep relative sizes)",
                   "rotate": "none | right | any, default right", "locked": "faces whose islands stay put",
                   "tiles": "tiles in a row along u, 1...100", "resolution": "texture width, default 1024", "margin": "texels between islands, default 4"],
        "uvDensity": ["amount": "texels per meter", "resolution": "texture width, default 1024", "select": "faces whose islands are scaled"],
    ]

    /// Ranges for the texture layout kinds, and a refusal of their fields on any other kind.
    func validateUV() throws {
        let used = uv.present()
        guard Self.uvKinds.contains(kind) else {
            if let field = used.map(\.rawValue).sorted().first { throw ModelingError("\(kind) does not use \(field)") }
            return
        }
        if let unknown = used.subtracting(PolyUVFields.accepted[kind] ?? []).map(\.rawValue).sorted().first {
            throw ModelingError("\(kind) does not use \(unknown)")
        }
        let shared = modifier.present()
        if let unknown = shared.subtracting(PolyUVFields.modifierFields[kind] ?? []).map(\.rawValue).sorted().first {
            throw ModelingError("\(kind) does not use \(unknown)")
        }
        try select?.validate()
        try uv.within?.validate()
        try uv.pins?.validate()
        try uv.locked?.validate()
        func finite(_ v: V3?, _ limit: Float = 1e6) -> Bool { v.map { max(abs($0.x), abs($0.y), abs($0.z)) <= limit } != false }
        func flat(_ v: V2?, _ limit: Float = 1e6) -> Bool { v.map { $0.x.isFinite && $0.y.isFinite && max(abs($0.x), abs($0.y)) <= limit } != false }
        guard finite(pivot), finite(point), finite(normal), finite(uv.up), flat(uv.uvOffset), flat(uv.uvPivot),
              flat(uv.uvScale), axis.map({ ["x", "y", "z"].contains($0) }) != false,
              amount.map({ $0.isFinite && abs($0) <= 1e6 }) != false,
              uv.uvRotation.map({ $0.isFinite && abs($0) <= 8 * .pi }) != false else {
            throw ModelingError("\(kind) has an out-of-range parameter")
        }
        if let mode, Self.uvModes[kind]?.contains(mode) != true {
            let choices = Self.uvModes[kind].map { ": use " + $0.joined(separator: ", ") } ?? ""
            throw ModelingError("\(kind) does not support mode \(mode)\(choices)")
        }
        if let scale = uv.uvScale, min(abs(scale.x), abs(scale.y)) < 1e-6 { throw ModelingError("uvScale must not be within 1e-6 of zero") }
        if let normal, length(normal) == 0 { throw ModelingError("\(kind) normal must not be zero") }
        if let up = uv.up, length(up) == 0 { throw ModelingError("uvProject up must not be zero") }
        if let rotate = uv.rotate, !["none", "right", "any"].contains(rotate) {
            throw ModelingError("uvPack rotate must be none, right or any")
        }
        if let tiles = uv.tiles, !(1...100).contains(tiles) { throw ModelingError("uvPack tiles must be 1...100") }
        if let r = modifier.resolution, !(16...16384).contains(r) { throw ModelingError("\(kind) resolution must be 16...16384") }
        if let m = modifier.margin, !(0...(modifier.resolution ?? 1024) / 4).contains(m) {
            throw ModelingError("\(kind) margin must be 0...resolution/4 texels")
        }
        let counts: [String: ClosedRange<Int>] = ["uvUnwrap": 0...1000, "uvRelax": 1...1000]
        if let count, counts[kind]?.contains(count) != true { throw ModelingError("\(kind) count must be within \(counts[kind].map { "\($0.lowerBound)...\($0.upperBound)" } ?? "nothing: it takes no count")") }
        switch kind {
        case "uvDensity":
            guard let amount, amount > 0 else { throw ModelingError("uvDensity needs an amount: texels per meter above 0") }
        case "uvTransform":
            guard uv.uvOffset != nil || uv.uvScale != nil || uv.uvRotation != nil else {
                throw ModelingError("uvTransform needs uvOffset, uvScale or uvRotation")
            }
        default: break
        }
    }
}

extension PolyMesh {
    /// Run a texture layout kind on the selection the edit resolved.
    func uvEdited(_ edit: PolyEdit, _ picked: PolySelection, inputs: PolyModifierInputs) throws -> PolyMesh {
        let within = try edit.uv.within.map { try uvFaces(select($0)) }
        switch edit.kind {
        case "seam": return try seamed(converting(picked, to: .edge).mask, mode: edit.mode ?? "mark")
        case "uvProject": return try projectingUV(uvFaces(picked).enumerated().map { $1 && within?[$0] != false }, edit)
        case "uvUnwrap": return try unwrappingUV(uvFaces(picked), edit)
        case "uvRelax": return try relaxingUV(uvFaces(picked), edit)
        case "uvTransform": return try transformingUV(uvCorners(picked, within: within), edit)
        case "uvAlign": return try aligningUV(uvCorners(picked, within: within), mode: edit.mode ?? "auto")
        case "uvStraighten": return try straighteningUV(picked, within: within)
        case "uvStitch": return try stitchingUV(converting(picked, to: .edge).mask, mode: edit.mode ?? "island")
        case "uvSplit": return try splittingUV(uvFaces(picked), offset: edit.uv.uvOffset)
        case "uvWeld": return try weldingUV(uvCorners(picked, within: within), mode: edit.mode ?? "vertices")
        case "uvPack": return try packingUV(uvFaces(picked), edit)
        default: return try densityUV(uvFaces(picked), edit)
        }
    }

    /// Faces a selection touches: its own faces, or every face with a corner on a chosen vertex or edge.
    func uvFaces(_ s: PolySelection) -> [Bool] {
        switch s.element {
        case .face: return s.mask
        case .edge:
            var mask = [Bool](repeating: false, count: faceCount)
            for e in s.indices { for f in edgeFaces(e) { mask[f] = true } }
            return mask
        case .vertex:
            var mask = [Bool](repeating: false, count: faceCount)
            for h in corners.indices where s.mask[corners[h]] { mask[cornerFaces[h]] = true }
            return mask
        }
    }

    /// The corners an edit moves. Faces give their corners, edges the corners at both
    /// ends on either side, vertices all their corners; `within` keeps those on its faces.
    /// Any other corner of the same vertex at the same texture point comes along, so an
    /// island never tears where the selection ends.
    func uvCorners(_ s: PolySelection, within: [Bool]?) -> [Bool] {
        var mask = [Bool](repeating: false, count: cornerCount)
        switch s.element {
        case .face: for f in s.indices { for h in face(f) { mask[h] = true } }
        case .edge:
            for e in s.indices {
                let h = edgeCorners[e]
                for side in [h, twins[h]] where side >= 0 {
                    mask[side] = true
                    mask[next(side)] = true
                }
            }
        case .vertex: for h in corners.indices where s.mask[corners[h]] { mask[h] = true }
        }
        if let within { for h in mask.indices where !within[cornerFaces[h]] { mask[h] = false } }
        return stuck(mask, within: within)
    }

    /// Add every corner that shares a vertex and a texture point with a chosen one.
    func stuck(_ chosen: [Bool], within: [Bool]? = nil) -> [Bool] {
        struct Key: Hashable { let vertex: Int; let u, v: UInt32 }
        var keys = Set<Key>()
        for h in chosen.indices where chosen[h] { keys.insert(Key(vertex: corners[h], u: (uvs[h].x + 0).bitPattern, v: (uvs[h].y + 0).bitPattern)) }
        return corners.indices.map { h in
            chosen[h] || (within?[cornerFaces[h]] != false
                          && keys.contains(Key(vertex: corners[h], u: (uvs[h].x + 0).bitPattern, v: (uvs[h].y + 0).bitPattern)))
        }
    }

    /// The same mesh with new texture coordinates. Topology, numbering and edge attributes are kept.
    func withUVs(_ next: [V2]) throws -> PolyMesh {
        guard next.count == cornerCount else { throw ModelingError("Expected \(cornerCount) texture coordinates") }
        guard next.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 1e6 && abs($0.y) <= 1e6 }) else {
            throw ModelingError("UVs must be finite and within ±1000000")
        }
        var mesh = PolyMesh(positions: positions, faceStart: faceStart, corners: corners, uvs: next, parts: parts, creases: creases,
                            sharp: sharp, seams: seams, twins: twins, cornerFaces: cornerFaces, edges: edges,
                            edgeCorners: edgeCorners, vertexCorners: vertexCorners)
        // Saved selections and normal weighting belong to the topology, which a new layout leaves alone.
        (mesh.groups, mesh.normalWeighting) = (groups, normalWeighting)
        return mesh
    }

    func edgeFlags(_ e: Int) -> EdgeFlags { EdgeFlags(crease: creases[e], sharp: sharp[e], seam: seams[e]) }

    // MARK: Seams and islands

    /// Mark or clear seams on the chosen edges, or mark the chosen edges that already
    /// split the layout (`islands`) or are sharp (`sharp`).
    func seamed(_ chosen: [Bool], mode: String) throws -> PolyMesh {
        var builder = PolyBuilder(self, faces: true)
        for e in 0..<edgeCount where chosen[e] {
            let (a, b) = edgeVertices(e)
            var value = builder.flag(a, b)
            switch mode {
            case "clear": value.seam = false
            case "islands": value.seam = value.seam || (!isBoundary(edge: e) && !uvContinuous(edgeCorners[e]))
            case "sharp": value.seam = value.seam || sharp[e]
            default: value.seam = true
            }
            builder.setFlag(a, b, value)
        }
        return try builder.build(keepingUnused: true)
    }

    /// Whether the faces on both sides of half-edge `h` agree in texture coordinates at both ends.
    public func uvContinuous(_ h: Int) -> Bool {
        let t = twins[h]
        guard t >= 0 else { return false }
        return uvs[h] == uvs[next(t)] && uvs[next(h)] == uvs[t]
    }

    /// The island of every face, numbered in order of each island's first face. An island
    /// is a run of faces joined across edges whose two sides agree in texture coordinates.
    public func uvIslands() -> (island: [Int], count: Int) {
        var island = [Int](repeating: -1, count: faceCount), count = 0, stack: [Int] = []
        for seed in 0..<faceCount where island[seed] < 0 {
            island[seed] = count
            stack.append(seed)
            while let f = stack.popLast() {
                for h in face(f) where twins[h] >= 0 && uvContinuous(h) {
                    let g = cornerFaces[twins[h]]
                    if island[g] < 0 {
                        island[g] = count
                        stack.append(g)
                    }
                }
            }
            count += 1
        }
        return (island, count)
    }

    /// Selector kinds that read the texture layout: `island`, `uvBox` and `seam`.
    func resolveUV(_ s: PolySelector, operand: () throws -> PolySelection) throws -> PolySelection {
        switch s.kind {
        case "seam": return PolySelection(.edge, seams)
        case "island":
            let (island, count) = uvIslands()
            var chosen = [Bool](repeating: false, count: count)
            if let numbers = s.indices {
                for i in numbers {
                    guard i < count else { throw ModelingError("island \(i) does not exist; the layout has \(count) islands") }
                    chosen[i] = true
                }
            } else {
                let touched = uvFaces(try operand())
                for f in 0..<faceCount where touched[f] { chosen[island[f]] = true }
            }
            return PolySelection(.face, island.map { chosen[$0] })
        default:
            let low = s.uvLow!, high = s.uvHigh!
            func inside(_ p: V2) -> Bool { p.x >= low.x && p.y >= low.y && p.x <= high.x && p.y <= high.y }
            switch s.element ?? .face {
            case .face:
                return selection(.face) { f in
                    var sum = V2.zero
                    for h in face(f) { sum += uvs[h] }
                    return inside(sum / Float(face(f).count))
                }
            case .vertex:
                var mask = [Bool](repeating: false, count: vertexCount)
                for h in corners.indices where inside(uvs[h]) { mask[corners[h]] = true }
                return PolySelection(.vertex, mask)
            case .edge:
                return selection(.edge) { e in
                    let h = edgeCorners[e]
                    return [h, twins[h]].contains { $0 >= 0 && inside((uvs[$0] + uvs[next($0)]) * 0.5) }
                }
            }
        }
    }
}
