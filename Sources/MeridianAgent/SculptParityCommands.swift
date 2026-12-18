import Foundation
import Meridian

extension Catalog {
    /// Additional sculpt operations added for parity with Studio.
    static let sculptParityCommands: [String: Operation] = [
        "sculptSymmetrize": Operation(
            "Copy one half of a sculpt onto the other across a plane through pivot, mirroring positions and the mask.",
            required: ["name"], [
                "name": "sculpt",
                "axis": "mirror plane normal: x (default), y or z",
                "keep": "half kept and copied to the other: positive (default) or negative",
                "pivot": "point the mirror plane passes through, default [0, 0, 0]",
                "preview": sculptPreviewDescription,
                "previewOnly": "do everything, report it and draw the preview, but leave the sculpt as it was",
            ]
        ),
    ]

    static let sculptPreviewDescription = "a picture of the result, returned inline: {views, yaw, pitch, target, zoom, width, height, shading, matcap, cavity, wireframe, flat, grid, difference, show, landmarks, exposure, hiddenGroups, png}"

    /// JSON schema entries for parameters added by sculpt parity.
    static func sculptParityParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        var shape: [String: JSON]
        switch (operation, name) {
        case ("sculptSymmetrize", "axis"):
            shape = ["type": .string("string"), "enum": .array(["x", "y", "z"].map(JSON.string))]
        case ("sculptSymmetrize", "keep"):
            shape = ["type": .string("string"), "enum": .array(SculptSymmetrize.Side.allCases.map { .string($0.rawValue) })]
        case ("sculptGroups", "hide"), ("sculptGroups", "show"):
            shape = ["type": .string("array"), "items": .object(["type": .string("integer"), "minimum": .integer(0)])]
        case ("sculptGroups", "isolate"):
            shape = ["type": .string("integer"), "minimum": .integer(0)]
        case ("sculptGroups", "showAll"):
            shape = ["type": .string("boolean")]
        case ("sculptExtract", "thickness"):
            shape = ["type": .string("number"), "minimum": .real(-1e6), "maximum": .real(1e6)]
        case ("sculptForm", "position"):
            shape = ["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(3), "maxItems": .integer(3)]
        case ("sculptForm", "yaw"), ("sculptForm", "pitch"), ("sculptForm", "roll"):
            shape = ["type": .string("number"), "minimum": .real(-1000), "maximum": .real(1000)]
        case ("sculptForm", "scale"):
            shape = [:]
        default:
            return nil
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

extension AgentSession {
    /// Mirror one half of a sculpt onto the other using `SculptSymmetrize`.
    func sculptSymmetrize(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), start = try sculptNamed(name), notes = game.sculptNotes(name)
        var fields: [String: JSON] = [:]
        if let axis = a.fields["axis"] { fields["axis"] = axis }
        if let keep = a.fields["keep"] { fields["keep"] = keep }
        if let pivotValue = a.fields["pivot"] {
            let p = try sculptPoint(pivotValue, on: start, name: name, notes: notes, at: "pivot")
            fields["pivot"] = .array([p.x, p.y, p.z].map { .real(Double($0)) })
        }
        let edit = try decodeSculpt(SculptSymmetrize.self, .object(fields), at: "sculptSymmetrize")
        var sculpt = start
        try sculpt.apply(edit)
        return try settleSculpt(name, from: start, to: sculpt, label: "sculptSymmetrize", a, renderer: renderer)
    }

    /// Build the meshes for `sculptForm`: either from `form` (a signed distance node) or `source` (an asset with optional pose).
    func sculptFormMeshes(_ a: Arguments, detail: Float) throws -> [Mesh] {
        let hasForm = a.fields["form"] != nil, hasSource = a.fields["source"] != nil
        guard hasForm != hasSource else {
            throw Fault("Give form (a signed distance node) or source (an existing shape, sculpt, model or mesh), one of them")
        }
        let formOnly = ["detail", "resolution", "triangleBudget", "lower", "upper", "seed", "minimumShell", "tidy", "thin"]
        let sourceOnly = ["part", "position", "yaw", "pitch", "roll", "scale"]
        if hasForm {
            if let stray = sourceOnly.first(where: { a.fields[$0] != nil }) {
                throw Fault("\(stray) places a source asset; put position, yaw, pitch, roll and scale inside form instead")
            }
            var recipeFields = a.fields
            if ["detail", "resolution", "triangleBudget"].allSatisfy({ a.fields[$0] == nil }) {
                recipeFields["detail"] = .real(Double(detail))
            }
            let built = try formRecipe(Arguments(fields: recipeFields)).build(texture: { [game] in game.texture($0) })
            return built.parts.map(\.mesh)
        }
        if let stray = formOnly.first(where: { a.fields[$0] != nil }) {
            throw Fault("\(stray) describes a form node; this call combines a source asset")
        }
        let sourceName = try a.string("source")
        let meshes: [Mesh]
        if let sculpt = game.sculpt(sourceName) {
            guard a.fields["part"] == nil else { throw Fault("part is only valid for model assets") }
            meshes = [sculpt.mesh()]
        } else if game.shapes[sourceName] != nil {
            guard a.fields["part"] == nil else { throw Fault("part is only valid for model assets") }
            meshes = [try game.shapePolygons(sourceName).mesh()]
        } else {
            meshes = try parts(a, source: "source", part: "part").map(\.part.mesh)
        }
        let position: V3 = try a.fields["position"].map { try $0.vector("position") } ?? .zero
        let yaw = try a.float("yaw", default: 0), pitch = try a.float("pitch", default: 0), roll = try a.float("roll", default: 0)
        let scale: V3
        if let raw = a.fields["scale"] {
            if let one = raw.number { scale = V3(repeating: Float(one)) }
            else { scale = try raw.vector("scale") }
        } else { scale = V3(repeating: 1) }
        return try Sculpt.transformFormMeshes(meshes, position: position, yaw: yaw, pitch: pitch, roll: roll, scale: scale)
    }

    /// Face group edits and session-only visibility (`hide`, `show`, `isolate`, `showAll`).
    func sculptGroupsCommand(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), start = try sculptNamed(name)
        let hasEdit = a.fields["groups"] != nil
        let visibilityKeys = ["hide", "show", "isolate", "showAll"]
        let hasVisibility = visibilityKeys.contains { a.fields[$0] != nil }
        guard hasEdit || hasVisibility else {
            throw Fault("Give groups to edit face groups, or hide, show, isolate or showAll to change which groups are visible")
        }
        var next = start
        if hasEdit {
            guard case .object(let fields)? = a.fields["groups"] else { throw Fault("groups must be an object") }
            try next.apply(decodeSculpt(SculptGroups.self, .object(fields), at: "groups"))
        }
        let previewOnly = try a.bool("previewOnly", default: false)
        let previousHidden = sculptDesk.hidden[name] ?? []
        var hidden = previousHidden
        if hasVisibility {
            func parseGroups(_ key: String) throws -> [Int32] {
                try a.array(key).enumerated().map { i, item in
                    guard case .integer(let v) = item, v >= 0 else {
                        throw Fault("\(key)[\(i)] must be a group number, 0 or more")
                    }
                    return Int32(clamping: v)
                }
            }
            if try a.bool("showAll", default: false) { hidden = [] }
            if a.fields["isolate"] != nil {
                let keep = try a.integer("isolate", default: 0)
                guard keep >= 0 else { throw Fault("isolate must be a group number, 0 or more") }
                let all = Set(next.faceGroups.filter { $0 >= 0 })
                hidden = all.subtracting([Int32(clamping: keep)])
            }
            if a.fields["hide"] != nil { hidden.formUnion(try parseGroups("hide")) }
            if a.fields["show"] != nil { hidden.subtract(try parseGroups("show")) }
        }
        // Apply visibility while drawing the preview so `preview` reflects the new state; restore on previewOnly or error.
        sculptDesk.hidden[name] = hidden.isEmpty ? nil : hidden
        do {
            var report: SculptReport
            if hasEdit {
                report = try settleSculpt(name, from: start, to: next, label: "sculptGroups", a, renderer: renderer)
            } else {
                report = try sculptReport(name, start, since: nil, notes: game.sculptNotes(name), a, renderer: renderer)
                if previewOnly { report.previewOnly = true }
            }
            report.hiddenGroups = hidden.isEmpty ? nil : hidden.sorted()
            if previewOnly { sculptDesk.hidden[name] = previousHidden.isEmpty ? nil : previousHidden }
            return report
        } catch {
            sculptDesk.hidden[name] = previousHidden.isEmpty ? nil : previousHidden
            throw error
        }
    }

    /// Resolve landmark/pixel points and `preview`/`view`/`sheet` on a `SculptMask` request.
    func resolveSculptMask(_ fields: [String: JSON], on sculpt: Sculpt, name: String, notes: SculptNotes,
                           sharedSheet: JSON? = nil, at place: String) throws -> (mask: SculptMask, missed: [SculptMissReport]) {
        var placed = fields
        var missed: [SculptMissReport] = []
        var firstFault: Fault?
        var endpointCount = 0, hitCount = 0
        for key in ["from", "to"] {
            guard let value = placed[key] else { continue }
            endpointCount += 1
            if case .array = value { hitCount += 1; continue }
            let entryPlace = "\(place).\(key)"
            switch try sculptRayHit(value, on: sculpt, name: name, notes: notes, sharedSheet: sharedSheet, at: entryPlace) {
            case .hit(let hit):
                let p = hit.position
                placed[key] = .array([p.x, p.y, p.z].map { .real(Double($0)) })
                hitCount += 1
            case .miss(let reason, let nearest, let distance):
                let fault = sculptMissFault(for: value, at: entryPlace, reason: reason, nearest: nearest, distance: distance)
                if let nearest {
                    placed[key] = .array([nearest.x, nearest.y, nearest.z].map { .real(Double($0)) })
                    missed.append(SculptMissReport(name: key, reason: reason.rawValue, nearest: nearest, distance: distance))
                    if firstFault == nil { firstFault = fault }
                } else {
                    throw fault
                }
            }
        }
        if endpointCount > 0 && hitCount == 0, let firstFault { throw firstFault }
        let kind = placed["kind"]
        if kind == .string("lasso") {
            let accepted = "outline (normalized [u,v]), uv (normalized [u,v]), imagePixels ([x,y] pixels), or pixels ([u,v] with preview/view, or [x,y] with sheet)"
            let rawOutline = placed.removeValue(forKey: "outline")
            let rawUV = placed.removeValue(forKey: "uv")
            let rawImagePixels = placed.removeValue(forKey: "imagePixels")
            let rawPixels = placed.removeValue(forKey: "pixels")
            let rawSheet = placed.removeValue(forKey: "sheet")
            let rawPicture = placed.removeValue(forKey: "picture")
            let kinds = [rawOutline, rawUV, rawImagePixels, rawPixels].compactMap { $0 }.count
            guard kinds == 1 else { throw Fault("\(place): pass exactly one of: \(accepted)") }
            if placed["lens"] != nil {
                guard rawImagePixels == nil, rawPixels == nil, rawSheet == nil, rawPicture == nil else {
                    throw Fault("\(place): imagePixels, pixels and sheet need view or preview, not lens")
                }
                let coords = try decodeVector2Array(rawOutline ?? rawUV, at: place + (rawOutline != nil ? ".outline" : ".uv"))!
                placed["outline"] = .array(coords.map { .array([.real(Double($0.x)), .real(Double($0.y))]) })
                return (try decodeSculpt(SculptMask.self, .object(placed), at: place), missed)
            }
            let rawView = placed.removeValue(forKey: "view")
            let rawPreview = placed.removeValue(forKey: "preview")
            let chosenSheet = rawSheet ?? (rawView == nil && rawPreview == nil ? sharedSheet : nil)
            let normalized = try decodeVector2Array(rawOutline ?? rawUV, at: place + (rawOutline != nil ? ".outline" : ".uv"))
            let imagePixels = try decodeVector2Array(rawImagePixels, at: place + ".imagePixels")
            let pixels = try decodeVector2Array(rawPixels, at: place + ".pixels")
            let resolved = try resolvePictureCoordinates(
                uv: normalized, imagePixels: imagePixels, pixels: pixels,
                sheet: chosenSheet, picture: rawPicture, view: rawView, preview: rawPreview,
                defaultSheet: sculptDesk.pictures[name],
                namedPicture: { try self.sculptNamedPicture($0, for: name, sculpt: sculpt) },
                at: place
            )
            placed["outline"] = .array(resolved.uvs.map { .array([.real(Double($0.x)), .real(Double($0.y))]) })
            var mask = try decodeSculpt(SculptMask.self, .object(placed), at: place)
            mask.view = resolved.view
            return (mask, missed)
        }
        if kind == .string("normal"), placed["preview"] != nil || placed["view"] != nil {
            guard placed["direction"] == nil else {
                throw Fault("\(place): give direction or preview/view for a normal mask, one of them")
            }
            let view = try sculptView(placed, for: name, sculpt: sculpt, at: place)
            (placed["preview"], placed["view"]) = (nil, nil)
            let toward = -view.camera.forward
            placed["direction"] = .array([toward.x, toward.y, toward.z].map { .real(Double($0)) })
        }
        return (try decodeSculpt(SculptMask.self, .object(placed), at: place), missed)
    }

    /// Visible groups for `name` under its session-only hidden set.
    func sculptVisibleGroups(for name: String, on sculpt: Sculpt) -> (groups: [Int32]?, allHidden: Bool) {
        let hidden = sculptDesk.hidden[name] ?? []
        guard let visible = Sculpt.visibleGroups(in: sculpt.faceGroups, hiding: hidden) else { return (nil, false) }
        return (visible, visible.isEmpty)
    }

    /// Shape each sample's pressure by an optional `pressureCurve` exponent (0.25...4), matching Studio.
    func applyPressureCurve(_ pieces: inout [SculptStroke], from value: JSON?, at place: String) throws {
        guard let value else { return }
        let range = BrushSample.pressureCurveRange
        guard let number = value.number, number.isFinite, range.contains(Float(number)) else {
            throw Fault("\(place): pressureCurve must be \(range.lowerBound)...\(range.upperBound)")
        }
        let curve = Float(number)
        guard curve != 1 else { return }
        for i in pieces.indices {
            for j in pieces[i].stroke.samples.indices {
                pieces[i].stroke.samples[j].pressure = BrushSample.curvedPressure(pieces[i].stroke.samples[j].pressure, curve: curve)
            }
        }
    }
}
