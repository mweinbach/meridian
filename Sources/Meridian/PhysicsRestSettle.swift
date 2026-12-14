import Foundation

/// Bodies grouped by what ties them over a whole tick, for deciding sleep.
/// The lowest slot of a group leads it.
private struct RestGroups {
    var parent: [Int32]

    init(_ count: Int) { parent = (0..<Int32(count)).map { $0 } }

    mutating func find(_ slot: Int) -> Int {
        var node = slot
        while Int(parent[node]) != node {
            let next = Int(parent[node])
            parent[node] = parent[next]
            node = next
        }
        return node
    }

    mutating func join(_ one: Int, _ two: Int) {
        let a = find(one), b = find(two)
        if a < b { parent[b] = Int32(a) } else if b < a { parent[a] = Int32(b) }
    }
}

extension PhysicsWorld {
    /// Whether a body's velocity changed by less than `limit` over the
    /// tick, the turning counted at the reach of the body.
    func steady(_ slot: Int, within limit: Double) -> Bool {
        guard slot < started.count else { return true }
        let body = bodies[slot], before = started[slot]
        return (body.motion.linear - before.linear).norm < limit
            && (body.motion.angular - before.angular).norm * body.half.norm < limit
    }
}

extension PhysicsRest {
    /// Largest change of velocity in one tick, in metres per second, that a
    /// body held by a joint may show and still be counted as at rest. A
    /// pendulum at the end of its swing is slow but turning back, and a
    /// centimetre of swing on a metre of rod changes its speed ten times
    /// faster than this.
    static let steady = 0.0005

    /// Count another quiet tick for every body under the rest thresholds
    /// and put to sleep each island whose bodies have all been quiet for
    /// the whole interval.
    ///
    /// A body is quiet when something bears it, it is slow, and it has not
    /// drifted from where its count began. What bears it is a contact from
    /// below or a joint. An island held only through joints must also reach
    /// something that does not move, so that two bodies tied together in a
    /// slow fall do not hold each other up.
    mutating func settle(_ world: PhysicsWorld, entities: inout [String: Entity]) {
        let bodies = world.bodies, count = bodies.count
        func free(_ k: Int) -> Bool { k != 0 && bodies[k].inverseMass > 0 }
        func driven(_ k: Int) -> Bool { k != 0 && bodies[k].inverseMass == 0 && bodies[k].moving }
        var supported = Array(repeating: false, count: count)
        // Borne by a joint; reaching something fixed; touching or tied to
        // a collider that is being moved.
        var held = supported, anchored = supported, carried = supported
        for (index, c) in world.contacts.enumerated() where !c.trigger {
            let (a, b) = world.touching[index]
            if driven(a) { carried[b] = true }
            if driven(b) { carried[a] = true }
            guard c.impulse > 0 else { continue }
            if c.normal.y > 0.12 {
                supported[a] = true
                if !free(b) { anchored[a] = true }
            }
            if c.normal.y < -0.12 {
                supported[b] = true
                if !free(a) { anchored[b] = true }
            }
        }
        func tie(_ i: Int, _ j: Int) {
            for (one, other) in [(i, j), (j, i)] where free(one) {
                held[one] = true
                if driven(other) { carried[one] = true } else if !free(other) { anchored[one] = true }
            }
        }
        // Measurement only: every body on a joint stays awake, as before.
        let wakeful = !world.jointsRest
        for link in world.links where wakeful || !world.broken.contains(link.name) {
            // A slack rope bears nothing.
            if !wakeful, link.joint.mode == .rope, (world.linkLoads[link.row] ?? 0) == 0 { continue }
            tie(link.i, link.j)
        }
        let mechanism = world.mechanism
        for (index, link) in mechanism.links.enumerated() where wakeful || (mechanism.alive(index) && !link.slots.isEmpty) {
            tie(link.i, link.j)
        }
        var candidate = Array(repeating: false, count: count), any = false
        for (slot, body) in bodies.enumerated() where slot > 0 && !body.sleeping && body.owner == nil && body.inverseMass > 0 {
            let id = body.id
            guard wakeful ? supported[slot] && !held[slot] : supported[slot] || held[slot],
                  body.material.gravity > 0, body.material.friction > 0,
                  body.motion.linear.norm < 0.04, body.motion.angular.norm * body.half.norm < 0.05,
                  !held[slot] || world.steady(slot, within: Self.steady),
                  let entity = entities[id], entity.spin == 0 else {
                samples[id] = nil
                continue
            }
            var sample = samples[id] ?? Sample(origin: entity.position, ticks: 0)
            // Exclude objects that are sliding steadily, however slowly.
            if (entity.position - sample.origin).norm > min(0.0075, 0.06 * body.half.min()) {
                sample = Sample(origin: entity.position, ticks: 0)
            }
            sample.ticks += 1
            if sample.ticks == Self.interval {
                candidate[slot] = true
                any = true
                sample.ticks -= 1
            }
            samples[id] = sample
        }
        guard any else { return }
        // Sleep only a complete island. A moving carrier, a falling stack
        // member or a body still swinging keeps everything tied to it awake.
        var groups = RestGroups(count)
        for (index, c) in world.contacts.enumerated() where !c.trigger {
            let (a, b) = world.touching[index]
            if free(a) && free(b) { groups.join(a, b) }
        }
        for link in world.links where !world.broken.contains(link.name) && free(link.i) && free(link.j) {
            groups.join(link.i, link.j)
        }
        for (index, link) in mechanism.links.enumerated() where mechanism.alive(index) && link.freeA && link.freeB {
            groups.join(link.i, link.j)
        }
        for coupling in mechanism.couplings {
            let one = mechanism.links[coupling.a], two = mechanism.links[coupling.b]
            groups.join(one.freeA ? one.i : one.j, two.freeA ? two.i : two.j)
        }
        // By leader: some body is not ready, some body hangs from a joint
        // alone, and some body reaches a fixed support.
        var awake = Array(repeating: false, count: count), hanging = awake, grounded = awake
        for (slot, body) in bodies.enumerated() where slot > 0 && !body.sleeping && body.owner == nil && body.inverseMass > 0 {
            let leader = groups.find(slot)
            if !candidate[slot] || carried[slot] { awake[leader] = true }
            if !supported[slot] { hanging[leader] = true }
            if anchored[slot] { grounded[leader] = true }
        }
        var asleep = Array(repeating: false, count: count)
        any = false
        for slot in 1..<count where candidate[slot] {
            let leader = groups.find(slot)
            guard !awake[leader], !hanging[leader] || grounded[leader] else { continue }
            asleep[slot] = true
            any = true
            let id = bodies[slot].id
            samples[id]?.ticks = Self.interval
            entities[id]?.velocity = .zero
            if entities[id]?.body?.angularVelocity != nil { entities[id]?.body?.angularVelocity = .zero }
        }
        guard any else { return }
        for (index, c) in world.contacts.enumerated() where !c.trigger {
            let (a, b) = world.touching[index]
            if asleep[a] || asleep[b] { contacts.append(c) }
        }
    }
}
