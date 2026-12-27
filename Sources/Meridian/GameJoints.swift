import Foundation

extension Mechanisms {
    /// The joints, couplings and ragdolls of a scene being loaded, checked
    /// against its entities and against the distance joints they share names with.
    init(joints: [String: Joint], couplings: [String: JointCoupling], ragdolls: [String: Ragdoll],
         beside links: [String: DistanceJoint], in entities: [String: Entity], assets: Assets) throws {
        guard joints.count <= 4096, couplings.count <= 4096, ragdolls.count <= 256 else {
            throw SceneError.invalidSnapshot(reason: "A scene holds at most 4096 joints, 4096 couplings and 256 ragdolls")
        }
        for (name, joint) in joints {
            guard links[name] == nil else { throw JointError("Joint \(name): a distance joint already has this name") }
            try joint.validate(name, in: entities)
        }
        for (name, coupling) in couplings {
            guard links[name] == nil, joints[name] == nil else { throw JointError("Coupling \(name): a joint already has this name") }
            try coupling.validate(name, joints: joints)
        }
        for (name, ragdoll) in ragdolls { try ragdoll.validate(name, in: entities, joints: joints, assets: assets, others: ragdolls) }
        self.init(joints: joints, couplings: couplings, ragdolls: ragdolls)
    }

    /// Already checked. The bodies of one ragdoll never touch one another.
    init(joints: [String: Joint], couplings: [String: JointCoupling], ragdolls: [String: Ragdoll]) {
        self.joints = joints
        bondNames = Set(joints.compactMap { $0.value.bond == nil ? nil : $0.key })
        self.couplings = couplings
        for (name, ragdoll) in ragdolls { groups[name] = ragdoll.bones.map(\.body) }
    }

    func references(_ ids: Set<String>) -> Bool {
        joints.values.contains { ids.contains($0.a) || $0.b.map(ids.contains) == true }
    }
}

extension Joint {
    /// Whether loads kept for `self` still describe `other`: the same bodies,
    /// the same frames and the same rows. A new motor speed or drive target
    /// then resumes from what the joint already carries.
    func resumes(_ other: Joint) -> Bool {
        a == other.a && b == other.b && frameA == other.frameA && frameB == other.frameB && slots == other.slots
            && separated == other.separated
    }
}

extension Game {
    /// Six-axis joints by name. Distance joints stay in `joints`.
    public var bodyJoints: [String: Joint] { mechanisms.joints }
    /// Gear and pulley couplings between two of `bodyJoints`.
    public var couplings: [String: JointCoupling] { mechanisms.couplings }

    /// Add, replace or remove a joint. Replacing one with the same bodies,
    /// frames and rows keeps the loads it carries, so a motor or drive can be
    /// retargeted every tick.
    public func setBodyJoint(_ joint: Joint?, named name: String) throws {
        guard let joint else {
            guard mechanisms.joints[name] != nil else { return }
            if let user = mechanisms.couplings.keys.sorted().first(where: {
                mechanisms.couplings[$0]!.a == name || mechanisms.couplings[$0]!.b == name
            }) { throw JointError("Joint \(name) is used by coupling \(user). Remove the coupling first") }
            if let owner = ragdolls.keys.sorted().first(where: { ragdolls[$0]!.bones.contains { $0.link == name } }) {
                throw JointError("Joint \(name) belongs to ragdoll \(owner). Remove the ragdoll instead")
            }
            mechanisms.joints[name] = nil
            mechanisms.bondNames.remove(name)
            physicsWorld.forget(joint: name)
            wakePhysics()
            return
        }
        guard joints[name] == nil else { throw JointError("Joint \(name): a distance joint already has this name") }
        guard mechanisms.couplings[name] == nil else { throw JointError("Joint \(name): a coupling already has this name") }
        let old = mechanisms.joints[name]
        if old?.separated == true, joint.bond == nil {
            throw JointError("Reset failed bond \(name) before disabling progressive damage, or remove the joint")
        }
        guard old != nil || mechanisms.joints.count < 4096 else { throw JointError("A scene holds at most 4096 joints") }
        try joint.validate(name, in: entities)
        if old != nil {
            var changed = mechanisms.joints
            changed[name] = joint
            for (key, coupling) in mechanisms.couplings where coupling.a == name || coupling.b == name {
                try coupling.validate(key, joints: changed)
            }
        }
        mechanisms.joints[name] = joint
        if joint.bond == nil { mechanisms.bondNames.remove(name) }
        else { mechanisms.bondNames.insert(name) }
        // A new motor speed or drive target wakes what the joint holds and
        // leaves the rest of the scene asleep.
        if old?.resumes(joint) == true { for id in joint.endpoints { wakeIsland(of: id) } } else {
            physicsWorld.forget(joint: name)
            wakePhysics()
        }
    }

    /// Change a joint in place, for example its motor speed or drive target.
    public func updateBodyJoint(_ name: String, _ change: (inout Joint) throws -> Void) throws {
        guard var joint = mechanisms.joints[name] else { throw JointError("No joint named \(name)") }
        try change(&joint)
        try setBodyJoint(joint, named: name)
    }

    public func setCoupling(_ coupling: JointCoupling?, named name: String) throws {
        if let coupling {
            guard joints[name] == nil, mechanisms.joints[name] == nil
            else { throw JointError("Coupling \(name): a joint already has this name") }
            guard mechanisms.couplings[name] != nil || mechanisms.couplings.count < 4096
            else { throw JointError("A scene holds at most 4096 couplings") }
            try coupling.validate(name, joints: mechanisms.joints)
        } else if mechanisms.couplings[name] == nil { return }
        let tied = [coupling?.a, coupling?.b].compactMap { $0.flatMap { mechanisms.joints[$0] } }
        mechanisms.couplings[name] = coupling
        physicsWorld.forget(joint: name)
        for id in tied.flatMap(\.endpoints) { wakeIsland(of: id) }
        physicsSleeping = false
    }

    /// A joint between two colliders as they stand now, from a point and an
    /// axis in world space. The axis becomes the joint's X: the hinge pin, the
    /// slider rail, the twist axis of a cone or the axle of a wheel. `up`
    /// fixes the joint's Y, which is the suspension travel of a wheel.
    public func joint(_ kind: Joint.Kind, a: String, b: String? = nil, anchor: D3, axis: D3 = D3(1, 0, 0),
                      up: D3? = nil) throws -> Joint {
        guard let first = entities[a]?.resolved(in: entities) else { throw JointError("No collider named \(a)") }
        let second = try b.map { id -> Entity in
            guard let entity = entities[id]?.resolved(in: entities) else { throw JointError("No collider named \(id)") }
            return entity
        }
        guard anchor.inWorld, axis.norm > 1e-9, axis.norm < 1e9 else { throw JointError("A joint needs a finite anchor and a nonzero axis") }
        let x = axis / axis.norm
        var hint = up ?? D3(0, 1, 0)
        hint -= x * hint.projected(on: x)
        if hint.norm < 1e-6 {
            guard up == nil else { throw JointError("A joint's up direction cannot lie along its axis") }
            hint = D3(0, 0, 1) - x * x.z
            if hint.norm < 1e-6 { hint = D3(1, 0, 0) - x * x.x }
        }
        let y = hint / hint.norm
        let world = Quaternion(x: x, y: y, z: x.crossed(with: y))
        var joint = Joint(kind, a: a, b: b)
        joint.frameA = Joint.Frame(position: first.rotation.conjugate.rotate(anchor - first.position),
                                   rotation: first.rotation.conjugate * world)
        if let second {
            joint.frameB = Joint.Frame(position: second.rotation.conjugate.rotate(anchor - second.position),
                                       rotation: second.rotation.conjugate * world)
        } else {
            joint.frameB = Joint.Frame(position: anchor, rotation: world)
        }
        return joint
    }

    func validateMechanisms(_ entity: Entity, replacing old: Entity) throws {
        guard old.body?.kind != entity.body?.kind || old.solid != entity.solid || old.parent != entity.parent ||
            old.moves != entity.moves || (old.fracture != nil) != (entity.fracture != nil) else { return }
        for (name, joint) in mechanisms.joints { try joint.validate(name, in: entities) }
    }

    func mechanismsReference(_ removed: Set<String>) -> Bool {
        mechanisms.references(removed) || ragdolls.contains { removed.contains($0.key) || $0.value.bones.contains { removed.contains($0.body) } }
    }

    /// A broken joint leaves the scene, and takes the couplings on it along.
    func retireMechanisms(_ names: [String]) {
        for name in names where mechanisms.joints[name] != nil {
            mechanisms.joints[name] = nil
            mechanisms.bondNames.remove(name)
            physicsWorld.forget(joint: name)
            for key in mechanisms.couplings.keys where mechanisms.couplings[key]!.a == name || mechanisms.couplings[key]!.b == name {
                mechanisms.couplings[key] = nil
                physicsWorld.forget(joint: key)
            }
        }
    }
}
