import Foundation

struct SoundNoise: Sendable {
    private var state: UInt32

    init(seed: UInt64 = 1) {
        state = UInt32(truncatingIfNeeded: seed ^ (seed >> 32)) ^ 0x9e3779b9
        if state == 0 { state = 1 }
    }

    mutating func stereo() -> V2 {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        return V2(Float(state & 0xffff), Float(state >> 16)) * (1 / 32768) - 1
    }
}

/// A phrase of two or three whistles, with upward attacks, pitch bends and a trailing trill.
private struct Birds: Sendable {
    private var wait = 57_600, age = 0, duration = 0, replies = 0
    private var phase: Float = 0, pitch: Float = 0
    private var pan = V2.zero

    mutating func sample(noise: inout SoundNoise) -> V2 {
        if wait > 0 { wait -= 1; return .zero }
        if age == 0 {
            let variation = noise.stereo()
            if replies == 0 {
                pan = V2(1 - variation.x * 0.72, 1 + variation.x * 0.72)
                pitch = 2280 + 630 * variation.y
                replies = variation.y > 0 ? 3 : 2
            }
            duration = Int(7900 + 2600 * variation.x)
            pitch *= 1 + 0.12 * variation.y
        }
        let t = Float(age) / Float(duration)
        let arc = 4 * t * (1 - t)
        let bend = 0.94 + 0.23 * arc - 0.19 * t + 0.035 * t * sinf(43 * t)
        phase += pitch * bend * (.pi / 24_000)
        if phase > 2 * .pi { phase -= 2 * .pi }
        age += 1
        if age == duration {
            age = 0
            replies -= 1
            wait = replies > 0 ? duration / 2 : Int(376_000 + 190_000 * noise.stereo().x)
        }
        return pan * (0.012 * arc * arc * (sinf(phase) + 0.14 * sinf(2 * phase)))
    }
}

/// One-pole coefficient, direct splash level and power normalization.
/// Diffuse rain retains its mix level as it moves between materials.
enum RainTone {
    static let open = V3(0.24, 0.14, 1)

    static func contact(_ hit: ColliderHit, wetness: Float, game: Game) -> V3 {
        let solid = game.physicalMaterial(of: hit.id, at: hit.point)
        let liquid = sqrt(game.physics.waterDensity * PhysicalMaterial.preset(.water).youngModulus)
        // A hard boundary arrests the drops rapidly. Loss and open pores
        // spread that excitation in time. A covering film screens the solid.
        let arrest = solid.impedance / (solid.impedance + 2.5 * liquid)
        let bandwidth = 300 + 5200 * arrest * sqrt(1 - solid.lossFactor) * (1 - solid.porosity)
        let dry = Float(1 - exp(-2 * .pi * bandwidth / 48_000))
        let proximity = (1 - softwareSmooth(1, 5, Float(hit.distance))) * abs(hit.normal.y)
        // A wet film brings the sound of different materials closer together.
        let film = wetness * Float(1 - solid.porosity)
        let alpha = open.x + (dry + (0.20 - dry) * film - open.x) * proximity
        let direct = open.y * (alpha / open.x)
        func power(_ a: Float, _ b: Float) -> Float {
            // Filtered variance plus the covariance with the current drop.
            a / (2 - a) + 2 * a * b + b * b
        }
        return V3(alpha, direct, sqrtf(power(open.x, open.y) / power(alpha, direct)))
    }
}

struct SoundLandscape: Sendable {
    var level = V3.zero
    var waterOnly = false
    var oceanControl: SeaResponse?
    var surfaceWash: SurfaceWash?
    private var undertow = V2.zero
    private var swell = V2.zero, swellMean = V2.zero
    private var laps: BubbleCloud
    private var waveNoise: SoundNoise
    private var packets = SplashEnvelope()
    private var ripple = V2.zero
    private var breakers: BreakerVoice
    private var plunge: Float = 0
    var rain: Float = 0
    var rainTone = RainTone.open
    private var tone = RainTone.open
    private var rainfall: Float = 0
    private var drops = V2.zero
    private var current = V3.zero
    private var target = V3.zero
    private var air = V2.zero, rumble = V2.zero, wash = V2.zero, foam = V2.zero
    private var clock = 0
    private var birds = Birds()

    init(seed: UInt64 = 1) {
        laps = BubbleCloud(seed: seed ^ 0x62e8ed12)
        waveNoise = SoundNoise(seed: seed ^ 0xf5421228)
        breakers = BreakerVoice(seed: seed)
    }

    mutating func sample(noise: inout SoundNoise) -> V2 {
        if level.x == 0 && level.y == 0 && rain == 0 && oceanControl == nil &&
            rainfall + current.x + current.y < 0.00001 { return .zero }
        // Controls run at 200 Hz, independently of the host buffer.
        if clock % 240 == 0 {
            let t = Float(clock / 240) / 200
            let gust = 0.84 + 0.21 * sinf(0.57 * t) + 0.13 * sinf(1.32 * t)
            target = level * V3(gust, surfaceWash?.level ?? 0, 1)
        }
        clock &+= 1
        current += 0.00075 * (target - current)
        let wind = noise.stereo(), sea = noise.stereo()
        air += (wind - air) * (0.019 + current.x * 0.064)
        rumble += (air - rumble) * 0.005
        let breeze = (air - rumble) * current.x
        var surf = V2.zero
        if let surfaceWash {
            // A shared pressure wave carries most of the energy. Small turbulent
            // variations remain independent in the two ears. Keep harsh spray
            // out of the distant bed so close impacts can be heard above it.
            let ocean = sea * 0.46 + V2(repeating: sea.sum() * 0.42)
            wash += (ocean - wash) * 0.097
            foam += (wash - foam) * 0.235
            undertow += (foam - undertow) * 0.018
            swell += (ocean - swell) * 0.009
            swellMean += (swell - swellMean) * 0.0028
            let broken = (wash - foam) * 0.17 + (ocean - wash) * 0.003
            let nearby = laps.field(surfaceWash.lapping, rms: 0.062)
            let pulse = V2(nearby.x + nearby.y, nearby.x - nearby.y)
            let group = packets.sample(rate: surfaceWash.lapping?.packetRate ?? 12, noise: &waveNoise)
            ripple += (pulse - ripple) * 0.235
            plunge += (surfaceWash.plunge - plunge) * 0.0006
            let bed = (foam - 0.85 * undertow + broken) * 0.34 + (swell - swellMean) * 1.05
            let lapping = (0.58 + 0.52 * plunge) * group * ripple
            surf = (bed + lapping) * current.y
        }
        if let oceanControl { surf += breakers.sample(oceanControl) }
        var mix = breeze + surf + birds.sample(noise: &noise) * current.z
        if rain > 0 || rainfall > 0.00001 {
            rainfall += (rain - rainfall) * 0.00075
            tone += (rainTone - tone) * 0.00075
            let patter = noise.stereo()
            drops += (patter - drops) * tone.x
            mix += (drops + tone.y * patter) * (0.15 * rainfall * tone.z)
        }
        // Keep the random streams and lapping phase identical in both
        // monitor modes, even when rain or wildlife is present.
        return waterOnly ? surf : mix
    }
}

/// Shoe and floor are two radiators on the same path as body collisions.
/// A recorded strike can replace the solid layer while keeping its fluid
/// reaction. A recorded water contact already includes both layers.
struct FootstepMixer: Sendable {
    private var voices = ContactVoices(limit: 8)
    var count: Int { voices.count }

    mutating func trigger(_ cue: FootstepCue, waterOnly: Bool = false) {
        guard let excitation = cue.event.excitation else { return }
        let solid = !waterOnly && cue.event.sound == nil && cue.event.surface != .water
        voices.trigger(excitation, arrival: cue.arrival, seed: cue.seed, elapsed: cue.elapsed, solid: solid)
    }

    mutating func sample(noise _: inout SoundNoise) -> V2 { voices.sample() }
}

private struct Bell: Sendable {
    private let increment: Float
    private var phase: Float = 0, excitation: Float = 0, envelope: Float = 0

    init(_ hertz: Float) { increment = hertz * (.pi / 24_000) }

    mutating func strike() { excitation = 1 }

    mutating func sample() -> Float {
        if excitation + envelope < 0.00001 { return 0 }
        envelope += (excitation - envelope) * 0.004
        excitation *= 0.99991
        phase += increment
        if phase > 2 * .pi { phase -= 2 * .pi }
        return envelope * (sinf(phase) + 0.22 * sinf(2 * phase))
    }
}

struct SoundSignals: Sendable {
    private var target = V2.zero, pan = V2.zero
    private var beacon = Bell(523.25), first = Bell(659.26), second = Bell(783.99), last = Bell(1046.50)
    private var interval = 0, countdown = 0, melody = 0
    private var finale = false

    mutating func update(from previous: SoundScene?, to scene: SoundScene) {
        target = scene.beacon
        interval = scene.interval
        if let before = previous?.completed, let now = scene.completed, now > before {
            first.strike()
            melody = 14_400
            finale = scene.finished
            countdown = 48_000
        }
    }

    mutating func sample() -> V2 {
        if interval > 0 {
            if countdown == 0 {
                beacon.strike()
                countdown = interval
            }
            countdown -= 1
        } else { countdown = 0 }
        pan += (target - pan) * 0.001
        if melody > 0 {
            melody -= 1
            if melody == 7_200 { second.strike() }
            if melody == 0 && finale { last.strike() }
        }
        let chord = first.sample() + second.sample() + last.sample()
        return pan * beacon.sample() + 0.105 * chord
    }
}
