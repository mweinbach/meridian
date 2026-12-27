import Foundation

struct CharacterControlSample: Hashable, Sendable {
    let part: CharacterPart
    let joints: [String]
    let key: CharacterKey
}

extension CharacterGroup {
    /// No control before the first key. Modes step, while consecutive keys in
    /// the same mode interpolate. Playhead fractions use the owner's clock.
    public func sample(at time: Double) -> CharacterKey? {
        var low = 0, high = keys.count
        while low < high {
            let mid = (low + high) / 2
            if Double(keys[mid].tick) <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        var key = keys[low - 1]
        guard low < keys.count, time > Double(key.tick), key.mode == keys[low].mode else { return key }
        let next = keys[low]
        guard next.local.count == key.local.count else { return nil }
        let f = (time - Double(key.tick)) / (Double(next.tick) - Double(key.tick))
        let u = Float(f)
        func turn(_ a: V4, _ b: V4) -> V4 { TrackRotation(a).slerp(TrackRotation(b), f).gltf }
        for i in key.local.indices {
            let a = key.local[i].frame, b = next.local[i].frame
            if a == b { continue }
            // Slerp the rotation and blend the residual basis in that frame.
            // A TRS decomposition alone would discard IK shear on scaled rigs.
            let lhs = TrackRotation(a.decomposed.rotation), rhs = TrackRotation(b.decomposed.rotation)
            let basis = lhs.slerp(rhs, f)
            let p = a.rotated(by: (basis * lhs.conjugate).normalized)
            let q = b.rotated(by: (basis * rhs.conjugate).normalized)
            let frame = GLTFAffine(x: mix(p.x, q.x, u), y: mix(p.y, q.y, u), z: mix(p.z, q.z, u), t: mix(a.t, b.t, u))
            key.local[i] = ControlLocal(frame)
        }
        if let a = key.goal, let b = next.goal {
            key.goal = CharacterGoal(target: mix(a.target, b.target, u), pole: mix(a.pole, b.pole, u), rotation: turn(a.rotation, b.rotation))
        }
        return key
    }

    mutating func put(_ key: CharacterKey) {
        keys.removeAll { $0.tick == key.tick }
        keys.insert(key, at: keys.firstIndex { $0.tick > key.tick } ?? keys.endIndex)
    }
}

extension LimbPose {
    /// Capture the bend plane, not just the wrist. A straight chain has no
    /// preferred plane, so give the animator a useful off-axis pole.
    func matchedGoal(_ chain: LimbChain, part: CharacterPart) -> CharacterGoal {
        let a = frames[chain.root].t, b = frames[chain.joint].t, c = frames[chain.end].t
        let axis = normalized(c - a)
        func perpendicular(_ v: V3) -> V3 { v - axis * dot(v, axis) }
        let span = length(b - a) + length(c - b)
        var bend = perpendicular(b - a)
        if length(bend) < 1e-5 * span {
            let sign: Float = part == .leftArm || part == .rightArm ? -1 : 1
            bend = perpendicular(V3(0, 0, sign))
            if length(bend) < 1e-5 { bend = perpendicular(V3(0, 1, 0)) }
        }
        return CharacterGoal(target: c, pole: b + normalized(bend) * span, rotation: frames[chain.end].decomposed.rotation)
    }
}

extension GLTFScene {
    func apply(_ control: CharacterControlSample, to local: inout [GLTFPose]) throws {
        guard let rig else { throw GLTFError("Character controls need a skin") }
        let names = control.joints
        for (name, pose) in zip(names, control.key.local) {
            guard let i = rig.byName[name] else { throw GLTFError("Missing controlled joint '\(name)'") }
            local[rig.links[i].node].matrix = pose.frame
        }
        guard let goal = control.key.goal else { return }
        guard names.count == 3, let chain = LimbChain(rig, root: names[0], joint: names[1], end: names[2]) else {
            throw GLTFError("Missing \(control.part.label) chain")
        }
        let pose = LimbPose(rig, local: local)
        let current = pose.matchedGoal(chain, part: control.part)
        guard length(pose.frames[chain.joint].t - pose.frames[chain.root].t) > 0,
              length(pose.frames[chain.end].t - pose.frames[chain.joint].t) > 0 else {
            throw GLTFError("Zero length \(control.part.label) segment")
        }
        // At an exact match use the captured frames verbatim. This also keeps
        // twist and the original bend at the fully extended singularity.
        if goal == current { return }
        let delta = (TrackRotation(goal.rotation) * TrackRotation(current.rotation).conjugate).normalized
        let alignment = GLTFAffine.trs(.zero, delta.gltf, V3(repeating: 1))
        try pose.reach(chain, target: goal.target, pole: goal.pole, alignEnd: alignment, local: &local)
    }
}
