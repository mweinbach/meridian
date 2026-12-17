import Foundation

/// A point source on an entity. Positions and distance limits are in metres.
/// The playhead starts on the world clock, even outside the audible radius.
public struct SoundEmitter: Codable, Equatable, Sendable {
    public var clip: String
    public var gain, pitch, referenceDistance, maxDistance: Float
    public var loop, occlusion, doppler: Bool
    public var startTick: Int
    public var bus: SoundBus
    public var spatial: Bool
    /// Gate playback by inherited visibility without restarting a looping bed.
    public var onlyWhenVisible: Bool
    /// Drive the point source from the moving waterline on its own mesh.
    /// Absent leaves an ordinary emitter and its serialized form unchanged.
    public var waterline: Bool?

    public init(clip: String, gain: Float = 1, pitch: Float = 1, referenceDistance: Float = 1,
                maxDistance: Float = 50, loop: Bool = true, occlusion: Bool = true,
                doppler: Bool = true, startTick: Int = 0, bus: SoundBus = .effects, spatial: Bool = true,
                onlyWhenVisible: Bool = false, waterline: Bool? = nil) {
        self.clip = clip
        self.gain = gain
        self.pitch = pitch
        self.referenceDistance = referenceDistance
        self.maxDistance = maxDistance
        self.loop = loop
        self.occlusion = occlusion
        self.doppler = doppler
        self.startTick = startTick
        self.bus = bus
        self.spatial = spatial
        self.onlyWhenVisible = onlyWhenVisible
        self.waterline = waterline
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(clip: c.decode(String.self, forKey: .clip),
                      gain: c.decodeIfPresent(Float.self, forKey: .gain) ?? 1,
                      pitch: c.decodeIfPresent(Float.self, forKey: .pitch) ?? 1,
                      referenceDistance: c.decodeIfPresent(Float.self, forKey: .referenceDistance) ?? 1,
                      maxDistance: c.decodeIfPresent(Float.self, forKey: .maxDistance) ?? 50,
                      loop: c.decodeIfPresent(Bool.self, forKey: .loop) ?? true,
                      occlusion: c.decodeIfPresent(Bool.self, forKey: .occlusion) ?? true,
                      doppler: c.decodeIfPresent(Bool.self, forKey: .doppler) ?? true,
                      startTick: c.decodeIfPresent(Int.self, forKey: .startTick) ?? 0,
                      bus: c.decodeIfPresent(SoundBus.self, forKey: .bus) ?? .effects,
                      spatial: c.decodeIfPresent(Bool.self, forKey: .spatial) ?? true,
                      onlyWhenVisible: c.decodeIfPresent(Bool.self, forKey: .onlyWhenVisible) ?? false,
                      waterline: c.decodeIfPresent(Bool.self, forKey: .waterline))
    }

    public var isValid: Bool { fault == nil }

    /// The first setting out of range, in words, or nil.
    public var fault: String? {
        guard waterline != true || spatial else { return "audio waterline needs spatial sound" }
        guard !clip.isEmpty else { return "audio needs a clip name" }
        guard (0...4).contains(gain) else { return "audio gain is \(gain); use 0...4" }
        guard (0.25...4).contains(pitch) else { return "audio pitch is \(pitch); use 0.25...4" }
        guard referenceDistance >= 0.01 else { return "audio referenceDistance is \(referenceDistance) m; use at least 0.01 m" }
        guard referenceDistance < maxDistance else {
            return "audio maxDistance \(maxDistance) m must be greater than referenceDistance \(referenceDistance) m"
        }
        guard maxDistance <= 1e6 else { return "audio maxDistance is \(maxDistance) m; use at most 1e6 m" }
        guard (0...Int.max / 2).contains(startTick) else { return "audio startTick must be 0 or later" }
        return nil
    }
}

struct SoundEvent: Codable, Equatable, Sendable {
    let id: UInt64
    let point: D3
    let emitter: SoundEmitter

    func playing(at tick: Int, clip: AudioClip) -> Bool {
        tick >= emitter.startTick && Double(tick - emitter.startTick) * Game.timeStep * Double(emitter.pitch) < clip.duration
    }
}

extension Game {
    /// Fire-and-forget transient. Looping sources belong on entities so they
    /// can be moved, silenced or removed with their owners.
    public func playSound(_ clip: String, at point: D3, gain: Float = 1, pitch: Float = 1,
                          referenceDistance: Float = 1, maxDistance: Float = 50, occlusion: Bool = true) throws {
        guard sound(clip) != nil else { throw SceneError.missingAsset(clip) }
        let emitter = SoundEmitter(clip: clip, gain: gain, pitch: pitch, referenceDistance: referenceDistance,
                                   maxDistance: maxDistance, loop: false, occlusion: occlusion, doppler: false, startTick: tick)
        guard emitter.isValid, point.inWorld else { throw SceneError.invalidAsset(clip) }
        enqueueSound(emitter, at: point)
    }

    func enqueueSound(_ emitter: SoundEmitter, at point: D3) {
        let id = (soundEvents.last?.id ?? 0) &+ 1
        if soundEvents.count == 64 { soundEvents.removeFirst() }
        soundEvents.append(SoundEvent(id: id, point: point, emitter: emitter))
    }

    func discardFinishedSounds() {
        guard !soundEvents.isEmpty else { return }
        let tick = tick, library = assets.sounds
        soundEvents.removeAll { event in
            guard let clip = library[event.emitter.clip] else { return true }
            return !event.playing(at: tick, clip: clip)
        }
    }

    var soundSources: [String] {
        if let emitterIDs { return emitterIDs }
        let ids = orderedIDs.filter { entities[$0]?.audio != nil }
        emitterIDs = ids
        return ids
    }
}

/// Capture all scene and collision queries on the simulation thread. The DSP
/// receives immutable sample buffers and a bounded, ordered list of controls.
struct SpatialSource: Sendable {
    enum ID: Equatable, Sendable {
        case entity(String, Int), event(UInt64, Int), dialogue(UInt64, Int)
    }

    static let limit = 24
    let id: ID
    let clip: AudioClip
    let offset: Double
    let end: Double
    let loop, spatial, doppler, sendToRoom: Bool
    let gain: V2
    let rate, distance, filter: Float
    var soundSpeed: Float = 343
    var priority: Float { gain.x + gain.y }

    static func capture(_ game: Game, camera: Camera) -> [Self] {
        var targets = [Self]()
        let mix = game.environment.soundMix ?? SoundMix()
        let listenerSpeed = Float(game.soundMedium(at: camera.position).speed)
        func add(_ source: Self) {
            guard source.priority > 0 else { return }
            if targets.count == limit && targets.last!.priority >= source.priority { return }
            let slot = targets.firstIndex { $0.priority < source.priority } ?? targets.count
            if targets.count == limit { targets.removeLast() }
            targets.insert(source, at: slot)
        }

        func place(_ emitter: SoundEmitter, id: ID, time: Int, at position: D3?, excluding: String? = nil,
                   duration: Int? = nil, damping: Float = 1) {
            let gain = emitter.gain * mix[emitter.bus]
            guard gain > 0, time >= emitter.startTick, let clip = game.sound(emitter.clip) else { return }
            let rate = Double(clip.sampleRate)
            let count = Double(clip.frames.count)
            var cursor = Double(time - emitter.startTick) * Game.timeStep * rate * Double(emitter.pitch)
            let end = min(count, duration.map { Double($0) * Game.timeStep * rate } ?? count)
            if emitter.loop { cursor.formTruncatingRemainder(dividingBy: count) }
            if cursor >= end { return }
            var gains = V2(repeating: gain)
            var distance: Float = 0, filter: Float = 1
            if let position {
                // Subtract in Double before narrowing. Keep full energy near the
                // source and use a smooth taper for the final fifth of its range.
                let offset = V3(position - camera.position)
                distance = length(offset)
                guard distance < emitter.maxDistance else { return }
                let reference = emitter.referenceDistance
                let taper = saturate((emitter.maxDistance - distance) /
                                     min(emitter.maxDistance * 0.2, emitter.maxDistance - reference))
                let level = gain * reference / max(reference, distance) * taper * taper * (3 - 2 * taper)
                if targets.count == limit && targets.last!.priority >= level * 1.415 { return }
                let pan = min(0.98, max(-0.98, dot(camera.right, offset) / max(0.1, distance)))
                gains = V2(0.5 - 0.5 * pan, 0.5 + 0.5 * pan).squareRoot() * level
                filter = damping / (1 + 0.012 * distance)
                if emitter.occlusion, distance > 0.1 {
                    let screen = game.acousticPath(from: camera.position, to: position, clearance: 0.01,
                                                   excluding: excluding, includeReflections: false,
                                                   atInterface: emitter.waterline == true).transmission
                    gains *= screen.gain
                    filter = min(filter, screen.filter)
                }
            }
            add(Self(id: id, clip: clip, offset: cursor, end: end, loop: emitter.loop,
                     spatial: position != nil, doppler: emitter.doppler,
                     sendToRoom: position != nil && emitter.bus != .music && emitter.bus != .interface, gain: gains,
                     rate: Float(rate / 48000) * emitter.pitch, distance: distance, filter: filter,
                     soundSpeed: listenerSpeed))
        }

        if let shot = game.activeCutscene, let playback = game.playback, let cues = shot.cues {
            for (i, cue) in cues.enumerated() where cue.active(at: playback.tick) {
                guard let key = cue.sound else { continue }
                let position = cue.source.flatMap { game.presentedEntity($0)?.position }
                let emitter = SoundEmitter(clip: key, gain: cue.gain ?? 1, referenceDistance: 2,
                                            loop: false, doppler: false, startTick: cue.tick, bus: cue.bus ?? .dialogue)
                place(emitter, id: .dialogue(game.soundRevision, i), time: playback.tick, at: position,
                      excluding: cue.source, duration: cue.duration)
            }
        }
        for event in game.soundEvents {
            place(event.emitter, id: .event(event.id, event.emitter.startTick), time: game.tick, at: event.point)
        }
        for id in game.soundSources {
            guard let entity = game.presentedEntity(id), let source = entity.audio,
                  !source.onlyWhenVisible || entity.hidden != true else { continue }
            var emitter = source
            var point = entity.position, damping: Float = 1
            if source.waterline == true {
                guard source.gain * mix[source.bus] > 0, game.tick >= source.startTick,
                      let ocean = game.environment.ocean, ocean.hasCoastalSurface else { continue }
                let walls = game.oceanObstacles(ocean, eye: point, clock: game.poseClock, candidates: [id])
                let listener = V3(camera.position - D3(point.x,ocean.level,point.z))
                guard walls.contains(where: { length($0.draw.offset-listener) < source.maxDistance+$0.draw.radius }) else { continue }
                let field = WaveField(ocean, anchor: SIMD2(point.x,point.z), seconds: Double(game.tick)*Game.timeStep,
                                      beds: game.breakerBeds)
                guard let hit = OceanContact.sound(walls,field: field) else { continue }
                point = hit.point
                // Pressurized impacts produce a stronger, brighter wash. Keep
                // the same playback clock through a retreat or an edit.
                emitter.gain *= min(1.4, 2.35 * hit.pressure)
                damping = 0.18 + 0.82 * saturate(hit.pressure * 1.64)
            }
            place(emitter, id: .entity(id,source.startTick), time: game.tick, at: source.spatial ? point : nil,
                  excluding: id, damping: damping)
        }
        return targets
    }
}
