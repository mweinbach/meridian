import Foundation
import Meridian

extension Catalog {
    static let sculptLook = "a picture of the result, returned inline: {views, yaw, pitch, target, zoom, width, height, shading, matcap, cavity, wireframe, flat, grid, difference, show, landmarks, exposure, png}. views takes any of front, back, left, right, top, bottom, threeQuarter. difference tints where the surface moved out (orange) and in (blue) since the call began. The reply lists each picture's name, rect and view, and each landmark's place in each picture"
    static let sculptDry = "do everything, report it and draw the preview, but leave the sculpt as it was"
    private static let sculptPointForm = "[x,y,z] in the sculpt's own space, a landmark name, {uv: [u,v], preview | view | sheet + picture}, {imagePixel: [x,y], preview | view | sheet}, {pixel: [u,v], preview | view} (or {pixel: [x,y], sheet}), or {from: [x,y,z], direction: [x,y,z]} for the first surface along that ray"

    static let sculptCommands: [String: Operation] = multiresCommands.merging(sculptDynamicCommands) { a, _ in a }.merging([
        "sculptCreate": Operation("Make a sculpt: a dense surface shaped with brushes. It starts from a shape, a mesh, a model or one of its parts, a signed distance form or another sculpt, after 0...6 levels of Catmull-Clark subdivision (each about quadruples the faces). The sculpt is a named asset drawn like a mesh (put.mesh, previewAsset) and is written to its .sculpt file when the scene is saved. Replies with vertices, faces, bounds and meanEdge, the mean edge length: a brush needs a radius of several edges to have anything to move.", required: ["name"], [
            "name": "key of the new sculpt",
            "path": "its file, default @models/<name>.sculpt",
            "shape": "start from this shape's polygons, quads kept. One of shape, mesh, model, sculpt, form",
            "mesh": "or from this mesh asset or primitive (cube, sphere), welded",
            "model": "or from this model, every part unless part is given", "part": "zero-based part number or part name of model",
            "sculpt": "or a copy of this sculpt with its masks, groups and landmarks",
            "form": "or a signed distance form, as generateForm takes it: a node object with a kind", "detail": "form: cell size in metres",
            "resolution": "form: or cells along the longest side", "triangleBudget": "form: or about this many triangles, default 100000",
            "lower": "form: lowest corner of the box to mesh", "upper": "form: highest corner", "sharpAngle": "form: degrees", "seed": "form: noise seed",
            "minimumShell": "form: drop closed pieces with fewer triangles", "tidy": "form: even out triangle shapes", "thin": "form: keep thin features",
            "subdivide": "levels, 0...6, default 0",
            "preview": sculptLook, "previewOnly": "build and report without adding the sculpt",
        ]),
        "sculptStrokes": Operation("Lay brush strokes on a sculpt, in order, each on the surface the one before left. A stroke is {brush, stroke, path} plus brush settings. brush: draw, drawSharp, clay, clayStrips, layer, inflate, blob, crease, smooth, flatten, fill, scrape, pinch, grab, elastic, snakeHook, nudge, thumb, twist, mask, group, restore, simplify or cloth. stroke: {radius in metres or pictureRadius as a fraction of the picture's height, strength 0...1 (default 0.5), falloff, hardness, spacing, symmetry}. path: {points: [[x,y,z] or landmark names]} in the sculpt's space, or {pixels: [[u,v],...], preview: \"front\"} read from a picture of the last preview, u and v from [0,0] top left to [1,1] bottom right of that picture; optional pressure (0...1), tilt ([x,y] in -1...1) and rotation (radians) arrays match its length; curved rounds the corners. Settings: invert, depth, pinch, volume, turn, group, autosmooth, accumulate, frontOnly, connected, sameGroup, holdBorders, tiltStrength (0...1, default 1), alpha (rotation: fixed|travel|random|tilt), detail ({sizing: constant|relative|perDab, size, sizes, mode: refine|coarsen|both, timing: before|after|both, collapseRatio: 0.1...0.49}). The brushes that drag (grab, elastic, snakeHook, thumb, twist) take the surface under the first point along: later pixels stay at that depth, or give one point and move: [x,y,z] or pull: metres along the normal, which the surface under the point then travels in full (strength defaults to 1 with move and pull). Height of a pass is depth x radius x strength; mask 1 holds a vertex. Replies per stroke with the radius in metres, vertices moved, largest and mean displacement and the bounds of the change. A stroke that is refused is named, and then nothing changes.", required: ["name", "strokes"], [
            "name": "sculpt",
            "topologyCheckpoint": "multires only: save all levels under this new name and edit the active surface as a plain sculpt",
            "strokes": "array of {brush, stroke, path, move, pull, pressureCurve, invert, depth, pinch, volume, turn, group, autosmooth, accumulate, frontOnly, connected, sameGroup, holdBorders, groups, tiltStrength, alpha, detail}. A stroke as Studio records it, with stroke.samples (each {position, normal, pressure, tilt, rotation}) in place of path, is taken as it is",
            "level": "multires level to edit (0...maxLevel); switches the active level to it",
            "symmetry": "for strokes that give none: {mirror: [\"x\"], radial, axis, pivot}. pivot is a point: \(sculptPointForm)",
            "detail": "for strokes that give none: {sizing: constant|relative|perDab, size, sizes, mode: refine|coarsen|both, timing: before|after|both, collapseRatio: 0.1...0.49}",
            "sheet": "pictures of a preview or previewAsset reply (or {pictures, picture}) for picture paths that give neither view nor their own sheet",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "sculptFilter": Operation("Change the whole sculpt at once, through the mask: smooth, volumeSmooth, relax, sharpen, inflate, noise, sphere or flattenFacets.", required: ["name", "filter"], [
            "name": "sculpt",
            "filter": "{kind, strength 0...1 (default 1), count 1...200 passes (default 1), groups: only these face groups, distance: metres for inflate and noise, size, octaves and seed for noise}",
            "level": "multires level to edit (0...maxLevel); switches the active level to it",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "sculptMask": Operation("Edit the mask, which holds vertices in place: 0 free, 1 held. Kinds: fill, clear, invert, blur, sharpen, grow, shrink, select, gradient, normal, cavity, group, lasso.", required: ["name", "mask"], [
            "name": "sculpt",
            "mask": "{kind, combine: replace|add|subtract|multiply, invert, value, count, selector, from, to, direction, angle, strength, groups, outline, uv, imagePixels, pixels, lens, view, preview, sheet, picture, frontOnly}. from and to of a gradient are points: \(sculptPointForm). lasso takes outline, uv, imagePixels or pixels with lens, view, preview or sheet; normal accepts view or preview in place of direction",
            "sheet": "optional contact-sheet pictures (or {pictures, picture}) for picture coordinates inside mask",
            "level": "multires level to edit (0...maxLevel); switches the active level to it",
            "preview": sculptLook + ". show: mask draws it", "previewOnly": sculptDry,
        ]),
        "sculptGroups": Operation("Edit face groups (the numbered regions brushes, filters and masks can be limited to) or save which groups to hide and isolate. Kinds: parts, shells, mask, flood, grow, shrink, set. Hidden groups are saved with the scene and skipped by previews, raycasts and edits without explicit groups.", required: ["name"], [
            "name": "sculpt",
            "groups": "{kind, group, angle, count, from}",
            "hide": "face groups to hide for this sculpt",
            "show": "hidden face groups to show again",
            "isolate": "keep only this face group visible for this sculpt",
            "showAll": "true shows every face group again",
            "level": "multires level to edit (0...maxLevel); switches the active level to it",
            "preview": sculptLook + ". show: groups draws them", "previewOnly": sculptDry,
        ]),
        "sculptTransform": Operation("Move, turn and size what the mask leaves free; a vertex masked a half goes half way.", required: ["name", "transform"], [
            "name": "sculpt",
            "transform": "{move: [x,y,z], axis, angle in radians, scale: [x,y,z], pivot, groups}. pivot is a point: \(sculptPointForm)",
            "level": "multires level to edit (0...maxLevel); switches the active level to it",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "sculptExtract": Operation("Make a new sculpt from the masked part of one: the faces whose vertices are all held more than a half, as a sheet or, with thickness, a closed shell around it.", required: ["name", "as"], [
            "name": "sculpt to take from", "as": "key of the new sculpt", "path": "its file, default @models/<as>.sculpt",
            "thickness": "metres, 0 (default) for an open sheet, positive outward or negative inward", "subdivide": "levels for the new sculpt, 0...6, default 0",
            "preview": "a picture of the new sculpt: " + sculptLook, "previewOnly": "report what would be made without adding it",
        ]),
        "sculptForm": Operation("Add a signed distance form or another asset to a sculpt, carve it out, or keep only where both are, and return one even all-quad skin. Give form (a node object as generateForm takes it) or source (a shape, sculpt, model or mesh asset). Masks and face groups carry over; the faces that come from the form are unmasked and in a group of their own. Vertices are renumbered: landmarks move to the nearest points and the restore brush returns to the new skin as it was built. The sculpt must be closed.", required: ["name"], [
            "name": "sculpt",
            "topologyCheckpoint": "multires only: save all levels under this new name and edit the active surface as a plain sculpt",
            "mode": "add (default), carve or intersect",
            "form": "a node object with a kind, such as {kind: sphere, radius: 0.05, position: [0, 0.1, 0]}",
            "source": "or an existing shape, sculpt, model or mesh asset in place of form",
            "part": "source: zero-based part index when source is a model",
            "position": "source: [x,y,z] offset in the sculpt's space",
            "yaw": "source: yaw in radians", "pitch": "source: pitch in radians", "roll": "source: roll in radians",
            "scale": "source: uniform number or [x,y,z] scale, 0.001...1000",
            "detail": "form: cell size in metres, default the voxel size", "resolution": "form: or cells along the longest side",
            "triangleBudget": "form: or about this many triangles", "lower": "form: lowest corner of the box to mesh", "upper": "form: highest corner",
            "seed": "form: noise seed", "minimumShell": "form: drop closed pieces with fewer triangles", "tidy": "form: even out triangle shapes",
            "thin": "form: keep thin features",
            "size": "voxel edge of the new skin in metres, default the size that keeps the sculpt's mean edge (about 1.19 of it)",
            "group": "face group for what comes from the form, default one above the highest in use",
            "blend": "metres over which to round the line where form and sculpt meet, default 0 (a sharp join). A few mean edges and up. Masked vertices stay where they are",
            "smooth": "rounds of volume-keeping smoothing of the new skin, 0...100, default 0",
            "symmetry": "x, y or z: make the skin mirror exactly across that plane through the origin",
            "sharpAngle": "degrees, 0...180: keep edges that bend more than this crisp, such as the rim of a cylinder's end. Default none",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "sculptRemesh": Operation("Rebuild a sculpt's skin with even faces, keeping masks and face groups: a voxel remesh at a size, which closes holes and fuses folds, or with quads or edgeLength a quad retopology whose loops follow the form, or with subdivide alone Catmull-Clark levels of the surface as it is, for finer detail. Vertices are renumbered: landmarks move to the nearest points and the restore brush returns to the new skin as it was built.", required: ["name"], [
            "name": "sculpt",
            "topologyCheckpoint": "multires only: save all levels under this new name and edit the active surface as a plain sculpt",
            "size": "voxel edge in metres, default the size that keeps the mean edge (about 1.19 of it)", "resolution": "or voxels along the longest side, 4...2048",
            "faces": "or about this many quads, 8...1048576",
            "quads": "retopology instead: about this many quads, 6...120000", "edgeLength": "retopology instead: the quad edge in metres",
            "adaptive": "retopology: 0...1, smaller quads where the surface bends, default 0",
            "sharpAngle": "degrees: keep edges bent more than this crisp. Voxel default none, retopology default 40",
            "project": "voxel: pull vertices toward the old surface, 0...1, default 1", "smooth": "voxel: rounds of volume-keeping smoothing, 0...100, default 0",
            "adaptivity": "voxel: merge quads in flat areas, 0...1, default 0",
            "symmetry": "x, y or z: mirror exactly across that plane through the origin, keeping the positive side",
            "subdivide": "levels of subdivision afterwards, 0...6, default 0. Alone, it subdivides without remeshing; each level about quadruples the faces",
            "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "sculptInfo": Operation("Measure a sculpt: vertices, faces, bounds, edge lengths, mask coverage, face groups with sizes and centres, how far it is from mirror symmetry about each axis, its landmarks, stroke count, file size and what this session can undo. With preview it also returns a picture, which is how to look at a sculpt without changing it.", required: ["name"], [
            "name": "sculpt",
            "pivot": "point the mirror planes pass through, default the origin: \(sculptPointForm)",
            "preview": "a picture: {views, yaw, pitch, target, zoom, width, height, shading, matcap, cavity, wireframe, flat, grid, show, landmarks, exposure, png}",
        ]),
        "sculptProbe": Operation("Ask what the surface is like at points: the surface point, its normal, face group, mask, curvature (1/m, above 0 on a bump, 1/r on a ball) and thickness (metres straight in to the far side). Also the distance between each two points and the angle between their normals, and the angle at each point between its neighbours in the list.", required: ["name", "points"], [
            "name": "sculpt",
            "points": "1...64 points, each \(sculptPointForm). A point in space is answered for the nearest surface point",
            "sheet": "optional contact-sheet pictures (or {pictures, picture}) for picture points that give no sheet",
        ]),
        "sculptLandmarks": Operation("Name points of a sculpt. A landmark rides on the surface through every stroke and filter, is saved with the scene, can be given wherever an operation takes a point, and is marked on every preview with its place in each picture.", required: ["name"], [
            "name": "sculpt",
            "set": "object of landmark name to point: \(sculptPointForm). An existing name is moved",
            "remove": "names to take away",
            "sheet": "optional contact-sheet pictures (or {pictures, picture}) for picture points that give no sheet",
            "preview": sculptLook,
        ]),
        "sculptCheckpoint": Operation("Name the sculpt's present state so sculptUndo and sculptRedo can return to it. The checkpoint is saved with the scene. Undo steps last only for this session.", required: ["name", "checkpoint"], [
            "name": "sculpt", "checkpoint": "name of the checkpoint; an existing one moves here",
            "preview": sculptLook,
        ]),
        "sculptRestore": Operation("Restore a saved checkpoint as one undoable edit, including the hierarchy, mask, groups and notes.", required: ["name", "checkpoint"], [
            "name": "sculpt", "checkpoint": "saved checkpoint to restore", "preview": sculptLook, "previewOnly": sculptDry,
        ]),
        "sculptRemoveCheckpoint": Operation("Remove a saved checkpoint without changing the current surface.", required: ["name", "checkpoint"], [
            "name": "sculpt", "checkpoint": "checkpoint to remove",
        ]),
        "sculptUndo": Operation("Take back the last edits this session made to a sculpt: strokes, filters, masks, groups, transforms, forms, remeshes and landmark changes, one per call that made them.", required: ["name"], [
            "name": "sculpt", "count": "edits to undo, default 1", "to": "or back to this checkpoint",
            "preview": sculptLook,
        ]),
        "sculptRedo": Operation("Put back edits sculptUndo took away, until a new edit is made.", required: ["name"], [
            "name": "sculpt", "count": "edits to redo, default 1", "to": "or forward to this checkpoint",
            "preview": sculptLook,
        ]),
        "sculptCompare": Operation("Compare a sculpt's outline with a reference picture for one view: a silhouette or a photo on a plain background or with alpha. Reports how much the outlines overlap and the largest places where they part, each with where the surface is (from), where it should be (to), how far, and the move in the sculpt's space that closes it, and returns a picture: the sculpt grey, what only the reference covers green, what only the sculpt covers red. The view is kept as the picture named compare, so a stroke can aim with pixels: [from, to], preview: compare.", required: ["name", "reference"], [
            "name": "sculpt",
            "reference": "path of a .png, or a texture key",
            "view": "which way to look: a side (front, back, left, right, top, bottom, threeQuarter), a picture of the last preview, or a view object. Default front",
            "background": "the reference's backdrop colour as \"#rrggbb\" or [r,g,b] in 0...1, default its top left pixel. Ignored when the picture has alpha",
            "tolerance": "how far from background a pixel may be and still be backdrop, 0...1 per channel, default 0.12",
            "fit": "true (default) scales and centres the reference's outline to the sculpt's height; false lays the picture over the view as it is",
            "size": "pixels of the comparison's height, 64...1024, default 384",
            "gaps": "most gaps to list, 0...32, default 6",
            "png": "also write the picture to this .png path",
        ]),
    ].merging(sculptParityCommands) { a, _ in a }) { a, _ in a }

    /// JSON schema of a sculpt operation parameter, or nil for any other operation.
    static func sculptParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        if name == "topologyCheckpoint" { return .object(["type": .string("string"), "description": .string(description)]) }
        if let multires = multiresParameter(name, description, operation: operation) { return multires }
        if let dynamic = sculptDynamicParameter(name, description, operation: operation) { return dynamic }
        guard sculptCommands[operation] != nil else { return nil }
        if let extra = sculptParityParameter(name, description, operation: operation) { return extra }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        var shape: [String: JSON]
        switch name {
        case "strokes": shape = ["type": .string("array"), "items": .object(["type": .string("object")]), "minItems": .integer(1), "maxItems": .integer(256)]
        case "points": shape = ["type": .string("array"), "minItems": .integer(1), "maxItems": .integer(64)]
        case "remove": shape = ["type": .string("array"), "items": .object(["type": .string("string")])]
        case "symmetry" where operation == "sculptStrokes": shape = ["type": .string("object")]
        case "detail" where operation == "sculptStrokes": shape = ["type": .string("object")]
        case "preview", "filter", "mask", "groups", "transform", "form", "set": shape = ["type": .string("object")]
        case "sheet": shape = ["type": .array([.string("array"), .string("object")])]
        case "previewOnly", "fit", "tidy", "thin": shape = ["type": .string("boolean")]
        case "subdivide": shape = number(0, 6, integer: true)
        case "level": shape = number(0, Double(MultiresSculpt.maximumLevel), integer: true)
        case "count" where operation == "sculptUndo" || operation == "sculptRedo": shape = number(0, Double(SculptHistory.most), integer: true)
        case "gaps": shape = number(0, 32, integer: true)
        case "size" where operation == "sculptCompare": shape = number(64, 1024, integer: true)
        case "resolution", "faces", "quads", "triangleBudget", "minimumShell", "seed", "group": shape = ["type": .string("integer"), "minimum": .integer(0)]
        case "size", "detail", "edgeLength", "thickness", "blend": shape = ["type": .string("number"), "minimum": .integer(0)]
        case "adaptive", "project", "adaptivity", "tolerance": shape = number(0, 1)
        case "smooth": shape = number(0, 100, integer: true)
        case "sharpAngle": shape = number(0, 180)
        case "symmetry": shape = ["type": .string("string"), "enum": .array(["x", "y", "z"].map(JSON.string))]
        case "mode": shape = ["type": .string("string"), "enum": .array(SculptFormMode.allCases.map { .string($0.rawValue) })]
        case "lower", "upper":
            shape = ["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(3), "maxItems": .integer(3)]
        case "part", "pivot", "view", "background": shape = [:]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

struct SculptStrokeReport: Encodable {
    let index: Int
    let brush: String
    /// Brush radius in metres, and that many mean edges of the sculpt.
    let radius: Float
    let radiusInEdges: Float
    /// Runs the path was cut into where it left the surface, when more than one.
    var runs: Int?
    let samples: Int
    let moved: Int
    let largest, mean: Float
    var changedLow, changedHigh: V3?
    var maskChanged, groupsChanged: Int?
    var topologyChanged: Bool?
    var verticesDelta, facesDelta: Int?
    var quadsSplit: Int?
    var uvsDropped: Bool?
    var misses: [SculptMissReport]?
    var hint: String?
}

/// What every sculpt operation says about the sculpt it leaves.
struct SculptReport: Encodable {
    let name: String
    var previewOnly: Bool?
    var path: String?
    var level, maxLevel: Int?
    var vertices = 0, faces = 0
    var low = V3.zero, high = V3.zero
    /// Mean edge length, metres.
    var meanEdge: Float = 0
    /// What the call changed, for edits that keep the vertices.
    var moved: Int?
    var largest, mean: Float?
    var changedLow, changedHigh: V3?
    var maskChanged, groupsChanged: Int?
    /// True when the surface was rebuilt with new vertices.
    var rebuilt: Bool?
    var dynamicTopology: Bool?
    var quadsSplit: Int?
    var uvsDropped: Bool?
    var strokes: [SculptStrokeReport]?
    var voxel: Float?
    var cells: [Int]?
    var retopology: QuadRemeshReport?
    var formFaces: Int?
    var formGroup: Int32?
    var source: String?
    var landmarks: [String: V3]?
    var missed: [SculptMissReport]?
    var undone, redone: Int?
    /// Edits this session can undo and redo, and the count of edits at each checkpoint.
    var undoable, redoable: Int?
    var checkpoints: [String: Int]?
    var hiddenGroups: [Int32]?
    var topologyCheckpoint: String?
    var preview: SculptPreviewReport?

    mutating func history(_ history: SculptHistory) {
        (undoable, redoable) = (history.position, history.entries.count - history.position)
        checkpoints = history.checkpoints.isEmpty ? nil : history.checkpoints
    }
}

/// A `BrushSurface` wrapper around a `Sculpt` that skips hidden face groups when casting rays.
private struct VisibleBrushSurface: BrushSurface {
    let sculpt: Sculpt
    let hiding: Set<Int32>

    func brushPoint(from origin: V3, direction: V3) -> (position: V3, normal: V3)? {
        sculpt.raycast(from: origin, direction: direction, frontOnly: true, hiding: hiding).map { ($0.position, $0.normal) }
    }
    func brushPoint(near p: V3) -> (position: V3, normal: V3)? {
        sculpt.closest(to: p).map { ($0.position, $0.normal) }
    }
}

/// One missed ray or pixel entry reported alongside hits in multi-ray sculpt operations.
struct SculptMissReport: Encodable {
    var index: Int?
    var name: String?
    let reason: String
    var nearest: V3?
    var distance: Float?
}

extension AgentSession {
    func sculptOperation(_ op: String, _ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let pictures = sculptDesk.pictures
        do {
            if op.hasPrefix("multires") { return try multiresOperation(op, a, renderer: renderer) }
            switch op {
            case "sculptCreate": return try sculptCreate(a, renderer: renderer)
            case "sculptStrokes": return try sculptStrokes(a, renderer: renderer)
            case "sculptFilter", "sculptMask", "sculptTransform": return try sculptEdit(op, a, renderer: renderer)
            case "sculptGroups": return try sculptGroupsCommand(a, renderer: renderer)
            case "sculptSymmetrize": return try sculptSymmetrize(a, renderer: renderer)
            case "sculptExtract": return try sculptExtract(a, renderer: renderer)
            case "sculptForm": return try sculptForm(a, renderer: renderer)
            case "sculptRemesh": return try sculptRemesh(a, renderer: renderer)
            case "sculptInfo": return try sculptInfo(a, renderer: renderer)
            case "sculptProbe": return try sculptProbe(a)
            case "sculptLandmarks": return try sculptLandmarks(a, renderer: renderer)
            case "sculptCheckpoint", "sculptRemoveCheckpoint": return try sculptCheckpoint(a, remove: op == "sculptRemoveCheckpoint", renderer: renderer)
            case "sculptRestore": return try restoreCheckpoint(a.string("checkpoint"), a, renderer: renderer)
            case "sculptUndo": return try sculptUndo(a, redo: false, renderer: renderer)
            case "sculptRedo": return try sculptUndo(a, redo: true, renderer: renderer)
            case "sculptDynamicTopology", "sculptDetailFlood", "sculptTrim": return try sculptDynamicOperation(op, a, renderer: renderer)
            default: return try sculptCompare(a)
            }
        } catch {
            // A refused call leaves no trace, not even the views of a picture it drew on the way.
            sculptDesk.pictures = pictures
            if let error = error as? ModelingError { throw Fault(error.description) }
            throw error
        }
    }

    // MARK: Reading values

    func sculptNamed(_ name: String) throws -> Sculpt {
        guard let sculpt = game.sculpt(name) else {
            let known = game.sculpts.keys.sorted()
            throw Fault("No sculpt named \(name)" + (known.isEmpty ? ". Make one with sculptCreate" : "; there are \(known.prefix(12).joined(separator: ", "))"), code: "notFound")
        }
        return sculpt
    }

    func decodeSculpt<T: Decodable>(_ type: T.Type, _ value: JSON, at place: String) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)) }
        catch let error as ModelingError { throw Fault("\(place): \(error.description)") }
        catch let error as DecodingError { throw Fault("\(place): \(Self.explain(error))") }
    }

    /// The view pixels were read from: `preview` or `view` naming a picture, or `view` as a whole view.
    func sculptView(_ fields: [String: JSON], for name: String, sculpt: Sculpt, at place: String) throws -> InspectionView {
        let view: InspectionView
        switch (fields["view"], fields["preview"]) {
        case (.string(let picture)?, nil), (nil, .string(let picture)?): view = try sculptView(named: picture, for: name, sculpt: sculpt)
        case (.object?, nil): view = try decodeSculpt(InspectionView.self, fields["view"]!, at: place + ".view")
        default: throw Fault("\(place): pixels need the picture they were read from: preview with a picture's name, such as front, or view")
        }
        do { try view.validate() } catch let error as ModelingError { throw Fault("\(place): \(error.description)") }
        return view
    }

    /// Describe a missed ray or pixel with reason and nearest surface point while keeping expected error phrases.
    func sculptMissFault(for value: JSON, at place: String, reason: SculptRayMiss, nearest: V3?, distance: Float?) -> Fault {
        var detail = "reason: \(reason.rawValue)"
        if let nearest {
            detail += ", nearest: [\(SculptFormat.number(Double(nearest.x))), \(SculptFormat.number(Double(nearest.y))), \(SculptFormat.number(Double(nearest.z)))]"
        }
        if let distance {
            detail += ", distance: \(SculptFormat.number(Double(distance))) m"
        }
        if case .object(let fields) = value, let fromVal = fields["from"], let from: V3 = try? fromVal.vector(place + ".from") {
            return Fault("\(place): the ray from [\(from.x), \(from.y), \(from.z)] meets nothing of the sculpt (\(detail))")
        }
        if case .object(let fields) = value,
           let pixVal = fields["uv"] ?? fields["imagePixel"] ?? fields["pixel"],
           let pixel: V2 = try? pixVal.vector(place) {
            return Fault("\(place): nothing of the sculpt is under [\(pixel.x), \(pixel.y)] in that picture (\(detail))")
        }
        return Fault("\(place): meets nothing of the sculpt (\(detail))")
    }

    /// Resolve a JSON point to a hit or a classified ray miss. Malformed input still throws `Fault`.
    func sculptRayHit(_ value: JSON, on sculpt: Sculpt, name: String, notes: SculptNotes, sharedSheet: JSON? = nil, at place: String) throws -> SculptRayResult {
        let near: V3
        let accepted = "[x,y,z], a landmark name, {uv: [u,v], preview | view | sheet + picture}, {imagePixel: [x,y], preview | view | sheet}, {pixel: [u,v], preview | view} (or {pixel: [x,y], sheet}), or {from: [x,y,z], direction: [x,y,z]}"
        switch value {
        case .array: near = try value.vector(place)
        case .string(let landmark):
            guard let position = notes.landmarks[landmark].flatMap({ sculpt.position(of: $0) }) else {
                let known = notes.landmarks.keys.sorted().joined(separator: ", ")
                throw Fault("\(place): sculpt \(name) has no landmark named \(landmark)" + (known.isEmpty ? "" : "; it has \(known)"))
            }
            near = position
        case .object(let fields) where fields["from"] != nil && Set(fields.keys) == ["from", "direction"]:
            let from: V3 = try fields["from"]!.vector(place + ".from"), direction: V3 = try fields["direction"]!.vector(place + ".direction")
            guard [from, direction].allSatisfy({ abs($0.x) <= 1e6 && abs($0.y) <= 1e6 && abs($0.z) <= 1e6 }), direction != .zero else {
                throw Fault("\(place): from must be finite and within ±1000000 meters, and direction not zero")
            }
            return sculpt.castRay(from: from, direction: direction, hiding: game.sculptNotes(name).hiddenGroups)
        case .object(let fields):
            let allowed: Set<String> = ["pixel", "uv", "imagePixel", "preview", "view", "sheet", "picture"]
            let kinds = (fields["pixel"] != nil ? 1 : 0) + (fields["uv"] != nil ? 1 : 0) + (fields["imagePixel"] != nil ? 1 : 0)
            guard kinds == 1, Set(fields.keys).isSubset(of: allowed) else {
                throw Fault("\(place): a point is one of: \(accepted)")
            }
            let uv: [V2]? = try fields["uv"].map { [try $0.vector(place + ".uv")] }
            let imagePixels: [V2]? = try fields["imagePixel"].map { [try $0.vector(place + ".imagePixel")] }
            let pixels: [V2]? = try fields["pixel"].map { [try $0.vector(place + ".pixel")] }
            let chosenSheet = fields["sheet"] ?? (fields["view"] == nil && fields["preview"] == nil ? sharedSheet : nil)
            let resolved = try resolvePictureCoordinates(
                uv: uv, imagePixels: imagePixels, pixels: pixels,
                sheet: chosenSheet, picture: fields["picture"], view: fields["view"], preview: fields["preview"],
                defaultSheet: sculptDesk.pictures[name],
                namedPicture: { try self.sculptNamedPicture($0, for: name, sculpt: sculpt) },
                at: place
            )
            let ray = resolved.view.ray(through: resolved.uvs[0])
            return sculpt.castRay(from: ray.origin, direction: ray.direction, frontOnly: true, hiding: game.sculptNotes(name).hiddenGroups)
        default: throw Fault("\(place): a point is one of: \(accepted)")
        }
        guard abs(near.x) <= 1e6, abs(near.y) <= 1e6, abs(near.z) <= 1e6, let hit = sculpt.closest(to: near) else { throw Fault("\(place) must be finite and within ±1000000 meters") }
        return .hit(hit)
    }

    /// The surface point a JSON point stands for: the nearest to [x,y,z], a landmark, or what a pixel of a picture shows.
    func sculptHit(_ value: JSON, on sculpt: Sculpt, name: String, notes: SculptNotes, at place: String) throws -> Sculpt.Hit {
        switch try sculptRayHit(value, on: sculpt, name: name, notes: notes, at: place) {
        case .hit(let hit): return hit
        case .miss(let reason, let nearest, let distance):
            throw sculptMissFault(for: value, at: place, reason: reason, nearest: nearest, distance: distance)
        }
    }

    /// A point in space: [x,y,z] as given, or the surface point of a landmark or a pixel.
    func sculptPoint(_ value: JSON, on sculpt: Sculpt, name: String, notes: SculptNotes, at place: String) throws -> V3 {
        if case .array = value { return try value.vector(place) }
        return try sculptHit(value, on: sculpt, name: name, notes: notes, at: place).position
    }

    /// `fields` with the points under `keys` written out as [x,y,z].
    func sculptPoints(in fields: [String: JSON], _ keys: [String], on sculpt: Sculpt, name: String, notes: SculptNotes,
                              at place: String) throws -> [String: JSON] {
        var fields = fields
        for key in keys {
            guard let value = fields[key] else { continue }
            if case .array = value { continue }
            let p = try sculptPoint(value, on: sculpt, name: name, notes: notes, at: "\(place).\(key)")
            fields[key] = .array([p.x, p.y, p.z].map { .real(Double($0)) })
        }
        return fields
    }

    private func sculptPath(_ value: JSON, for name: String, sculpt: Sculpt, notes: SculptNotes, sharedSheet: JSON?, at place: String) throws -> (path: BrushPath, misses: [SculptMissReport]) {
        guard case .object(var fields) = value else { throw Fault("\(place) must be an object") }
        var misses: [SculptMissReport] = []
        if case .array(let points)? = fields["points"] {
            var kept: [JSON] = [], keptIndices: [Int] = []
            var firstFault: Fault?
            for (i, point) in points.enumerated() {
                if case .array = point {
                    kept.append(point)
                    keptIndices.append(i)
                    continue
                }
                let entryPlace = "\(place).points[\(i)]"
                switch try sculptRayHit(point, on: sculpt, name: name, notes: notes, sharedSheet: sharedSheet, at: entryPlace) {
                case .hit(let hit):
                    let p = hit.position
                    kept.append(.array([p.x, p.y, p.z].map { .real(Double($0)) }))
                    keptIndices.append(i)
                case .miss(let reason, let nearest, let distance):
                    misses.append(SculptMissReport(index: i, reason: reason.rawValue, nearest: nearest, distance: distance))
                    if firstFault == nil { firstFault = sculptMissFault(for: point, at: entryPlace, reason: reason, nearest: nearest, distance: distance) }
                }
            }
            if !points.isEmpty && kept.isEmpty, let firstFault { throw firstFault }
            if !misses.isEmpty {
                fields["points"] = .array(kept)
                for key in ["pressure", "tilt", "rotation"] {
                    if case .array(let arr)? = fields[key], arr.count == points.count {
                        fields[key] = .array(keptIndices.map { arr[$0] })
                    }
                }
            } else {
                fields["points"] = .array(kept)
            }
        }
        let hasPicture = fields["pixels"] != nil || fields["uv"] != nil || fields["imagePixels"] != nil
        let rawView = fields.removeValue(forKey: "view")
        let rawPreview = fields.removeValue(forKey: "preview")
        let rawSheet = fields.removeValue(forKey: "sheet")
        let rawPicture = fields.removeValue(forKey: "picture")
        var resolved: (uvs: [V2], view: InspectionView)?
        if hasPicture {
            guard fields["points"] == nil else { throw Fault("\(place): pass exactly one of: \(BrushPath.acceptedForms)") }
            let uv = try decodeVector2Array(fields.removeValue(forKey: "uv"), at: place + ".uv")
            let imagePixels = try decodeVector2Array(fields.removeValue(forKey: "imagePixels"), at: place + ".imagePixels")
            let pixels = try decodeVector2Array(fields.removeValue(forKey: "pixels"), at: place + ".pixels")
            let chosenSheet = rawSheet ?? (rawView == nil && rawPreview == nil ? sharedSheet : nil)
            resolved = try resolvePictureCoordinates(
                uv: uv, imagePixels: imagePixels, pixels: pixels,
                sheet: chosenSheet, picture: rawPicture, view: rawView, preview: rawPreview,
                defaultSheet: sculptDesk.pictures[name],
                namedPicture: { try self.sculptNamedPicture($0, for: name, sculpt: sculpt) },
                at: place
            )
            fields["uv"] = .array(resolved!.uvs.map { .array([.real(Double($0.x)), .real(Double($0.y))]) })
        } else if rawPreview != nil || rawView != nil || rawSheet != nil || rawPicture != nil {
            throw Fault("\(place): preview, view, sheet and picture say where picture coordinates were read from; points need none of them")
        }
        var path = try decodeSculpt(BrushPath.self, .object(fields), at: place)
        path.view = resolved?.view
        do { try path.validate() } catch let error as ModelingError { throw Fault("\(place): \(error.description)") }
        if let uvs = path.resolvedUVs(), let view = path.view {
            let hidden = game.sculptNotes(name).hiddenGroups
            for (i, pixel) in uvs.enumerated() {
                let ray = view.ray(through: pixel)
                if case .miss(let reason, let nearest, let distance) = sculpt.castRay(from: ray.origin, direction: ray.direction, frontOnly: true, hiding: hidden) {
                    misses.append(SculptMissReport(index: i, reason: reason.rawValue, nearest: nearest, distance: distance))
                }
            }
        }
        return (path, misses)
    }

    // MARK: Reports

    /// The common part of a report for `sculpt`, what differs from `start`, and the picture `preview` asks for.
    func sculptReport(_ name: String, _ sculpt: Sculpt, since start: Sculpt?, notes: SculptNotes, _ a: Arguments,
                      renderer: AgentRenderer,
                      materials: [(material: Material, name: String?)]? = nil) throws -> SculptReport {
        var report = SculptReport(name: name)
        let facts = sculpt.statistics()
        if !notes.hiddenGroups.isEmpty { report.hiddenGroups = notes.hiddenGroups.sorted() }
        (report.vertices, report.faces, report.low, report.high, report.meanEdge) = (facts.vertices, facts.faces, facts.low, facts.high, facts.meanEdge)
        if let start {
            if let motion = sculpt.motion(since: start) {
                (report.moved, report.largest, report.mean) = (motion.moved, motion.largest, motion.mean)
                (report.changedLow, report.changedHigh) = (motion.low, motion.high)
                if motion.masks > 0 { report.maskChanged = motion.masks }
                if motion.groups > 0 { report.groupsChanged = motion.groups }
            } else {
                report.rebuilt = true
            }
        }
        if let preview = a.fields["preview"] {
            report.preview = try sculptPreview(preview, name: name, sculpt: sculpt, before: start, notes: notes, renderer: renderer,
                                               materials: materials)
        }
        return report
    }

    func requireTopologyCheckpoint(_ name: String, _ a: Arguments) throws {
        guard game.multires(name) != nil else {
            if a.fields["topologyCheckpoint"] != nil { throw Fault("topologyCheckpoint needs a multires sculpt") }
            return
        }
        guard let label = try a.optionalString("topologyCheckpoint") else {
            throw Fault("Sculpt \(name) has subdivision levels. Supply a new topologyCheckpoint name to keep all levels and rebuild the active level as a plain sculpt.")
        }
        try Sculpt.validateCheckpointName(label)
        guard !game.sculptCheckpointNames(name).contains(label) else { throw Fault("Checkpoint \(label) already exists") }
    }

    /// Put an edited sculpt into the scene, unless only previewing, record it for undo, and report.
    /// The picture is drawn first, so a preview that is refused leaves the sculpt alone.
    func settleSculpt(_ name: String, from start: Sculpt, to next: Sculpt, label: String, strokes: Int = 0, hidden: Set<Int32>? = nil, _ a: Arguments,
                      renderer: AgentRenderer) throws -> SculptReport {
        let history = try sculptHistory(name), before = game.sculptNotes(name)
        var notes = before
        notes.strokes += strokes
        if let hidden { notes.hiddenGroups = hidden }
        // A rebuilt surface has new vertices: landmarks go to the nearest points, as the scene will put them.
        if next.motion(since: start) == nil { notes = notes.moved(from: start, to: next) }
        var report = try sculptReport(name, next, since: start, notes: notes, a, renderer: renderer)
        report.topologyCheckpoint = try a.optionalString("topologyCheckpoint")
        if try a.bool("previewOnly", default: false) {
            report.previewOnly = true
            return report
        }
        let hierarchy = game.multires(name)
        if hierarchy != nil, let checkpoint = report.topologyCheckpoint {
            try game.setTopologyEdit(next, named: name, checkpoint: checkpoint)
        } else {
            try game.setSculpt(next, named: name)
        }
        try game.setSculptNotes(notes, for: name)
        recordSculpt(name, label: label, before: start, notesBefore: before, history: history,
                     multiresBefore: hierarchy, multiresAfter: game.multires(name))
        if let recorded = sculptDesk.histories[name] { report.history(recorded) }
        frame = nil
        return report
    }

    // MARK: Making

    func sculptDestination(_ key: String, _ a: Arguments) throws -> String {
        guard game.meridianAssets[key] == nil, game.shapes[key] == nil, game.mesh(key) == nil else {
            throw Fault("An asset named \(key) already exists. Choose another name for the sculpt")
        }
        let path = try expanded(a.string("path", default: "@models/" + key + ".sculpt"))
        _ = try SceneAsset.resolve(path, root: root)
        return path
    }

    private func sculptCreate(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), path = try sculptDestination(name, a), levels = try a.integer("subdivide", default: 0)
        let given = ["shape", "mesh", "model", "sculpt", "form"].filter { a.fields[$0] != nil }
        guard given.count == 1 else { throw Fault("Give what the sculpt starts from: one of shape, mesh, model, sculpt or form") }
        let formOnly = ["detail", "resolution", "triangleBudget", "lower", "upper", "sharpAngle", "seed", "minimumShell", "tidy", "thin"]
        if given[0] != "form", let stray = formOnly.first(where: { a.fields[$0] != nil }) { throw Fault("\(stray) describes a form; this sculpt starts from a \(given[0])") }
        if given[0] != "model", a.fields["part"] != nil { throw Fault("part chooses a part of model") }
        let source: SculptSource
        switch given[0] {
        case "shape": source = .shape(try a.string("shape"))
        case "mesh": source = .mesh(try a.string("mesh"))
        case "sculpt": source = .sculpt(try a.string("sculpt"))
        case "model":
            let part = try a.fields["part"].map { try decodeSculpt(ModelPartReference.self, $0, at: "part") }
            source = .model(try a.string("model"), part: part)
        default:
            let built = try formRecipe(a).build(texture: { [game] in game.texture($0) })
            source = .polygons(try Sculpt.build(built.parts.map { ($0.mesh, 0) }).polyMesh())
        }
        // Build in a copy of the scene, so that only previewing adds nothing.
        let trial = try a.bool("previewOnly", default: false) ? game.fork() : game
        let sculpt = try trial.createSculpt(name, from: source, subdivide: levels, path: path)
        var report = try sculptReport(name, sculpt, since: nil, notes: trial.sculptNotes(name), a, renderer: renderer,
                                      materials: trial.sculptMaterials(name))
        (report.path, report.source) = (path, given[0])
        if trial !== game {
            report.previewOnly = true
            sculptDesk.pictures[name] = nil
            return report
        }
        sculptDesk.histories[name] = nil
        return changed(report)
    }

    private func sculptExtract(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let from = try a.string("name"), name = try a.string("as"), sculpt = try sculptNamed(from)
        let path = try sculptDestination(name, a), thickness = try a.float("thickness", default: 0)
        guard thickness.isFinite, abs(thickness) <= 1_000_000 else { throw Fault("thickness must be within ±1000000 m") }
        let piece = try sculpt.extractMask(thickness: thickness)
        let trial = try a.bool("previewOnly", default: false) ? game.fork() : game
        let made = try trial.createSculpt(name, from: .polygons(piece), subdivide: a.integer("subdivide", default: 0), path: path)
        trial.copySculptMaterials(from: from, to: name)
        var report = try sculptReport(name, made, since: nil, notes: SculptNotes(), a, renderer: renderer,
                                      materials: trial.sculptMaterials(name))
        (report.path, report.source) = (path, from)
        if trial !== game {
            report.previewOnly = true
            sculptDesk.pictures[name] = nil
            return report
        }
        sculptDesk.histories[name] = nil
        return changed(report)
    }

    // MARK: Strokes

    /// One requested stroke as the strokes the engine takes: one per run of its path on the surface.
    private func sculptPieces(_ value: JSON, at place: String, shared: JSON?, sharedDetail: JSON?, sharedSheet: JSON?, name: String, sculpt: Sculpt,
                              notes: SculptNotes) throws -> (pieces: [SculptStroke], misses: [SculptMissReport]) {
        guard case .object(var fields) = value else { throw Fault("\(place) must be an object") }
        let pathValue = fields.removeValue(forKey: "path"), move = fields.removeValue(forKey: "move"), pull = fields.removeValue(forKey: "pull")
        let pressureCurve = fields.removeValue(forKey: "pressureCurve")
        if fields["detail"] == nil, let sharedDetail { fields["detail"] = sharedDetail }
        guard case .object(var geometry) = fields["stroke"] ?? .object([:]) else { throw Fault("\(place).stroke must be an object") }
        if geometry["symmetry"] == nil, let shared { geometry["symmetry"] = shared }
        // With move or pull the surface under the point goes that far, unless a strength says otherwise.
        if move != nil || pull != nil, geometry["strength"] == nil { geometry["strength"] = .real(1) }
        if case .object(let mirror)? = geometry["symmetry"] {
            geometry["symmetry"] = .object(try sculptPoints(in: mirror, ["pivot"], on: sculpt, name: name, notes: notes, at: "\(place).stroke.symmetry"))
        }
        let fraction = geometry.removeValue(forKey: "pictureRadius")
        var path: BrushPath?
        var pathMisses: [SculptMissReport] = []
        if let pathValue {
            guard geometry["samples"] == nil else { throw Fault("\(place): give path or stroke.samples, one of them") }
            (path, pathMisses) = try sculptPath(pathValue, for: name, sculpt: sculpt, notes: notes, sharedSheet: sharedSheet, at: "\(place).path")
        } else if geometry["samples"] == nil {
            throw Fault("\(place): give a path with one of: \(BrushPath.acceptedForms)")
        }
        var radius: Float?
        if let fraction {
            guard geometry["radius"] == nil else { throw Fault("\(place).stroke: give radius or pictureRadius, one of them") }
            guard let share = fraction.number, (0.001...1).contains(share) else {
                throw Fault("\(place).stroke: pictureRadius must be 0.001...1 of the picture's height")
            }
            guard let path, let pixels = path.resolvedUVs(), let view = path.view else {
                throw Fault("\(place).stroke: pictureRadius needs a picture path (uv, imagePixels or pixels); with points give radius in metres")
            }
            // The size of the picture at the depth where the path first meets the surface.
            let camera = view.camera
            let hidden = game.sculptNotes(name).hiddenGroups
            let depth = pixels.lazy.compactMap { pixel -> Float? in
                let ray = view.ray(through: pixel)
                return sculpt.raycast(from: ray.origin, direction: ray.direction, frontOnly: true, hiding: hidden).map { dot($0.position - ray.origin, camera.forward) }
            }.first
            guard let depth else { throw Fault("\(place): the path does not meet the surface") }
            radius = Float(share) * 2 * tanf(camera.fovY * 0.5) * depth
            geometry["radius"] = .real(1)
        }
        guard geometry["radius"] != nil else { throw Fault("\(place).stroke: give radius in metres, or pictureRadius as a fraction of the picture's height") }
        fields["stroke"] = .object(geometry)
        var stroke = try decodeSculpt(SculptStroke.self, .object(fields), at: place)
        if let radius { stroke.stroke.radius = radius }
        var pieces: [SculptStroke]
        do {
            try stroke.validate()
            if let path {
                let surface = VisibleBrushSurface(sculpt: sculpt, hiding: game.sculptNotes(name).hiddenGroups)
                if stroke.brush.followsPointer {
                    var samples = try path.dragSamples(on: surface)
                    if move != nil || pull != nil {
                        guard samples.count == 1, (move == nil) != (pull == nil) else {
                            throw Fault("\(place): move or pull, one of them, carries a path of one point")
                        }
                        let first = samples[0], normal = first.normal ?? sculpt.closest(to: first.position)?.normal ?? .zero
                        var offset = normal
                        if let move { offset = try move.vector("\(place).move") }
                        else if let metres = pull?.number, metres.isFinite { offset = normal * Float(metres) }
                        else { throw Fault("\(place).pull must be a number of metres") }
                        samples.append(BrushSample(first.position + offset, normal: first.normal, pressure: first.pressure, tilt: first.tilt, rotation: first.rotation))
                    }
                    guard samples.count >= 2 else {
                        throw Fault("\(place): \(stroke.brush.rawValue) drags the surface: give a path of two or more points, or one point with move or pull")
                    }
                    stroke.stroke.samples = samples
                    pieces = [stroke]
                } else {
                    guard move == nil, pull == nil else { throw Fault("\(place): move and pull are for the brushes that drag: grab, elastic, snakeHook, thumb and twist") }
                    pieces = try path.samples(on: surface, step: stroke.stroke.radius * 0.25).map { run in
                        var piece = stroke
                        piece.stroke.samples = run
                        return piece
                    }
                }
            } else {
                guard move == nil, pull == nil else { throw Fault("\(place): move and pull go with a path") }
                pieces = [stroke]
            }
            try applyPressureCurve(&pieces, from: pressureCurve, at: place)
            for piece in pieces { try piece.validate() }
        } catch let error as ModelingError {
            throw Fault("\(place) (\(stroke.brush.rawValue)): \(error.description)")
        }
        return (pieces, pathMisses)
    }

    private func sculptStrokes(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), target = try prepareSculptTarget(name, a), start = target.start, notes = game.sculptNotes(name)
        let requests = try a.array("strokes")
        guard (1...256).contains(requests.count) else { throw Fault("strokes takes 1...256 strokes a call") }
        if let shared = a.fields["symmetry"] { guard case .object = shared else { throw Fault("symmetry must be an object such as {mirror: [\"x\"]}") } }
        if let sharedDetail = a.fields["detail"] { guard case .object = sharedDetail else { throw Fault("detail must be an object such as {size: 0.01}") } }
        var convertsTopology = false
        var sculpt = start, reports: [SculptStrokeReport] = [], laid = 0
        var edge = start.statistics().meanEdge
        for (i, request) in requests.enumerated() {
            let place = "strokes[\(i)]"
            var (pieces, pathMisses) = try sculptPieces(request, at: place, shared: a.fields["symmetry"], sharedDetail: a.fields["detail"],
                                                        sharedSheet: a.fields["sheet"], name: name, sculpt: sculpt, notes: notes)
            if target.multiresBefore != nil, pieces.contains(where: { $0.detail != nil || $0.brush == .simplify }) {
                try requireTopologyCheckpoint(name, a)
                convertsTopology = true
            }
            let visibility = sculptVisibleGroups(for: name, on: sculpt)
            if !visibility.allHidden, let visible = visibility.groups {
                for k in pieces.indices where pieces[k].groups == nil { pieces[k].groups = visible }
            }
            var alphas: [String: Texture2D] = [:]
            for key in Set(pieces.compactMap { $0.alpha?.texture }) {
                guard let texture = game.texture(key) else { throw Fault("\(place): no texture named \(key) for alpha") }
                alphas[key] = texture
            }
            let before = sculpt, brush = pieces[0].brush, radius = pieces[0].stroke.radius
            var entryQuads = 0, entryUVs = false
            do {
                var copy = sculpt
                for piece in pieces where !visibility.allHidden || piece.groups != nil {
                    let session = try SculptSession(copy, stroke: piece, alphas: alphas)
                    _ = session.finish()
                    if let entry = session.dynamicEntry, !entry.alreadyEnabled {
                        entryQuads += entry.quadsSplit
                        entryUVs = entryUVs || entry.uvsDropped
                    }
                    copy = session.sculpt
                }
                sculpt = copy
            } catch let error as ModelingError { throw Fault("\(place) (\(brush.rawValue)): \(error.description)") }
            let sampleCount = pieces.reduce(0) { $0 + $1.stroke.samples.count }
            var report: SculptStrokeReport
            if let motion = sculpt.motion(since: before) {
                report = SculptStrokeReport(index: i, brush: brush.rawValue, radius: radius, radiusInEdges: edge > 0 ? radius / edge : 0,
                                            runs: pieces.count > 1 ? pieces.count : nil, samples: sampleCount,
                                            moved: motion.moved, largest: motion.largest, mean: motion.mean, changedLow: motion.low,
                                            changedHigh: motion.high, maskChanged: motion.masks > 0 ? motion.masks : nil,
                                            groupsChanged: motion.groups > 0 ? motion.groups : nil)
                if pieces[0].detail == nil {
                    if motion.moved == 0, motion.masks == 0, motion.groups == 0 {
                        report.hint = radius < 1.5 * edge ? "Nothing changed: the radius is under 1.5 mean edges (\(edge) m), so few vertices are in reach. Use a larger brush or a finer sculpt"
                                                         : "Nothing changed: the surface under the stroke is masked, in another face group, or already where this brush puts it"
                    } else if radius < 2 * edge {
                        report.hint = "The radius is under 2 mean edges (\(edge) m): the stroke will look faceted. Use a larger brush, or subdivide or remesh finer"
                    }
                }
            } else {
                let dv = sculpt.vertexCount - before.vertexCount, df = sculpt.faceCount - before.faceCount
                report = SculptStrokeReport(index: i, brush: brush.rawValue, radius: radius, radiusInEdges: edge > 0 ? radius / edge : 0,
                                            runs: pieces.count > 1 ? pieces.count : nil, samples: sampleCount,
                                            moved: abs(dv), largest: 0, mean: 0, topologyChanged: true,
                                            verticesDelta: dv, facesDelta: df,
                                            quadsSplit: entryQuads > 0 ? entryQuads : nil,
                                            uvsDropped: entryUVs ? true : nil)
                edge = sculpt.statistics().meanEdge
            }
            if !pathMisses.isEmpty { report.misses = pathMisses }
            reports.append(report)
            laid += 1
        }
        var report = convertsTopology
            ? try settleSculpt(name, from: sculptNamed(name), to: sculpt, label: "sculptStrokes", strokes: laid, a, renderer: renderer)
            : try settleSculptTarget(name, target: target, to: sculpt, label: "sculptStrokes", strokes: laid, a, renderer: renderer)
        if sculpt.isDynamicTopology { report.dynamicTopology = true }
        report.strokes = reports
        return report
    }

    // MARK: Whole-surface edits

    private func sculptEdit(_ op: String, _ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), target = try prepareSculptTarget(name, a), start = target.start, notes = game.sculptNotes(name)
        let key = ["sculptFilter": "filter", "sculptMask": "mask", "sculptGroups": "groups", "sculptTransform": "transform"][op]!
        guard case .object(let fields)? = a.fields[key] else { throw Fault("\(key) must be an object") }
        var sculpt = start, missed: [SculptMissReport] = []
        let visibility = sculptVisibleGroups(for: name, on: start)
        do {
            switch op {
            case "sculptFilter":
                var filter = try decodeSculpt(SculptFilter.self, .object(fields), at: key)
                if filter.groups == nil {
                    guard !visibility.allHidden else { break }
                    filter.groups = visibility.groups
                }
                try sculpt.apply(filter)
            case "sculptMask":
                let resolved = try resolveSculptMask(fields, on: start, name: name, notes: notes, sharedSheet: a.fields["sheet"], at: key)
                missed = resolved.missed
                try sculpt.apply(resolved.mask)
            default:
                let placed = try sculptPoints(in: fields, ["pivot"], on: start, name: name, notes: notes, at: key)
                var transform = try decodeSculpt(SculptTransform.self, .object(placed), at: key)
                if transform.groups == nil {
                    guard !visibility.allHidden else { break }
                    transform.groups = visibility.groups
                }
                try sculpt.apply(transform)
            }
        } catch let error as ModelingError {
            throw Fault("\(key): \(error.description)")
        }
        var report = try settleSculptTarget(name, target: target, to: sculpt, label: op, a, renderer: renderer)
        if !missed.isEmpty { report.missed = missed }
        return report
    }

    // MARK: New skins

    private func sculptSymmetry(_ a: Arguments) throws -> String? {
        guard a.fields["symmetry"] != nil else { return nil }
        let axis = try a.string("symmetry")
        guard ["x", "y", "z"].contains(axis) else { throw Fault("Unknown symmetry \(axis). Use one of: x, y, z") }
        return axis
    }

    private var sculptThreads: Int { min(64, max(1, ProcessInfo.processInfo.activeProcessorCount)) }

    private func sculptForm(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), start = try sculptNamed(name)
        try requireTopologyCheckpoint(name, a)
        let modeName = try a.string("mode", default: "add")
        guard let mode = SculptFormMode(rawValue: modeName) else {
            let allowed = SculptFormMode.allCases.map(\.rawValue).joined(separator: ", ")
            throw Fault("Unknown mode \(modeName). Use one of: \(allowed)")
        }
        var options = VoxelRemeshOptions(project: 1, smooth: try a.integer("smooth", default: 0), symmetry: try sculptSymmetry(a), threads: sculptThreads)
        let size = try a.float("size", default: start.steadyVoxelSize)
        guard size > 0 else { throw Fault("size must be above 0 metres") }
        options.size = size
        if a.fields["sharpAngle"] != nil {
            let degrees = try a.float("sharpAngle", default: 0)
            guard (0...180).contains(degrees) else { throw Fault("sharpAngle must be within 0...180 degrees") }
            options.sharpAngle = degrees * .pi / 180
        }
        let group: Int32? = try a.fields["group"].map { _ in Int32(clamping: try a.integer("group", default: 0)) }
        let formMeshes = try sculptFormMeshes(a, detail: size)
        let blend = try a.float("blend", default: 0)
        guard blend.isFinite, blend >= 0 else { throw Fault("blend must be 0 or more metres") }
        let made = try start.combined(with: formMeshes, mode, options, group: group, blend: blend)
        var report = try settleSculpt(name, from: start, to: made.sculpt, label: "sculptForm", a, renderer: renderer)
        (report.voxel, report.cells, report.formFaces, report.formGroup) = (made.size, made.cells, made.formFaces, made.formGroup)
        return report
    }

    private func sculptRemesh(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), start = try sculptNamed(name), symmetry = try sculptSymmetry(a)
        try requireTopologyCheckpoint(name, a)
        let quads = a.fields["quads"] != nil || a.fields["edgeLength"] != nil
        let rebuildFields = ["size", "resolution", "faces", "project", "smooth", "adaptivity", "quads", "edgeLength", "adaptive", "sharpAngle", "symmetry"]
        if a.fields["subdivide"] != nil, rebuildFields.allSatisfy({ a.fields[$0] == nil }) {
            let levels = try a.integer("subdivide", default: 1)
            guard (1...6).contains(levels) else { throw Fault("subdivide must be 1...6 levels") }
            return try settleSculpt(name, from: start, to: start.subdivided(levels: levels), label: "sculptRemesh", a, renderer: renderer)
        }
        let voxelOnly = ["size", "resolution", "faces", "project", "smooth", "adaptivity"], quadOnly = ["adaptive"]
        if let stray = (quads ? voxelOnly : quadOnly).first(where: { a.fields[$0] != nil }) {
            throw Fault(quads ? "\(stray) belongs to a voxel remesh; quads and edgeLength ask for a retopology" : "\(stray) belongs to a retopology; give quads or edgeLength with it")
        }
        var degrees: Float?
        if a.fields["sharpAngle"] != nil {
            degrees = try a.float("sharpAngle", default: 0)
            guard (0...180).contains(degrees!) else { throw Fault("sharpAngle must be within 0...180 degrees") }
        }
        let made: SculptRebuild
        if quads {
            var options = QuadRemeshOptions(adaptive: try a.float("adaptive", default: 0), symmetry: symmetry)
            if a.fields["quads"] != nil { options.quads = try a.integer("quads", default: 0) }
            if a.fields["edgeLength"] != nil { options.edgeLength = try a.float("edgeLength", default: 0) }
            guard (options.quads == nil) != (options.edgeLength == nil) else { throw Fault("Give quads or edgeLength, one of them") }
            if let degrees {
                guard degrees >= 3 else { throw Fault("sharpAngle must be 3...180 degrees for a retopology") }
                options.sharpAngle = degrees * .pi / 180
            }
            made = try start.quadRemeshed(options)
        } else {
            var options = VoxelRemeshOptions(project: try a.float("project", default: 1), smooth: try a.integer("smooth", default: 0),
                                             adaptivity: try a.float("adaptivity", default: 0), symmetry: symmetry, threads: sculptThreads)
            if a.fields["size"] != nil { options.size = try a.float("size", default: 0) }
            if a.fields["resolution"] != nil { options.resolution = try a.integer("resolution", default: 0) }
            if a.fields["faces"] != nil { options.faces = try a.integer("faces", default: 0) }
            if let degrees { options.sharpAngle = degrees * .pi / 180 }
            made = try start.voxelRemeshed(options)
        }
        let rebuilt = try made.sculpt.subdivided(levels: a.integer("subdivide", default: 0))
        var report = try settleSculpt(name, from: start, to: rebuilt, label: "sculptRemesh", a, renderer: renderer)
        (report.voxel, report.cells, report.retopology) = (made.size, made.cells, made.quads)
        return report
    }
}
