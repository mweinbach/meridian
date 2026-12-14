import Foundation

/// A contact island may sleep while unrelated bodies keep simulating. Keep
/// support impulses available to gameplay and persist the settling interval
/// so reloading on the last quiet tick does not change the outcome.
struct PhysicsRest: Codable {
    private struct Sample: Codable {
        let origin: D3
        var ticks: Int
    }
    private static let interval = 24
    private var samples: [String: Sample] = [:]
    private(set) var contacts: [Contact] = []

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
            guard let e = entities[id], e.body?.kind == .dynamic, !attached.contains(id),
                  sample.origin.inWorld, (1...Self.interval).contains(sample.ticks) else { return false }
            return !sleeping(id) || (supported.contains(id) && !e.moves && (e.body?.angularVelocity ?? .zero) == .zero)
        }
    }

    /// Follow dynamic contacts only. Two separate piles on the same floor
    /// must not wake one another through the static floor.
    mutating func wake(_ id: String) {
        var active: Set<String> = [id]
        var changed = true
        while changed {
            changed = false
            for c in contacts {
                if active.contains(c.participantA), sleeping(c.participantB), active.insert(c.participantB).inserted { changed = true }
                if active.contains(c.participantB), sleeping(c.participantA), active.insert(c.participantA).inserted { changed = true }
            }
        }
        for key in active { samples[key] = nil }
        contacts.removeAll { active.contains($0.participantA) || active.contains($0.participantB) }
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

    mutating func settle(_ world: PhysicsWorld, entities: inout [String: Entity], joints: [String: DistanceJoint],
                         mechanisms: Mechanisms = Mechanisms()) {
        var supported = Set<String>()
        for c in world.contacts where !c.trigger && c.impulse > 0 {
            if c.normal.y > 0.12 { supported.insert(c.participantA) }
            if c.normal.y < -0.12 { supported.insert(c.participantB) }
        }
        var attached = jointBodies(joints, in: entities)
        mechanisms.attach(&attached, in: entities)
        supported.subtract(attached)
        var candidates = Set<String>(), active = Set<String>()
        for body in world.bodies where !body.sleeping && body.owner == nil {
            let id = body.id
            if body.inverseMass == 0 {
                if body.moving { active.insert(id) }
                continue
            }
            guard supported.contains(id), body.material.gravity > 0, body.material.friction > 0,
                  body.motion.linear.norm < 0.04, body.motion.angular.norm * body.half.norm < 0.05,
                  let entity = entities[id], entity.spin == 0 else {
                samples[id] = nil
                active.insert(id)
                continue
            }
            var sample = samples[id] ?? Sample(origin: entity.position, ticks: 0)
            // Exclude objects that are sliding steadily, however slowly.
            if (entity.position - sample.origin).norm > min(0.0075, 0.06 * body.half.min()) {
                sample = Sample(origin: entity.position, ticks: 0)
            }
            sample.ticks += 1
            if sample.ticks == Self.interval {
                candidates.insert(id)
                sample.ticks -= 1
            } else { active.insert(id) }
            samples[id] = sample
        }
        guard !candidates.isEmpty else { return }
        // Sleep only a complete dynamic contact group. A moving carrier,
        // falling stack member or linked body keeps its neighbors awake.
        var changed = true
        while changed {
            changed = false
            for c in world.contacts where !c.trigger {
                if active.contains(c.participantA), candidates.remove(c.participantB) != nil { active.insert(c.participantB); changed = true }
                if active.contains(c.participantB), candidates.remove(c.participantA) != nil { active.insert(c.participantA); changed = true }
            }
        }
        guard !candidates.isEmpty else { return }
        for id in candidates {
            samples[id]?.ticks = Self.interval
            entities[id]?.velocity = .zero
            if entities[id]?.body?.angularVelocity != nil { entities[id]?.body?.angularVelocity = .zero }
        }
        contacts += world.contacts.filter {
            !$0.trigger && (candidates.contains($0.participantA) || candidates.contains($0.participantB))
        }
    }
}

extension Game {
    public var sleepingBodyCount: Int { physicsRest.count }

    func wakePhysics() {
        physicsSleeping = false
        colliderMaterials = nil
        if !physicsRest.isEmpty { physicsRest = PhysicsRest() }
    }
}
