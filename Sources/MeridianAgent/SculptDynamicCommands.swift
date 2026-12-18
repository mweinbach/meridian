import Foundation
import Meridian

extension Catalog {
    static let sculptDynamicCommands: [String: Operation] = [
        "sculptDynamicTopology": Operation("Turn triangle-only dynamic topology mode on or off for a sculpt. Turning it on splits any quads symmetrically into triangles and drops UVs, reporting quadsSplit and uvsDropped. Turning it off compacts the surface back into a fixed-topology sculpt.", required: ["name", "enabled"], [
            "name": "sculpt",
            "enabled": "true to enter dynamic topology mode, false to compact back to a plain sculpt",
            "symmetry": "optional symmetry object {mirror: [\"x\"], pivot} to preserve when splitting quads on entry",
            "preview": "a picture of the result: {views, yaw, pitch, target, zoom, width, height, shading, matcap, cavity, wireframe, flat, grid, difference, show, landmarks, exposure, png}",
            "previewOnly": "do everything, report it and draw the preview, but leave the sculpt as it was",
        ]),
        "sculptDetailFlood": Operation("Bring the whole sculpt (or selected face groups, respecting masks) to one target triangle edge length in metres. Enters dynamic topology automatically if needed (splitting quads and dropping UVs).", required: ["name", "size"], [
            "name": "sculpt",
            "size": "target edge length in metres, 0.000001...1000000",
            "mode": "refine, coarsen or both (default)",
            "collapseRatio": "collapse edges shorter than size * collapseRatio, 0.1...0.49 (default 0.4)",
            "passes": "refinement/coarsening rounds, 1...16 (default 4)",
            "symmetry": "optional symmetry object {mirror: [\"x\"], radial, axis, pivot}",
            "groups": "optional array of face group numbers to limit the flood to",
            "holdBorders": "keep open border vertices and edges in place",
            "preview": "a picture of the result: {views, yaw, pitch, target, zoom, width, height, shading, matcap, cavity, wireframe, flat, grid, difference, show, landmarks, exposure, png}",
            "previewOnly": "do everything, report it and draw the preview, but leave the sculpt as it was",
        ]),
        "sculptTrim": Operation("Cut a closed sculpt with a box or lasso outline swept along the view direction and close the cut with exact boolean geometry. Keeps masks (interpolated), face groups and parts; assigns the cut cap its own face group.", required: ["name"], [
            "name": "sculpt",
            "outline": "3...4096 corners [[u,v],...] in [0,0] top-left to [1,1] bottom-right of the picture. Give outline or box",
            "box": "two opposite corners [[u0,v0],[u1,v1]] in [0,0]...[1,1]. Give outline or box",
            "view": "picture name (front, right, or a name from the last preview) or a full InspectionView object. Give view or lens",
            "lens": "object-space SculptLens {eye, forward, up, fovY, aspect}. Give view or lens",
            "mode": "remove (default, cuts inside away) or keep (keeps only inside)",
            "orthographic": "true sweeps parallel to the view forward direction for an exact flat cut; false (default) sweeps along the perspective frustum",
            "detail": "optional target edge length in metres (0.000001...1000000) to retriangulate the cut cap",
            "group": "optional face group number for the cut cap (0...1048575); default one above the highest in use",
            "preview": "a picture of the result: {views, yaw, pitch, target, zoom, width, height, shading, matcap, cavity, wireframe, flat, grid, difference, show, landmarks, exposure, png}",
            "previewOnly": "do everything, report it and draw the preview, but leave the sculpt as it was",
        ]),
    ]

    static func sculptDynamicParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard sculptDynamicCommands[operation] != nil else { return nil }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        var shape: [String: JSON]
        switch name {
        case "enabled", "holdBorders", "orthographic", "previewOnly": shape = ["type": .string("boolean")]
        case "size", "detail": shape = number(1e-6, 1e6)
        case "collapseRatio": shape = number(0.1, 0.49)
        case "passes": shape = number(1, 16, integer: true)
        case "group": shape = number(0, 1_048_575, integer: true)
        case "mode" where operation == "sculptDetailFlood":
            shape = ["type": .string("string"), "enum": .array(SculptDetail.Mode.allCases.map { .string($0.rawValue) })]
        case "mode" where operation == "sculptTrim":
            shape = ["type": .string("string"), "enum": .array(SculptTrim.Mode.allCases.map { .string($0.rawValue) })]
        case "groups":
            shape = ["type": .string("array"), "items": .object(["type": .string("integer"), "minimum": .integer(0)])]
        case "outline":
            shape = ["type": .string("array"), "minItems": .integer(3), "maxItems": .integer(4096),
                     "items": .object(["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(2), "maxItems": .integer(2)])]
        case "box":
            shape = ["type": .string("array"), "minItems": .integer(2), "maxItems": .integer(2),
                     "items": .object(["type": .string("array"), "items": .object(["type": .string("number")]), "minItems": .integer(2), "maxItems": .integer(2)])]
        case "symmetry", "lens", "preview": shape = ["type": .string("object")]
        case "view": shape = [:]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

extension AgentSession {
    func sculptDynamicOperation(_ op: String, _ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name")
        guard game.multires(name) == nil else {
            throw Fault("Sculpt \(name) has subdivision levels, and \(op) rebuilds its faces. Export a level with multiresExport first, or reproject onto a new cage with multiresReproject")
        }
        switch op {
        case "sculptDynamicTopology": return try sculptDynamicTopology(a, renderer: renderer)
        case "sculptDetailFlood": return try sculptDetailFlood(a, renderer: renderer)
        default: return try sculptTrim(a, renderer: renderer)
        }
    }

    private func decodeSymmetry(_ value: JSON?, on sculpt: Sculpt, name: String, notes: SculptNotes, at place: String) throws -> BrushSymmetry {
        guard let value else { return .none }
        guard case .object(var fields) = value else { throw Fault("\(place) must be an object such as {mirror: [\"x\"]}") }
        if let pivot = fields["pivot"] {
            if case .array = pivot {} else {
                let p = try sculptPoint(pivot, on: sculpt, name: name, notes: notes, at: "\(place).pivot")
                fields["pivot"] = .array([p.x, p.y, p.z].map { .real(Double($0)) })
            }
        }
        return try decodeSculpt(BrushSymmetry.self, .object(fields), at: place)
    }

    private func sculptDynamicTopology(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), start = try sculptNamed(name), notes = game.sculptNotes(name)
        guard a.fields["enabled"] != nil else { throw Fault("enabled is required") }
        let enabled = try a.bool("enabled", default: false)
        var sculpt = start
        var quadsSplit: Int?, uvsDropped: Bool?
        if enabled {
            let symmetry = try decodeSymmetry(a.fields["symmetry"], on: start, name: name, notes: notes, at: "symmetry")
            let entry = try sculpt.enableDynamicTopology(symmetry: symmetry)
            if !entry.alreadyEnabled {
                quadsSplit = entry.quadsSplit
                uvsDropped = entry.uvsDropped
            }
        } else {
            guard a.fields["symmetry"] == nil else { throw Fault("symmetry applies only when enabling dynamic topology") }
            _ = try sculpt.disableDynamicTopology()
        }
        var report = try settleSculpt(name, from: start, to: sculpt, label: "sculptDynamicTopology", a, renderer: renderer)
        report.dynamicTopology = sculpt.isDynamicTopology
        report.quadsSplit = quadsSplit
        report.uvsDropped = uvsDropped
        return report
    }

    private func sculptDetailFlood(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), start = try sculptNamed(name), notes = game.sculptNotes(name)
        guard a.fields["size"] != nil else { throw Fault("size is required") }
        let size = try a.float("size", default: 0)
        let modeName = try a.string("mode", default: "both")
        guard let mode = SculptDetail.Mode(rawValue: modeName) else {
            let allowed = SculptDetail.Mode.allCases.map(\.rawValue).joined(separator: ", ")
            throw Fault("Unknown mode \(modeName). Use one of: \(allowed)")
        }
        let collapseRatio = try a.float("collapseRatio", default: 0.4)
        let passes = try a.integer("passes", default: 4)
        let symmetry = try decodeSymmetry(a.fields["symmetry"], on: start, name: name, notes: notes, at: "symmetry")
        var groups: [Int32]?
        if let raw = a.fields["groups"] {
            guard case .array(let list) = raw else { throw Fault("groups must be an array of integers") }
            groups = try list.enumerated().map { i, v in
                guard case .integer(let n) = v else { throw Fault("groups[\(i)] must be an integer") }
                return Int32(clamping: n)
            }
        }
        let holdBorders = try a.bool("holdBorders", default: false)
        let flood = SculptDetailFlood(size: size, mode: mode, collapseRatio: collapseRatio, passes: passes,
                                      symmetry: symmetry, groups: groups, holdBorders: holdBorders)
        var sculpt = start
        var quadsSplit: Int?, uvsDropped: Bool?
        if !sculpt.isDynamicTopology {
            let entry = try sculpt.enableDynamicTopology(symmetry: symmetry)
            quadsSplit = entry.quadsSplit
            uvsDropped = entry.uvsDropped
        }
        _ = try sculpt.apply(flood)
        var report = try settleSculpt(name, from: start, to: sculpt, label: "sculptDetailFlood", a, renderer: renderer)
        report.dynamicTopology = sculpt.isDynamicTopology
        report.quadsSplit = quadsSplit
        report.uvsDropped = uvsDropped
        return report
    }

    private func sculptTrim(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), start = try sculptNamed(name)
        let hasOutline = a.fields["outline"] != nil, hasBox = a.fields["box"] != nil
        guard hasOutline != hasBox else { throw Fault("Give outline or box, one of them") }
        let outline: [V2]
        if let raw = a.fields["outline"] {
            guard case .array(let list) = raw else { throw Fault("outline must be an array of [u, v] pairs") }
            outline = try list.enumerated().map { try $1.vector("outline[\($0)]") }
        } else {
            guard case .array(let list)? = a.fields["box"], list.count == 2 else { throw Fault("box must be [[u0, v0], [u1, v1]]") }
            let p0: V2 = try list[0].vector("box[0]"), p1: V2 = try list[1].vector("box[1]")
            let lo = pointwiseMin(p0, p1), hi = pointwiseMax(p0, p1)
            outline = [lo, V2(hi.x, lo.y), hi, V2(lo.x, hi.y)]
        }
        let hasView = a.fields["view"] != nil, hasLens = a.fields["lens"] != nil
        guard hasView != hasLens else { throw Fault("Give view or lens, one of them") }
        var view: InspectionView?, lens: SculptLens?
        if let rawView = a.fields["view"] {
            switch rawView {
            case .string(let picture): view = try sculptView(named: picture, for: name, sculpt: start)
            case .object: view = try decodeSculpt(InspectionView.self, rawView, at: "view")
            default: throw Fault("view must be a picture name (such as front) or an InspectionView object")
            }
        } else if let rawLens = a.fields["lens"] {
            lens = try decodeSculpt(SculptLens.self, rawLens, at: "lens")
        }
        let modeName = try a.string("mode", default: "remove")
        guard let mode = SculptTrim.Mode(rawValue: modeName) else {
            let allowed = SculptTrim.Mode.allCases.map(\.rawValue).joined(separator: ", ")
            throw Fault("Unknown mode \(modeName). Use one of: \(allowed)")
        }
        let orthographic = try a.bool("orthographic", default: false)
        let detail: Float? = a.fields["detail"] != nil ? try a.float("detail", default: 0) : nil
        let group: Int32? = a.fields["group"] != nil ? Int32(clamping: try a.integer("group", default: 0)) : nil
        let trim = SculptTrim(outline: outline, lens: lens, view: view, mode: mode,
                              orthographic: orthographic, detail: detail, group: group)
        var sculpt = start
        _ = try sculpt.apply(trim)
        var report = try settleSculpt(name, from: start, to: sculpt, label: "sculptTrim", a, renderer: renderer)
        if sculpt.isDynamicTopology { report.dynamicTopology = true }
        return report
    }
}
