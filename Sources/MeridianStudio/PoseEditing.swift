#if os(macOS)
import Foundation
import Meridian

/// Bone edits as keys. A clip or the entity's own stack always takes the
/// key. With a sequence as the target, a joint channel that already has keys
/// there keys again, as a property track does, and auto-key starts new ones;
/// otherwise the edit changes the stored pose: the entity's own stack, which
/// plays under every sequence.
extension Editor {
    func poseStack(_ target: PoseKeyTarget, of id: String) -> PoseStack? {
        switch target {
        case .entity: game.entities[id]?.poseStack
        case .sequence: sequence?.poses?[id]
        case .clip: nil
        }
    }

    /// The stack panels and constraints edit: a clip has none, so it uses the entity's.
    var poseStackTarget: PoseKeyTarget {
        guard let mode = posed else { return .entity }
        return mode.target == .sequence && sequence != nil ? .sequence : .entity
    }

    func hasPoseKeys(_ joint: String, _ channel: PoseChannel, in target: PoseKeyTarget) -> Bool {
        guard let mode = posed else { return false }
        func has(_ r: [Curve]?, _ t: [Curve]?, _ s: [Curve]?) -> Bool {
            switch channel { case .rotation: r != nil; case .translation: t != nil; case .scale: s != nil }
        }
        if case .clip(let name) = target { return game.poseClips[name]?.joints.first { $0.joint == joint }.map { has($0.rotation, $0.translation, $0.scale) } ?? false }
        guard let stack = poseStack(target, of: mode.entity) else { return false }
        let tick = target == .sequence ? poseTick : Double(game.tick)
        if let (take, i) = stack.bakeTrack(for: joint, at: tick) {
            let track = stack.bakes[take].joints[i]
            return has(track.rotation, track.translation, track.scale)
        }
        if stack.controlRig?.group(containing: joint)?.sample(at: tick) != nil { return true }
        return stack.joints?.first { $0.joint == joint }.map { has($0.rotation, $0.translation, $0.scale) } ?? false
    }

    /// Where one joint channel's edit lands, and at which tick.
    func poseDestination(_ joint: String, _ channel: PoseChannel, keying: Bool) -> (PoseKeyDestination, Double)? {
        guard let mode = posed else { return nil }
        switch mode.target {
        case .clip(let name): return (.clip(name), poseTick)
        case .entity: return (.stack(entity: mode.entity, sequence: nil), Double(game.tick))
        case .sequence:
            guard sequence != nil else { return (.stack(entity: mode.entity, sequence: nil), Double(game.tick)) }
            if keying || timeline.autoKey || sequence?.poses?[mode.entity]?.bakeTrack(for: joint, at: poseTick) != nil
                || hasPoseKeys(joint, channel, in: .sequence) {
                return (.stack(entity: mode.entity, sequence: sequenceName), poseTick)
            }
            return (.stack(entity: mode.entity, sequence: nil), Double(game.tick))
        }
    }

    /// Write offsets without recording; callers sit inside `edit` or a gesture.
    func writePose(_ offsets: [String: JointOffset], channels: Set<PoseChannel>, keying: Bool = false) throws {
        var groups = [String: (PoseKeyDestination, Double, [String: JointOffset], Set<PoseChannel>)]()
        for (joint, offset) in offsets {
            for channel in channels {
                guard let (destination, tick) = poseDestination(joint, channel, keying: keying) else { continue }
                let key = "\(destination)·\(tick)·\(channel.rawValue)"
                var group = groups[key] ?? (destination, tick, [:], [channel])
                group.2[joint] = offset
                groups[key] = group
            }
        }
        for key in groups.keys.sorted() {
            let (destination, tick, values, set) = groups[key]!
            try game.keyPose(values, into: destination, at: tick, channels: set)
        }
    }

    /// One undo step that writes offsets.
    func poseEdit(_ label: String, _ offsets: [String: JointOffset], channels: Set<PoseChannel>, keying: Bool = false) {
        guard posed != nil, !offsets.isEmpty, !channels.isEmpty else { return }
        edit(label) { _ in try writePose(offsets, channels: channels, keying: keying) }
    }

    /// The selection, or the active bone, or nothing.
    var editedBones: [String] {
        guard let mode = posed else { return [] }
        return mode.bones.isEmpty ? mode.active.map { [$0] } ?? [] : mode.bones.sorted()
    }

    static func label(_ verb: String, _ bones: [String]) -> String {
        bones.count == 1 ? "\(verb) \(PoseLane.short(bones[0]))" : "\(verb) \(bones.count) bones"
    }

    /// The I key: key the shown pose of the selected bones into the target.
    func keyBones(_ set: KeyingSet? = nil) {
        guard let mode = posed, let rig = presentedRig() else { return }
        let bones = editedBones
        guard !bones.isEmpty else { message = "Select bones to key."; return }
        let chosen = set ?? timeline.keyingSet
        var channels = Set<PoseChannel>()
        for path in chosen.paths {
            switch path {
            case "position": channels.insert(.translation)
            case "rotation": channels.insert(.rotation)
            default: channels.insert(.scale)
            }
        }
        if chosen == .available {
            channels = Set(PoseChannel.allCases.filter { c in bones.contains { hasPoseKeys($0, c, in: mode.target) } })
            if channels.isEmpty { channels = [.rotation] }
        }
        let offsets = Dictionary(uniqueKeysWithValues: bones.compactMap { name in rig[name].map { (name, $0.info.offset) } })
        poseEdit(Self.label("Key", bones), offsets, channels: channels, keying: true)
    }

    /// Remove the keys of the selected bones at the target's tick.
    func unkeyBones() {
        guard let mode = posed else { return }
        let bones = editedBones.filter { name in PoseChannel.allCases.contains { hasPoseKeys(name, $0, in: mode.target) } }
        guard !bones.isEmpty else { return }
        let destination: PoseKeyDestination = switch mode.target {
        case .clip(let name): .clip(name)
        case .entity: .stack(entity: mode.entity, sequence: nil)
        case .sequence: .stack(entity: mode.entity, sequence: sequenceName)
        }
        let tick = mode.target == .entity ? Double(game.tick) : poseTick
        let offsets = Dictionary(uniqueKeysWithValues: bones.map { ($0, JointOffset()) })
        edit(Self.label("Remove keys of", bones)) { game in
            try game.keyPose(offsets, into: destination, at: tick, channels: Set(PoseChannel.allCases), delete: true)
        }
    }

    /// Put channels of the selected bones, or every bone, back at rest.
    func resetPose(all: Bool = false, channels: Set<PoseChannel> = Set(PoseChannel.allCases)) {
        guard let rig = presentedRig() else { return }
        let bones = all ? rig.names : editedBones
        guard !bones.isEmpty else { return }
        // Only bones that are off rest in a reset channel take keys.
        let moved = bones.filter { name in
            guard let o = rig[name]?.info.offset else { return false }
            return channels.contains { c in
                switch c {
                case .rotation: o.rotation.contains { abs($0) > 1e-6 }
                case .translation: o.translation.contains { abs($0) > 1e-7 }
                case .scale: o.scale.contains { abs($0 - 1) > 1e-7 }
                }
            }
        }
        guard !moved.isEmpty else { return }
        poseEdit(all ? "Rest pose" : Self.label("Clear", moved), Dictionary(uniqueKeysWithValues: moved.map { ($0, JointOffset()) }), channels: channels)
    }

    func copyPose() {
        guard var mode = posed, let rig = presentedRig() else { return }
        let bones = mode.bones.isEmpty ? rig.names : mode.bones.sorted()
        mode.clipboard = Dictionary(uniqueKeysWithValues: bones.compactMap { name in rig[name].map { (name, $0.info.offset) } })
        poseMode = mode
    }

    /// Paste the copied pose, or its mirror onto the other side.
    func pastePose(mirrored: Bool = false) {
        guard let mode = posed, let copied = mode.clipboard, !copied.isEmpty, let model = posedModel else { return }
        let names = Set((try? game.jointNames(model: model)) ?? [])
        var offsets = copied
        if mirrored {
            // Only the counterparts of copied bones take the flipped pose.
            let wanted = Set(copied.keys.map(mirrorBone))
            do { offsets = try game.mirroredPose(copied, model: model).filter { wanted.contains($0.key) } } catch { report(error); return }
        }
        offsets = offsets.filter { names.contains($0.key) }
        poseEdit(mirrored ? "Paste mirrored pose" : "Paste pose", offsets, channels: Set(PoseChannel.allCases))
        selectBones(offsets.keys.sorted(), mode: .replace, active: mode.active.map { mirrored ? mirrorBone($0) : $0 })
    }

    /// Set one channel of one bone from the Inspector.
    func setBoneOffset(_ name: String, _ channel: PoseChannel, _ values: [Double]) {
        guard let info = presentedRig()?[name]?.info else { return }
        var offset = info.offset
        switch channel {
        case .rotation: offset.rotation = values
        case .translation: offset.translation = values
        case .scale: offset.scale = values
        }
        guard offset != info.offset else { return }
        poseEdit("\(channel.rawValue.capitalized) \(PoseLane.short(name))", [name: offset], channels: [channel])
    }
}
#endif
