import Foundation

/// An island may sleep while unrelated bodies keep simulating. Keep
/// support impulses available to gameplay and persist the settling interval
/// so reloading on the last quiet tick does not change the outcome.
struct PhysicsRest: Codable {
    struct Sample: Codable {
        let origin: D3
        var ticks: Int
        /// Consecutive quiet ticks on which a free body's velocity changed
        /// strictly downhill; omitted when zero or asleep.
        var downhill: Int?
    }
    static let interval = 24
    var samples: [String: Sample] = [:]
    var contacts: [Contact] = []

    var isEmpty: Bool { samples.isEmpty }
    var count: Int { samples.values.reduce(0) { $0 + ($1.ticks == Self.interval ? 1 : 0) } }
    func sleeping(_ id: String) -> Bool { samples[id]?.ticks == Self.interval }

    func valid(in entities: [String: Entity], joints: [String: DistanceJoint], mechanisms: Mechanisms = Mechanisms(),
               terrain: Bool) -> Bool {
        var attached = jointBodies(joints, in: entities)
        mechanisms.attach(&attached, in: entities)
        var supported = Set<String>()
        for c in contacts {
            guard !c.trigger, c.impulse.isFinite, c.impulse >= 0, c.point.inWorld, abs(length(c.normal) - 1) < 0.001,
                  [c.closingSpeed, c.effectiveMass, c.impactImpulse, c.impactEnergy, c.tangentSpeed, c.frictionWork,
                   c.rollingSpeed, c.rollingWork]
                    .allSatisfy({ $0.isFinite && $0 >= 0 }),
                  c.wetness.map({ (0...1).contains($0) }) != false,
                  c.submergedFraction.map({ (0...1).contains($0) }) != false,
                  c.incidentVelocity.map({ D3($0).inWorld }) != false,
                  entities[c.a]?.collides == true, c.b.isEmpty ? terrain : entities[c.b]?.collides == true,
                  sleeping(c.participantA) || sleeping(c.participantB) else { return false }
            for (shape, owner) in [(c.a, c.ownerA), (c.b, c.ownerB)] {
                if let owner, owner == shape || entities[shape].flatMap({ Physics.dynamicOwner($0, in: entities) }) != owner {
                    return false
                }
            }
            if c.normal.y > 0.12 && c.impulse > 0 { supported.insert(c.participantA) }
            if c.normal.y < -0.12 && c.impulse > 0 { supported.insert(c.participantB) }
        }
        return samples.allSatisfy { id, sample in
            guard let e = entities[id], e.body?.kind == .dynamic,
                  sample.origin.inWorld, (1...Self.interval).contains(sample.ticks),
                  sample.downhill.map({ (1...Self.interval).contains($0) }) != false else { return false }
            // A sleeping body rests on something or hangs from a joint.
            return !sleeping(id) || ((supported.contains(id) || attached.contains(id)) && !e.moves
                                     && (e.body?.angularVelocity ?? .zero) == .zero && sample.downhill == nil)
        }
    }

    /// Wake a body and every sleeping body of its island: those it touches
    /// and those a joint or a coupling ties to it, and theirs in turn. Two
    /// separate piles on the same floor must not wake one another through
    /// the floor, so only a sleeping body passes the wake on.
    mutating func wake(_ id: String, joints: [String: DistanceJoint] = [:], mechanisms: Mechanisms = Mechanisms(),
                       in entities: [String: Entity] = [:]) {
        let ties = samples.isEmpty ? [] : Self.ties(joints, mechanisms, in: entities)
        var active: Set<String> = [id]
        var changed = true
        while changed {
            changed = false
            for c in contacts {
                if active.contains(c.participantA), sleeping(c.participantB), active.insert(c.participantB).inserted { changed = true }
                if active.contains(c.participantB), sleeping(c.participantA), active.insert(c.participantA).inserted { changed = true }
            }
            for (a, b) in ties {
                if active.contains(a), sleeping(b), active.insert(b).inserted { changed = true }
                if active.contains(b), sleeping(a), active.insert(a).inserted { changed = true }
            }
        }
        for key in active { samples[key] = nil }
        contacts.removeAll { active.contains($0.participantA) || active.contains($0.participantB) }
    }

    /// Pairs of bodies that a joint or a coupling ties, each named by the
    /// body that carries its mass, or by itself when it has none.
    static func ties(_ joints: [String: DistanceJoint], _ mechanisms: Mechanisms,
                             in entities: [String: Entity]) -> [(String, String)] {
        func body(_ id: String) -> String { entities[id].flatMap { Physics.dynamicOwner($0, in: entities) } ?? id }
        var ties = [(String, String)]()
        for joint in joints.values {
            if let b = joint.b { ties.append((body(joint.a), body(b))) }
        }
        for joint in mechanisms.joints.values where !joint.separated {
            if let b = joint.b { ties.append((body(joint.a), body(b))) }
        }
        for coupling in mechanisms.couplings.values {
            guard let one = mechanisms.joints[coupling.a], let two = mechanisms.joints[coupling.b] else { continue }
            for a in one.endpoints {
                for b in two.endpoints { ties.append((body(a), body(b))) }
            }
        }
        return ties
    }

    private func jointBodies(_ joints: [String: DistanceJoint], in entities: [String: Entity]) -> Set<String> {
        var attached = Set<String>()
        for joint in joints.values {
            if let a = entities[joint.a], let id = Physics.dynamicOwner(a, in: entities) { attached.insert(id) }
            if let b = joint.b.flatMap({ entities[$0] }), let id = Physics.dynamicOwner(b, in: entities) {
                attached.insert(id)
            }
        }
        return attached
    }
}

extension Game {
    public var sleepingBodyCount: Int { physicsRest.count }

    func wakePhysics() {
        physicsSleeping = false
        colliderMaterials = nil
        if !physicsRest.isEmpty { physicsRest = PhysicsRest() }
    }

    /// Wake one body and the island it sleeps in, and leave the rest of
    /// the world asleep. For an impulse, a moved support, a released
    /// ragdoll bone, or a joint whose target changed.
    func wakeIsland(of id: String) {
        if !physicsRest.isEmpty { physicsRest.wake(id, joints: joints, mechanisms: mechanisms, in: entities) }
        physicsSleeping = false
    }
}
