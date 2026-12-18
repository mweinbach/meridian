import Foundation

/// How strongly a deforming stack entry acts at each point: 1 at `to` and 0 at
/// `from` along the line between them, or 1 at `point` falling to 0 at
/// `radius` around it. `curve` shapes the fade with the names proportional
/// editing uses; `invert` swaps the ends. Points beyond the ends hold the end value.
public struct PolyGradient: Codable, Sendable, Equatable {
    public var from: V3?
    public var to: V3?
    public var point: V3?
    public var radius: Float?
    /// smooth (default) | linear | sharp | root | constant
    public var curve: String?
    public var invert: Bool?

    public init(from: V3? = nil, to: V3? = nil, point: V3? = nil, radius: Float? = nil, curve: String? = nil,
                invert: Bool? = nil) {
        self.from = from
        self.to = to
        self.point = point
        self.radius = radius
        self.curve = curve
        self.invert = invert
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case from, to, point, radius, curve, invert }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "gradient")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        from = try c.decodeIfPresent(V3.self, forKey: .from)
        to = try c.decodeIfPresent(V3.self, forKey: .to)
        point = try c.decodeIfPresent(V3.self, forKey: .point)
        radius = try c.decodeIfPresent(Float.self, forKey: .radius)
        curve = try c.decodeIfPresent(String.self, forKey: .curve)
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert)
    }

    public static let curves = ["smooth", "linear", "sharp", "root", "constant"]

    func validate() throws {
        func within(_ v: V3?) -> Bool { v.map { max(abs($0.x), abs($0.y), abs($0.z)) <= 1e6 } != false }
        guard within(from), within(to), within(point) else { throw ModelingError("gradient points must lie within ±1000000 meters") }
        let line = from != nil || to != nil, round = point != nil || radius != nil
        guard line != round else { throw ModelingError("gradient takes from and to, or point and radius") }
        if line {
            guard let from, let to, length(to - from) > 1e-9 else { throw ModelingError("gradient needs two different points, from and to") }
        } else {
            guard point != nil, let radius, radius.isFinite, radius > 0, radius <= 1e6 else {
                throw ModelingError("gradient needs a point and a radius within 0...1000000 meters")
            }
        }
        if let curve, !Self.curves.contains(curve) {
            throw ModelingError("gradient curve must be one of \(Self.curves.joined(separator: ", "))")
        }
    }

    /// The weight at a point, 0...1.
    public func weight(at p: V3) -> Float {
        var x: Float
        if let from, let to {
            let d = to - from
            x = min(1, max(0, dot(p - from, d) / dot(d, d)))
        } else {
            x = 1 - min(1, length(p - point!) / radius!)
        }
        switch curve ?? "smooth" {
        case "linear": break
        case "sharp": x *= x
        case "root": x = x.squareRoot()
        case "constant": x = x > 0 ? 1 : 0
        default: x = x * x * (3 - 2 * x)
        }
        return invert == true ? 1 - x : x
    }
}

extension PolyModifierFields {
    /// Modifier fields of the kinds added after the first set, and of the base kinds they extend.
    static let deformerAccepted: [String: Set<CodingKeys>] = [
        "shrinkwrap": [.operand, .operandPart, .limit, .gap, .sides, .gradient],
        "smooth": [.border, .preserve, .gradient], "lattice": [.grid, .low, .high, .offsets, .gradient],
        "curveDeform": [.path, .radii, .sweep, .gradient], "cast": [.gradient], "wireframe": [.side, .even],
        "screw": [.sweep], "selection": [.name], "transform": [.gradient],
        "array": [.length, .path, .startCap, .endCap], "deform": [.gradient], "displace": [.gradient],
    ]
}

extension PolyEdit {
    /// The stack kinds this file adds. Each keeps the vertex numbering, UVs, parts,
    /// creases and sharp edges of whatever it does not rebuild.
    public static let deformerKinds = ["shrinkwrap", "smooth", "lattice", "curveDeform", "cast", "wireframe", "weld", "screw",
                                       "weightedNormals", "edgeSplit", "mask", "selection"]

    static let gradientHelp = "fade by position: {from, to} or {point, radius}, with curve and invert"

    static let deformerParameters: [String: [String: String]] = [
        "shrinkwrap": ["mode": "nearest | project | surface (default nearest)", "operand": "shape, mesh or model to wrap onto",
                       "operandPart": "model part index or material name", "offset": "target translation",
                       "rotation": "target XYZ Euler rotation", "scale": "target scale",
                       "normal": "project: ray direction, default each vertex normal",
                       "sides": "project: both | forward | backward, default both", "amount": "blend toward the target, default 1",
                       "limit": "farther vertices stay put", "gap": "distance kept along the target normal, default 0",
                       "select": "vertices to move", "gradient": gradientHelp],
        "smooth": ["mode": "uniform | cotangent weights, default uniform", "count": "rounds, 1...1000, default 1",
                   "amount": "step toward the neighbours' mean, 0...1, default 0.5",
                   "preserve": "add Taubin's inflating step so the volume holds, default false",
                   "border": "open boundaries: along | fixed | free, default along", "select": "vertices to move",
                   "gradient": gradientHelp],
        "lattice": ["grid": "control points along x, y, z, 2...16 each", "low": "box corner, default selection bounds",
                    "high": "opposite box corner", "offsets": "per control point, x fastest, then y, then z",
                    "mode": "linear | bezier | bspline, default bezier", "select": "vertices to move", "gradient": gradientHelp],
        "curveDeform": ["path": "points the curve passes through, 2...4096", "axis": "x | y | z laid along the path, default x",
                        "mode": "keep lengths | stretch the selection over the whole path, default keep",
                        "radii": "scale across the path at each point", "sweep": "twist over the whole path",
                        "pivot": "point on the line that follows the path, default the selection's centre",
                        "select": "vertices to move", "gradient": gradientHelp],
        "cast": ["mode": "sphere | cylinder | box", "amount": "blend toward the form, −10...10, default 1",
                 "radius": "size of the form, default the mean distance", "pivot": "centre, default the selection's centre",
                 "axis": "cylinder axis, default y", "select": "vertices to move", "gradient": gradientHelp],
        "wireframe": ["amount": "strut thickness, default 0.02", "side": "−1 inside … 1 outside, default 0",
                      "even": "keep the thickness at sharp corners, default true"],
        "weld": ["amount": "distance, default 0.001", "mode": "all | boundary, default all"],
        "screw": ["select": "faces or open edges to sweep", "normal": "axis direction, default +Y", "pivot": "a point on the axis",
                  "sweep": "total angle, default 2π", "count": "steps, default 16", "amount": "rise along the axis per full turn"],
        "weightedNormals": ["mode": "area | angle | areaAngle, default area",
                            "amount": "weight 1...100; 50 weighs faces by their area, more favours large faces further"],
        "edgeSplit": ["angle": "split edges bent more than this, default 0.5236", "mode": "both | angle | sharp, default both"],
        "mask": ["select": "faces to keep or remove", "mode": "keep | remove, default keep"],
        "selection": ["select": "what to save", "name": "the name the named selector recalls"],
        "deform": ["amount": "taper end scale, stretch factor along the axis, or shear slope", "gradient": gradientHelp],
        "displace": ["normal": "fixed direction instead of each vertex normal", "gradient": gradientHelp],
        "transform": ["gradient": gradientHelp],
        "array": ["length": "fit: the length to fill with whole steps", "path": "path: points the copies follow",
                  "startCap": "shape, mesh or model one step before the first copy",
                  "endCap": "shape, mesh or model one step after the last copy"],
        "triangulate": ["mode": "clip | beauty | shortest | longest | fan, default clip"],
    ]

    static let deformerModes: [String: [String]] = [
        "shrinkwrap": ["nearest", "project", "surface"], "smooth": ["uniform", "cotangent"],
        "lattice": ["linear", "bezier", "bspline"], "curveDeform": ["keep", "stretch"], "cast": ["sphere", "cylinder", "box"],
        "weld": ["all", "boundary"], "weightedNormals": ["area", "angle", "areaAngle"], "edgeSplit": ["both", "angle", "sharp"],
        "mask": ["keep", "remove"], "triangulate": ["clip", "beauty", "shortest", "longest", "fan"],
    ]

    static let deformerCounts: [String: ClosedRange<Int>] = ["smooth": 1...1000, "screw": 1...4096]

    /// Ranges of the fields added with these kinds, whichever kind carries them.
    func validateDeformerFields() throws {
        let e = modifier
        func finite(_ v: V3?) -> Bool { v.map { max(abs($0.x), abs($0.y), abs($0.z)) <= 1e6 } != false }
        if let limit = e.limit, !(limit.isFinite && limit > 0 && limit <= 1e6) { throw ModelingError("\(kind) limit must be above 0 and at most 1000000") }
        if let gap = e.gap, !(gap.isFinite && abs(gap) <= 1e6) { throw ModelingError("\(kind) gap must be within ±1000000") }
        if kind != "quadRemesh", let sides = e.sides, !["both", "forward", "backward"].contains(sides) {
            throw ModelingError("\(kind) sides must be both, forward or backward")
        }
        if let border = e.border, !["along", "fixed", "free"].contains(border) {
            throw ModelingError("\(kind) border must be along, fixed or free")
        }
        if let grid = e.grid, !(grid.count == 3 && grid.allSatisfy { (2...16).contains($0) }) {
            throw ModelingError("\(kind) grid needs three counts of 2...16 control points")
        }
        guard finite(e.low), finite(e.high) else { throw ModelingError("\(kind) box corners must lie within ±1000000 meters") }
        if (e.low == nil) != (e.high == nil) { throw ModelingError("\(kind) needs both low and high box corners") }
        if let low = e.low, let high = e.high, !(low.x < high.x && low.y < high.y && low.z < high.z) {
            throw ModelingError("\(kind) low must be below high on every axis")
        }
        if let offsets = e.offsets, !(offsets.count <= 4096 && offsets.allSatisfy { finite($0) }) {
            throw ModelingError("\(kind) offsets must be at most 4096 points within ±1000000 meters")
        }
        if let radii = e.radii, !(radii.count <= 4096 && radii.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1e6 }) {
            throw ModelingError("\(kind) radii must be at most 4096 values within 0...1000000")
        }
        if let length = e.length, !(length.isFinite && length > 0 && length <= 1e6) {
            throw ModelingError("\(kind) length must be above 0 and at most 1000000")
        }
        for cap in [e.startCap, e.endCap] {
            if let cap, cap.trimmingCharacters(in: .whitespaces).isEmpty { throw ModelingError("\(kind) needs a non-empty cap name") }
        }
        if let name = e.name, name.trimmingCharacters(in: .whitespaces).isEmpty || name.count > 160 {
            throw ModelingError("\(kind) name must be 1...160 characters")
        }
        try e.gradient?.validate()
        if kind == "array" {
            if mode == "fit" {
                guard e.length != nil, let offset, length(offset) > 0 else { throw ModelingError("array fit needs a length and a step offset") }
            } else if e.length != nil { throw ModelingError("array length is only for mode fit") }
            if mode == "path" {
                guard e.path != nil else { throw ModelingError("array path needs path points") }
                guard offset.map({ length($0) > 0 }) != false else { throw ModelingError("array path step must not be zero") }
            } else if e.path != nil { throw ModelingError("array path points are only for mode path") }
            if mode == "fit" || mode == "path", count != nil { throw ModelingError("array \(mode!) works out the count itself") }
        }
    }

    /// What each added kind needs before it can run.
    func validateDeformer() throws {
        let e = modifier
        func ratio(_ x: Float?, _ name: String, _ range: ClosedRange<Float>) throws {
            if let x, !range.contains(x) { throw ModelingError("\(kind) \(name) must be within \(range.lowerBound)...\(range.upperBound)") }
        }
        switch kind {
        case "shrinkwrap":
            guard e.operand != nil else { throw ModelingError("shrinkwrap needs an operand to wrap onto") }
            guard scale.map({ min(abs($0.x), abs($0.y), abs($0.z)) >= 1e-6 }) != false else { throw ModelingError("shrinkwrap scale is too small") }
            guard normal.map({ length($0) > 0 }) != false else { throw ModelingError("shrinkwrap direction must not be zero") }
            try ratio(amount, "amount", -10...10)
            if e.sides != nil, mode != "project" { throw ModelingError("shrinkwrap sides is only for mode project") }
        case "smooth": try ratio(amount, "amount", 0...1)
        case "lattice":
            guard let grid = e.grid else { throw ModelingError("lattice needs a grid of control points, such as [3,3,3]") }
            if let offsets = e.offsets, offsets.count != grid.reduce(1, *) {
                throw ModelingError("lattice offsets must have \(grid.reduce(1, *)) points, one per control point; got \(offsets.count)")
            }
        case "curveDeform":
            guard let path = e.path, (2...4096).contains(path.count) else { throw ModelingError("curveDeform needs a path of 2...4096 points") }
            if let radii = e.radii, radii.count != path.count { throw ModelingError("curveDeform needs one radius per path point") }
        case "cast":
            guard mode != nil else { throw ModelingError("cast needs a mode: sphere, cylinder or box") }
            try ratio(amount, "amount", -10...10)
            if let radius, radius <= 0 { throw ModelingError("cast radius must be positive") }
        case "wireframe": if let amount, amount <= 0 { throw ModelingError("wireframe thickness must be positive") }
        case "weld": if let amount, amount < 0 { throw ModelingError("weld distance must not be negative") }
        case "screw":
            guard amount != nil else { throw ModelingError("screw needs an amount: the rise per full turn") }
            guard normal.map({ length($0) > 0 }) != false else { throw ModelingError("screw axis must not be zero") }
            guard e.sweep.map({ $0 != 0 }) != false else { throw ModelingError("screw sweep must not be zero") }
        case "weightedNormals": try ratio(amount, "weight", 1...100)
        case "mask": guard select != nil else { throw ModelingError("mask needs a selector of what to keep or remove") }
        case "selection":
            guard e.name != nil else { throw ModelingError("selection needs a name") }
            guard select != nil else { throw ModelingError("selection needs a selector to save") }
        default: break
        }
    }
}

extension PolyMesh {
    /// Run a deforming body, then fade its movement by the edit's gradient,
    /// measured at each vertex's place before the edit.
    func faded(_ edit: PolyEdit, _ body: (PolyMesh) throws -> PolyMesh) throws -> PolyMesh {
        let result = try body(self)
        guard let gradient = edit.modifier.gradient else { return result }
        guard result.vertexCount == vertexCount else { throw ModelingError("\(edit.kind) changes the vertices and cannot fade") }
        return try result.moving(positions.indices.map { v in
            let w = gradient.weight(at: positions[v])
            return positions[v] + (result.positions[v] - positions[v]) * w
        })
    }

    /// The kinds added with this file, plus `transform` with a gradient and `triangulate` with a mode.
    func deforming(_ edit: PolyEdit, _ picked: PolySelection, inputs: PolyModifierInputs) throws -> PolyMesh {
        func as_(_ element: PolyElement) -> [Bool] { converting(picked, to: element).mask }
        switch edit.kind {
        case "transform": return try faded(edit) { try $0.transformed(as_(.vertex), edit) }
        case "shrinkwrap": return try faded(edit) { try $0.shrinkwrapped(as_(.vertex), edit, inputs: inputs) }
        case "smooth": return try faded(edit) { try $0.smoothed(as_(.vertex), edit) }
        case "lattice": return try faded(edit) { try $0.latticed(as_(.vertex), edit) }
        case "curveDeform": return try faded(edit) { try $0.curveDeformed(as_(.vertex), edit) }
        case "cast": return try faded(edit) { try $0.cast(as_(.vertex), edit) }
        case "wireframe": return try wireframed(edit)
        case "weld":
            let open = edit.mode == "boundary"
            let chosen = (0..<vertexCount).map { !open || isBoundary(vertex: $0) }
            return try remapped(weldMap(chosen, threshold: edit.amount ?? 0.001), positions: positions)
        case "screw":
            if picked.element == .edge { return try sweeping(edges: picked.mask, edit) }
            return try sweeping(faces: as_(.face), edit)
        case "weightedNormals":
            var copy = self
            copy.normalWeighting = PolyNormalWeighting(mode: edit.mode ?? "area", weight: edit.amount ?? 50)
            return copy
        case "edgeSplit":
            let how = edit.mode ?? "both", limit = edit.angle ?? .pi / 6
            return try ripped((0..<edgeCount).map { e in
                (how != "sharp" && (dihedral(e) ?? 0) > limit) || (how != "angle" && sharp[e])
            })
        case "mask":
            let faces = as_(.face), keep = edit.mode != "remove"
            let gone = faces.map { $0 != keep }
            guard gone.contains(false) else { throw ModelingError("mask leaves no faces") }
            return try deleting(PolySelection(.face, gone))
        case "selection": return try storing(picked, as: edit.modifier.name!)
        case "triangulate": return try triangulated(as_(.face), mode: edit.mode ?? "clip")
        default: return try retopologyEdit(edit, picked, inputs: inputs)
        }
    }

    /// Blend selected vertices toward a sphere, a cylinder about `axis` or a
    /// box, all centred on `pivot` (default the selection's centre) and of size
    /// `radius` (default the mean distance, or for the box the mean largest coordinate).
    func cast(_ chosen: [Bool], _ edit: PolyEdit) throws -> PolyMesh {
        let picked = chosen.indices.filter { chosen[$0] }
        guard !picked.isEmpty else { return self }
        let center = edit.pivot ?? centroid(chosen), factor = edit.amount ?? 1
        var axis = V3.zero
        axis[["x", "y", "z"].firstIndex(of: edit.axis ?? "y")!] = 1
        func across(_ d: V3) -> V3 { edit.mode == "cylinder" ? d - axis * dot(d, axis) : d }
        func size(_ d: V3) -> Float {
            let a = across(d)
            return edit.mode == "box" ? max(abs(a.x), abs(a.y), abs(a.z)) : length(a)
        }
        let radius = edit.radius ?? Float(picked.reduce(0.0) { $0 + Double(size(positions[$1] - center)) } / Double(picked.count))
        var out = positions
        for v in picked {
            let d = positions[v] - center, s = size(d)
            guard s > 1e-12 else { continue }
            let a = across(d), target = center + (d - a) + a * (radius / s)
            out[v] = positions[v] + (target - positions[v]) * factor
        }
        return try moving(out)
    }

    /// Triangulate selected faces: `clip` cuts ears in the face plane, `fan` joins every corner to the
    /// first, `shortest` and `longest` pick quad diagonals by length, and `beauty` flips diagonals inside
    /// each face until the smallest angle of its triangles can grow no more.
    func triangulated(_ faces: [Bool], mode: String) throws -> PolyMesh {
        if mode == "clip" { return try triangulated(faces) }
        var builder = PolyBuilder(self)
        for f in 0..<faceCount {
            let range = face(f)
            guard faces[f], range.count > 3 else { builder.copy(f, of: self); continue }
            var tris: [[Int]] = []
            if mode == "fan" {
                for k in 1..<(range.count - 1) { tris.append([range.lowerBound, range.lowerBound + k, range.lowerBound + k + 1]) }
            } else {
                var tri: [Int] = []
                triangulate(f, normal: faceNormal(f)) { h in
                    tri.append(h)
                    if tri.count == 3 { tris.append(tri); tri = [] }
                }
                if range.count == 4, mode != "beauty" {
                    let h = range.lowerBound
                    let d0 = length(positions[corners[h]] - positions[corners[h + 2]])
                    let d1 = length(positions[corners[h + 1]] - positions[corners[h + 3]])
                    // Both splits of a quad are valid only when it is convex; the clipper's choice stands otherwise.
                    let convex = (0..<4).allSatisfy { dot(cross(positions[corners[h + ($0 + 1) % 4]] - positions[corners[h + $0]],
                                                                positions[corners[h + ($0 + 2) % 4]] - positions[corners[h + ($0 + 1) % 4]]),
                                                          faceNormal(f)) > 0 }
                    if convex {
                        let first = mode == "shortest" ? d0 <= d1 : d0 >= d1
                        tris = first ? [[h, h + 1, h + 2], [h, h + 2, h + 3]] : [[h + 1, h + 2, h + 3], [h + 1, h + 3, h]]
                    }
                } else if mode == "beauty" {
                    tris = beautified(tris, normal: faceNormal(f))
                }
            }
            for t in tris { builder.face(t.map { corners[$0] }, t.map { uvs[$0] }, part: parts[f]) }
        }
        return try builder.build()
    }

    /// Lawson flips across the inner diagonals of one face's triangles, keeping
    /// each flip only when the smaller of the two triangles' least angles grows.
    private func beautified(_ input: [[Int]], normal: V3) -> [[Int]] {
        var tris = input
        func least(_ t: [Int]) -> Float {
            (0..<3).map { k -> Float in
                let p = positions[corners[t[k]]], a = positions[corners[t[(k + 1) % 3]]] - p, b = positions[corners[t[(k + 2) % 3]]] - p
                return atan2f(length(cross(a, b)), dot(a, b))
            }.min()!
        }
        func area(_ t: [Int]) -> Float {
            dot(cross(positions[corners[t[1]]] - positions[corners[t[0]]], positions[corners[t[2]]] - positions[corners[t[0]]]), normal)
        }
        var changed = true, rounds = 0
        while changed && rounds < 64 {
            changed = false
            rounds += 1
            for i in tris.indices { for j in (i + 1)..<tris.count {
                // Shared edge a->b in triangle i, b->a in triangle j.
                guard let (ka, kb) = (0..<3).lazy.compactMap({ k -> (Int, Int)? in
                    let a = tris[i][k], b = tris[i][(k + 1) % 3]
                    guard let m = tris[j].firstIndex(of: b), tris[j][(m + 1) % 3] == a else { return nil }
                    return (k, m)
                }).first else { continue }
                let a = tris[i][ka], b = tris[i][(ka + 1) % 3], c = tris[i][(ka + 2) % 3], d = tris[j][(kb + 2) % 3]
                let t1 = [c, a, d], t2 = [d, b, c]
                guard area(t1) > 0, area(t2) > 0 else { continue }
                if min(least(t1), least(t2)) > min(least(tris[i]), least(tris[j])) + 1e-6 {
                    tris[i] = t1
                    tris[j] = t2
                    changed = true
                }
            } }
        }
        return tris
    }
}
