import Foundation

/// Periodic waves and seeded smooth noise for track generators. Everything
/// here is a pure function of its inputs, so a recipe and a seed give the
/// same values on every run.
enum GeneratorSignal {
    /// One cycle of a wave shape at phase `u` (cycles), in -1...1.
    static func wave(_ shape: WaveShape, _ u: Double, duty: Double) -> Double {
        let f = u - u.rounded(.down)
        switch shape {
        case .sine: return sin(2 * .pi * f)
        case .triangle: return f < 0.25 ? 4 * f : (f < 0.75 ? 2 - 4 * f : 4 * f - 4)
        case .square: return f < 0.5 ? 1 : -1
        case .saw: return 2 * f - 1
        case .pulse: return f < min(1, max(0, duty)) ? 1 : 0
        }
    }

    /// SplitMix64: a well-mixed hash of a 64-bit value.
    static func mix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A uniform number in -1...1 for an integer lattice point and seed.
    static func lattice(_ i: Int64, seed: UInt64) -> Double {
        let h = mix(UInt64(bitPattern: i) ^ mix(seed))
        return Double(h >> 11) / Double(1 << 52) - 1
    }

    /// A uniform number in 0...1 for a seed and an index, for staggering.
    static func unit(_ seed: UInt64, _ index: Int) -> Double {
        Double(mix(mix(seed) ^ UInt64(index)) >> 11) / Double(1 << 53)
    }

    /// One-dimensional gradient noise: a random slope at each integer and a
    /// quintic blend between them. Zero at the integers, roughly -1...1.
    static func gradient(_ x: Double, seed: UInt64) -> Double {
        let i = x.rounded(.down), f = x - i, n = Int64(i)
        let a = lattice(n, seed: seed) * f, b = lattice(n + 1, seed: seed) * (f - 1)
        let s = f * f * f * (f * (f * 6 - 15) + 10)
        return 2 * (a + (b - a) * s)
    }

    /// Fractal sum of gradient noise, normalised so its range stays near -1...1.
    static func fbm(_ x: Double, seed: UInt64, octaves: Int, lacunarity: Double, gain: Double) -> Double {
        var sum = 0.0, norm = 0.0, amp = 1.0, freq = 1.0
        for o in 0..<max(1, octaves) {
            sum += amp * gradient(x * freq + Double(o) * 17.31, seed: seed &+ UInt64(o) &* 0x51_7CC1)
            norm += amp
            amp *= gain
            freq *= lacunarity
        }
        return sum / norm
    }
}

extension TrackRecipe {
    /// Wave values per tick. The phase advances by the frequency at each tick,
    /// times the frequency envelope, so a changing frequency never jumps.
    func waveValues(_ ticks: [Double], channels: Int, origin: Double) -> [[Double]] {
        let hz = frequency ?? (period.map { 1 / max($0, 1e-6) } ?? 1)
        let shape = shape ?? .sine, duty = duty ?? 0.5
        let amp = amplitude ?? RecipeValues(1), base = offset ?? RecipeValues(0)
        var cycles = phase ?? 0, last = origin
        return ticks.map { t in
            let rate = hz * (frequencyEnvelope?.value(at: t) ?? 1)
            cycles += rate * (t - last) / 60
            last = t
            let gain = amplitudeEnvelope?.value(at: t) ?? 1
            let w = GeneratorSignal.wave(shape, cycles, duty: duty)
            return (0..<channels).map { base[$0] + amp[$0] * gain * w }
        }
    }

    /// Smooth seeded noise per tick. Each channel has its own seed; the
    /// correlation mixes in one shared signal so the channels move together.
    func noiseValues(_ ticks: [Double], channels: Int, origin: Double) -> [[Double]] {
        let defaults: (amp: Double, hz: Double, octaves: Int) = switch kind {
        case .shake: (0.02, 1.5, 3)
        case .flicker: (0.3, 8, 2)
        default: (1, 1, 1)
        }
        let amp = amplitude ?? RecipeValues(defaults.amp), base = offset ?? RecipeValues(kind == .flicker ? 1 : 0)
        let hz = frequency ?? defaults.hz, octaves = min(8, max(1, self.octaves ?? defaults.octaves))
        let lac = lacunarity ?? 2, g = gain ?? 0.5, rho = min(1, max(0, correlation ?? 0)), seed = self.seed ?? 1
        let own = (1 - rho * rho).squareRoot()
        var cycles = phase ?? 0, last = origin
        return ticks.map { t in
            cycles += hz * (frequencyEnvelope?.value(at: t) ?? 1) * (t - last) / 60
            last = t
            let gainNow = amplitudeEnvelope?.value(at: t) ?? 1
            let shared = GeneratorSignal.fbm(cycles, seed: seed &* 31 &+ 7, octaves: octaves, lacunarity: lac, gain: g)
            return (0..<channels).map { c in
                let mine = GeneratorSignal.fbm(cycles, seed: seed &+ UInt64(c + 1) &* 0x9E37, octaves: octaves, lacunarity: lac, gain: g)
                var n = own * mine + rho * shared
                // Flicker only dims from the base value, as a flame or a failing lamp does.
                if kind == .flicker { n = -abs(n) }
                return base[c] + amp[c] * gainNow * n
            }
        }
    }

    /// A hand-held operator: a slow sway from breathing and balance with a
    /// faster, smaller jitter on top. `amplitude` is the sway in meters on a
    /// position or aim track, default 0.03, or radians on a roll track,
    /// default 0.008; the jitter is a fifth of it. `frequency` scales both
    /// rates, default 1.
    func handheldValues(_ ticks: [Double], channels: Int, origin: Double, angle: Bool = false) -> [[Double]] {
        let amp = amplitude ?? RecipeValues(angle ? 0.008 : 0.03), rate = frequency ?? 1, seed = self.seed ?? 1
        var sway = self, jitter = self
        sway.kind = .noise; sway.amplitude = amp; sway.frequency = 0.3 * rate; sway.octaves = 2; sway.offset = nil
        sway.correlation = correlation ?? 0.3
        jitter.kind = .noise; jitter.frequency = 2.5 * rate; jitter.octaves = 2; jitter.offset = nil; jitter.seed = seed &+ 977
        jitter.amplitude = RecipeValues((0..<channels).map { amp[$0] * 0.2 })
        let a = sway.noiseValues(ticks, channels: channels, origin: origin), b = jitter.noiseValues(ticks, channels: channels, origin: origin)
        return zip(a, b).map { zip($0, $1).map { $0 + $1 } }
    }
}
