import Foundation

struct ThunderCue: Sendable {
    let tick, arrival: Int
    let seed: UInt32
    let gains: V2
    let clarity: Float

    init?(_ system: WeatherSystem?, listener: Camera, tick: Int, soundSpeed: Double = 343) {
        guard let system, let storm = system.lightning,
              let bolt = storm.audible(at: tick, listener: listener.position, seed: system.seed, soundSpeed: soundSpeed) else { return nil }
        let arrival = bolt.arrival(at: listener.position, soundSpeed: soundSpeed)
        guard tick >= arrival, tick - arrival < 360 else { return nil }
        let delta = V3(bolt.position - listener.position), distance = length(delta)
        let pan = dot(listener.right, delta) / max(1, distance)
        let gain = bolt.intensity * 0.69 / (1 + distance * 0.0036)
        self.tick = bolt.tick
        self.arrival = arrival
        seed = bolt.seed
        gains = V2(sqrtf(0.5 - 0.38 * pan), sqrtf(0.5 + 0.38 * pan)) * gain
        clarity = 1 / (1 + 0.005 * distance)
    }
}

/// A sharp pressure wave followed by lower, decorrelated rolls. Delay is
/// computed on the simulation clock, envelopes run on the 48 kHz sample clock.
struct ThunderVoice: Sendable {
    private static let duration = 6 * 48000
    private var strike: Int?
    private var age = duration
    private var noise = SoundNoise()
    private var low = V2.zero, bass = V2.zero, crack = V2.zero
    private var gains = V2.zero
    private var clarity: Float = 0

    mutating func update(_ cue: ThunderCue?, tick: Int) {
        guard let cue else { return }
        gains = cue.gains
        clarity = cue.clarity
        guard strike != cue.tick else { return }
        strike = cue.tick
        age = max(0, tick - cue.arrival) * 800
        noise = SoundNoise(seed: UInt64(cue.seed) ^ 0x2162a17f)
        low = .zero; bass = .zero; crack = .zero
    }

    mutating func sample() -> V2 {
        guard age < Self.duration else { return .zero }
        let t = Float(age) / 48000
        age += 1
        let random = noise.stereo()
        let pressure = random * 0.47 + V2(repeating: random.x * 0.53)
        low += (pressure - low) * 0.029
        bass += (low - bass) * 0.011
        crack += (pressure - crack) * (0.025 + 0.36 * clarity)
        let echo = 0.33 + 0.34 * cosf(8.7*t) + 0.21 * sinf(21.5*t)
        let attack = min(1, 170 * t)
        let rumble = (bass * 5.3 + low * 0.76) * ((0.94 + echo) * expf(-0.93*t))
        let snap = (crack - low) * (clarity * 1.86 * expf(-8.5*t))
        return (rumble + snap) * gains * (attack * min(1, (6 - t) * 3))
    }
}
