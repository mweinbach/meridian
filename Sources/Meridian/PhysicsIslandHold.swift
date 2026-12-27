import Foundation

extension IslandSolver {
    /// Gather what the rows of each pair did into the pair's report. Rows
    /// built together for one pair are neighbours in the slice. Keep the
    /// effective mass from the same slice as the peak closing speed.
    func report(_ rows: ArraySlice<Int32>) {
        var m = rows.startIndex
        while m < rows.endIndex {
            let first = m, head = Int(rows[m]), report = constraints[head].report
            let i = constraints[head].i, j = constraints[head].j
            let previous = contacts[report].closingSpeed
            var load = PhysicsConstraint.PatchLoad()
            var k = head
            repeat {
                k = Int(rows[m])
                if constraints[k].impulse > 0 {
                    constraints[k].accumulate(in: &contacts[report], a: velocities[i], b: velocities[j], load: &load,
                                              thrust: &thrusts[report])
                }
                m += 1
            } while m < rows.endIndex && Int(rows[m]) == k + 1 && constraints[k + 1].report == report
            if m > first + 1 && contacts[report].closingSpeed > previous {
                contacts[report].effectiveMass = load.mass(bodies[i], bodies[j])
            }
        }
    }

    /// Give back the distance a slice carried a body that its contacts
    /// and joints then stopped.
    ///
    /// A slice moves every body by its velocity, weight included, before
    /// anything is found and solved. The position pass pushes a resting
    /// body back out along each contact normal and closes each joint, which
    /// undoes the part of the fall that went into a surface or stretched a
    /// lock. Nothing undid the rest. A box held on a slope by friction slid
    /// downhill by the fall of one substep, every substep, at no speed at
    /// all, and a heap is full of such contacts and never came to rest. A
    /// hinged span sagged the same way along every freedom its hinges leave.
    ///
    /// So the position pass begins from the slice moved again by what the
    /// solve changed of each body's velocity: the same slice integrated
    /// with the velocity the island allowed. A body at rest is put back
    /// exactly where the slice found it. The island cannot have stopped
    /// more of the fall than there was, so the distance is at most what the
    /// body's loads added in the substep. That also bounds what a blow is
    /// given, which acts at the end of the slice and should be given
    /// nothing, to a sixth of a millimetre.
    ///
    /// A body with no loads has nothing to give back, and keeps the
    /// estimate the mechanisms made from the loads their rows carried. So
    /// does a body a spring acts on: a spring's step is exact for a body
    /// that is moved first and solved after, and a damper would otherwise
    /// see the fall of every substep and carry part of the weight.
    func hold(_ island: Int, _ lists: Lists) {
        let places = islands.bodies, sprung = sprung(lists)
        for place in places.items[places.range(island)] {
            let slot = Int(islands.members[Int(place)])
            let before = bodies[slot].motion, after = velocities[slot]
            let linear = after.linear - before.linear
            let gain = bodies[slot].external.linear.norm, speed = linear.norm
            guard gain > 0, speed > 0, !sprung.contains(slot) else { continue }
            // The turning follows the same share as the travel.
            let scale = duration * min(1, gain / speed)
            shifts[slot] = RigidMotion(linear: linear * scale, angular: (after.angular - before.angular) * scale)
        }
    }

    /// The bodies of one island that a spring, a drive or a soft stop acts on.
    private func sprung(_ lists: Lists) -> [Int] {
        var slots: [Int] = []
        for item in lists.links where joints[Int(item)].softness > 0 {
            slots.append(joints[Int(item)].link.i)
            slots.append(joints[Int(item)].link.j)
        }
        guard let mechanism else { return slots }
        for group in lists.groups {
            for r in mechanism.extent[Int(group)] where mechanism.rows[r].softness > 0 && !(holdsSlack && mechanism.rows[r].slack) {
                slots.append(mechanism.rows[r].i)
                slots.append(mechanism.rows[r].j)
            }
        }
        return slots
    }
}

extension PhysicsWorld {
    /// Whether the hits just found between a waking body and a sleeping one
    /// are no deeper than the waking body's own weight carried it in this
    /// slice. A body at rest beside a sleeper falls that far before its
    /// supports stop it and it is put back, while the sleeper stays where
    /// it is, so the two may meet for part of a slice without either having
    /// moved. That is not a touch. Taken for one, it woke the sleeper, each
    /// then fell asleep alone in its turn, and the two woke each other for
    /// ever. A body that really arrives is deeper within a substep.
    func grazes(_ i: Int, _ j: Int, _ duration: Double, hits: ArraySlice<PhysicsHit>) -> Bool {
        let driven = bodies[slot(i)].external.linear - bodies[slot(j)].external.linear
        return !hits.contains { hit in
            let bias = max(0, -driven.projected(on: hit.normal))
            return hit.depth > (bias > 0 ? min(bias * duration, 0.005 * duration / bias) : 0)
        }
    }
}
