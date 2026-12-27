import Foundation

extension Game {
    /// Step every deformable one tick, in name order. This runs after the
    /// rigid step, so pins and colliders are where the tick ends, and what
    /// the particles gave the bodies is in their velocities for the next.
    /// Deformables that opt into `collideOthers` and overlap are grouped into
    /// connected components and stepped together substep-by-substep.
    func advanceDeformables(coupleBodies: Bool) {
        let ids = deformableIDs
        var paired = [String]()
        for id in ids where entities[id]?.deformable?.collideOthers == true { paired.append(id) }
        if paired.count < 2 {
            for id in ids {
                let solo = entities[id]?.deformable?.collideOthers == true
                advanceDeformable(id, couple: coupleBodies, neighbors: solo ? [] : nil)
            }
            return
        }
        // Build padded AABBs and group overlapping `collideOthers` entities via union-find.
        var boxes = [DeformablePairContact.Bounds?]()
        boxes.reserveCapacity(paired.count)
        let dt = Self.timeStep
        for id in paired {
            bindDeformable(id)
            guard let world = presentedEntity(id), let settings = world.deformable,
                  let rig = deformableRig(world, settings) else {
                boxes.append(nil)
                continue
            }
            let state = deformableState(id, rig, settings, at: world)
            var fastest = 0.0
            for v in state.velocities { fastest = max(fastest, (v * v).sum()) }
            let grav = abs(physics.gravity * (settings.gravity ?? 1))
            let pad = settings.resolvedThickness + (fastest.squareRoot() + grav * dt) * dt + 0.05
            let box = DeformablePairContact.bounds(of: state.points)
            var low = box.low, high = box.high
            // Prescribed targets can cross a sleeping neighbour with no
            // velocity in the saved particle state.
            if let pins = settings.pins {
                let basis = Basis(world)
                for pin in pins {
                    let anchor = pin.to.flatMap { deformableAnchor(of: $0, joint: pin.joint) }
                    for (k, vertex) in pin.vertices.enumerated() {
                        guard let i = rig.particle(ofVertex: vertex) else { continue }
                        let target = pinTarget(pin, k, anchor, fallback: state.points[i],
                                               rest: world.position + basis.rotate(rig.rest[i]))
                        low = pointwiseMin(low, target)
                        high = pointwiseMax(high, target)
                    }
                }
            }
            let extent = D3(repeating: pad)
            boxes.append(DeformablePairContact.Bounds(low: low - extent, high: high + extent))
        }
        var parent = Array(0..<paired.count)
        func find(_ x: Int) -> Int {
            var r = x
            while parent[r] != r { parent[r] = parent[parent[r]]; r = parent[r] }
            return r
        }
        for i in 0..<(paired.count - 1) {
            guard let bi = boxes[i] else { continue }
            for j in (i + 1)..<paired.count {
                guard let bj = boxes[j], bi.overlaps(bj, margin: 0) else { continue }
                let ri = find(i), rj = find(j)
                if ri != rj { if ri < rj { parent[rj] = ri } else { parent[ri] = rj } }
            }
        }
        var groups = [Int: [String]]()
        var groupOf = [String: Int]()
        for (i, id) in paired.enumerated() {
            let root = find(i)
            groups[root, default: []].append(id)
            groupOf[id] = root
        }
        var handled = Set<Int>()
        for id in ids {
            guard let root = groupOf[id] else {
                advanceDeformable(id, couple: coupleBodies, neighbors: nil)
                continue
            }
            guard handled.insert(root).inserted, let members = groups[root] else { continue }
            if members.count == 1 {
                advanceDeformable(id, couple: coupleBodies, neighbors: [])
            } else {
                advanceDeformableGroup(members, couple: coupleBodies)
            }
        }
    }

    /// Ticks in a row below the rest speed before a deformable sleeps.
    static let deformableCalmTicks = 30
    static let deformableRestSpeed = 0.02
    /// What is kept each tick of the speed of a deformable in which nothing
    /// moves faster than four times the rest speed.
    static let deformableSettling = 0.95

    private func advanceDeformable(_ id: String, couple: Bool, neighbors: [String]?) {
        bindDeformable(id)
        guard let world = presentedEntity(id), let settings = world.deformable,
              let rig = deformableRig(world, settings) else { return }
        var state = deformableState(id, rig, settings, at: world)
        var frame = deformableFrame(world, settings, rig, state)
        let digest = deformableDigest(frame, neighbors: neighbors)
        let sleeping = state.asleep == digest && deformables.states[id] != nil
        let dragVolumes = smokeVolumeCount > 0 ? activeSmokeDragVolumes() : []
        let dragWoke = !dragVolumes.isEmpty && Self.applySmokeDrag(to: &state, volumes: dragVolumes, sleeping: sleeping)
        // Asleep, and nothing around it has changed: nothing to do.
        if sleeping && !dragWoke { return }
        // Woken: it has to be still for the whole time again before it sleeps.
        if state.asleep != nil { state.calm = nil }
        let topology = deformableTopology(id, rig: rig, state: state)
        var solver = DeformableSolver(rig, settings, state: state, topology: topology)
        solver.step(&frame)
        finalizeDeformable(id, state: state, solver: solver, frame: frame, digest: digest, couple: couple)
    }

    private func advanceDeformableGroup(_ ids: [String], couple: Bool) {
        var entries = [(id: String, state: DeformableState, frame: DeformableFrame, digest: UInt64,
                        rig: DeformableRig, settings: Deformable)]()
        entries.reserveCapacity(ids.count)
        var anyAwake = false
        let dragVolumes = smokeVolumeCount > 0 ? activeSmokeDragVolumes() : []
        for id in ids {
            bindDeformable(id)
            guard let world = presentedEntity(id), let settings = world.deformable,
                  let rig = deformableRig(world, settings) else { continue }
            var state = deformableState(id, rig, settings, at: world)
            let frame = deformableFrame(world, settings, rig, state)
            let others = ids.filter { $0 != id }
            let digest = deformableDigest(frame, neighbors: others)
            let sleeping = state.asleep == digest && deformables.states[id] != nil
            let dragWoke = !dragVolumes.isEmpty && Self.applySmokeDrag(to: &state, volumes: dragVolumes, sleeping: sleeping)
            if !sleeping || dragWoke { anyAwake = true }
            if state.asleep != nil { state.calm = nil }
            entries.append((id, state, frame, digest, rig, settings))
        }
        guard anyAwake, entries.count >= 2 else {
            if entries.count == 1, let only = entries.first {
                advanceDeformable(only.id, couple: couple, neighbors: [])
            }
            return
        }
        var commonSteps = 1
        for entry in entries { commonSteps = max(commonSteps, entry.frame.substeps) }
        if let simulationQuality {
            let count = entries.reduce(0) { $0 + $1.state.points.count }
            commonSteps = simulationQuality.deformableSteps(commonSteps, particles: count)
        }
        var frames = entries.map(\.frame)
        var solvers = entries.map { entry in
            DeformableSolver(entry.rig, entry.settings, state: entry.state,
                             topology: deformableTopology(entry.id, rig: entry.rig, state: entry.state))
        }
        var contexts = [DeformableSolver.TickContext]()
        contexts.reserveCapacity(entries.count)
        for i in entries.indices { contexts.append(solvers[i].beginTick(&frames[i], steps: commonSteps)) }
        let h = Self.timeStep / Double(commonSteps)
        for step in 1...commonSteps {
            for i in entries.indices { solvers[i].predictAndSolve(&frames[i], step: step, context: contexts[i]) }
            DeformablePairContact.resolve(&solvers)
            for i in entries.indices { solvers[i].collideAndSeparate(&frames[i], h: h) }
            for i in entries.indices { solvers[i].finishSubstep(&frames[i], h: h, steps: commonSteps) }
        }
        for i in entries.indices { solvers[i].endTick(&frames[i], starts: contexts[i].starts) }
        for i in entries.indices {
            finalizeDeformable(entries[i].id, state: entries[i].state, solver: solvers[i],
                               frame: frames[i], digest: entries[i].digest, couple: couple)
        }
    }

    private func finalizeDeformable(_ id: String, state initial: DeformableState, solver: DeformableSolver,
                                    frame: DeformableFrame, digest: UInt64, couple: Bool) {
        var state = initial
        deformables.contactWork[id] = solver.contactWork
        let weight = frame.gravity.norm * Self.timeStep * 0.05
        var loud = solver.topologyChanged || solver.plasticChanged
        for mass in frame.masses where mass.kick != .zero || mass.twist != .zero || mass.sweepShift != .zero {
            if mass.kick.norm > weight || mass.twist.norm * mass.body.half.norm > weight { loud = true }
            guard couple, let entity = entities[mass.id] else { continue }
            let velocity = entity.velocity + mass.kick
            let angular = D3(entity.body?.angularVelocity ?? .zero) + mass.twist
            guard velocity.inWorld, angular.inWorld else { continue }
            if mass.sweepShift != .zero {
                let position = entity.position + mass.sweepShift
                if position.inWorld { carry(mass.id) { $0.position = position } }
            }
            setMotion(mass.id, velocity: velocity, angular: V3(angular))
        }
        state.points = solver.x
        state.velocities = solver.v
        solver.writeBack(into: &state)
        if solver.topologyChanged, let topo = solver.topology {
            deformables.topologies[id] = (topo.splits, topo)
            deformables.drawn[id] = nil
        } else if solver.topologyChanged {
            deformables.drawn[id] = nil
        }
        let limit = Self.deformableRestSpeed * Self.deformableRestSpeed
        let fastest = solver.v.reduce(0) { max($0, ($1 * $1).sum()) }, quiet = !loud && fastest <= limit
        // Nearly still all over: what is left is a creep that would take
        // many seconds to die on its own. Let it die.
        if !loud, !quiet, fastest < 16 * limit {
            for i in state.velocities.indices { state.velocities[i] *= Self.deformableSettling }
        }
        let calm = quiet ? min((state.calm ?? 0) + 1, Self.deformableCalmTicks) : 0
        state.calm = calm > 0 ? calm : nil
        state.asleep = nil
        if calm >= Self.deformableCalmTicks {
            // What is left is below anything that shows. Stop it, and sleep
            // until something around it moves.
            state.velocities = [D3](repeating: .zero, count: solver.x.count)
            state.asleep = digest
        }
        deformables.store(state, for: id)
    }

    private func pinTarget(_ pin: DeformablePin, _ k: Int, _ anchor: DeformableAnchor?,
                           fallback: D3, rest: D3) -> D3 {
        if pin.to == nil { return rest }
        guard let anchor, let offsets = pin.offsets, k < offsets.count else { return fallback }
        return anchor.world(offsets[k])
    }

    /// Everything one tick of one deformable reads from the world.
    func deformableFrame(_ world: Entity, _ settings: Deformable, _ rig: DeformableRig,
                         _ state: DeformableState) -> DeformableFrame {
        var frame = DeformableFrame()
        frame.gravity = D3(0, -physics.gravity * (settings.gravity ?? 1), 0)
        frame.airDensity = physics.airDensity
        frame.substeps = simulationQuality?.deformableSteps(settings.resolvedSubsteps, particles: state.points.count)
            ?? settings.resolvedSubsteps
        var low = state.points[0], high = low, fastest = 0.0
        for (p, v) in zip(state.points, state.velocities) {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
            fastest = max(fastest, (v * v).sum())
        }
        if (settings.windResponse ?? 1) > 0 {
            frame.wind = D3(localWeather(currentEnvironment.weather, at: (low + high) * 0.5)?.wind ?? .zero)
        }
        if forceFieldCount > 0 {
            frame.forceFields = activeForceFields(forRigid: false, forDeformable: true)
            frame.time = Double(max(0, tick - 1)) * Self.timeStep
        }
        var slots = [String: Int]()
        func mass(_ owner: String) -> Int? {
            if let slot = slots[owner] { return slot }
            guard let entity = worldEntity(owner) else { return nil }
            let body = rigidBody(entity)
            guard body.inverseMass > 0 else { return nil }
            slots[owner] = frame.masses.count
            // The rigid step adds gravity in slices, a slice before each move.
            // This is the steady velocity that would carry the body as far.
            let slices = Double((simulationQuality?.physics(physics) ?? physics).substeps)
            let fall = -physics.gravity * Double(body.material.gravity) * Self.timeStep * (slices + 1) / (2 * slices)
            frame.masses.append(DeformableMass(id: owner, body: body, linear: body.motion.linear,
                                               angular: body.motion.angular, ahead: D3(0, fall, 0)))
            return frame.masses.count - 1
        }
        let basis = Basis(world)
        var held = [(particle: Int, end: DeformableTether.End)](), seen = Set<Int>()
        for pin in settings.pins ?? [] {
            let anchor = pin.to.flatMap { deformableAnchor(of: $0, joint: pin.joint) }
            let slot = pin.attach == true ? pin.to.flatMap { dynamicOwner(of: $0) }.flatMap(mass) : nil
            for (k, vertex) in pin.vertices.enumerated() {
                guard let particle = rig.particle(ofVertex: vertex), seen.insert(particle).inserted else { continue }
                let target = pinTarget(pin, k, anchor, fallback: state.points[particle],
                                       rest: world.position + basis.rotate(rig.rest[particle]))
                low = pointwiseMin(low, target)
                high = pointwiseMax(high, target)
                if let slot {
                    held.append((particle, .attachment(frame.attachments.count)))
                    frame.attachments.append(DeformableAttachment(particle: particle, mass: slot,
                                                                  arm: target - frame.masses[slot].body.position))
                } else {
                    held.append((particle, .pin(frame.pins.count)))
                    frame.pins.append((particle, target))
                }
            }
        }
        if rig.kind == .rope && settings.resolvedStretch == 0 {
            let torn = state.tornLinks.map(Set.init) ?? []
            held.sort { $0.particle < $1.particle }
            for (a, b) in zip(held, held.dropFirst()) {
                if !torn.isEmpty && (a.particle..<b.particle).contains(where: torn.contains) { continue }
                frame.spans.append((a.particle, b.particle, Double(b.particle - a.particle) * rig.spacing))
                // Two fixed ends can still carry a dynamic pulley. An
                // unsupported pin-to-pin span has zero effective mass.
                for end in [a.end, b.end] {
                    if case .attachment(let k) = end { frame.attachments[k].carried = true }
                }
                frame.tethers.append(DeformableTether(a: a.end, b: b.end, length: Double(b.particle - a.particle) * rig.spacing))
            }
        }
        guard settings.collisions != false else { return frame }
        frame.ground = terrain
        let dt = Self.timeStep
        let reach = D3(repeating: settings.resolvedThickness + (fastest.squareRoot() + frame.gravity.norm * dt) * dt + 0.01)
        var near = [Entity]()
        collisionIndex.visit(self, low: low - reach, high: high + reach, sweep: dt) { entity in
            if entity.id != world.id && entity.body?.kind != .trigger { near.append(entity) }
        }
        near.sort { $0.id < $1.id }
        let exempt = deformableExemptions(world.id, settings, rig)
        for entity in near {
            let body = RigidBody(entity, prescribed: RigidMotion(), shape: colliderShape(of: entity))
            var motion = Physics.inheritedMotion(entity, in: entities)
            motion.linear += motion.angular.crossed(with: body.position - entity.position)
            let owner = entities[entity.id].flatMap { $0.collides ? Physics.dynamicOwner($0, in: entities) : nil }
            frame.colliders.append(DeformableCollider(id: entity.id, body: body, motion: motion,
                                                      friction: Double(entity.body?.friction ?? 0.6),
                                                      mass: owner.flatMap(mass), exempt: exempt[entity.id]))
        }
        return frame
    }

    func deformableDigest(_ frame: DeformableFrame, neighbors: [String]? = nil) -> UInt64 {
        var digest = DeformableDigest()
        digest.add(frame.gravity)
        digest.add(frame.wind)
        digest.add(frame.airDensity)
        if let neighbors {
            digest.add(UInt64(neighbors.count))
            for id in neighbors { digest.add(id) }
        }
        if !frame.forceFields.isEmpty {
            var timeVarying = false
            for entry in frame.forceFields {
                entry.mix(into: &digest)
                if entry.field.isTimeVarying { timeVarying = true }
            }
            if timeVarying { digest.add(frame.time) }
        }
        for pin in frame.pins { digest.add(pin.target) }
        for tie in frame.attachments { digest.add(tie.arm) }
        for mass in frame.masses {
            digest.add(mass.id)
            for v in [mass.body.position, mass.body.basis.x, mass.body.basis.y, mass.linear, mass.angular] { digest.add(v) }
        }
        for collider in frame.colliders {
            digest.add(collider.id)
            for v in [collider.end, collider.body.basis.x, collider.body.basis.y, collider.linear, collider.angular] {
                digest.add(v)
            }
        }
        return digest.value
    }
}
