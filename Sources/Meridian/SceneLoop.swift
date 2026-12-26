import Foundation

/// Property tracks that repeat on the world clock outside any sequence, such
/// as a pulsing lamp or a turning sign. Only transforms explicitly opted
/// into physics.kinematic change the simulated scene.
public struct SceneLoop: Codable, Equatable, Sendable {
    public static let maximumCount = 256
    /// Ticks per repeat. Keys lie in 0...duration and the loop restarts at
    /// zero, so a final key equal to the first closes the cycle seamlessly.
    public var duration: Int
    /// World tick at which the loop's local time is zero, default zero.
    public var offset: Int?
    public var tracks: [PropertyTrack]

    public init(duration: Int, tracks: [PropertyTrack], offset: Int? = nil) {
        self.duration = duration
        self.tracks = tracks
        self.offset = offset
    }

    /// Local time for a world time, which may fall between ticks.
    public func time(at worldTime: Double) -> Double {
        let span = Double(duration), t = worldTime - Double(offset ?? 0)
        return min(span, max(0, t - span * (t / span).rounded(.down)))
    }

    func validate(name: String, entities: [String: Entity], lights: Int?, materials: [String: VisualMaterial]? = nil) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160 else {
            throw TrackError("A loop needs a nonblank name of up to 160 characters")
        }
        guard (1...5_184_000).contains(duration), abs(offset ?? 0) <= 5_184_000 else {
            throw TrackError("Loop \(name) needs a duration in 1...5184000 ticks and an offset within ±5184000")
        }
        guard !tracks.isEmpty else { throw TrackError("Loop \(name) has no tracks") }
        do {
            try tracks.validate(entities: entities, lights: lights, span: 0...Double(duration), allowsCamera: false,
                                materials: materials)
        } catch let error as TrackError {
            throw TrackError("Loop \(name): \(error.message)")
        }
    }

    public func renamingEntity(_ old: String, to name: String) -> Self {
        var copy = self
        copy.tracks = tracks.renamingEntity(old, to: name)
        return copy
    }

    public func references(anyOf ids: Set<String>) -> Bool { tracks.references(anyOf: ids) }
}

extension Game {
    /// Set a named world-clock loop, or remove it with nil.
    public func setLoop(_ loop: SceneLoop?, named name: String) throws {
        if let loop {
            guard animations.count < SceneLoop.maximumCount || animations[name] != nil else {
                throw TrackError("At most \(SceneLoop.maximumCount) loops")
            }
            try loop.validate(name: name, entities: entities, lights: environment.lights.count, materials: assets.materials)
            try Self.validateColliderControls(loop.tracks, ragdolls: ragdolls)
        }
        if animations[name]?.tracks.movedEntities != loop?.tracks.movedEntities { invalidateOcean() }
        let prior = animations[name]?.tracks ?? []
        animations[name] = loop
        placeKeyedColliders(affecting: prior + (loop?.tracks ?? []))
    }

    /// Rename an entity in every loop. Sequences rename with renamingActor.
    public func renameLoopTargets(_ old: String, to name: String) {
        for (key, loop) in animations where loop.references(anyOf: [old]) {
            animations[key] = loop.renamingEntity(old, to: name)
        }
        renamePoseTargets(old, to: name)
        renameDriverTargets(old, to: name)
    }

    /// Delete a scene light. Its tracks go with it and later lights renumber
    /// in every sequence and loop. A loop left without tracks is removed.
    public func removeLight(at index: Int) throws {
        guard environment.lights.indices.contains(index) else {
            throw SceneError.invalidSnapshot(reason: "No scene light at index \(index); the scene has \(environment.lights.count)")
        }
        environment.lights.remove(at: index)
        for (name, shot) in cutscenes where shot.tracks != nil {
            var next = shot.removingLight(index)
            if next.tracks?.isEmpty == true { next.tracks = nil }
            cutscenes[name] = next
        }
        for (name, loop) in animations {
            var next = loop
            next.tracks = loop.tracks.removingLight(index)
            animations[name] = next.tracks.isEmpty ? nil : next
        }
        removeDriverLight(index)
    }

    /// Loops in name order, so overlapping loops resolve deterministically.
    var orderedLoops: [SceneLoop] {
        animations.isEmpty ? [] : animations.keys.sorted().map { animations[$0]! }
    }

    /// All animatable properties of a target with their authored values.
    public func animatableValues(of target: AnimationTarget) -> [AnimatableValue]? {
        func values<S>(_ table: [PropertyAccess<S>], _ subject: S) -> [AnimatableValue] {
            table.map { AnimatableValue(property: $0.property, value: $0.read(subject)) }
        }
        switch target {
        case .entity(let id): return entities[id].map {
            values(AnimationRegistry.entity, $0) + [AnimatableValue(property: AnimationRegistry.kinematic,
                value: [isKeyframed(id) ? 1 : 0])] + values(AnimationRegistry.shapeKeys(of: $0), $0)
        }
        case .light(let i):
            return environment.lights.indices.contains(i) ? values(AnimationRegistry.light, environment.lights[i]) : nil
        case .environment: return values(AnimationRegistry.environment, environment)
        case .camera: return values(AnimationRegistry.camera, camera)
        case .material(let name): return assets.materials[name].map { values(AnimationRegistry.material, $0) }
        }
    }
}
