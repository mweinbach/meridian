import Foundation

extension PhysicsWorld {
    /// Bring every body up to date with the scene at the start of a tick.
    /// Returns whether no collider moves of its own accord, the precondition
    /// for the caller to stop stepping a world that has come to rest.
    mutating func seat(_ entities: [String: Entity], ids: [String], joints definitions: [String: DistanceJoint],
                       mechanisms: Mechanisms = Mechanisms(), rest: inout PhysicsRest, wet: Bool,
                       shapes: ColliderSource? = nil) -> Bool {
        var quiet = true
        bodies.removeSubrange(1...)
        bodies.reserveCapacity(ids.count + 1)
        owners.removeAll(keepingCapacity: true)
        spans.removeAll(keepingCapacity: true)
        for id in ids {
            guard let entity = entities[id]?.resolved(in: entities) else { spans.append(0); continue }
            if entity.moves { quiet = false }
            var parent = entity.parent
            while quiet, let key = parent, let ancestor = entities[key] {
                if ancestor.moves { quiet = false }
                parent = ancestor.parent
            }
            let start = bodies.count
            if entity.fracture != nil {
                for piece in fractureColliders(entity) { bodies.append(RigidBody(piece)) }
            } else {
                let motion: RigidMotion?
                let target = mechanisms.prescribed.isEmpty ? nil : mechanisms.prescribed[id]
                if let target {
                    // A keyed fixture has its own world-space endpoints, even
                    // when a dynamic root is temporarily under key control.
                    motion = target
                    quiet = false
                } else if entity.parent == nil {
                    motion = nil
                } else if let root = Physics.dynamicOwner(entity, in: entities) {
                    // This pose is already at the START of the dynamic
                    // step. Rewinding by its owner's velocity would lag
                    // one tick behind and miss a fast advancing fixture.
                    owners.append((start, root))
                    motion = RigidMotion()
                } else { motion = Physics.inheritedMotion(entity, in: entities) }
                let shape = entity.body?.shape?.needsMesh == true ? shapes?.shape(for: entity) : nil
                var body = RigidBody(entity, prescribed: motion, shape: shape, driven: target != nil)
                if target != nil, let path = keyedSweeps[id] {
                    body.follow(path, step: 0, dt: Game.timeStep / Double(settings.substeps))
                }
                if wet, body.material.displacesWater {
                    quiet = false
                    if rest.sleeping(id) { rest.wake(id) }
                }
                body.sleeping = rest.sleeping(id)
                bodies.append(body)
            }
            spans.append(Int32(bodies.count - start))
        }
        // Handles follow the colliders that exist, not the order of events,
        // so they survive anything but a change to that set. When it does
        // change, the loads are carried across by name, exactly as a save
        // and a load would carry them.
        let renumber = !layout.matches(ids, spans)
        if renumber || pending != nil || !forgotten.isEmpty {
            var cache = pending ?? saved()
            cache.forget(forgotten, joints: definitions, mechanisms: mechanisms)
            pending = nil
            forgotten.removeAll()
            if renumber { layout = PhysicsLayout(ids: ids, spans: spans) }
            adopt(cache)
        }
        bind()
        connect(definitions, beside: mechanisms)
        connect(mechanisms)
        rouse()
        return quiet
    }

    /// Leave the joints of sleeping bodies out of the tick, and note the
    /// velocities the others start from. A sleeping body that a joint ties
    /// to an awake body, or to a collider being moved, must wake instead:
    /// name it, and the caller wakes its island and seats the scene again.
    private mutating func rouse() {
        linkStill.removeAll(keepingCapacity: true)
        started.removeAll(keepingCapacity: true)
        guard !links.isEmpty || !mechanism.isEmpty || changes.downslope else { return }
        for body in bodies { started.append(body.motion) }
        guard !links.isEmpty || !mechanism.isEmpty else { return }
        for link in links {
            let a = bodies[link.i], b = bodies[link.j]
            let freeA = link.i != 0 && a.inverseMass > 0, freeB = link.j != 0 && b.inverseMass > 0
            let awake = (freeA && !a.sleeping) || (freeB && !b.sleeping)
            linkStill.append(!awake)
            let moved = awake || (!freeA && link.i != 0 && a.moving) || (!freeB && link.j != 0 && b.moving)
            guard moved, wake == nil else { continue }
            if freeA && a.sleeping { wake = a.id } else if freeB && b.sleeping { wake = b.id }
        }
        if wake == nil, let slot = mechanism.rest(bodies) { wake = bodies[slot].id }
    }

    private mutating func bind() {
        fixtures.removeAll(keepingCapacity: true)
        for (index, id) in owners {
            guard let owner = layout.first[id], bodies[owner].inverseMass > 0 else { continue }
            let parent = bodies[owner], child = bodies[index]
            let offset = parent.basis.inverse(child.position - parent.position)
            let rotation = parent.orientation.conjugate * child.orientation
            fixtures.append(Fixture(index: index, owner: owner, offset: offset, rotation: rotation))
            bodies[index].owner = owner
            bodies[index].orbitRadius = offset.norm
            bodies[index].sleeping = parent.sleeping
        }
    }

    func anchor(_ offset: D3, on index: Int) -> D3 {
        guard let owner = bodies[index].owner else { return bodies[index].local(offset) }
        let shape = bodies[index], root = bodies[owner]
        return root.basis.inverse((shape.position - root.position) + shape.basis.rotate(offset))
    }

    /// Contacts between the two named endpoint shapes are filtered, not all
    /// shapes of their bodies. A pendulum attached to a frame can still
    /// strike its side walls.
    func filter(_ joint: DistanceJoint) -> UInt64? {
        guard !joint.collideConnected, let b = joint.b, let i = layout.first[joint.a], let j = layout.first[b]
        else { return nil }
        return pairKey(i, j)
    }

    private mutating func connect(_ definitions: [String: DistanceJoint], beside mechanisms: Mechanisms) {
        links.removeAll(keepingCapacity: true)
        suppressed.removeAll(keepingCapacity: true)
        if jointOrder.count != definitions.count || !jointOrder.allSatisfy({ definitions[$0] != nil }) {
            jointOrder = definitions.keys.sorted()
            jointLoads = jointLoads.filter { definitions[$0.key] != nil || mechanisms.names($0.key) }
        }
        for name in jointOrder {
            var joint = definitions[name]!
            guard let i = layout.first[joint.a], let j = joint.b.map({ layout.first[$0] }) ?? 0 else { continue }
            joint.anchorA = anchor(joint.anchorA, on: i)
            joint.anchorB = anchor(joint.anchorB, on: j)
            links.append(JointLink(name: name, joint: joint, i: slot(i), j: slot(j), row: links.count))
            if let key = filter(joint) { suppressed.insert(key) }
        }
        linkLoads.removeAll(keepingCapacity: true)
        for link in links { linkLoads.append(jointLoads[link.name]?.first) }
    }

    /// A sleeping island is not solved, so nothing would store its loads
    /// again. Keep those it had when the tick began. Whatever wakes it then
    /// finds it already carrying its own weight.
    mutating func keepSleeping(from previous: ManifoldCache) {
        guard !previous.isEmpty, bodies.contains(where: \.sleeping) else { return }
        func settled(_ k: Int) -> Bool {
            k == 0 || bodies[k].sleeping || (bodies[slot(k)].inverseMass == 0 && !bodies[k].moving)
        }
        for (key, loads) in previous.manifolds {
            let i = Int(key >> 32), j = Int(key & 0xffff_ffff)
            guard i < bodies.count, j < bodies.count, bodies[i].sleeping || bodies[j].sleeping, settled(i), settled(j),
                  manifolds.loads(key).isEmpty else { continue }
            for load in loads { manifolds.append(load, to: key) }
            manifolds.close()
        }
    }

    /// An edit moved, resized, re-massed or removed this collider. What was
    /// measured against it no longer describes it. Edits cannot know the
    /// handles, so the name waits until the next tick or the next save.
    var remembers: Bool { !manifolds.isEmpty || !jointLoads.isEmpty || pending != nil }

    mutating func forget(_ id: String) {
        if remembers { forgotten.insert(id) }
    }

    mutating func forget(joint name: String) {
        jointLoads[name] = nil
        pending?.joints?[name] = nil
    }

    mutating func forgetAll() {
        manifolds.removeAll()
        jointLoads.removeAll()
        pending = nil
        forgotten.removeAll()
    }

    /// The loads by name, in handle order, without those an edit has since
    /// invalidated. Nil when there is nothing to resume from.
    func saved(for definitions: [String: DistanceJoint], mechanisms: Mechanisms = Mechanisms()) -> PhysicsCache? {
        var cache = pending ?? saved()
        cache.forget(forgotten, joints: definitions, mechanisms: mechanisms)
        return cache.isEmpty ? nil : cache
    }

    private func saved() -> PhysicsCache {
        var result = PhysicsCache()
        let all = manifolds.manifolds
        if !all.isEmpty {
            result.manifolds = all.map { key, loads in
                let a = layout.name(Int(key >> 32)), b = layout.name(Int(key & 0xffff_ffff))
                return PhysicsCache.Manifold(a: a.id, b: b.id, partA: a.part, partB: b.part, points: loads.map {
                    PhysicsCache.Point(feature: $0.feature, normal: $0.normal,
                                       friction: $0.friction == .zero ? nil : $0.friction,
                                       rolling: $0.rolling == .zero ? nil : $0.rolling)
                })
            }
        }
        if !jointLoads.isEmpty { result.joints = jointLoads }
        return result
    }

    private mutating func adopt(_ cache: PhysicsCache) {
        manifolds.removeAll()
        for m in cache.manifolds ?? [] {
            // A shape that no longer exists has nothing to resume. Handles
            // ascend in scene order, so a surviving pair keeps its sense.
            guard let i = layout.slot(m.a, part: m.partA), let j = layout.slot(m.b, part: m.partB),
                  i > 0, j == 0 || i < j else { continue }
            let key = ManifoldCache.key(i, j)
            for p in m.points {
                manifolds.append(ContactLoad(feature: p.feature, normal: p.normal, friction: p.friction ?? .zero,
                                             rolling: p.rolling ?? .zero), to: key)
            }
            manifolds.close()
        }
        jointLoads = cache.joints ?? [:]
    }
}

extension Entity {
    /// Whether an edit changed anything a contact load was measured against:
    /// where the collider is, its extent, or how it responds. A new velocity
    /// is not such a change. The same points still carry the same weight.
    func reshapes(_ old: Entity) -> Bool {
        var body = old.body
        body?.angularVelocity = self.body?.angularVelocity
        return position != old.position || scale != old.scale || rotation != old.rotation || parent != old.parent
            || solid != old.solid || body != self.body || wallThickness != old.wallThickness
            || fracture != old.fracture || physicalMaterial != old.physicalMaterial
            || (mesh != old.mesh && self.body?.shape?.needsMesh == true)
    }
}

extension Game {
    /// Every edit of an existing entity passes through here, whether it came
    /// from an agent, Studio, a mission or a fracture. Children ride on the
    /// edited transform, so their loads go with it. Unrelated bodies keep
    /// theirs, and so does a body that was only given a new velocity.
    func forgetLoads(of entity: Entity, replacing old: Entity) {
        guard physicsWorld.remembers, entity.reshapes(old) else { return }
        for id in subtree(entity.id) { physicsWorld.forget(id) }
    }
}
