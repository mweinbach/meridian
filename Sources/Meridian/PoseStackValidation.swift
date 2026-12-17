import Foundation

extension Assets {
    /// Structural checks against the actor's own model. References to other
    /// entities are checked by the game, which knows the scene.
    func validatePoseStack(_ stack: PoseStack, on entity: Entity, span: ClosedRange<Double>? = nil) throws {
        func fail(_ text: String) -> TrackError { TrackError("Pose stack on \(entity.id): \(text)") }
        let layers = stack.layers ?? [], tracks = stack.joints ?? [], constraints = stack.constraints ?? []
        guard layers.count <= PoseStack.maximumLayers, tracks.count <= PoseStack.maximumJointTracks,
              constraints.count <= PoseStack.maximumConstraints else {
            throw fail("at most \(PoseStack.maximumLayers) layers, \(PoseStack.maximumJointTracks) joint tracks and \(PoseStack.maximumConstraints) constraints")
        }
        let model = models[entity.mesh], scene = model?.scene, rig = scene?.rig
        if stack.posesJoints && rig == nil { throw fail("layers, joint keys and joint constraints need a skinned model") }
        let range = span ?? -Curve.tickLimit...Curve.tickLimit
        func unit(_ curve: Curve?, _ what: String) throws {
            guard let curve else { return }
            try PoseClip.check([curve], what, count: 1, span: range, range: 0...1, fail)
        }
        func joint(_ name: String, _ what: String) throws -> Int {
            guard let rig, let i = rig.byName[name] else { throw fail("\(what) names no joint '\(name)'") }
            return i
        }
        for (n, layer) in layers.enumerated() {
            guard model?.animations.contains(layer.clip) == true else { throw fail("layer \(n) clip '\(layer.clip)' is not on \(entity.mesh)") }
            guard (-16...16).contains(layer.speed ?? 1), abs(layer.offset ?? 0) <= 1e6, abs(layer.start ?? 0) <= 1_000_000_000 else {
                throw fail("layer \(n) needs speed in -16...16, |offset| ≤ 1e6 s and |start| ≤ 1e9 ticks")
            }
            for name in layer.mask?.names ?? [] { _ = try joint(name, "layer \(n) mask") }
            guard layer.mask?.weights?.values.allSatisfy({ (0...1).contains($0) }) != false else { throw fail("layer \(n) mask weights must be 0...1") }
            try unit(layer.weight, "layer \(n) weight")
        }
        var keyed = Set<String>()
        for track in tracks {
            let i = try joint(track.joint, "joint track")
            guard keyed.insert(track.joint).inserted else { throw fail("joint \(track.joint) has two tracks") }
            guard scene?.poses[rig!.links[i].node].matrix == nil else { throw fail("joint \(track.joint) uses a fixed matrix") }
            guard track.rotation != nil || track.translation != nil || track.scale != nil else { throw fail("joint track \(track.joint) has no curves") }
            let additive = track.blend == .additive
            if let r = track.rotation {
                try PoseClip.check(r, "\(track.joint).rotation", span: range, range: -PoseClip.rotationLimit...PoseClip.rotationLimit, fail)
                try PoseClip.shareTicks(r, "\(track.joint).rotation", fail)
            }
            if let t = track.translation {
                try PoseClip.check(t, "\(track.joint).translation", span: range, range: -PoseClip.translationLimit...PoseClip.translationLimit, fail)
            }
            if let s = track.scale {
                try PoseClip.check(s, "\(track.joint).scale", span: range, range: additive ? 1e-4...1e4 : PoseClip.scaleRange, fail)
            }
            try unit(track.weight, "joint track \(track.joint) weight")
        }
        for (n, c) in constraints.enumerated() {
            let what = "constraint \(n) (\(c.kind.rawValue))"
            guard (1...64).contains(c.iterations ?? 16) else { throw fail("\(what) needs 1...64 iterations") }
            for v in [c.axis, c.up].compactMap({ $0 }) {
                guard v.x.isFinite && v.y.isFinite && v.z.isFinite, length(v) > 1e-6 else { throw fail("\(what) axes must be finite and nonzero") }
            }
            for t in c.targets {
                guard t.offset?.inWorld != false, t.turn.map({ $0.count == 3 && $0.allSatisfy { $0.isFinite && abs($0) <= 1000 } }) != false
                else { throw fail("\(what) target offset or turn is out of range") }
                if t.camera == true {
                    guard t.entity == nil, t.joint == nil else { throw fail("\(what) camera target can't also name an entity or joint") }
                } else if t.entity == nil, let name = t.joint {
                    _ = try joint(name, what)
                }
            }
            for limit in c.limits ?? [] {
                _ = try joint(limit.joint, what)
                guard limit.isValid else { throw fail("\(what) limit on \(limit.joint) needs ordered yaw, pitch and roll bounds within ±2π") }
            }
            try unit(c.influence, "\(what) influence")
            switch c.kind {
            case .chain:
                guard let tip = c.joint, let base = c.root, c.target != nil else { throw fail("\(what) needs joint, root and target") }
                let end = try joint(tip, what), start = try joint(base, what)
                var i = rig!.links[end].parent, links = 1
                while i >= 0 && i != start { i = rig!.links[i].parent; links += 1 }
                guard i == start, links <= PoseConstraint.maximumChain else {
                    throw fail("\(what) root must be an ancestor of the joint within \(PoseConstraint.maximumChain) links")
                }
            case .aim:
                guard let name = c.joint, c.target != nil else { throw fail("\(what) needs joint and target") }
                _ = try joint(name, what)
            case .copyTransform:
                guard c.target != nil, c.position != false || c.rotation != false else { throw fail("\(what) needs a target and a channel") }
                if let name = c.joint { _ = try joint(name, what) }
                else if entity.parent != nil || entity.collides { throw fail("\(what) moves the whole entity, so it must be an unparented, non-colliding root") }
                else if c.target?.entity == nil && c.target?.camera != true && c.target?.joint != nil {
                    throw fail("\(what) on the whole entity can't follow one of its own joints")
                }
            case .limitRotation:
                guard !(c.limits ?? []).isEmpty else { throw fail("\(what) needs limits") }
            }
        }
    }
}

extension Assets {
    /// Targets named by an entity's stack must exist, and a named joint must
    /// be on that entity's model. The owner may be about to replace itself.
    func validatePoseReferences(_ owner: Entity, in entities: [String: Entity]) throws {
        guard let stack = owner.poseStack else { return }
        try validatePoseReferences(stack, owner: owner, in: entities)
    }

    func validatePoseReferences(_ stack: PoseStack, owner: Entity, in entities: [String: Entity]) throws {
        for (n, c) in (stack.constraints ?? []).enumerated() {
            for target in c.targets {
                guard let id = target.entity else { continue }
                guard let other = id == owner.id ? owner : entities[id], id != owner.id || c.joint != nil else {
                    throw TrackError("Pose stack on \(owner.id): constraint \(n) target '\(id)' does not exist")
                }
                if let joint = target.joint, models[other.mesh]?.jointNames.contains(joint) != true {
                    throw TrackError("Pose stack on \(owner.id): constraint \(n) target \(id) has no joint '\(joint)'")
                }
            }
        }
    }
}
