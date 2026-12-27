import Foundation

/// One solver row a joint may emit. The order depends only on the
/// definition, never on the pose, so the load kept for a row always returns
/// to the same row: locked and limited axes first, linear before angular,
/// then motors and springs, then the orientation drive.
struct JointSlot: Equatable {
    enum Role { case lock, limit, cone, motor, spring, drive }
    let role: Role
    /// 0...2 linear and 3...5 angular. The cone covers both swings and is
    /// listed under the first; the drive lists B's three axes as 0...2.
    let axis: Int
}

extension Joint {
    static let maximumRows = 16

    /// Two limited swings with symmetric ranges share one elliptical cone
    /// instead of two flat stops, so a shoulder has no corners.
    var cone: Bool {
        guard angular.count == 3, angular[1].motion == .limited, angular[2].motion == .limited,
              let y = angular[1].limit, let z = angular[2].limit else { return false }
        return y.lower == -y.upper && z.lower == -z.upper
    }

    var slots: [JointSlot] {
        var result = [JointSlot]()
        let all = linear + angular
        for k in 0..<6 {
            if k == 4 && cone {
                result.append(JointSlot(role: .cone, axis: 4))
                break
            }
            if all[k].motion == .locked { result.append(JointSlot(role: .lock, axis: k)) }
            else if all[k].motion == .limited { result.append(JointSlot(role: .limit, axis: k)) }
        }
        for k in 0..<6 {
            if all[k].motor != nil || all[k].friction != nil { result.append(JointSlot(role: .motor, axis: k)) }
            if all[k].spring != nil { result.append(JointSlot(role: .spring, axis: k)) }
        }
        if drive != nil { for k in 0..<3 { result.append(JointSlot(role: .drive, axis: k)) } }
        return result
    }

    /// Whether any of its rows is a rigid lock, the rows solved together.
    var locks: Bool { (linear + angular).contains { $0.motion == .locked } }

    func validate(_ name: String, in entities: [String: Entity]) throws {
        func fail(_ reason: String) -> JointError { JointError("Joint \(name): \(reason)") }
        guard !name.isEmpty, name.count <= 160 else { throw JointError("A joint name has 1 to 160 characters") }
        guard linear.count == 3, angular.count == 3 else { throw fail("needs three linear and three angular axes") }
        guard frameA.position.inWorld, frameB.position.inWorld, frameA.rotation.isValid, frameB.rotation.isValid
        else { throw fail("frames need a position within the world and a unit rotation") }
        for k in 0..<6 {
            let axis = k < 3 ? linear[k] : angular[k - 3], label = Self.axisNames[k], turning = k >= 3
            let unit = turning ? "rad" : "m", force = turning ? "N·m" : "N"
            // A swing is measured from the twist axis and loses meaning at a
            // right angle, unless both swings form a cone, which reaches further.
            let reach = !turning ? 1e9 : k == 3 ? Double.pi : cone ? 3.1 : 1.55
            switch (axis.motion, axis.limit) {
            case (.limited, nil): throw fail("\(label) is limited and needs a limit")
            case (.free, .some), (.locked, .some): throw fail("\(label) has a limit but its motion is \(axis.motion.rawValue)")
            default: break
            }
            if let limit = axis.limit {
                guard limit.lower <= limit.upper, limit.lower >= -reach, limit.upper <= reach
                else { throw fail("\(label) limit needs lower ≤ upper within ±\(reach) \(unit)") }
                guard (0...1).contains(limit.restitution ?? 0) else { throw fail("\(label) limit restitution is 0...1") }
                guard limit.stiffness.map({ $0 > 0 && $0 <= 1e15 }) != false, (0...1e15).contains(limit.damping ?? 0)
                else { throw fail("\(label) limit stiffness is above 0 and damping at least 0, both at most 1e15") }
                guard limit.damping == nil || limit.stiffness != nil else { throw fail("\(label) limit damping needs a stiffness") }
            }
            if axis.motion == .locked, axis.motor != nil || axis.spring != nil || axis.friction != nil {
                throw fail("\(label) is locked and cannot take a motor, spring or friction")
            }
            if let motor = axis.motor {
                guard abs(motor.velocity) <= 1e6, (0...1e15).contains(motor.maxForce)
                else { throw fail("\(label) motor needs a speed within ±1e6 and a maxForce of 0...1e15 \(force)") }
                guard axis.friction == nil
                else { throw fail("\(label) has a motor, which already resists up to its maxForce; remove friction") }
            }
            guard (0...1e15).contains(axis.friction ?? 0) else { throw fail("\(label) friction is 0...1e15 \(force)") }
            if let spring = axis.spring {
                if let reason = spring.validate() { throw fail("\(label) spring \(reason)") }
                guard abs(spring.target) <= (turning ? Double.pi : 1e9)
                else { throw fail("\(label) spring target is within ±\(turning ? "π rad" : "1e9 m")") }
            }
        }
        if let drive {
            guard drive.target.isValid else { throw fail("drive target must be a unit quaternion") }
            if let reason = drive.spring.validate() { throw fail("drive \(reason)") }
        }
        guard breakForce.map({ (0.0001...1e15).contains($0) }) != false,
              breakTorque.map({ (0.0001...1e15).contains($0) }) != false
        else { throw fail("breakForce and breakTorque are 0.0001...1e15") }
        if let bond {
            guard kind == .fixed, (linear + angular).allSatisfy({ $0.motion == .locked }), drive == nil,
                  slots.count == 6,
                  breakForce != nil || breakTorque != nil else {
                throw fail("a progressive bond needs a fixed joint with six locks and breakForce or breakTorque")
            }
            guard bond.isValid else { throw fail(BondMaterial.requirements) }
        }
        if let bondDamage, bond == nil || !bondDamage.isValid { throw fail("invalid bond damage history") }
        if bondDamage?.slip != nil, !deformed.frameB.position.inWorld {
            throw fail("the bond's permanent set moves frame B outside the world")
        }
        let count = slots.count
        guard count <= Self.maximumRows else { throw fail("uses \(count) solver rows; at most \(Self.maximumRows)") }
        guard count > 0 else { throw fail("leaves every axis free and has no motor, spring or friction") }
        guard a != b else { throw fail("connects \(a) to itself") }
        for id in [a, b].compactMap({ $0 }) {
            guard let entity = entities[id] else { throw fail("no entity named \(id)") }
            guard entity.collides, entity.body?.kind != .trigger, entity.fracture == nil
            else { throw fail("\(id) must be a solid or a body, and not a trigger or a fractured wall") }
        }
        let ownerA = entities[a].flatMap { Physics.dynamicOwner($0, in: entities) }
        let ownerB = b.flatMap { entities[$0] }.flatMap { Physics.dynamicOwner($0, in: entities) }
        // Two fixtures of one dynamic body would act against themselves. Two
        // static ends are allowed: a ragdoll bone that follows animation is
        // kinematic until it is released, and its joints simply rest.
        guard ownerA == nil || ownerA != ownerB else { throw fail("\(a) and \(b ?? "") belong to the same body") }
    }

    /// Every entity the joint is attached to.
    var endpoints: [String] { b.map { [a, $0] } ?? [a] }
}

extension Joint {
    /// Whether some part of the joint gives under load: a spring, an
    /// orientation drive or a stop with a stiffness. With `activeOnly`
    /// (`PhysicsChange.slack`), a zero-`maxForce` spring such as `Ragdoll.slack`
    /// is ignored so a limp limb is not treated as held up by a spring.
    func gives(activeOnly: Bool = true) -> Bool {
        let on: (Joint.Spring?) -> Bool = { $0.map { !activeOnly || $0.active } ?? false }
        return on(drive?.spring) || (linear + angular).contains { on($0.spring) || $0.limit?.stiffness != nil }
    }
}

extension Joint.Spring {
    /// Whether the spring may exert any force. `Ragdoll.slack` sets `maxForce`
    /// to zero; distinct from a live spring whose `patience` bound happens to
    /// be zero at zero error and zero closing speed.
    var active: Bool { (maxForce ?? .infinity) > 0 }
    /// Nil when usable, otherwise what is wrong with it.
    func validate() -> String? {
        let physical = stiffness != nil || damping != nil, relative = frequency != nil || dampingRatio != nil
        guard physical != relative else { return "takes stiffness and damping, or frequency and dampingRatio, not both or neither" }
        guard target.isFinite else { return "target must be finite" }
        if physical {
            guard (0...1e15).contains(stiffness ?? 0), (0...1e15).contains(damping ?? 0), (stiffness ?? 0) + (damping ?? 0) > 0
            else { return "stiffness and damping are 0...1e15 and not both zero" }
        } else {
            guard let frequency, (0.01...1e4).contains(frequency), (0...100).contains(dampingRatio ?? 1)
            else { return "frequency is 0.01...1e4 Hz and dampingRatio 0...100" }
        }
        guard (0...1e15).contains(maxForce ?? 0) else { return "maxForce is 0...1e15" }
        return nil
    }

    /// Stiffness and damping for a row whose unit impulse changes its speed
    /// by `response`. A frequency is relative to the mass the row moves.
    func coefficients(response: Double) -> (stiffness: Double, damping: Double) {
        guard let frequency else { return (stiffness ?? 0, damping ?? 0) }
        let omega = 2 * Double.pi * frequency
        return (omega * omega / response, 2 * (dampingRatio ?? 1) * omega / response)
    }
}
