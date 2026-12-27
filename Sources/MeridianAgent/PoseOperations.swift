import Foundation
import Meridian

struct BakedJoints: Encodable { let joints: [String] }
struct JointList: Encodable { let model: String; let joints: [String] }

extension AgentSession {
    func poseOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        switch op {
        case "importBVH": return try importBVH(a)
        case "faceMap", "faceTake": return try faceOperation(op, a)
        case "propHandoff":
            func read<T: Decodable>(_ field: String, _ schema: String) throws -> T {
                guard let value = a.fields[field] else { throw Fault("Missing \(field)") }
                return try Catalog.decodePose(value, schema, at: field)
            }
            let plan = try PropHandoff(giver: read("giver", "handGrip"), receiver: read("receiver", "handGrip"),
                                       pickUp: read("pickUp", "contactWindow"), handOff: read("handOff", "contactWindow"),
                                       letGo: read("letGo", "contactWindow"),
                                       meeting: a.fields["meeting"] == nil ? nil : a.vector("meeting", default: D3.zero))
            return try changed(game.setPropHandoff(plan, on: a.string("prop"), in: a.string("sequence"),
                                                   recapture: a.bool("recapture", default: false)))
        case "removePropHandoff":
            let id = try a.string("prop")
            try game.removePropHandoff(on: id, in: a.string("sequence"), keepKeys: a.bool("keepKeys", default: false))
            return changed(["prop": id])
        case "controlRig", "controlKey", "removeControlKey": return try controlOperation(op, a)
        case "poseClip":
            let name = try a.string("name")
            guard let value = a.fields["clip"] else {
                guard let clip = game.poseClips[name] else { throw Fault("No authored clip \(name)", code: "notFound") }
                return clip
            }
            let clip: PoseClip? = value == .null ? nil : try Catalog.decodePose(value, "poseClip", at: "clip")
            try game.setPoseClip(clip, named: name)
            return changed(clip.map { ClipSummary(name, $0) })
        case "poseStack":
            let id = try a.string("entity"), sequence = try a.optionalString("sequence")
            guard let entity = game.entities[id] else { throw Fault("No entity \(id)", code: "notFound") }
            guard let value = a.fields["stack"] else {
                return (sequence == nil ? entity.poseStack : game.cutscenes[sequence!]?.poses?[id]) ?? PoseStack()
            }
            let stack: PoseStack? = value == .null ? nil : try Catalog.decodePose(value, "poseStack", at: "stack")
            if let sequence { try game.setPoseStack(stack, on: id, in: sequence) } else { try game.setPoseStack(stack, on: id) }
            return changed(stack ?? PoseStack())
        case "jointKey":
            let joint = try a.string("joint"), tick = try a.double("tick", default: 0, in: 0...Curve.tickLimit)
            if let name = try a.optionalString("take") {
                let stack = try actorStack(a)
                guard a.fields["clip"] == nil, let owner = stack.bakeTrack(for: joint, at: tick),
                      stack.bakes[owner.take].title == name else {
                    throw Fault("Active take '\(name)' must own \(joint) at tick \(tick)")
                }
            }
            func triple(_ key: String, _ fallback: [Double]) throws -> [Double]? {
                guard a.fields[key] != nil else { return nil }
                let v: D3 = try a.vector(key, default: D3(fallback[0], fallback[1], fallback[2]))
                return [v.x, v.y, v.z]
            }
            let r = try triple("rotation", [0, 0, 0]), t = try triple("translation", [0, 0, 0]), s = try triple("scale", [1, 1, 1])
            var channels = Set<PoseChannel>()
            if r != nil { channels.insert(.rotation) }
            if t != nil { channels.insert(.translation) }
            if s != nil { channels.insert(.scale) }
            let delete = try a.bool("delete", default: false)
            if channels.isEmpty && !delete { throw Fault("Give rotation, translation or scale") }
            let offset = JointOffset(rotation: r ?? [0, 0, 0], translation: t ?? [0, 0, 0], scale: s ?? [1, 1, 1])
            try game.keyPose([joint: offset], into: destination(a), at: tick, channels: channels.isEmpty ? Set(PoseChannel.allCases) : channels,
                             interpolation: interpolation(a), delete: delete)
            return changed(BakedJoints(joints: [joint]))
        case "joints":
            if let model = try a.optionalString("model") { return JointList(model: model, joints: try game.jointNames(model: model)) }
            return try game.joints(of: a.string("entity"), sequence: a.optionalString("sequence"), tick: tick(a))
        case "capturePose":
            let id = try a.string("entity"), sequence = try a.optionalString("sequence"), at = try tick(a)
            let names = a.fields["joints"] == nil ? nil : try a.strings("joints")
            var pose = try game.capturePose(of: id, sequence: sequence, tick: at, joints: names)
            if try a.bool("mirror", default: false), let mesh = game.entities[id]?.mesh {
                pose = try game.mirroredPose(pose, model: mesh)
            }
            guard let into = try a.optionalString("into") else { return pose }
            let target: PoseKeyDestination
            if into == "world" { target = .stack(entity: id, sequence: nil) }
            else if into.hasPrefix("sequence:") { target = .stack(entity: id, sequence: String(into.dropFirst(9))) }
            else if into.hasPrefix("clip:") { target = .clip(String(into.dropFirst(5))) }
            else { throw Fault("into must be clip:<name>, world or sequence:<name>") }
            let keyTick = try a.double("at", default: Double(at ?? 0), in: 0...Curve.tickLimit)
            try game.keyPose(pose, into: target, at: keyTick, interpolation: interpolation(a))
            return changed(pose)
        case "convertClip":
            let name = try a.string("name")
            let clip = try game.convertClip(a.string("clip"), model: a.string("model"), as: name, tolerance: tolerance(a))
            return changed(ClipSummary(name, clip))
        case "bakePose":
            let from = a.fields["from"] == nil ? nil : try a.integer("from", default: 0)
            let to = a.fields["to"] == nil ? nil : try a.integer("to", default: 0)
            let names = try game.bakePose(of: a.string("entity"), sequence: a.optionalString("sequence"), from: from, through: to,
                                          tolerance: tolerance(a), name: a.optionalString("name"),
                                          joints: a.fields["joints"] == nil ? nil : a.strings("joints"), replace: a.bool("replace", default: false))
            return changed(BakedJoints(joints: names))
        case "poseTake":
            var stack = try actorStack(a)
            let i = try stack.bakeIndex(named: a.string("name"))
            guard a.fields["muted"] != nil else { return stack.bakes[i] }
            stack.bakes[i].muted = try a.bool("muted", default: false) ? true : nil
            try saveActorStack(stack, a)
            return changed(stack.bakes[i])
        case "removePoseBake":
            let names = try game.removePoseBake(of: a.string("entity"), sequence: a.optionalString("sequence"), named: a.optionalString("name"))
            return changed(BakedJoints(joints: names))
        case "editPoseStrip":
            var stack = try actorStack(a)
            guard let action = try PoseStripAction(rawValue: a.string("action")) else { throw Fault("Unknown strip action") }
            func optional(_ key: String) throws -> Int? { a.fields[key] == nil ? nil : try a.integer(key, default: 0) }
            try stack.editStrip(a.integer("index", default: -1), action: action, at: optional("tick"),
                                through: optional("through"), lane: optional("lane"), ticks: optional("ticks"))
            try saveActorStack(stack, a)
            return changed(stack.layers ?? [])
        case "setConstraintInverse":
            let id = try a.string("entity")
            let sequence = try a.optionalString("sequence")
            let index = try a.integer("index", default: -1)
            guard index >= 0 else { throw Fault("index must be a nonnegative integer") }
            let at = try tick(a)
            let keyInfluence = try a.bool("keyInfluence", default: false)
            let inverse = try game.setConstraintInverse(on: id, sequence: sequence, index: index, tick: at, keyInfluence: keyInfluence)
            return changed(inverse)
        case "switchSpace":
            let id = try a.string("entity")
            let sequence = try a.optionalString("sequence")
            let index: Int?
            if let raw = a.fields["index"], raw != .null {
                let i = try a.integer("index", default: -1)
                guard i >= 0 else { throw Fault("index must be a nonnegative integer or null") }
                index = i
            } else {
                index = nil
            }
            let joint = try a.optionalString("joint")
            let at = try tick(a)
            let keyInfluence = try a.bool("keyInfluence", default: true)
            let result = try game.switchSpace(on: id, sequence: sequence, to: index, joint: joint, tick: at, keyInfluence: keyInfluence)
            return changed(result)
        case "mirrorClip":
            let name = try a.string("name")
            return changed(ClipSummary(name, try game.mirrorClip(a.string("clip"), as: name)))
        case "editClip":
            let source = try a.string("clip")
            guard var clip = game.poseClips[source] else { throw Fault("No authored clip \(source)", code: "notFound") }
            if a.fields["trimFrom"] != nil || a.fields["trimTo"] != nil {
                clip = try clip.trimmed(from: a.double("trimFrom", default: 0, in: 0...PoseClip.maximumTicks),
                                        through: a.double("trimTo", default: clip.duration, in: 0...PoseClip.maximumTicks))
            }
            if a.fields["retime"] != nil { clip = try clip.retimed(by: a.double("retime", default: 1, in: 1e-3...1e3)) }
            if a.fields["loopMatch"] != nil { clip = try clip.loopMatched(blend: a.double("loopMatch", default: 0, in: 0...PoseClip.maximumTicks)) }
            if a.fields["loop"] != nil { clip.loop = try a.bool("loop", default: true) }
            let name = try a.string("name", default: source)
            try game.setPoseClip(clip, named: name)
            return changed(ClipSummary(name, clip))
        case "exportAnimatedModel":
            let model = try a.string("model")
            let path = try expanded(a.string("path", default: "@models/" + model + "-animated.glb"))
            guard path.lowercased().hasSuffix(".glb") else { throw Fault("Expected a .glb path") }
            let clips = a.fields["clips"] == nil ? nil : try a.strings("clips")
            let bytes = try game.exportAnimatedModel(model, assetRoot: root, clips: clips)
            try writeOutputs([path: bytes], overwrite: a.bool("overwrite", default: false))
            return SceneAsset(kind: "model", path: path)
        default:
            throw Fault("Unknown pose operation \(op)")
        }
    }

    private func actorStack(_ a: Arguments) throws -> PoseStack {
        let id = try a.string("entity"), sequence = try a.optionalString("sequence")
        guard let stack = sequence == nil ? game.entities[id]?.poseStack : game.cutscenes[sequence!]?.poses?[id] else {
            throw Fault("No pose stack for \(id)", code: "notFound")
        }
        return stack
    }

    private func saveActorStack(_ stack: PoseStack, _ a: Arguments) throws {
        let id = try a.string("entity")
        if let sequence = try a.optionalString("sequence") { try game.setPoseStack(stack, on: id, in: sequence) }
        else { try game.setPoseStack(stack, on: id) }
    }

    private func tick(_ a: Arguments) throws -> Int? { a.fields["tick"] == nil ? nil : try a.integer("tick", default: 0) }

    private func destination(_ a: Arguments) throws -> PoseKeyDestination {
        if let clip = try a.optionalString("clip") {
            guard a.fields["entity"] == nil, a.fields["sequence"] == nil else { throw Fault("Give a clip or an entity, not both") }
            return .clip(clip)
        }
        return .stack(entity: try a.string("entity"), sequence: try a.optionalString("sequence"))
    }

    private func interpolation(_ a: Arguments) throws -> CurveInterpolation? {
        guard let text = try a.optionalString("interpolation") else { return nil }
        guard let value = CurveInterpolation(rawValue: text) else { throw Fault("interpolation must be constant, linear or bezier") }
        return value
    }

    private func tolerance(_ a: Arguments) throws -> PoseTolerance {
        guard let value = a.fields["tolerance"] else { return PoseTolerance() }
        let given: PartialTolerance = try Catalog.decodePose(value, "poseTolerance", at: "tolerance")
        let d = PoseTolerance()
        return PoseTolerance(rotation: given.rotation ?? d.rotation, translation: given.translation ?? d.translation,
                             scale: given.scale ?? d.scale, weight: given.weight ?? d.weight)
    }
}

private struct PartialTolerance: Decodable { var rotation, translation, scale, weight: Double? }
