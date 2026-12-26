import Foundation

/// A rotation curve triple with every key converted to a quaternion once and
/// walked into one hemisphere, so sampling a clip costs no trigonometry per key.
struct RotationSpline: Sendable {
    private let lead: Curve
    private let keys: [TrackRotation]

    init(_ channels: [Curve]) {
        lead = channels[0]
        var walked: [TrackRotation] = []
        walked.reserveCapacity(lead.keys.count)
        for k in lead.keys.indices {
            let q = TrackRotation(yaw: channels[0].keys[k].value, pitch: channels[1].keys[k].value, roll: channels[2].keys[k].value)
            walked.append(walked.last.map { q.near($0) } ?? q)
        }
        keys = walked
    }

    func value(at time: Double) -> TrackRotation {
        var t = time
        if let first = lead.keys.first, let last = lead.keys.last {
            let side = t < first.tick ? lead.before : (t > last.tick ? lead.after : nil)
            if let side, side != .hold && side != .linear { t = lead.folded(t, mode: side == .pingPong ? .pingPong : .cycle).tick }
        }
        let i = lead.segment(containing: t), key = lead.keys[i]
        guard i + 1 < keys.count, t > key.tick, key.shape != .constant else { return keys[i] }
        var u = (t - key.tick) / (lead.keys[i + 1].tick - key.tick)
        if key.shape == .linear {
            if let easing = key.easing { u = easing(u) }
            return keys[i].slerp(keys[i + 1], u)
        }
        let a = TrackRotation.control(i > 0 ? keys[i - 1] : nil, keys[i], keys[i + 1])
        let b = TrackRotation.control(keys[i], keys[i + 1], i + 2 < keys.count ? keys[i + 2] : nil)
        return TrackRotation.squad(keys[i], keys[i + 1], a, b, u)
    }
}

/// A validated pose clip bound to node indices of one imported scene.
struct AuthoredClip: Sendable {
    struct Joint: Sendable {
        let node: Int
        let rest: GLTFPose
        let rotation: RotationSpline?
        let translation, scale: [Curve]?
    }
    struct Morph: Sendable {
        let node, target: Int
        let curve: Curve
    }
    struct Root: Sendable {
        let joint: Int
        let mode: PoseRootMotion.Mode
        /// Rest frame of the root's parent, to find horizontal in model space.
        let parent, inverse: GLTFAffine
        let travel: V3
    }
    let source: PoseClip
    let joints: [Joint]
    let morphs: [Morph]
    let root: Root?

    init(_ clip: PoseClip, scene: GLTFScene) throws {
        guard let rig = scene.rig else { throw GLTFError("Pose clips need a skin") }
        source = clip
        joints = try clip.joints.map { entry in
            guard let index = rig.byName[entry.joint] else { throw GLTFError("Unknown joint \(entry.joint)") }
            let node = rig.links[index].node
            return Joint(node: node, rest: scene.poses[node], rotation: entry.rotation.map(RotationSpline.init),
                         translation: entry.translation, scale: entry.scale)
        }
        morphs = try (clip.morphs ?? []).map { morph in
            guard let node = scene.nodeNames.firstIndex(of: morph.node) else { throw GLTFError("Unknown node \(morph.node)") }
            return Morph(node: node, target: morph.target, curve: morph.curve)
        }
        if let motion = clip.rootMotion, let i = clip.joints.firstIndex(where: { $0.joint == motion.joint }),
           let curves = clip.joints[i].translation, let link = rig.byName[motion.joint] {
            let p = rig.links[link].parent
            let parent = p < 0 ? GLTFAffine.identity : rig.links[p].world
            func offset(_ t: Double) -> V3 { V3(curves.map { Float($0.value(at: t)) }) }
            var travel = parent.direction(offset(clip.duration) - offset(0))
            travel.y = 0
            root = Root(joint: i, mode: motion.mode, parent: parent, inverse: try parent.linearInverse(), travel: travel)
        } else {
            root = nil
        }
    }

    var ticks: Double { source.duration }
    var loops: Bool { source.loops }

    func drives(_ nodes: Set<Int>) -> Bool {
        joints.contains { ($0.rotation != nil || $0.translation != nil) && nodes.contains($0.node) }
    }

    /// Base animation is in seconds. Layers already have a fractional source tick.
    func apply(time: Float, to poses: inout [GLTFPose], skeleton: Set<Int>? = nil, loop: Bool = true) {
        let (tick, cycles) = (0...ticks).clipTime(Double(time) * 60, loop: loop && loops)
        apply(at: tick, cycles: cycles, to: &poses, skeleton: skeleton)
    }

    func apply(at t: Double, cycles: Double, trim: ClosedRange<Double>? = nil,
               to poses: inout [GLTFPose], skeleton: Set<Int>? = nil) {
        for (i, joint) in joints.enumerated() {
            if let skeleton, !skeleton.contains(joint.node) { continue }
            var pose = poses[joint.node]
            if let rotation = joint.rotation {
                pose.rotation = (TrackRotation(joint.rest.rotation) * rotation.value(at: t)).normalized.gltf
            }
            if let curves = joint.translation {
                var offset = V3(curves.map { Float($0.value(at: t)) })
                if let root, root.joint == i {
                    var travel = root.parent.direction(offset)
                    switch root.mode {
                    case .inPlace:
                        travel.x = 0
                        travel.z = 0
                    case .accumulate where cycles != 0:
                        var stride = root.travel
                        if let trim {
                            let delta = V3(curves.map { Float($0.value(at: trim.upperBound) - $0.value(at: trim.lowerBound)) })
                            stride = root.parent.direction(delta)
                            stride.y = 0
                        }
                        travel += stride * Float(cycles)
                    case .accumulate: break
                    }
                    offset = root.inverse.direction(travel)
                }
                pose.translation = joint.rest.translation + offset
            }
            if skeleton == nil, let curves = joint.scale {
                pose.scale = joint.rest.scale * V3(curves.map { Float($0.value(at: t)) })
            }
            poses[joint.node] = pose
        }
        guard skeleton == nil else { return }
        for morph in morphs { poses[morph.node].weights[morph.target] = Float(morph.curve.value(at: t)) }
    }
}

extension Model {
    /// A copy whose clip list holds this model's imported clips followed by
    /// the given authored clips in name order. Invalid clips are left out.
    func attaching(_ clips: [String: PoseClip]) -> Model {
        guard var scene else { return self }
        let imported = scene.clips.filter { $0.authored == nil }
        var authored: [GLTFClip] = []
        for name in clips.keys.sorted() {
            guard let clip = clips[name], !imported.contains(where: { $0.name == name }),
                  let compiled = try? AuthoredClip(clip, scene: scene) else { continue }
            authored.append(GLTFClip(name: name, authored: compiled))
        }
        scene.clips = imported + authored
        return Model(self, scene: scene)
    }

    var authoredClipNames: [String] { scene?.clips.compactMap { $0.authored == nil ? nil : $0.name } ?? [] }

    private init(_ model: Model, scene: GLTFScene) {
        parts = model.parts
        control = model.control
        self.scene = scene
    }
}
