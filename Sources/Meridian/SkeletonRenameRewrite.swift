import Foundation

/// Atomic rewriting of joint-name references when renaming a skeleton joint.
/// Kept separate from `PoseStack.swift` so pose-stack type definitions stay untouched.
extension PoseStack {
    /// Return a copy with every reference to `old` (belonging to the renamed
    /// skeleton) rewritten to `new`, plus whether anything changed.
    ///
    /// - `ownerUsesSkeleton`: true when the entity owning this stack draws a
    ///   model bound to the renamed skeleton.
    /// - `boundEntities`: entity IDs whose model is bound to the renamed skeleton.
    ///   Constraints whose `target.entity` / `pole.entity` is in this set have
    ///   their `joint` rewritten even when the stack owner draws another model.
    /// - Throws `ModelingError` without mutating if rewriting would collide with
    ///   an existing reference to `new` in the same mask, track list or limit list.
    func rewritingJoint(_ old: String, to new: String, ownerUsesSkeleton: Bool,
                        boundEntities: Set<String>, context: String) throws -> (stack: PoseStack, changed: Bool) {
        var copy = self
        var changed = false

        func rewriteList(_ list: [String], label: String) throws -> [String] {
            var out = list
            var didChange = false
            for i in out.indices where out[i] == old {
                if out.contains(new) {
                    throw ModelingError("\(context): \(label) already names '\(new)'")
                }
                out[i] = new
                didChange = true
            }
            if didChange { changed = true }
            return out
        }

        if ownerUsesSkeleton, var controls = copy.controlRig {
            for i in controls.groups.indices {
                controls.groups[i].joints = try rewriteList(controls.groups[i].joints, label: "control rig")
            }
            copy.controlRig = controls
        }
        if ownerUsesSkeleton, var layers = copy.layers {
            for i in layers.indices {
                guard var mask = layers[i].mask else { continue }
                if let include = mask.include {
                    mask.include = try rewriteList(include, label: "layer \(i) mask include")
                }
                if let exclude = mask.exclude {
                    mask.exclude = try rewriteList(exclude, label: "layer \(i) mask exclude")
                }
                if var weights = mask.weights, let weight = weights[old] {
                    if weights[new] != nil {
                        throw ModelingError("\(context): layer \(i) mask weights already contain '\(new)'")
                    }
                    weights.removeValue(forKey: old)
                    weights[new] = weight
                    mask.weights = weights
                    changed = true
                }
                layers[i].mask = mask
            }
            copy.layers = layers
        }

        if ownerUsesSkeleton, var tracks = copy.joints {
            var seen = Set<String>()
            for i in tracks.indices {
                if tracks[i].joint == old {
                    tracks[i].joint = new
                    changed = true
                }
                if !seen.insert(tracks[i].joint).inserted {
                    throw ModelingError("\(context): joint track for '\(tracks[i].joint)' already exists")
                }
            }
            copy.joints = tracks
        }

        if var constraints = copy.constraints {
            for i in constraints.indices {
                if ownerUsesSkeleton {
                    if constraints[i].joint == old {
                        constraints[i].joint = new
                        changed = true
                    }
                    if constraints[i].root == old {
                        constraints[i].root = new
                        changed = true
                    }
                    if var limits = constraints[i].limits {
                        var seen = Set<String>()
                        for k in limits.indices {
                            if limits[k].joint == old {
                                limits[k].joint = new
                                changed = true
                            }
                            if !seen.insert(limits[k].joint).inserted {
                                throw ModelingError("\(context): constraint \(i) already has a limit for '\(limits[k].joint)'")
                            }
                        }
                        constraints[i].limits = limits
                    }
                }
                func rewriteTarget(_ target: inout PoseTarget?) {
                    guard var t = target, t.joint == old else { return }
                    let selfTarget = t.entity == nil && ownerUsesSkeleton
                    let otherTarget = t.entity.map(boundEntities.contains) == true
                    guard selfTarget || otherTarget else { return }
                    t.joint = new
                    target = t
                    changed = true
                }
                rewriteTarget(&constraints[i].target)
                rewriteTarget(&constraints[i].pole)
            }
            copy.constraints = constraints
        }

        return (copy, changed)
    }

    /// True if this stack references `joint` on the renamed skeleton.
    func referencesJoint(_ joint: String, ownerUsesSkeleton: Bool, boundEntities: Set<String>) -> Bool {
        if ownerUsesSkeleton {
            if controlRig?.groups.contains(where: { $0.joints.contains(joint) }) == true { return true }
            for layer in layers ?? [] {
                if layer.mask?.names.contains(joint) == true { return true }
            }
            if (joints ?? []).contains(where: { $0.joint == joint }) { return true }
        }
        for c in constraints ?? [] {
            if ownerUsesSkeleton {
                if c.joint == joint || c.root == joint { return true }
                if (c.limits ?? []).contains(where: { $0.joint == joint }) { return true }
            }
            for t in c.targets where t.joint == joint {
                if (t.entity == nil && ownerUsesSkeleton) || t.entity.map(boundEntities.contains) == true {
                    return true
                }
            }
        }
        return false
    }
}

extension Game {
    /// Implementation of `renameJoint(_:to:in:rewriteReferences:)`.
    /// When `rewriteReferences` is true, every pose stack (entity and cutscene),
    /// cross-entity `PoseTarget`, cutscene reach track, entity `joint` attachment,
    /// ragdoll bone, binding weight group and pose clip (including `rootMotion`)
    /// referencing the joint is rewritten atomically. When false, any entity,
    /// sequence, attachment or ragdoll referencing the joint aborts the rename
    /// and names the referencing entity or sequence.
    func rewriteRenameJoint(_ joint: String, to new: String, in key: String, rewriteReferences: Bool) throws {
        guard var skeleton = assets.rigging.skeletons[key] else { throw ModelingError("No skeleton named \(key)") }
        if joint == new {
            _ = try skeleton.joint(joint)
            return
        }
        try skeleton.rename(joint, to: new)

        let users = assets.rigging.bindings.keys.filter { assets.rigging.bindings[$0]!.skeleton == key }.sorted()
        let userSet = Set(users)
        let boundEntities = Set(entities.values.filter { userSet.contains($0.mesh) }.map(\.id))

        if !rewriteReferences {
            for id in entities.keys.sorted() {
                let entity = entities[id]!
                if boundEntities.contains(id), entity.faceMap?.contains(where: { $0.joint == joint }) == true {
                    throw ModelingError("Joint '\(joint)' is used by \(id)'s face map; pass rewriteReferences to update it")
                }
                if let parent = entity.parent, boundEntities.contains(parent), entity.joint == joint {
                    throw ModelingError("Joint '\(joint)' is referenced by entity \(id) (attached to \(parent)); pass rewriteReferences to update it")
                }
                if let stack = entity.poseStack,
                   stack.referencesJoint(joint, ownerUsesSkeleton: boundEntities.contains(id), boundEntities: boundEntities) {
                    throw ModelingError("Joint '\(joint)' is referenced by entity \(id)'s pose stack; pass rewriteReferences to update it")
                }
            }
            for name in cutscenes.keys.sorted() {
                let shot = cutscenes[name]!
                for id in (shot.poses ?? [:]).keys.sorted() {
                    if let stack = shot.poses?[id],
                       stack.referencesJoint(joint, ownerUsesSkeleton: boundEntities.contains(id), boundEntities: boundEntities) {
                        throw ModelingError("Joint '\(joint)' is referenced by sequence \(name) pose stack on entity \(id); pass rewriteReferences to update it")
                    }
                }
                for id in (shot.reaches ?? [:]).keys.sorted() where boundEntities.contains(id) {
                    if (shot.reaches?[id] ?? []).contains(where: { $0.root == joint || $0.joint == joint || $0.end == joint }) {
                        throw ModelingError("Joint '\(joint)' is referenced by sequence \(name) reach track on entity \(id); pass rewriteReferences to update it")
                    }
                }
            }
            for actor in ragdolls.keys.sorted() where boundEntities.contains(actor) {
                if ragdolls[actor]!.bones.contains(where: { $0.joint == joint }) {
                    throw ModelingError("Joint '\(joint)' is referenced by ragdoll on entity \(actor); pass rewriteReferences to update it")
                }
            }
            for driver in (drivers ?? []).sorted(by: { $0.name < $1.name }) {
                if Self.driver(driver, referencesJoint: joint, boundEntities: boundEntities) {
                    throw ModelingError("Joint '\(joint)' is referenced by driver '\(driver.name)'; pass rewriteReferences to update it")
                }
            }
            try setSkeleton(skeleton, named: key) { updated, users in
                try Self.rewriteRigAssets(&updated, bindings: users, from: joint, to: new)
            }
            return
        }

        // Prepare updated assets (skeleton, binding weights, pose clips, rebuilt models).
        var updated = assets
        updated.rigging.skeletons[key] = skeleton
        let renamedClips = try Self.rewriteRigAssets(&updated, bindings: users, from: joint, to: new)
        for name in users {
            try updated.bind(updated.rigging.bindings[name]!, as: name)
        }
        for name in renamedClips.keys.sorted() {
            try renamedClips[name]!.validate(name: name, model: updated.models[renamedClips[name]!.model])
            updated.poseClips[name] = renamedClips[name]
        }

        // Prepare rewritten entities, cutscenes and ragdolls without mutating `self`.
        var proposedEntities = entities
        var changedJointEntities: [(old: Entity, new: Entity)] = []
        var changedStackEntities: [(old: Entity, new: Entity)] = []
        var changedEntityIDs = Set<String>()

        for id in entities.keys.sorted() {
            let original = entities[id]!
            var copy = original
            var jointChanged = false
            var stackChanged = false
            if boundEntities.contains(id), var map = copy.faceMap {
                for i in map.indices where map[i].joint == joint {
                    map[i].joint = new
                    stackChanged = true
                }
                copy.faceMap = map
            }
            if let parent = copy.parent, boundEntities.contains(parent), copy.joint == joint {
                copy.joint = new
                jointChanged = true
            }
            if let stack = copy.poseStack {
                let (nextStack, didChange) = try stack.rewritingJoint(
                    joint, to: new,
                    ownerUsesSkeleton: boundEntities.contains(id),
                    boundEntities: boundEntities,
                    context: "Entity \(id) pose stack"
                )
                if didChange {
                    copy.poseStack = nextStack
                    stackChanged = true
                }
            }
            if jointChanged || stackChanged {
                proposedEntities[id] = copy
                changedEntityIDs.insert(id)
                if jointChanged { changedJointEntities.append((original, copy)) }
                else { changedStackEntities.append((original, copy)) }
            }
        }

        var proposedCutscenes = cutscenes
        var cutscenesChanged = false
        for name in cutscenes.keys.sorted() {
            var shot = cutscenes[name]!
            var shotChanged = false
            if var poses = shot.poses {
                for id in poses.keys.sorted() {
                    let (nextStack, didChange) = try poses[id]!.rewritingJoint(
                        joint, to: new,
                        ownerUsesSkeleton: boundEntities.contains(id),
                        boundEntities: boundEntities,
                        context: "Sequence \(name) pose stack on \(id)"
                    )
                    if didChange {
                        poses[id] = nextStack
                        shotChanged = true
                    }
                }
                if shotChanged { shot.poses = poses }
            }
            if var reaches = shot.reaches {
                var reachesChanged = false
                for id in reaches.keys.sorted() where boundEntities.contains(id) {
                    var list = reaches[id]!
                    var listChanged = false
                    for i in list.indices {
                        if list[i].root == joint { list[i].root = new; listChanged = true }
                        if list[i].joint == joint { list[i].joint = new; listChanged = true }
                        if list[i].end == joint { list[i].end = new; listChanged = true }
                    }
                    if listChanged {
                        reaches[id] = list
                        reachesChanged = true
                    }
                }
                if reachesChanged {
                    shot.reaches = reaches
                    shotChanged = true
                }
            }
            if shotChanged {
                proposedCutscenes[name] = shot
                cutscenesChanged = true
            }
        }

        var proposedRagdolls = ragdolls
        var ragdollsChanged = false
        for actor in ragdolls.keys.sorted() where boundEntities.contains(actor) {
            var ragdoll = ragdolls[actor]!
            var didChange = false
            var seen = Set<String>()
            for i in ragdoll.bones.indices {
                if ragdoll.bones[i].joint == joint {
                    ragdoll.bones[i].joint = new
                    didChange = true
                }
                if !seen.insert(ragdoll.bones[i].joint).inserted {
                    throw ModelingError("Ragdoll on \(actor) already has a bone for '\(ragdoll.bones[i].joint)'")
                }
            }
            if didChange {
                if ragdoll.balance != nil {
                    let soles = ragdoll.balance?.feet ?? ragdollFeet(actor)
                    if soles.contains(joint) { ragdoll.balance?.feet = soles.map { $0 == joint ? new : $0 } }
                    let names = ragdoll.controller?.planted ?? []
                    ragdoll.controller?.planted = names.map { $0 == joint ? new : $0 }
                }
                if ragdoll.hit?.joint == joint { ragdoll.hit?.joint = new }
                proposedRagdolls[actor] = ragdoll
                ragdollsChanged = true
            }
        }

        // Validate the entire proposed state against the rebuilt models before committing.
        try avatar?.validateHierarchy(proposedEntities, assets: updated)
        for id in proposedEntities.keys.sorted() {
            let entity = proposedEntities[id]!
            let usesBound = userSet.contains(entity.mesh) || entity.retarget.map({ userSet.contains($0.source) }) == true
            if usesBound || changedEntityIDs.contains(id) {
                try updated.validate(entity)
                try updated.validatePoseReferences(entity, in: proposedEntities)
            } else if entity.poseStack != nil {
                try updated.validatePoseReferences(entity, in: proposedEntities)
            }
            if entity.joint != nil {
                guard entity.resolved(in: proposedEntities, models: updated.models) != nil else {
                    throw SceneError.invalidEntity(entity.id, reason: entity.hierarchyFault(in: proposedEntities, models: updated.models))
                }
            }
        }
        for name in proposedCutscenes.keys.sorted() {
            try proposedCutscenes[name]!.validate(name: name, entities: proposedEntities, assets: updated, lights: environment.lights.count)
        }
        for id in routes.keys.sorted() {
            try routes[id]!.validate(id, in: proposedEntities, assets: updated)
        }
        for actor in proposedRagdolls.keys.sorted() where boundEntities.contains(actor) {
            try proposedRagdolls[actor]!.validate(actor, in: proposedEntities, joints: mechanisms.joints, assets: updated, others: proposedRagdolls)
        }
        var proposedDrivers = drivers
        var driversChanged = false
        if var list = proposedDrivers, !list.isEmpty {
            for i in list.indices {
                if Self.rewriteDriverJoint(&list[i], from: joint, to: new, boundEntities: boundEntities) {
                    driversChanged = true
                }
            }
            if driversChanged { proposedDrivers = list }
        }
        let proposedDriverPlan: DriverPlan? = if let list = proposedDrivers, !list.isEmpty {
            try validateDrivers(list, entities: proposedEntities, assets: updated,
                                lights: environment.lights.count, cutscenes: proposedCutscenes)
        } else { nil }

        try updated.prepareVibrations(in: proposedEntities, materials: physicalMaterials)

        // Commit atomically; on any unexpected failure roll back every field.
        let savedAssets = assets
        let savedCutscenes = cutscenes
        let savedRagdolls = ragdolls
        let savedDrivers = drivers
        let savedDriverPlan = driverPlan
        let orderedChanges = changedJointEntities + changedStackEntities
        var applied: [Entity] = []
        do {
            installPoseLibrary(updated)
            if cutscenesChanged { cutscenes = proposedCutscenes }
            if ragdollsChanged { ragdolls = proposedRagdolls }
            if driversChanged { drivers = proposedDrivers }
            if let proposedDriverPlan { driverPlan = proposedDriverPlan }
            for pair in orderedChanges {
                try upsert(pair.new)
                applied.append(pair.old)
            }
            try installBound(updated, models: users)
            if driversChanged { rebuildDriverPlan() }
        } catch {
            installPoseLibrary(savedAssets)
            if cutscenesChanged { cutscenes = savedCutscenes }
            if ragdollsChanged { ragdolls = savedRagdolls }
            if driversChanged { drivers = savedDrivers }
            driverPlan = savedDriverPlan
            for old in applied { try? upsert(old) }
            throw error
        }
    }

    private static func driver(_ driver: PropertyDriver, referencesJoint joint: String,
                               boundEntities: Set<String>) -> Bool {
        if case .joint(let entity, let targetJoint, _) = driver.target,
           boundEntities.contains(entity), targetJoint == joint {
            return true
        }
        return driver.variables.contains { v in
            if v.kind == .jointAngle, let entity = v.entity, boundEntities.contains(entity), v.joint == joint {
                return true
            }
            if let a = v.a, let entity = a.entity, boundEntities.contains(entity), a.joint == joint { return true }
            if let b = v.b, let entity = b.entity, boundEntities.contains(entity), b.joint == joint { return true }
            return false
        }
    }

    private static func rewriteDriverJoint(_ driver: inout PropertyDriver, from joint: String,
                                           to new: String, boundEntities: Set<String>) -> Bool {
        var changed = false
        if case .joint(let entity, let targetJoint, let channel) = driver.target,
           boundEntities.contains(entity), targetJoint == joint {
            driver.target = .joint(entity: entity, joint: new, channel: channel)
            changed = true
        }
        for i in driver.variables.indices {
            if driver.variables[i].kind == .jointAngle,
               let entity = driver.variables[i].entity, boundEntities.contains(entity),
               driver.variables[i].joint == joint {
                driver.variables[i].joint = new
                changed = true
            }
            if var a = driver.variables[i].a, let entity = a.entity, boundEntities.contains(entity), a.joint == joint {
                a.joint = new
                driver.variables[i].a = a
                changed = true
            }
            if var b = driver.variables[i].b, let entity = b.entity, boundEntities.contains(entity), b.joint == joint {
                b.joint = new
                driver.variables[i].b = b
                changed = true
            }
        }
        return changed
    }

    private static func rewriteRigAssets(_ updated: inout Assets, bindings users: [String],
                                         from joint: String, to new: String) throws -> [String: PoseClip] {
        for name in users {
            for i in updated.rigging.bindings[name]!.weights.indices where updated.rigging.bindings[name]!.weights[i].joint == joint {
                if updated.rigging.bindings[name]!.weights.contains(where: { $0.joint == new }) {
                    throw ModelingError("Binding \(name) already has weights for '\(new)'")
                }
                updated.rigging.bindings[name]!.weights[i].joint = new
            }
            updated.rigging.bindings[name]!.weights.sort { $0.joint < $1.joint }
        }
        var renamed: [String: PoseClip] = [:]
        for name in updated.poseClips.keys.sorted() where users.contains(updated.poseClips[name]!.model) {
            var clip = updated.poseClips[name]!
            var didChange = false
            for i in clip.joints.indices where clip.joints[i].joint == joint {
                if clip.joints.contains(where: { $0.joint == new }) {
                    throw ModelingError("Pose clip \(name) already has a track for '\(new)'")
                }
                clip.joints[i].joint = new
                didChange = true
            }
            if clip.rootMotion?.joint == joint {
                clip.rootMotion?.joint = new
                didChange = true
            }
            guard didChange else { continue }
            renamed[name] = clip
            updated.poseClips[name] = nil
        }
        return renamed
    }
}
