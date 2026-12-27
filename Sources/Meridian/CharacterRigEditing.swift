import Foundation

extension Game {
    /// Match a control from the evaluated pose, then optionally move it. FK
    /// rotations and translations are offsets from rest. IK points and tip
    /// angles are absolute in model space. One stack replacement per gesture.
    @discardableResult
    public func keyCharacterControl(on id: String, sequence: String? = nil, part: CharacterPart, at tick: Int,
                                    mode: CharacterMode, target: V3? = nil, pole: V3? = nil,
                                    joint: String? = nil, rotation: D3? = nil, translation: D3? = nil) throws -> CharacterKey {
        guard tick >= 0, Double(tick) <= Curve.tickLimit else { throw TrackError("Control tick must be in 0...1000000000") }
        guard var controls = try characterRig(on: id, sequence: sequence),
              let i = controls.groups.firstIndex(where: { $0.part == part }) else {
            throw TrackError("Map the \(part.label) group first")
        }
        let stack: PoseStack?
        if let sequence { stack = cutscenes[sequence]?.poses?[id] } else { stack = entities[id]?.poseStack }
        let group = controls.groups[i]
        guard !group.joints.contains(where: { stack?.bakeTrack(for: $0, at: Double(tick)) != nil }) else {
            throw TrackError("Mute or remove the pose take before editing its controls")
        }
        guard group.joints.count == part.roles.count else { throw TrackError("Incomplete \(part.label) mapping") }
        let clock = try evaluationClock(sequence: sequence, tick: tick)
        let (_, scene, local) = try evaluatedPose(id, clock: clock)
        guard let rig = scene.rig else { throw TrackError("Character controls need a skin") }
        let indices = try group.joints.map { name -> Int in
            guard let link = rig.byName[name] else { throw TrackError("Missing controlled joint '\(name)'") }
            return link
        }
        let previous = group.sample(at: Double(tick))
        var key = CharacterKey(tick: tick, goal: nil, local: indices.map { ControlLocal(local[rig.links[$0].node].transform) })
        if let r = rotation, !r.validRigAngles { throw TrackError("Control rotation needs finite yaw, pitch and roll in radians") }

        switch mode {
        case .fk:
            guard target == nil, pole == nil else { throw TrackError("Target and pole need IK") }
                if rotation != nil || translation != nil || joint != nil {
                guard let name = joint ?? (part.isLimb ? nil : group.joints.first),
                      let slot = group.joints.firstIndex(of: name) else { throw TrackError("Choose an FK joint in \(part.label)") }
                let rest = scene.poses[rig.links[indices[slot]].node].transform
                var transform = key.local[slot].frame
                if let rotation {
                    let desired = TrackRotation(rest.decomposed.rotation) * rotation.controlTurn
                    let delta = desired * TrackRotation(transform.decomposed.rotation).conjugate
                    transform = transform.rotated(by: delta.normalized)
                }
                if let translation { transform.t = rest.t + V3(translation) }
                key.local[slot] = ControlLocal(transform)
            }
        case .ik:
            guard part.isLimb, joint == nil, translation == nil,
                  let chain = LimbChain(rig, root: indices[0], joint: indices[1], end: indices[2]) else {
                throw TrackError("IK needs an arm or leg and a model-space target or pole, without an FK joint or translation")
            }
            var goal: CharacterGoal
            if let previous, let active = previous.goal {
                // Keep the authored pole, including on straight or unreachable frames.
                goal = active
                key.local = previous.local
            } else {
                let pose = LimbPose(rig, local: local)
                goal = pose.matchedGoal(chain, part: part)
            }
            if let target { goal.target = target }
            if let pole { goal.pole = pole }
            if let rotation { goal.rotation = rotation.controlTurn.gltf }
            key.goal = goal
        }

        // If the switch splits an existing interpolation, end the outgoing
        // segment on its old value one tick earlier. Never change older keys.
        if let previous, previous.mode != mode, tick > 0, let hold = group.sample(at: Double(tick - 1)),
           hold.tick < tick - 1, group.keys.contains(where: { $0.tick >= tick }) {
            controls.groups[i].put(CharacterKey(tick: tick - 1, goal: hold.goal, local: hold.local))
        }
        controls.groups[i].put(key)
        if key.goal != nil {
            // Check the animated segment lengths before publishing an IK edit.
            // An otherwise valid mapped limb may be collapsed by a source clip.
            var candidate = local
            try scene.apply(CharacterControlSample(part: part, joints: group.joints, key: key), to: &candidate)
        }
        try storeCharacterRig(controls, on: id, sequence: sequence)
        return key
    }

    /// Omit the tick to clear this group's animation and reveal its original inputs.
    public func deleteCharacterKey(on id: String, sequence: String? = nil, part: CharacterPart, at tick: Int? = nil) throws {
        guard var controls = try characterRig(on: id, sequence: sequence),
              let i = controls.groups.firstIndex(where: { $0.part == part }) else {
            throw TrackError("Map the \(part.label) group first")
        }
        if let tick, !controls.groups[i].keys.contains(where: { $0.tick == tick }) {
            throw TrackError("No \(part.label) key at \(tick)")
        }
        controls.groups[i].keys.removeAll { tick == nil || $0.tick == tick }
        try storeCharacterRig(controls, on: id, sequence: sequence)
    }
}

private extension D3 {
    var validRigAngles: Bool { (0..<3).allSatisfy { abs(self[$0]) <= PoseClip.rotationLimit } }
    var controlTurn: TrackRotation { TrackRotation(yaw: x, pitch: y, roll: z) }
}

extension CharacterRig {
    /// The standard pose tools, gizmo, mirrored paste and jointKey all use
    /// keyPose. Route them to active FK controls instead of writing curves
    /// underneath a held control. IK edits go through the goal and pole.
    mutating func writeControlOffsets(_ offsets: [String: JointOffset], at tick: Double, channels: Set<PoseChannel>?,
                                      scene: GLTFScene) throws -> Set<String> {
        guard let rig = scene.rig else { throw TrackError("Missing skin") }
        var handled = Set<String>()
        for i in groups.indices {
            let group = groups[i]
            guard let sampled = group.sample(at: tick), group.joints.contains(where: { offsets[$0] != nil }) else { continue }
            guard sampled.mode == .fk else { throw TrackError("Move the \(group.controller) IK control or match to FK first") }
            guard tick.rounded() == tick, tick <= Curve.tickLimit else { throw TrackError("Character controls key on whole ticks in range") }
            var local = sampled.local
            for (slot, name) in group.joints.enumerated() {
                guard let offset = offsets[name], let index = rig.byName[name] else { continue }
                let rest = scene.poses[rig.links[index].node].transform.decomposed
                var frame = local[slot].frame
                let pose = frame.decomposed
                if channels?.contains(.rotation) != false {
                    guard offset.rotation.count == 3, offset.rotation.allSatisfy({ abs($0) <= PoseClip.rotationLimit }) else {
                        throw TrackError("Invalid \(name) rotation")
                    }
                    let desired = TrackRotation(rest.rotation) * offset.turn
                    frame = frame.rotated(by: (desired * TrackRotation(pose.rotation).conjugate).normalized)
                }
                if channels?.contains(.translation) != false {
                    guard offset.translation.count == 3 else { throw TrackError("Expected three translation values") }
                    frame.t = rest.translation + V3(offset.translation.map { Float($0) })
                }
                if channels?.contains(.scale) != false {
                    guard offset.scale.count == 3, offset.scale.allSatisfy(PoseClip.scaleRange.contains) else {
                        throw TrackError("Expected three positive scale values")
                    }
                    let factor = rest.scale * V3(offset.scale.map { Float($0) }) / pose.scale
                    frame.x *= factor.x
                    frame.y *= factor.y
                    frame.z *= factor.z
                }
                local[slot] = ControlLocal(frame)
                handled.insert(name)
            }
            groups[i].put(CharacterKey(tick: Int(tick), goal: nil, local: local))
        }
        return handled
    }
}
