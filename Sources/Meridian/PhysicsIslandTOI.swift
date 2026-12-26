import Foundation

/// Reusable scratch storage for per-island TOI sub-stepping.
/// Never allocated or mutated on substeps where no body triggers a TOI split.
struct TOIScratch {
    var parent: [Int32] = []
    var stamp: [UInt32] = []
    var fastStamp: [UInt32] = []
    var groupID: [Int32] = []
    var generation: UInt32 = 0
    var fastRoots: [Int] = []
    var pairSplits: [(Int, Int)] = []
    var savedPairs: [(Int, Int)] = []
    var groupManifolds = ManifoldCache()
    var finishedManifolds = ManifoldCache()
    var escapeTree = BoundsTree()
    var escapeLows: [D3] = []
    var escapeHighs: [D3] = []
    var escapeBuilt = false

    mutating func begin(_ count: Int) {
        if generation == UInt32.max || parent.count != count {
            parent = [Int32](repeating: 0, count: count)
            stamp = [UInt32](repeating: 0, count: count)
            fastStamp = [UInt32](repeating: 0, count: count)
            groupID = [Int32](repeating: -1, count: count)
            generation = 0
        }
        generation &+= 1
        fastRoots.removeAll(keepingCapacity: true)
        escapeBuilt = false
    }

    @inline(__always)
    mutating func admit(_ slot: Int) {
        if stamp[slot] == generation { return }
        stamp[slot] = generation
        parent[slot] = Int32(slot)
        groupID[slot] = -1
    }

    mutating func find(_ slot: Int) -> Int {
        admit(slot)
        var node = slot
        while Int(parent[node]) != node {
            let next = Int(parent[node])
            parent[node] = parent[next]
            node = next
        }
        return node
    }

    mutating func join(_ one: Int, _ two: Int) {
        let a = find(one)
        let b = find(two)
        if a < b { parent[b] = Int32(a) } else if b < a { parent[a] = Int32(b) }
    }

    mutating func markFast(_ slot: Int) {
        admit(slot)
        if fastStamp[slot] != generation {
            fastStamp[slot] = generation
            fastRoots.append(slot)
        }
    }

    @inline(__always)
    func isFast(_ slot: Int) -> Bool {
        slot < stamp.count && stamp[slot] == generation && groupID[slot] >= 0
    }
}

private struct FastTOIGroup {
    var roots: [Int] = []
    var colliders: [Int] = []
    var colliderSet = Set<Int>()
    var neighbors: [Int] = []
    var neighborSet = Set<Int>()
    var movingKinematics: [Int] = []
    var fixtures: [Fixture] = []
    var linkIndices: [Int] = []
    var mechanismIslands: [Int] = []
}

private struct FastRollback {
    let work: SolverWork
    let contactCount: Int
    let broken: Set<String>
    let suppressed: Set<UInt64>
    var savedBodies: [(Int, RigidBody)] = []
    var savedKinematics: [Int: RigidBody] = [:]
    var savedLinkLoads: [(Int, Double?)] = []
    var addedReportKeys: [UInt64] = []
    var savedReports: [(Int, Contact, D3)] = []
    var savedReportSeen = Set<Int>()
    var hasMechanism = false
    var mechLoads: [[Double]] = []
    var mechCouplingLoads: [[Double]] = []
    var mechDead: [Bool] = []
    var mechStill: [Bool] = []
    var mechIdle: [Bool] = []
}

extension PhysicsWorld {
    /// Step one physical substep `dt`, partitioning active dynamic bodies into
    /// deterministic TOI islands when any body requires a split (`duration < dt`).
    ///
    /// When no body requires a split, executes the exact single-slice path
    /// (bit-identical to `simulateSubstepGlobal`). When only one connected group
    /// exists and no calm bodies can be separated, falls back to the global path.
    /// If a fast group rebounds outside its initial swept AABB and encounters a
    /// non-static body outside its group, rolls back the substep's fast-group edits
    /// and executes `simulateSubstepGlobal` so no collision is ever dropped.
    mutating func simulateSubstepPerIsland(dt: Double, ground: TerrainStream?) {
        poseFixtures()
        var minBodyDuration = dt
        for i in 1..<bodies.count {
            let body = bodies[i]
            guard (body.radius == 0 || body.orbitRadius > 0) && body.motion.angular != .zero else { continue }
            var radians = max(0.02, min(0.15, 0.5 * body.half.min() / body.half.norm))
            if body.orbitRadius > 0 {
                radians = min(radians, sqrt(0.25 * body.half.min() / body.orbitRadius))
            }
            let limit = max(dt / 8, radians / body.motion.angular.norm)
            if limit < minBodyDuration { minBodyDuration = limit }
        }
        if let ground {
            for i in 1..<bodies.count where bodies[i].respondsToTerrain && !bodies[i].sleeping {
                let limit = ground.timeToImpact(bodies[i], minBodyDuration)
                if limit < minBodyDuration { minBodyDuration = limit }
            }
        }

        // Build full-substep swept AABBs over `dt`. When `minBodyDuration == dt`
        // this matches `timeToContact(dt, dt: dt, ground: ground)` bit for bit.
        bounds.removeAll(keepingCapacity: true)
        pairs.removeAll(keepingCapacity: true)
        var low = bodies[1].position
        var high = low
        for i in 1..<bodies.count {
            bounds.append(SweptBounds(bodies[i], index: i, duration: dt))
            let pos = bodies[i].position
            low = D3(min(low.x, pos.x), min(low.y, pos.y), min(low.z, pos.z))
            high = D3(max(high.x, pos.x), max(high.y, pos.y), max(high.z, pos.z))
        }
        let spread = high - low
        let xAxis = spread.x >= max(spread.y, spread.z) ? 0 : (spread.y >= spread.z ? 1 : 2)
        let yAxis = (xAxis + 1) % 3
        let zAxis = (xAxis + 2) % 3
        bounds.sort { $0.low[xAxis] < $1.low[xAxis] }
        if !sweep(xAxis, yAxis, zAxis) { overlaps() }

        var anyPairSplit = false
        toi.pairSplits.removeAll(keepingCapacity: true)
        for key in overlapping {
            let a = bounds[Int(key >> 32)].index
            let b = bounds[Int(key & 0xffff_ffff)].index
            let f = admit(a, b, duration: dt, substep: dt)
            if f < 1.0 {
                anyPairSplit = true
                toi.pairSplits.append((min(a, b), max(a, b)))
            }
        }

        // Fast path: no body or pair needs a TOI split. Bit-identical to global step.
        if minBodyDuration == dt && !anyPairSplit {
            var awakeDynamic = 0
            for i in 1..<bodies.count where bodies[i].owner == nil && !bodies[i].sleeping && bodies[i].inverseMass > 0 {
                awakeDynamic += 1
            }
            work.toiCalmSubsteps += 1
            work.toiCalmBodyAdvances += awakeDynamic
            work.maxTOISubsteps = max(work.maxTOISubsteps, 1)
            executeGlobalSlice(duration: dt, dt: dt, first: true, ground: ground)
            return
        }

        // Don't reserve the partition and rollback frames on the common
        // single-slice path. Cache bakes run on a small worker stack.
        guard let (groups, calmRootCount) = partitionIslands(dt: dt, minBodyDuration: minBodyDuration, ground: ground) else {
            answered.removeAll(keepingCapacity: true)
            simulateSubstepGlobal(dt: dt, ground: ground)
            return
        }
        advanceIslands(groups, calmRootCount: calmRootCount, dt: dt, ground: ground)
    }

    /// Partition awake dynamic roots into deterministic connected TOI groups.
    private mutating func partitionIslands(dt: Double, minBodyDuration: Double, ground: TerrainStream?)
        -> ([FastTOIGroup], Int)? {
        let bodyCount = bodies.count
        toi.begin(bodyCount)
        if minBodyDuration < dt {
            for i in 1..<bodyCount {
                let body = bodies[i]
                let r = slot(i)
                guard bodies[r].inverseMass > 0 && !bodies[r].sleeping else { continue }
                if (body.radius == 0 || body.orbitRadius > 0) && body.motion.angular != .zero {
                    var radians = max(0.02, min(0.15, 0.5 * body.half.min() / body.half.norm))
                    if body.orbitRadius > 0 {
                        radians = min(radians, sqrt(0.25 * body.half.min() / body.orbitRadius))
                    }
                    if max(dt / 8, radians / body.motion.angular.norm) < dt {
                        toi.markFast(r)
                    }
                }
                if let ground, body.respondsToTerrain && !body.sleeping {
                    if ground.timeToImpact(body, dt) < dt {
                        toi.markFast(r)
                    }
                }
            }
        }
        for (i, j) in toi.pairSplits {
            let a = slot(i)
            let b = slot(j)
            if bodies[a].inverseMass > 0 && !bodies[a].sleeping { toi.markFast(a) }
            if bodies[b].inverseMass > 0 && !bodies[b].sleeping { toi.markFast(b) }
        }
        for (i, j) in pairs {
            let a = slot(i)
            let b = slot(j)
            if bodies[a].inverseMass > 0 && !bodies[a].sleeping &&
                bodies[b].inverseMass > 0 && !bodies[b].sleeping {
                toi.join(a, b)
            }
        }
        for link in links where !linkStill[link.row] && !broken.contains(link.name) {
            let a = link.i
            let b = link.j
            if bodies[a].inverseMass > 0 && !bodies[a].sleeping &&
                bodies[b].inverseMass > 0 && !bodies[b].sleeping {
                toi.join(a, b)
            }
        }
        if !mechanism.isEmpty {
            for (idx, link) in mechanism.links.enumerated() where !mechanism.still[idx] && !mechanism.dead[idx] {
                let a = link.i
                let b = link.j
                if link.freeA && link.freeB && !bodies[a].sleeping && !bodies[b].sleeping {
                    toi.join(a, b)
                }
            }
            for coupling in mechanism.couplings where
                !mechanism.dead[coupling.a] && !mechanism.dead[coupling.b] &&
                !mechanism.still[coupling.a] && !mechanism.still[coupling.b] {
                let la = mechanism.links[coupling.a]
                let lb = mechanism.links[coupling.b]
                let ma = la.freeA ? la.i : la.j
                let mb = lb.freeA ? lb.i : lb.j
                if bodies[ma].inverseMass > 0 && !bodies[ma].sleeping &&
                    bodies[mb].inverseMass > 0 && !bodies[mb].sleeping {
                    toi.join(ma, mb)
                }
            }
        }

        // Propagate fast flags to deterministic group leaders (lowest root slot).
        var fastLeaders = [Int]()
        var leaderSeen = Set<Int>()
        for r in toi.fastRoots {
            let leader = toi.find(r)
            if leaderSeen.insert(leader).inserted { fastLeaders.append(leader) }
        }
        fastLeaders.sort()
        guard !fastLeaders.isEmpty else { return nil }
        for (g, leader) in fastLeaders.enumerated() {
            toi.groupID[leader] = Int32(g)
        }

        var groups = [FastTOIGroup](repeating: FastTOIGroup(), count: fastLeaders.count)
        var calmRootCount = 0
        let gen = toi.generation
        for i in 1..<bodyCount where bodies[i].owner == nil && !bodies[i].sleeping && bodies[i].inverseMass > 0 {
            if toi.stamp[i] == gen {
                let leader = toi.find(i)
                let gid = toi.groupID[leader]
                toi.groupID[i] = gid
                if gid >= 0 {
                    let g = Int(gid)
                    groups[g].roots.append(i)
                    groups[g].colliders.append(i)
                    groups[g].colliderSet.insert(i)
                    continue
                }
            }
            calmRootCount += 1
        }

        // If no calm body can be separated from fast groups, run the exact global path.
        guard calmRootCount > 0 else { return nil }

        // Attach fixtures, pairs, links, and mechanisms to their owning fast group.
        if !fixtures.isEmpty {
            for fixture in fixtures where toi.isFast(fixture.owner) {
                let g = Int(toi.groupID[fixture.owner])
                groups[g].fixtures.append(fixture)
                groups[g].colliders.append(fixture.index)
                groups[g].colliderSet.insert(fixture.index)
            }
            for g in groups.indices { groups[g].colliders.sort() }
        }

        var movingKinematicSet = [Set<Int>](repeating: [], count: groups.count)
        @inline(__always)
        func recordMovingKinematic(_ endpoint: Int, group g: Int) {
            let k = slot(endpoint)
            if k > 0 && k < bodyCount && bodies[k].inverseMass == 0 && !bodies[k].sleeping && bodies[k].moving {
                if movingKinematicSet[g].insert(k).inserted { groups[g].movingKinematics.append(k) }
            }
        }
        for (i, j) in pairs {
            let a = slot(i)
            let b = slot(j)
            let fa = toi.isFast(a)
            let fb = toi.isFast(b)
            if fa && !fb {
                let g = Int(toi.groupID[a])
                if groups[g].neighborSet.insert(j).inserted {
                    groups[g].neighbors.append(j)
                    recordMovingKinematic(b, group: g)
                }
            } else if fb && !fa {
                let g = Int(toi.groupID[b])
                if groups[g].neighborSet.insert(i).inserted {
                    groups[g].neighbors.append(i)
                    recordMovingKinematic(a, group: g)
                }
            }
        }

        for (idx, link) in links.enumerated() where !linkStill[link.row] && !broken.contains(link.name) {
            let fa = toi.isFast(link.i)
            let fb = toi.isFast(link.j)
            if fa {
                let g = Int(toi.groupID[link.i])
                groups[g].linkIndices.append(idx)
                if !fb { recordMovingKinematic(link.j, group: g) }
            } else if fb {
                let g = Int(toi.groupID[link.j])
                groups[g].linkIndices.append(idx)
                recordMovingKinematic(link.i, group: g)
            }
        }
        for g in groups.indices {
            groups[g].neighbors.sort()
            groups[g].movingKinematics.sort()
        }
        return (groups, calmRootCount)
    }

    private mutating func advanceIslands(_ partition: [FastTOIGroup], calmRootCount: Int, dt: Double, ground: TerrainStream?) {
        var groups = partition
        let bodyCount = bodies.count
        var anyFastMechanism = false
        var fastMechIslands = [Bool]()
        let savedMechStill = [Bool]()
        let savedMechIdle = [Bool]()
        if !mechanism.isEmpty {
            fastMechIslands = [Bool](repeating: false, count: mechanism.islands.count)
            for n in mechanism.islands.indices where !mechanism.idle[n] {
                let firstLink = mechanism.links[mechanism.order[mechanism.islands[n].lowerBound]]
                let mover = firstLink.freeA ? firstLink.i : firstLink.j
                if toi.isFast(mover) {
                    let g = Int(toi.groupID[mover])
                    groups[g].mechanismIslands.append(n)
                    fastMechIslands[n] = true
                    anyFastMechanism = true
                }
            }
            if anyFastMechanism {
                // Fast groups containing active 6-axis mechanisms or couplings fall back to
                // the global TOI loop so inertia stiffening and pinned baselines remain exact.
                // Calm mechanisms alongside a fast rigid body still take a single step.
                answered.removeAll(keepingCapacity: true)
                simulateSubstepGlobal(dt: dt, ground: ground)
                return
            }
        }

        // Capture initial `t = 0` rollback state ONLY for fast-group bodies/loads.
        var rollback = FastRollback(work: work, contactCount: contacts.count, broken: broken, suppressed: suppressed)
        for g in groups.indices {
            for r in groups[g].roots { rollback.savedBodies.append((r, bodies[r])) }
            for f in groups[g].fixtures { rollback.savedBodies.append((f.index, bodies[f.index])) }
            for k in groups[g].movingKinematics where rollback.savedKinematics[k] == nil {
                rollback.savedKinematics[k] = bodies[k]
                if !fixtures.isEmpty {
                    for f in fixtures where f.owner == k { rollback.savedBodies.append((f.index, bodies[f.index])) }
                }
            }
            for idx in groups[g].linkIndices {
                let row = links[idx].row
                rollback.savedLinkLoads.append((row, linkLoads[row]))
            }
        }
        if anyFastMechanism {
            rollback.hasMechanism = true
            rollback.mechLoads = mechanism.loads
            rollback.mechCouplingLoads = mechanism.couplingLoads
            rollback.mechDead = mechanism.dead
            rollback.mechStill = savedMechStill
            rollback.mechIdle = savedMechIdle
        }

        // Keep full-substep `pairs` and full-world `manifolds` untouched while
        // stepping each fast group with its own tiny manifold cache.
        var savedPairs = [(Int, Int)]()
        swap(&savedPairs, &toi.savedPairs)
        savedPairs.removeAll(keepingCapacity: true)
        swap(&savedPairs, &pairs)

        var fullManifolds = ManifoldCache()
        swap(&fullManifolds, &manifolds)

        toi.finishedManifolds.removeAll()
        answered.removeAll(keepingCapacity: true)

        // Ensure `manifolds`, `pairs`, and mechanism masks are restored on any exit.
        var restoredPairs = false
        var restoredManifolds = false
        func restorePairs() {
            guard !restoredPairs else { return }
            swap(&savedPairs, &pairs)
            swap(&savedPairs, &toi.savedPairs)
            restoredPairs = true
        }
        func restoreManifolds() {
            guard !restoredManifolds else { return }
            swap(&fullManifolds, &manifolds)
            restoredManifolds = true
        }
        func restoreMechanisms() {
            guard anyFastMechanism else { return }
            mechanism.still = savedMechStill
            mechanism.idle = savedMechIdle
            for idx in mechanism.dead.indices where mechanism.dead[idx] {
                mechanism.still[idx] = true
            }
        }
        func applyRollback() {
            restoreMechanisms()
            restoreManifolds()
            restorePairs()
            for (idx, body) in rollback.savedBodies { bodies[idx] = body }
            for (idx, body) in rollback.savedKinematics { bodies[idx] = body }
            for (row, load) in rollback.savedLinkLoads { linkLoads[row] = load }
            for key in rollback.addedReportKeys { reports.removeValue(forKey: key) }
            if contacts.count > rollback.contactCount {
                contacts.removeSubrange(rollback.contactCount..<contacts.count)
                thrusts.removeSubrange(rollback.contactCount..<thrusts.count)
                touching.removeSubrange(rollback.contactCount..<touching.count)
            }
            for (idx, contact, thrust) in rollback.savedReports {
                contacts[idx] = contact
                thrusts[idx] = thrust
            }
            broken = rollback.broken
            suppressed = rollback.suppressed
            if rollback.hasMechanism {
                mechanism.loads = rollback.mechLoads
                mechanism.couplingLoads = rollback.mechCouplingLoads
                mechanism.dead = rollback.mechDead
                mechanism.still = rollback.mechStill
                mechanism.idle = rollback.mechIdle
            }
            work = rollback.work
            work.toiFallbacks += 1
            answered.removeAll(keepingCapacity: true)
        }

        // Precompute kinematic fixtures for fast groups that touch moving kinematics.
        var kinematicFixtures = [Int: [Fixture]]()
        if !fixtures.isEmpty && !rollback.savedKinematics.isEmpty {
            for f in fixtures where rollback.savedKinematics[f.owner] != nil {
                kinematicFixtures[f.owner, default: []].append(f)
            }
        }

        work.toiSplits += 1
        var maxTaken = calmRootCount > 0 ? 1 : 0

        for gIndex in groups.indices {
            // Snapshot initial swept bounds for each collider in this group at `t = 0`.
            var initialLows = [D3]()
            var initialHighs = [D3]()
            initialLows.reserveCapacity(groups[gIndex].colliders.count)
            initialHighs.reserveCapacity(groups[gIndex].colliders.count)
            for c in groups[gIndex].colliders {
                let b = SweptBounds(bodies[c], index: c, duration: dt)
                initialLows.append(b.low)
                initialHighs.append(b.high)
            }

            // Seed this group's manifold cache from `fullManifolds` (O(|group|)).
            toi.groupManifolds.removeAll()
            let gColliders = groups[gIndex].colliders
            let gNeighbors = groups[gIndex].neighbors
            if !fullManifolds.isEmpty {
                for aIdx in gColliders.indices {
                    let c = gColliders[aIdx]
                    if bodies[c].respondsToTerrain {
                        let key = ManifoldCache.key(c, 0)
                        for load in fullManifolds.loads(key) { toi.groupManifolds.append(load, to: key) }
                        toi.groupManifolds.close()
                    }
                    for bIdx in (aIdx + 1)..<gColliders.count {
                        let other = gColliders[bIdx]
                        let key = ManifoldCache.key(min(c, other), max(c, other))
                        for load in fullManifolds.loads(key) { toi.groupManifolds.append(load, to: key) }
                        toi.groupManifolds.close()
                    }
                    for n in gNeighbors {
                        let key = ManifoldCache.key(min(c, n), max(c, n))
                        for load in fullManifolds.loads(key) { toi.groupManifolds.append(load, to: key) }
                        toi.groupManifolds.close()
                    }
                }
            }
            swap(&toi.groupManifolds, &manifolds)

            let groupHasMech = !groups[gIndex].mechanismIslands.isEmpty
            if anyFastMechanism {
                mechanism.idle = [Bool](repeating: true, count: savedMechIdle.count)
                mechanism.still = [Bool](repeating: true, count: savedMechStill.count)
                for n in groups[gIndex].mechanismIslands {
                    mechanism.idle[n] = savedMechIdle[n]
                    for pos in mechanism.islands[n] {
                        let linkIdx = mechanism.order[pos]
                        mechanism.still[linkIdx] = savedMechStill[linkIdx]
                    }
                }
            }

            var gRemaining = dt
            var gTaken = 0
            var escaped = false
            for slice in 0..<16 {
                if gRemaining <= 0 { break }
                let elapsed = dt - gRemaining
                for k in groups[gIndex].movingKinematics {
                    if var base = rollback.savedKinematics[k] {
                        if elapsed > 0 { base.advance(elapsed) }
                        bodies[k] = base
                        if let kFix = kinematicFixtures[k] { poseGroupFixtures(kFix) }
                    }
                }
                if !groups[gIndex].fixtures.isEmpty { poseGroupFixtures(groups[gIndex].fixtures) }

                // On rebound slices, verify no collider left its initial `dt` swept AABB
                // and encountered a new external body.
                if slice > 0 {
                    var addedStatic = false
                    for (ci, c) in groups[gIndex].colliders.enumerated() {
                        let b = SweptBounds(bodies[c], index: c, duration: gRemaining)
                        let lo = initialLows[ci]
                        let hi = initialHighs[ci]
                        if b.low.x >= lo.x && b.low.y >= lo.y && b.low.z >= lo.z &&
                            b.high.x <= hi.x && b.high.y <= hi.y && b.high.z <= hi.z {
                            continue
                        }
                        ensureEscapeTree()
                        let cRoot = slot(c)
                        let cBody = bodies[c]
                        var newStatics = [Int]()
                        let eLows = toi.escapeLows
                        let eHighs = toi.escapeHighs
                        toi.escapeTree.overlapping(b.low, b.high) { item in
                            if escaped { return }
                            let k = item + 1
                            if k == c || groups[gIndex].colliderSet.contains(k) || groups[gIndex].neighborSet.contains(k) {
                                return
                            }
                            let kLow = eLows[item]
                            let kHigh = eHighs[item]
                            guard kLow.x <= b.high.x && kHigh.x >= b.low.x &&
                                kLow.y <= b.high.y && kHigh.y >= b.low.y &&
                                kLow.z <= b.high.z && kHigh.z >= b.low.z else { return }
                            let kRoot = slot(k)
                            if kRoot == cRoot { return }
                            let i = min(c, k), j = max(c, k)
                            if !suppressed.isEmpty && suppressed.contains(pairKey(i, j)) { return }
                            let kBody = bodies[k]
                            let isStatic = bodies[kRoot].inverseMass == 0 && !bodies[kRoot].sleeping
                                && !bodies[kRoot].moving && kBody.material.kind != .trigger
                                && cBody.material.kind != .trigger
                            if isStatic {
                                newStatics.append(k)
                            } else {
                                escaped = true
                            }
                        }
                        if escaped { break }
                        for k in newStatics where groups[gIndex].neighborSet.insert(k).inserted {
                            groups[gIndex].neighbors.append(k)
                            addedStatic = true
                            if !fullManifolds.isEmpty {
                                for gc in groups[gIndex].colliders {
                                    let key = ManifoldCache.key(min(gc, k), max(gc, k))
                                    for load in fullManifolds.loads(key) { manifolds.append(load, to: key) }
                                    manifolds.close()
                                }
                            }
                        }
                    }
                    if escaped { break }
                    if addedStatic { groups[gIndex].neighbors.sort() }
                }

                let duration = groupTimeToContact(groups[gIndex], remaining: gRemaining, dt: dt, ground: ground)
                for r in groups[gIndex].roots {
                    bodies[r].advance(duration)
                }
                work.toiFastBodyAdvances += groups[gIndex].roots.count
                let nextElapsed = elapsed + duration
                for k in groups[gIndex].movingKinematics {
                    if var base = rollback.savedKinematics[k] {
                        if nextElapsed > 0 { base.advance(nextElapsed) }
                        bodies[k] = base
                        if let kFix = kinematicFixtures[k] { poseGroupFixtures(kFix) }
                    }
                }
                if !groups[gIndex].fixtures.isEmpty { poseGroupFixtures(groups[gIndex].fixtures) }

                if groupHasMech { mechanism.stiffen(&bodies, substep: dt, warm: warmStarts) }
                constraints.removeAll(keepingCapacity: true)
                if let ground {
                    for c in groups[gIndex].colliders where bodies[c].respondsToTerrain && !bodies[c].sleeping {
                        patch.terrain(bodies[c], ground)
                        if !patch.hits.isEmpty {
                            let beforeCount = contacts.count
                            register(c, 0, duration: duration)
                            if contacts.count > beforeCount { rollback.addedReportKeys.append(pairKey(c, 0)) }
                        }
                    }
                }
                for (i, j) in pairs {
                    let isBoxBox = bodies[i].shape == nil && bodies[j].shape == nil
                        && bodies[i].radius == 0 && bodies[j].radius == 0
                    let canPair = changes.paired && !bodies[i].sleeping && !bodies[j].sleeping
                        && bodies[slot(i)].inverseMass > 0 && bodies[slot(j)].inverseMass > 0
                        && (isBoxBox || ((bodies[i].shape != nil || bodies[j].shape != nil)
                                         && bodies[i].mesh == nil && bodies[j].mesh == nil))
                    let canKeepFace = changes.stacked && isBoxBox
                    let lookedUp = (canPair || canKeepFace) && !manifolds.isEmpty
                    let prior: ArraySlice<ContactLoad> = lookedUp ? manifolds.loads(ManifoldCache.key(i, j)) : []
                    let wasPaired = canPair && !prior.isEmpty
                    let previousFace = canKeepFace ? prior.first.flatMap { ContactPatch.boxReferenceFace(of: $0.feature) } : nil
                    patch.intersect(bodies[i], bodies[j], paired: wasPaired, previousFace: previousFace)
                    guard !patch.hits.isEmpty else { continue }
                    if (bodies[i].sleeping || bodies[j].sleeping) &&
                        bodies[i].material.kind != .trigger && bodies[j].material.kind != .trigger {
                        if holds, grazes(i, j, duration) { continue }
                        if groupHasMech { mechanism.relax(&bodies) }
                        swap(&toi.groupManifolds, &manifolds)
                        restoreMechanisms()
                        restoreManifolds()
                        restorePairs()
                        wake = bodies[slot(bodies[i].sleeping ? i : j)].id
                        return
                    }
                    let beforeCount = contacts.count
                    register(i, j, duration: duration, kept: lookedUp ? prior : nil)
                    if contacts.count > beforeCount { rollback.addedReportKeys.append(pairKey(i, j)) }
                }
                for row in constraints where row.report < rollback.contactCount {
                    if rollback.savedReportSeen.insert(row.report).inserted {
                        rollback.savedReports.append((row.report, contacts[row.report], thrusts[row.report]))
                    }
                }
                if !groups[gIndex].linkIndices.isEmpty {
                    joints.removeAll(keepingCapacity: true)
                    for idx in groups[gIndex].linkIndices {
                        let link = links[idx]
                        guard !linkStill[link.row] && !broken.contains(link.name) else { continue }
                        let warm = warmStarts ? linkLoads[link.row] : nil
                        joints.append(JointConstraint(link, bodies[link.i], bodies[link.j],
                                                      duration: max(dt / 64, duration), warm: warm ?? 0))
                        if warm != nil { work.resumed += 1 }
                    }
                } else {
                    joints.removeAll(keepingCapacity: true)
                }
                if groupHasMech {
                    work.resumed += mechanism.build(bodies, dt: max(dt / 64, duration), duration: duration,
                                                    substep: dt, first: slice == 0, warm: warmStarts)
                }
                let hasRows = !constraints.isEmpty || !joints.isEmpty || (groupHasMech && mechanism.rowCount > 0)
                if hasRows {
                    solve(duration, sustained: duration >= dt * 0.25,
                          activeSlots: groups[gIndex].roots, includeMechanisms: groupHasMech)
                } else {
                    manifolds.removeAll()
                }
                if groupHasMech { mechanism.relax(&bodies) }
                gTaken += 1
                work.toiFastSubsteps += 1
                gRemaining -= duration
            }

            // Restore moving kinematics touched by this group back to `t = 0`.
            for k in groups[gIndex].movingKinematics {
                if let base = rollback.savedKinematics[k] {
                    bodies[k] = base
                    if let kFix = kinematicFixtures[k] { poseGroupFixtures(kFix) }
                }
            }

            swap(&toi.groupManifolds, &manifolds)
            if escaped {
                applyRollback()
                simulateSubstepGlobal(dt: dt, ground: ground)
                return
            }
            toi.finishedManifolds.merge(toi.groupManifolds)
            if gTaken > maxTaken { maxTaken = gTaken }
        }

        restoreManifolds()
        restorePairs()

        // Calm pass: advance every non-fast awake dynamic body and moving kinematic
        // once across the full `dt` interval.
        if anyFastMechanism {
            mechanism.idle = savedMechIdle
            mechanism.still = savedMechStill
            for n in fastMechIslands.indices where fastMechIslands[n] {
                mechanism.idle[n] = true
                for pos in mechanism.islands[n] {
                    mechanism.still[mechanism.order[pos]] = true
                }
            }
        }

        var calmHasMech = false
        if !mechanism.isEmpty {
            for idle in mechanism.idle where !idle { calmHasMech = true; break }
        }

        for i in 1..<bodyCount where bodies[i].owner == nil && !bodies[i].sleeping && !toi.isFast(i) {
            bodies[i].advance(dt)
        }
        if !fixtures.isEmpty { poseFixtures() }

        if calmRootCount > 0 {
            work.toiCalmSubsteps += 1
            work.toiCalmBodyAdvances += calmRootCount
            if calmHasMech { mechanism.stiffen(&bodies, substep: dt, warm: warmStarts) }
            constraints.removeAll(keepingCapacity: true)
            if let ground {
                for i in 1..<bodyCount where bodies[i].respondsToTerrain && !bodies[i].sleeping && !toi.isFast(slot(i)) {
                    patch.terrain(bodies[i], ground)
                    if !patch.hits.isEmpty { register(i, 0, duration: dt) }
                }
            }
            for (i, j) in pairs {
                let a = slot(i)
                let b = slot(j)
                if toi.isFast(a) || toi.isFast(b) { continue }
                let isBoxBox = bodies[i].shape == nil && bodies[j].shape == nil
                    && bodies[i].radius == 0 && bodies[j].radius == 0
                let canPair = changes.paired && !bodies[i].sleeping && !bodies[j].sleeping
                    && bodies[a].inverseMass > 0 && bodies[b].inverseMass > 0
                    && (isBoxBox || ((bodies[i].shape != nil || bodies[j].shape != nil)
                                     && bodies[i].mesh == nil && bodies[j].mesh == nil))
                let canKeepFace = changes.stacked && isBoxBox
                let lookedUp = (canPair || canKeepFace) && !manifolds.isEmpty
                let prior: ArraySlice<ContactLoad> = lookedUp ? manifolds.loads(ManifoldCache.key(i, j)) : []
                let wasPaired = canPair && !prior.isEmpty
                let previousFace = canKeepFace ? prior.first.flatMap { ContactPatch.boxReferenceFace(of: $0.feature) } : nil
                patch.intersect(bodies[i], bodies[j], paired: wasPaired, previousFace: previousFace)
                guard !patch.hits.isEmpty else { continue }
                if (bodies[i].sleeping || bodies[j].sleeping) &&
                    bodies[i].material.kind != .trigger && bodies[j].material.kind != .trigger {
                    if holds, grazes(i, j, dt) { continue }
                    if calmHasMech { mechanism.relax(&bodies) }
                    restoreMechanisms()
                    wake = bodies[slot(bodies[i].sleeping ? i : j)].id
                    return
                }
                register(i, j, duration: dt, kept: lookedUp ? prior : nil)
            }
            joints.removeAll(keepingCapacity: true)
            if !links.isEmpty {
                for link in links where !linkStill[link.row] && !broken.contains(link.name) {
                    if toi.isFast(link.i) || toi.isFast(link.j) { continue }
                    let warm = warmStarts ? linkLoads[link.row] : nil
                    joints.append(JointConstraint(link, bodies[link.i], bodies[link.j], duration: dt, warm: warm ?? 0))
                    if warm != nil { work.resumed += 1 }
                }
            }
            if calmHasMech {
                work.resumed += mechanism.build(bodies, dt: dt, duration: dt, substep: dt, first: true, warm: warmStarts)
            }
            if !constraints.isEmpty || !joints.isEmpty || (calmHasMech && mechanism.rowCount > 0) {
                solve(dt, sustained: true, includeMechanisms: calmHasMech)
            } else {
                manifolds.removeAll()
            }
            if calmHasMech { mechanism.relax(&bodies) }
        } else {
            manifolds.removeAll()
        }

        restoreMechanisms()
        manifolds.merge(toi.finishedManifolds)
        work.maxTOISubsteps = max(work.maxTOISubsteps, maxTaken)
    }

    private mutating func poseGroupFixtures(_ groupFixtures: [Fixture]) {
        for fixture in groupFixtures {
            let p = bodies[fixture.owner]
            let arm = p.basis.rotate(fixture.offset)
            bodies[fixture.index].position = p.position + arm
            bodies[fixture.index].orient(p.orientation * fixture.rotation)
            bodies[fixture.index].motion = RigidMotion(linear: p.motion.velocity(at: arm), angular: p.motion.angular)
        }
    }

    private mutating func ensureEscapeTree() {
        guard !toi.escapeBuilt else { return }
        let count = bodies.count - 1
        if toi.escapeLows.count != count {
            toi.escapeLows = [D3](repeating: .zero, count: count)
            toi.escapeHighs = [D3](repeating: .zero, count: count)
        }
        for box in bounds {
            toi.escapeLows[box.index - 1] = box.low
            toi.escapeHighs[box.index - 1] = box.high
        }
        toi.escapeTree = BoundsTree(low: toi.escapeLows, high: toi.escapeHighs)
        toi.escapeBuilt = true
    }

    private mutating func groupTimeToContact(_ group: FastTOIGroup, remaining: Double, dt: Double,
                                             ground: TerrainStream?) -> Double {
        var duration = remaining
        for c in group.colliders {
            let body = bodies[c]
            if (body.radius == 0 || body.orbitRadius > 0) && body.motion.angular != .zero {
                var radians = max(0.02, min(0.15, 0.5 * body.half.min() / body.half.norm))
                if body.orbitRadius > 0 {
                    radians = min(radians, sqrt(0.25 * body.half.min() / body.orbitRadius))
                }
                duration = min(duration, max(dt / 8, radians / body.motion.angular.norm))
            }
        }
        if let ground {
            for c in group.colliders where bodies[c].respondsToTerrain && !bodies[c].sleeping {
                duration = ground.timeToImpact(bodies[c], duration)
            }
        }

        pairs.removeAll(keepingCapacity: true)
        let cCount = group.colliders.count
        let nCount = group.neighbors.count
        var cBounds = [SweptBounds]()
        cBounds.reserveCapacity(cCount)
        for c in group.colliders { cBounds.append(SweptBounds(bodies[c], index: c, duration: duration)) }
        var nBounds = [SweptBounds]()
        nBounds.reserveCapacity(nCount)
        for n in group.neighbors { nBounds.append(SweptBounds(bodies[n], index: n, duration: duration)) }

        var fraction = 1.0
        for i in 0..<cCount {
            let a = cBounds[i]
            for j in (i + 1)..<cCount {
                let b = cBounds[j]
                guard a.low.x <= b.high.x && a.high.x >= b.low.x &&
                    a.low.y <= b.high.y && a.high.y >= b.low.y &&
                    a.low.z <= b.high.z && a.high.z >= b.low.z else { continue }
                fraction = min(fraction, admit(a.index, b.index, duration: duration, substep: dt))
            }
            for j in 0..<nCount {
                let b = nBounds[j]
                guard a.low.x <= b.high.x && a.high.x >= b.low.x &&
                    a.low.y <= b.high.y && a.high.y >= b.low.y &&
                    a.low.z <= b.high.z && a.high.z >= b.low.z else { continue }
                fraction = min(fraction, admit(a.index, b.index, duration: duration, substep: dt))
            }
        }
        return duration * fraction
    }
}
