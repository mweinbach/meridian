import Foundation
import Meridian

extension Catalog {
    static let groomPreviewFields: [String: String] = [
        "surface": "optional surface mesh, shape, sculpt or model asset to draw under the hair (default the groom's stored surface)",
        "part": "optional zero-based part index when surface is a model",
        "material": "optional material set key for the surface (<name>/color, /normal, /orm)",
        "hairTexture": "optional hair atlas texture key (from generateHairAtlas)",
        "hairColor": "optional linear [r,g,b] in 0...1 or \"#rrggbb\" sRGB color for the hair",
        "alphaCutoff": "alpha test threshold for hairTexture, 0...1, default 0.34",
        "views": "several pictures in one image, each named on it: any of front, back, left, right, top, bottom, threeQuarter. Replaces yaw and pitch.",
        "yaw": "heading of a single picture, radians within ±6.28, default 0.26",
        "pitch": "tilt of a single picture, radians within ±1.55, default -0.065",
        "target": "object-space point [x,y,z] at the middle of every picture, default the bounds center",
        "zoom": "0.25...50, default 1",
        "width": "image pixels, 64...4096, default 768",
        "height": "default width",
        "shading": "scene (default), clay, matcap, normals or uvCheck",
        "matcap": "look for shading matcap: clay, redWax, pearl, darkMetal, chrome or zebra",
        "cavity": "0...2, default 0",
        "wireframe": "true draws polygon edges over the surface",
        "flat": "true shades each facet by its own plane",
        "grid": "true rules each picture in tenths, numbered 1 to 9 along the top and left",
        "exposure": "exposure offset in stops, default 0",
        "backend": "software (default) or metal",
        "png": "also write the image to this .png path",
    ]

    static let groomPreviewOptions = Operation("A picture of the groom on its surface.", groomPreviewFields.merging([
        "before": "true also renders the groom before the strokes using the same framing, returning beforePreview and a side-by-side inline image",
        "beforePng": "also write the before image to this .png path (implies before: true)",
    ]) { a, _ in a })

    static let groomCommands: [String: Operation] = [
        "growGroom": Operation("Plant an initial hair groom on a surface region (face groups, named selection, sculpt mask, density map, box/sphere region, or normal facing) with a length and optional direction field. Writes a .groom.json asset and registers it under name.", required: ["name", "surface", "length"], [
            "name": "groom asset key",
            "path": "default @models/<name>.groom.json",
            "surface": "mesh, shape, sculpt or model asset key whose surface the guide roots sit on",
            "part": "optional zero-based part index when surface is a model",
            "count": "target guide count, 1...4096 (default 256 when density is omitted). Cannot be combined with density",
            "density": "target guides per square meter, 0.000001...1000000000000. Cannot be combined with count",
            "length": "guide length in meters, 0.00001...10000",
            "lengthVariation": "fractional downward variation in length, 0...0.9, default 0",
            "points": "control points per guide, 2...96, default 8",
            "width": "ribbon width in meters, 0.00001...100, default 0.01",
            "taper": "tip taper, 0...1, default 0.72",
            "pinned": "fraction of arc length held fixed in hair dynamics, 0...1",
            "response": "dynamics responsiveness, 0...1",
            "direction": "optional [x,y,z] direction blended with the surface normal from root to tip",
            "directionBlend": "blend weight toward direction or directionMap, 0...1, default 0.5",
            "directionMap": "optional RGB texture key encoding direction (rgb * 2 - 1), sampled by UV",
            "gravity": "downward droop toward tips, 0...4, default 0",
            "groups": "optional integer face group numbers (sculpt groups or shape/model parts)",
            "selection": "optional named face selection (for a shape)",
            "mask": "true weights density by a sculpt's vertex mask (0 none, 1 full), default false",
            "invertMask": "true uses 1 - mask when mask is true, default false",
            "densityMap": "optional texture key sampled by UV for painted density",
            "densityChannel": "channel of densityMap: r (default), g, b, a or luma",
            "region": "optional spatial clip: {center: [x,y,z], radius: m} or {lower: [x,y,z], upper: [x,y,z]}",
            "facing": "optional [x,y,z] direction; only grow where dot(normal, facing) >= facingMin",
            "facingMin": "minimum dot product for facing, -1...1, default 0",
            "symmetry": "optional symmetry: {mirror: [\"x\"], radial, axis, pivot}",
            "origin": "radial shading origin [x,y,z], default surface bounds center",
            "seed": "nonnegative integer seed, default 1",
            "overwrite": "replace an existing .groom.json file, default false",
            "preview": "optional preview object rendered after planting, with the fields of groomPreview minus name",
            "previewOnly": "grow, report and draw preview without writing or registering the groom",
        ]),
        "groomStrokes": Operation("Apply 1...256 grooming brush strokes to a hair groom asset on its surface, using the same engine function as Studio. Tools: comb, length, cut, puff, smooth, clump, part, add, delete. Each stroke is {tool, brush, path} plus optional tool fields (amount, density, direction, seed, view, collision). path accepts object-space points, uv, imagePixels or pixels aimed from groomPreview (with preview, view or sheet), or pass brush.samples directly as Studio records them. Saves the .groom.json asset, reports moved/added/removed counts, and can return before and after pictures.", required: ["name", "strokes"], [
            "name": "groom asset key",
            "surface": "optional surface mesh, shape, sculpt or model asset key (default the groom's stored surface)",
            "part": "optional zero-based part index when surface is a model",
            "strokes": "array of 1...256 {tool, brush, path, amount, density, direction, seed, view, collision}. brush: {radius (or pictureRadius with a picture path), strength 0...1, falloff, hardness, spacing, pressureRadius, pressureStrength, symmetry, curve, samples}. path: {points | uv | imagePixels | pixels, view | preview | sheet, picture, pressure, curved}. collision: true (default) keeps moved points of comb/puff/smooth/clump/part outside the scalp, false turns it off",
            "symmetry": "optional default symmetry {mirror, radial, axis, pivot} for strokes that omit one",
            "collision": "optional default for strokes that omit collision: true (default) keeps moved points outside the scalp, false turns it off",
            "sheet": "optional contact-sheet pictures (or {pictures, picture}) from groomPreview for picture-aimed paths",
            "preview": "optional picture options after the strokes: fields of groomPreview minus name, plus before (true) and beforePng to also capture the matching before image",
            "previewOnly": "apply, report and draw previews without saving or modifying the groom",
        ]),
        "groomPreview": Operation("Render a hair groom on its surface from named views or a custom camera so you can inspect it and aim subsequent groomStrokes with preview, view or sheet.", required: ["name"], [
            "name": "groom asset key",
        ].merging(groomPreviewFields) { a, _ in a }),
    ]

    static func groomParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard groomCommands[operation] != nil else { return nil }
        func choices(_ values: [String]) -> [String: JSON] {
            ["type": .string("string"), "enum": .array(values.map(JSON.string))]
        }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func vec3() -> [String: JSON] {
            ["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(3), "maxItems": .integer(3)]
        }
        var shape: [String: JSON]
        switch name {
        case "strokes": shape = ["type": .string("array"), "items": .object(["type": .string("object")]), "minItems": .integer(1), "maxItems": .integer(256)]
        case "groups": shape = ["type": .string("array"), "items": .object(["type": .string("integer")])]
        case "symmetry", "region", "preview": shape = ["type": .string("object")]
        case "sheet": shape = ["type": .array([.string("array"), .string("object")])]
        case "mask", "invertMask", "overwrite", "previewOnly", "wireframe", "flat", "grid", "collision": shape = ["type": .string("boolean")]
        case "count": shape = number(1, 4096, integer: true)
        case "points": shape = number(2, 96, integer: true)
        case "part", "seed": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "width" where operation == "groomPreview", "height": shape = number(64, 4096, integer: true)
        case "width": shape = number(0.00001, 100)
        case "length": shape = number(0.00001, 10000)
        case "lengthVariation": shape = number(0, 0.9)
        case "density": shape = number(0.000001, 1e12)
        case "taper", "pinned", "response", "directionBlend", "alphaCutoff": shape = number(0, 1)
        case "gravity": shape = number(0, 4)
        case "facingMin": shape = number(-1, 1)
        case "zoom": shape = number(0.25, 50)
        case "yaw": shape = number(-6.283186, 6.283186)
        case "pitch": shape = number(-1.55, 1.55)
        case "cavity": shape = number(0, 2)
        case "exposure": shape = ["type": .string("number")]
        case "direction", "facing", "origin", "target": shape = vec3()
        case "hairColor": shape = [:]
        case "densityChannel": shape = choices(["r", "g", "b", "a", "luma"])
        case "shading": shape = choices(ModelingShading.allCases.map(\.rawValue))
        case "matcap": shape = choices(Matcap.allCases.map(\.rawValue))
        case "backend": shape = choices(["software", "metal"])
        case "views":
            shape = ["type": .string("array"), "items": .object(choices(InspectionSide.allCases.map(\.rawValue))),
                     "minItems": .integer(1), "maxItems": .integer(InspectionSide.allCases.count), "uniqueItems": .bool(true)]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

/// Session-scoped memory of each groom's most recent preview pictures and surface key.
final class GroomDesk {
    var pictures: [String: [PreviewPicture]] = [:]
    var surfaces: [String: String] = [:]
}

struct GroomPreviewReport: Encodable {
    let width, height: Int
    let pictures: [PreviewPicture]
    var png: String?
}

private struct GrowGroomReport: Encodable {
    let name: String
    let path: String
    let surface: String
    let guides: Int
    let points: Int
    let low, high: V3
    var previewOnly: Bool?
    var preview: GroomPreviewReport?
}

private struct GroomStrokeEntryReport: Encodable {
    let index: Int
    let tool: String
    let radius: Float
    var runs: Int?
    let samples: Int
    let moved: Int
    let added: Int
    let removed: Int
}

private struct GroomStrokesReport: Encodable {
    let name: String
    let path: String
    let surface: String
    let beforeGuides: Int
    let guides: Int
    let points: Int
    let moved: Int
    let added: Int
    let removed: Int
    let strokes: [GroomStrokeEntryReport]
    var previewOnly: Bool?
    var beforePreview: GroomPreviewReport?
    var preview: GroomPreviewReport?
}

/// Adapts a `GroomSurface` to `BrushSurface` for groom strokes:
/// - Picture rays hit the surface front face, falling back to the camera plane
///   through `planePoint` when aiming at hair past the silhouette (except `add`).
/// - Object-space 3D points are kept in place so strokes at hair tips do not snap
///   back onto the scalp, while taking their normal from the nearest surface hit.
private struct GroomBrushSurface: BrushSurface {
    let surface: GroomSurface
    let tool: GroomTool
    let planePoint: V3

    func brushPoint(from origin: V3, direction: V3) -> (position: V3, normal: V3)? {
        if let hit = surface.tree.raycast(from: origin, direction: direction, frontOnly: true) {
            return (hit.position, surface.normal(at: hit))
        }
        guard tool != .add else { return nil }
        let dir = normalized(direction)
        let denom = dot(dir, dir)
        guard denom > 0 else { return nil }
        let t = dot(planePoint - origin, dir)
        guard t > 0 else { return nil }
        return (origin + dir * t, -dir)
    }

    func brushPoint(near p: V3) -> (position: V3, normal: V3)? {
        let normal = surface.tree.closest(to: p).map { surface.normal(at: $0) } ?? V3(0, 1, 0)
        return (p, normal)
    }
}

extension AgentSession {
    func groomCommand(_ op: String, _ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        do {
            switch op {
            case "growGroom": return try growGroom(a, renderer: renderer)
            case "groomStrokes": return try groomStrokes(a, renderer: renderer)
            default: return try groomPreview(a, renderer: renderer)
            }
        } catch let error as ModelingError {
            throw Fault(error.description)
        }
    }

    // MARK: Surface & groom lookup

    private func groomNamed(_ name: String) throws -> (groom: HairGroom, path: String) {
        guard let groom = game.groom(name) else {
            throw Fault("No groom named \(name); make one with growGroom or writeGroom", code: "notFound")
        }
        let path = game.meridianAssets[name]?.path ?? ("@models/" + name + ".groom.json")
        return (groom, path)
    }

    private func resolveGroomSurfaceKey(_ explicit: String?, for name: String, groom: HairGroom) throws -> String {
        if let explicit { return explicit }
        if let stored = groom.surface { return stored }
        if let remembered = groomDesk.surfaces[name] { return remembered }
        throw Fault("Specify surface (the mesh, shape, sculpt or model asset that \(name) sits on)")
    }

    private func buildGroomSurface(_ key: String, part: Int?) throws -> (surface: GroomSurface, meshes: [Mesh]) {
        if let sculpt = game.sculpt(key) {
            guard part == nil || part == 0 else { throw Fault("part is only valid for model assets") }
            return (GroomSurface(sculpt), [sculpt.mesh()])
        }
        if let model = game.model(key) {
            if let part {
                guard model.parts.indices.contains(part) else {
                    throw Fault("part must be in 0..<\(model.parts.count)")
                }
                let mesh = model.parts[part].mesh
                return (GroomSurface(mesh), [mesh])
            }
            let meshes = model.parts.map(\.mesh)
            return (GroomSurface(meshes), meshes)
        }
        if let shape = game.shapes[key] {
            guard shape.kind != "hair" else { throw Fault("Shape \(key) is hair and cannot be used as a groom surface") }
            guard part == nil || part == 0 else { throw Fault("part is only valid for model assets") }
            let poly = try game.shapePolygons(key)
            let mesh = try game.mesh(key) ?? poly.mesh()
            return (GroomSurface(poly), [mesh])
        }
        if let mesh = game.mesh(key) {
            guard game.groom(key) == nil else { throw Fault("\(key) is a groom; pass the scalp or body mesh as surface") }
            guard part == nil || part == 0 else { throw Fault("part is only valid for model assets") }
            return (GroomSurface(mesh), [mesh])
        }
        throw Fault("No mesh, shape, sculpt or model named \(key)", code: "notFound")
    }

    private func parseSeed(_ value: JSON?) throws -> UInt64 {
        switch value {
        case nil: return 1
        case .unsigned(let u): return u
        case .integer(let i) where i >= 0: return UInt64(i)
        default: throw Fault("seed must be a nonnegative integer")
        }
    }

    private func parseGroomColor(_ value: JSON) throws -> V3 {
        if case .string(let text) = value {
            let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
            guard digits.count == 6, let packed = UInt32(digits, radix: 16) else {
                throw Fault("hairColor must be \"#rrggbb\" or [r,g,b] in 0...1")
            }
            func toLinear(_ byte: UInt32) -> Float {
                let s = Float(byte) / 255
                return s <= 0.04045 ? s / 12.92 : powf((s + 0.055) / 1.055, 2.4)
            }
            return V3(toLinear((packed >> 16) & 255), toLinear((packed >> 8) & 255), toLinear(packed & 255))
        }
        let color: V3 = try value.vector("hairColor")
        guard color.min() >= 0, color.max() <= 1 else {
            throw Fault("hairColor must be \"#rrggbb\" or [r,g,b] in 0...1")
        }
        return color
    }

    private func groomBounds(_ groom: HairGroom, surface: GroomSurface?) -> (low: V3, high: V3) {
        var lo = V3(repeating: .infinity), hi = V3(repeating: -.infinity)
        if let sb = surface?.bounds {
            lo = pointwiseMin(lo, sb.low)
            hi = pointwiseMax(hi, sb.high)
        }
        if let gb = groom.bounds {
            lo = pointwiseMin(lo, gb.low)
            hi = pointwiseMax(hi, gb.high)
        }
        return (lo, hi)
    }

    private func groomNamedPicture(_ pictureName: String, for name: String, groom: HairGroom,
                                   surface: GroomSurface) throws -> (view: InspectionView, picture: PreviewPicture?) {
        if let picture = groomDesk.pictures[name]?.first(where: { $0.name == pictureName }) {
            return (picture.view, picture)
        }
        guard let side = InspectionSide(rawValue: pictureName) else {
            let known = (groomDesk.pictures[name]?.map(\.name) ?? []) + InspectionSide.allCases.map(\.rawValue)
            throw Fault("No picture named \(pictureName). Use one of \(Set(known).sorted().joined(separator: ", ")), or pass view")
        }
        let (lo, hi) = groomBounds(groom, surface: surface)
        var view = InspectionView(framing: lo, hi, yaw: side.angles.yaw, pitch: side.angles.pitch, width: 640, height: 640)
        view.size = max(view.size, length(hi - lo))
        try view.validate()
        return (view, nil)
    }

    // MARK: growGroom

    private func growGroom(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name")
        try checkKey(name, kind: "groom")
        let path = try expanded(a.string("path", default: "@models/" + name + ".groom.json"))
        guard path.lowercased().hasSuffix(".groom.json") else { throw Fault("Use a .groom.json file") }
        let surfaceKey = try a.string("surface")
        let part: Int? = a.fields["part"] == nil ? nil : try a.integer("part", default: 0)
        let (surface, _) = try buildGroomSurface(surfaceKey, part: part)

        let count: Int? = a.fields["count"] == nil ? nil : try a.integer("count", default: 256)
        let density: Float? = a.fields["density"] == nil ? nil : try a.float("density", default: 0)
        let length = try a.float("length", default: 0)
        var options = GroomGrowth(
            count: count,
            density: density,
            length: length,
            lengthVariation: try a.float("lengthVariation", default: 0),
            points: try a.integer("points", default: 8),
            width: try a.float("width", default: 0.01),
            taper: a.fields["taper"] == nil ? nil : try a.float("taper", default: 0.72),
            pinned: a.fields["pinned"] == nil ? nil : try a.float("pinned", default: 0),
            response: a.fields["response"] == nil ? nil : try a.float("response", default: 0.45),
            direction: try a.fields["direction"].map { try $0.vector("direction") },
            directionBlend: try a.float("directionBlend", default: 0.5),
            gravity: try a.float("gravity", default: 0),
            selection: try a.optionalString("selection"),
            useMask: try a.bool("mask", default: false),
            invertMask: try a.bool("invertMask", default: false),
            densityChannel: try a.string("densityChannel", default: "r"),
            facing: try a.fields["facing"].map { try $0.vector("facing") },
            facingMin: try a.float("facingMin", default: 0),
            origin: try a.fields["origin"].map { try $0.vector("origin") },
            surfaceName: surfaceKey,
            seed: try parseSeed(a.fields["seed"])
        )
        if let rawGroups = a.fields["groups"] {
            guard case .array(let list) = rawGroups else { throw Fault("groups must be an array of integers") }
            options.groups = try list.enumerated().map { i, item in
                guard case .integer(let v) = item else { throw Fault("groups[\(i)] must be an integer") }
                return Int32(clamping: v)
            }
        }
        if let densityKey = try a.optionalString("densityMap") {
            guard let tex = game.texture(densityKey) else { throw Fault("No texture named \(densityKey) for densityMap", code: "notFound") }
            options.densityMap = tex
        }
        if let dirKey = try a.optionalString("directionMap") {
            guard let tex = game.texture(dirKey) else { throw Fault("No texture named \(dirKey) for directionMap", code: "notFound") }
            options.directionMap = tex
        }
        if let rawRegion = a.fields["region"] {
            guard case .object(var rf) = rawRegion else { throw Fault("region must be an object") }
            if let center = rf.removeValue(forKey: "center"), let rad = rf.removeValue(forKey: "radius") {
                options.regionCenter = try center.vector("region.center")
                guard let r = rad.number else { throw Fault("region.radius must be a number") }
                options.regionRadius = Float(r)
            } else if let lo = rf.removeValue(forKey: "lower"), let hi = rf.removeValue(forKey: "upper") {
                options.regionLower = try lo.vector("region.lower")
                options.regionUpper = try hi.vector("region.upper")
            } else {
                throw Fault("region takes either {center, radius} or {lower, upper}")
            }
            guard rf.isEmpty else { throw Fault("region takes no extra fields: \(rf.keys.sorted().joined(separator: ", "))") }
        }
        if let rawSym = a.fields["symmetry"] {
            options.symmetry = try decodeSculpt(BrushSymmetry.self, rawSym, at: "symmetry")
        }

        let groom = try HairGroom.grow(options, on: surface)
        _ = try groom.build()
        let bytes = try groom.encoded()
        let (lo, hi) = groom.bounds ?? (.zero, .zero)
        let totalPoints = groom.guides.reduce(0) { $0 + $1.points.count }
        let previewOnly = try a.bool("previewOnly", default: false)

        var previewReport: GroomPreviewReport?
        if let previewValue = a.fields["preview"] {
            let rendered = try renderGroomPreview(previewValue, name: name, groom: groom, before: nil,
                                                  defaultSurface: surfaceKey, defaultPart: part,
                                                  recordPictures: !previewOnly, renderer: renderer)
            previewReport = rendered.after
        }

        if !previewOnly {
            try writeOutputs([path: bytes], overwrite: a.bool("overwrite", default: false))
            let asset = SceneAsset(kind: "groom", path: path)
            try game.register(asset, as: name, assetRoot: root)
            groomDesk.surfaces[name] = surfaceKey
        }

        let report = GrowGroomReport(
            name: name, path: path, surface: surfaceKey, guides: groom.guides.count,
            points: totalPoints, low: lo, high: hi,
            previewOnly: previewOnly ? true : nil, preview: previewReport
        )
        return previewOnly ? report : changed(report)
    }

    // MARK: groomStrokes

    private func decodeGroomStrokePieces(
        _ value: JSON, at place: String, name: String, groom: HairGroom, surface: GroomSurface,
        sharedSymmetry: JSON?, sharedCollision: Bool?, sharedSheet: JSON?
    ) throws -> (pieces: [GroomStroke], tool: GroomTool, radius: Float) {
        guard case .object(var fields) = value else { throw Fault("\(place) must be an object") }
        if fields["collision"] == nil, let sharedCollision {
            fields["collision"] = .bool(sharedCollision)
        }
        let pathValue = fields.removeValue(forKey: "path")
        guard case .object(var brushFields) = fields["brush"] ?? .object([:]) else {
            throw Fault("\(place).brush must be an object")
        }
        if brushFields["symmetry"] == nil, let sharedSymmetry {
            brushFields["symmetry"] = sharedSymmetry
        }
        let pictureRadius = brushFields.removeValue(forKey: "pictureRadius")
        var resolvedPath: BrushPath?
        var resolvedView: InspectionView?
        if let pathValue {
            guard brushFields["samples"] == nil else {
                throw Fault("\(place): give path or brush.samples, not both")
            }
            guard case .object(var pf) = pathValue else { throw Fault("\(place).path must be an object") }
            let hasPicture = pf["uv"] != nil || pf["imagePixels"] != nil || pf["pixels"] != nil
            let rawView = pf.removeValue(forKey: "view")
            let rawPreview = pf.removeValue(forKey: "preview")
            let rawSheet = pf.removeValue(forKey: "sheet")
            let rawPicture = pf.removeValue(forKey: "picture")
            if hasPicture {
                guard pf["points"] == nil else {
                    throw Fault("\(place).path: pass exactly one of: \(BrushPath.acceptedForms)")
                }
                let uv = try decodeVector2Array(pf.removeValue(forKey: "uv"), at: place + ".path.uv")
                let imagePixels = try decodeVector2Array(pf.removeValue(forKey: "imagePixels"), at: place + ".path.imagePixels")
                let pixels = try decodeVector2Array(pf.removeValue(forKey: "pixels"), at: place + ".path.pixels")
                let chosenSheet = rawSheet ?? (rawView == nil && rawPreview == nil ? sharedSheet : nil)
                let resolved = try resolvePictureCoordinates(
                    uv: uv, imagePixels: imagePixels, pixels: pixels,
                    sheet: chosenSheet, picture: rawPicture, view: rawView, preview: rawPreview,
                    defaultSheet: groomDesk.pictures[name],
                    namedPicture: { try self.groomNamedPicture($0, for: name, groom: groom, surface: surface) },
                    at: place + ".path"
                )
                pf["uv"] = .array(resolved.uvs.map { .array([.real(Double($0.x)), .real(Double($0.y))]) })
                resolvedView = resolved.view
            } else if rawView != nil || rawPreview != nil || rawSheet != nil || rawPicture != nil {
                throw Fault("\(place).path: view, preview, sheet and picture go with uv, imagePixels or pixels")
            }
            var path = try decodeSculpt(BrushPath.self, .object(pf), at: place + ".path")
            path.view = resolvedView
            try path.validate()
            resolvedPath = path
        } else if brushFields["samples"] == nil {
            throw Fault("\(place): give path or brush.samples")
        }

        let (lo, hi) = groomBounds(groom, surface: surface)
        let center = (lo + hi) * 0.5
        var computedRadius: Float?
        if let pictureRadius {
            guard brushFields["radius"] == nil else {
                throw Fault("\(place).brush: give radius or pictureRadius, not both")
            }
            guard let share = pictureRadius.number, (0.001...1).contains(share) else {
                throw Fault("\(place).brush: pictureRadius must be 0.001...1 of the picture's height")
            }
            guard let path = resolvedPath, let uvs = path.resolvedUVs(), let view = path.view else {
                throw Fault("\(place).brush: pictureRadius requires a picture path (uv, imagePixels or pixels)")
            }
            let camera = view.camera
            let hitDepth = uvs.lazy.compactMap { uv -> Float? in
                let ray = view.ray(through: uv)
                return surface.tree.raycast(from: ray.origin, direction: ray.direction, frontOnly: true)
                    .map { dot($0.position - ray.origin, camera.forward) }
            }.first ?? max(1e-4, dot(center - view.eye, camera.forward))
            computedRadius = Float(share) * 2 * tanf(camera.fovY * 0.5) * hitDepth
            brushFields["radius"] = .real(1)
        }
        guard brushFields["radius"] != nil else {
            throw Fault("\(place).brush: give radius in meters, or pictureRadius with a picture path")
        }
        fields["brush"] = .object(brushFields)
        var base = try decodeSculpt(GroomStroke.self, .object(fields), at: place)
        if let computedRadius { base.brush.radius = computedRadius }
        if base.tool == .cut, base.view == nil { base.view = resolvedView }
        try base.validate()

        let pieces: [GroomStroke]
        if let path = resolvedPath {
            let adapter = GroomBrushSurface(surface: surface, tool: base.tool, planePoint: center)
            let runs = try path.samples(on: adapter, step: base.brush.radius * 0.25)
            pieces = runs.map { run in
                var piece = base
                piece.brush.samples = run
                return piece
            }
        } else {
            pieces = [base]
        }
        return (pieces, base.tool, base.brush.radius)
    }

    private func groomStrokes(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name")
        let (start, path) = try groomNamed(name)
        let surfaceKey = try resolveGroomSurfaceKey(try a.optionalString("surface"), for: name, groom: start)
        let part: Int? = a.fields["part"] == nil ? nil : try a.integer("part", default: 0)
        let (surface, _) = try buildGroomSurface(surfaceKey, part: part)
        let requests = try a.array("strokes")
        guard (1...256).contains(requests.count) else {
            throw Fault("strokes takes 1...256 strokes per call")
        }
        if let sym = a.fields["symmetry"] {
            guard case .object = sym else { throw Fault("symmetry must be an object such as {mirror: [\"x\"]}") }
        }
        let sharedCollision: Bool? = a.fields["collision"] == nil ? nil : try a.bool("collision", default: true)
        var current = start
        var entries: [GroomStrokeEntryReport] = []
        var totalMoved = 0, totalAdded = 0, totalRemoved = 0
        for (i, request) in requests.enumerated() {
            let place = "strokes[\(i)]"
            let (pieces, tool, radius) = try decodeGroomStrokePieces(
                request, at: place, name: name, groom: current, surface: surface,
                sharedSymmetry: a.fields["symmetry"], sharedCollision: sharedCollision, sharedSheet: a.fields["sheet"]
            )
            var strokeMoved = 0, strokeAdded = 0, strokeRemoved = 0, sampleCount = 0
            for piece in pieces {
                let res = try current.applying(piece, on: surface)
                current = res.groom
                strokeMoved += res.moved
                strokeAdded += res.added
                strokeRemoved += res.removed
                sampleCount += piece.brush.samples.count
            }
            totalMoved += strokeMoved
            totalAdded += strokeAdded
            totalRemoved += strokeRemoved
            entries.append(GroomStrokeEntryReport(
                index: i, tool: tool.rawValue, radius: radius,
                runs: pieces.count > 1 ? pieces.count : nil,
                samples: sampleCount, moved: strokeMoved, added: strokeAdded, removed: strokeRemoved
            ))
        }
        if current.surface == nil, totalMoved > 0 || totalAdded > 0 || totalRemoved > 0 { current.surface = surfaceKey }
        _ = try current.build()
        let bytes = try current.encoded()
        let previewOnly = try a.bool("previewOnly", default: false)

        var beforeReport: GroomPreviewReport?
        var afterReport: GroomPreviewReport?
        if let previewValue = a.fields["preview"] {
            let rendered = try renderGroomPreview(previewValue, name: name, groom: current, before: start,
                                                  defaultSurface: surfaceKey, defaultPart: part,
                                                  recordPictures: !previewOnly, renderer: renderer)
            beforeReport = rendered.before
            afterReport = rendered.after
        }

        if !previewOnly {
            try writeOutputs([path: bytes], overwrite: true)
            try game.setGroom(current, named: name)
            groomDesk.surfaces[name] = surfaceKey
        }

        let report = GroomStrokesReport(
            name: name, path: path, surface: surfaceKey,
            beforeGuides: start.guides.count, guides: current.guides.count,
            points: current.guides.reduce(0) { $0 + $1.points.count },
            moved: totalMoved, added: totalAdded, removed: totalRemoved,
            strokes: entries, previewOnly: previewOnly ? true : nil,
            beforePreview: beforeReport, preview: afterReport
        )
        return previewOnly ? report : changed(report)
    }

    // MARK: groomPreview

    private func groomPreview(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name")
        let (groom, _) = try groomNamed(name)
        var fields = a.fields
        fields.removeValue(forKey: "op")
        fields.removeValue(forKey: "name")
        let rendered = try renderGroomPreview(.object(fields), name: name, groom: groom, before: nil,
                                              defaultSurface: groom.surface ?? groomDesk.surfaces[name],
                                              defaultPart: nil, recordPictures: true, renderer: renderer)
        return rendered.after
    }

    private func surfacePreviewParts(_ key: String, part: Int?, materialSet: String?) throws -> [Model.Part] {
        var parts: [Model.Part]
        if let model = game.model(key) {
            if let part {
                guard model.parts.indices.contains(part) else { throw Fault("part must be in 0..<\(model.parts.count)") }
                parts = [model.parts[part]]
            } else {
                parts = model.parts
            }
        } else if let carried = game.sculptBackedParts(key) {
            parts = carried
        } else if let mesh = game.mesh(key) {
            parts = [Model.Part(mesh: mesh, material: Material(color: V3(repeating: 0.42), roughness: 0.72))]
        } else {
            throw Fault("No mesh, shape, sculpt or model named \(key)", code: "notFound")
        }
        if let set = materialSet {
            guard let base = game.texture(set + "/color"), let normal = game.texture(set + "/normal"),
                  let orm = game.texture(set + "/orm") else {
                throw Fault("No material set named \(set): it needs \(set)/color, \(set)/normal and \(set)/orm", code: "notFound")
            }
            let glow = game.texture(set + "/emission")
            let mat = Material(metallic: 1, roughness: 1, emission: glow == nil ? .zero : V3(repeating: 1),
                               albedo: base, normalMap: normal, orm: orm, emissionMap: glow)
            parts = parts.map { Model.Part(mesh: $0.mesh, material: mat, materialName: $0.materialName) }
        }
        return parts
    }

    private func renderGroomPreview(
        _ value: JSON, name: String, groom: HairGroom, before: HairGroom?,
        defaultSurface: String?, defaultPart: Int?, recordPictures: Bool, renderer: AgentRenderer
    ) throws -> (after: GroomPreviewReport, before: GroomPreviewReport?) {
        try Catalog.groomPreviewOptions.decode(value, at: "preview") { p in
            let width = try p.integer("width", default: 768)
            let height = try p.integer("height", default: width)
            guard (64...4096).contains(width), (64...4096).contains(height) else {
                throw Fault("width and height must be 64...4096 pixels")
            }
            let exposure = try p.float("exposure", default: 0)
            let settings = try RenderSettings(width: width, height: height, exposure: exposure)
            let look = try p.modelingView()
            let sides = try p.sides()
            let grid = try p.bool("grid", default: false)
            let backend = try p.string("backend", default: "software")
            guard backend == "software" || backend == "metal" else {
                throw Fault("Unknown backend \(backend). Use one of: software, metal")
            }
            let beforePng = try p.optionalString("beforePng")
            let wantBefore = try p.bool("before", default: false) || beforePng != nil
            if wantBefore && before == nil {
                throw Fault("before and beforePng are only available on groomStrokes")
            }
            let surfaceKey = try p.optionalString("surface") ?? defaultSurface
            let part: Int? = p.fields["part"] == nil ? defaultPart : try p.integer("part", default: 0)
            let materialSet = try p.optionalString("material")
            let surfaceParts = try surfaceKey.map { try surfacePreviewParts($0, part: part, materialSet: materialSet) } ?? []

            let hairTex: Texture2D? = try p.optionalString("hairTexture").map { key in
                guard let tex = game.texture(key) else { throw Fault("No texture named \(key) for hairTexture", code: "notFound") }
                return tex
            }
            let cutoff = try p.float("alphaCutoff", default: 0.34)
            guard (0...1).contains(cutoff) else { throw Fault("alphaCutoff must be 0...1") }
            let hairColor: V3
            if let rawColor = p.fields["hairColor"] {
                hairColor = try parseGroomColor(rawColor)
            } else {
                hairColor = hairTex == nil ? V3(0.09, 0.042, 0.018) : V3(repeating: 1)
            }
            let hairMat = Material(color: hairColor, roughness: 0.45, albedo: hairTex,
                                   kind: .hair, alphaCutoff: hairTex == nil ? 0 : cutoff)

            let afterMesh = try groom.build()
            let beforeMesh = wantBefore ? try before!.build() : nil

            var lo = V3(repeating: .infinity), hi = V3(repeating: -.infinity)
            for partItem in surfaceParts where partItem.mesh.vertexCount > 0 {
                let b = partItem.mesh.bounds
                lo = pointwiseMin(lo, b.low); hi = pointwiseMax(hi, b.high)
            }
            for mesh in [afterMesh, beforeMesh].compactMap({ $0 }) where mesh.vertexCount > 0 {
                let b = mesh.bounds
                lo = pointwiseMin(lo, b.low); hi = pointwiseMax(hi, b.high)
            }
            guard lo.x <= hi.x, (hi - lo).max() > 0 else {
                throw Fault("The groom has no visible extent")
            }

            let yaw = try p.float("yaw", default: 0.26)
            let pitch = try p.float("pitch", default: -0.065)
            guard abs(yaw) <= 2 * .pi, abs(pitch) <= 1.55 else {
                throw Fault("yaw must be within ±6.28 and pitch within ±1.55 radians")
            }
            var view = InspectionView(framing: lo, hi, yaw: yaw, pitch: pitch,
                                      zoom: try p.float("zoom", default: 1), width: width, height: height)
            view.target = try p.vector("target", default: view.target)
            try view.validate()

            let backdrop = V3(0.034, 0.043, 0.06)
            let cells = try sides.map { try PreviewSheet.cells($0.count, width: width, height: height) }
                ?? [PreviewSheet.Cell(x: 0, y: 0, width: width, height: height)]
            let sheetSize = max(view.size, length(hi - lo))

            func renderMesh(_ hairMesh: Mesh) throws -> (frame: HDRFrame, pictures: [PreviewPicture]) {
                let parts = surfaceParts + [Model.Part(mesh: hairMesh, material: hairMat)]
                if let sides {
                    var tiles: [HDRFrame] = [], pictures: [PreviewPicture] = []
                    for (side, cell) in zip(sides, cells) {
                        var turned = view
                        turned.size = sheetSize
                        (turned.yaw, turned.pitch) = side.angles
                        (turned.width, turned.height) = (cell.width, cell.height)
                        try turned.validate()
                        let tile = try RenderSettings(width: cell.width, height: cell.height, exposure: exposure)
                        let stage = Self.previewStage(parts, view: turned, look: look, backdrop: backdrop)
                        tiles.append(try renderer.render(stage, settings: tile, backend: backend, samples: nil, bounces: 0, denoise: false).0)
                        pictures.append(PreviewPicture(name: side.rawValue, view: turned, rect: cell.rect))
                    }
                    let sheet = PreviewSheet.assemble(tiles, in: cells, width: width, height: height, backdrop: backdrop * 0.35)
                    let marked = PreviewSheet.marked(sheet, cells: cells, labels: sides.map(\.label), grid: grid, exposure: exposure)
                    return (marked, pictures)
                } else {
                    let stage = Self.previewStage(parts, view: view, look: look, backdrop: backdrop)
                    var drawn = try renderer.render(stage, settings: settings, backend: backend, samples: nil, bounces: 0, denoise: false).0
                    if grid {
                        drawn = PreviewSheet.marked(drawn, cells: cells, labels: [nil], grid: true, exposure: exposure)
                    }
                    return (drawn, [PreviewPicture(name: "view", view: view, rect: cells[0].rect)])
                }
            }

            let afterRendered = try renderMesh(afterMesh)
            var afterReport = GroomPreviewReport(width: width, height: height, pictures: afterRendered.pictures)
            if let output = try p.optionalString("png") {
                try afterRendered.frame.png(settings: settings, compress: true).write(to: file(output, suffix: ".png"), options: .atomic)
                afterReport.png = output
            }

            var beforeReport: GroomPreviewReport?
            var beforeFrame: HDRFrame?
            if let beforeMesh {
                let rendered = try renderMesh(beforeMesh)
                beforeFrame = rendered.frame
                var report = GroomPreviewReport(width: width, height: height, pictures: rendered.pictures)
                if let beforePng {
                    try rendered.frame.png(settings: settings, compress: true).write(to: file(beforePng, suffix: ".png"), options: .atomic)
                    report.png = beforePng
                }
                beforeReport = report
            }

            if let beforeFrame, width * 2 + 4 <= 4096 {
                let gap = 4
                let pairW = width * 2 + gap
                let pairCells = [
                    PreviewSheet.Cell(x: 0, y: 0, width: width, height: height),
                    PreviewSheet.Cell(x: width + gap, y: 0, width: width, height: height),
                ]
                let combined = PreviewSheet.assemble([beforeFrame, afterRendered.frame], in: pairCells,
                                                     width: pairW, height: height, backdrop: backdrop * 0.35)
                let labeled = PreviewSheet.marked(combined, cells: pairCells, labels: ["before", "after"],
                                                  grid: false, exposure: exposure)
                let pairSettings = try RenderSettings(width: pairW, height: height, exposure: exposure)
                try onRender?(labeled, pairSettings, nil)
            } else {
                try onRender?(afterRendered.frame, settings, nil)
            }

            if recordPictures {
                groomDesk.pictures[name] = afterRendered.pictures
            }
            return (afterReport, beforeReport)
        }
    }
}
