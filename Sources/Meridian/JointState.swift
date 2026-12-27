import Foundation

/// What a joint is doing now: where each axis stands, how far the locked
/// axes have drifted, and the load it carried over the last solved tick.
public struct JointState: Codable, Equatable, Sendable {
    public enum Stop: String, Codable, Sendable { case free, lower, upper }

    public struct Axis: Codable, Equatable, Sendable {
        public var name: String
        public var motion: Joint.Motion
        /// Metres along a linear axis, radians about an angular one.
        public var value: Double
        /// Metres or radians per second.
        public var rate: Double
        /// Which stop a limited axis rests against. Two swings that form a
        /// cone both report `upper` at its edge.
        public var stop: Stop
        /// Newtons or newton-metres from this axis's lock, stop, motor,
        /// friction and spring together, positive towards larger values.
        public var load: Double
    }

    public var kind: Joint.Kind
    public var a: String
    public var b: String?
    public var axes: [Axis]
    /// How far the locked and limited axes are outside what the joint
    /// allows: metres for the linear ones, radians for the angular ones.
    public var error, angularError: Double
    /// Net force in newtons and torque in newton-metres the joint transmits.
    public var force, torque: Double
    /// Angle between the two twist axes, and the cone's limit in that direction.
    public var swing: Double
    public var swingLimit: Double?
    /// Fraction of the breaking load in use, when the joint can break.
    public var strain: Double?
    public var bond: BondDamage?
}

extension Game {
    /// Names of every joint: distance joints, six-axis joints and couplings.
    public var jointNames: [String] { (Array(joints.keys) + Array(mechanisms.joints.keys) + Array(mechanisms.couplings.keys)).sorted() }

    /// Loads in rows as the solver keeps them, or nil before the first solved tick.
    func keptLoads(_ name: String) -> [Double]? {
        physicsWorld.jointLoads[name] ?? physicsWorld.pending?.joints?[name]
    }

    /// Where a collider is and how the body carrying it moves.
    private func carrier(_ id: String?) -> (position: D3, rotation: Quaternion, centre: D3, motion: RigidMotion) {
        guard let id, let source = entities[id], let shape = source.resolved(in: entities)
        else { return (.zero, .identity, .zero, RigidMotion()) }
        let owner = Physics.dynamicOwner(source, in: entities).flatMap { entities[$0] } ?? shape
        var motion = RigidMotion(linear: owner.velocity, angular: D3(owner.body?.angularVelocity ?? .zero))
        if owner.body?.kind != .dynamic {
            motion = mechanisms.prescribed[owner.id] ?? RigidMotion(linear: owner.velocity, angular: D3(0, -Double(owner.spin), 0))
        }
        return (shape.position, shape.rotation, owner.position, motion)
    }

    func jointPose(_ joint: Joint) -> JointPose {
        let a = carrier(joint.a), b = carrier(joint.b)
        return JointPose(joint, positionA: a.position, orientationA: a.rotation, positionB: b.position, orientationB: b.rotation)
    }

    public func jointState(named name: String) -> JointState? {
        guard let joint = mechanisms.joints[name] else { return nil }
        let a = carrier(joint.a), b = carrier(joint.b)
        let pose = JointPose(joint.deformed, positionA: a.position, orientationA: a.rotation, positionB: b.position,
                             orientationB: b.rotation)
        let point = a.position + pose.ra
        let sliding = a.motion.velocity(at: point - a.centre) - b.motion.velocity(at: point - b.centre)
        let turning = a.motion.angular - b.motion.angular
        let slots = joint.slots, loads = joint.separated ? nil : keptLoads(name), all = joint.linear + joint.angular
        let limit = joint.cone ? pose.coneLimit(joint) : nil
        var axes = [JointState.Axis](), error = D3.zero, angular = D3.zero
        var force = D3.zero, torque = D3.zero
        for k in 0..<6 {
            let value = pose.coordinate(k), axis = pose.axis(k)
            var stop = JointState.Stop.free, outside = 0.0
            if joint.cone && k >= 4 {
                if let limit, pose.swing >= limit - 0.002 { stop = .upper }
                if k == 4, let limit { outside = max(0, pose.swing - limit) }
            } else if all[k].motion == .locked {
                outside = value
            } else if let range = all[k].limit {
                if value <= range.lower + 0.002 { stop = .lower } else if value >= range.upper - 0.002 { stop = .upper }
                outside = value < range.lower ? value - range.lower : max(0, value - range.upper)
            }
            if !joint.separated {
                if k < 3 { error[k] = outside } else { angular[k - 3] = outside }
            }
            var load = 0.0
            if let loads, loads.count == slots.count {
                for (n, slot) in slots.enumerated() where slot.role != .drive && slot.axis == k { load += loads[n] }
            }
            if k < 3 { force += axis * load } else { torque += axis * load }
            axes.append(JointState.Axis(name: Joint.axisNames[k], motion: all[k].motion, value: value,
                                        rate: (k < 3 ? sliding : turning).projected(on: axis), stop: stop, load: load))
        }
        if let loads, loads.count == slots.count {
            // The drive keeps one torque in world axes across its three rows.
            for (n, slot) in slots.enumerated() where slot.role == .drive { torque[slot.axis] += loads[n] }
        }
        var strain: Double?
        if let most = joint.breakForce { strain = force.norm / most }
        if let most = joint.breakTorque { strain = max(strain ?? 0, torque.norm / most) }
        return JointState(kind: joint.kind, a: joint.a, b: joint.b, axes: axes, error: error.norm, angularError: angular.norm,
                          force: force.norm, torque: torque.norm, swing: pose.swing, swingLimit: limit, strain: strain,
                          bond: joint.bond.map { _ in joint.bondDamage ?? BondDamage() })
    }

    /// The largest drift of any six-axis joint, in metres and radians.
    public var jointError: (linear: Double, angular: Double) {
        var worst = (linear: 0.0, angular: 0.0)
        for name in mechanisms.joints.keys {
            guard let state = jointState(named: name) else { continue }
            worst = (max(worst.linear, state.error), max(worst.angular, state.angularError))
        }
        return worst
    }
}

/// What a coupling is doing now.
public struct CouplingState: Codable, Equatable, Sendable {
    public var kind: JointCoupling.Kind
    public var a, b: String
    /// Force or torque carried along A's axis; B's carries `ratio` times it.
    /// A pulley's is negative when the cord is taut and zero when slack.
    public var load: Double
    /// A gear: how far the pair has slipped out of mesh, in A's units.
    /// A pulley: `qA + ratio · qB − length`, negative when the cord is slack.
    public var error: Double
}

extension Game {
    public func couplingState(named name: String) -> CouplingState? {
        guard let coupling = mechanisms.couplings[name], let a = mechanisms.joints[coupling.a],
              let b = mechanisms.joints[coupling.b], let i = Joint.axisNames.firstIndex(of: coupling.axisA),
              let j = Joint.axisNames.firstIndex(of: coupling.axisB) else { return nil }
        let kept = keptLoads(name) ?? []
        var error = kept.count > 1 ? kept[1] : 0
        if coupling.kind == .pulley {
            error = jointPose(a).coordinate(i) + coupling.ratio * jointPose(b).coordinate(j) - (coupling.length ?? 0)
        }
        return CouplingState(kind: coupling.kind, a: coupling.a, b: coupling.b, load: kept.first ?? 0, error: error)
    }

    public func couplingLoad(named name: String) -> Double? { couplingState(named: name)?.load }
}
