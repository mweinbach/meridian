import Foundation

extension PhysicsWorld {
    /// Sweep what the position pass is about to do.
    ///
    /// The position pass moves a body without sweeping it. For the fall of
    /// one slice given back, or an overlap taken out, that is a fraction of
    /// a millimetre. A lock asks for whatever closes it, and a chain of
    /// thin links whipped by a stiff spring turns half a radian in a slice,
    /// which leaves its hinges centimetres open: closing them carried a
    /// link two centimetres thick through a rail of the same size, whatever
    /// the sweeps had done before the solve.
    ///
    /// So a body of a mechanism that holds something that pushes, which the
    /// pass would carry further than half its own thinnest half-width,
    /// turning counted at its reach, has that move swept as a slice sweeps
    /// a velocity, against every collider near it, and is moved only as far
    /// as the first touch. What is left of a lock's error is asked for
    /// again in the next slice. A body moved less is not looked at, which
    /// is every body of a scene at rest, and neither is one that nothing
    /// pushes: the limbs of a limp figure lying in a heap touch each other
    /// all along, and a sweep from a touch denied them the millimetre their
    /// joints close by, so that the heap never came to rest.
    mutating func sweepShifts() {
        let pushed = mechanism.pushed(slots: bodies.count)
        guard !pushed.isEmpty else { return }
        for s in 1..<bodies.count where pushed[s] && bodies[s].inverseMass > 0 && !bodies[s].sleeping && bodies[s].owner == nil {
            let shift = shifts[s]
            guard shift.linear != .zero || shift.angular != .zero else { continue }
            let travel = shift.linear.norm, turn = shift.angular.norm
            guard travel + turn * bodies[s].turningReach > 0.5 * bodies[s].half.min() else { continue }
            var fraction = 1.0
            var colliders = [s]
            for fixture in fixtures where fixture.owner == s { colliders.append(fixture.index) }
            for c in colliders {
                let (a, carrier) = shifted(c)
                let reach = travel + turn * a.sweptReach
                for k in 1..<bodies.count where slot(k) != s {
                    let other = bodies[k], t = slot(k)
                    if a.material.kind == .trigger || other.material.kind == .trigger { continue }
                    let far = moves(t) ? shifts[t].linear.norm + shifts[t].angular.norm * other.sweptReach : 0
                    let apart = (a.position - other.position).absolute - a.extent - other.extent
                    if apart.max() > reach + far { continue }
                    if !suppressed.isEmpty && suppressed.contains(pairKey(min(c, k), max(c, k))) { continue }
                    let (b, held) = shifted(k)
                    if let turned = TurningSweep.fraction(a, b, carriers: (carrier, held), duration: 1, substep: 1,
                                                          claims: changes.claimed) {
                        fraction = min(fraction, turned)
                        continue
                    }
                    let straight = physicsSweep(a, b, duration: 1, claims: changes.claimed)
                    // A pair that touches without closing where it touches is let be, as a slice lets it.
                    if straight < 1, a.shape == nil, b.shape == nil, !patch.closes(a, b, duration: 1) { continue }
                    fraction = min(fraction, straight)
                }
            }
            guard fraction < 1 else { continue }
            if fraction <= TurningSweep.instant { fraction = 0 }
            shifts[s] = RigidMotion(linear: shift.linear * fraction, angular: shift.angular * fraction)
        }
    }

    private func moves(_ slot: Int) -> Bool { bodies[slot].inverseMass > 0 && !bodies[slot].sleeping }

    /// A collider with the shift of its body as its motion over one unit
    /// of time, and the body that carries it when it is a fixture.
    private func shifted(_ index: Int) -> (RigidBody, RigidBody?) {
        var body = bodies[index]
        body.external = RigidMotion()
        guard let owner = body.owner else {
            body.motion = moves(index) ? shifts[index] : RigidMotion()
            return (body, nil)
        }
        var root = bodies[owner]
        root.external = RigidMotion()
        root.motion = moves(owner) ? shifts[owner] : RigidMotion()
        body.motion = RigidMotion(linear: root.motion.velocity(at: body.position - root.position), angular: root.motion.angular)
        return (body, root)
    }
}

extension MechanismState {
    /// Which slots hold a body of a mechanism with a row that pushes, or of
    /// one a gear or a cord ties to such a mechanism. Empty when none does.
    func pushed(slots: Int) -> [Bool] {
        var groups = extent.map { $0.contains { rows[$0].pushes && !dead[rows[$0].link] } }
        guard groups.contains(true) else { return [] }
        var grew = !couplingRows.isEmpty
        while grew {
            grew = false
            for row in couplingRows {
                let link = couplings[row.link], one = island[link.a], two = island[link.b]
                guard groups[one] != groups[two] else { continue }
                groups[one] = true
                groups[two] = true
                grew = true
            }
        }
        var marks = [Bool](repeating: false, count: slots)
        for (n, rows) in extent.enumerated() where groups[n] {
            for r in rows {
                marks[self.rows[r].i] = true
                marks[self.rows[r].j] = true
            }
        }
        return marks
    }
}
