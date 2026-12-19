import Foundation
import Meridian

private struct SkeletonSummary: Encodable {
    let name: String
    let joints: Int
    let roots: [String]
    let bindings: [String]
}

private struct NamedSkeleton: Encodable {
    let name: String
    let joints: [SkeletonJoint]
    /// Rest joint positions in model space, in joint order.
    let heads: [V3]
    let bindings: [String]
}

struct JointTotal: Encodable {
    let joint: String
    let vertices: Int
    let total: Float
}

private struct BindingSummary: Encodable {
    let name: String
    let shape, skeleton: String
    let vertices: Int
    let skinning: String
    let joints: [JointTotal]
    let keys: [String]
    var report: AutoWeights.Report?
}

private struct KeySummary: Encodable {
    let name: String
    let vertices: Int
    let value: Float
    let minimum, maximum: Float
    let relativeTo: String?
    /// Largest displacement in meters at value 1.
    let reach: Float
}

private struct KeyListing: Encodable {
    let binding: String
    let keys: [KeySummary]
    var unmatched: Int?
}

private struct WeightReports: Encodable {
    let binding: String
    let edits: [WeightEdit.Report]
}

private struct Mirrored: Encodable { let skeleton: String; let joints: [String] }

extension AgentSession {
    func rigOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        do {
            switch op {
            case "skeleton": return try skeleton(a)
            case "editSkeleton": return try editSkeleton(a)
            case "bind": return try bind(a)
            case "weights": return try rigWeights(a)
            case "editWeights":
                let key = try a.string("binding"), values = try a.array("edits")
                guard values.count <= Catalog.maximumWeightEdits else { throw Fault("At most \(Catalog.maximumWeightEdits) edits") }
                let edits: [WeightEdit] = try values.enumerated().map { try Catalog.decodeRig($1, "weightEdit", at: "edits[\($0)]") }
                return changed(WeightReports(binding: key, edits: try game.editWeights(key, edits)))
            default: return try shapeKey(a)
            }
        } catch let error as ModelingError { throw Fault(error.description) }
    }

    private func users(of skeleton: String) -> [String] {
        game.bindings.keys.filter { game.bindings[$0]!.skeleton == skeleton }.sorted()
    }

    private func described(_ name: String) throws -> NamedSkeleton {
        guard let skeleton = game.skeletons[name] else { throw Fault("No skeleton named \(name)", code: "notFound") }
        return NamedSkeleton(name: name, joints: skeleton.joints, heads: skeleton.restPositions, bindings: users(of: name))
    }

    private func skeleton(_ a: Arguments) throws -> any Encodable {
        guard let name = try a.optionalString("name") else {
            return game.skeletons.keys.sorted().map { key in
                let joints = game.skeletons[key]!.joints
                return SkeletonSummary(name: key, joints: joints.count, roots: joints.filter { $0.parent == nil }.map(\.name),
                                       bindings: users(of: key))
            }
        }
        if let model = try a.optionalString("fromModel") {
            guard a.fields["skeleton"] == nil else { throw Fault("Give skeleton or fromModel, not both") }
            try game.setSkeleton(game.skeleton(ofModel: model), named: name)
            return changed(try described(name))
        }
        if let shape = try a.optionalString("fromShape") {
            guard a.fields["skeleton"] == nil else { throw Fault("Give skeleton or fromShape, not both") }
            try game.setSkeleton(game.skeleton(ofSkin: shape), named: name)
            return changed(try described(name))
        }
        guard let value = a.fields["skeleton"] else { return try described(name) }
        if value == .null {
            try game.setSkeleton(nil, named: name)
            return changed(["removed": name])
        }
        let skeleton: Skeleton = try Catalog.decodeRig(value, "skeletonValue", at: "skeleton")
        try game.setSkeleton(skeleton, named: name)
        return changed(try described(name))
    }

    private func axis(_ a: Arguments) throws -> Int {
        guard let i = ["x", "y", "z"].firstIndex(of: try a.string("axis", default: "x")) else { throw Fault("axis must be x, y or z") }
        return i
    }

    private func editSkeleton(_ a: Arguments) throws -> any Encodable {
        let key = try a.string("skeleton"), action = try a.string("action")
        func point(_ field: String) throws -> V3? { try a.fields[field].map { try $0.vector(field) } }
        func rotation() throws -> Quaternion? {
            if let value = a.fields["rotation"] {
                guard a.fields["turn"] == nil else { throw Fault("Give rotation or turn, not both") }
                let v: SIMD4<Double> = try value.vector("rotation")
                return Quaternion(x: v.x, y: v.y, z: v.z, w: v.w)
            }
            guard let turn: D3 = try a.fields["turn"].map({ try $0.vector("turn") }) else { return nil }
            return Quaternion(pitch: turn.y, yaw: turn.x, roll: turn.z)
        }
        // Tail and limit: absent keeps, null clears.
        func extras(_ joint: inout SkeletonJoint) throws {
            if let value = a.fields["tail"] { joint.tail = value == .null ? nil : try value.vector("tail") }
            if let value = a.fields["limit"] {
                joint.limit = value == .null ? nil : try Catalog.decodeRig(value, "skeletonLimit", at: "limit")
            }
        }
        let allowed: [String: Set<String>] = [
            "add": ["joint", "parent", "head", "position", "rotation", "turn", "scale", "tail", "limit"],
            "insert": ["joint", "above", "head"],
            "remove": ["joint"],
            "rename": ["joint", "to", "rewriteReferences"],
            "reparent": ["joint", "parent"],
            "move": ["joint", "head", "position", "rotation", "turn", "scale", "tail", "limit", "childrenFollow"],
            "mirror": ["joint", "axis"],
            "roll": ["joint", "angle", "childrenFollow"],
            "subdivide": ["joint", "to"],
            "symmetrize": ["axis", "side"]
        ]
        guard let takes = allowed[action] else { throw Fault("action must be one of \(allowed.keys.sorted().joined(separator: ", "))") }
        for field in a.fields.keys.sorted() where !["op", "id", "skeleton", "action"].contains(field) && !takes.contains(field) {
            throw Fault("\(action) does not take \(field)")
        }
        let parent: String? = a.fields["parent"] == .null ? nil : try a.optionalString("parent")
        var created: [String]?
        switch action {
        case "add":
            let joint = try a.string("joint")
            var added = SkeletonJoint(name: joint, parent: parent, position: try point("position") ?? .zero, rotation: try rotation(),
                                      scale: try point("scale"))
            try extras(&added)
            let head = try point("head")
            try game.editSkeleton(key) { try $0.add(added, head: head) }
        case "insert":
            let joint = try a.string("joint"), child = try a.string("above"), head = try point("head")
            try game.editSkeleton(key) { try $0.insert(joint, above: child, head: head) }
        case "remove": try game.removeJoint(try a.string("joint"), from: key)
        case "rename":
            let joint = try a.string("joint"), to = try a.string("to")
            let rewrite = try a.bool("rewriteReferences", default: true)
            try game.renameJoint(joint, to: to, in: key, rewriteReferences: rewrite)
        case "reparent":
            let joint = try a.string("joint")
            guard a.fields["parent"] != nil else { throw Fault("reparent needs parent, or null for a root") }
            try game.editSkeleton(key) { try $0.reparent(joint, to: parent) }
        case "move":
            let joint = try a.string("joint")
            let head = try point("head"), position = try point("position"), turn = try rotation(), scale = try point("scale")
            let follow = try a.bool("childrenFollow", default: false)
            try game.editSkeleton(key) { skeleton in
                try skeleton.move(joint, head: head, position: position, rotation: turn, scale: scale, childrenFollow: follow)
                guard let i = skeleton.index(of: joint) else { return }
                try extras(&skeleton.joints[i])
            }
        case "roll":
            let joint = try a.string("joint")
            guard a.fields["angle"] != nil else { throw Fault("roll needs angle in radians") }
            let angle = Double(try a.float("angle", default: 0))
            let follow = try a.bool("childrenFollow", default: false)
            try game.editSkeleton(key) { try $0.roll(joint, by: angle, childrenFollow: follow) }
        case "subdivide":
            let joint = try a.string("joint")
            let to = try a.optionalString("to")
            try game.editSkeleton(key) { _ = try $0.subdivide(joint, named: to) }
        case "symmetrize":
            let across = try axis(a)
            let sideRaw = try a.string("side", default: "positive")
            guard sideRaw == "positive" || sideRaw == "negative" else { throw Fault("side must be positive or negative") }
            let sign = sideRaw == "negative" ? -1 : 1
            try game.editSkeleton(key) { created = try $0.symmetrize(axis: across, side: sign) }
        default:
            let joint = try a.string("joint")
            let across = try axis(a)
            try game.editSkeleton(key) { created = try $0.mirror(joint, axis: across) }
        }
        if let created { return changed(Mirrored(skeleton: key, joints: created)) }
        return changed(try described(key))
    }

    private func summary(_ name: String, report: AutoWeights.Report? = nil) throws -> BindingSummary {
        guard let binding = game.bindings[name] else { throw Fault("No binding named \(name)", code: "notFound") }
        return BindingSummary(name: name, shape: binding.shape, skeleton: binding.skeleton, vertices: binding.vertices,
                              skinning: (binding.skinning ?? .linear).rawValue, joints: rigTotals(binding),
                              keys: (binding.keys ?? []).map(\.name), report: report)
    }

    func rigTotals(_ binding: SkinBinding) -> [JointTotal] {
        binding.weights.map { JointTotal(joint: $0.joint, vertices: $0.vertices.count, total: $0.weights.reduce(0, +)) }
    }

    private func bind(_ a: Arguments) throws -> any Encodable {
        guard let name = try a.optionalString("name") else { return try game.bindings.keys.sorted().map { try summary($0) } }
        let automatic = ["shape", "skeleton", "weights", "smoothing", "joints", "skinning"].filter { a.fields[$0] != nil }
        if let value = a.fields["binding"] {
            guard automatic.isEmpty else { throw Fault("binding replaces \(automatic.joined(separator: ", "))") }
            if value == .null {
                try game.setBinding(nil, named: name)
                return changed(["removed": name])
            }
            try game.setBinding(Catalog.decodeRig(value, "skinBinding", at: "binding"), named: name)
            return changed(try summary(name))
        }
        guard !automatic.isEmpty else { return try summary(name) }
        guard let method = AutoWeights.Method(rawValue: try a.string("weights", default: AutoWeights.Method.heat.rawValue)) else {
            throw Fault("weights must be one of \(AutoWeights.Method.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let skinning = try a.optionalString("skinning").map { raw -> SkinBinding.Skinning in
            guard let mode = SkinBinding.Skinning(rawValue: raw) else { throw Fault("skinning must be linear or dualQuaternion") }
            return mode
        }
        let auto = AutoWeights(method: method, smoothing: try a.integer("smoothing", default: 2),
                               joints: a.fields["joints"] == nil ? nil : try a.strings("joints"))
        let report = try game.bind(shape: a.string("shape"), to: a.string("skeleton"), as: name, weights: auto, skinning: skinning)
        return changed(try summary(name, report: report))
    }

    private func keys(_ key: String, unmatched: Int? = nil) throws -> KeyListing {
        guard let binding = game.bindings[key] else { throw Fault("No binding named \(key)", code: "notFound") }
        return KeyListing(binding: key, keys: (binding.keys ?? []).map { k in
            KeySummary(name: k.name, vertices: k.vertices.count, value: k.value ?? 0, minimum: k.range.lowerBound,
                       maximum: k.range.upperBound, relativeTo: k.relativeTo,
                       reach: k.offsets.map { ($0.x * $0.x + $0.y * $0.y + $0.z * $0.z).squareRoot() }.max() ?? 0)
        }, unmatched: unmatched)
    }

    private func shapeKey(_ a: Arguments) throws -> any Encodable {
        let key = try a.string("binding"), action = try a.string("action", default: "list")
        let allowed: [String: Set<String>] = [
            "list": [], "set": ["name", "edits", "from", "vertices", "offsets", "value", "relativeTo", "minimum", "maximum"],
            "duplicate": ["name", "as"],
            "remove": ["name"], "rename": ["name", "to"], "move": ["name", "index"], "mirror": ["name", "as", "axis"],
            "value": ["name", "value", "entity"]
        ]
        guard let takes = allowed[action] else { throw Fault("action must be one of \(allowed.keys.sorted().joined(separator: ", "))") }
        for field in a.fields.keys.sorted() where !["op", "id", "binding", "action"].contains(field) && !takes.contains(field) {
            throw Fault("\(action) does not take \(field)")
        }
        if action == "list" { return try keys(key) }
        let name = try a.string("name")
        switch action {
        case "set":
            var sources: [ShapeKeySource] = []
            if let edits: [PolyEdit] = try a.patch("edits", nil) { sources.append(.edits(edits)) }
            if let shape = try a.optionalString("from") { sources.append(.shape(shape)) }
            if a.fields["vertices"] != nil || a.fields["offsets"] != nil {
                let vertices = try a.array("vertices").map { entry -> Int in
                    guard case .integer(let v) = entry else { throw Fault("vertices must contain integers") }
                    return v
                }
                sources.append(.offsets(vertices: vertices, offsets: try a.vectors("offsets")))
            }
            guard sources.count <= 1 else { throw Fault("Give one of edits, from, or vertices with offsets") }
            let existing = game.bindings[key]?.keys?.first { $0.name == name }
            var range: ClosedRange<Float>?
            if a.fields["minimum"] != nil || a.fields["maximum"] != nil {
                let low = try a.float("minimum", default: existing?.range.lowerBound ?? 0)
                let high = try a.float("maximum", default: existing?.range.upperBound ?? 1)
                guard low <= high else { throw Fault("minimum must not exceed maximum") }
                range = low...high
            }
            // Absent keeps the reference, null returns to the base.
            var relative: String??
            if let value = a.fields["relativeTo"] { relative = .some(value == .null ? nil : try a.string("relativeTo")) }
            try game.setShapeKey(name, on: key, from: sources.first, value: a.fields["value"] == nil ? nil : try a.float("value", default: 0),
                                 relativeTo: relative, range: range)
        case "duplicate":
            let copyName: String
            if let explicit = try a.optionalString("as") {
                copyName = explicit
            } else {
                var candidate = "\(name) 2", n = 3
                while game.bindings[key]?.keys?.contains(where: { $0.name == candidate }) == true {
                    candidate = "\(name) \(n)"
                    n += 1
                }
                copyName = candidate
            }
            try game.duplicateShapeKey(name, as: copyName, on: key)
        case "remove": try game.removeShapeKey(name, on: key)
        case "rename": try game.renameShapeKey(name, to: a.string("to"), on: key)
        case "move":
            guard a.fields["index"] != nil else { throw Fault("move needs index") }
            try game.moveShapeKey(name, to: a.integer("index", default: 0), on: key)
        case "mirror":
            // A sided key mirrors into its counterpart; any other key is reflected in place.
            let target = try a.optionalString("as") ?? Skeleton.mirroredName(name)
            let unmatched = try game.mirrorShapeKey(name, on: key, as: target == name ? nil : target, axis: axis(a))
            return changed(try keys(key, unmatched: unmatched))
        default:
            guard let value = a.fields["value"] else { throw Fault("value needs a number, or null with entity") }
            try game.setShapeKeyValue(name, value == .null ? nil : a.float("value", default: 0), on: key, entity: a.optionalString("entity"))
        }
        return changed(try keys(key))
    }
}
