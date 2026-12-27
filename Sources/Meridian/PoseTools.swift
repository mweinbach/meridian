import Foundation

/// A transform as translation in meters, yaw, pitch and roll in radians and
/// per-axis scale, for joint queries.
public struct JointTransform: Codable, Equatable, Sendable {
    public var translation, rotation, scale: [Double]

    init(_ affine: GLTFAffine) {
        let parts = affine.decomposed
        translation = (0..<3).map { Double(parts.translation[$0]) }
        rotation = TrackRotation(parts.rotation).normalized.angles
        scale = (0..<3).map { Double(parts.scale[$0]) }
    }
}

/// One rig joint: its parent and its rest and current transforms, locally,
/// in model space and in the world.
public struct JointInfo: Codable, Equatable, Sendable {
    public var name: String
    public var parent: String?
    public var rest, restModel: JointTransform
    public var local, model, world: JointTransform
    /// The current pose as an offset from rest, as clips and joint keys store it.
    public var offset: JointOffset
}

public enum PoseChannel: String, Codable, Sendable, CaseIterable { case rotation, translation, scale }

/// Where captured keys go: an authored clip at a clip tick, or an actor's
/// joint keys on the world clock or a sequence's clock.
public enum PoseKeyDestination: Sendable {
    case clip(String)
    case stack(entity: String, sequence: String?)
}

extension Game {
    /// A clock for one actor at a sequence tick, a world tick, or now.
    func evaluationClock(sequence: String?, tick: Int?) throws -> PoseClock {
        var clock = poseClock
        clock.game = self
        if let sequence {
            guard let shot = cutscenes[sequence] else { throw SceneError.missingAsset(sequence) }
            let at = tick ?? (playback?.name == sequence ? playback!.tick : 0)
            guard (0...shot.duration).contains(at) else { throw TrackError("Tick \(at) is outside sequence \(sequence)") }
            clock = PoseClock(worldTick: self.tick, playback: CutscenePlayback(name: sequence, tick: at), shot: shot,
                              game: self, loops: clock.loops, simulated: tick == nil ? clock.simulated : nil)
        } else if let tick {
            clock = PoseClock(worldTick: tick, game: self, loops: clock.loops)
        }
        return clock
    }

    /// Local node poses of a skinned actor as presented on a clock, with every
    /// layer, key, reach and constraint applied.
    func evaluatedPose(_ id: String, clock: PoseClock) throws -> (entity: Entity, scene: GLTFScene, local: [GLTFPose]) {
        guard let source = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist") }
        guard let model = assets.models[source.mesh], let scene = model.scene, scene.rig != nil else {
            throw TrackError("\(id) has no skinned model")
        }
        let ownedDriverStage = hasActiveDrivers && driverStage == nil && !evaluatingDrivers
        if ownedDriverStage {
            driverStage = computeDriverStage(clock: clock, recordEvaluations: false)
        }
        defer { if ownedDriverStage { driverStage = nil } }
        let entity = source.resolved(in: entities, models: assets.models, clock: clock) ?? source
        guard let sample = clock.sample(entity) else { return (entity, scene, scene.poses) }
        let binding = entity.retarget, from = binding.flatMap { assets.models[$0.source] }
        return (entity, scene, try model.pose(sample, binding: binding, source: from))
    }

    /// Joint names of a skinned model in parent-before-child order.
    public func jointNames(model key: String) throws -> [String] {
        guard let rig = assets.models[key]?.scene?.rig else { throw TrackError("Model \(key) has no skin") }
        return rig.links.compactMap(\.name)
    }

    /// Every named joint of an actor, posed as presented at a tick of a
    /// sequence or the world clock, or now.
    public func joints(of id: String, sequence: String? = nil, tick: Int? = nil) throws -> [JointInfo] {
        let (entity, scene, local) = try evaluatedPose(id, clock: evaluationClock(sequence: sequence, tick: tick))
        let rig = scene.rig!, frames = PoseFrames(rig, local: local)
        let basis = Basis(entity)
        return rig.links.indices.compactMap { i in
            let link = rig.links[i]
            guard let name = link.name else { return nil }
            var world = frames.frames[i]
            world.x = V3(basis.rotate(D3(world.x * entity.scale)))
            world.y = V3(basis.rotate(D3(world.y * entity.scale)))
            world.z = V3(basis.rotate(D3(world.z * entity.scale)))
            let point = entity.position + basis.rotate(D3(frames.frames[i].t * entity.scale))
            world.t = V3(point)
            return JointInfo(name: name, parent: link.parent < 0 ? nil : rig.links[link.parent].name,
                             rest: JointTransform(scene.poses[link.node].transform), restModel: JointTransform(link.world),
                             local: JointTransform(local[link.node].transform), model: JointTransform(frames.frames[i]),
                             world: JointTransform(world), offset: JointOffset(rest: scene.poses[link.node], posed: local[link.node]))
        }
    }

    /// The presented pose as offsets from rest: the named joints, or every
    /// joint that has left its rest pose.
    public func capturePose(of id: String, sequence: String? = nil, tick: Int? = nil,
                            joints names: [String]? = nil) throws -> [String: JointOffset] {
        let (_, scene, local) = try evaluatedPose(id, clock: evaluationClock(sequence: sequence, tick: tick))
        let rig = scene.rig!
        var offsets: [String: JointOffset] = [:]
        for name in names ?? rig.links.compactMap(\.name) {
            guard let i = rig.byName[name] else { throw TrackError("No joint named '\(name)'") }
            let node = rig.links[i].node
            guard scene.poses[node].matrix == nil else { continue }
            let offset = JointOffset(rest: scene.poses[node], posed: local[node])
            if names != nil || !offset.isRest { offsets[name] = offset }
        }
        return offsets
    }

    /// Write offsets as keys at one tick. Clips key on clip ticks; stacks
    /// add or update override joint tracks on their owner's clock. Without
    /// channels, rotation is always keyed, and translation and scale when they
    /// leave rest or are already animated. Delete removes the keys instead.
    public func keyPose(_ offsets: [String: JointOffset], into destination: PoseKeyDestination, at tick: Double,
                        channels: Set<PoseChannel>? = nil, interpolation: CurveInterpolation? = nil, delete: Bool = false) throws {
        guard tick.isFinite, tick >= 0 else { throw TrackError("Key ticks must be finite and not negative") }
        func key(_ rotation: inout [Curve]?, _ translation: inout [Curve]?, _ scale: inout [Curve]?, _ offset: JointOffset) {
            func set(_ curves: inout [Curve]?, _ values: [Double]) {
                if delete {
                    guard var list = curves, list[0].keys.contains(where: { $0.tick == tick }) else { return }
                    for c in list.indices { list[c].keys.removeAll { $0.tick == tick } }
                    curves = list[0].keys.isEmpty ? nil : list
                    return
                }
                var list = curves ?? values.map { _ in Curve(keys: []) }
                for c in 0..<3 { list[c].setKey(CurveKey(tick: tick, value: values[c], interpolation: interpolation)) }
                curves = list
            }
            func wanted(_ channel: PoseChannel, _ auto: Bool) -> Bool { channels?.contains(channel) ?? (delete || auto) }
            if wanted(.rotation, true) { set(&rotation, offset.rotation) }
            if wanted(.translation, translation != nil || offset.translation.contains(where: { abs($0) > 1e-7 })) { set(&translation, offset.translation) }
            if wanted(.scale, scale != nil || offset.scale.contains(where: { abs($0 - 1) > 1e-7 })) { set(&scale, offset.scale) }
        }
        switch destination {
        case .clip(let name):
            guard var clip = assets.poseClips[name] else { throw SceneError.missingAsset(name) }
            guard tick <= clip.duration else { throw TrackError("Tick \(tick) is past the clip's \(clip.duration) ticks") }
            for joint in offsets.keys.sorted() {
                var entry = clip.joint(joint) ?? JointCurves(joint: joint)
                key(&entry.rotation, &entry.translation, &entry.scale, offsets[joint]!)
                if let i = clip.joints.firstIndex(where: { $0.joint == joint }) { clip.joints[i] = entry } else { clip.joints.append(entry) }
            }
            clip.joints.removeAll { $0.rotation == nil && $0.translation == nil && $0.scale == nil }
            try setPoseClip(clip, named: name)
        case .stack(let id, let sequence):
            guard let entity = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, so it cannot be posed") }
            var stack = (sequence == nil ? entity.poseStack : cutscenes[sequence!]?.poses?[id]) ?? PoseStack()
            var tracks = stack.joints ?? []
            var baked = stack.bake?.joints ?? []
            var controlled = Set<String>()
            if stack.bake?.contains(tick) != true, var rig = stack.controlRig, let scene = assets.models[entity.mesh]?.scene {
                if delete {
                    for i in rig.groups.indices {
                        let group = rig.groups[i]
                        guard group.sample(at: tick) != nil, group.joints.contains(where: { offsets[$0] != nil }) else { continue }
                        guard channels == nil || channels == Set(PoseChannel.allCases) else {
                            throw TrackError("Remove the whole \(group.part.label) control key together")
                        }
                        rig.groups[i].keys.removeAll { Double($0.tick) == tick }
                        controlled.formUnion(group.joints)
                    }
                } else {
                    controlled = try rig.writeControlOffsets(offsets, at: tick, channels: channels, scene: scene)
                }
                stack.controlRig = rig
            }
            for joint in offsets.keys.sorted() where !controlled.contains(joint) {
                if let i = stack.bake?.index(of: joint, at: tick) {
                    var track = baked[i]
                    key(&track.rotation, &track.translation, &track.scale, offsets[joint]!)
                    baked[i] = track
                    continue
                }
                let i = tracks.firstIndex { $0.joint == joint }
                var track = i.map { tracks[$0] } ?? JointTrack(joint: joint)
                key(&track.rotation, &track.translation, &track.scale, offsets[joint]!)
                if let i { tracks[i] = track } else { tracks.append(track) }
            }
            tracks.removeAll { $0.rotation == nil && $0.translation == nil && $0.scale == nil }
            stack.joints = tracks.isEmpty ? nil : tracks
            baked.removeAll { $0.rotation == nil && $0.translation == nil && $0.scale == nil }
            if baked.isEmpty { stack.bake = nil } else { stack.bake?.joints = baked }
            if let sequence { try setPoseStack(stack, on: id, in: sequence) } else { try setPoseStack(stack, on: id) }
        }
    }
}

extension JointOffset {
    var isRest: Bool {
        turn.normalized.angle < 1e-6 && translation.allSatisfy { abs($0) < 1e-7 } && scale.allSatisfy { abs($0 - 1) < 1e-7 }
    }
}
