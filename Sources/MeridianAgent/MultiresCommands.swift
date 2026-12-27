import Foundation
import Meridian

extension Catalog {
    static let multiresCommands: [String: Operation] = [
        "multiresRecover": Operation("Rebuild a plain topology edit from the finest surface in its multires checkpoint. Reports forward and reverse detail error, misses and attribute coverage. The original checkpoint stays available.", required: ["name", "checkpoint"], [
            "name": "plain sculpt left by a topology edit",
            "checkpoint": "saved multires hierarchy on this sculpt",
            "shape": "use this polygon shape as cage instead of the edited plain surface",
            "levels": "new levels above the cage, 1...8, default 1",
            "maxDistance": "projection reach in metres, default 8% of the source diagonal",
            "normalAngle": "normal gate in degrees, 5...180, default 80",
            "preserveBoundary": "pin the subdivided open border, default true",
            "preserveFeatures": "protect sharp edges and creases, default true",
            "featureAngle": "also crease edges bending by this many degrees or more, 1...180",
            "transferMasks": "sample painted mask weights, default true",
            "transferGroups": "carry face group labels, default true",
            "transferPaint": "recover compatible missing UVs and material part numbers, default true",
            "maxMissFraction": "refuse above this fraction of misses, 0...1, default 0.25. Zero hits always fails",
            "memoryMiB": "working set estimate ceiling, 1...2048 MiB, default 1024",
            "preview": sculptLook, "previewOnly": sculptDry,
            "showMisses": "show missed projections instead of painted weights in a preview with show=mask",
        ]),
        "multiresCreate": Operation("Make a multiresolution sculpt: a base cage plus 0...\(MultiresSculpt.maximumLevel) subdivision levels storing per-vertex tangent-space displacements in Float32. Start from a shape, mesh, model or sculpt, and either subdivide it by levels, reproject a dense source onto it, or unsubdivide a dense subdivided mesh. Stored as a .sculpt file in the scene's sculpt library and drawn like a mesh.", required: ["name"], [
            "name": "key of the new multires sculpt",
            "path": "its file, default @models/<name>.sculpt",
            "shape": "base cage from this shape's polygons, quads kept. One of shape, mesh, model, sculpt",
            "mesh": "or base cage from this mesh asset or primitive (cube, sphere), welded",
            "model": "or base cage from this model, every part unless part is given",
            "part": "zero-based part number or part name of model",
            "sculpt": "or from this sculpt (copies levels when already multires)",
            "levels": "subdivision levels to add above the cage, 0...\(MultiresSculpt.maximumLevel), default 0",
            "unsubdivide": "instead of subdividing, extract 1...\(MultiresSculpt.maximumLevel) coarser levels from a dense subdivided mesh",
            "source": "dense sculpt, shape, mesh or model to reproject progressively onto the new levels",
            "sourcePart": "zero-based part number or part name when source is a model",
            "maxDistance": "reproject: maximum search distance in metres, default automatic",
            "normalAngle": "reproject: maximum angle between cage and target normals in degrees, 5...180, default 80",
            "includeBase": "reproject: also move level 0 cage vertices toward source, default false",
            "project": "reproject: blend factor toward the target surface, 0...1, default 1",
            "smooth": "reproject: tangent-space smoothing passes on each level after projection, 0...20, default 0",
            "preview": sculptLook, "previewOnly": "build and report without adding the multires sculpt",
        ]),
        "multiresLevel": Operation("Switch the active editing and viewport level of a multires sculpt. Moving down and back up without editing preserves every vertex within float precision.", required: ["name", "level"], [
            "name": "multires sculpt",
            "level": "target level, 0...maxLevel",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "multiresSubdivide": Operation("Add one or more Catmull-Clark subdivision levels above the current top level of a multires sculpt (up to level \(MultiresSculpt.maximumLevel) and \(MultiresSculpt.maximumVertices) vertices) with zero initial displacements, and switch to the new top level.", required: ["name"], [
            "name": "multires sculpt",
            "count": "levels to add, 1...\(MultiresSculpt.maximumLevel), default 1",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "multiresDeleteHigher": Operation("Discard all subdivision levels above the active level of a multires sculpt.", required: ["name"], [
            "name": "multires sculpt",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "multiresDeleteLower": Operation("Bake the active level of a multires sculpt into a new base cage, discarding levels below it while keeping higher-level detail intact.", required: ["name"], [
            "name": "multires sculpt",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "multiresApplyBase": Operation("Move the base cage toward the finest sculpted surface so stored displacements shrink while preserving the finest surface.", required: ["name"], [
            "name": "multires sculpt",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "multiresUnsubdivide": Operation("Find one or more coarser Catmull-Clark levels beneath the base cage of a multires sculpt without losing sculpted detail.", required: ["name"], [
            "name": "multires sculpt",
            "count": "levels to unsubdivide, 1...\(MultiresSculpt.maximumLevel), default 1",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "multiresReproject": Operation("Reproject every subdivision level (and optionally the base cage) of a multires sculpt progressively from another dense sculpt, shape, mesh or model, using first-hit bidirectional rays and a normal-angle gate to avoid crossing thin walls.", required: ["name", "source"], [
            "name": "multires sculpt",
            "source": "dense sculpt, shape, mesh or model to project from",
            "part": "zero-based part number or part name when source is a model",
            "maxDistance": "maximum search distance in metres, default automatic",
            "normalAngle": "maximum angle between normals in degrees, 5...180, default 80",
            "includeBase": "also move level 0 cage vertices toward source, default false",
            "project": "blend factor toward the target surface, 0...1, default 1",
            "smooth": "smoothing passes on each level after projection, 0...20, default 0",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "multiresBake": Operation("Bake normal, displacement (height) and material maps from a higher level of a multires sculpt onto a lower level using DetailBake, and register them as <as>/<map>.", required: ["name", "as"], [
            "name": "multires sculpt",
            "as": "material key; maps register as <as>/color, /normal, /orm, /height and any extra map",
            "from": "source level to bake from, default maxLevel",
            "to": "target level to bake onto (0 <= to < from), default 0",
            "maps": "maps to include alongside color, normal and orm; default [\"height\"]",
            "size": "square size in pixels 64...8192, default 1024",
            "width": "pixels 64...8192, default size",
            "height": "pixels 64...8192, default size",
            "samples": "rays per texel for antialiasing: 1, 4 or 16, default 4",
            "margin": "texels filled outward from each chart edge, 0...256, default 8",
            "cageDistance": "push the bake cage out this many metres everywhere",
            "cageLimit": "automatic cage limit in metres",
            "hardEdges": "trace along per-vertex split normals instead of smoothed normals, default false",
            "rays": "hemisphere rays per texel for occlusion, cavity, thickness and bentNormal, 1...1024, default 64",
            "occlusionDistance": "occlusion ray length in metres",
            "cavityDistance": "cavity ray length in metres",
            "thicknessDistance": "thickness ray length in metres",
            "curvatureRadius": "curvature radius in metres",
            "flipGreen": "store normal green toward the top of the image, default false",
            "bits": "PNG bits for linear maps, 8 (default) or 16. height is always 16",
            "exr": "write these maps as 32-bit float OpenEXR: height, normal, objectNormal, bentNormal, position, emission",
            "path": "destination folder, default @textures/<as>",
            "overwrite": "replace differing files at the destination, default false",
            "previewOnly": "check inputs and report predicted memory, rays and seconds without baking",
        ]),
        "multiresExport": Operation("Export one level of a multires sculpt as a plain OBJ mesh asset or an editable polygon shape.", required: ["name", "as"], [
            "name": "multires sculpt",
            "as": "key of the new mesh or shape asset",
            "level": "level to export, 0...maxLevel, default activeLevel",
            "kind": "mesh (default, writes .obj) or shape (in-scene polygon recipe)",
            "path": "destination .obj path when kind is mesh, default @models/<as>.obj",
            "overwrite": "replace an existing file or shape, default false",
            "previewOnly": "report vertex, face and triangle counts without writing or registering",
        ]),
        "multiresInfo": Operation("Inspect a multires sculpt: active level, max level, cage counts, per-level vertex/face/triangle/displacement-page counts, mask and group levels, file size and undo state.", required: ["name"], [
            "name": "multires sculpt",
            "preview": sculptLook,
        ]),
    ]

    static func multiresParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard multiresCommands[operation] != nil else { return nil }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        func names(_ values: [String]) -> [String: JSON] {
            ["type": .string("array"), "uniqueItems": .bool(true), "items": .object(["type": .string("string"), "enum": .array(values.map(JSON.string))])]
        }
        var shape: [String: JSON]
        let maxL = Double(MultiresSculpt.maximumLevel)
        switch name {
        case "preview": shape = ["type": .string("object")]
        case "preserveBoundary", "preserveFeatures", "transferMasks", "transferGroups", "transferPaint", "showMisses":
            shape = ["type": .string("boolean")]
        case "featureAngle": shape = number(1, 180)
        case "maxMissFraction": shape = number(0, 1)
        case "memoryMiB": shape = number(1, 2048, integer: true)
        case "levels" where operation == "multiresRecover": shape = number(1, maxL, integer: true)
        case "previewOnly", "includeBase", "hardEdges", "flipGreen", "overwrite": shape = ["type": .string("boolean")]
        case "levels", "level", "from", "to": shape = number(0, maxL, integer: true)
        case "count", "unsubdivide": shape = number(1, maxL, integer: true)
        case "normalAngle": shape = number(5, 180)
        case "project": shape = number(0, 1)
        case "smooth": shape = number(0, 20, integer: true)
        case "maxDistance", "cageDistance", "cageLimit", "occlusionDistance", "cavityDistance", "thicknessDistance", "curvatureRadius":
            shape = ["type": .string("number"), "exclusiveMinimum": .integer(0), "maximum": .integer(1_000_000)]
        case "maps": shape = names(DetailBakeMap.allCases.map(\.rawValue))
        case "exr": shape = names(DetailBakeMap.floatMaps.map(\.rawValue).sorted())
        case "size", "width", "height": shape = number(64, 8192, integer: true)
        case "samples": shape = ["type": .string("integer"), "enum": .array([.integer(1), .integer(4), .integer(16)])]
        case "margin": shape = number(0, 256, integer: true)
        case "rays": shape = number(1, 1024, integer: true)
        case "bits": shape = ["type": .string("integer"), "enum": .array([.integer(8), .integer(16)])]
        case "kind": shape = ["type": .string("string"), "enum": .array([.string("mesh"), .string("shape")])]
        case "part", "sourcePart": shape = [:]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

private struct MultiresReport: Encodable {
    let name: String
    var previewOnly: Bool?
    var path: String?
    var source: String?
    let level, maxLevel: Int
    let maskLevel, groupLevel: Int
    let vertices, faces, triangles: Int
    let low, high: V3
    let meanEdge: Float
    let levels: [MultiresLevelInfo]
    let fileBytes: Int
    var reproject: MultiresReprojectReport?
    var recovery: MultiresRecoveryReport?
    var undoable, redoable: Int?
    var checkpoints: [String: Int]?
    var preview: SculptPreviewReport?

    mutating func history(_ history: SculptHistory) {
        (undoable, redoable) = (history.position, history.entries.count - history.position)
        checkpoints = history.checkpoints.isEmpty ? nil : history.checkpoints
    }
}

private struct MultiresBakeReply: Encodable {
    let name, asName, path: String
    let from, to: Int
    let maps: [String]
    let width, height: Int
    var previewOnly: Bool?
    var predictedBytes, predictedRays: Int?
    var predictedSeconds: Double?
    var highTriangles = 0, lowTriangles = 0
    var report: DetailBakeReport?
    var assets: [String: SceneAsset]?

    enum CodingKeys: String, CodingKey {
        case name, path, from, to, maps, width, height, previewOnly, predictedBytes, predictedRays, predictedSeconds, highTriangles, lowTriangles, report, assets
        case asName = "as"
    }
}

private struct MultiresExportReply: Encodable {
    let name, asName, kind: String
    let level: Int
    var path: String?
    let vertices, faces, triangles: Int
    var previewOnly: Bool?

    enum CodingKeys: String, CodingKey {
        case name, kind, level, path, vertices, faces, triangles, previewOnly
        case asName = "as"
    }
}

extension AgentSession {
    struct SculptTarget {
        let start: Sculpt
        let multiresBefore: MultiresSculpt?
        let multiresWorking: MultiresSculpt?
        let level: Int?
    }

    func prepareSculptTarget(_ name: String, _ a: Arguments) throws -> SculptTarget {
        let askedLevel = a.fields["level"] == nil ? nil : try a.integer("level", default: 0)
        if let mr = game.multires(name) {
            var working = mr
            let target = askedLevel ?? mr.activeLevel
            if let askedLevel {
                guard (0...mr.maxLevel).contains(askedLevel) else {
                    throw Fault("level must be 0...\(mr.maxLevel) for \(name), not \(askedLevel)")
                }
                try working.setLevel(askedLevel)
            }
            let sculpt = target == mr.activeLevel ? try sculptNamed(name) : try working.sculpt(at: target)
            return SculptTarget(start: sculpt, multiresBefore: mr, multiresWorking: working, level: target)
        }
        guard askedLevel == nil else {
            throw Fault("Sculpt \(name) is a plain sculpt; level is only for multires sculpts")
        }
        return SculptTarget(start: try sculptNamed(name), multiresBefore: nil, multiresWorking: nil, level: nil)
    }

    func settleSculptTarget(_ name: String, target: SculptTarget, to next: Sculpt, label: String, strokes: Int = 0,
                            hidden: Set<Int32>? = nil,
                            _ a: Arguments, renderer: AgentRenderer) throws -> SculptReport {
        if let beforeMR = target.multiresBefore, var working = target.multiresWorking, let lvl = target.level {
            try working.commit(next, at: lvl)
            let history = try sculptHistory(name)
            let beforeSculpt = game.sculpt(name)!
            let notesBefore = game.sculptNotes(name)
            var notes = notesBefore
            notes.strokes += strokes
            if let hidden { notes.hiddenGroups = hidden }
            let nextActive = try working.sculpt()
            if nextActive.motion(since: beforeSculpt) == nil { notes = notes.moved(from: beforeSculpt, to: nextActive) }
            var report = try sculptReport(name, next, since: target.start, notes: notes, a, renderer: renderer)
            report.level = working.activeLevel
            report.maxLevel = working.maxLevel
            if try a.bool("previewOnly", default: false) {
                report.previewOnly = true
                return report
            }
            try game.setMultires(working, named: name)
            try game.setSculptNotes(notes, for: name)
            recordSculpt(name, label: label, before: beforeSculpt, notesBefore: notesBefore, history: history,
                         multiresBefore: beforeMR, multiresAfter: working)
            if let recorded = sculptDesk.histories[name] { report.history(recorded) }
            frame = nil
            return report
        }
        return try settleSculpt(name, from: target.start, to: next, label: label, strokes: strokes, hidden: hidden, a, renderer: renderer)
    }

    func multiresNamed(_ name: String) throws -> MultiresSculpt {
        if let mr = game.multires(name) { return mr }
        if game.sculpt(name) != nil {
            throw Fault("Sculpt \(name) is a plain sculpt, not multiresolution. Convert it with multiresCreate")
        }
        let known = game.multiresSculpts.keys.sorted()
        throw Fault("No multires sculpt named \(name)" + (known.isEmpty ? ". Make one with multiresCreate" : "; there are \(known.prefix(12).joined(separator: ", "))"), code: "notFound")
    }

    func multiresOperation(_ op: String, _ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        switch op {
        case "multiresCreate": return try multiresCreate(a, renderer: renderer)
        case "multiresRecover": return try multiresRecover(a, renderer: renderer)
        case "multiresLevel": return try multiresEdit(op, a, renderer: renderer) { mr in
            try mr.setLevel(try a.integer("level", default: 0))
            return nil
        }
        case "multiresSubdivide": return try multiresEdit(op, a, renderer: renderer) { mr in
            let count = try a.integer("count", default: 1)
            try mr.subdivide(levels: count)
            return nil
        }
        case "multiresDeleteHigher": return try multiresEdit(op, a, renderer: renderer) { mr in
            try mr.deleteHigher()
            return nil
        }
        case "multiresDeleteLower": return try multiresEdit(op, a, renderer: renderer) { mr in
            try mr.deleteLower()
            return nil
        }
        case "multiresApplyBase": return try multiresEdit(op, a, renderer: renderer) { mr in
            try mr.applyBase()
            return nil
        }
        case "multiresUnsubdivide": return try multiresEdit(op, a, renderer: renderer) { mr in
            let count = try a.integer("count", default: 1)
            try mr.unsubdivide(levels: count)
            return nil
        }
        case "multiresReproject": return try multiresReproject(a, renderer: renderer)
        case "multiresBake": return try multiresBake(a)
        case "multiresExport": return try multiresExport(a)
        default: return try multiresInfo(a, renderer: renderer)
        }
    }

    private func multiresReport(_ name: String, _ mr: MultiresSculpt, since start: Sculpt?, notes: SculptNotes,
                                _ a: Arguments, renderer: AgentRenderer, reproject: MultiresReprojectReport? = nil,
                                path: String? = nil, source: String? = nil,
                                materials: [(material: Material, name: String?)]? = nil,
                                diagnostic: Sculpt? = nil) throws -> MultiresReport {
        let active = try mr.sculpt()
        let facts = active.statistics()
        var report = MultiresReport(
            name: name, previewOnly: nil, path: path ?? game.meridianAssets[name]?.path, source: source,
            level: mr.activeLevel, maxLevel: mr.maxLevel, maskLevel: mr.maskLevel, groupLevel: mr.groupLevel,
            vertices: facts.vertices, faces: facts.faces, triangles: facts.triangles,
            low: facts.low, high: facts.high, meanEdge: facts.meanEdge,
            levels: mr.levelInfos(), fileBytes: mr.fileByteCount, reproject: reproject,
            undoable: nil, redoable: nil, checkpoints: nil, preview: nil)
        if let preview = a.fields["preview"] {
            report.preview = try sculptPreview(preview, name: name, sculpt: diagnostic ?? active, before: start, notes: notes, renderer: renderer,
                                               materials: materials)
        }
        return report
    }

    private func settleMultires(_ name: String, from before: MultiresSculpt?, to next: MultiresSculpt, label: String,
                                _ a: Arguments, renderer: AgentRenderer,
                                reproject: MultiresReprojectReport? = nil, recovery: MultiresRecovery? = nil) throws -> MultiresReport {
        let history = try sculptHistory(name)
        let beforeSculpt = game.sculpt(name)!
        let notesBefore = game.sculptNotes(name)
        let nextSculpt = try next.sculpt()
        let notes = nextSculpt.motion(since: beforeSculpt) == nil ? notesBefore.moved(from: beforeSculpt, to: nextSculpt) : notesBefore
        let diagnostic = try recovery.flatMap { candidate -> Sculpt? in
            guard try a.bool("showMisses", default: false) else { return nil }
            guard case .object(let preview)? = a.fields["preview"], case .string("mask")? = preview["show"] else {
                throw Fault("showMisses needs a preview with show set to mask")
            }
            return try candidate.preview()
        }
        var report = try multiresReport(name, next, since: beforeSculpt, notes: notes, a, renderer: renderer,
                                        reproject: reproject, diagnostic: diagnostic)
        report.recovery = recovery?.report
        if try a.bool("previewOnly", default: false) {
            report.previewOnly = true
            return report
        }
        if let recovery { try game.applyMultiresRecovery(recovery, named: name) }
        else { try game.setMultires(next, named: name) }
        try game.setSculptNotes(notes, for: name)
        recordSculpt(name, label: label, before: beforeSculpt, notesBefore: notesBefore, history: history,
                     multiresBefore: before, multiresAfter: next)
        if let recorded = sculptDesk.histories[name] { report.history(recorded) }
        frame = nil
        return report
    }

    private func multiresRecover(_ a: Arguments, renderer: AgentRenderer) throws -> MultiresReport {
        let name = try a.string("name"), label = try a.string("checkpoint")
        var options = MultiresRecoveryOptions()
        options.levels = try a.integer("levels", default: 1)
        if a.fields["maxDistance"] != nil { options.maxDistance = try a.float("maxDistance", default: 0) }
        options.normalAngle = try a.float("normalAngle", default: 80) * .pi / 180
        options.preserveBoundary = try a.bool("preserveBoundary", default: true)
        options.preserveFeatures = try a.bool("preserveFeatures", default: true)
        if a.fields["featureAngle"] != nil { options.featureAngle = try a.float("featureAngle", default: 0) * .pi / 180 }
        options.transferMasks = try a.bool("transferMasks", default: true)
        options.transferGroups = try a.bool("transferGroups", default: true)
        options.transferPaint = try a.bool("transferPaint", default: true)
        options.maxMissFraction = try a.float("maxMissFraction", default: 0.25)
        let mib = try a.integer("memoryMiB", default: 1024)
        guard (1...2048).contains(mib) else { throw Fault("memoryMiB must be 1...2048") }
        options.memoryBytes = mib << 20
        let candidate = try game.previewMultiresRecovery(name, checkpoint: label, shape: a.optionalString("shape"), options: options)
        return try settleMultires(name, from: nil, to: candidate.multires, label: "Recover detail from \(label)",
                                  a, renderer: renderer, recovery: candidate)
    }

    private func reprojectOptions(_ a: Arguments) throws -> MultiresReprojectOptions {
        var options = MultiresReprojectOptions()
        if a.fields["maxDistance"] != nil { options.maxDistance = try a.float("maxDistance", default: 0) }
        if a.fields["normalAngle"] != nil { options.normalAngle = try a.float("normalAngle", default: 80) * .pi / 180 }
        options.includeBase = try a.bool("includeBase", default: false)
        options.project = try a.float("project", default: 1)
        options.smooth = try a.integer("smooth", default: 0)
        try options.validate()
        return options
    }

    private func applyReproject(_ mr: inout MultiresSculpt, sourceName: String, partField: String, _ a: Arguments) throws -> MultiresReprojectReport {
        let options = try reprojectOptions(a)
        let part = try a.fields[partField].map { try decodeSculpt(ModelPartReference.self, $0, at: partField) }
        if let sculpt = game.sculpt(sourceName), part == nil {
            return try mr.reproject(from: sculpt, options: options)
        }
        if let model = game.model(sourceName) {
            let mesh: Mesh
            if let part { mesh = model.parts[try part.resolve(in: model, named: sourceName)].mesh }
            else { mesh = try Mesh.merged(model.parts.map(\.mesh)) }
            return try mr.reproject(from: mesh, options: options)
        }
        guard part == nil else { throw Fault("\(partField) needs a model source; \(sourceName) is not a model") }
        if game.shapes[sourceName] != nil {
            return try mr.reproject(from: try game.shapePolygons(sourceName), options: options)
        }
        if let mesh = game.mesh(sourceName) {
            return try mr.reproject(from: mesh, options: options)
        }
        throw Fault("No sculpt, shape, mesh or model named \(sourceName)", code: "notFound")
    }

    private func multiresCreate(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), path = try sculptDestination(name, a)
        let given = ["shape", "mesh", "model", "sculpt"].filter { a.fields[$0] != nil }
        guard given.count == 1 else { throw Fault("Give what the multires sculpt starts from: one of shape, mesh, model or sculpt") }
        if given[0] != "model", a.fields["part"] != nil { throw Fault("part chooses a part of model") }
        let reprojectOnly = ["sourcePart", "maxDistance", "normalAngle", "includeBase", "project", "smooth"]
        if a.fields["source"] == nil, let stray = reprojectOnly.first(where: { a.fields[$0] != nil }) {
            throw Fault("\(stray) belongs to reprojection; pass source with it")
        }
        let unsub = a.fields["unsubdivide"] == nil ? nil : try a.integer("unsubdivide", default: 1)
        if unsub != nil, a.fields["levels"] != nil || a.fields["source"] != nil {
            throw Fault("unsubdivide cannot be combined with levels or source in the same call")
        }
        let source: SculptSource
        switch given[0] {
        case "shape": source = .shape(try a.string("shape"))
        case "mesh": source = .mesh(try a.string("mesh"))
        case "sculpt": source = .sculpt(try a.string("sculpt"))
        default:
            let part = try a.fields["part"].map { try decodeSculpt(ModelPartReference.self, $0, at: "part") }
            source = .model(try a.string("model"), part: part)
        }
        var built: MultiresSculpt
        var reproject: MultiresReprojectReport?
        if let unsub {
            if case .sculpt(let from) = source, let existing = game.sculpt(from), game.multires(from) == nil {
                built = try MultiresSculpt.unsubdivided(existing, levels: unsub)
            } else {
                built = try MultiresSculpt.unsubdivided(try game.sculptSourcePolygons(source), levels: unsub)
            }
        } else {
            let levels = try a.integer("levels", default: 0)
            if case .sculpt(let from) = source, let existing = game.multires(from) {
                var copy = existing
                if levels > copy.maxLevel { try copy.subdivide(levels: levels - copy.maxLevel) }
                built = copy
            } else {
                built = try MultiresSculpt(cage: try game.sculptSourcePolygons(source), levels: levels)
            }
            if let targetName = try a.optionalString("source") {
                reproject = try applyReproject(&built, sourceName: targetName, partField: "sourcePart", a)
            }
        }
        let trial = try a.bool("previewOnly", default: false) ? game.fork() : game
        try trial.createMultires(name, multires: built, path: path)
        trial.attachSculptMaterials(from: source, to: name)
        var report = try multiresReport(name, built, since: nil, notes: trial.sculptNotes(name), a, renderer: renderer,
                                        reproject: reproject, path: path, source: given[0],
                                        materials: trial.sculptMaterials(name))
        if trial !== game {
            report.previewOnly = true
            sculptDesk.pictures[name] = nil
            return report
        }
        sculptDesk.histories[name] = nil
        return changed(report)
    }

    private func multiresEdit(_ op: String, _ a: Arguments, renderer: AgentRenderer,
                              _ body: (inout MultiresSculpt) throws -> MultiresReprojectReport?) throws -> any Encodable {
        let name = try a.string("name"), before = try multiresNamed(name)
        var next = before
        let reproject = try body(&next)
        return try settleMultires(name, from: before, to: next, label: op, a, renderer: renderer, reproject: reproject)
    }

    private func multiresReproject(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let sourceName = try a.string("source")
        return try multiresEdit("multiresReproject", a, renderer: renderer) { mr in
            try applyReproject(&mr, sourceName: sourceName, partField: "part", a)
        }
    }

    private func multiresBake(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name"), asName = try a.string("as")
        let mr = try multiresNamed(name)
        let from = try a.integer("from", default: mr.maxLevel)
        let to = try a.integer("to", default: 0)
        var maps = DetailBakeMap.materialSet
        let extraNames = try a.fields["maps"] == nil ? ["height"] : a.strings("maps")
        for entry in extraNames {
            guard let map = DetailBakeMap(rawValue: entry) else {
                throw Fault("Unknown map \(entry). Choose from \(DetailBakeMap.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            if !maps.contains(map) { maps.append(map) }
        }
        let size = try a.integer("size", default: 1024)
        var options = DetailBakeOptions(maps: maps, width: try a.integer("width", default: size), height: try a.integer("height", default: size))
        options.samples = try a.integer("samples", default: options.samples)
        options.margin = try a.integer("margin", default: options.margin)
        func distance(_ key: String) throws -> Float? { a.fields[key] == nil ? nil : try a.float(key, default: 0) }
        options.cageDistance = try distance("cageDistance")
        options.cageLimit = try distance("cageLimit")
        options.occlusionDistance = try distance("occlusionDistance")
        options.cavityDistance = try distance("cavityDistance")
        options.thicknessDistance = try distance("thicknessDistance")
        options.curvatureRadius = try distance("curvatureRadius")
        options.hardEdges = try a.bool("hardEdges", default: false)
        options.flipGreen = try a.bool("flipGreen", default: false)
        options.rays = try a.integer("rays", default: options.rays)
        try options.validate()
        var exr: Set<DetailBakeMap> = []
        for entry in try a.fields["exr"] == nil ? [] : a.strings("exr") {
            guard let map = DetailBakeMap(rawValue: entry) else {
                let allowed = DetailBakeMap.allCases.map(\.rawValue).joined(separator: ", ")
                throw Fault("Unknown exr map \(entry). Use one of: \(allowed)")
            }
            exr.insert(map)
        }
        let files = DetailBakeFiles(bits: try a.integer("bits", default: 8), exr: exr)
        let folder = try expanded(a.string("path", default: "@textures/" + asName))
        try game.checkDetailBake(name: asName, maps: maps, folder: folder, files: files, assetRoot: root)
        for map in maps { try checkKey(asName + "/" + map.rawValue, kind: map.assetKind) }
        let input = try mr.bakeInput(from: from, to: to)
        var reply = MultiresBakeReply(name: name, asName: asName, path: folder, from: from, to: to,
                                      maps: maps.map(\.rawValue), width: options.width, height: options.height)
        reply.highTriangles = input.high.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        reply.lowTriangles = input.low.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        if try a.bool("previewOnly", default: false) {
            let estimate = try DetailBake.estimate(input, options: options)
            reply.previewOnly = true
            reply.predictedBytes = estimate.bytes
            reply.predictedRays = estimate.rays
            reply.predictedSeconds = (estimate.seconds * 100).rounded() / 100
            return reply
        }
        let result = try DetailBake.bake(input, options: options)
        let overwrite = try a.bool("overwrite", default: false)
        let output = try game.registerDetailBake(result, name: asName, folder: folder, files: files, assetRoot: root) { outputs in
            try writeOutputs(outputs, overwrite: overwrite)
        }
        reply.report = result.report
        reply.assets = output.assets
        return changed(reply)
    }

    private func multiresExport(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name"), asName = try a.string("as")
        let mr = try multiresNamed(name)
        let level = try a.integer("level", default: mr.activeLevel)
        let kind = try a.string("kind", default: "mesh")
        guard kind == "mesh" || kind == "shape" else { throw Fault("Unknown kind \(kind). Use one of: mesh, shape") }
        let overwrite = try a.bool("overwrite", default: false)
        let previewOnly = try a.bool("previewOnly", default: false)
        let vCount = try mr.vertexCount(at: level), fCount = try mr.faceCount(at: level), tCount = try mr.triangleCount(at: level)
        if kind == "shape" {
            guard a.fields["path"] == nil else { throw Fault("path goes with kind mesh; a shape is saved in the scene") }
            guard !asName.isEmpty, asName != "cube", asName != "sphere", game.meridianAssets[asName] == nil else {
                throw Fault("Choose a nonempty key that is not used for another asset: \(asName)")
            }
            guard game.shapes[asName] == nil || overwrite else {
                throw Fault("A shape named \(asName) already exists; pass overwrite to replace it")
            }
            let poly = try mr.polyMesh(at: level)
            let reply = MultiresExportReply(name: name, asName: asName, kind: kind, level: level, path: nil,
                                            vertices: poly.vertexCount, faces: poly.faceCount, triangles: tCount,
                                            previewOnly: previewOnly ? true : nil)
            if previewOnly { return reply }
            var recipe = ShapeRecipe(kind: "polygons")
            recipe.base = poly
            try game.modelShape(recipe, as: asName)
            game.copySculptMaterials(from: name, to: asName)
            return changed(reply)
        }
        try checkKey(asName, kind: "mesh")
        let path = try expanded(a.string("path", default: "@models/" + asName + ".obj"))
        guard path.lowercased().hasSuffix(".obj") else { throw Fault("Expected a .obj path") }
        _ = try SceneAsset.resolve(path, root: root)
        let reply = MultiresExportReply(name: name, asName: asName, kind: kind, level: level, path: path,
                                        vertices: vCount, faces: fCount, triangles: tCount,
                                        previewOnly: previewOnly ? true : nil)
        if previewOnly { return reply }
        let mesh = try mr.mesh(at: level)
        let obj = mesh.exportOBJ()
        let asset = SceneAsset(kind: "mesh", path: path)
        try game.register(asset, as: asName, assetRoot: root, mesh: mesh) {
            try writeOutputs([path: Data(obj.utf8)], overwrite: overwrite)
        }
        return changed(reply)
    }

    private func multiresInfo(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), mr = try multiresNamed(name)
        var report = try multiresReport(name, mr, since: nil, notes: game.sculptNotes(name), a, renderer: renderer)
        report.history(try sculptHistory(name))
        return report
    }
}
