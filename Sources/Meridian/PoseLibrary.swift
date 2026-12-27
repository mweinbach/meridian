import Foundation

extension Assets {
    /// Recompile authored clips into their models. A model replaced or newly
    /// registered picks its clips up again; `changed` forces a rebuild for
    /// models whose clips were edited under the same names.
    mutating func attachPoseClips(forcing changed: Set<String> = []) {
        guard !poseClips.isEmpty || models.values.contains(where: { !$0.authoredClipNames.isEmpty }) else { return }
        var byModel: [String: [String: PoseClip]] = [:]
        for (name, clip) in poseClips { byModel[clip.model, default: [:]][name] = clip }
        var updated = models, dirty = false
        for key in models.keys.sorted() {
            guard let model = models[key], model.scene != nil else { continue }
            // Derived parts use the same rig and morph channels. Include clips authored
            // on the source even on reload, when shapes build before the clip library.
            var wanted = byModel[key] ?? [:], source = key, recompile = changed.contains(key)
            while let recipe = shapes[source], recipe.preserveModel == true, let parent = recipe.source {
                if let clips = byModel[parent] { wanted.merge(clips) { local, _ in local } }
                recompile = recompile || changed.contains(parent)
                source = parent
            }
            guard recompile || Set(model.authoredClipNames) != Set(wanted.keys) else { continue }
            updated[key] = model.attaching(wanted)
            dirty = true
        }
        if dirty { models = updated }
    }

    /// Validate and replace the whole library, as when loading a scene.
    mutating func installPoseClips(_ clips: [String: PoseClip]) throws {
        guard clips.count <= PoseClip.maximumCount else { throw TrackError("At most \(PoseClip.maximumCount) pose clips") }
        for name in clips.keys.sorted() { try clips[name]!.validate(name: name, model: models[clips[name]!.model]) }
        poseClips = clips
    }
}

extension Game {
    /// Authored skeletal clips by name. Each plays on the model it names.
    public var poseClips: [String: PoseClip] { assets.poseClips }

    /// Add, replace or remove (nil) an authored clip. Every entity, sequence,
    /// route and avatar binding that plays it is checked before committing.
    public func setPoseClip(_ clip: PoseClip?, named name: String) throws {
        var replacement = assets
        if let clip {
            guard assets.poseClips.count < PoseClip.maximumCount || assets.poseClips[name] != nil else {
                throw TrackError("At most \(PoseClip.maximumCount) pose clips")
            }
            try clip.validate(name: name, model: assets.models[clip.model])
        }
        let touched = Set([clip?.model, assets.poseClips[name]?.model].compactMap { $0 })
        replacement.poseClips[name] = clip
        replacement.attachPoseClips(forcing: touched)
        try validateClipUsers(replacement)
        if let graph = avatar?.locomotion, graph.states.contains(where: { $0.motions.contains { $0.clip == name } }) {
            locomotionPlayer = try updatedLocomotion(using: replacement)
        }
        installPoseLibrary(replacement)
    }

    func validateClipUsers(_ library: Assets) throws {
        for id in entities.keys.sorted() {
            guard let entity = entities[id], library.models[entity.mesh]?.scene != nil else { continue }
            try library.validate(entity)
        }
        try avatar?.validateHierarchy(entities, assets: library)
        for name in cutscenes.keys.sorted() {
            try cutscenes[name]!.validate(name: name, entities: entities, assets: library, lights: environment.lights.count)
        }
        for id in routes.keys.sorted() { try routes[id]!.validate(id, in: entities, assets: library) }
    }

    /// Set or clear (nil) the world-clock layers, joint keys and constraints of an entity.
    public func setPoseStack(_ stack: PoseStack?, on id: String) throws {
        guard var entity = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, so it cannot be posed") }
        entity.poseStack = stack?.isEmpty == true ? nil : stack
        try upsert(entity)
    }

    /// Set or clear (nil) a staged actor's stack on a sequence's clock.
    public func setPoseStack(_ stack: PoseStack?, on id: String, in sequence: String) throws {
        guard var shot = cutscenes[sequence] else { throw SceneError.missingAsset(sequence) }
        guard entities[id] != nil else { throw SceneError.invalidEntity(id, reason: "does not exist, so it cannot be posed") }
        shot.poses = shot.poses ?? [:]
        shot.poses?[id] = stack?.isEmpty == true ? nil : stack
        if shot.poses?.isEmpty == true { shot.poses = nil }
        try setCutscene(shot, named: sequence)
    }

    /// Point constraints at a renamed entity. Sequences rename with renamingActor.
    public func renamePoseTargets(_ old: String, to name: String) {
        for id in entities.keys.sorted() {
            guard var entity = entities[id], let stack = entity.poseStack, stack.references(anyOf: [old]) else { continue }
            entity.poseStack = stack.renamingEntity(old, to: name)
            try? upsert(entity)
        }
    }
}

extension Cutscene {
    func validatePoses(entities: [String: Entity], assets: Assets) throws {
        guard let poses else { return }
        guard poses.count <= 256 else { throw SceneError.invalidSnapshot(reason: "A sequence poses at most 256 actors") }
        for id in poses.keys.sorted() {
            guard let actor = entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist, but a sequence poses it") }
            try assets.validatePoseStack(poses[id]!, on: actor, span: 0...Double(duration))
            try assets.validatePoseReferences(poses[id]!, owner: actor, in: entities)
        }
    }

    func renamingPoses(_ old: String, to name: String) -> [String: PoseStack]? {
        guard var poses else { return nil }
        if let stack = poses.removeValue(forKey: old) { poses[name] = stack }
        return poses.mapValues { $0.renamingEntity(old, to: name) }
    }

    func posesReference(_ ids: Set<String>) -> Bool {
        poses?.contains { ids.contains($0.key) || $0.value.references(anyOf: ids) } == true
    }
}
