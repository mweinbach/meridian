#if os(macOS)
import Foundation
import Meridian

/// Pose curves shown on the timeline. Joint, layer-weight and influence
/// curves of a sequence's pose stacks, and the curves of a clip being edited,
/// are presented as property tracks on their entity with reserved paths. Every
/// dope sheet and graph operation then applies to them unchanged; storing
/// the document writes them back where they came from.
enum PoseLane: Hashable {
    case joint(String, PoseChannel), jointWeight(String), layer(Int), constraint(Int), morph(String, Int)
    case baked(String, PoseChannel)
    case take(String, String, PoseChannel)

    static func solved(_ bake: PoseBake, _ joint: String, _ channel: PoseChannel) -> Self {
        bake.title == "Bake" ? .baked(joint, channel) : .take(bake.title, joint, channel)
    }

    private static let prefix = "pose·"

    var path: String {
        switch self {
        case .joint(let name, let channel): "\(Self.prefix)joint·\(channel.rawValue)·\(name)"
        case .baked(let name, let channel): "\(Self.prefix)baked·\(channel.rawValue)·\(name)"
        case .take(let take, let name, let channel): "\(Self.prefix)take·\(channel.rawValue)·\(Data(take.utf8).base64EncodedString())·\(name)"
        case .jointWeight(let name): "\(Self.prefix)joint·weight·\(name)"
        case .layer(let i): "\(Self.prefix)layer·\(i)"
        case .constraint(let i): "\(Self.prefix)constraint·\(i)"
        case .morph(let node, let target): "\(Self.prefix)morph·\(target)·\(node)"
        }
    }

    /// Joint and node names may hold any character, so they come last.
    init?(path: String) {
        guard path.hasPrefix(Self.prefix) else { return nil }
        let parts = path.dropFirst(Self.prefix.count).split(separator: "·", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        switch (parts.first, parts.count) {
        case ("joint", 3):
            if parts[1] == "weight" { self = .jointWeight(parts[2]) }
            else if let channel = PoseChannel(rawValue: parts[1]) { self = .joint(parts[2], channel) } else { return nil }
        case ("baked", 3):
            guard let channel = PoseChannel(rawValue: parts[1]) else { return nil }
            self = .baked(parts[2], channel)
        case ("take", 3):
            guard let channel = PoseChannel(rawValue: parts[1]), let separator = parts[2].firstIndex(of: "·"),
                  let bytes = Data(base64Encoded: String(parts[2][..<separator])),
                  let title = String(data: bytes, encoding: .utf8) else { return nil }
            self = .take(title, String(parts[2][parts[2].index(after: separator)...]), channel)
        case ("layer", 2): guard let i = Int(parts[1]) else { return nil }; self = .layer(i)
        case ("constraint", 2): guard let i = Int(parts[1]) else { return nil }; self = .constraint(i)
        case ("morph", 3): guard let i = Int(parts[1]) else { return nil }; self = .morph(parts[2], i)
        default: return nil
        }
    }

    static func isPose(_ path: String) -> Bool { path.hasPrefix(prefix) }

    var kind: PropertyKind {
        switch self {
        case .joint(_, .rotation), .baked(_, .rotation), .take(_, _, .rotation): .rotation
        case .joint, .baked, .take: .vector
        default: .scalar
        }
    }

    var joint: String? {
        switch self {
        case .joint(let name, _), .baked(let name, _), .take(_, let name, _), .jointWeight(let name): name
        default: nil
        }
    }

    /// Short joint names read better on a row: "mixamorig:LeftArm" shows as "LeftArm".
    static func short(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

    func title(layers: [PoseLayer] = [], constraints: [PoseConstraint] = []) -> String {
        switch self {
        case .joint(let name, let channel): "\(Self.short(name)) · \(channel.rawValue)"
        case .baked(let name, let channel): "\(Self.short(name)) · baked \(channel.rawValue)"
        case .take(let take, let name, let channel): "\(take) · \(Self.short(name)) · \(channel.rawValue)"
        case .jointWeight(let name): "\(Self.short(name)) · weight"
        case .layer(let i): "Layer \(i + 1)\(layers.indices.contains(i) ? " · \(layers[i].clip)" : "") · weight"
        case .constraint(let i): "\(constraints.indices.contains(i) ? constraints[i].kind.title : "Constraint") \(i + 1) · influence"
        case .morph(let node, let target): "\(node) · morph \(target)"
        }
    }
}

extension PoseConstraintKind {
    var title: String {
        switch self {
        case .chain: "Chain IK"
        case .aim: "Aim"
        case .copyTransform: "Copy transform"
        case .limitRotation: "Limit rotation"
        case .childOf: "Child of"
        case .copyScale: "Copy scale"
        case .limitLocation: "Limit location"
        case .limitScale: "Limit scale"
        case .floor: "Floor"
        case .followPath: "Follow path"
        case .splineIK: "Spline IK"
        case .stretchTo: "Stretch to"
        case .dampedTrack: "Damped track"
        case .limitDistance: "Limit distance"
        case .copyLocation: "Copy location"
        case .copyRotation: "Copy rotation"
        }
    }
}

extension PropertyTrack {
    var poseLane: PoseLane? { PoseLane(path: path) }
    var isRotation: Bool { property?.kind == .rotation || poseLane?.kind == .rotation }
    /// The kind that names channels in the track list.
    var channelKind: PropertyKind? { property?.kind ?? poseLane?.kind }

    /// The core keys only registered properties; pose curves key each channel.
    mutating func insertKeyKeepingPoses(at tick: Double) {
        if property != nil { insertKey(at: tick); return }
        for c in channels.indices { channels[c].insertKey(at: tick) }
    }
}

extension Cutscene {
    /// The sequence with its pose curves shown as tracks after its own.
    func presentingPoses() -> Cutscene {
        guard let poses, !poses.isEmpty else { return self }
        var shot = self, extra = [PropertyTrack]()
        for id in poses.keys.sorted() { extra += Self.tracks(of: poses[id]!, on: id) }
        if !extra.isEmpty { shot.tracks = (tracks ?? []) + extra }
        return shot
    }

    /// Write shown pose tracks back into the pose stacks. A curve left
    /// without keys goes; a joint track with no channel left goes too.
    func storingPoses() throws -> Cutscene {
        let shown = (tracks ?? []).filter { $0.poseLane != nil }
        guard !shown.isEmpty || poses != nil else { return self }
        var shot = self
        shot.tracks = tracks?.filter { $0.poseLane == nil }
        if shot.tracks?.isEmpty == true { shot.tracks = nil }
        guard var stacks = poses else {
            throw KeyEditError("Pose curves need a pose stack in this sequence.")
        }
        for id in stacks.keys.sorted() {
            stacks[id] = try Self.stack(stacks[id]!, from: shown.filter { $0.target == .entity(id) })
            if stacks[id]!.isEmpty { stacks[id] = nil }
        }
        shot.poses = stacks.isEmpty ? nil : stacks
        return shot
    }

    static func tracks(of stack: PoseStack, on id: String) -> [PropertyTrack] {
        let target = AnimationTarget.entity(id)
        var result = [PropertyTrack]()
        func append(_ tracks: [JointTrack], bake: PoseBake? = nil) {
            for track in tracks {
                for (channel, curves) in [(PoseChannel.rotation, track.rotation), (.translation, track.translation), (.scale, track.scale)] {
                    let lane = bake.map { PoseLane.solved($0, track.joint, channel) } ?? .joint(track.joint, channel)
                    if let curves { result.append(PropertyTrack(target: target, path: lane.path, channels: curves)) }
                }
                if let weight = track.weight { result.append(PropertyTrack(target: target, path: PoseLane.jointWeight(track.joint).path, channels: [weight])) }
            }
        }
        append(stack.joints ?? [])
        for take in stack.bakes { append(take.joints, bake: take) }
        for (i, layer) in (stack.layers ?? []).enumerated() {
            if let weight = layer.weight { result.append(PropertyTrack(target: target, path: PoseLane.layer(i).path, channels: [weight])) }
        }
        for (i, constraint) in (stack.constraints ?? []).enumerated() {
            if let curve = constraint.influence {
                result.append(PropertyTrack(target: target, path: PoseLane.constraint(i).path, channels: [curve]))
            }
        }
        return result
    }

    static func stack(_ original: PoseStack, from shown: [PropertyTrack]) throws -> PoseStack {
        var stack = original
        var curves = [PoseLane: [Curve]]()
        for track in shown {
            guard let lane = track.poseLane else { continue }
            if case .morph = lane { throw KeyEditError("Morph curves belong to clips.") }
            curves[lane] = track.channels
        }
        if var joints = stack.joints {
            for i in joints.indices {
                let name = joints[i].joint
                joints[i].rotation = curves[.joint(name, .rotation)]
                joints[i].translation = curves[.joint(name, .translation)]
                joints[i].scale = curves[.joint(name, .scale)]
                joints[i].weight = curves[.jointWeight(name)]?.first
            }
            joints.removeAll { $0.rotation == nil && $0.translation == nil && $0.scale == nil }
            stack.joints = joints.isEmpty ? nil : joints
        }
        for n in stack.bakes.indices {
            var bake = stack.bakes[n]
            for i in bake.joints.indices {
                let name = bake.joints[i].joint
                bake.joints[i].rotation = curves[.solved(bake, name, .rotation)]
                bake.joints[i].translation = curves[.solved(bake, name, .translation)]
                bake.joints[i].scale = curves[.solved(bake, name, .scale)]
            }
            stack.bakes[n] = bake
        }
        stack.pruneBakeTracks()
        for i in (stack.layers ?? []).indices { stack.layers![i].weight = curves[.layer(i)]?.first }
        for i in (stack.constraints ?? []).indices { stack.constraints![i].influence = curves[.constraint(i)]?.first }
        return stack
    }
}

extension PoseClip {
    /// A clip shown as a timeline of its own: joint and morph curves on the posed entity.
    func document(on id: String) -> Cutscene {
        let target = AnimationTarget.entity(id)
        var tracks = Cutscene.tracks(of: PoseStack(joints: joints.map {
            JointTrack(joint: $0.joint, rotation: $0.rotation, translation: $0.translation, scale: $0.scale)
        }), on: id)
        for morph in morphs ?? [] {
            tracks.append(PropertyTrack(target: target, path: PoseLane.morph(morph.node, morph.target).path, channels: [morph.curve]))
        }
        return Cutscene(duration: max(1, Int(duration.rounded(.up))), cameras: [], tracks: tracks.isEmpty ? nil : tracks)
    }

    /// The clip with its curves taken from a document made by `document(on:)`.
    func storing(_ doc: Cutscene) throws -> PoseClip {
        var clip = self, curves = [PoseLane: [Curve]]()
        for track in doc.tracks ?? [] {
            guard let lane = track.poseLane else { throw KeyEditError("A clip’s timeline holds only its joint and morph curves.") }
            curves[lane] = track.channels
        }
        var order = joints.map(\.joint)
        for lane in curves.keys { if let name = lane.joint, !order.contains(name) { order.append(name) } }
        clip.joints = order.compactMap { name in
            let entry = JointCurves(joint: name, rotation: curves[.joint(name, .rotation)],
                                    translation: curves[.joint(name, .translation)], scale: curves[.joint(name, .scale)])
            return entry.rotation == nil && entry.translation == nil && entry.scale == nil ? nil : entry
        }
        let morphs = (morphs ?? []).compactMap { m in curves[.morph(m.node, m.target)].map { MorphCurve(node: m.node, target: m.target, curve: $0[0]) } }
        clip.morphs = morphs.isEmpty ? nil : morphs
        if let root = clip.rootMotion, !clip.joints.contains(where: { $0.joint == root.joint && $0.translation != nil }) { clip.rootMotion = nil }
        return clip
    }
}
#endif
