import Foundation

extension Game {
    /// Give a skinned actor a ragdoll: fit a body to each described bone from
    /// the skin, join each to its parent bone, and share out the mass. Bodies
    /// are hidden colliders named `<actor>.<joint>`, and so are the joints.
    /// An existing ragdoll of the actor is replaced. The ragdoll starts at
    /// weight 0, following the animation, unless a weight is given.
    @discardableResult
    public func buildRagdoll(_ actor: String, _ description: RagdollDescription, weight: Double = 0, power: Double = 1,
                             mode: Ragdoll.Mode = .powered, drive: Joint.Spring = Ragdoll.defaultDrive,
                             follow: Bool = true, balance: Ragdoll.Balance? = nil) throws -> Ragdoll {
        func fail(_ reason: String) -> JointError { JointError("Ragdoll \(actor): \(reason)") }
        try description.validate()
        guard let entity = entities[actor] else { throw fail("no entity named \(actor)") }
        guard let model = assets.models[entity.mesh], let rig = model.scene?.rig else { throw fail("\(actor) has no skinned model") }
        guard entity.parent == nil else { throw fail("\(actor) has a parent; a ragdoll's actor stands at the root of the scene") }
        guard avatar?.entity != actor else { throw fail("\(actor) is the player's avatar, which the controller moves") }
        guard (0...1).contains(weight), (0...1).contains(power) else { throw fail("weight and power are 0...1") }
        if let reason = drive.validate() { throw fail("drive \(reason)") }
        let (order, fits, lowest) = try model.fitBones(description.bones.map(\.joint), scale: entity.scale)
        let bones = order.map { description.bones[$0] }
        try balance?.validate(actor, rig: rig, joints: Set(bones.map(\.joint)))
        let previous = ragdolls[actor]
        let reused = Set(previous?.bones.map(\.body) ?? []), reusedLinks = Set(previous?.bones.compactMap(\.link) ?? [])
        for bone in bones {
            let name = "\(actor).\(bone.joint)"
            guard entities[name] == nil || reused.contains(name) else { throw fail("an entity named \(name) is in the way") }
            guard (joints[name] == nil && !mechanisms.names(name)) || reusedLinks.contains(name)
            else { throw fail("a joint named \(name) is in the way") }
        }
        if previous != nil { removeRagdoll(actor) }

        let colliders = zip(bones, fits).map { ($0.shape ?? .fitting($1)).collider($1) }
        let shares: [Double]
        if bones.contains(where: { $0.mass != nil }) {
            let given = bones.compactMap(\.mass)
            shares = bones.map { $0.mass ?? given.reduce(0, +) / Double(given.count) }
        } else { shares = colliders.map(\.volume) }
        let total = shares.reduce(0, +), mass = description.mass ?? 70
        let turn = entity.rotation
        func world(_ point: D3) -> D3 { entity.position + turn.rotate(point) }
        var made: [String] = [], linked: [String] = []
        do {
            var record = Ragdoll(bones: [], weight: weight, power: power, mode: mode, drive: drive, follow: follow, balance: balance)
            for (n, fit) in fits.enumerated() {
                let bone = bones[n], name = "\(actor).\(bone.joint)", collider = colliders[n]
                var part = Entity(id: name, mesh: collider.mesh, position: world(fit.center), scale: collider.scale, hidden: true,
                                  body: Body(kind: .kinematic, mass: Float(max(1e-4, mass * shares[n] / total)),
                                             restitution: description.restitution ?? 0, friction: description.friction ?? 0.8,
                                             shape: collider.shape, collider: collider.settings))
                part.rotation = (turn * fit.rotation).normalized ?? .identity
                try upsert(part)
                made.append(name)
                let offset = Joint.Frame(position: fit.rotation.conjugate.rotate(fit.origin - fit.center),
                                         rotation: (fit.rotation.conjugate * fit.jointRotation).normalized ?? .identity)
                var link: String?
                if let parent = fit.parent {
                    try setBodyJoint(ragdollJoint(bone, fit, body: name, parent: made[parent], world: world, turn: turn,
                                                  friction: description.jointFriction), named: name)
                    linked.append(name)
                    link = name
                }
                record.bones.append(Ragdoll.Bone(joint: bone.joint, body: name, link: link, offset: offset, mode: bone.mode))
            }
            // The sole of the skin, which is what a fallen body's lowest point stands for.
            record.ground = abs(lowest) < 1e-3 ? 0 : -lowest
            try record.validate(actor, in: entities, joints: mechanisms.joints, assets: assets, others: ragdolls)
            ragdolls[actor] = record
            mechanisms.groups[actor] = record.bones.map(\.body)
        } catch {
            for name in linked.reversed() { try? setBodyJoint(nil, named: name) }
            for name in made.reversed() { remove(name) }
            throw error
        }
        poseRagdoll(actor)
        wakePhysics()
        return ragdolls[actor]!
    }

    /// The joint from one fitted bone to its parent, built at the rest pose so
    /// that every limit is measured from it.
    private func ragdollJoint(_ bone: RagdollDescription.Bone, _ fit: RagdollFit, body: String, parent: String,
                              world: (D3) -> D3, turn: Quaternion, friction: Double?) throws -> Joint {
        let kind = bone.kind ?? .coneTwist, axes = fit.rotation.axes
        var pin = fit.direction, up = axes.y
        if kind == .hinge {
            pin = bone.axis ?? bone.bend.map { fit.direction.crossed(with: $0) } ?? axes.y
            if pin.norm < 1e-6 { pin = axes.y }
            up = fit.direction
        }
        var joint = try self.joint(kind, a: body, b: parent, anchor: world(fit.origin), axis: turn.rotate(pin), up: turn.rotate(up))
        func limit(_ half: Double) -> Joint.Axis { Joint.Axis(.limited, limit: Joint.Limit(lower: -half, upper: half)) }
        switch kind {
        case .hinge:
            let range = bone.range ?? [-0.05, 2.4]
            joint.angular[0] = Joint.Axis(.limited, limit: Joint.Limit(lower: range[0], upper: range[1]))
        case .coneTwist:
            let swing = bone.swing ?? [0.7, 0.7]
            joint.angular = [limit(bone.twist ?? 0.5), limit(swing[0]), limit(swing[1])]
        default: break
        }
        if let friction, friction > 0 {
            for k in 0..<3 where joint.angular[k].motion != .locked { joint.angular[k].friction = friction }
        }
        if kind != .fixed { joint.drive = Joint.OrientationDrive(spring: Ragdoll.slack) }
        return joint
    }

    /// Take a ragdoll apart: its joints and its bodies leave the scene. A body
    /// that something else still refers to stays, as an ordinary body.
    public func removeRagdoll(_ actor: String) {
        guard let ragdoll = ragdolls.removeValue(forKey: actor) else { return }
        mechanisms.groups[actor] = nil
        let links = ragdoll.bones.compactMap(\.link)
        for (name, coupling) in mechanisms.couplings where links.contains(coupling.a) || links.contains(coupling.b) {
            try? setCoupling(nil, named: name)
        }
        for link in links { try? setBodyJoint(nil, named: link) }
        for bone in ragdoll.bones.reversed() {
            mechanisms.prescribed[bone.body] = nil
            remove(bone.body)
        }
        wakePhysics()
    }

    /// Change a ragdoll in place: its weight, power, modes, drive or keys.
    public func updateRagdoll(_ actor: String, _ change: (inout Ragdoll) throws -> Void) throws {
        guard var ragdoll = ragdolls[actor] else { throw JointError("\(actor) has no ragdoll") }
        let wasActive = ragdoll.balance != nil
        try change(&ragdoll)
        if !wasActive || ragdoll.balance == nil { ragdoll.controller = nil }
        try ragdoll.validate(actor, in: entities, joints: mechanisms.joints, assets: assets, others: ragdolls)
        for clock in (ragdoll.keys ?? [:]).keys where !clock.isEmpty && cutscenes[clock] == nil {
            throw JointError("Ragdoll \(actor): no sequence named \(clock) to key against")
        }
        if ragdoll.keys?.isEmpty == true { ragdoll.keys = nil }
        ragdolls[actor] = ragdoll
        mechanisms.groups[actor] = ragdoll.bones.map(\.body)
        wakePhysics()
    }
}
