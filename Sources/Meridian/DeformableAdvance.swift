import Foundation

extension Game {
    /// Step every deformable one tick, in name order. This runs after the
    /// rigid step, so pins and colliders are where the tick ends, and what
    /// the particles gave the bodies is in their velocities for the next.
    func advanceDeformables(coupleBodies: Bool) {
        for id in deformableIDs { advanceDeformable(id, couple: coupleBodies) }
    }

    /// Ticks in a row below the rest speed before a deformable sleeps.
    static let deformableCalmTicks = 30
    static let deformableRestSpeed = 0.02
    /// What is kept each tick of the speed of a deformable in which nothing
    /// moves faster than four times the rest speed.
    static let deformableSettling = 0.95

    private func advanceDeformable(_ id: String, couple: Bool) {
        bindDeformable(id)
        guard let world = presentedEntity(id), let settings = world.deformable,
              let rig = deformableRig(world, settings) else { return }
        var state = deformableState(id, rig, settings, at: world)
        var frame = deformableFrame(world, settings, rig, state)
        let digest = deformableDigest(frame)
        // Asleep, and nothing around it has changed: nothing to do.
        if state.asleep == digest && deformables.states[id] != nil { return }
        // Woken: it has to be still for the whole time again before it sleeps.
        if state.asleep != nil { state.calm = nil }
        var solver = DeformableSolver(rig, settings, state: state)
        solver.step(&frame)
        let weight = frame.gravity.norm * Self.timeStep * 0.05
        var loud = false
        for mass in frame.masses where mass.kick != .zero || mass.twist != .zero {
            if mass.kick.norm > weight || mass.twist.norm * mass.body.half.norm > weight { loud = true }
            guard couple, let entity = entities[mass.id] else { continue }
            let velocity = entity.velocity + mass.kick
            let angular = D3(entity.body?.angularVelocity ?? .zero) + mass.twist
            guard velocity.inWorld, angular.inWorld else { continue }
            setMotion(mass.id, velocity: velocity, angular: V3(angular))
        }
        state.points = solver.x
        state.velocities = solver.v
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
            state.velocities = [D3](repeating: .zero, count: rig.count)
            state.asleep = digest
        }
        deformables.store(state, for: id)
    }

    /// Everything one tick of one deformable reads from the world.
    func deformableFrame(_ world: Entity, _ settings: Deformable, _ rig: DeformableRig,
                         _ state: DeformableState) -> DeformableFrame {
        var frame = DeformableFrame()
        frame.gravity = D3(0, -physics.gravity * (settings.gravity ?? 1), 0)
        frame.airDensity = physics.airDensity
        frame.substeps = settings.resolvedSubsteps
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
                var target = state.points[particle]
                if pin.to == nil { target = world.position + basis.rotate(rig.rest[particle]) }
                else if let anchor, let offsets = pin.offsets, k < offsets.count { target = anchor.world(offsets[k]) }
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
            held.sort { $0.particle < $1.particle }
            for (a, b) in zip(held, held.dropFirst()) {
                frame.spans.append((a.particle, b.particle, Double(b.particle - a.particle) * rig.spacing))
                if case .pin = a.end, case .pin = b.end { continue }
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
        collisionIndex.visit(self, low: low - reach, high: high + reach) { entity in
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

    func deformableDigest(_ frame: DeformableFrame) -> UInt64 {
        var digest = DeformableDigest()
        digest.add(frame.gravity)
        digest.add(frame.wind)
        digest.add(frame.airDensity)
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
