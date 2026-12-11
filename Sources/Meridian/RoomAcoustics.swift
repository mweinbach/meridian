import Foundation

public enum SoundBus: String, Codable, CaseIterable, Sendable {
    case ambience, effects, dialogue, music, interface
}

public struct SoundMix: Codable, Equatable, Sendable {
    public var master, ambience, effects, dialogue, music, interface: Float

    public init(master: Float = 1, ambience: Float = 1, effects: Float = 1, dialogue: Float = 1,
                music: Float = 1, interface: Float = 1) {
        self.master = master
        self.ambience = ambience
        self.effects = effects
        self.dialogue = dialogue
        self.music = music
        self.interface = interface
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(master: c.decodeIfPresent(Float.self, forKey: .master) ?? 1,
                      ambience: c.decodeIfPresent(Float.self, forKey: .ambience) ?? 1,
                      effects: c.decodeIfPresent(Float.self, forKey: .effects) ?? 1,
                      dialogue: c.decodeIfPresent(Float.self, forKey: .dialogue) ?? 1,
                      music: c.decodeIfPresent(Float.self, forKey: .music) ?? 1,
                      interface: c.decodeIfPresent(Float.self, forKey: .interface) ?? 1)
    }

    public subscript(_ bus: SoundBus) -> Float {
        switch bus {
        case .ambience: ambience
        case .effects: effects
        case .dialogue: dialogue
        case .music: music
        case .interface: interface
        }
    }

    public var isValid: Bool {
        (0...2).contains(master) && SoundBus.allCases.allSatisfy { (0...2).contains(self[$0]) }
    }
}

/// Oriented volume in the owning entity's frame, with full dimensions from
/// scale. The blend distance extends outside the walls. Visibility is unrelated.
public struct ReverbZone: Codable, Equatable, Sendable {
    public var wet, decay, damping, blend, outdoorGain: Float
    public var priority: Int
    /// A dry, windless interior. Its physical boundary does not extend into
    /// the acoustic blend region outside doors and windows.
    public var shelter: Bool

    public init(wet: Float = 0.32, decay: Float = 1.35, damping: Float = 0.48,
                blend: Float = 1.5, outdoorGain: Float = 0.38, priority: Int = 0, shelter: Bool = false) {
        self.wet = wet
        self.decay = decay
        self.damping = damping
        self.blend = blend
        self.outdoorGain = outdoorGain
        self.priority = priority
        self.shelter = shelter
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        wet = try c.decodeIfPresent(Float.self, forKey: .wet) ?? wet
        decay = try c.decodeIfPresent(Float.self, forKey: .decay) ?? decay
        damping = try c.decodeIfPresent(Float.self, forKey: .damping) ?? damping
        blend = try c.decodeIfPresent(Float.self, forKey: .blend) ?? blend
        outdoorGain = try c.decodeIfPresent(Float.self, forKey: .outdoorGain) ?? outdoorGain
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? priority
        shelter = try c.decodeIfPresent(Bool.self, forKey: .shelter) ?? shelter
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(wet, forKey: .wet)
        try c.encode(decay, forKey: .decay)
        try c.encode(damping, forKey: .damping)
        try c.encode(blend, forKey: .blend)
        try c.encode(outdoorGain, forKey: .outdoorGain)
        try c.encode(priority, forKey: .priority)
        if shelter { try c.encode(true, forKey: .shelter) }
    }

    private enum CodingKeys: String, CodingKey { case wet, decay, damping, blend, outdoorGain, priority, shelter }

    public var isValid: Bool {
        (0...1).contains(wet) && (0.1...8).contains(decay) && (0...1).contains(damping)
            && (0...1000).contains(blend) && (0...1).contains(outdoorGain) && (-1000...1000).contains(priority)
    }

    func influence(at eye: D3, volume: Entity) -> Float {
        let p = Basis(volume).inverse(eye - volume.position).absolute - D3(volume.scale) * 0.5
        if p.max() <= 0 { return 1 }
        if blend == 0 { return 0 }
        let distance = D3(max(0, p.x), max(0, p.y), max(0, p.z)).norm
        let t = saturate(1 - Float(distance) / blend)
        return t * t * (3 - 2 * t)
    }
}

extension Game {
    var roomVolumeIDs: [String] {
        if let roomIDs { return roomIDs }
        let ids = orderedIDs.filter { entities[$0]?.reverb != nil }.sorted {
            entities[$0]!.reverb!.priority < entities[$1]!.reverb!.priority
        }
        roomIDs = ids
        return ids
    }

    /// Blend from low to high priority. ID order breaks ties reproducibly.
    public func room(at eye: D3) -> ReverbZone? {
        var result: ReverbZone?
        for id in roomVolumeIDs {
            guard let volume = presentedEntity(id), let zone = volume.reverb else { continue }
            let amount = zone.influence(at: eye, volume: volume)
            guard amount > 0 else { continue }
            let base = result ?? ReverbZone(wet: 0, decay: zone.decay, damping: zone.damping, outdoorGain: 1)
            func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * amount }
            result = ReverbZone(wet: mix(base.wet, zone.wet), decay: mix(base.decay, zone.decay),
                                damping: mix(base.damping, zone.damping), blend: zone.blend,
                                outdoorGain: mix(base.outdoorGain, zone.outdoorGain), priority: zone.priority,
                                shelter: base.shelter || (zone.shelter && WeatherShelter(volume, relativeTo: eye).contains(.zero)))
        }
        return result
    }
}

/// Four decorrelated delay lines and an orthonormal Hadamard feedback matrix.
/// Gains target a 60 dB decay over the authored time at low frequencies.
/// The ring never resizes, including during transitions between volumes.
struct RoomReverb: Sendable {
    private var ring = [V4](repeating: .zero, count: 4096)
    private var index = 0
    private var tone = V4.zero
    private var feedback = V4.zero, target = V4.zero
    private var wet: Float = 0, level: Float = 0
    private var filter: Float = 1, cutoff: Float = 1
    private var tail = 0

    mutating func reset() {
        if tail > 0 { ring.withUnsafeMutableBufferPointer { $0.update(repeating: .zero) } }
        index = 0
        tail = 0
        wet = 0
        tone = .zero
        feedback = .zero
        filter = 1
    }

    mutating func update(_ room: ReverbZone?) {
        level = room?.wet ?? 0
        guard let room else { return }
        let k = -6.907755 / (48000 * room.decay)
        target = V4(expf(k * 1381), expf(k * 1789), expf(k * 2063), expf(k * 2381))
        cutoff = 1 - 0.92 * room.damping
    }

    mutating func sample(_ input: V2) -> V2 {
        if level == 0 && wet < 0.00001 && tail == 0 { return .zero }
        wet += (level - wet) * 0.001
        filter += (cutoff - filter) * 0.001
        feedback += (target - feedback) * 0.001
        let read = V4(ring[(index - 1381) & 4095].x, ring[(index - 1789) & 4095].y,
                      ring[(index - 2063) & 4095].z, ring[(index - 2381) & 4095].w)
        tone += (read - tone) * filter
        let a = tone.x + tone.y, b = tone.x - tone.y, c = tone.z + tone.w, d = tone.z - tone.w
        let reflected = V4(a + c, b + d, a - c, b - d) * 0.5
        let excitation = V4(input.x, input.y, -input.y, input.x) * min(0.42, 3 * wet)
        ring[index] = reflected * feedback + excitation
        index = (index + 1) & 4095
        if level > 0 || wet >= 0.00001 { tail = 4096 }
        else {
            ring[(index - 1) & 4095] = .zero
            tail -= 1
            if tail == 0 { tone = .zero; wet = 0 }
        }
        return V2(read.x + read.z * 0.59, read.y - read.w * 0.59) * wet
    }
}
