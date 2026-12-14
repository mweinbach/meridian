import Foundation

extension MechanismState {
    /// The body a link can move, either one when it can move both.
    private func mover(_ index: Int) -> Int { links[index].freeA ? links[index].i : links[index].j }

    /// Find the mechanisms whose bodies are all asleep. They stay out of
    /// the tick. Returns a sleeping body that must wake instead: one tied
    /// to a body that is awake, or held by a collider that is being moved.
    mutating func rest(_ bodies: [RigidBody]) -> Int? {
        guard bodies.contains(where: \.sleeping) else { return nil }
        for n in islands.indices {
            var asleep: Int?, awake = false, driven = false
            for position in islands[n] {
                let link = links[order[position]]
                for (slot, free) in [(link.i, link.freeA), (link.j, link.freeB)] {
                    if !free { driven = driven || (slot != 0 && bodies[slot].moving) }
                    else if bodies[slot].sleeping { asleep = asleep ?? slot }
                    else { awake = true }
                }
            }
            guard let asleep else { continue }
            if awake || driven { return asleep }
            idle[n] = true
            for position in islands[n] { still[order[position]] = true }
        }
        // A coupling ties two mechanisms that may share no body.
        for coupling in couplings where still[coupling.a] != still[coupling.b] {
            return mover(still[coupling.a] ? coupling.a : coupling.b)
        }
        return nil
    }

    /// Put the bodies of every waking mechanism in one island each, and
    /// those of two coupled mechanisms in the same one.
    func tie(_ islands: inout SolverIslands) {
        for (index, link) in links.enumerated() where !still[index] {
            if link.freeA && link.freeB { islands.join(link.i, link.j) } else { islands.include(mover(index)) }
        }
        for row in couplingRows {
            let coupling = couplings[row.link]
            islands.join(mover(coupling.a), mover(coupling.b))
        }
    }

    /// File each mechanism and each coupling row under its island.
    func file(groups: inout IslandList, couplings tied: inout IslandList, island of: [Int32]) {
        for n in islands.indices { groups.append(idle[n] ? -1 : of[mover(order[islands[n].lowerBound])]) }
        for row in couplingRows { tied.append(of[mover(couplings[row.link].a)]) }
    }

    /// Lay the rows open for the islands to solve, each its own.
    mutating func withRows<R>(_ body: (MechanismRows) -> R) -> R {
        var rows = [JointRow](), couplingRows = [CouplingRow](), blocks = [JointBlock](), dead = [Bool](), loads = [[Double]]()
        swap(&rows, &self.rows)
        swap(&couplingRows, &self.couplingRows)
        swap(&blocks, &self.blocks)
        swap(&dead, &self.dead)
        swap(&loads, &self.loads)
        defer {
            swap(&rows, &self.rows)
            swap(&couplingRows, &self.couplingRows)
            swap(&blocks, &self.blocks)
            swap(&dead, &self.dead)
            swap(&loads, &self.loads)
        }
        return rows.withUnsafeMutableBufferPointer { rows in
            couplingRows.withUnsafeMutableBufferPointer { couplingRows in
                blocks.withUnsafeMutableBufferPointer { blocks in
                    dead.withUnsafeMutableBufferPointer { dead in
                        loads.withUnsafeMutableBufferPointer { loads in
                            body(MechanismRows(rows: rows, couplingRows: couplingRows, blocks: blocks, dead: dead,
                                               loads: loads, links: links, couplings: couplings, extent: extent,
                                               spans: spans, island: island, fragile: fragile, step: step, ahead: ahead))
                        }
                    }
                }
            }
        }
    }

    /// Note the links that broke in the solve just finished.
    mutating func gatherBroken() {
        for index in breakable where dead[index] && !retired[index] {
            retired[index] = true
            fresh.append(index)
        }
    }
}
