import Foundation

/// Position is world space, or an offset in an anchor's rotating frame (metres,
/// independent of its scale). A target tracks the live posed hierarchy.
public struct CameraKey: Codable, Equatable, Sendable, TimelineKey {
    public var tick: Int
    public var position: D3
    public var yaw, pitch, fovY: Float?
    public var anchor, target: String?
    public var aimOffset: D3?
    public var lens: CameraLens?
    public var interpolation: Interpolation?

    public init(tick: Int, position: D3, yaw: Float = 0, pitch: Float = 0, fovY: Float = 1.05,
                anchor: String? = nil, target: String? = nil, aimOffset: D3? = nil,
                interpolation: Interpolation = .linear, lens: CameraLens? = nil) {
        self.tick = tick
        self.position = position
        self.yaw = yaw
        self.pitch = pitch
        self.fovY = fovY
        self.anchor = anchor
        self.target = target
        self.aimOffset = aimOffset
        self.lens = lens
        self.interpolation = interpolation
    }

    var isValid: Bool {
        Camera(position: position, yaw: yaw ?? 0, pitch: pitch ?? 0, fovY: fovY ?? 1.05).isValid
            && aimOffset?.inWorld != false && (target != nil || aimOffset == nil) && lens?.isValid != false
    }

    func camera(in game: Game) -> Camera {
        var result = game.camera
        result.position = position
        result.yaw = yaw ?? 0
        result.pitch = pitch ?? 0
        result.fovY = fovY ?? game.camera.fovY
        result.lens = lens
        result.roll = nil
        if let anchor, let parent = game.presentedEntity(anchor) {
            let p = parent.position + Basis(parent).rotate(position)
            result.position = p.inWorld ? p : parent.position
            result.yaw += parent.yaw
        }
        if let target, let subject = game.presentedEntity(target) {
            result.aim(at: subject.position + (aimOffset ?? .zero), autofocus: lens?.focusDistance == nil)
        }
        return result
    }
}

extension Camera {
    mutating func aim(at point: D3, autofocus: Bool = false) {
        let delta = point - position
        if autofocus && lens != nil { lens?.focusDistance = min(1e9, max(0.01, Float(delta.norm))) }
        let horizontal = hypot(delta.x, delta.z)
        if horizontal > 1e-8 { yaw = Float(atan2(delta.x, -delta.z)) }
        if horizontal > 1e-8 || abs(delta.y) > 1e-8 {
            pitch = min(.pi / 2, max(-.pi / 2, Float(atan2(delta.y, horizontal))))
        }
    }
}

/// Local-space staging for a visual actor. Underlying physics and scene data
/// remain authoritative and untouched when the director releases the shot.
public struct ActorKey: Codable, Equatable, Sendable, TimelineKey {
    public var tick: Int
    public var position: D3
    public var yaw, pitch, roll: Float?
    public var hidden: Bool?
    public var interpolation: Interpolation?

    public init(tick: Int, position: D3, yaw: Float? = nil, pitch: Float? = nil, roll: Float? = nil,
                hidden: Bool? = nil, interpolation: Interpolation = .linear) {
        self.tick = tick
        self.position = position
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
        self.hidden = hidden
        self.interpolation = interpolation
    }

    var isValid: Bool {
        position.inWorld && yaw?.isFinite != false && pitch?.isFinite != false && roll?.isFinite != false
    }

    static func apply(_ segment: (Self, Self, Float), to entity: inout Entity) {
        let (a, b, t) = segment
        entity.position = a.position + (b.position - a.position) * Double(t)
        entity.yaw = interpolateAngle(a.yaw ?? entity.yaw, b.yaw ?? entity.yaw, t)
        if a.pitch != nil || b.pitch != nil {
            entity.pitch = interpolateAngle(a.pitch ?? entity.pitch ?? 0, b.pitch ?? entity.pitch ?? 0, t)
        }
        if a.roll != nil || b.roll != nil {
            entity.roll = interpolateAngle(a.roll ?? entity.roll ?? 0, b.roll ?? entity.roll ?? 0, t)
        }
        entity.hidden = a.hidden ?? entity.hidden
    }
}

/// A half-open interval on the 60 Hz clock. A clip without a source is centered
/// dialogue. With a source, it follows the named actor through the shot.
public struct CutsceneCue: Codable, Equatable, Sendable {
    public var tick, duration: Int
    public var caption, sound, source: String?
    public var gain: Float?
    public var bus: SoundBus?

    public init(tick: Int, duration: Int, caption: String? = nil, sound: String? = nil,
                source: String? = nil, gain: Float = 1, bus: SoundBus? = nil) {
        self.tick = tick
        self.duration = duration
        self.caption = caption
        self.sound = sound
        self.source = source
        self.gain = gain
        self.bus = bus
    }

    func active(at time: Int) -> Bool { time >= tick && time - tick < duration }
}

public struct Cutscene: Codable, Equatable, Sendable {
    public var duration: Int
    public var cameras: [CameraKey]
    public var actors: [String: [ActorKey]]?
    public var clips: [String: [AnimationKey]]?
    public var reaches: [String: [ReachTrack]]?
    public var sky: [SkyKey]?
    public var cues: [CutsceneCue]?
    public var skippable: Bool?
    /// Property curves applied after camera, actor and sky keys, in order.
    public var tracks: [PropertyTrack]?
    /// Actor IDs mapped to layers, joint keys and constraints on this clock.
    public var poses: [String: PoseStack]?
    /// Ordered, non-overlapping shots, each with its own camera and look.
    public var shots: [Shot]?

    public init(duration: Int, cameras: [CameraKey], actors: [String: [ActorKey]]? = nil,
                sky: [SkyKey]? = nil, cues: [CutsceneCue]? = nil, skippable: Bool = true,
                clips: [String: [AnimationKey]]? = nil, reaches: [String: [ReachTrack]]? = nil,
                tracks: [PropertyTrack]? = nil) {
        self.duration = duration
        self.cameras = cameras
        self.actors = actors
        self.clips = clips
        self.reaches = reaches
        self.sky = sky
        self.cues = cues
        self.skippable = skippable
        self.tracks = tracks
    }

    /// Update all references together when an entity is renamed.
    public func renamingActor(_ old: String, to name: String) -> Self {
        var shot = self
        for i in cameras.indices {
            if cameras[i].target == old { shot.cameras[i].target = name }
            if cameras[i].anchor == old { shot.cameras[i].anchor = name }
        }
        if let track = shot.actors?.removeValue(forKey: old) { shot.actors?[name] = track }
        if let track = shot.clips?.removeValue(forKey: old) { shot.clips?[name] = track }
        if let tracks = shot.reaches?.removeValue(forKey: old) { shot.reaches?[name] = tracks }
        for (id, tracks) in shot.reaches ?? [:] {
            for i in tracks.indices where tracks[i].anchor == old { shot.reaches?[id]?[i].anchor = name }
        }
        if let cues {
            for i in cues.indices where cues[i].source == old { shot.cues?[i].source = name }
        }
        shot.tracks = tracks?.renamingEntity(old, to: name)
        shot.poses = renamingPoses(old, to: name)
        shot.shots = shots?.map { $0.renaming(old, to: name) }
        return shot
    }

    func references(anyOf ids: Set<String>) -> Bool {
        for (actor, tracks) in reaches ?? [:] {
            if ids.contains(actor) || tracks.contains(where: { $0.anchor.map(ids.contains) == true }) { return true }
        }
        return cameras.contains { $0.target.map(ids.contains) == true || $0.anchor.map(ids.contains) == true }
            || actors?.keys.contains(where: ids.contains) == true
            || clips?.keys.contains(where: ids.contains) == true
            || cues?.contains { $0.source.map(ids.contains) == true } == true
            || tracks?.references(anyOf: ids) == true
            || posesReference(ids)
            || shots?.contains { $0.references(ids) } == true
    }

    /// Drop tracks of a deleted scene light and renumber later lights.
    public func removingLight(_ index: Int) -> Self {
        var shot = self
        shot.tracks = tracks?.removingLight(index)
        return shot
    }

    func validate(name: String, entities: [String: Entity], assets: Assets, lights: Int? = nil,
                  presets: [String: SceneEnvironment]? = nil) throws {
        func require(_ id: String?) throws {
            if let id, entities[id] == nil { throw SceneError.invalidEntity(id) }
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160,
              (1...216000).contains(duration), cameras.validTrack(through: duration),
              sky?.validTrack(through: duration) != false, (actors?.count ?? 0) <= 256,
              (cues?.count ?? 0) <= 1024, (clips?.count ?? 0) <= 256, (reaches?.count ?? 0) <= 256
        else { throw SceneError.invalidSnapshot }
        for key in cameras {
            try require(key.anchor)
            try require(key.target)
        }
        if let actors {
            for (id, keys) in actors {
                try require(id)
                guard keys.validTrack(through: duration) else { throw SceneError.invalidEntity(id) }
            }
            for entity in entities.values where entity.collides {
                if entity.hasStagedAncestor(in: entities, actors: actors) { throw SceneError.invalidEntity(entity.id) }
            }
        }
        for (id, track) in clips ?? [:] {
            guard let entity = entities[id] else { throw SceneError.invalidEntity(id) }
            try assets.validateClips(track, on: entity, through: duration)
        }
        for (id, tracks) in reaches ?? [:] {
            guard let actor = entities[id] else { throw SceneError.invalidEntity(id) }
            try assets.validateReaches(tracks, on: actor, through: duration, in: entities)
        }
        var lastTick = -1, captionEnd = 0
        for cue in cues ?? [] {
            guard cue.tick >= lastTick, (0..<duration).contains(cue.tick), cue.duration > 0,
                  cue.duration <= duration - cue.tick, (0...4).contains(cue.gain ?? 1),
                  cue.caption != nil || cue.sound != nil, cue.source == nil || cue.sound != nil
            else { throw SceneError.invalidSnapshot }
            if let caption = cue.caption {
                guard !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, caption.count <= 160,
                      cue.tick >= captionEnd else { throw SceneError.invalidSnapshot }
                captionEnd = cue.tick + cue.duration
            }
            if let sound = cue.sound, assets.sounds[sound] == nil { throw SceneError.missingAsset(sound) }
            try require(cue.source)
            lastTick = cue.tick
        }
        try validatePoses(entities: entities, assets: assets)
        if let tracks {
            do {
                try tracks.validate(entities: entities, lights: lights, span: 0...Double(duration), allowsCamera: true,
                                    materials: assets.materials)
            } catch let error as TrackError {
                throw TrackError("Sequence \(name): \(error.message)")
            }
        }
        try validateShots(name: name, entities: entities, presets: presets)
    }
}

extension Entity {
    func hasStagedAncestor(in entities: [String: Entity], actors: [String: [ActorKey]]) -> Bool {
        var next: Entity? = self
        while let current = next {
            if actors[current.id] != nil { return true }
            next = current.parent.flatMap { entities[$0] }
        }
        return false
    }
}

public struct CutscenePlayback: Codable, Equatable, Sendable {
    public let name: String
    public internal(set) var tick: Int
    public internal(set) var paused: Bool
    /// A shot held for the whole playback; see `Game.pinShot`.
    public internal(set) var shot: String?

    public init(name: String, tick: Int = 0, paused: Bool = false) {
        self.name = name
        self.tick = tick
        self.paused = paused
    }
}

public struct CutsceneStatus: Codable, Equatable, Sendable {
    public let name: String
    public let tick, duration: Int
    public let paused, skippable: Bool
    public let caption: String?
}
