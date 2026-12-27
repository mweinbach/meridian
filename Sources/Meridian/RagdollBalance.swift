import Foundation

extension Ragdoll {
    public struct Balance: Codable, Equatable, Sendable {
        /// Stay down releases the drives and holds the fall. The two explicit
        /// get-ups override automatic selection from the pelvis orientation.
        public enum Recovery: String, Codable, CaseIterable, Sendable {
            case automatic, stayDown, faceUp, faceDown
        }

        /// Names of support joints on a custom rig. Nil uses the rig's foot aliases.
        public var feet: [String]?
        /// Impact momentum per kilogram of the whole character, in m/s.
        public var fallSpeed: Double
        /// Consecutive quiet ticks on the ground, then minimum get-up duration.
        public var settleTicks, riseTicks: Int
        public var recovery: Recovery

        public init(feet: [String]? = nil, fallSpeed: Double = 1.6, settleTicks: Int = 24, riseTicks: Int = 90,
                    recovery: Recovery = .automatic) {
            self.feet = feet
            self.fallSpeed = fallSpeed
            self.settleTicks = settleTicks
            self.riseTicks = riseTicks
            self.recovery = recovery
        }

        func supportJoints(_ rig: GLTFRig, joints: Set<String>) -> [String] {
            if let feet { return feet }
            return ["lfoot", "rfoot"].compactMap { alias -> String? in
                guard let i = rig.byAlias[alias], i >= 0, let name = rig.links[i].name,
                      joints.contains(name) else { return nil }
                return name
            }
        }

        func validate(_ actor: String, rig: GLTFRig, joints: Set<String>) throws {
            let feet = supportJoints(rig, joints: joints)
            guard (1...4).contains(feet.count), Set(feet).count == feet.count, feet.allSatisfy(joints.contains) else {
                throw JointError("Ragdoll \(actor): balance needs one to four distinct foot joints on the ragdoll")
            }
            guard (0.2...10).contains(fallSpeed), (1...600).contains(settleTicks), (30...600).contains(riseTicks) else {
                throw JointError("Ragdoll \(actor): fallSpeed is 0.2...10 m/s, settleTicks 1...600 and riseTicks 30...600")
            }
        }
    }

    public struct Hit: Codable, Equatable, Sendable {
        public var joint: String
        public var impulse: D3

        public init(_ joint: String, impulse: D3) {
            self.joint = joint
            self.impulse = impulse
        }
    }

    public struct BalanceState: Codable, Equatable, Sendable {
        public enum Phase: String, Codable, Sendable {
            case airborne, standing, staggering, falling, down, rising
        }
        public enum Side: String, Codable, Sendable { case faceUp, faceDown }

        public internal(set) var phase = Phase.airborne
        public internal(set) var ticks = 0
        public internal(set) var quietTicks = 0
        public internal(set) var unsupportedTicks = 0
        public internal(set) var center = D3.zero
        public internal(set) var velocity = D3.zero
        /// One contact plane, preferring the feet while standing.
        public internal(set) var support: D3?
        public internal(set) var normal: D3?
        public internal(set) var planted: [String] = []
        /// World-space change of velocity from the last strike, in m/s.
        public internal(set) var impact = D3.zero
        var contactHit = D3.zero
        public internal(set) var side: Side?
        /// Latched in the resting pose so turning over cannot flip the target.
        public internal(set) var heading: Double?

        var isValid: Bool {
            [ticks, quietTicks, unsupportedTicks].allSatisfy { (0...1_000_000).contains($0) }
                && center.inWorld && velocity.inWorld && impact.inWorld && contactHit.inWorld
                && support?.inWorld != false && (support == nil) == (normal == nil)
                && normal.map { $0.y >= 0.6 && $0.norm <= 1.001 } != false
                && planted.count <= 4 && (heading.map { abs($0) <= Double.pi } ?? true)
                && (phase != .rising || (side != nil && heading != nil))
        }

        mutating func enter(_ next: Phase) {
            guard phase != next else { return }
            phase = next
            ticks = 0
            quietTicks = 0
            if next != .rising { heading = nil; side = nil }
        }
    }
}

extension Game {
    /// Available automatic support joints, also used by Studio on custom builds.
    public func ragdollFeet(_ actor: String) -> [String] {
        guard let ragdoll = ragdolls[actor], let own = entities[actor],
              let rig = assets.models[own.mesh]?.scene?.rig else { return [] }
        return Ragdoll.Balance().supportJoints(rig, joints: Set(ragdoll.bones.map(\.joint)))
    }

    /// Take the measurements in skeletal order, including light or limp limbs.
    /// A blow is judged against the momentum of the whole body.
    func ragdollMassCenter(_ ragdoll: Ragdoll) -> (mass: Double, position: D3, velocity: D3) {
        var mass = 0.0, position = D3.zero, velocity = D3.zero
        for bone in ragdoll.bones {
            guard let body = entities[bone.body], let material = body.body else { continue }
            let kg = Double(material.mass)
            mass += kg
            position += body.position * kg
            velocity += body.velocity * kg
        }
        return (mass, position / mass, velocity / mass)
    }

    /// Capture solved pressure and strike impulses here. Game.contacts is a
    /// transient report; these values must also survive a save before the next drive.
    func recordRagdollSupport() {
        for actor in ragdolls.keys.sorted() {
            guard let ragdoll = ragdolls[actor], let balance = ragdoll.balance, var state = ragdoll.controller,
                  let own = entities[actor], let rig = assets.models[own.mesh]?.scene?.rig else { continue }
            let mass = ragdollMassCenter(ragdoll)
            let feet = balance.supportJoints(rig, joints: Set(ragdoll.bones.map(\.joint)))
            let joints = Dictionary(uniqueKeysWithValues: ragdoll.bones.map { ($0.body, $0.joint) })
            var foot = Pressure(), body = Pressure(), hit = D3.zero
            var planted = Set<String>()
            for c in contacts where !c.trigger && c.impulse > 0 {
                let joint: String, normal: D3
                if let name = joints[c.participantA] {
                    joint = name
                    normal = D3(c.normal)
                } else if let name = joints[c.participantB] {
                    joint = name
                    normal = -D3(c.normal)
                } else { continue }
                if normal.y >= 0.6 {
                    if feet.contains(joint) {
                        foot.add(c, normal)
                        planted.insert(joint)
                    } else { body.add(c, normal) }
                }
                if c.closingSpeed > 0.6 { hit += normal * Double(c.impactImpulse) }
            }
            let support = foot.load > 0 ? foot : body
            state.center = mass.position
            state.velocity = mass.velocity
            state.planted = feet.filter(planted.contains)
            state.support = support.load > 0 ? support.point / support.load : nil
            state.normal = support.load > 0 ? support.normal / support.normal.norm : nil
            state.contactHit = hit / mass.mass
            ragdolls[actor]?.controller = state
        }
    }
}

private struct Pressure {
    var point = D3.zero, normal = D3.zero, load = 0.0

    mutating func add(_ contact: Contact, _ direction: D3) {
        let weight = Double(contact.impulse) * direction.y
        point += contact.point * weight
        normal += direction * weight
        load += weight
    }
}
