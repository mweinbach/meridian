import Foundation

/// What a rig was compiled from. A change to any of it compiles another.
struct DeformableRigKey: Equatable {
    let mesh: String
    let scale: V3
    let kind: Deformable.Kind
    let density: Double
    let particleBudget: Int
    let rope: DeformableRope?
}

/// What the game keeps for its deformables. Only `states` is saved; the
/// rest is rebuilt from the scene when it is next needed.
struct DeformableRuntime {
    var states: [String: DeformableState] = [:]
    /// Entities with a deformable, in name order. Nil after the set changed.
    var ids: [String]?
    var rigs: [String: (key: DeformableRigKey, rig: DeformableRig)] = [:]
    /// Per deformable and collider, the particles that pass through it.
    var exempt: [String: [String: [Bool]]] = [:]
    /// Counts the changes of each state, so a drawn mesh knows its age.
    var stamps: [String: Int] = [:]
    var drawn: [String: (stamp: Int, anchor: D3, mesh: Mesh)] = [:]
    var tubes: [String: Mesh] = [:]
    /// Cached replayed cloth topologies, keyed by split count.
    var topologies: [String: (splits: [DeformableSplit], topology: DeformableTopology)] = [:]
    /// Transient counters, never part of a saved scene or the sleep digest.
    var contactWork = [String: DeformableContactWork]()

    init(states: [String: DeformableState] = [:]) { self.states = states }

    /// Drop everything compiled for an entity but keep its particles.
    mutating func forget(_ id: String) {
        contactWork[id] = nil
        rigs[id] = nil
        exempt[id] = nil
        drawn[id] = nil
        tubes[id] = nil
        topologies[id] = nil
        stamps[id, default: 0] += 1
    }

    /// Back to the rest shape.
    mutating func reset(_ id: String) {
        states[id] = nil
        ids = nil
        forget(id)
    }

    mutating func store(_ state: DeformableState, for id: String) {
        states[id] = state
        stamps[id, default: 0] += 1
    }
}

extension Game {
    var deformableIDs: [String] {
        if let ids = deformables.ids { return ids }
        let ids = entities.values.lazy.filter { $0.deformable != nil }.map(\.id).sorted()
        deformables.ids = ids
        return ids
    }

    static func deformableRig(_ settings: Deformable, mesh: String, scale: V3,
                              assets: Assets) throws(DeformableFault) -> DeformableRig {
        if let path = settings.rope, settings.kind == .rope {
            return DeformableRig(rope: settings, path: path, scale: scale)
        }
        guard assets.models[mesh] == nil, assets.dynamicGuideCount(mesh) == nil,
              let source = assets.meshes[mesh] else { throw .noMesh }
        return try DeformableRig(settings, mesh: source, scale: scale)
    }

    /// The compiled rest shape of a deformable at its world scale.
    func deformableRig(_ world: Entity, _ settings: Deformable) -> DeformableRig? {
        let key = DeformableRigKey(mesh: world.mesh, scale: world.scale, kind: settings.kind,
                                   density: settings.resolvedDensity, particleBudget: settings.resolvedParticleBudget, rope: settings.rope)
        if let cached = deformables.rigs[world.id], cached.key == key { return cached.rig }
        guard let rig = try? Self.deformableRig(settings, mesh: world.mesh, scale: world.scale, assets: assets)
        else { return nil }
        deformables.rigs[world.id] = (key, rig)
        deformables.exempt[world.id] = nil
        return rig
    }

    /// Why an entity's deformable cannot be accepted, or nil when it can.
    static func deformableFault(_ entity: Entity, in entities: [String: Entity], assets: Assets) -> DeformableFault? {
        guard let settings = entity.deformable else { return nil }
        guard settings.isValid else { return .settings }
        if entity.collides { return .conflict("a body or a solid collider") }
        if entity.cloth != nil || entity.garment != nil || entity.hair != nil { return .conflict("cloth, garment or hair settings") }
        if entity.isFluid || entity.fracture != nil || entity.fragment != nil { return .conflict("a liquid, a basin or a fracture") }
        guard let world = entity.resolved(in: entities, models: assets.models) else { return .settings }
        let rig: DeformableRig
        do { rig = try deformableRig(settings, mesh: entity.mesh, scale: world.scale, assets: assets) }
        catch { return error }
        var held = Set<Int>()
        for pin in settings.pins ?? [] {
            var own = Set<Int>()
            for vertex in pin.vertices {
                guard let particle = rig.particle(ofVertex: vertex) else { return .pinOutOfRange(vertex) }
                if held.contains(particle) { return .pinnedTwice(vertex) }
                own.insert(particle)
            }
            held.formUnion(own)
            guard let to = pin.to else { continue }
            guard to != entity.id else { return .ownTarget }
            guard let target = entities[to] else { return .missingTarget(to) }
            if let joint = pin.joint, assets.models[target.mesh]?.jointNames.contains(joint) != true {
                return .missingJoint(joint)
            }
            if pin.attach == true {
                guard target.collides, target.body?.kind != .trigger,
                      Physics.dynamicOwner(target, in: entities) != nil else { return .notDynamic(to) }
            }
        }
        return nil
    }

    func validateDeformable(_ entity: Entity) throws {
        if let settings = entity.deformable, let splits = deformables.states[entity.id]?.splits,
           let old = entities[entity.id], old.mesh == entity.mesh, old.deformable?.kind == .cloth,
           settings.kind == .cloth, settings.particleBudget != old.deformable?.particleBudget,
           let count = deformables.states[entity.id]?.points.count, !splits.isEmpty,
           count > settings.resolvedParticleBudget {
            throw SceneError.invalidEntity(entity.id, reason: "The torn cloth already has \(count) particles. Reset it before lowering its budget.")
        }
        if let fault = Self.deformableFault(entity, in: entities, assets: assets) {
            throw SceneError.invalidEntity(entity.id, reason: fault.reason)
        }
    }

    /// A loaded scene's deformables must compile, and its saved particles
    /// must be the particles of those rigs.
    static func validateDeformables(_ states: [String: DeformableState]?, in restored: [String: Entity],
                                    assets: Assets) throws {
        for entity in restored.values where entity.deformable != nil {
            if let fault = deformableFault(entity, in: restored, assets: assets) {
                throw SceneError.invalidEntity(entity.id, reason: fault.reason)
            }
        }
        for (id, state) in states ?? [:] {
            guard let entity = restored[id], let settings = entity.deformable,
                  let world = entity.resolved(in: restored, models: assets.models),
                  let rig = try? deformableRig(settings, mesh: entity.mesh, scale: world.scale, assets: assets),
                  state.valid(rig: rig) else {
                throw SceneError.invalidSnapshot(reason: "The saved particles of deformable \(id) do not match its mesh and settings")
            }
        }
    }

    /// Before geometry is replaced under its name: every deformable made from
    /// one of these meshes must still compile from the replacement, pins and all.
    func validateDeformables(using meshes: [String], assets replacement: Assets) throws {
        for id in deformableIDs {
            guard let entity = entities[id], meshes.contains(entity.mesh) else { continue }
            if let fault = Self.deformableFault(entity, in: entities, assets: replacement) {
                throw SceneError.invalidEntity(id, reason: "is made from \(entity.mesh), and the new geometry would break it: " + fault.reason)
            }
        }
    }

    /// After geometry was replaced under its name: deformables made from it start again from the new rest shape.
    func resetDeformables(using mesh: String) {
        for id in deformableIDs where entities[id]?.mesh == mesh { deformables.reset(id) }
    }

    /// True when a pin of an entity that stays holds on to one that goes.
    func deformablesReference(_ removed: Set<String>) -> Bool {
        deformableIDs.contains { id in
            !removed.contains(id) && entities[id]?.deformable?.pins?.contains {
                $0.to.map(removed.contains) == true
            } == true
        }
    }

    /// After an edit: a new mesh, kind, path or place starts again from the
    /// rest shape; a new material or new pins keep the particles where they are.
    func refreshDeformable(_ entity: Entity, replacing old: Entity?) {
        guard entity.deformable != nil || old?.deformable != nil else { return }
        guard let settings = entity.deformable else { return deformables.reset(entity.id) }
        if let old, let before = old.deformable, before.sameStructure(as: settings), old.mesh == entity.mesh,
           old.position == entity.position, old.scale == entity.scale, old.parent == entity.parent,
           old.yaw == entity.yaw, old.pitch == entity.pitch, old.roll == entity.roll,
           old.orientation == entity.orientation {
            deformables.forget(entity.id)
            deformables.states[entity.id]?.asleep = nil
            deformables.states[entity.id]?.calm = nil
        } else {
            deformables.reset(entity.id)
        }
        bindDeformable(entity.id)
    }

    /// The particles of a deformable at rest: its rig in the entity's frame.
    /// A rope longer than its path starts out hanging between its ends.
    func deformableRest(_ rig: DeformableRig, _ settings: Deformable, at world: Entity) -> [D3] {
        let basis = Basis(world)
        var points = rig.rest.map { world.position + basis.rotate($0) }
        if rig.kind == .rope, settings.rope?.length != nil { DeformableRig.hang(&points, length: rig.length) }
        return points
    }

    /// The saved particles, or the rest shape before the first tick.
    func deformableState(_ id: String, _ rig: DeformableRig, _ settings: Deformable, at world: Entity) -> DeformableState {
        if let state = deformables.states[id], state.points.count == state.expectedCount(rigCount: rig.count) { return state }
        return DeformableState(points: deformableRest(rig, settings, at: world),
                               velocities: [D3](repeating: .zero, count: rig.count))
    }

    /// Cached active topology for a torn cloth, or nil when intact.
    func deformableTopology(_ id: String, rig: DeformableRig, state: DeformableState) -> DeformableTopology? {
        guard let splits = state.splits, !splits.isEmpty else { return nil }
        if let cached = deformables.topologies[id], cached.splits == splits { return cached.topology }
        guard let built = DeformableTopology.replay(rig, splits: splits) else { return nil }
        deformables.topologies[id] = (splits, built)
        return built
    }

    /// World positions of a deformable's particles, in rig order: one per
    /// distinct mesh vertex, or one per rope joint from its start.
    public func deformableParticles(_ id: String) -> [D3]? {
        guard let world = presentedEntity(id), let settings = world.deformable,
              let rig = deformableRig(world, settings) else { return nil }
        return deformableState(id, rig, settings, at: world).points
    }
}
