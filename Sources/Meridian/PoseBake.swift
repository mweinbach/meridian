import Foundation

/// Editable solved offsets on the owner's clock. The source tracks and
/// constraints stay on the stack, ready to play outside this closed interval.
public struct PoseBake: Codable, Equatable, Sendable {
    public var from, to: Int
    public var joints: [JointTrack]

    public init(from: Int, to: Int, joints: [JointTrack]) {
        self.from = from
        self.to = to
        self.joints = joints
    }

    public func contains(_ tick: Double) -> Bool { Double(from) <= tick && tick <= Double(to) }

    /// Keying a solved joint edits its visible curves inside the bake only.
    public func index(of joint: String, at tick: Double) -> Int? {
        contains(tick) ? joints.firstIndex { $0.joint == joint } : nil
    }
}

extension PoseClock {
    /// A bake occupies its owner's place in solver order. A live sequence
    /// constraint can still move an actor with a world-clock bake.
    func stackWithBake(_ base: PoseSample?, _ entity: Entity) -> PoseSample? {
        guard posing, entity.poseStack?.bake != nil || shot?.poses?[entity.id]?.bake != nil else {
            return stacked(base, entity)
        }
        var clock = self
        func solvedKeys(_ stack: PoseStack?, tick: Int, sequence: String?) -> [JointSample] {
            let time = Double(tick) + fraction
            guard let stack, let bake = stack.bake, bake.contains(time) else { return [] }
            for (index, constraint) in (stack.constraints ?? []).enumerated() where !constraint.isWholeEntityConstraint {
                clock.skippedConstraints.insert(SkippedConstraint(entity: entity.id, sequence: sequence, index: index))
            }
            func vector(_ curves: [Curve]?) -> V3? { curves.map { V3($0.map { Float($0.value(at: time)) }) } }
            return bake.joints.map { track in
                JointSample(joint: track.joint, blend: .override,
                            rotation: track.rotation.map { RotationSpline($0).value(at: time).gltf },
                            translation: vector(track.translation), scale: vector(track.scale), weight: 1)
            }
        }
        let worldKeys = solvedKeys(entity.poseStack, tick: worldTick, sequence: nil)
        let sequenceKeys = playback.map { solvedKeys(shot?.poses?[entity.id], tick: $0.tick, sequence: $0.name) } ?? []
        let live = clock.stacked(base, entity)
        guard !worldKeys.isEmpty || !sequenceKeys.isEmpty else { return live }
        var result = live ?? PoseSample(current: ClipSample(clip: nil, time: 0, loop: false))
        result.worldBake = worldKeys
        result.sequenceBake = sequenceKeys
        return result
    }
}

extension Game {
    /// Sample a clip of a model at every tick and store it as an editable
    /// authored clip, keeping only the keys needed to stay within the bounds.
    /// Joints and morph weights that never leave rest are left out.
    @discardableResult
    public func convertClip(_ clip: String, model key: String, as name: String,
                            tolerance: PoseTolerance = PoseTolerance()) throws -> PoseClip {
        guard tolerance.isValid else { throw TrackError("Tolerances must be 0...1") }
        guard let scene = assets.models[key]?.scene, let rig = scene.rig else { throw TrackError("Model \(key) has no skin") }
        guard let source = scene.clips.first(where: { $0.name == clip }) else { throw SceneError.missingAsset(clip) }
        let ticks = max(1, Int((Double(source.duration) * 60).rounded(.up)))
        guard Double(ticks) <= PoseClip.maximumTicks else { throw TrackError("Clip \(clip) is longer than \(Int(PoseClip.maximumTicks)) ticks") }
        let joints = rig.links.filter { $0.name != nil && scene.poses[$0.node].matrix == nil }
        var samples = Array(repeating: JointSamples(), count: joints.count)
        let morphNodes = scene.poses.indices.filter { !scene.poses[$0].weights.isEmpty && scene.nodeNames[$0] != nil }
        var weights = morphNodes.map { Array(repeating: [Double](), count: scene.poses[$0].weights.count) }
        for t in 0...ticks {
            let time = min(Float(Double(t) / 60), source.duration)
            let local = try scene.sampled(PoseSample(current: ClipSample(clip: clip, time: time, loop: false)))
            for (j, link) in joints.enumerated() { samples[j].append(rest: scene.poses[link.node], posed: local[link.node]) }
            for (m, node) in morphNodes.enumerated() {
                for target in local[node].weights.indices { weights[m][target].append(Double(local[node].weights[target])) }
            }
        }
        var result = PoseClip(model: key, duration: Double(ticks))
        for (j, link) in joints.enumerated() {
            let (r, t, s) = try samples[j].curves(tolerance, start: 0)
            guard r != nil || t != nil || s != nil else { continue }
            result.joints.append(JointCurves(joint: link.name!, rotation: r, translation: t, scale: s))
        }
        var morphs: [MorphCurve] = []
        for (m, node) in morphNodes.enumerated() {
            for (target, values) in weights[m].enumerated() {
                let rest = Double(scene.poses[node].weights[target])
                guard values.contains(where: { abs($0 - rest) > tolerance.weight }) else { continue }
                let keep = KeyReduction.scalars(values, tolerance: tolerance.weight)
                morphs.append(MorphCurve(node: scene.nodeNames[node]!, target: target,
                                         curve: try KeyReduction.curves([values], keep: keep, start: 0)[0]))
            }
        }
        result.morphs = morphs.isEmpty ? nil : morphs
        try setPoseClip(result, named: name)
        return result
    }

    /// Joints whose local pose a constraint writes.
    static func constrainedJoints(_ constraints: [PoseConstraint], rig: GLTFRig, limits: [JointLimit]) -> [String] {
        var names: [String] = []
        func add(_ name: String?) { if let name, !names.contains(name) { names.append(name) } }
        for c in constraints {
            switch c.kind {
            case .chain:
                guard let tip = c.joint.flatMap({ rig.byName[$0] }), let root = c.root.flatMap({ rig.byName[$0] }) else { continue }
                var i = tip, path: [String] = []
                while i >= 0 {
                    if let name = rig.links[i].name { path.append(name) }
                    if i == root { break }
                    i = rig.links[i].parent
                }
                path.reversed().forEach(add)
            case .splineIK:
                guard let tip = c.joint.flatMap({ rig.byName[$0] }),
                      let chain = PoseConstraint.ancestorChain(rig: rig, tip: tip, length: c.chainLength ?? 1) else { continue }
                for link in chain { add(rig.links[link].name) }
            case .aim, .copyTransform, .childOf, .copyScale, .limitLocation, .limitScale, .floor, .followPath,
                 .stretchTo, .dampedTrack, .limitDistance, .copyLocation, .copyRotation: add(c.joint)
            case .limitRotation: break
            }
            // Some solvers clamp the entire set of limits, even on bones
            // outside the named chain. The chain solvers clamp their own links.
            switch c.kind {
            case .aim, .copyTransform, .childOf, .limitRotation, .followPath, .copyRotation, .dampedTrack, .stretchTo:
                for limit in (c.limits ?? []) + limits where rig.byName[limit.joint] != nil { add(limit.joint) }
            default: break
            }
        }
        return names
    }

    /// Record the result of the joint constraints as an editable range of
    /// override keys. Source keys and constraints remain available at every
    /// other time. Remove the bake to return to the original motion.
    @discardableResult
    public func bakePose(of id: String, sequence: String? = nil, from start: Int? = nil, through end: Int? = nil,
                         tolerance: PoseTolerance = PoseTolerance()) throws -> [String] {
        guard tolerance.isValid else { throw TrackError("Tolerances must be 0...1") }
        guard let entity = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, so its pose cannot be baked") }
        let span: ClosedRange<Int>
        if let sequence {
            guard let shot = cutscenes[sequence] else { throw SceneError.missingAsset(sequence) }
            span = 0...shot.duration
        } else {
            span = 0...1_000_000_000
        }
        let first = start ?? span.lowerBound, last = end ?? (sequence == nil ? tick : span.upperBound)
        guard span.contains(first), span.contains(last), first <= last, last - first <= Int(PoseClip.maximumTicks) else {
            throw TrackError("Bake range \(first)...\(last) must lie in \(span.lowerBound)...\(span.upperBound), at most \(Int(PoseClip.maximumTicks)) ticks")
        }
        guard var stack = sequence == nil ? entity.poseStack : cutscenes[sequence!]?.poses?[id] else {
            throw TrackError("\(id) has no pose stack to bake")
        }
        guard let scene = assets.models[entity.mesh]?.scene, let rig = scene.rig else { throw TrackError("\(id) has no skinned model") }
        guard stack.bake == nil else { throw TrackError("Remove the existing bake before baking again") }
        let baked = (stack.constraints ?? []).filter { !$0.isWholeEntityConstraint }
        let names = Self.constrainedJoints(baked, rig: rig, limits: scene.jointLimits)
        guard !names.isEmpty else { throw TrackError("\(id) has no joint constraints to bake") }
        guard names.count <= PoseStack.maximumJointTracks else { throw TrackError("Baking would exceed \(PoseStack.maximumJointTracks) joint tracks") }
        let nodes = names.map { rig.links[rig.byName[$0]!].node }
        var samples = Array(repeating: JointSamples(), count: names.count)
        for t in first...last {
            let (_, _, local) = try evaluatedPose(id, clock: evaluationClock(sequence: sequence, tick: t))
            for (n, node) in nodes.enumerated() {
                samples[n].append(rest: scene.poses[node], posed: local[node])
            }
        }
        var tracks = [JointTrack]()
        for (n, name) in names.enumerated() {
            let (r, t, s) = try samples[n].curves(tolerance, start: Double(first), keepAll: true)
            tracks.append(JointTrack(joint: name, blend: .override, rotation: r, translation: t, scale: s))
        }
        stack.bake = PoseBake(from: first, to: last, joints: tracks)
        if let sequence { try setPoseStack(stack, on: id, in: sequence) } else { try setPoseStack(stack, on: id) }
        return names
    }

    /// Discard just the baked keys, including any edits made to those keys.
    @discardableResult
    public func removePoseBake(of id: String, sequence: String? = nil) throws -> [String] {
        guard var stack = sequence == nil ? entities[id]?.poseStack : cutscenes[sequence!]?.poses?[id], let bake = stack.bake else {
            throw TrackError("\(id) has no pose bake to remove")
        }
        stack.bake = nil
        if let sequence { try setPoseStack(stack, on: id, in: sequence) } else { try setPoseStack(stack, on: id) }
        return bake.joints.map(\.joint)
    }
}
