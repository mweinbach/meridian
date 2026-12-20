import Foundation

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
    static func constrainedJoints(_ constraints: [PoseConstraint], rig: GLTFRig) -> [String] {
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
            case .limitRotation: (c.limits ?? []).forEach { add($0.joint) }
            }
        }
        return names
    }

    /// Replace an actor's joint constraints with override joint keys holding
    /// their result on every tick of a range, on the world clock or a
    /// sequence's. Whole-entity copies, layers and reaches stay live. Tracks
    /// already on baked joints are replaced; outside the range a weight curve
    /// switches the baked keys off. Returns the baked joint names.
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
        guard let rig = assets.models[entity.mesh]?.scene?.rig else { throw TrackError("\(id) has no skinned model") }
        let baked = (stack.constraints ?? []).filter { $0.joint != nil || $0.kind == .limitRotation || $0.kind == .splineIK }
        let names = Self.constrainedJoints(baked, rig: rig)
        guard !names.isEmpty else { throw TrackError("\(id) has no joint constraints to bake") }
        var samples = Array(repeating: JointSamples(), count: names.count)
        for t in first...last {
            let (_, scene, local) = try evaluatedPose(id, clock: evaluationClock(sequence: sequence, tick: t))
            for (n, name) in names.enumerated() {
                let node = rig.links[rig.byName[name]!].node
                samples[n].append(rest: scene.poses[node], posed: local[node])
            }
        }
        var weight: Curve?
        if first > span.lowerBound || last < span.upperBound {
            var keys: [CurveKey] = []
            if first > span.lowerBound { keys.append(CurveKey(tick: Double(first - 1), value: 0, interpolation: .constant)) }
            keys.append(CurveKey(tick: Double(first), value: 1, interpolation: .constant))
            if last < span.upperBound { keys.append(CurveKey(tick: Double(last + 1), value: 0, interpolation: .constant)) }
            weight = Curve(keys: keys)
        }
        var tracks = (stack.joints ?? []).filter { !names.contains($0.joint) }
        for (n, name) in names.enumerated() {
            let (r, t, s) = try samples[n].curves(tolerance, start: Double(first), keepAll: true)
            let moved = s.map { _ in samples[n].scale.contains { (($0 - D3(1, 1, 1)) * ($0 - D3(1, 1, 1))).sum() > 1e-12 } } ?? false
            tracks.append(JointTrack(joint: name, blend: .override, rotation: r, translation: t, scale: moved ? s : nil, weight: weight))
        }
        guard tracks.count <= PoseStack.maximumJointTracks else { throw TrackError("Baking would exceed \(PoseStack.maximumJointTracks) joint tracks") }
        stack.joints = tracks
        let kept = (stack.constraints ?? []).filter { $0.joint == nil && $0.kind != .limitRotation && $0.kind != .splineIK }
        stack.constraints = kept.isEmpty ? nil : kept
        if let sequence { try setPoseStack(stack, on: id, in: sequence) } else { try setPoseStack(stack, on: id) }
        return names
    }
}
