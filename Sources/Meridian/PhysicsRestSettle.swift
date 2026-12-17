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

extension RigidBody {
    /// Fastest speed of any surface point from `motion.angular`. For a sphere,
    /// capsule or cylinder this uses the exact surface distance from the
    /// angular-velocity axis instead of `half.norm` (the bounding-box
    /// half-diagonal), which overstates a sphere by √3 and a 2:1 capsule
    /// rolling about its own axis by √6.
    var surfaceTurnSpeed: Double {
        let omega = motion.angular, rate = omega.norm
        guard rate > 0 else { return 0 }
        switch shape?.form {
        case nil where radius > 0:
            return rate * radius
        case .capsule(let axis, let half, let radius):
            let along = basis[axis]
            let across = (omega - along * omega.projected(on: along)).norm
            return across * half + rate * radius
        case .cylinder(let axis, let half, let radius):
            let along = basis[axis], spin = omega.projected(on: along)
            let across = (omega - along * spin).norm, axial = abs(spin)
            return radius * across >= half * axial
                ? rate * (half * half + radius * radius).squareRoot()
                : half * across + radius * axial
        default:
            return rate * half.norm
        }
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

    /// Farthest a body may move in the interval and still fall asleep, in
    /// metres: a centimetre a second. Nothing creeps a resting body now,
    /// so this much is motion. A body gathering speed from rest faster
    /// than a twentieth of a metre per second squared, as one that has
    /// begun to topple does, is left awake; a ball that has all but
    /// stopped rolling is not.
    static let reach = 0.004

    /// Share of its speed that a jointed island keeps each tick while its
    /// bodies, taken together, move slower than `slow`. A span or a hanging
    /// figure sways by millimetres that no contact or joint in the model
    /// resists, and would otherwise stay awake for minutes. Only an island
    /// with a joint in it is slowed: a free body that is slow because it
    /// has just begun to roll or topple is not.
    static let calming = 1 - 1.0 / 30
    static let slow = 0.04

    /// Consecutive quiet ticks of strictly downhill velocity change on a
    /// sloped contact that disqualify a free body from sleeping (0.1 s).
    /// Long enough to ignore alternating micro-chatter in a hollow, yet short
    /// enough to catch a body reversing at a shallow turnaround apex even
    /// right after crossing a mesh crease.
    static let downhillRun = interval / 4

    /// Count another quiet tick for every body under the rest thresholds
    /// and put to sleep each island whose bodies have all been quiet for
    /// the whole interval.
    ///
    /// A body is quiet when something bears it, it is slow, and it has not
    /// drifted from where its count began. What bears it is a contact from
    /// below, a joint, or a squeeze: contacts that push on it from opposite
    /// sides hard enough that their pushes nearly cancel, as on a ball
    /// wedged between a wall and its neighbour and held there by friction.
    /// Such a ball touches nothing from below, was never counted as borne,
    /// and kept its whole heap awake while standing perfectly still. With
    /// `wedged`, contacts that together lift at least half the body's weight
    /// over the tick, friction included, bear it too: a squeeze between two
    /// normals that are not opposite enough to cancel is still a squeeze
    /// when friction holds the body up. An
    /// island held only through joints must also reach something that does
    /// not move, so that two bodies tied together in a slow fall do not hold
    /// each other up.
    ///
    /// Returns whether some body is still counting the ticks to its sleep.
    /// One that has counted them all and is kept awake by its island is
    /// not: it would count for ever.
    @discardableResult
    mutating func settle(_ world: PhysicsWorld, entities: inout [String: Entity]) -> Bool {
        let bodies = world.bodies, count = bodies.count
        func free(_ k: Int) -> Bool { k != 0 && bodies[k].inverseMass > 0 }
        func driven(_ k: Int) -> Bool { k != 0 && bodies[k].inverseMass == 0 && bodies[k].moving }
        var supported = Array(repeating: false, count: count)
        // Borne by a joint; reaching something fixed; touching or tied to
        // a collider that is being moved.
        var held = supported, anchored = supported, carried = supported
        // Supported by at least one non-horizontal contact, when `downslope` is on.
        let checksSlope = world.changes.downslope
        var sloped = checksSlope ? supported : []
        // Carried by a spring, a drive or a stop that gives.
        var sprung = supported
        // The pushes on each body, as a vector sum and as a plain sum.
        let squeezes = world.changes.squeezed
        var push = Array(repeating: D3.zero, count: squeezes ? count : 0), pressed = Array(repeating: 0.0, count: push.count)
        for (index, c) in world.contacts.enumerated() where !c.trigger {
            let (a, b) = world.touching[index]
            if driven(a) { carried[b] = true }
            if driven(b) { carried[a] = true }
            guard c.impulse > 0 else { continue }
            if squeezes {
                let p = D3(c.normal) * Double(c.impulse)
                (push[a], push[b]) = (push[a] + p, push[b] - p)
                (pressed[a], pressed[b]) = (pressed[a] + Double(c.impulse), pressed[b] + Double(c.impulse))
            }
            if c.normal.y > 0.12 {
                supported[a] = true
                if !free(b) { anchored[a] = true }
                if checksSlope, c.normal.x * c.normal.x + c.normal.z * c.normal.z > 1e-8 { sloped[a] = true }
            }
            if c.normal.y < -0.12 {
                supported[b] = true
                if !free(a) { anchored[b] = true }
                if checksSlope, c.normal.x * c.normal.x + c.normal.z * c.normal.z > 1e-8 { sloped[b] = true }
            }
        }
        for slot in push.indices where slot > 0 && !supported[slot] && push[slot].norm < 0.25 * pressed[slot] {
            supported[slot] = true
        }
        if world.changes.wedged && world.thrusts.count == world.contacts.count {
            // The whole impulse the contacts gave each body, friction included.
            var lift = Array(repeating: 0.0, count: count)
            for (index, c) in world.contacts.enumerated() where !c.trigger && c.impulse > 0 {
                let (a, b) = world.touching[index], up = world.thrusts[index].y
                (lift[a], lift[b]) = (lift[a] + up, lift[b] - up)
            }
            for slot in 1..<count where !supported[slot] && free(slot) && lift[slot] > 0 {
                let weight = world.settings.gravity * Double(bodies[slot].material.gravity) / bodies[slot].inverseMass
                if lift[slot] >= 0.5 * weight * Game.timeStep { supported[slot] = true }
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
            if link.joint.mode == .spring { (sprung[link.i], sprung[link.j]) = (true, true) }
        }
        let mechanism = world.mechanism
        for (index, link) in mechanism.links.enumerated() where wakeful || (mechanism.alive(index) && !link.slots.isEmpty) {
            tie(link.i, link.j)
            if link.joint.gives(activeOnly: world.changes.slack) { (sprung[link.i], sprung[link.j]) = (true, true) }
        }
        // Borne by something; and slow for the whole interval without moving.
        var borne = Array(repeating: false, count: count), candidate = borne, any = false, counting = false
        let reach = world.calms ? Self.reach : 0.0075
        for (slot, body) in bodies.enumerated() where slot > 0 && !body.sleeping && body.owner == nil && body.inverseMass > 0 {
            let id = body.id
            guard wakeful ? supported[slot] && !held[slot] : supported[slot] || held[slot],
                  body.material.gravity > 0, body.material.friction > 0, let entity = entities[id], entity.spin == 0 else {
                samples[id] = nil
                continue
            }
            borne[slot] = true
            // Islands are needed to put one to sleep or to slow a jointed one.
            any = any || (held[slot] && world.calms)
            var speed = body.motion.linear.norm, limit = (travel: Self.slow, turn: 0.05)
            if sprung[slot], world.calms {
                // A spring holds a body up by giving back, every substep,
                // the speed its weight added, so at rest the body shows
                // that speed. And a body swings on a spring however slowly,
                // back to where its count began, so it must be all but still.
                speed = min(speed, (body.motion.linear + body.external.linear).norm)
                limit = (Self.steady, Self.steady)
            }
            let turn = world.changes.rolled ? body.surfaceTurnSpeed : body.motion.angular.norm * body.half.norm
            guard speed < limit.travel, turn < limit.turn else {
                samples[id] = nil
                continue
            }
            var sample = samples[id] ?? Sample(origin: entity.position, ticks: 0)
            // Exclude objects that are sliding steadily, however slowly.
            if (entity.position - sample.origin).norm > min(reach, 0.06 * body.half.min()) {
                sample = Sample(origin: entity.position, ticks: 0)
            }
            if checksSlope, !held[slot], sloped[slot], slot < world.started.count {
                // Compare post-`atRest` entity velocity so a body already
                // snapped to zero every tick does not accumulate solver noise,
                // while a single-tick exact-apex zero crossing keeps its streak.
                let dv = entity.velocity - world.started[slot].linear
                if dv.y < -1e-9, dv.projected(on: dv) >= 1e-10 {
                    sample.downhill = min(Self.interval, (sample.downhill ?? 0) + 1)
                } else {
                    sample.downhill = nil
                }
            } else if sample.downhill != nil {
                sample.downhill = nil
            }
            sample.ticks += 1
            if sample.ticks == Self.interval {
                // A body on a joint that is still changing speed is
                // swinging, however slowly; a free body on a slope that keeps
                // accelerating downhill is reversing or rolling away.
                let rollingAway = checksSlope && !held[slot] && (sample.downhill ?? 0) >= Self.downhillRun
                candidate[slot] = !rollingAway && (wakeful || !held[slot] || world.steady(slot, within: Self.steady))
                any = any || candidate[slot]
                sample.ticks -= 1
            } else {
                counting = true
            }
            samples[id] = sample
        }
        guard any else { return counting }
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
        // By leader: some body is not ready, some body is borne by nothing
        // or by a spring, some body is on a joint, some body hangs from a joint alone, some
        // body reaches a fixed support; and the island's mass and motion.
        var awake = Array(repeating: false, count: count), loose = awake, jointed = awake, hanging = awake, grounded = awake
        var mass = Array(repeating: 0.0, count: count), motion = mass
        for (slot, body) in bodies.enumerated() where slot > 0 && !body.sleeping && body.owner == nil && body.inverseMass > 0 {
            let leader = groups.find(slot)
            if !candidate[slot] || carried[slot] { awake[leader] = true }
            // Slowing a body on a spring would let it sink.
            if !borne[slot] || carried[slot] || sprung[slot] { loose[leader] = true }
            if held[slot] { jointed[leader] = true }
            if !supported[slot] { hanging[leader] = true }
            if anchored[slot] { grounded[leader] = true }
            let turn = body.motion.angular.norm * body.half.norm
            mass[leader] += 1 / body.inverseMass
            motion[leader] += (body.motion.linear.projected(on: body.motion.linear) + turn * turn) / body.inverseMass
        }
        var asleep = Array(repeating: false, count: count)
        any = false
        for slot in 1..<count where borne[slot] {
            let leader = groups.find(slot)
            guard !hanging[leader] || grounded[leader] else { continue }
            let id = bodies[slot].id
            if awake[leader] {
                // Borne throughout and all but still: let the last of it die away.
                if jointed[leader], !loose[leader], world.calms, motion[leader] < mass[leader] * Self.slow * Self.slow {
                    entities[id]?.velocity *= Self.calming
                    if let turning = entities[id]?.body?.angularVelocity {
                        entities[id]?.body?.angularVelocity = turning * Float(Self.calming)
                    }
                }
                continue
            }
            asleep[slot] = true
            any = true
            samples[id]?.ticks = Self.interval
            samples[id]?.downhill = nil
            entities[id]?.velocity = .zero
            if entities[id]?.body?.angularVelocity != nil { entities[id]?.body?.angularVelocity = .zero }
        }
        guard any else { return counting }
        for (index, c) in world.contacts.enumerated() where !c.trigger {
            let (a, b) = world.touching[index]
            if asleep[a] || asleep[b] { contacts.append(c) }
        }
        return counting
    }
}
