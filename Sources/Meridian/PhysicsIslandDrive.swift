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
        guard let mechanism else { return }
        for group in lists.groups {
            let rows = mechanism.extent[Int(group)]
            guard rows.contains(where: { mechanism.rows[$0].drives }) else { continue }
            for r in rows {
                let row = mechanism.rows[r]
                if row.massA > 0 { bound(row.i) }
                if row.massB > 0 { bound(row.j) }
            }
        }
    }

    private func bound(_ slot: Int) {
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
