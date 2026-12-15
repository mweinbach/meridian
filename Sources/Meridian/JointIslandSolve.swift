import Foundation

/// Velocities, or the shifts of the position pass, of every body by slot.
/// Rows of different islands update different bodies, possibly at the same
/// moment on different threads. A body that cannot move is read by any of
/// them and written by none, so the islands share nothing they change.
typealias Motions = UnsafeMutablePointer<RigidMotion>

extension JointRow {
    func speed(in motions: Motions) -> Double { speed(motions[i], motions[j]) }

    /// `push` on the two bodies' own motions, leaving a fixed body untouched.
    func push(_ delta: Double, in motions: Motions) {
        if massA > 0 {
            motions[i].linear += linear * (massA * delta)
            motions[i].angular += responseA * delta
        }
        if massB > 0 {
            motions[j].linear -= linear * (massB * delta)
            motions[j].angular -= responseB * delta
        }
    }

    /// The change of speed the row would make if it were solved now.
    func wants(in motions: Motions) -> Double {
        let a = motions[i], b = motions[j]
        let next = min(upper, max(lower, impulse - (speed(a, b) + bias + softness * impulse) / (k + softness)))
        return abs(next - impulse) * k
    }

    mutating func solve(in motions: Motions) -> Double {
        var a = motions[i], b = motions[j]
        let error = solve(&a, &b)
        if massA > 0 { motions[i] = a }
        if massB > 0 { motions[j] = b }
        return error
    }

    mutating func project(in shifts: Motions) -> Double {
        var a = shifts[i], b = shifts[j]
        let error = project(&a, &b)
        if massA > 0 { shifts[i] = a }
        if massB > 0 { shifts[j] = b }
        return error
    }
}

extension CouplingRow {
    func speed(in motions: Motions) -> Double { a.speed(in: motions) + ratio * b.speed(in: motions) }

    func apply(_ delta: Double, in motions: Motions) {
        a.push(delta, in: motions)
        b.push(ratio * delta, in: motions)
    }

    mutating func solve(in motions: Motions) -> Double {
        let next = min(upper, max(lower, impulse - (speed(in: motions) + bias) / k))
        let delta = next - impulse
        impulse = next
        apply(delta, in: motions)
        return abs(delta) * k
    }

    mutating func project(in shifts: Motions) -> Double {
        guard projects else { return 0 }
        let next = min(0, displacement + (correction - speed(in: shifts)) / k)
        let delta = next - displacement
        displacement = next
        apply(delta, in: shifts)
        return abs(delta) * k
    }
}

/// The joint rows of one slice, laid open so that each island can step its
/// own. A mechanism, its rows, its factor and its couplings all lie in one
/// island, so two islands never touch the same entry.
struct MechanismRows {
    let rows: UnsafeMutableBufferPointer<JointRow>
    let couplingRows: UnsafeMutableBufferPointer<CouplingRow>
    let blocks: UnsafeMutableBufferPointer<JointBlock>
    let dead: UnsafeMutableBufferPointer<Bool>
    let loads: UnsafeMutableBufferPointer<[Double]>
    let links: [MechanismLink]
    let couplings: [CouplingLink]
    /// Rows of each mechanism and of each link.
    let extent, spans: [Range<Int>]
    /// The mechanism of each link, and each mechanism's breakable links.
    let island: [Int]
    let fragile: [[Int]]
    let step, ahead: Double

    func warmStart(groups: ArraySlice<Int32>, couplings tied: ArraySlice<Int32>, _ motions: Motions) {
        for n in groups {
            for r in extent[Int(n)] where rows[r].impulse != 0 { rows[r].push(rows[r].impulse, in: motions) }
        }
        for r in tied where couplingRows[Int(r)].impulse != 0 {
            couplingRows[Int(r)].apply(couplingRows[Int(r)].impulse, in: motions)
        }
    }

    /// One velocity iteration of an island: its couplings, then each
    /// mechanism's stops, motors and springs in order, then its locks at
    /// once. The locks come last so that every iteration ends with them exact.
    /// Which rows an iteration steps: all of them, only those that push,
    /// or all but those. See `IslandSolver.step`.
    enum Part { case all, pushes, holds }

    func solve(groups: ArraySlice<Int32>, couplings tied: ArraySlice<Int32>, _ motions: Motions,
               part: Part = .all) -> Double {
        var error = 0.0
        if part != .pushes {
            for r in tied {
                let link = couplings[couplingRows[Int(r)].link]
                if !dead[link.a] && !dead[link.b] { error = max(error, couplingRows[Int(r)].solve(in: motions)) }
            }
        }
        for group in groups {
            let n = Int(group), together = blocks[n].factored
            for r in extent[n] where !(together && rows[r].block) && !dead[rows[r].link]
                && (part == .all || rows[r].pushes == (part == .pushes)) {
                let before = rows[r].impulse
                error = max(error, rows[r].solve(in: motions))
                if together { answer(r, rows[r].impulse - before, motions, shifting: false) }
            }
            if together, part != .pushes { error = max(error, blocks[n].solveVelocity(rows, motions)) }
        }
        guard !fragile.isEmpty, part != .pushes else { return error }
        for group in groups {
            for index in fragile[Int(group)] where !dead[index] && !spans[index].isEmpty { sever(index, motions) }
        }
        return error
    }

    /// The most any row that pushes would still change its bodies' speed.
    func contested(groups: ArraySlice<Int32>, _ motions: Motions) -> Double {
        var most = 0.0
        for group in groups {
            for r in extent[Int(group)] where rows[r].pushes && !dead[rows[r].link] { most = max(most, rows[r].wants(in: motions)) }
        }
        return most
    }

    /// The locks of a row's own joint take up its push at once.
    ///
    /// A stop, a motor or a spring steps by its response with the joint's
    /// locks holding, which is right once they have answered. Left to the
    /// lock solve that ends the iteration, the next row of the same joint,
    /// such as the friction of a hinge whose stop has just pushed, saw that
    /// push several times too large and took it back, and the two never
    /// agreed: a limb lying on its stop shook for as long as it lay there.
    private func answer(_ r: Int, _ delta: Double, _ motions: Motions, shifting: Bool) {
        let held = rows[r].held
        guard delta != 0, !held.isEmpty else { return }
        let relief = rows[r].relief
        for (p, lock) in held.enumerated() {
            let give = -relief[p] * delta
            if shifting { rows[lock].displacement += give } else { rows[lock].impulse += give }
            rows[lock].push(give, in: motions)
        }
    }

    /// Break a joint that is carrying more than it can bear.
    private func sever(_ index: Int, _ motions: Motions) {
        let joint = links[index].joint
        var force = D3.zero, torque = D3.zero
        for r in spans[index] {
            if rows[r].turning { torque += rows[r].direction * rows[r].impulse } else { force += rows[r].direction * rows[r].impulse }
        }
        var scale = 1.0
        if let most = joint.breakForce, force.norm > most * step { scale = most * step / force.norm }
        if let most = joint.breakTorque, torque.norm > most * step { scale = min(scale, most * step / torque.norm) }
        guard scale < 1 else { return }
        // Transmit only what the connection can bear. The rest of the
        // bodies' momentum survives the break.
        for r in spans[index] {
            let delta = rows[r].impulse * (scale - 1)
            rows[r].impulse += delta
            rows[r].push(delta, in: motions)
        }
        dead[index] = true
        // The factor still contains the broken joint. Finish this slice
        // row by row; the next slice factors what is left.
        blocks[island[index]].clear()
        for r in extent[island[index]] { rows[r].k = rows[r].free }
        for n in loads[index].indices { loads[index][n] = 0 }
    }

    /// A substep adds gravity to the velocities and moves the bodies before
    /// anything is solved, so a body held by a joint first falls and is then
    /// put back. The position pass restores the locks, but what it does not
    /// hold, such as the angle a stalled motor keeps or a weight resting on
    /// a stop, creeps. The loads those rows carried last time are the best
    /// estimate of what they are about to carry, so the position pass starts
    /// from where the bodies would be had those acted during the move, and
    /// the locks then settle around that. Only the part of a load that both
    /// the last slice and this one agree on counts: a blow is in one of them
    /// alone. Springs are left out. Their force follows from position and
    /// is already in the velocities.
    func lead(groups: ArraySlice<Int32>, couplings tied: ArraySlice<Int32>, _ shifts: Motions) {
        guard ahead > 0 else { return }
        func steady(_ before: Double, _ now: Double) -> Double {
            before * now > 0 ? (abs(before) < abs(now) ? before : now) : 0
        }
        for n in groups {
            for r in extent[Int(n)] where rows[r].resumed != 0 && !dead[rows[r].link] {
                let load = steady(rows[r].resumed, rows[r].impulse)
                if load != 0 { rows[r].push(load * ahead, in: shifts) }
            }
        }
        for r in tied where couplingRows[Int(r)].resumed != 0 {
            let row = couplingRows[Int(r)], load = steady(row.resumed, row.impulse)
            if load != 0 { row.apply(load * ahead, in: shifts) }
        }
    }

    func project(groups: ArraySlice<Int32>, couplings tied: ArraySlice<Int32>, _ shifts: Motions) -> Double {
        var error = 0.0
        for r in tied where couplingRows[Int(r)].projects {
            let link = couplings[couplingRows[Int(r)].link]
            if !dead[link.a] && !dead[link.b] { error = max(error, couplingRows[Int(r)].project(in: shifts)) }
        }
        for group in groups {
            let n = Int(group), together = blocks[n].factored
            for r in extent[n] where rows[r].projects && !(together && rows[r].block) && !dead[rows[r].link] {
                let before = rows[r].displacement
                error = max(error, rows[r].project(in: shifts))
                if together { answer(r, rows[r].displacement - before, shifts, shifting: true) }
            }
            if together { error = max(error, blocks[n].solvePosition(rows, shifts)) }
        }
        return error
    }
}
