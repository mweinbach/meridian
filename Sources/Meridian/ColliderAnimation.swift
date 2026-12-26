import Foundation

/// Measure the sweep at the collider's center of mass, which may be offset
/// from its local pivot. Angular velocity is right-handed and world-space.
struct ColliderSweepPose {
    let position: D3
    let rotation: Quaternion

    init(_ world: Entity, offset: D3) {
        position = world.position + world.rotation.rotate(offset)
        rotation = world.rotation
    }

    func motion(to next: Self, duration: Double) -> RigidMotion {
        let travel = (next.position - position) / duration
        let turn = (next.rotation * rotation.conjugate).rotationVector / duration
        return RigidMotion(linear: travel.inWorld ? travel : .zero, angular: turn)
    }
}

extension RigidBody {
    /// Restore an exact slice boundary on both the initial seating and
    /// sleep retries. The sweep poses are in the entity's axes.
    mutating func follow(_ path: [ColliderSweepPose], step: Int, dt: Double) {
        let start = path[step]
        position = start.position
        orient(shape?.tilt.map { start.rotation * $0 } ?? start.rotation)
        motion = start.motion(to: path[step + 1], duration: dt)
    }
}

/// Only the curves participate in the plan. The clock, pose and release
/// velocities live in ordinary scene state, including across a save or fork.
struct ColliderAnimation {
    struct Binding {
        let id: String
        let toggle: PropertyTrack
        let transforms: [PropertyTrack]
        let loop: SceneLoop?

        func time(_ game: Game) -> Double {
            loop?.time(at: Double(game.tick)) ?? Double(game.playback?.tick ?? 0)
        }

        func pose(_ entity: Entity, at time: Double) -> Entity {
            var result = entity
            for track in transforms {
                guard let value = track.sample(at: time) else { continue }
                AnimationRegistry.set(value, track.path, on: &result)
            }
            return result
        }
    }

    let bindings: [Binding]

    init(_ game: Game) {
        var plan = [Binding]()
        func append(_ tracks: [PropertyTrack], loop: SceneLoop?) {
            guard tracks.contains(where: { $0.path == AnimationRegistry.kinematic.path }) else { return }
            let transforms = Dictionary(grouping: tracks.filter { $0.movesEntity != nil }, by: \.target)
            for toggle in tracks where toggle.path == AnimationRegistry.kinematic.path {
                guard let id = toggle.target.entityID else { continue }
                plan.append(Binding(id: id, toggle: toggle, transforms: transforms[toggle.target] ?? [], loop: loop))
            }
        }
        for loop in game.orderedLoops { append(loop.tracks, loop: loop) }
        if let list = game.activeCutscene?.tracks { append(list, loop: nil) }
        bindings = plan
    }

    struct Step {
        var layers: [(binding: Binding, time: Double)] = []
        var poses: [String: Entity] = [:]
        var captures = Set<String>()
        var starts: [String: Entity] = [:]
        var moving: [String: Entity] = [:]

        /// Evaluate local curves at the solver's own slice boundaries. When
        /// a rotating carrier swings a child, the centre travels on an arc.
        func sample(in entities: [String: Entity], fraction: Double) -> [String: Entity] {
            var locals = [String: Entity]()
            for (key, old) in moving {
                guard var next = entities[key] else { continue }
                next.position = old.position + (next.position - old.position) * fraction
                next.rotation = old.rotation.slerp(to: next.rotation, fraction)
                locals[key] = next
            }
            for (layer, start) in layers {
                guard let base = locals[layer.id] ?? entities[layer.id] else { continue }
                locals[layer.id] = layer.pose(base, at: start + fraction)
            }
            return locals
        }
    }
}

extension Game {
    private var colliderBindings: [ColliderAnimation.Binding] {
        if let colliderAnimation { return colliderAnimation.bindings }
        let plan = ColliderAnimation(self)
        colliderAnimation = plan
        return plan.bindings
    }

    /// Whether this local rigid transform currently belongs to animation.
    public func isKeyframed(_ id: String) -> Bool {
        colliderBindings.contains { $0.id == id && $0.toggle.sample(at: $0.time(self)) == [1] }
    }

    /// A cut, seek or recapture places the new target without sweeping the
    /// intervening gap or converting the jump into a launch velocity.
    func placeKeyedColliders(affecting tracks: [PropertyTrack]) {
        let changed = Set(tracks.compactMap { $0.path == AnimationRegistry.kinematic.path ? $0.target.entityID : nil })
        guard !changed.isEmpty else { return }
        placeKeyedColliders(changed, ahead: 0)
    }

    private func placeKeyedColliders(_ changed: Set<String>, ahead: Int) {
        var poses = [String: Entity]()
        for layer in colliderBindings where changed.contains(layer.id) {
            let time = layer.loop?.time(at: Double(tick + ahead)) ?? (layer.time(self) + Double(ahead))
            guard layer.toggle.sample(at: time) == [1], let base = poses[layer.id] ?? entities[layer.id] else { continue }
            poses[layer.id] = layer.pose(base, at: time)
        }
        capture(poses)
    }

    private func capture(_ poses: [String: Entity]) {
        guard !poses.isEmpty else { return }
        // A cut can also take a passive fixture out from under a sleeping
        // stack. Forget those supports and their old contact loads together.
        wakePhysics()
        for id in colliders {
            if entities[id]?.ancestor(in: entities, where: { poses[$0] != nil }) != nil {
                physicsWorld.forget(id)
            }
        }
        for id in poses.keys.sorted() {
            let pose = poses[id]!
            if slides[id] != nil { stopSlide(id) }
            carry(id) { entity in
                entity.installRigidPose(pose)
                if entity.body?.kind == .dynamic {
                    entity.velocity = .zero
                    entity.body?.angularVelocity = nil
                }
            }
        }
    }

    /// The toggle at t owns [t,t+1]. Always sweep through the release key
    /// itself. A 0→1 transition takes place *after* the final free step.
    func beginColliderAnimation() -> ColliderAnimation.Step? {
        if !physicsWorld.keyedSweeps.isEmpty { physicsWorld.keyedSweeps.removeAll(keepingCapacity: true) }
        guard !colliderBindings.isEmpty else { return nil }
        var step = ColliderAnimation.Step()
        for layer in colliderBindings {
            let start = layer.time(self)
            let end = layer.loop?.time(at: Double(tick + 1)) ?? (start + 1)
            let id = layer.id
            guard let authored = entities[id] else { continue }
            if layer.toggle.sample(at: start) == [1] {
                step.layers.append((layer, start))
                step.poses[id] = layer.pose(step.poses[id] ?? authored, at: start + 1)
                // An open loop is a cut. Finish the outgoing sweep before
                // placing its first key, never push a body across the seam.
                if end < start && layer.toggle.sample(at: end) == [1] {
                    let reset = layer.pose(authored, at: end)
                    if reset.position != step.poses[id]?.position || reset.rotation != step.poses[id]?.rotation {
                        step.captures.insert(id)
                    }
                }
            } else if layer.toggle.sample(at: end) == [1] {
                step.captures.insert(id)
            }
        }
        guard !step.poses.isEmpty else { return step.captures.isEmpty ? nil : step }
        for id in colliders {
            guard let local = entities[id], local.ancestor(in: entities, where: { step.poses[$0] != nil }) != nil else { continue }
            var node: Entity? = local
            while let current = node {
                if current.moves && step.poses[current.id] == nil { step.moving[current.id] = current }
                node = current.parent.flatMap { entities[$0] }
            }
            step.starts[id] = local.resolved(in: entities)
        }
        return step
    }

    /// The normal integrator has moved unkeyed ancestors and children. Install
    /// all local targets before measuring any fixture's world-space sweep.
    func driveColliders(_ step: ColliderAnimation.Step) {
        for id in step.poses.keys.sorted() {
            let pose = step.poses[id]!
            carry(id) { $0.installRigidPose(pose) }
        }
        guard !step.starts.isEmpty else { return }
        let count = (simulationQuality?.physics(physics) ?? physics).substeps
        let dt = Self.timeStep / Double(count)
        let samples = (1..<count).map { step.sample(in: entities, fraction: Double($0) / Double(count)) }
        for id in step.starts.keys.sorted() {
            guard let start = step.starts[id], let end = entities[id]?.resolved(in: entities) else { continue }
            let offset = colliderShape(of: end)?.center ?? .zero
            var path = [ColliderSweepPose(start, offset: offset)]
            for locals in samples {
                let world = entities[id]?.resolved(in: entities, localPoses: locals)
                path.append(ColliderSweepPose(world ?? end, offset: offset))
            }
            path.append(ColliderSweepPose(end, offset: offset))
            physicsWorld.keyedSweeps[id] = path
            let motion = path[count - 1].motion(to: path[count], duration: dt)
            mechanisms.prescribed[id] = motion
            if end.body?.kind == .dynamic {
                // On release the solver reads this exact incoming motion.
                setMotion(id, velocity: motion.linear, angular: motion.angular == .zero ? nil : V3(motion.angular))
            } else if path.dropFirst().contains(where: { $0.position != path[0].position || $0.rotation != path[0].rotation }) {
                wakeIsland(of: id)
            }
        }
    }

    func captureColliders(_ step: ColliderAnimation.Step) {
        if !step.captures.isEmpty { placeKeyedColliders(step.captures, ahead: 1) }
    }
}

private extension Entity {
    /// Keep authored Euler angles (including full turns) intact. Only an
    /// already quaternion-based target needs the quaternion representation.
    mutating func installRigidPose(_ pose: Entity) {
        position = pose.position
        yaw = pose.yaw
        pitch = pose.pitch
        roll = pose.roll
        orientation = pose.orientation
    }
}
