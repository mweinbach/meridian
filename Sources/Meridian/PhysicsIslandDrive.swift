import Foundation

extension IslandSolver {
    /// Bound how far the position pass moves a body that a motor drives.
    ///
    /// The hold and the lead move a body by what the solve changed of its
    /// velocity, on the grounds that the change answers a load the body was
    /// already under: a box on a slope is put back where the slice found
    /// it. A motor's push is not such an answer. It is new speed, and the
    /// slice was swept without it. A thin blade on a strong motor was
    /// stopped at a post by the sweep and then turned through the post
    /// here, by the speed the motor had added while it stood there, which
    /// nothing swept: a sixth of a radian in one tick at one substep.
    ///
    /// The hold already gives a body's travel back in proportion to its
    /// fall. Its turning had no such limit, because the share is taken from
    /// the change of the body's linear velocity, and a torque about a hinge
    /// through the centre of mass changes none. So no point of a driven
    /// body is turned further than the body's weight carried it in the
    /// slice, and none is carried further than that either. A body with no
    /// weight is given nothing. What the motor added stays in the velocity,
    /// where the next slice sweeps it.
    ///
    /// Every body of a mechanism that holds a motor is bounded, since a
    /// lock passes the motor's push on to whatever is fixed to the arm.
    /// A mechanism without a motor is left alone, which is every joint of
    /// a ragdoll or a bridge.
    func boundDriven(_ lists: Lists) {
        for slot in pushed(lists) { bound(slot) }
    }

    /// The bodies of the island's mechanisms that hold something that
    /// pushes: a motor, and with `boundsSprings` a spring or a soft stop,
    /// or a gear or cord that ties them to a mechanism that has one. A body
    /// two rows share is listed for each.
    func pushed(_ lists: Lists) -> [Int] {
        guard let mechanism else { return [] }
        func pushes(_ group: Int32) -> Bool {
            mechanism.extent[Int(group)].contains {
                (boundsDrives && mechanism.rows[$0].drives) || (boundsSprings && mechanism.rows[$0].sprung)
            }
        }
        // A gear or a cord passes a push on to the mechanism at its other end.
        var geared = [Int]()
        if boundsSprings, !lists.tied.isEmpty {
            geared = lists.groups.filter(pushes).map { Int($0) }
            var grew = !geared.isEmpty
            while grew {
                grew = false
                for r in lists.tied {
                    let link = mechanism.couplings[mechanism.couplingRows[Int(r)].link]
                    let one = mechanism.island[link.a], two = mechanism.island[link.b]
                    guard geared.contains(one) != geared.contains(two) else { continue }
                    geared.append(geared.contains(one) ? two : one)
                    grew = true
                }
            }
        }
        var slots = [Int]()
        for group in lists.groups {
            guard geared.contains(Int(group)) || pushes(group) else { continue }
            for r in mechanism.extent[Int(group)] {
                let row = mechanism.rows[r]
                if row.massA > 0 { slots.append(row.i) }
                if row.massB > 0 { slots.append(row.j) }
            }
        }
        return slots
    }

    /// Give the contacts and the locks the last word over what pushes.
    ///
    /// A spring, a soft stop and a motor add speed of their own. Against a
    /// contact that cannot give, such a row and the contact do not agree
    /// however long they are iterated, when the row is stiff enough to act
    /// as a lock within the slice: a spring past what the slice resolves
    /// with damping to match, or a motor with no bound to speak of. The
    /// contact stops the body, the row sets it going again, and the row is
    /// solved last. A blade on a stiff torsional spring left every solve at
    /// 50 rad/s into the post it lay against, and went through.
    ///
    /// A push is a load and a contact is a constraint. So the rows that
    /// push are solved first in every iteration of an island that holds
    /// both, and where one of them would still change a speed when the
    /// iterations are spent, the island is iterated again with those rows
    /// left at the loads they reached: the contacts, the rigid stops and
    /// the locks then agree among themselves, as they do in any island
    /// without a spring. A cart on driven wheels has nothing contested and
    /// is not iterated again. Returns the iterations it took.
    func settle(_ lists: Lists) -> Int {
        guard !lists.rows.isEmpty, let mechanism,
              mechanism.contested(groups: lists.groups, velocities) > IslandSolver.contested else { return 0 }
        var iterations = 0
        for _ in 0..<velocityIterations {
            iterations += 1
            if step(lists, .held) < IslandSolver.settled { break }
        }
        return iterations
    }

    /// Whether anything in the island adds speed of its own.
    func pushes(_ lists: Lists) -> Bool {
        if lists.links.contains(where: { joints[Int($0)].softness > 0 }) { return true }
        guard let mechanism else { return false }
        return lists.groups.contains { group in mechanism.extent[Int(group)].contains { mechanism.rows[$0].pushes } }
    }

    func bound(_ slot: Int) {
        let most = bodies[slot].external.linear.norm * duration
        var shift = shifts[slot]
        let travel = shift.linear.norm, swing = shift.angular.norm * bodies[slot].turningReach
        // A shift the hold made is within the fall but for rounding. Leave
        // it exactly as it is, so that bounding twice changes nothing.
        let slack = most * (1 + 1e-9)
        guard travel > slack || swing > slack else { return }
        if travel > slack { shift.linear = most > 0 ? shift.linear * (most / travel) : .zero }
        if swing > slack { shift.angular = most > 0 ? shift.angular * (most / swing) : .zero }
        shifts[slot] = shift
    }
}
